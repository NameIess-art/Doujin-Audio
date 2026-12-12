import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/media/path_matcher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/file_cache_gateway');
  const scanEvents = EventChannel('test/file_cache_gateway/scan_events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late FileCachePlatformGateway gateway;
  late List<MethodCall> calls;

  Map<String, Object?> success(Object? value) => <String, Object?>{
    'ok': true,
    'value': value,
  };

  setUp(() {
    calls = <MethodCall>[];
    gateway = FileCachePlatformGateway(
      channel: channel,
      scanEvents: scanEvents,
      isAndroid: () => true,
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockStreamHandler(scanEvents, null);
  });

  test('SAF image staging requests one source on Android only', () async {
    const folder = 'content://provider/tree/root::work';
    const source = 'content://provider/tree/root/document/opaque';
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success('/cache/art.jpg');
    });
    expect(await gateway.cacheWorkImage(folder, source), '/cache/art.jpg');
    final windows = FileCachePlatformGateway(
      channel: channel,
      isWindows: () => true,
    );
    expect(await windows.cacheWorkImage(folder, source), isNull);
    expect(calls.single.method, FileCacheMethod.cacheWorkImage);
    expect(calls.single.arguments, {'folder': folder, 'path': source});
  });

  test('typed document operations preserve the platform payload', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(true);
    });

    expect(
      await gateway.copyFileToFolder(
        sourcePath: '/tmp/source.mp3',
        folder: 'content://library',
        relativePath: 'work/source.mp3',
        overwrite: true,
      ),
      isTrue,
    );

    expect(calls.single.method, FileCacheMethod.copyFileToFolder);
    expect(calls.single.arguments, <String, Object?>{
      'sourcePath': '/tmp/source.mp3',
      'folder': 'content://library',
      'relativePath': 'work/source.mp3',
      'overwrite': true,
    });
  });

  test(
    'thumbnail request preserves source URI, destination and explicit bounds',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(true);
      });
      expect(
        await gateway.createImageThumbnail(
          source: 'content://provider/document/opaque',
          destination: '/app/artwork/staging.part',
          maxEdge: 640,
        ),
        isTrue,
      );
      expect(calls.single.method, FileCacheMethod.createImageThumbnail);
      expect(calls.single.arguments, {
        'path': 'content://provider/document/opaque',
        'destination': '/app/artwork/staging.part',
        'maxEdge': 640,
        'quality': 88,
      });
      await expectLater(
        gateway.createImageThumbnail(
          source: 'image',
          destination: 'out',
          maxEdge: 0,
        ),
        throwsArgumentError,
      );
      expect(calls, hasLength(1));
    },
  );

  test(
    'ensureFolderPath returns the actual provider directory names',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success('作品.../音声 (1)');
      });

      expect(
        await gateway.ensureFolderPath(
          folder: 'content://library',
          relativePath: '作品の長いタイトル/音声',
          overwrite: false,
        ),
        '作品.../音声 (1)',
      );
      expect(calls.single.method, FileCacheMethod.ensureFolderPath);
      expect(calls.single.arguments, <String, Object?>{
        'folder': 'content://library',
        'relativePath': '作品の長いタイトル/音声',
        'overwrite': false,
      });
    },
  );

  for (final response in <Map<String, Object?>>[
    <String, Object?>{'ok': true, 'value': null},
    <String, Object?>{
      'ok': false,
      'errorCode': 'folder_create_failed',
      'error': 'Provider denied directory creation',
    },
  ]) {
    test('ensureFolderPath preserves failure as null ($response)', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => response);

      expect(
        await gateway.ensureFolderPath(
          folder: 'content://library',
          relativePath: '作品',
          overwrite: true,
        ),
        isNull,
      );
    });
  }

  for (final windows in <bool>[false, true]) {
    test(
      'storage usage reads system capacity on ${windows ? 'Windows' : 'Android'}',
      () async {
        gateway = FileCachePlatformGateway(
          channel: channel,
          isAndroid: () => !windows,
          isWindows: () => windows,
        );
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return success(<String, Object?>{
            'totalBytes': 1000,
            'availableBytes': 400,
            if (!windows) 'storageRoots': <String>['/storage/emulated/0'],
          });
        });

        final usage = await gateway.readStorageUsage();

        expect(usage?.totalBytes, 1000);
        expect(usage?.availableBytes, 400);
        expect(
          usage?.storageRoots,
          windows ? isEmpty : ['/storage/emulated/0'],
        );
        expect(calls.single.method, FileCacheMethod.getStorageUsage);
        expect(calls.single.arguments, isNull);
      },
    );
  }

  test(
    'persisted URI reconciliation sends unique retained references',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(<String, Object?>{
          'retainedCount': 2,
          'releasedCount': 1,
          'failedUris': <String>['content://provider/tree/failed'],
        });
      });

      final result = await gateway.reconcilePersistedUriPermissions(<String>[
        'content://provider/tree/library',
        'content://provider/tree/library',
        'content://provider/document/track',
      ]);

      expect(result?.retainedCount, 2);
      expect(result?.releasedCount, 1);
      expect(result?.failedUris, <String>['content://provider/tree/failed']);
      expect(
        calls.single.method,
        FileCacheMethod.reconcilePersistedUriPermissions,
      );
      expect(
        (calls.single.arguments as Map<Object?, Object?>)['retainedUris'],
        <String>[
          'content://provider/tree/library',
          'content://provider/document/track',
        ],
      );
    },
  );

  test('JSON delete sends a revision-guarded structured request', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(<String, Object?>{'status': 'deleted'});
    });

    final result = await gateway.deleteJsonDocument(
      location: const <String, Object?>{
        'locationKind': 'folderChild',
        'basePath': 'content://library',
        'name': 'doujin-audio.json',
      },
      expectedRevision: 'revision-1',
    );

    expect(result?['status'], 'deleted');
    expect(calls.single.method, FileCacheMethod.deleteJsonDocument);
    expect(calls.single.arguments, <String, Object?>{
      'locationKind': 'folderChild',
      'basePath': 'content://library',
      'name': 'doujin-audio.json',
      'expectedRevision': 'revision-1',
    });
  });

  test(
    'document existence keeps native query failure distinct from missing',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return <String, Object?>{
          'ok': false,
          'errorCode': 'document_path_exists_failed',
          'error': 'provider unavailable',
        };
      });

      expect(await gateway.documentPathExistence('content://library'), isNull);
      expect(await gateway.documentPathExists('content://library'), isFalse);
    },
  );

  test(
    'exportFile maps arguments and preserves success or cancellation',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(calls.length == 1 ? 'content://exported' : null);
      });

      expect(
        await gateway.exportFile(
          sourcePath: '/tmp/diagnostic.zip',
          fileName: 'diagnostic.zip',
          mimeType: 'application/zip',
        ),
        'content://exported',
      );
      expect(
        await gateway.exportFile(
          sourcePath: '/tmp/diagnostic.zip',
          fileName: 'diagnostic.zip',
          mimeType: 'application/zip',
        ),
        isNull,
      );
      expect(calls.first.method, FileCacheMethod.exportFile);
      expect(calls.first.arguments, <String, Object?>{
        'sourcePath': '/tmp/diagnostic.zip',
        'fileName': 'diagnostic.zip',
        'mimeType': 'application/zip',
      });
    },
  );

  test('exportFile skips the native channel outside Android', () async {
    final nonAndroidGateway = FileCachePlatformGateway(
      channel: channel,
      isAndroid: () => false,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 'unexpected';
    });

    expect(
      await nonAndroidGateway.exportFile(
        sourcePath: '/tmp/report.zip',
        fileName: 'report.zip',
        mimeType: 'application/zip',
      ),
      isNull,
    );
    expect(calls, isEmpty);
  });

  test('typed media helpers parse native values', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(switch (call.method) {
        FileCacheMethod.discoverRootImages => <Object?>[
          <String, String>{
            'path': ' /cache/cover-a ',
            'sourcePath': ' content://cover-a ',
            'fileSizeBytes': '2048',
          },
          '',
          'content://cover-b',
        ],
        FileCacheMethod.resolveTrackSubtitle => <String, Object?>{
          'sourcePath': 'content://subtitle',
          'text': 'subtitle',
          'extension': '.srt',
        },
        FileCacheMethod.resolveMediaDuration => 123456,
        _ => null,
      });
    });

    expect(
      await gateway.discoverRootImages(
        path: 'content://track',
        rootFolder: 'content://folder',
      ),
      const <CoverImageReference>[
        CoverImageReference(
          displayPath: '/cache/cover-a',
          sourcePath: 'content://cover-a',
          fileSizeBytes: 2048,
        ),
        CoverImageReference(
          displayPath: 'content://cover-b',
          sourcePath: 'content://cover-b',
        ),
      ],
    );
    expect(
      await gateway.resolveTrackSubtitle(path: 'content://track'),
      containsPair('extension', '.srt'),
    );
    expect(
      await gateway.resolveMediaDuration('content://track'),
      const Duration(milliseconds: 123456),
    );
  });

  test('preferred image discovery preserves the full SAF scope', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(<Object?>[]);
    });
    const scope = 'content://library/tree/root::work';
    await gateway.discoverRootImages(
      path: scope,
      rootFolder: scope,
      recursive: false,
      preferredOnly: true,
    );
    expect(calls.single.arguments, <String, Object?>{
      'path': scope,
      'groupKey': null,
      'rootFolder': scope,
      'recursive': false,
      'preferredOnly': true,
    });
  });

  test(
    'Windows work text discovery includes nested subtitle formats',
    () async {
      final root = await createTempTestDir('作品 字幕 ');
      final folder = await Directory(
        '${root.path}/Extras/字幕',
      ).create(recursive: true);
      const extensions = ['SRT', 'lrc', 'vtt', 'webvtt', 'ass', 'ssa'];
      for (final extension in extensions) {
        await File(
          '${folder.path}/translation.$extension',
        ).writeAsString('subtitle');
      }
      await File('${folder.path}/cover.jpg').writeAsString('image');
      final windows = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );
      final files = await windows.discoverWorkTexts(root.path);
      expect(files.map((file) => file['relativePath']), [
        for (final extension in ['ass', 'lrc', 'SRT', 'ssa', 'vtt', 'webvtt'])
          'Extras/字幕/translation.$extension',
      ]);
    },
  );

  test('Windows discovery includes source image and document sizes', () async {
    final folder = await createTempTestDir('作品 文件大小 ');
    final document = await File(
      '${folder.path}${Platform.pathSeparator}台本.txt',
    ).writeAsBytes([1, 2, 3]);
    final image = await File(
      '${folder.path}${Platform.pathSeparator}封面.png',
    ).writeAsBytes([4, 5, 6, 7]);
    final windows = FileCachePlatformGateway(
      isAndroid: () => false,
      isWindows: () => true,
    );

    final documents = await windows.discoverWorkTexts(folder.path);
    final images = await windows.discoverRootImages(
      path: folder.path,
      rootFolder: folder.path,
    );

    expect(documents.single['path'], document.path);
    expect(documents.single['fileSizeBytes'], '3');
    expect(images.single.sourcePath, image.path);
    expect(images.single.fileSizeBytes, 4);
  });

  test(
    'Windows image discovery sorts recursive and preferred matches',
    () async {
      final root = await createTempTestDir('作品 封面 ');
      final separator = Platform.pathSeparator;
      final nested = await Directory('${root.path}${separator}Extras').create();
      final last = await File(
        '${root.path}${separator}second.webp',
      ).writeAsString('second');
      final first = await File(
        '${root.path}${separator}first.PNG',
      ).writeAsString('first');
      final nestedImage = await File(
        '${nested.path}$separator内页.JPG',
      ).writeAsString('nested');
      await File('${root.path}${separator}image.png.txt').create();
      final windows = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );

      Future<List<String>> imagePaths({
        required bool recursive,
        bool preferredOnly = false,
      }) async {
        final images = await windows.discoverRootImages(
          path: root.path,
          rootFolder: root.path,
          recursive: recursive,
          preferredOnly: preferredOnly,
        );
        return [for (final image in images) image.sourcePath];
      }

      expect(await imagePaths(recursive: false), [first.path, last.path]);
      expect(await imagePaths(recursive: true), [
        nestedImage.path,
        first.path,
        last.path,
      ]);
      expect(await imagePaths(recursive: true, preferredOnly: true), [
        nestedImage.path,
      ]);
      final preferred = await windows.discoverRootImages(
        path: root.path,
        rootFolder: root.path,
        preferredOnly: true,
      );
      expect(preferred.single.sourcePath, nestedImage.path);
      expect(preferred.single.fileSizeBytes, 'nested'.length);
    },
  );

  test(
    'Windows image discovery includes gif and prioritizes preferred cover names',
    () async {
      final root = await createTempTestDir('作品 优先封面 ');
      final separator = Platform.pathSeparator;
      final nested = await Directory('${root.path}${separator}a_sub').create();
      final alpha = await File(
        '${root.path}${separator}aaa_scene.png',
      ).writeAsString('alpha');
      final poster = await File(
        '${root.path}${separator}01_poster_art.jpg',
      ).writeAsString('poster');
      final folder = await File(
        '${root.path}${separator}folder.webp',
      ).writeAsString('folder');
      final cover = await File(
        '${root.path}${separator}cover.GIF',
      ).writeAsString('cover-gif');
      final nestedCover = await File(
        '${nested.path}${separator}cover.png',
      ).writeAsString('nested-cover');
      final windows = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );

      final preferred = await windows.discoverRootImages(
        path: root.path,
        rootFolder: root.path,
        preferredOnly: true,
      );
      expect(preferred.single.sourcePath, cover.path);
      expect(preferred.single.fileSizeBytes, 'cover-gif'.length);

      final all = await windows.discoverRootImages(
        path: root.path,
        rootFolder: root.path,
      );
      expect(all.map((image) => image.sourcePath), [
        nestedCover.path,
        cover.path,
        folder.path,
        poster.path,
        alpha.path,
      ]);

      final preferredWithOverrides = await IOOverrides.runZoned(
        () => windows.discoverRootImages(
          path: root.path,
          rootFolder: root.path,
          preferredOnly: true,
        ),
      );
      expect(preferredWithOverrides.single.sourcePath, cover.path);
    },
  );

  test(
    'local saveTrackSubtitle succeeds when post-commit backup cleanup fails',
    () async {
      final folder = await createTempTestDir('subtitle_save_');
      final sep = Platform.pathSeparator;
      final track = await File('${folder.path}${sep}track.mp3').create();
      final existing = await File(
        '${folder.path}${sep}track.srt',
      ).writeAsString('old');
      final source = await File(
        '${folder.path}${sep}incoming.vtt',
      ).writeAsString('new');
      final windows = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );
      var failedBackupDelete = false;

      final savedPath = await IOOverrides.runWithIOOverrides(
        () => windows.saveTrackSubtitle(
          trackPath: track.path,
          extension: '.srt',
          sourcePath: source.path,
          overwrite: true,
          bytes: Uint8List.fromList('updated'.codeUnits),
        ),
        _FailingSubtitleBackupDeleteIO(
          onFailure: () => failedBackupDelete = true,
        ),
      );

      expect(failedBackupDelete, isTrue);
      expect(savedPath, existing.path);
      expect(await existing.readAsString(), 'updated');
      expect(await source.exists(), isFalse);
    },
  );

  test(
    'Windows discovery keeps file-system overrides and allows retries',
    () async {
      final folder = await createTempTestDir('作品 枚举 ');
      await File('${folder.path}/image.png').create();
      await File('${folder.path}/script.md').create();
      final failure = FileSystemException('Unable to list files', folder.path);
      final windows = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );
      Future<List<CoverImageReference>> discoverImages() => windows
          .discoverRootImages(path: folder.path, rootFolder: folder.path);

      await IOOverrides.runZoned(() async {
        await expectLater(discoverImages(), throwsA(same(failure)));
        await expectLater(
          windows.discoverWorkTexts(folder.path),
          throwsA(same(failure)),
        );
      }, createDirectory: (_) => _FailingDiscoveryDirectory(failure));
      expect(await discoverImages(), hasLength(1));
      expect(await windows.discoverWorkTexts(folder.path), hasLength(1));
    },
  );

  test('image discovery preserves empty and unknown file sizes', () {
    expect(
      CoverImageReference.fromPlatformValue({
        'path': '/cache/empty.png',
        'fileSizeBytes': 0,
      })?.fileSizeBytes,
      0,
    );
    expect(
      CoverImageReference.fromPlatformValue({
        'path': '/cache/unknown.png',
        'fileSizeBytes': null,
      })?.fileSizeBytes,
      isNull,
    );
  });

  test(
    'Windows discovery preserves empty success and missing-directory failure',
    () async {
      final folder = await createTempTestDir('目录 cache ');
      final windows = FileCachePlatformGateway(
        isAndroid: () => false,
        isWindows: () => true,
      );
      expect(await windows.discoverWorkTexts(folder.path), isEmpty);
      expect(
        await windows.discoverRootImages(
          path: folder.path,
          rootFolder: folder.path,
        ),
        isEmpty,
      );
      final missing = '${folder.path}${Platform.pathSeparator}missing';
      await expectLater(
        windows.discoverWorkTexts(missing),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        windows.discoverRootImages(path: missing, rootFolder: missing),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'directory discovery distinguishes failure from successful empty scans',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => success([]));
      expect(await gateway.discoverWorkTexts('content://work'), isEmpty);
      expect(
        await gateway.discoverRootImages(
          path: 'content://work',
          rootFolder: 'content://work',
        ),
        isEmpty,
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'ok': false,
          'errorCode': 'access_denied',
          'error': 'Access denied',
        },
      );
      await expectLater(
        gateway.discoverWorkTexts('content://work'),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'access_denied',
          ),
        ),
      );
      await expectLater(
        gateway.discoverRootImages(
          path: 'content://work',
          rootFolder: 'content://work',
        ),
        throwsA(isA<PlatformException>()),
      );
    },
  );

  test(
    'structured JSON document and byte-write helpers preserve values',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(switch (call.method) {
          FileCacheMethod.writeJsonDocument => <String, Object?>{
            'status': 'created',
            'revision': 'abc',
            'bytesWritten': 2,
          },
          FileCacheMethod.writeFileBytesToFolder => <String, String>{
            'path': '/cache/saved.jpg',
            'sourcePath': 'content://saved',
          },
          _ => null,
        });
      });

      expect(
        await gateway.writeJsonDocument(
          location: <String, Object?>{
            'locationKind': 'folderChild',
            'basePath': 'content://folder',
            'name': 'data.json',
          },
          bytes: Uint8List.fromList(<int>[123, 125]),
          mode: 'createIfAbsent',
        ),
        containsPair('status', 'created'),
      );
      expect(
        await gateway.writeFileBytesToFolder(
          folder: 'content://folder',
          name: 'cover.jpg',
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
          mimeType: 'image/jpeg',
        ),
        const CoverImageReference(
          displayPath: '/cache/saved.jpg',
          sourcePath: 'content://saved',
        ),
      );
      expect(calls.map((call) => call.method), <String>[
        FileCacheMethod.writeJsonDocument,
        FileCacheMethod.writeFileBytesToFolder,
      ]);
      expect(calls.first.arguments, <String, Object?>{
        'locationKind': 'folderChild',
        'basePath': 'content://folder',
        'name': 'data.json',
        'bytes': Uint8List.fromList(<int>[123, 125]),
        'mode': 'createIfAbsent',
        'expectedRevision': null,
      });
    },
  );

  test(
    'saveTrackSubtitle sends the audio identity and original source for moving',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success('content://folder/voice.lrc');
      });

      final bytes = Uint8List.fromList(<int>[91, 48, 48, 58, 48, 49, 93]);
      expect(
        await gateway.saveTrackSubtitle(
          trackPath: 'content://folder/voice.mp3',
          groupKey: 'content://folder',
          extension: '.lrc',
          sourcePath: 'content://selected/subtitle',
          overwrite: true,
          bytes: bytes,
        ),
        'content://folder/voice.lrc',
      );
      expect(calls.single.method, FileCacheMethod.writeTrackSubtitle);
      expect(calls.single.arguments, <String, Object?>{
        'trackPath': 'content://folder/voice.mp3',
        'groupKey': 'content://folder',
        'extension': '.lrc',
        'sourcePath': 'content://selected/subtitle',
        'overwrite': true,
        'bytes': bytes,
      });
    },
  );

  test('new SAF translations use a create-only filename suffix', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success('content://folder/new-translation');
    });
    final bytes = Uint8List.fromList([65]);
    expect(
      await gateway.saveTrackSubtitle(
        trackPath: 'content://folder/audio',
        groupKey: 'content://folder',
        extension: '.srt',
        createNew: true,
        fileNameSuffix: '.translated.zh-CN',
        bytes: bytes,
      ),
      'content://folder/new-translation',
    );
    expect(calls.single.method, FileCacheMethod.writeTrackSubtitle);
    expect(calls.single.arguments, {
      'trackPath': 'content://folder/audio',
      'groupKey': 'content://folder',
      'extension': '.srt',
      'overwrite': false,
      'createNew': true,
      'fileNameSuffix': '.translated.zh-CN',
      'bytes': bytes,
    });
    for (final overwrite in [false, true]) {
      await expectLater(
        gateway.saveTrackSubtitle(
          trackPath: 'content://folder/audio',
          extension: '.srt',
          createNew: true,
          fileNameSuffix: '.translated.en',
          sourcePath: overwrite ? null : 'content://folder/original',
          overwrite: overwrite,
          bytes: bytes,
        ),
        throwsArgumentError,
      );
    }
    expect(calls, hasLength(1));
  });

  test('SAF subtitle choices preserve opaque URIs and display names', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success([
        {'sourcePath': 'content://folder/123', 'name': 'voice.ja.srt'},
        {
          'sourcePath': 'content://folder/456',
          'name': 'voice.mp3.translated.en.srt',
        },
      ]);
    });
    final files = await gateway.listTrackSubtitles(
      trackPath: 'content://folder/audio',
      groupKey: 'content://folder',
    );
    expect(files, [
      (sourcePath: 'content://folder/123', name: 'voice.ja.srt'),
      (sourcePath: 'content://folder/456', name: 'voice.mp3.translated.en.srt'),
    ]);
    expect(calls.single.method, FileCacheMethod.listTrackSubtitles);
    expect(calls.single.arguments, {
      'trackPath': 'content://folder/audio',
      'groupKey': 'content://folder',
    });
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'ok': false,
        'errorCode': 'subtitle_list_failed',
        'error': 'No permission',
      },
    );
    await expectLater(
      gateway.listTrackSubtitles(trackPath: 'content://folder/audio'),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'subtitle_list_failed',
        ),
      ),
    );
  });

  test('writeTrackSubtitle returns the committed subtitle URI', () async {
    const source = 'content://folder/subtitle.srt';
    const saved = 'content://folder/document/committed';
    final revision = List.filled(64, 'a').join();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(saved);
    });
    final bytes = Uint8List.fromList([65]);
    expect(
      await gateway.writeTrackSubtitle(
        trackPath: 'content://folder/track.mp3',
        groupKey: 'content://folder',
        path: source,
        bytes: bytes,
        expectedRevision: revision,
      ),
      saved,
    );
    expect(calls.single.method, FileCacheMethod.writeTrackSubtitle);
    expect(calls.single.arguments, {
      'trackPath': 'content://folder/track.mp3',
      'groupKey': 'content://folder',
      'path': source,
      'bytes': bytes,
      'expectedRevision': revision,
    });
  });

  test(
    'malformed and failed optional envelopes keep technical errors out of values',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          FileCacheMethod.resolveTrackCover => <String, Object?>{
            'value': 'legacy-without-ok',
          },
          FileCacheMethod.resolveTrackSubtitle => <String, Object?>{
            'ok': false,
            'errorCode': 'subtitle_resolve_failed',
            'error': 'native parser failed',
            'details': <String, Object?>{'exception': 'IOException'},
          },
          _ => success(null),
        };
      });

      expect(await gateway.resolveTrackCover(path: 'content://track'), isNull);
      await expectLater(
        gateway.resolveTrackCover(
          path: 'content://track',
          propagateFailure: true,
        ),
        throwsA(isA<PlatformException>()),
      );
      expect(
        await gateway.resolveTrackSubtitle(path: 'content://track'),
        isNull,
      );
    },
  );

  test(
    'unsupported platform scan and metadata report unsupported without calls',
    () async {
      final nonAndroidGateway = FileCachePlatformGateway(
        channel: channel,
        isAndroid: () => false,
        isWindows: () => false,
      );

      expect(
        (await nonAndroidGateway.scanFolder('/music')).notSupported,
        isTrue,
      );
      expect(await nonAndroidGateway.listChildFolders('/music'), isNull);
      expect(
        await nonAndroidGateway.resolveMediaDuration('/music/track.flac'),
        isNull,
      );
    },
  );

  for (final collect in [true, false]) {
    for (final failures in [0, 3]) {
      test(
        'scan preserves incomplete result (collect=$collect, failures=$failures)',
        () async {
          messenger.setMockStreamHandler(
            scanEvents,
            MockStreamHandler.inline(onListen: (_, _) {}),
          );
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return success(true);
          });
          final scan = collect
              ? gateway.scanFolder('/music')
              : gateway.scanFolderChunked('/music', (_) => true);
          await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
          final args = Map<String, Object?>.from(
            calls
                    .firstWhere(
                      (call) => call.method == FileCacheMethod.startFolderScan,
                    )
                    .arguments
                as Map,
          );
          Future<void> emit(Map<String, Object?> event) async {
            await messenger.handlePlatformMessage(
              scanEvents.name,
              scanEvents.codec.encodeSuccessEnvelope(event),
              null,
            );
          }

          await emit({
            ...args,
            'generationId': 'obsolete',
            'eventType': 'completed',
          });
          expect((await gateway.scanFolder('/other')).errorCode, 'scan_busy');
          await emit({
            ...args,
            'eventType': 'chunk',
            'chunkSequence': 1,
            'tracks': [
              {'path': '/music/one.mp3'},
            ],
            'failureCount': failures == 0 ? 0 : 2,
          });
          await emit({
            ...args,
            'eventType': 'completed',
            'failureCount': failures == 0 ? 0 : 1,
            'complete': false,
          });
          final result = await scan;
          expect(result.ok, isTrue);
          expect(
            result.paths,
            contains(PathMatcher.normalize('/music/one.mp3')),
          );
          expect(result.failureCount, failures);
          expect(result.completenessKnown, isFalse);
          expect(result.isComplete, isFalse);
          expect(result.tracks, hasLength(collect ? 1 : 0));
        },
      );
    }
  }

  test('scan completion waits for the pending chunk callback', () async {
    messenger.setMockStreamHandler(
      scanEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(true);
    });
    final entered = Completer<void>();
    final release = Completer<void>();
    var completed = false;
    final scan = gateway.scanFolderChunked('/music', (_) async {
      entered.complete();
      await release.future;
      return true;
    });
    unawaited(
      scan.then((_) {
        completed = true;
      }),
    );
    await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
    final args = Map<String, Object?>.from(
      calls
              .firstWhere(
                (call) => call.method == FileCacheMethod.startFolderScan,
              )
              .arguments
          as Map,
    );
    Future<void> emit(String eventType) async {
      await messenger.handlePlatformMessage(
        scanEvents.name,
        scanEvents.codec.encodeSuccessEnvelope({
          ...args,
          'eventType': eventType,
          if (eventType == 'chunk') 'chunkSequence': 1,
          if (eventType == 'completed') 'complete': true,
        }),
        null,
      );
    }

    await emit('chunk');
    await entered.future;
    expect(
      calls.where(
        (call) => call.method == FileCacheMethod.acknowledgeFolderScanChunk,
      ),
      isEmpty,
    );
    await emit('completed');
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);
    release.complete();
    expect((await scan).isComplete, isTrue);
    expect(
      calls
          .singleWhere(
            (call) => call.method == FileCacheMethod.acknowledgeFolderScanChunk,
          )
          .arguments,
      {'taskId': args['taskId'], 'chunkSequence': 1},
    );
  });

  for (final outcome in [
    'false',
    'throw',
    'cancel',
    'ackRejected',
    'ackError',
  ]) {
    test(
      'chunk processing stops without further acknowledgement ($outcome)',
      () async {
        messenger.setMockStreamHandler(
          scanEvents,
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
        late Map<String, Object?> args;
        Future<void> emit(String type) => messenger.handlePlatformMessage(
          scanEvents.name,
          scanEvents.codec.encodeSuccessEnvelope({
            ...args,
            'eventType': type,
            if (type == 'chunk') 'chunkSequence': 1,
          }),
          null,
        );
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == FileCacheMethod.acknowledgeFolderScanChunk) {
            if (outcome == 'ackError') {
              throw PlatformException(code: 'ack_failed');
            }
            return success(outcome != 'ackRejected');
          }
          return success(true);
        });
        final entered = Completer<void>();
        final release = Completer<void>();
        final scan = gateway.scanFolderChunked('/music', (_) async {
          entered.complete();
          await release.future;
          if (outcome == 'throw') throw StateError('merge failed');
          return outcome != 'false';
        });
        await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
        args = Map<String, Object?>.from(calls.first.arguments as Map);
        await emit('chunk');
        await entered.future;
        if (outcome == 'cancel') {
          var completed = false;
          unawaited(scan.then((_) => completed = true));
          await gateway.cancelActiveFolderScan();
          expect(completed, isFalse);
        }
        release.complete();
        final result = await scan;
        expect(result.wasCancelled, outcome == 'false' || outcome == 'cancel');
        if (outcome == 'throw') expect(result.errorCode, 'scan_handler_error');
        if (outcome.startsWith('ack')) {
          expect(result.errorCode, 'scan_acknowledgement_failed');
        }
        expect(
          calls.where(
            (call) => call.method == FileCacheMethod.acknowledgeFolderScanChunk,
          ),
          hasLength(outcome.startsWith('ack') ? 1 : 0),
        );
        expect(
          calls.where(
            (call) => call.method == FileCacheMethod.cancelFolderScan,
          ),
          hasLength(1),
        );
      },
    );
  }

  test('idle cancellation completes without a native terminal event', () async {
    messenger.setMockStreamHandler(
      scanEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(true);
    });
    final scan = gateway.scanFolderChunked('/music', (_) => true);
    await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
    await gateway.cancelActiveFolderScan();
    final result = await scan;
    expect(result.ok, isTrue);
    expect(result.wasCancelled, isTrue);
    expect(result.isComplete, isFalse);
    expect(
      calls.where(
        (call) => call.method == FileCacheMethod.acknowledgeFolderScanChunk,
      ),
      isEmpty,
    );
    expect(
      calls.where((call) => call.method == FileCacheMethod.cancelFolderScan),
      hasLength(1),
    );
  });

  test(
    'successive chunks acknowledge their own sequence after processing',
    () async {
      messenger.setMockStreamHandler(
        scanEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(true);
      });
      final handled = <String>[];
      final progress = <int>[];
      final scan = gateway.scanFolderChunked(
        '/music',
        (chunk) {
          handled.add(chunk.tracks.single.path);
          expect(progress.last, handled.length * 120);
          expect(
            calls.where(
              (call) =>
                  call.method == FileCacheMethod.acknowledgeFolderScanChunk,
            ),
            hasLength(handled.length - 1),
          );
          return true;
        },
        onProgress: (event) async {
          await Future<void>.delayed(Duration.zero);
          expect(event.total, 300);
          progress.add(event.processed);
        },
      );
      await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
      final args = Map<String, Object?>.from(calls.first.arguments as Map);
      for (var sequence = 1; sequence <= 2; sequence++) {
        await messenger.handlePlatformMessage(
          scanEvents.name,
          scanEvents.codec.encodeSuccessEnvelope({
            ...args,
            'eventType': 'chunk',
            'chunkSequence': sequence,
            'processed': sequence * 120,
            'total': 300,
            'tracks': [
              {'path': '/music/$sequence.mp3'},
            ],
          }),
          null,
        );
        await _waitForMethodCall(
          calls,
          FileCacheMethod.acknowledgeFolderScanChunk,
          sequence,
        );
        expect(calls.last.arguments, {
          'taskId': args['taskId'],
          'chunkSequence': sequence,
        });
      }
      await messenger.handlePlatformMessage(
        scanEvents.name,
        scanEvents.codec.encodeSuccessEnvelope({
          ...args,
          'eventType': 'completed',
          'complete': true,
        }),
        null,
      );
      expect((await scan).isComplete, isTrue);
      expect(progress, [120, 240]);
      expect(
        handled.map(PathMatcher.normalize),
        ['/music/1.mp3', '/music/2.mp3'].map(PathMatcher.normalize),
      );
    },
  );

  test('invalid chunk sequence stops scanning before processing', () async {
    messenger.setMockStreamHandler(
      scanEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(true);
    });
    var handled = false;
    final scan = gateway.scanFolderChunked('/music', (_) {
      handled = true;
      return true;
    });
    await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
    await messenger.handlePlatformMessage(
      scanEvents.name,
      scanEvents.codec.encodeSuccessEnvelope({
        ...Map<String, Object?>.from(calls.first.arguments as Map),
        'eventType': 'chunk',
        'chunkSequence': 2,
      }),
      null,
    );
    expect((await scan).errorCode, 'scan_protocol_error');
    expect(handled, isFalse);
    expect(
      calls.where(
        (call) => call.method == FileCacheMethod.acknowledgeFolderScanChunk,
      ),
      isEmpty,
    );
  });

  testWidgets('slow chunk processing pauses event inactivity timeout', (
    tester,
  ) async {
    messenger.setMockStreamHandler(
      scanEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(true);
    });
    final release = Completer<void>();
    var entered = false;
    final scan = gateway.scanFolderChunked('/music', (_) async {
      entered = true;
      await release.future;
      return true;
    });
    await tester.pump();
    final args = Map<String, Object?>.from(calls.first.arguments as Map);
    await messenger.handlePlatformMessage(
      scanEvents.name,
      scanEvents.codec.encodeSuccessEnvelope({
        ...args,
        'eventType': 'chunk',
        'chunkSequence': 1,
      }),
      null,
    );
    await tester.pump();
    expect(entered, isTrue);
    await tester.pump(const Duration(seconds: 121));
    expect(
      calls.where((call) => call.method == FileCacheMethod.cancelFolderScan),
      isEmpty,
    );
    release.complete();
    await tester.pump();
    await messenger.handlePlatformMessage(
      scanEvents.name,
      scanEvents.codec.encodeSuccessEnvelope({
        ...args,
        'eventType': 'completed',
        'complete': true,
      }),
      null,
    );
    expect((await _pumpFuture(tester, scan)).isComplete, isTrue);
  });

  test(
    'chunked scan fails and releases the active task when events close',
    () async {
      messenger.setMockStreamHandler(
        scanEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(true);
      });

      final firstScan = gateway.scanFolderChunked('/music', (_) => true);
      await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
      await messenger.handlePlatformMessage(scanEvents.name, null, null);
      final firstResult = await firstScan;

      expect(firstResult.errorCode, 'scan_event_closed');
      expect(
        calls.where((call) => call.method == FileCacheMethod.cancelFolderScan),
        hasLength(1),
      );

      final secondScan = gateway.scanFolderChunked('/music', (_) => true);
      await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 2);
      await messenger.handlePlatformMessage(scanEvents.name, null, null);
      expect((await secondScan).errorCode, 'scan_event_closed');
    },
  );

  test('collected scan fails when its event stream closes', () async {
    messenger.setMockStreamHandler(
      scanEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return success(true);
    });

    final scan = gateway.scanFolder('/music');
    await _waitForMethodCall(calls, FileCacheMethod.startFolderScan, 1);
    await messenger.handlePlatformMessage(scanEvents.name, null, null);

    expect((await scan).errorCode, 'scan_event_closed');
    expect(
      calls.where((call) => call.method == FileCacheMethod.cancelFolderScan),
      hasLength(1),
    );
  });

  testWidgets(
    'chunked scan times out after 120 seconds without a valid event',
    (tester) async {
      messenger.setMockStreamHandler(
        scanEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return success(true);
      });

      final scan = gateway.scanFolderChunked('/music', (_) => true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 121));
      await tester.pump();
      expect(
        calls.where((call) => call.method == FileCacheMethod.cancelFolderScan),
        hasLength(1),
      );
      final result = await _pumpFuture(tester, scan);

      expect(result.errorCode, 'scan_timeout');
      expect(
        calls.where((call) => call.method == FileCacheMethod.cancelFolderScan),
        hasLength(1),
      );
    },
  );

  test(
    'chunked scan preserves native failure codes instead of treating them as notSupported',
    () async {
      messenger.setMockStreamHandler(
        scanEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == FileCacheMethod.startFolderScan) {
          return <String, Object?>{
            'ok': false,
            'errorCode': 'permission_denied',
            'error': 'SAF grant missing',
          };
        }
        return success(null);
      });

      final result = await gateway.scanFolder('/music');

      expect(result.ok, isFalse);
      expect(result.notSupported, isFalse);
      expect(result.errorCode, 'permission_denied');
      expect(result.errorMessage, 'SAF grant missing');
      expect(
        calls.where((call) => call.method == FileCacheMethod.scanFolder),
        isEmpty,
      );
    },
  );

  test(
    'chunked scan reports scan_start_rejected when startFolderScan returns false',
    () async {
      messenger.setMockStreamHandler(
        scanEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == FileCacheMethod.startFolderScan) {
          return success(false);
        }
        return success(null);
      });

      final result = await gateway.scanFolder('/music');

      expect(result.ok, isFalse);
      expect(result.notSupported, isFalse);
      expect(result.errorCode, 'scan_start_rejected');
    },
  );

  test(
    'legacy scan preserves native failure code after chunked notSupported fallback',
    () async {
      messenger.setMockStreamHandler(
        scanEvents,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == FileCacheMethod.startFolderScan) {
          return <String, Object?>{
            'ok': false,
            'errorCode': 'notImplemented',
            'error': 'Chunked scan unavailable',
          };
        }
        if (call.method == FileCacheMethod.scanFolder) {
          return <String, Object?>{
            'ok': false,
            'errorCode': 'scan_io_error',
            'error': 'Storage unmounted',
          };
        }
        return success(null);
      });

      final result = await gateway.scanFolder('/music');

      expect(result.ok, isFalse);
      expect(result.notSupported, isFalse);
      expect(result.errorCode, 'scan_io_error');
      expect(result.errorMessage, 'Storage unmounted');
    },
  );

  test(
    'discoverWindowsWorkFiles scans texts and prioritized images in one traversal',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'windows_work_files_combined_',
      );
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final sub = Directory('${root.path}${Platform.pathSeparator}sub');
      await sub.create(recursive: true);
      final zebraImage = File('${root.path}${Platform.pathSeparator}z.png');
      final coverImage = File('${sub.path}${Platform.pathSeparator}cover.jpg');
      final scriptA = File('${root.path}${Platform.pathSeparator}a_readme.md');
      final scriptB = File('${sub.path}${Platform.pathSeparator}b_script.lrc');
      await zebraImage.writeAsBytes(const <int>[1, 2]);
      await coverImage.writeAsBytes(const <int>[3, 4, 5]);
      await scriptA.writeAsString('# Title');
      await scriptB.writeAsString('[00:01.00]Hello');

      final windowsGateway = FileCachePlatformGateway(isWindows: () => true);
      final discovered = await windowsGateway.discoverWindowsWorkFiles(
        root.path,
      );

      expect(
        discovered.images.map((item) => item.displayPath).toList(),
        <String>[coverImage.path, zebraImage.path],
      );
      expect(discovered.images.first.fileSizeBytes, 3);
      expect(
        discovered.texts.map((item) => item['relativePath']).toList(),
        <String>['a_readme.md', 'sub/b_script.lrc'],
      );
      expect(discovered.texts.first['name'], 'a_readme.md');

      await expectLater(
        () => gateway.discoverWindowsWorkFiles(root.path),
        throwsUnsupportedError,
      );
    },
  );
}

class _FailingDiscoveryDirectory extends Fake implements Directory {
  _FailingDiscoveryDirectory(this.failure);

  final FileSystemException failure;

  @override
  Future<bool> exists() async => true;

  @override
  bool existsSync() => true;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream<FileSystemEntity>.error(failure);

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => throw failure;
}

final class _FailingSubtitleBackupDeleteIO extends IOOverrides {
  _FailingSubtitleBackupDeleteIO({required this.onFailure});

  final void Function() onFailure;

  @override
  File createFile(String path) =>
      _FailingSubtitleBackupDeleteFile(super.createFile(path), onFailure);
}

final class _FailingSubtitleBackupDeleteFile implements File {
  _FailingSubtitleBackupDeleteFile(this._delegate, this._onFailure);

  final File _delegate;
  final void Function() _onFailure;

  @override
  String get path => _delegate.path;

  @override
  Directory get parent => _delegate.parent;

  @override
  Future<bool> exists() => _delegate.exists();

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => _delegate.writeAsBytes(bytes, mode: mode, flush: flush);

  @override
  Future<File> rename(String newPath) async => _FailingSubtitleBackupDeleteFile(
    await _delegate.rename(newPath),
    _onFailure,
  );

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    if (_delegate.path.endsWith('.bak')) {
      _onFailure();
      return Future<FileSystemEntity>.error(
        FileSystemException('Locked subtitle backup', _delegate.path),
      );
    }
    return _delegate.delete(recursive: recursive);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _waitForMethodCall(
  List<MethodCall> calls,
  String method,
  int count,
) async {
  while (calls.where((call) => call.method == method).length < count) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<T> _pumpFuture<T>(WidgetTester tester, Future<T> future) async {
  T? value;
  Object? error;
  StackTrace? stackTrace;
  var completed = false;
  unawaited(
    future.then(
      (result) {
        value = result;
        completed = true;
      },
      onError: (Object caught, StackTrace caughtStackTrace) {
        error = caught;
        stackTrace = caughtStackTrace;
        completed = true;
      },
    ),
  );
  while (!completed) {
    await tester.pump();
  }
  if (error != null) Error.throwWithStackTrace(error!, stackTrace!);
  return value as T;
}
