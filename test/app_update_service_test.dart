import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/features/settings/application/app_update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  const updateChannel = MethodChannel(UpdateChannel.name);
  late Directory tempDir;
  late HttpServer server;
  late List<int> payload;
  late AppUpdateService service;
  const assetName = 'DoujinAudio-android-arm64-test.apk';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('app_update_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          if (call.method == 'getTemporaryDirectory') return tempDir.path;
          return null;
        });
    payload = utf8.encode('verified update payload');
    service = AppUpdateService();
    AppCacheService.resetForTest(temporaryDirectories: () async => [tempDir]);
    AppCacheService.scheduledEnforceEnabled = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    service.dispose();
    AppCacheService.resetForTest();
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, null);
    await server.close(force: true);
    for (var attempt = 0; attempt < 10 && await tempDir.exists(); attempt++) {
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  });

  AppUpdateInfo info({String? checksumPath, String name = assetName}) {
    final base = 'http://${server.address.host}:${server.port}';
    return AppUpdateInfo(
      currentVersion: const AppVersionInfo(
        versionName: '1.0.0',
        buildNumber: 1,
      ),
      latestVersionName: '1.0.1',
      tagName: '1.0.1',
      assetName: name,
      assetUrl: '$base/update',
      checksumAssetUrl: checksumPath == null ? null : '$base/$checksumPath',
      releaseUrl: '$base/release',
      isUpdateAvailable: true,
    );
  }

  Map<String, dynamic> githubAsset(String name, {String? url}) =>
      <String, dynamic>{
        'name': name,
        'browser_download_url':
            url ?? 'https://github.com/example/releases/download/v0.13.0/$name',
      };

  Map<String, dynamic> githubRelease(
    String tagName, {
    bool draft = false,
    bool prerelease = false,
    List<Map<String, dynamic>> assets = const <Map<String, dynamic>>[],
  }) => <String, dynamic>{
    'tag_name': tagName,
    'name': 'Doujin Audio $tagName',
    'html_url': 'https://github.com/example/releases/tag/$tagName',
    'published_at': '2026-07-14T00:00:00Z',
    'draft': draft,
    'prerelease': prerelease,
    'assets': assets,
  };

  test('downloads update only after matching SHA-256 verification', () async {
    final firstProgress = Completer<void>();
    final progress = <double?>[];
    const firstChunkLength = 4;
    server.listen((request) async {
      if (request.uri.path == '/checksum') {
        request.response.write('${sha256.convert(payload)}  $assetName');
      } else {
        final response = request.response
          ..bufferOutput = false
          ..contentLength = payload.length;
        response.add(payload.sublist(0, firstChunkLength));
        await response.flush();
        await firstProgress.future.timeout(const Duration(seconds: 5));
        response.add(payload.sublist(firstChunkLength));
      }
      await request.response.close();
    });

    final file = await service.downloadUpdate(
      info(checksumPath: 'checksum'),
      onProgress: (value) {
        progress.add(value);
        if (!firstProgress.isCompleted) firstProgress.complete();
      },
    );

    expect(progress, [firstChunkLength / payload.length, 1]);
    expect(await file.readAsBytes(), payload);
    expect(File('${file.path}.part').existsSync(), isFalse);
  });

  test(
    'verified package survives maintenance after native installer returns',
    () async {
      AppCacheService.scheduledEnforceEnabled = true;
      await AppCacheService.setMaxCacheBytes(1, enforceImmediately: false);
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            updateChannel,
            (_) async => {
              'ok': true,
              'value': {'ok': true, 'needsPermission': false},
            },
          );
      final file = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      expect((await service.installUpdate(file)).ok, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      await AppCacheService.enforceLimit();
      expect(await file.readAsBytes(), payload);
      expect(await AppCacheService.clearTemporaryCaches(), 0);
      service.dispose();
      await AppCacheService.clearTemporaryCaches();
      expect(await file.exists(), isFalse);
    },
  );

  test(
    'permission retry retains the package and terminal failure releases it',
    () async {
      await AppCacheService.setMaxCacheBytes(1, enforceImmediately: false);
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            updateChannel,
            (_) async => {
              'ok': true,
              'value': {'ok': false, 'needsPermission': ++calls == 1},
            },
          );
      final file = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      expect((await service.installUpdate(file)).needsPermission, isTrue);
      await AppCacheService.enforceLimit();
      expect(await file.exists(), isTrue);
      expect((await service.installUpdate(file)).ok, isFalse);
      await AppCacheService.clearTemporaryCaches();
      expect(await file.exists(), isFalse);
    },
  );

  test('Android rechecks the APK before retrying installation', () async {
    service.dispose();
    service = AppUpdateService(isWindows: false);
    server.listen((request) async {
      if (request.uri.path == '/checksum') {
        request.response.write('${sha256.convert(payload)}  $assetName');
      } else {
        request.response.add(payload);
      }
      await request.response.close();
    });
    var launches = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          expect(call.method, 'installApk');
          launches++;
          return {
            'ok': true,
            'value': {'ok': false, 'needsPermission': true},
          };
        });
    final file = await service.downloadUpdate(
      info(checksumPath: 'checksum'),
      onProgress: (_) {},
    );
    expect((await service.installUpdate(file)).needsPermission, isTrue);

    await file.writeAsString('damaged after download');
    final result = await service.installUpdate(file);

    expect(result.ok, isFalse);
    expect(result.needsPermission, isFalse);
    expect(launches, 1);
  });

  test(
    'failed replacement keeps the previous verified package leased',
    () async {
      await AppCacheService.setMaxCacheBytes(1, enforceImmediately: false);
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
        } else if (request.uri.path == '/bad-checksum') {
          request.response.write('${'0' * 64}  next.apk');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      final file = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      await expectLater(
        service.downloadUpdate(
          info(checksumPath: 'bad-checksum', name: 'next.apk'),
          onProgress: (_) {},
        ),
        throwsFormatException,
      );
      await AppCacheService.enforceLimit();
      expect(await file.readAsBytes(), payload);
      service.releaseDownloadedUpdate(file);
      await AppCacheService.clearTemporaryCaches();
      expect(await file.exists(), isFalse);
    },
  );

  test(
    'replacement retains only latest package without dropping an active install',
    () async {
      await AppCacheService.setMaxCacheBytes(1, enforceImmediately: false);
      server.listen((request) async {
        if (request.uri.path == '/checksum' ||
            request.uri.path == '/next-checksum') {
          final name = request.uri.path == '/checksum' ? assetName : 'next.apk';
          request.response.write('${sha256.convert(payload)}  $name');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      final entered = Completer<void>();
      final finish = Completer<void>();
      var launches = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(updateChannel, (_) async {
            launches++;
            entered.complete();
            await finish.future;
            return {
              'ok': true,
              'value': {'ok': true, 'needsPermission': false},
            };
          });
      final first = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      final install = service.installUpdate(first);
      final duplicate = service.installUpdate(first);
      await entered.future;
      final next = await service.downloadUpdate(
        info(checksumPath: 'next-checksum', name: 'next.apk'),
        onProgress: (_) {},
      );
      await AppCacheService.clearTemporaryCaches();
      expect(await first.exists(), isTrue);
      expect(await next.exists(), isTrue);
      finish.complete();
      expect((await install).ok, isTrue);
      expect((await duplicate).ok, isTrue);
      expect(launches, 1);
      await AppCacheService.clearTemporaryCaches();
      expect(await first.exists(), isFalse);
      expect(await next.exists(), isTrue);
    },
  );

  test('cancel stops a streaming update, removes partial data and allows retry', () async {
    var attempts = 0;
    server.listen((request) async {
      if (request.uri.path == '/checksum') {
        request.response.write('${sha256.convert(payload)}  $assetName');
      } else {
        request.response.contentLength = payload.length;
        if (++attempts == 1) {
          request.response.bufferOutput = false;
          request.response.add(payload.take(4).toList());
          await request.response.flush();
          return;
        }
        request.response.add(payload);
      }
      await request.response.close();
    });
    final update = info(checksumPath: 'checksum');
    final started = Completer<void>();
    final download = service.downloadUpdate(update, onProgress: (progress) {
      if (progress != null && progress > 0 && progress < 1) started.complete();
    });
    final failure = expectLater(
      download,
      throwsA(isA<AppUpdateDownloadCancelledException>()),
    );
    try {
      await started.future.timeout(const Duration(seconds: 5));
    } finally {
      service.cancelDownload();
    }
    await failure.timeout(const Duration(seconds: 5));
    expect(Directory('${tempDir.path}/updates').listSync(), isEmpty);
    final file = await service.downloadUpdate(update, onProgress: (_) {});
    expect(await file.readAsBytes(), payload);
  });

  test('malformed and mismatched checksum manifests throw AppUpdateChecksumException', () {
    expect(
      () => AppUpdateService.parseExpectedChecksum('not-a-hash', assetName),
      throwsA(isA<AppUpdateChecksumException>()),
    );
    expect(
      () => AppUpdateService.parseExpectedChecksum(
        '${sha256.convert(payload)}  other-asset.apk',
        assetName,
      ),
      throwsA(isA<AppUpdateChecksumException>()),
    );
  });

  test('cancel rejects concurrent callers and allows queued different-identity download', () async {
    final firstEntered = Completer<void>();
    final secondPayload = utf8.encode('second-update-binary');
    var downloadRequest = 0;
    server.listen((request) async {
      if (request.uri.path == '/checksum-1') {
        request.response.write('${sha256.convert(payload)}  $assetName');
      } else if (request.uri.path == '/checksum-2') {
        request.response.write('${sha256.convert(secondPayload)}  next.apk');
      } else if (++downloadRequest == 1) {
        request.response.contentLength = payload.length;
        request.response.bufferOutput = false;
        request.response.add(payload.take(2).toList());
        await request.response.flush();
        if (!firstEntered.isCompleted) firstEntered.complete();
        return;
      } else {
        request.response.contentLength = secondPayload.length;
        request.response.add(secondPayload);
      }
      await request.response.close();
    });
    final firstUpdate = info(checksumPath: 'checksum-1');
    final secondUpdate = info(checksumPath: 'checksum-2', name: 'next.apk');
    final callerA = service.downloadUpdate(firstUpdate, onProgress: (_) {});
    final callerB = service.downloadUpdate(firstUpdate, onProgress: (_) {});
    final queuedNext = service.downloadUpdate(secondUpdate, onProgress: (_) {});
    final expectA = expectLater(
      callerA,
      throwsA(isA<AppUpdateDownloadCancelledException>()),
    );
    final expectB = expectLater(
      callerB,
      throwsA(isA<AppUpdateDownloadCancelledException>()),
    );
    await firstEntered.future.timeout(const Duration(seconds: 5));
    service.cancelDownload();
    await Future.wait([expectA, expectB]);
    final nextFile = await queuedNext.timeout(const Duration(seconds: 5));
    expect(await nextFile.readAsBytes(), secondPayload);
  });

  test(
    'dispose cancels an active download without retaining partial files',
    () async {
      final entered = Completer<void>();
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
          await request.response.close();
        } else {
          entered.complete();
        }
      });
      final download = service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      final failure = expectLater(download, throwsA(isA<Exception>()));
      await entered.future;
      service.dispose();
      await failure;
      expect(Directory('${tempDir.path}/updates').listSync(), isEmpty);
      await expectLater(
        service.downloadUpdate(
          info(checksumPath: 'checksum'),
          onProgress: (_) {},
        ),
        throwsStateError,
      );
    },
  );

  test(
    'completion callback disposal cannot retain a finished package',
    () async {
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      var disposedOnCompletion = false;
      await expectLater(
        service.downloadUpdate(
          info(checksumPath: 'checksum'),
          onProgress: (progress) {
            if (progress == 1 &&
                File('${tempDir.path}/updates/$assetName').existsSync()) {
              disposedOnCompletion = true;
              service.dispose();
            }
          },
        ),
        throwsStateError,
      );
      expect(disposedOnCompletion, isTrue);
      expect(Directory('${tempDir.path}/updates').listSync(), isEmpty);
    },
  );

  test(
    'same package is reverified and reused during an active install',
    () async {
      var requests = 0;
      var assetRequests = 0;
      server.listen((request) async {
        requests++;
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
        } else {
          assetRequests++;
          request.response.add(payload);
        }
        await request.response.close();
      });
      final entered = Completer<void>();
      final finish = Completer<void>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(updateChannel, (_) async {
            entered.complete();
            await finish.future;
            return {
              'ok': true,
              'value': {'ok': true, 'needsPermission': false},
            };
          });
      final first = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      final install = service.installUpdate(first);
      await entered.future;
      final reused = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      expect(reused.path, first.path);
      expect(await first.readAsBytes(), payload);
      expect(requests, 3);
      expect(assetRequests, 1);
      finish.complete();
      expect((await install).ok, isTrue);
      await AppCacheService.clearTemporaryCaches();
      expect(await first.exists(), isTrue);
    },
  );

  test(
    'changed same-path package cannot overwrite an active install',
    () async {
      var changed = false;
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          final checksum = changed
              ? sha256.convert([1, 2, 3])
              : sha256.convert(payload);
          request.response.write('$checksum  $assetName');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      final entered = Completer<void>();
      final finish = Completer<void>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(updateChannel, (_) async {
            entered.complete();
            await finish.future;
            return {
              'ok': true,
              'value': {'ok': true, 'needsPermission': false},
            };
          });
      final first = await service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      final install = service.installUpdate(first);
      await entered.future;
      changed = true;
      await expectLater(
        service.downloadUpdate(
          info(checksumPath: 'checksum'),
          onProgress: (_) {},
        ),
        throwsStateError,
      );
      expect(await first.readAsBytes(), payload);
      await AppCacheService.clearTemporaryCaches();
      expect(await first.exists(), isTrue);
      finish.complete();
      expect((await install).ok, isTrue);
    },
  );

  test(
    'install cannot open a path while a replacement download is writing',
    () async {
      final entered = Completer<void>();
      final finish = Completer<void>();
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $assetName');
        } else {
          entered.complete();
          await finish.future;
          request.response.add(payload);
        }
        await request.response.close();
      });
      final download = service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: (_) {},
      );
      await entered.future;
      await expectLater(
        service.installUpdate(File('${tempDir.path}/updates/$assetName')),
        throwsStateError,
      );
      finish.complete();
      expect(await (await download).readAsBytes(), payload);
    },
  );

  test('Windows release selects exact installer and its checksum', () {
    const exe = 'DoujinAudio-windows-x64-v1.0.1-setup.exe';
    final result = AppUpdateService.buildUpdateInfoForTesting(
      currentVersion: const AppVersionInfo(
        versionName: '1.0.0',
        buildNumber: 1,
        platform: 'windows',
      ),
      tagName: 'v1.0.1',
      releaseUrl: 'https://github.com/example/releases/v1.0.1',
      assets: [
        githubAsset('DoujinAudio-android-universal-v1.0.1.apk'),
        githubAsset(exe),
        githubAsset('$exe.sha256'),
      ],
    );
    expect(result.assetName, exe);
    expect(result.canDownload, true);
  });

  test('Windows refuses unverified installer without native launch', () async {
    var launches = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          launches++;
          return {'ok': true};
        });
    final file = await File(
      '${tempDir.path}/unverified.exe',
    ).writeAsBytes(payload);
    final result = await AppUpdateService(isWindows: true).installUpdate(file);
    expect(result.ok, false);
    expect(launches, 0);
  });

  test(
    'Windows keeps exe extension and rechecks installer before launch',
    () async {
      const exe = 'DoujinAudio-windows-x64-v1.0.1-setup.exe';
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(payload)}  $exe');
        } else {
          request.response.add(payload);
        }
        await request.response.close();
      });
      var launches = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(updateChannel, (call) async {
            expect(call.method, 'installWindowsUpdate');
            launches++;
            return {
              'ok': true,
              'value': {'ok': true, 'needsPermission': false},
            };
          });
      final base = 'http://${server.address.host}:${server.port}';
      final windowsService = AppUpdateService(
        isWindows: true,
        temporaryDirectoryProvider: () async => tempDir,
      );
      final file = await windowsService.downloadUpdate(
        AppUpdateInfo(
          currentVersion: const AppVersionInfo(
            versionName: '1.0.0',
            buildNumber: 1,
            platform: 'windows',
          ),
          latestVersionName: '1.0.1',
          tagName: 'v1.0.1',
          assetName: exe,
          assetUrl: '$base/update',
          checksumAssetUrl: '$base/checksum',
          releaseUrl: '$base/release',
          isUpdateAvailable: true,
        ),
        onProgress: (_) {},
      );
      expect(file.path.endsWith('.exe'), true);
      expect((await windowsService.installUpdate(file)).ok, true);
      expect(launches, 1);
      final originalStat = await file.stat();
      await file.writeAsBytes([...payload]..[0] ^= 1);
      await file.setLastModified(originalStat.modified);
      expect(await file.length(), originalStat.size);
      expect(await file.lastModified(), originalStat.modified);
      expect((await windowsService.installUpdate(file)).ok, false);
      expect(launches, 1);
    },
  );

  test('concurrent callers share one update download', () async {
    var assetRequests = 0;
    server.listen((request) async {
      if (request.uri.path == '/checksum') {
        request.response.write('${sha256.convert(payload)}  $assetName');
      } else {
        assetRequests++;
        await Future<void>.delayed(const Duration(milliseconds: 80));
        request.response.add(payload);
      }
      await request.response.close();
    });

    final first = service.downloadUpdate(
      info(checksumPath: 'checksum'),
      onProgress: (_) {},
    );
    final second = service.downloadUpdate(
      info(checksumPath: 'checksum'),
      onProgress: (_) {},
    );
    final files = await Future.wait(<Future<File>>[first, second]);

    expect(assetRequests, 1);
    expect(files.first.path, files.last.path);
    expect(await files.first.readAsBytes(), payload);
  });

  test('refuses update without checksum asset', () async {
    await expectLater(
      service.downloadUpdate(info(), onProgress: (_) {}),
      throwsFormatException,
    );
    final updatesDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}updates',
    );
    expect(
      updatesDir.existsSync()
          ? updatesDir.listSync().whereType<File>()
          : const Iterable<File>.empty(),
      isEmpty,
    );
  });

  test('deletes partial update when checksum does not match', () async {
    server.listen((request) async {
      if (request.uri.path == '/checksum') {
        request.response.write('${'0' * 64}  $assetName');
      } else {
        request.response
          ..contentLength = payload.length
          ..add(payload);
      }
      await request.response.close();
    });

    final progress = <double?>[];
    await expectLater(
      service.downloadUpdate(
        info(checksumPath: 'checksum'),
        onProgress: progress.add,
      ),
      throwsA(isA<AppUpdateChecksumException>()),
    );
    expect(progress, isNot(contains(1)));
    expect(
      Directory(
        '${tempDir.path}${Platform.pathSeparator}updates',
      ).listSync().whereType<File>(),
      isEmpty,
    );
  });

  test('rejects checksum that names a different asset', () {
    expect(
      () => AppUpdateService.parseExpectedChecksum(
        '${'a' * 64}  another.apk',
        assetName,
      ),
      throwsFormatException,
    );
  });

  test('stable channel selects newer stable releases', () {
    final selected = AppUpdateService.selectCompatibleReleaseForTesting(
      <Map<String, dynamic>>[
        githubRelease('v0.12.4'),
        githubRelease('v0.13.0-rc.1', prerelease: true),
        githubRelease('v0.13.0'),
      ],
      const AppVersionInfo(versionName: '0.12.4', buildNumber: 1204),
    );

    expect(selected?['tag_name'], 'v0.13.0');
  });

  test('stable channel allows updates across major versions', () {
    final selected = AppUpdateService.selectCompatibleReleaseForTesting(
      <Map<String, dynamic>>[githubRelease('v1.0.0'), githubRelease('v0.14.3')],
      const AppVersionInfo(versionName: '0.14.2', buildNumber: 1402),
    );

    expect(selected?['tag_name'], 'v1.0.0');
  });

  test('stable channel ignores prereleases', () {
    final selected = AppUpdateService.selectCompatibleReleaseForTesting(
      <Map<String, dynamic>>[
        githubRelease('v0.13.1-rc.1', prerelease: true),
        githubRelease('v0.13.0'),
      ],
      const AppVersionInfo(versionName: '0.12.4', buildNumber: 1204),
    );

    expect(selected?['tag_name'], 'v0.13.0');
  });

  test('prerelease clients can select newer prereleases', () {
    final selected = AppUpdateService.selectCompatibleReleaseForTesting(
      <Map<String, dynamic>>[
        githubRelease('v1.0.0-rc.2', prerelease: true),
        githubRelease('v0.14.2'),
      ],
      const AppVersionInfo(versionName: '1.0.0-rc.1', buildNumber: 1500),
    );

    expect(selected?['tag_name'], 'v1.0.0-rc.2');
  });

  test('checkLatest fails when the current version is unavailable', () async {
    var requestCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          throw PlatformException(code: 'version_unavailable');
        });
    server.listen((request) async {
      requestCount++;
      request.response.statusCode = HttpStatus.ok;
      await request.response.close();
    });

    await expectLater(service.checkLatest(), throwsFormatException);

    expect(requestCount, 0);
  });

  test('release parser ignores malformed rows before version selection', () {
    final selected = AppUpdateService.selectCompatibleReleaseForTesting(
      <Map<String, dynamic>>[
        githubRelease('v0.13.4')..remove('assets'),
        <String, dynamic>{...githubRelease('v0.13.3'), 'draft': 'false'},
        <String, dynamic>{...githubRelease('v0.13.2'), 'html_url': 'not-a-url'},
        <String, dynamic>{
          ...githubRelease('v0.13.1'),
          'published_at': 'not-a-date',
        },
        githubRelease('v0.13.0'),
      ],
      const AppVersionInfo(versionName: '0.12.4', buildNumber: 1204),
    );

    expect(selected?['tag_name'], 'v0.13.0');
  });

  test('release selection ignores drafts and sorts valid versions', () {
    final selected = AppUpdateService.selectCompatibleReleaseForTesting(
      <Map<String, dynamic>>[
        githubRelease('v0.13.1', draft: true),
        githubRelease('v0.13.0'),
        githubRelease('v0.12.9'),
      ],
      const AppVersionInfo(versionName: '0.12.4', buildNumber: 1204),
    );

    expect(selected?['tag_name'], 'v0.13.0');
  });

  test('Android updater falls back to universal without ABI metadata', () {
    final selected =
        AppUpdateService.selectApkAssetForTesting(<Map<String, dynamic>>[
          githubAsset('DoujinAudio-android-arm64-v0.13.0.apk'),
          githubAsset('DoujinAudio-android-armv7-v0.13.0.apk'),
          githubAsset('DoujinAudio-android-x64-v0.13.0.apk'),
          githubAsset('DoujinAudio-android-universal-v0.13.0.apk'),
        ]);

    expect(selected?['name'], 'DoujinAudio-android-universal-v0.13.0.apk');
    expect(
      AppUpdateService.selectApkAssetForTesting(<Map<String, dynamic>>[
        githubAsset('DoujinAudio-android-arm64-v0.13.0.apk'),
        githubAsset('DoujinAudio-android-armv7-v0.13.0.apk'),
      ]),
      isNull,
    );
  });

  test('Android updater selects the APK matching the device ABI', () {
    final assets = <Map<String, dynamic>>[
      githubAsset('DoujinAudio-android-arm64-v0.13.0.apk'),
      githubAsset('DoujinAudio-android-armv7-v0.13.0.apk'),
      githubAsset('DoujinAudio-android-x64-v0.13.0.apk'),
      githubAsset('DoujinAudio-android-universal-v0.13.0.apk'),
    ];

    expect(
      AppUpdateService.selectApkAssetForTesting(
        assets,
        androidAssetVariant: 'arm64',
      )?['name'],
      'DoujinAudio-android-arm64-v0.13.0.apk',
    );
    expect(
      AppUpdateService.selectApkAssetForTesting(
        assets,
        androidAssetVariant: 'armv7',
      )?['name'],
      'DoujinAudio-android-armv7-v0.13.0.apk',
    );
    expect(
      AppUpdateService.selectApkAssetForTesting(
        assets,
        androidAssetVariant: 'x64',
      )?['name'],
      'DoujinAudio-android-x64-v0.13.0.apk',
    );
  });

  test('unknown Android ABI falls back to the universal APK', () {
    final selected =
        AppUpdateService.selectApkAssetForTesting(<Map<String, dynamic>>[
          githubAsset('DoujinAudio-android-arm64-v0.13.0.apk'),
          githubAsset('DoujinAudio-android-universal-v0.13.0.apk'),
        ], androidAssetVariant: 'unknown');

    expect(selected?['name'], 'DoujinAudio-android-universal-v0.13.0.apk');
  });

  test('asset selection ignores missing, mistyped, and invalid URLs', () {
    final selected = AppUpdateService.selectApkAssetForTesting(
      <Map<String, dynamic>>[
        {'name': 'DoujinAudio-android-universal-v0.13.2.apk'},
        {'name': 42, 'browser_download_url': 'https://example.test/bad.apk'},
        {
          'name': 'DoujinAudio-android-universal-v0.13.1.apk',
          'browser_download_url': 'file:///tmp/update.apk',
        },
        githubAsset('DoujinAudio-android-universal-v0.13.0.apk'),
      ],
    );

    expect(selected?['name'], 'DoujinAudio-android-universal-v0.13.0.apk');
  });

  test('Android asset selection matches release tag when older APK is listed first', () {
    final selected = AppUpdateService.selectApkAssetForTesting(
      <Map<String, dynamic>>[
        githubAsset('DoujinAudio-android-arm64-v1.0.0.apk'),
        githubAsset('DoujinAudio-android-arm64-v1.1.0.apk'),
      ],
      androidAssetVariant: 'arm64',
      tagName: 'v1.1.0',
    );

    expect(selected?['name'], 'DoujinAudio-android-arm64-v1.1.0.apk');
  });

  test('expanded release HTML produces typed, de-duplicated assets', () {
    final assets = AppUpdateService.parseExpandedReleaseAssetsForTesting('''
      <a href="/example/releases/download/v0.13.0/DoujinAudio-android-universal-v0.13.0.apk?download=1&amp;source=expanded">apk</a>
      <a href="/example/releases/download/v0.13.0/DoujinAudio-android-universal-v0.13.0.apk?download=1&amp;source=expanded">duplicate</a>
      <a href="/example/releases/download/v0.13.0/DoujinAudio-android-universal-v0.13.0.apk.sha256">checksum</a>
      <a href="/example/releases/download/v0.13.0/invalid%zz.apk">invalid encoding</a>
      <a href="/example/not-a-release-asset">ignored</a>
    ''');

    expect(assets, hasLength(2));
    expect(
      assets.map((asset) => asset['name']),
      containsAll(<String>[
        'DoujinAudio-android-universal-v0.13.0.apk',
        'DoujinAudio-android-universal-v0.13.0.apk.sha256',
      ]),
    );
    expect(
      assets.first['browser_download_url'],
      contains('download=1&source=expanded'),
    );
  });

  test('API failure falls back through release HTML and expanded assets', () async {
    final origin = Uri.parse('http://${server.address.host}:${server.port}');
    HttpOverrides.global = _RewritingHttpOverrides(origin);
    final requestedPaths = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          expect(call.method, UpdateMethod.getAppVersion);
          return <String, Object?>{
            'ok': true,
            'value': <String, Object?>{
              'versionName': '0.12.4',
              'buildNumber': 1204,
            },
          };
        });
    server.listen((request) async {
      requestedPaths.add(request.uri.path);
      switch (request.uri.path) {
        case '/repos/${AppUpdateService.owner}/${AppUpdateService.repo}/releases':
          request.response.statusCode = HttpStatus.internalServerError;
        case '/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/latest':
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/tag/v0.13.0',
          );
        case '/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/expanded_assets/v0.13.0':
          request.response.write('''
            <a href="/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/download/v0.13.0/DoujinAudio-android-universal-v0.13.0.apk">apk</a>
            <a href="/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/download/v0.13.0/DoujinAudio-android-universal-v0.13.0.apk.sha256">apk checksum</a>
          ''');
        default:
          request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });

    final result = await service.checkLatest();

    expect(result.status, AppUpdateStatus.updateAvailable);
    expect(result.latestVersionName, '0.13.0');
    expect(result.canDownload, isTrue);
    expect(
      requestedPaths,
      containsAllInOrder(<String>[
        '/repos/${AppUpdateService.owner}/${AppUpdateService.repo}/releases',
        '/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/latest',
        '/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/expanded_assets/v0.13.0',
      ]),
    );
  });

  test('update info reports missing asset and missing checksum states', () {
    const current = AppVersionInfo(
      versionName: '0.12.4',
      buildNumber: 1204,
      androidAssetVariant: 'arm64',
    );
    const releaseUrl =
        'https://github.com/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/tag/v0.13.0';
    final noAsset = AppUpdateService.buildUpdateInfoForTesting(
      currentVersion: current,
      tagName: 'v0.13.0',
      releaseUrl: releaseUrl,
      assets: const <Map<String, dynamic>>[],
    );
    expect(noAsset.status, AppUpdateStatus.missingAsset);
    expect(noAsset.isUpdateAvailable, isFalse);

    const platformAssetName = 'DoujinAudio-android-arm64-v0.13.0.apk';
    final missingChecksum = AppUpdateService.buildUpdateInfoForTesting(
      currentVersion: current,
      tagName: 'v0.13.0',
      releaseUrl: releaseUrl,
      assets: <Map<String, dynamic>>[
        {
          'name': platformAssetName,
          'browser_download_url':
              'https://github.com/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/download/v0.13.0/$platformAssetName',
        },
      ],
    );
    expect(missingChecksum.status, AppUpdateStatus.missingChecksum);
    expect(missingChecksum.isUpdateAvailable, isFalse);

    for (final localVersion in ['0.13.0', '0.14.0']) {
      final upToDateWithoutAssets = AppUpdateService.buildUpdateInfoForTesting(
        currentVersion: AppVersionInfo(
          versionName: localVersion,
          buildNumber: 1300,
          androidAssetVariant: 'arm64',
        ),
        tagName: 'v0.13.0',
        releaseUrl: releaseUrl,
        assets: const <Map<String, dynamic>>[],
      );
      expect(upToDateWithoutAssets.status, AppUpdateStatus.upToDate);
      expect(upToDateWithoutAssets.isUpdateAvailable, isFalse);
    }

    final ready = AppUpdateService.buildUpdateInfoForTesting(
      currentVersion: current,
      tagName: 'v0.13.0',
      releaseUrl: releaseUrl,
      assets: <Map<String, dynamic>>[
        {
          'name': platformAssetName,
          'browser_download_url':
              'https://objects.githubusercontent.com/assets/$platformAssetName',
        },
        {
          'name': '$platformAssetName.sha256',
          'browser_download_url':
              'https://release-assets.githubusercontent.com/assets/$platformAssetName.sha256',
        },
      ],
    );
    expect(ready.status, AppUpdateStatus.updateAvailable);
    expect(ready.canDownload, isTrue);
  });

  test('GitHub URL validation enforces HTTPS and trusted GitHub hosts', () {
    final selected = AppUpdateService.selectApkAssetForTesting(
      <Map<String, dynamic>>[
        {
          'name': 'DoujinAudio-android-universal-v0.13.4.apk',
          'browser_download_url':
              'http://github.com/example/releases/download/v0.13.4/a.apk',
        },
        {
          'name': 'DoujinAudio-android-universal-v0.13.3.apk',
          'browser_download_url':
              'https://evil.example/releases/download/v0.13.3/a.apk',
        },
        {
          'name': 'DoujinAudio-android-universal-v0.13.2.apk',
          'browser_download_url':
              'https://github.com.evil.example/releases/download/v0.13.2/a.apk',
        },
        {
          'name': 'DoujinAudio-android-universal-v0.13.1.apk',
          'browser_download_url':
              'https://user:pass@github.com/example/releases/download/v0.13.1/a.apk',
        },
        {
          'name': 'DoujinAudio-android-universal-v0.13.0.apk',
          'browser_download_url':
              'https://objects.githubusercontent.com/release/DoujinAudio-android-universal-v0.13.0.apk',
        },
      ],
    );
    expect(selected?['name'], 'DoujinAudio-android-universal-v0.13.0.apk');

    expect(
      () => AppUpdateService.buildUpdateInfoForTesting(
        currentVersion: const AppVersionInfo(
          versionName: '0.12.4',
          buildNumber: 1204,
        ),
        tagName: 'v0.13.0',
        releaseUrl: 'https://evil.example/releases/tag/v0.13.0',
        assets: const <Map<String, dynamic>>[],
      ),
      throwsArgumentError,
    );

    final expanded = AppUpdateService.parseExpandedReleaseAssetsForTesting('''
      <a href="https://evil.example/foo/releases/download/v0.13.0/bad.apk">bad</a>
      <a href="http://github.com/foo/releases/download/v0.13.0/insecure.apk">insecure</a>
      <a href="/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/download/v0.13.0/good.apk">good</a>
    ''');
    expect(expanded.map((asset) => asset['name']), <String>['good.apk']);
  });

  test(
    'latest release redirect rejects targets outside the configured repository',
    () async {
      final origin = Uri.parse('http://${server.address.host}:${server.port}');
      HttpOverrides.global = _RewritingHttpOverrides(origin);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(updateChannel, (call) async {
            return <String, Object?>{
              'ok': true,
              'value': <String, Object?>{
                'versionName': '0.12.4',
                'buildNumber': 1204,
              },
            };
          });
      var redirectTarget = 'https://evil.example/releases/tag/v9.9.9';
      server.listen((request) async {
        switch (request.uri.path) {
          case '/repos/${AppUpdateService.owner}/${AppUpdateService.repo}/releases':
            request.response.statusCode = HttpStatus.internalServerError;
          case '/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/latest':
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set(
              HttpHeaders.locationHeader,
              redirectTarget,
            );
          default:
            request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      await expectLater(service.checkLatest(), throwsA(isA<HttpException>()));

      redirectTarget = 'https://github.com/other/repo/releases/tag/v9.9.9';
      await expectLater(service.checkLatest(), throwsA(isA<HttpException>()));

      redirectTarget =
          'http://github.com/${AppUpdateService.owner}/${AppUpdateService.repo}/releases/tag/v9.9.9';
      await expectLater(service.checkLatest(), throwsA(isA<HttpException>()));
    },
  );

  test(
    'downloadUpdate aborts and cleans up when payload exceeds maximum byte limit',
    () async {
      final oversized = List<int>.filled(64, 0x41);
      final limitedService = AppUpdateService(
        temporaryDirectoryProvider: () async => tempDir,
        maxDownloadBytes: 16,
      );
      addTearDown(limitedService.dispose);
      server.listen((request) async {
        if (request.uri.path == '/checksum') {
          request.response.write('${sha256.convert(oversized)}  $assetName');
        } else {
          // Omit Content-Length to exercise streaming byte limit enforcement.
          request.response.bufferOutput = false;
          request.response.add(oversized.sublist(0, 10));
          await request.response.flush();
          request.response.add(oversized.sublist(10));
        }
        await request.response.close();
      });

      await expectLater(
        limitedService.downloadUpdate(
          info(checksumPath: 'checksum'),
          onProgress: (_) {},
        ),
        throwsA(isA<HttpException>()),
      );
      expect(
        Directory('${tempDir.path}${Platform.pathSeparator}updates').listSync(),
        isEmpty,
      );
    },
  );

  test('canInstallUnknownApps fails closed on native Android errors', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          expect(call.method, UpdateMethod.canInstallUnknownApps);
          return <String, Object?>{'ok': false, 'code': 'failed'};
        });
    final androidService = AppUpdateService(isAndroid: true, isWindows: false);
    addTearDown(androidService.dispose);

    expect(await androidService.canInstallUnknownApps(), isFalse);
  });
}

final class _RewritingHttpOverrides extends HttpOverrides {
  _RewritingHttpOverrides(this.origin);

  final Uri origin;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _RewritingHttpClient(super.createHttpClient(context), origin);
  }
}

final class _RewritingHttpClient implements HttpClient {
  _RewritingHttpClient(this._delegate, this._origin);

  final HttpClient _delegate;
  final Uri _origin;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    return _delegate.getUrl(
      _origin.replace(path: url.path, query: url.hasQuery ? url.query : null),
    );
  }

  @override
  void close({bool force = false}) => _delegate.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
