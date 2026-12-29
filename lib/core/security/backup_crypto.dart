import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Streaming authenticated encryption container (`DAENC1`) for `.dabackup`
/// archives using pure Dart `package:crypto` primitives:
/// - Key derivation: PBKDF2-HMAC-SHA256 (100,000 iterations by default, 64B out)
/// - Encryption: HMAC-SHA256-CTR stream cipher (`encKey` 32B + 16B random nonce)
/// - Authentication: Encrypt-then-MAC HMAC-SHA256 over `header || ciphertext`
///   with constant-time tag verification before exposing decrypted output.
final class BackupCrypto {
  BackupCrypto._();

  static const List<int> magic = <int>[0x44, 0x41, 0x45, 0x4E, 0x43, 0x31]; // "DAENC1"
  static const int saltLength = 16;
  static const int nonceLength = 16;
  static const int iterationsFieldLength = 4;
  static const int macLength = 32;
  static const int headerLength =
      6 + saltLength + nonceLength + iterationsFieldLength;
  static const int defaultIterations = 100000;
  static const int minIterations = 10000;
  static const int maxIterations = 2000000;
  static const int _chunkSize = 64 * 1024;

  static bool isEncryptedBytes(List<int> headerPrefix) {
    if (headerPrefix.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (headerPrefix[i] != magic[i]) return false;
    }
    return true;
  }

  static bool isEncryptedFileSync(File file) {
    if (!file.existsSync()) return false;
    if (file.lengthSync() < headerLength + macLength) return false;
    final raf = file.openSync();
    try {
      final prefix = raf.readSync(magic.length);
      return isEncryptedBytes(prefix);
    } finally {
      raf.closeSync();
    }
  }

  static Future<bool> isEncryptedFile(File file) async {
    if (!await file.exists()) return false;
    if (await file.length() < headerLength + macLength) return false;
    final raf = await file.open();
    try {
      final prefix = await raf.read(magic.length);
      return isEncryptedBytes(prefix);
    } finally {
      await raf.close();
    }
  }

  /// Encrypts [inputFile] into [outputFile] using [passphrase].
  static Future<void> encryptFile({
    required File inputFile,
    required File outputFile,
    required String passphrase,
    int iterations = defaultIterations,
  }) async {
    if (passphrase.isEmpty) {
      throw const FormatException('backup_passphrase_required');
    }
    if (iterations < minIterations || iterations > maxIterations) {
      throw RangeError.range(
        iterations,
        minIterations,
        maxIterations,
        'iterations',
      );
    }
    final random = Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(saltLength, (_) => random.nextInt(256)),
    );
    final nonce = Uint8List.fromList(
      List<int>.generate(nonceLength, (_) => random.nextInt(256)),
    );
    final (:encKey, :macKey) = _deriveKeys(
      passphrase,
      salt,
      iterations: iterations,
    );

    final header = Uint8List(headerLength);
    header.setRange(0, magic.length, magic);
    header.setRange(magic.length, magic.length + saltLength, salt);
    header.setRange(
      magic.length + saltLength,
      magic.length + saltLength + nonceLength,
      nonce,
    );
    ByteData.sublistView(header).setUint32(
      magic.length + saltLength + nonceLength,
      iterations,
    );

    late Digest macDigest;
    final macSink = Hmac(sha256, macKey).startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback((values) {
        macDigest = values.single;
      }),
    );
    macSink.add(header);

    final cipher = _HmacSha256Ctr(encKey, nonce);
    final out = outputFile.openWrite();
    try {
      out.add(header);
      await for (final chunk in inputFile.openRead()) {
        if (chunk.isEmpty) continue;
        final encrypted = cipher.process(chunk);
        macSink.add(encrypted);
        out.add(encrypted);
      }
      macSink.close();
      out.add(macDigest.bytes);
      await out.flush();
    } finally {
      await out.close();
    }
  }

  /// Authenticates and decrypts [inputFile] into [outputFile] using
  /// [passphrase]. Throws `FormatException('backup_invalid_passphrase')` if
  /// MAC verification fails and removes any partial [outputFile].
  static Future<void> decryptFile({
    required File inputFile,
    required File outputFile,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw const FormatException('backup_passphrase_required');
    }
    final totalLength = await inputFile.length();
    if (totalLength < headerLength + macLength) {
      throw const FormatException('invalid_encrypted_backup');
    }
    final raf = await inputFile.open();
    try {
      final header = await raf.read(headerLength);
      if (header.length != headerLength || !isEncryptedBytes(header)) {
        throw const FormatException('invalid_encrypted_backup');
      }
      final salt = Uint8List.sublistView(
        header,
        magic.length,
        magic.length + saltLength,
      );
      final nonce = Uint8List.sublistView(
        header,
        magic.length + saltLength,
        magic.length + saltLength + nonceLength,
      );
      final iterations = ByteData.sublistView(header).getUint32(
        magic.length + saltLength + nonceLength,
      );
      if (iterations < minIterations || iterations > maxIterations) {
        throw const FormatException('invalid_encrypted_backup');
      }
      final (:encKey, :macKey) = _deriveKeys(
        passphrase,
        salt,
        iterations: iterations,
      );

      final ciphertextLength = totalLength - headerLength - macLength;
      // Pass 1: Verify Encrypt-then-MAC tag before writing any plaintext.
      late Digest computedMac;
      final macSink = Hmac(sha256, macKey).startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback((values) {
          computedMac = values.single;
        }),
      );
      macSink.add(header);
      var remaining = ciphertextLength;
      while (remaining > 0) {
        final toRead = remaining < _chunkSize ? remaining : _chunkSize;
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) {
          throw const FormatException('invalid_encrypted_backup');
        }
        macSink.add(chunk);
        remaining -= chunk.length;
      }
      macSink.close();
      final storedMac = await raf.read(macLength);
      if (storedMac.length != macLength ||
          !_constantTimeEquals(computedMac.bytes, storedMac)) {
        throw const FormatException('backup_invalid_passphrase');
      }

      // Pass 2: Authenticated — stream-decrypt ciphertext to outputFile.
      await raf.setPosition(headerLength);
      final cipher = _HmacSha256Ctr(encKey, nonce);
      final out = outputFile.openWrite();
      var failed = false;
      try {
        var left = ciphertextLength;
        while (left > 0) {
          final toRead = left < _chunkSize ? left : _chunkSize;
          final chunk = await raf.read(toRead);
          if (chunk.isEmpty) {
            throw const FormatException('invalid_encrypted_backup');
          }
          out.add(cipher.process(chunk));
          left -= chunk.length;
        }
        await out.flush();
      } catch (_) {
        failed = true;
        rethrow;
      } finally {
        await out.close();
        if (failed && await outputFile.exists()) {
          await outputFile.delete();
        }
      }
    } finally {
      await raf.close();
    }
  }

  /// Synchronous variant for Isolate-based backup decoding.
  static void decryptFileSync({
    required File inputFile,
    required File outputFile,
    required String passphrase,
  }) {
    if (passphrase.isEmpty) {
      throw const FormatException('backup_passphrase_required');
    }
    final totalLength = inputFile.lengthSync();
    if (totalLength < headerLength + macLength) {
      throw const FormatException('invalid_encrypted_backup');
    }
    final raf = inputFile.openSync();
    try {
      final header = raf.readSync(headerLength);
      if (header.length != headerLength || !isEncryptedBytes(header)) {
        throw const FormatException('invalid_encrypted_backup');
      }
      final salt = Uint8List.sublistView(
        header,
        magic.length,
        magic.length + saltLength,
      );
      final nonce = Uint8List.sublistView(
        header,
        magic.length + saltLength,
        magic.length + saltLength + nonceLength,
      );
      final iterations = ByteData.sublistView(header).getUint32(
        magic.length + saltLength + nonceLength,
      );
      if (iterations < minIterations || iterations > maxIterations) {
        throw const FormatException('invalid_encrypted_backup');
      }
      final (:encKey, :macKey) = _deriveKeys(
        passphrase,
        salt,
        iterations: iterations,
      );

      final ciphertextLength = totalLength - headerLength - macLength;
      late Digest computedMac;
      final macSink = Hmac(sha256, macKey).startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback((values) {
          computedMac = values.single;
        }),
      );
      macSink.add(header);
      var remaining = ciphertextLength;
      while (remaining > 0) {
        final toRead = remaining < _chunkSize ? remaining : _chunkSize;
        final chunk = raf.readSync(toRead);
        if (chunk.isEmpty) {
          throw const FormatException('invalid_encrypted_backup');
        }
        macSink.add(chunk);
        remaining -= chunk.length;
      }
      macSink.close();
      final storedMac = raf.readSync(macLength);
      if (storedMac.length != macLength ||
          !_constantTimeEquals(computedMac.bytes, storedMac)) {
        throw const FormatException('backup_invalid_passphrase');
      }

      raf.setPositionSync(headerLength);
      final cipher = _HmacSha256Ctr(encKey, nonce);
      final out = outputFile.openSync(mode: FileMode.write);
      var failed = false;
      try {
        var left = ciphertextLength;
        while (left > 0) {
          final toRead = left < _chunkSize ? left : _chunkSize;
          final chunk = raf.readSync(toRead);
          if (chunk.isEmpty) {
            throw const FormatException('invalid_encrypted_backup');
          }
          out.writeFromSync(cipher.process(chunk));
          left -= chunk.length;
        }
        out.flushSync();
      } catch (_) {
        failed = true;
        rethrow;
      } finally {
        out.closeSync();
        if (failed && outputFile.existsSync()) {
          outputFile.deleteSync();
        }
      }
    } finally {
      raf.closeSync();
    }
  }

  static ({Uint8List encKey, Uint8List macKey}) _deriveKeys(
    String passphrase,
    Uint8List salt, {
    required int iterations,
  }) {
    final derived = _pbkdf2HmacSha256(
      utf8.encode(passphrase),
      salt,
      iterations: iterations,
      length: 64,
    );
    return (
      encKey: Uint8List.sublistView(derived, 0, 32),
      macKey: Uint8List.sublistView(derived, 32, 64),
    );
  }

  static Uint8List _pbkdf2HmacSha256(
    List<int> password,
    Uint8List salt, {
    required int iterations,
    required int length,
  }) {
    final hmac = Hmac(sha256, password);
    const hashLen = 32;
    final blocks = (length + hashLen - 1) ~/ hashLen;
    final out = Uint8List(blocks * hashLen);
    final blockInput = Uint8List(salt.length + 4);
    blockInput.setRange(0, salt.length, salt);
    final blockView = ByteData.sublistView(blockInput);

    for (var blockIndex = 1; blockIndex <= blocks; blockIndex++) {
      blockView.setUint32(salt.length, blockIndex);
      var u = Uint8List.fromList(hmac.convert(blockInput).bytes);
      final t = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      out.setRange((blockIndex - 1) * hashLen, blockIndex * hashLen, t);
    }
    return Uint8List.sublistView(out, 0, length);
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

final class _HmacSha256Ctr {
  _HmacSha256Ctr(Uint8List key, Uint8List nonce)
    : _hmac = Hmac(sha256, key),
      _input = Uint8List(nonce.length + 8) {
    _input.setRange(0, nonce.length, nonce);
    _counterView = ByteData.sublistView(_input, nonce.length);
  }

  final Hmac _hmac;
  final Uint8List _input;
  late final ByteData _counterView;
  int _counter = 0;
  Uint8List _keystream = Uint8List(0);
  int _offset = 0;

  Uint8List process(List<int> data) {
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i++) {
      if (_offset >= _keystream.length) {
        _counterView.setUint32(0, (_counter >> 32) & 0xFFFFFFFF);
        _counterView.setUint32(4, _counter & 0xFFFFFFFF);
        _counter++;
        _keystream = Uint8List.fromList(_hmac.convert(_input).bytes);
        _offset = 0;
      }
      out[i] = data[i] ^ _keystream[_offset++];
    }
    return out;
  }
}
