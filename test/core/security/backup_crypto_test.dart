import 'dart:io';
import 'dart:typed_data';

import 'package:doujin_audio/core/security/backup_crypto.dart';
import 'package:doujin_audio/features/library/application/lan_pairing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  test('BackupCrypto encrypts, authenticates, and decrypts files', () async {
    final dir = await Directory.systemTemp.createTemp('backup_crypto_test_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final plain = File(path.join(dir.path, 'plain.bin'));
    final enc = File(path.join(dir.path, 'enc.dabackup'));
    final dec = File(path.join(dir.path, 'dec.bin'));
    final data = Uint8List.fromList(
      List<int>.generate(150000, (i) => (i * 31 + 7) & 0xFF),
    );
    await plain.writeAsBytes(data, flush: true);

    await BackupCrypto.encryptFile(
      inputFile: plain,
      outputFile: enc,
      passphrase: 'secret-passphrase-123',
      iterations: BackupCrypto.minIterations,
    );
    expect(await BackupCrypto.isEncryptedFile(enc), isTrue);
    expect(await BackupCrypto.isEncryptedFile(plain), isFalse);

    await BackupCrypto.decryptFile(
      inputFile: enc,
      outputFile: dec,
      passphrase: 'secret-passphrase-123',
    );
    expect(await dec.readAsBytes(), data);

    // Wrong passphrase fails MAC check and does not leave decrypted output.
    final wrongDec = File(path.join(dir.path, 'wrong.bin'));
    await expectLater(
      () => BackupCrypto.decryptFile(
        inputFile: enc,
        outputFile: wrongDec,
        passphrase: 'wrong-password',
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'backup_invalid_passphrase',
        ),
      ),
    );
    expect(await wrongDec.exists(), isFalse);

    // Tampering with ciphertext fails MAC check.
    final encBytes = await enc.readAsBytes();
    encBytes[BackupCrypto.headerLength + 10] ^= 0x01;
    await enc.writeAsBytes(encBytes, flush: true);
    expect(
      () => BackupCrypto.decryptFileSync(
        inputFile: enc,
        outputFile: wrongDec,
        passphrase: 'secret-passphrase-123',
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'backup_invalid_passphrase',
        ),
      ),
    );
  });

  test('LanPairing pairing URI round-trips and rejects invalid inputs', () {
    final uri = LanPairing.buildPairingUri(
      host: '192.168.1.42',
      port: 42871,
      serverId: 'a1b2c3d4',
      name: 'Desktop PC',
      accessCode: '123456',
    );
    final parsed = LanPairing.parsePairingUri(uri);
    expect(parsed, isNotNull);
    expect(parsed!.baseUrl, 'http://192.168.1.42:42871');
    expect(parsed.serverId, 'a1b2c3d4');
    expect(parsed.name, 'Desktop PC');
    expect(parsed.accessCode, '123456');

    expect(LanPairing.parsePairingUri('https://example.com'), isNull);
    expect(LanPairing.parsePairingUri('doujinaudio://lan-pair?host=x'), isNull);
  });
}
