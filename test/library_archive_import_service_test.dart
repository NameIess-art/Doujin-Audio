import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show Archive, ArchiveFile, CompressionType, ZipEncoder;
import 'package:charset/charset.dart';
import 'package:doujin_audio/features/library/application/library_archive_import_service.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

Matcher failsWith(ArchiveImportErrorCode code) =>
    throwsA(isA<ArchiveImportException>().having((e) => e.code, 'code', code));

void main() {
  late Directory temp;
  late Directory root;
  late File zip;
  late LibraryArchiveImportService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('archive_test_');
    root = await Directory(path.join(temp.path, 'library')).create();
    zip = File(path.join(temp.path, 'RJ123456.zip'));
    service = LibraryArchiveImportService();
  });

  tearDown(() => temp.delete(recursive: true));

  Future<ArchiveImportResult> run({
    ArchiveImportCancelToken? token,
    void Function(ArchiveImportProgress)? progress,
    String? destination,
  }) => service.importZipArchive(
    archivePath: zip.path,
    destinationRoot: destination ?? root.path,
    cancelToken: token,
    onProgress: progress,
  );

  Uint8List encode(
    List<String> names, {
    Encoding encoding = utf8,
    int size = 4,
  }) {
    final archive = Archive();
    for (final name in names) {
      archive.addFile(ArchiveFile.bytes(name, Uint8List(size)..first = 42));
    }
    return ZipEncoder(filenameEncoding: encoding).encodeBytes(archive);
  }

  int central(ByteData data) =>
      data.getUint32(data.lengthInBytes - 6, Endian.little);

  test('ZIP64 directory and extended entry sizes with stored data', () async {
    const little = Endian.little;
    final archive = Archive()
      ..addFile(
        ArchiveFile.bytes('large.wav', Uint8List(150000))
          ..compression = CompressionType.none,
      );
    final bytes = ZipEncoder().encodeBytes(archive);
    final data = ByteData.sublistView(bytes);
    final offset = central(data);
    final end = bytes.length - 22;
    expect(data.getUint16(offset + 10, little), 0);
    expect(data.getUint16(offset + 30, little), 0);
    // Force ZIP64 sentinels without allocating a multi-gigabyte fixture.
    data.setUint32(offset + 20, 0xffffffff, little);
    data.setUint32(offset + 24, 0xffffffff, little);
    data.setUint16(offset + 30, 20, little);
    final extra = ByteData(20)
      ..setUint16(0, 1, little)
      ..setUint16(2, 16, little)
      ..setUint64(4, 150000, little)
      ..setUint64(12, 150000, little);
    final record = ByteData(76)
      ..setUint32(0, 0x06064b50, little)
      ..setUint64(4, 44, little)
      ..setUint16(12, 45, little)
      ..setUint16(14, 45, little)
      ..setUint64(24, 1, little)
      ..setUint64(32, 1, little)
      ..setUint64(40, end + 20 - offset, little)
      ..setUint64(48, offset, little)
      ..setUint32(56, 0x07064b50, little)
      ..setUint64(64, end + 20, little)
      ..setUint32(72, 1, little);
    bytes.fillRange(end + 8, end + 20, 0xff);
    await zip.writeAsBytes([
      ...bytes.take(end),
      ...extra.buffer.asUint8List(),
      ...record.buffer.asUint8List(),
      ...bytes.skip(end),
    ]);
    final result = await run();
    expect(result.totalBytes, 150000);
    expect(
      await File(path.join(result.workFolderPath, 'large.wav')).length(),
      150000,
    );
  });

  test('unflagged UTF-8 and GBK names, malformed flagged UTF-8', () {
    for (final codec in [utf8, gbk]) {
      expect(
        decodeZipEntryNameBytes(
          Uint8List.fromList(codec.encode('音乐.mp3')),
          isUtf8FlagSet: false,
        ),
        '音乐.mp3',
      );
    }
    expect(
      decodeZipEntryNameBytes(Uint8List.fromList([0xff]), isUtf8FlagSet: true),
      '\uFFFD',
    );
  });

  test('CRC mismatch and invalid DEFLATE data discard the stage', () async {
    for (final badCrc in [true, false]) {
      final bytes = encode(['track.wav']);
      final data = ByteData.sublistView(bytes);
      if (badCrc) {
        bytes[central(data) + 16] ^= 1;
      } else {
        final start =
            30 +
            data.getUint16(26, Endian.little) +
            data.getUint16(28, Endian.little);
        bytes[start] |= 6;
      }
      await zip.writeAsBytes(bytes);
      await expectLater(
        run(),
        failsWith(ArchiveImportErrorCode.corruptArchive),
      );
      expect(await root.list().toList(), isEmpty);
    }
  });

  test('long nested paths are extracted intact', () async {
    final nested = List.filled(12, '日本語の長いフォルダ名abcdefghij').join('/');
    await zip.writeAsBytes(encode(['work/$nested/音声.wav']));
    final result = await run();
    final file = path.joinAll([
      result.workFolderPath,
      ...nested.split('/'),
      '音声.wav',
    ]);
    expect(await File(Platform.isWindows ? r'\\?\' + file : file).length(), 4);
  });

  test(
    'Shift-JIS bytes in both ZIP headers, including a 0x5c trail byte',
    () async {
      const name = '音声/ソフト.wav';
      final bytes = encode([name], encoding: shiftJis);
      final data = ByteData.sublistView(bytes);
      final offset = central(data);
      // ZipEncoder 4.0.9 sets bit 11 unconditionally in the central header.
      data.setUint16(offset + 8, 0, Endian.little);
      final raw = shiftJis.encode(name);
      expect(data.getUint16(6, Endian.little) & 0x800, 0);
      expect(bytes.sublist(30, 30 + raw.length), raw);
      expect(bytes.sublist(offset + 46, offset + 46 + raw.length), raw);
      await zip.writeAsBytes(bytes);
      final result = await run();
      expect(result.workFolderName, '音声');
      expect(
        await File(path.join(result.workFolderPath, 'ソフト.wav')).readAsBytes(),
        [42, 0, 0, 0],
      );
    },
  );

  test('UTF-8 flag, common root, junk filtering, media and progress', () async {
    final bytes = encode([
      '作品/曲.flac',
      '作品/art/表紙.jpg',
      '__MACOSX/extra.mp3',
      'ignored/.DS_Store',
      'THUMBS.db',
      'folder/Desktop.ini',
      'other/',
    ]);
    expect(
      ByteData.sublistView(bytes).getUint16(6, Endian.little) & 0x800,
      0x800,
    );
    await zip.writeAsBytes(bytes);
    final progress = <ArchiveImportProgress>[];
    final result = await run(progress: progress.add);
    expect(result.workFolderName, '作品');
    expect(result.detectedRjCode, 'RJ123456');
    expect(result.extractedFileCount, 2);
    expect(result.mediaFileCount, 1);
    expect(result.totalBytes, 8);
    expect(progress.map((e) => e.fraction), [0.5, 1.0]);
    expect(progress.last.extractedBytes, 8);
    expect(
      await File(path.join(result.workFolderPath, 'art', '表紙.jpg')).exists(),
      isTrue,
    );
  });

  test(
    'flat archive wraps and suffixes without replacing a prior import',
    () async {
      await zip.writeAsBytes(
        encode([
          'CON.mp3',
          'dir. /a?b*.txt',
          'LPT9',
          'COM¹.mp3',
          'LPT².txt',
          'com³',
        ]),
      );
      final first = await run();
      final second = await run();
      expect(first.workFolderName, 'RJ123456');
      expect(second.workFolderName, 'RJ123456 (2)');
      for (final folder in [first.workFolderPath, second.workFolderPath]) {
        for (final name in [
          '_CON.mp3',
          path.join('dir', 'a_b_.txt'),
          '_LPT9',
          '_COM¹.mp3',
          '_LPT².txt',
          '_com³',
        ]) {
          expect(await File(path.join(folder, name)).exists(), isTrue);
        }
      }
    },
  );

  for (final name in [
    '../evil.mp3',
    '/abs/path.mp3',
    r'C:\evil.mp3',
    r'\\host\share',
    'a/../b',
    'bad\x00name',
  ]) {
    test('rejects unsafe path $name', () async {
      await zip.writeAsBytes(encode([name]));
      await expectLater(run(), failsWith(ArchiveImportErrorCode.unsafePath));
      expect(await root.list().toList(), isEmpty);
    });
  }

  test('rejects collisions after sanitizing', () async {
    await zip.writeAsBytes(encode(['a?.wav', 'a*.wav']));
    await expectLater(run(), failsWith(ArchiveImportErrorCode.unsafePath));
  });

  test('rejects junk-only, truncated and non-ZIP inputs', () async {
    await zip.writeAsBytes(encode(['.DS_Store']));
    await expectLater(run(), failsWith(ArchiveImportErrorCode.emptyArchive));
    await zip.writeAsBytes([80, 75, 3, 4]);
    await expectLater(run(), failsWith(ArchiveImportErrorCode.corruptArchive));
    zip = File(path.join(temp.path, 'file.rar'));
    await expectLater(
      run(),
      failsWith(ArchiveImportErrorCode.unsupportedFormat),
    );
  });

  test('entry limit includes ignored entries', () async {
    service = LibraryArchiveImportService(maxEntryCount: 1);
    await zip.writeAsBytes(encode(['a', 'Thumbs.db']));
    await expectLater(run(), failsWith(ArchiveImportErrorCode.tooManyEntries));
    expect(await root.list().toList(), isEmpty);
  });

  test(
    'bounds directory bytes, encoded name bytes and unflattened depth',
    () async {
      const name = 'work/sub/曲.wav';
      final bytes = encode([name]);
      final directorySize =
          bytes.length - 22 - central(ByteData.sublistView(bytes));
      final nameSize = utf8.encode(name).length;
      await zip.writeAsBytes(bytes);
      service = LibraryArchiveImportService(
        maxCentralDirectoryBytes: directorySize - 1,
      );
      await expectLater(run(), failsWith(ArchiveImportErrorCode.tooLarge));
      service = LibraryArchiveImportService(maxEntryPathBytes: nameSize - 1);
      await expectLater(run(), failsWith(ArchiveImportErrorCode.unsafePath));
      service = LibraryArchiveImportService(maxPathDepth: 2);
      await expectLater(run(), failsWith(ArchiveImportErrorCode.unsafePath));
      expect(await root.list().toList(), isEmpty);
      service = LibraryArchiveImportService(
        maxCentralDirectoryBytes: directorySize,
        maxEntryPathBytes: nameSize,
        maxPathDepth: 3,
      );
      expect((await run()).extractedFileCount, 1);
    },
  );

  test('planning yields before reading an unsafe 129th entry', () async {
    await zip.writeAsBytes(
      encode([for (var i = 0; i < 128; i++) '$i.wav', '../unsafe.wav']),
    );
    final token = ArchiveImportCancelToken();
    final cancel = Future<void>.delayed(Duration.zero, token.cancel);
    await expectLater(
      run(token: token),
      throwsA(isA<ArchiveImportCancelled>()),
    );
    await cancel;
    expect(await root.list().toList(), isEmpty);
  });

  for (final method in [null, 99, 12]) {
    test('unsupported ZIP feature ${method ?? "encryption"}', () async {
      final bytes = encode(['track.wav']);
      final data = ByteData.sublistView(bytes);
      final offset = central(data);
      if (method == null) {
        bytes[6] |= 1;
        bytes[offset + 8] |= 1;
      } else {
        data.setUint16(8, method, Endian.little);
        data.setUint16(offset + 10, method, Endian.little);
      }
      await zip.writeAsBytes(bytes);
      await expectLater(
        run(),
        failsWith(ArchiveImportErrorCode.unsupportedFeature),
      );
      expect(await root.list().toList(), isEmpty);
    });
  }

  test('rejects encryption declared only in the local header', () async {
    final bytes = encode(['track.wav']);
    bytes[6] |= 1;
    await zip.writeAsBytes(bytes);
    await expectLater(
      run(),
      failsWith(ArchiveImportErrorCode.unsupportedFeature),
    );
  });

  test(
    'actual DEFLATE output beats forged sizes and cleans up staging',
    () async {
      service = LibraryArchiveImportService(maxExpandedBytes: 100000);
      final bytes = encode(['track.wav'], size: 500000);
      final data = ByteData.sublistView(bytes);
      expect(data.getUint16(8, Endian.little), 8);
      data.setUint32(22, 1, Endian.little);
      data.setUint32(central(data) + 24, 1, Endian.little);
      await zip.writeAsBytes(bytes);
      await expectLater(run(), failsWith(ArchiveImportErrorCode.tooLarge));
      expect(await root.list().toList(), isEmpty);
    },
  );

  test(
    'aggregate limit and cancellation discard previously written files',
    () async {
      await zip.writeAsBytes(encode(['a.mp3', 'b.mp3']));
      service = LibraryArchiveImportService(maxExpandedBytes: 7);
      await expectLater(run(), failsWith(ArchiveImportErrorCode.tooLarge));
      expect(await root.list().toList(), isEmpty);
      final token = ArchiveImportCancelToken();
      await expectLater(
        run(token: token, progress: (_) => token.cancel()),
        throwsA(isA<ArchiveImportCancelled>()),
      );
      expect(await root.list().toList(), isEmpty);
    },
  );

  group('SAF destination', () {
    const uri = 'content://provider/tree/music';
    final stored = <String>{};
    final deleted = <String>[];
    late int attempts;
    int? failAt;

    setUp(() async {
      stored.clear();
      deleted.clear();
      attempts = 0;
      failAt = null;
      await zip.writeAsBytes(encode(['work/a.mp3', 'work/sub/b.jpg']));
      service = LibraryArchiveImportService(
        temporaryDirectory: () async => root,
        gateway: _ArchiveGateway(stored, deleted, (file, relative) async {
          attempts++;
          return attempts != failAt;
        }),
      );
    });

    test('cancellation after first copy removes only the new folder', () async {
      stored.add('$uri::work/old.wav');
      final token = ArchiveImportCancelToken();
      await expectLater(
        run(destination: uri, token: token, progress: (_) => token.cancel()),
        throwsA(isA<ArchiveImportCancelled>()),
      );
      expect(attempts, 1);
      expect(deleted, ['$uri::work (2)/a.mp3', '$uri::work (2)']);
      expect(stored, {'$uri::work/old.wav'});
      expect(await root.list().toList(), isEmpty);
    });

    for (final index in [1, 2]) {
      test(
        'copy failure at entry $index rolls back only successful copies',
        () async {
          failAt = index;
          await expectLater(
            run(destination: uri),
            failsWith(ArchiveImportErrorCode.ioError),
          );
          expect(attempts, index);
          expect(deleted, [
            if (index == 2) ...['$uri::work/sub', '$uri::work/a.mp3'],
            '$uri::work',
          ]);
          expect(stored, isEmpty);
          expect(await root.list().toList(), isEmpty);
        },
      );
    }

    test(
      'rollback preserves a foreign file created during extraction',
      () async {
        final token = ArchiveImportCancelToken();
        await expectLater(
          run(
            destination: uri,
            token: token,
            progress: (_) {
              stored.add('$uri::work/foreign.wav');
              token.cancel();
            },
          ),
          throwsA(isA<ArchiveImportCancelled>()),
        );
        expect(stored, {'$uri::work/foreign.wav'});
        expect(deleted, ['$uri::work/a.mp3']);
      },
    );

    test('skips occupied suffixes for every copy and the result', () async {
      stored.addAll(['$uri::work/old.wav', '$uri::work (2)/old.wav']);
      final result = await run(destination: uri);
      expect(result.workFolderName, 'work (3)');
      expect(result.workFolderPath, '$uri::work (3)');
      expect(stored, {
        '$uri::work/old.wav',
        '$uri::work (2)/old.wav',
        '$uri::work (3)/a.mp3',
        '$uri::work (3)/sub/b.jpg',
      });
      expect(deleted, isEmpty);
    });
  });

  for (final success in [true, false]) {
    test('SAF copy success=$success removes each temporary file', () async {
      const uri = 'content://provider/tree/music';
      final paths = <String>[];
      final staged = <File>[];
      service = LibraryArchiveImportService(
        temporaryDirectory: () async => root,
        gateway: _ArchiveGateway({}, [], (file, relative) async {
          paths.add(relative);
          staged.add(file);
          expect(await file.readAsBytes(), [42, 0, 0, 0]);
          return success;
        }),
      );
      await zip.writeAsBytes(encode(['work/a.mp3', 'work/sub/b.jpg']));
      final future = run(
        destination: uri,
        progress: (_) => expect(staged.last.existsSync(), isFalse),
      );
      if (success) {
        expect((await future).workFolderPath, '$uri::work');
        expect(paths, ['work/a.mp3', 'work/sub/b.jpg']);
      } else {
        await expectLater(future, failsWith(ArchiveImportErrorCode.ioError));
      }
      expect(staged, isNotEmpty);
      expect(await root.list().toList(), isEmpty);
    });
  }
}

class _ArchiveGateway extends FileCachePlatformGateway {
  _ArchiveGateway(this.files, this.deleted, this.copy);
  final Set<String> files;
  final List<String> deleted;
  final Future<bool> Function(File, String) copy;

  @override
  Future<bool?> documentPathExistence(String path) async =>
      files.any((file) => file.startsWith('$path/'));

  @override
  Future<({String name, String uri})?> createArchiveEntry({
    required String parent,
    required bool root,
    required String name,
    String? source,
  }) async {
    final uri = root ? '$parent::$name' : '$parent/$name';
    if (source != null) {
      if (!await copy(File(source), uri.split('::').last) || !files.add(uri)) {
        return null;
      }
    }
    return (name: name, uri: uri);
  }

  @override
  Future<bool> rollbackArchiveEntry(String uri, int? crc) async {
    if (crc == null && await documentPathExistence(uri) == true) return false;
    deleted.add(uri);
    files.remove(uri);
    return true;
  }
}
