import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_download.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/dlsite_metadata.dart';
import 'package:doujin_audio/core/persistence/json_document_store.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_internal_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_serialization.dart';
import 'package:doujin_audio/features/asmr/application/asmr_work_content_mapping.dart';
import 'package:doujin_audio/features/library/data/audio_detail_json_codec.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as path;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final selectSingleFile in [false, true]) {
    test('Japanese download writes no site folder with '
        '${selectSingleFile ? "single file" : "whole folder"} selection', () async {
      final root = await Directory.systemTemp.createTemp('jp_flat_download_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.contentLength = 3;
        request.response.add([1, 2, 3]);
        await request.response.close();
      });
      final manager = AsmrDownloadManager(
        persistTasks: false,
        stagingDirectoryProvider: () async => root,
      );
      try {
        final work = AsmrWork.fromJson({
          'id': 42,
          'title': 'Japanese work',
          // A fallback tree may come from Japanese ASMR before its resource
          // is associated with the catalog work.
          if (!selectSingleFile)
            'resources': const [
              {'source': 'japaneseAsmr', 'id': 42, 'code': '', 'pageUrl': ''},
            ],
        });
        final tree = AsmrTrackFile.fromJson({
          'type': 'folder',
          'title': 'japaneseasmr.com',
          'children': [
            {
              'type': 'folder',
              'title': 'Disc 1',
              'children': [
                {
                  'type': 'audio',
                  'title': '01.mp3',
                  'size': 3,
                  'mediaDownloadUrl': 'http://127.0.0.1:${server.port}/01.mp3',
                },
                if (!selectSingleFile)
                  {
                    'type': 'text',
                    'title': 'Notes.txt',
                    'size': 3,
                    'mediaDownloadUrl': 'http://127.0.0.1:${server.port}/Notes.txt',
                  },
              ],
            },
          ],
        });
        await manager.startDownload(
          work: work,
          selectedRoots: [
            selectSingleFile ? tree.children.single.children.single : tree,
          ],
          destinationRoot: root.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          saveCover: false,
          customWorkFolderName: '作品 空格',
        );
        await _waitForTaskStatus(
          manager,
          42,
          AsmrDownloadTaskStatus.completed,
          workKey: work.workKey,
        );
        final task = manager.getTask(work.workKey)!;
        expect(task.completedFilePaths, {
          'Disc 1/01.mp3',
          if (!selectSingleFile) 'Disc 1/Notes.txt',
        });
        expect(
          await File(path.join(task.workRootPath, 'Disc 1', '01.mp3'))
              .readAsBytes(),
          [1, 2, 3],
        );
        expect(
          await Directory(path.join(task.workRootPath, 'japaneseasmr.com'))
              .exists(),
          isFalse,
        );
        if (!selectSingleFile) {
          final textFiles = collectAsmrWorkTextFiles(
            [tree],
            downloadManager: manager,
            workKey: work.workKey,
          );
          expect(
            textFiles.single.path,
            path.join(task.workRootPath, 'Disc 1', 'Notes.txt'),
          );
        }
      } finally {
        manager.dispose();
        await server.close(force: true);
        await root.delete(recursive: true);
      }
    });
  }

  test(
    'Windows downloads legal local names while retaining remote paths',
    () async {
      if (!Platform.isWindows) return;
      final root = await Directory.systemTemp.createTemp('windows_names_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((request) async {
          final bytes = request.uri.path == '/json' ? utf8.encode('{}') : [1];
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
        }),
      );
      final manager = AsmrDownloadManager(
        persistTasks: false,
        stagingDirectoryProvider: () async => root,
      );
      try {
        final existingJson = File(path.join(root.path, 'Work_', 'note.json'));
        await existingJson.parent.create(recursive: true);
        const preservedJson = '{"kept":true}';
        await existingJson.writeAsString(preservedJson);
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              downloadUrl: 'http://${server.address.host}:${server.port}/track',
              title: 'Folder?/01?.mp3',
            ),
            _file(
              downloadUrl: 'http://${server.address.host}:${server.port}/json',
              title: 'Folder?/info?.json.',
              type: 'text',
              size: 2,
            ),
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/reserved',
              title: 'CON.txt',
              type: 'text',
            ),
            _file(
              downloadUrl: 'http://${server.address.host}:${server.port}/note',
              title: 'note.json.',
              type: 'text',
            ),
          ],
          destinationRoot: root.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          saveCover: false,
          automaticFileRetryCount: 0,
          customWorkFolderName: 'Work?',
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        final task = manager.getTask(_key(1))!;
        expect(task.completedFilePaths, {
          'Folder?/01?.mp3',
          'Folder?/info?.json.',
          'CON.txt',
          'note.json.',
        });
        expect(await existingJson.readAsString(), preservedJson);
        expect(task.workFolderName, 'Work_');
        expect(
          await File(
            path.join(task.workRootPath, 'Folder_', 'info_.json'),
          ).readAsString(),
          '{}',
        );
        expect(
          await File(path.join(task.workRootPath, '_CON.txt')).readAsBytes(),
          [1],
        );
        final textFiles = collectAsmrWorkTextFiles(
          task.selectedRoots,
          downloadManager: manager,
          workKey: _key(1),
        );
        expect(
          textFiles.singleWhere((file) => file.name == 'CON.txt').path,
          path.join(task.workRootPath, '_CON.txt'),
        );
        final target = File(path.join(task.workRootPath, 'Folder_', '01_.mp3'));
        expect(await target.readAsBytes(), [1]);
        await manager.deleteTask(_key(1));
        expect(await target.exists(), isFalse);
        expect(await existingJson.readAsString(), preservedJson);
      } finally {
        await manager.shutdown();
        await server.close(force: true);
        await root.delete(recursive: true);
      }
    },
  );

  for (final names in [
    ['01?.mp3', '01*.mp3'],
    ['01.mp3', '01.MP3'],
    ['01.mp3', '01.mp3.'],
    ['CON.txt', '_CON.txt'],
    ['Folder?/01.mp3', 'Folder*/02.mp3'],
    ['Folder', 'Folder/01.mp3'],
  ]) {
    test(
      'Windows rejects colliding local download names before writing ($names)',
      () async {
        if (!Platform.isWindows) return;
        final root = await Directory.systemTemp.createTemp(
          'windows_name_collision_',
        );
        final manager = AsmrDownloadManager(persistTasks: false);
        try {
          await expectLater(
            manager.startDownload(
              work: _work(),
              selectedRoots: [
                _file(downloadUrl: 'http://localhost/first', title: names[0]),
                _file(downloadUrl: 'http://localhost/second', title: names[1]),
              ],
              destinationRoot: root.path,
              conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
              saveMetadata: false,
              saveCover: false,
            ),
            throwsFormatException,
          );
          expect(manager.tasks, isEmpty);
          expect(await root.list().isEmpty, isTrue);
        } finally {
          await manager.shutdown();
          await root.delete(recursive: true);
        }
      },
    );
  }

  test('initialization shares one read and retries after failure', () async {
    final firstRead = Completer<String?>();
    var reads = 0;
    final manager = AsmrDownloadManager(
      persistenceReader: () {
        reads++;
        return reads == 1 ? firstRead.future : Future<String?>.value();
      },
    );
    addTearDown(manager.shutdown);
    final first = manager.initialize();
    expect(identical(first, manager.initialize()), isTrue);
    expect(manager.persistedUriReferencesReady, isFalse);
    final failure = expectLater(first, throwsStateError);
    firstRead.completeError(StateError('read_failed'));
    await failure;
    expect(manager.initializationError, isA<StateError>());

    final retry = manager.initialize();
    expect(identical(retry, manager.initialize()), isTrue);
    await retry;
    expect(reads, 2);
    expect(manager.persistedUriReferencesReady, isTrue);
    expect(manager.initializationError, isNull);
    for (var visit = 0; visit < 10; visit++) {
      await manager.initialize();
    }
    expect(reads, 2);
  });

  test('flush waits for restoration before capturing tasks', () async {
    final read = Completer<String?>();
    final writes = <String?>[];
    final manager = AsmrDownloadManager(
      persistenceReader: () => read.future,
      persistenceWriter: (payload) async => writes.add(payload),
    );
    addTearDown(manager.shutdown);
    final flush = manager.flushPersistence();
    await Future<void>.delayed(Duration.zero);
    expect(writes, isEmpty);
    expect(manager.taskIds, isEmpty);

    read.complete(_restorableTaskPayload());
    await flush;
    expect(writes, hasLength(1));
    expect(
      decodePersistedDownloadTasks(writes.single!).tasks.single.task.work.id,
      1,
    );
  });

  test('cancel waits for the restored task before removing it', () async {
    final read = Completer<String?>();
    final writes = <String?>[];
    final manager = AsmrDownloadManager(
      persistenceReader: () => read.future,
      persistenceWriter: (payload) async => writes.add(payload),
    );
    addTearDown(manager.shutdown);
    final cancel = manager.cancelTask(_key(1), deleteDownloaded: false);
    await Future<void>.delayed(Duration.zero);
    expect(writes, isEmpty);
    read.complete(_restorableTaskPayload());
    await cancel;
    expect(manager.tasks, isEmpty);
    expect(writes, <String?>[null]);
  });

  for (final initializeFirst in [false, true]) {
    test(
      'shutdown waits for restoration (started: $initializeFirst)',
      () async {
        final read = Completer<String?>();
        final writes = <String?>[];
        var reads = 0;
        final manager = AsmrDownloadManager(
          persistenceReader: () {
            reads++;
            return read.future;
          },
          persistenceWriter: (payload) async => writes.add(payload),
        );
        addTearDown(manager.shutdown);
        if (initializeFirst) unawaited(manager.initialize());
        final shutdown = manager.shutdown();
        expect(identical(shutdown, manager.shutdown()), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(writes, isEmpty);
        expect(manager.persistedUriReferencesReady, isFalse);
        read.complete(_restorableTaskPayload());
        await shutdown;
        expect(reads, 1);
        expect(writes, hasLength(1));
        expect(
          decodePersistedDownloadTasks(
            writes.single!,
          ).tasks.single.task.work.id,
          1,
        );
      },
    );
  }

  test('shutdown keeps a failed in-flight restore from retrying', () async {
    final read = Completer<String?>();
    var reads = 0;
    final writes = <String?>[];
    final manager = AsmrDownloadManager(
      persistenceReader: () {
        reads++;
        return read.future;
      },
      persistenceWriter: (payload) async => writes.add(payload),
    );
    addTearDown(manager.shutdown);
    final initialization = manager.initialize();
    Future<void>? retry;
    final failure = initialization.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        retry = manager.initialize();
        retry!.ignore();
      },
    );
    final shutdown = manager.shutdown();
    read.completeError(StateError('read_failed'));
    await Future.wait([failure, shutdown]);
    expect(identical(retry, initialization), isTrue);
    expect(reads, 1);
    expect(writes, isEmpty);
  });

  final validPayload =
      jsonDecode(_restorableTaskPayload()) as Map<String, dynamic>;
  (validPayload['tasks'] as List).add({'work': null});
  final corruptRecords = {
    'invalid JSON': '{broken',
    'invalid root': '[]',
    'missing task list': '{}',
    'invalid entry': '{"tasks":[null]}',
    'partially decoded tasks': jsonEncode(validPayload),
  };
  for (final entry in corruptRecords.entries) {
    test(
      'failed restoration preserves the original record (${entry.key})',
      () async {
        final payload = entry.value;
        SharedPreferences.setMockInitialValues({
          AppPreferences.asmrDownloadTasksKey: payload,
        });
        final manager = AsmrDownloadManager();
        addTearDown(manager.shutdown);
        await expectLater(manager.initialize(), throwsFormatException);
        expect(manager.tasks, isEmpty);
        expect(manager.persistedUriReferencesReady, isFalse);
        await expectLater(manager.flushPersistence(), throwsFormatException);
        await manager.shutdown();
        expect(
          await AppPreferences.getString(AppPreferences.asmrDownloadTasksKey),
          payload,
        );
      },
    );
  }

  test('failed preference reads do not become an empty task record', () async {
    SharedPreferences.setMockInitialValues({
      AppPreferences.asmrDownloadTasksKey: 42,
    });
    final manager = AsmrDownloadManager();
    addTearDown(manager.shutdown);
    await expectLater(manager.initialize(), throwsA(isA<TypeError>()));
    await manager.shutdown();
    expect(
      (await SharedPreferences.getInstance()).get(
        AppPreferences.asmrDownloadTasksKey,
      ),
      42,
    );
  });

  test(
    'resubmitting a failed download honors new files and destination',
    () async {
      final temp = await Directory.systemTemp.createTemp('asmr_reconfigure_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.statusCode = request.uri.path == '/failed'
            ? HttpStatus.notFound
            : HttpStatus.ok;
        request.response.add([7]);
        await request.response.close();
      });
      final manager = _manager();
      final base = 'http://${server.address.host}:${server.port}';
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(downloadUrl: '$base/good', title: 'Good.mp3'),
            _file(downloadUrl: '$base/failed', title: 'Failed.mp3'),
          ],
          destinationRoot: temp.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );
        final original = File(path.join(temp.path, 'Work', 'Good.mp3'));
        final destination = path.join(temp.path, 'New');
        await manager.startDownload(
          work: _work(),
          selectedRoots: [_file(downloadUrl: '$base/new', title: 'New.mp3')],
          destinationRoot: destination,
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          saveMetadata: false,
          automaticFileRetryCount: 3,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        expect(manager.getTask(_key(1))?.destinationRoot, destination);
        expect(
          manager.getTask(_key(1))?.conflictPolicy,
          AsmrDownloadConflictPolicy.skip,
        );
        expect(manager.getTask(_key(1))?.automaticFileRetryCount, 3);
        expect(
          await File(path.join(destination, 'Work', 'New.mp3')).readAsBytes(),
          [7],
        );
        await manager.deleteTask(_key(1));
        expect(await original.readAsBytes(), [7]);
      } finally {
        await manager.shutdown();
        await server.close(force: true);
        await temp.delete(recursive: true);
      }
    },
  );

  test(
    'reconfiguring an active download waits for SAF copies to drain',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'asmr_reconfigure_drain_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.add([7]);
        await request.response.close();
      });
      final copying = Completer<void>();
      final releaseCopy = Completer<void>();
      final cleaningStaging = Completer<void>();
      final releaseCleanup = Completer<void>();
      var blockStagingCleanup = false;
      final gateway = _StatefulSafGateway(
        beforeCopy: (relativePath) async {
          if (relativePath == 'Old.mp3') {
            copying.complete();
            await releaseCopy.future;
          }
        },
      );
      final manager = AsmrDownloadManager(
        persistTasks: false,
        fileCacheGateway: gateway,
        stagingDirectoryProvider: () async {
          if (blockStagingCleanup) {
            if (!cleaningStaging.isCompleted) cleaningStaging.complete();
            await releaseCleanup.future;
          }
          return temp;
        },
      );
      final base = 'http://${server.address.host}:${server.port}';
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [_file(downloadUrl: '$base/old', title: 'Old.mp3')],
          destinationRoot: 'content://downloads/old',
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await copying.future.timeout(const Duration(seconds: 5));
        var restarted = false;
        final replacement = manager
            .startDownload(
              work: _work(),
              selectedRoots: [
                _file(downloadUrl: '$base/new', title: 'New.mp3'),
              ],
              destinationRoot: 'content://downloads/new',
              conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
              saveMetadata: false,
            )
            .then((_) => restarted = true);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(restarted, isFalse);
        blockStagingCleanup = true;
        releaseCopy.complete();
        await cleaningStaging.future.timeout(const Duration(seconds: 5));
        await expectLater(
          manager.startDownload(
            work: _work(id: 2, title: 'Work'),
            selectedRoots: [_file(downloadUrl: '$base/other', title: 'Old.mp3')],
            destinationRoot: 'content://downloads/old',
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
            saveMetadata: false,
          ),
          throwsA(isA<FileSystemException>()),
        );
        releaseCleanup.complete();
        await replacement;
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        await manager.deleteTask(_key(1));
        expect(
          gateway.existingPaths,
          contains('content://downloads/old::Work/Old.mp3'),
        );
        expect(
          gateway.existingPaths,
          isNot(contains('content://downloads/new::Work/New.mp3')),
        );
        expect(
          await temp
              .list(recursive: true)
              .where((entry) => entry is File)
              .toList(),
          isEmpty,
        );
      } finally {
        if (!releaseCopy.isCompleted) releaseCopy.complete();
        if (!releaseCleanup.isCompleted) releaseCleanup.complete();
        await manager.shutdown();
        await server.close(force: true);
        await temp.delete(recursive: true);
      }
    },
  );

  for (final action in ['resubmit', 'resume', 'replace']) {
    test('$action handles partial download ownership', () async {
      final temp = await Directory.systemTemp.createTemp('asmr_same_config_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final rangeStarts = <int>[];
        const size = 512 * 1024;
      server.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        final start = range == null
            ? 0
            : int.parse(range.substring(6, range.length - 1));
        rangeStarts.add(start);
        request.response.headers.set(HttpHeaders.etagHeader, '"stable"');
        expect(
          request.headers.value(HttpHeaders.ifRangeHeader),
          start > 0 ? '"stable"' : null,
        );
        if (start > 0) {
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${size - 1}/$size',
          );
        }
        request.response.contentLength = size - start;
        try {
          if (rangeStarts.length == 1) {
              for (var offset = start; offset < size; offset += 8192) {
                request.response.add(List<int>.filled(8192, 7));
                await request.response.flush();
                await Future<void>.delayed(const Duration(milliseconds: 4));
              }
          } else {
            request.response.add(List<int>.filled(size - start, 7));
          }
          } catch (_) {
            // Pausing closes the first response while its staging file is kept.
        } finally {
          await request.response.close().catchError((_) {});
        }
      });
      final manager = _manager();
      final roots = [
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/track',
          size: size,
        ),
      ];
      Future<void> start({String? destination}) => manager.startDownload(
        work: _work(),
        selectedRoots: roots,
        destinationRoot: destination ?? temp.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      try {
        await start();
        final partial = File(
          path.join(temp.path, 'Work', 'Track.mp3.doujin.part'),
        );
        await _waitForFiles([partial]);
        final deadline = DateTime.now().add(const Duration(seconds: 5));
          while (await partial.length() < 32768 &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await manager.pauseTask(_key(1));
        final pausedBytes = await partial.length();
        expect(pausedBytes, greaterThan(0));
          expect(pausedBytes, lessThan(size));
        final unrelated = File(
          path.join(temp.path, 'Work', 'Unrelated.doujin.part'),
        );
        await unrelated.writeAsBytes([9]);
        final destination = action == 'replace'
            ? path.join(temp.path, 'New')
            : temp.path;
        if (action == 'resume') {
          await manager.resumeTask(_key(1));
        } else {
          await start(destination: destination);
        }
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        expect(rangeStarts, [0, action == 'replace' ? 0 : pausedBytes]);
        expect(
          await File(path.join(destination, 'Work', 'Track.mp3')).length(),
          size,
        );
        expect(await unrelated.readAsBytes(), [9]);
        expect(await partial.exists(), isFalse);
      } finally {
        await manager.shutdown();
        await server.close(force: true);
        await temp.delete(recursive: true);
      }
    });
  }

  for (final outcome in ['success', 'failure', 'shutdown']) {
    test('completion event waits for persistence and excludes failed writes '
        '(outcome: $outcome)', () async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferences.init();
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_completion_persistence_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response
          ..contentLength = 1
          ..add([7]);
        await request.response.close();
      });
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      var rejectWrite = outcome == 'failure';
      final manager = AsmrDownloadManager(
        stagingDirectoryProvider: () async => tempDir,
        persistenceWriter: (payload) async {
          if (payload != null) return;
          if (!writeStarted.isCompleted) writeStarted.complete();
          await releaseWrite.future;
          if (rejectWrite) throw StateError('write_failed');
        },
      );
      final completions = <AsmrDownloadTaskSnapshot>[];
      final completed = Completer<AsmrDownloadTaskSnapshot>();
      manager.completedTasks.listen((task) {
        completions.add(task);
        if (!completed.isCompleted) completed.complete(task);
      });
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await writeStarted.future.timeout(const Duration(seconds: 5));
        expect(completions, isEmpty);
        expect(
          await File(
            path.join(tempDir.path, 'Work', 'Track.mp3'),
          ).readAsBytes(),
          [7],
        );
        expect(
          await File(
            path.join(tempDir.path, 'Work', 'doujin-audio.json'),
          ).exists(),
          isTrue,
        );
        if (outcome == 'shutdown') {
          final shutdown = manager.shutdown();
          releaseWrite.complete();
          await shutdown.timeout(const Duration(seconds: 5));
          expect(completions, isEmpty);
          return;
        }
        releaseWrite.complete();
        if (outcome == 'failure') {
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.failed,
            allowFailure: true,
          );
          expect(completions, isEmpty);
          rejectWrite = false;
          await manager.resumeTask(_key(1));
        }
        final snapshot = await completed.future.timeout(
          const Duration(seconds: 5),
        );
        expect(snapshot.status, AsmrDownloadTaskStatus.completed);
        expect(snapshot.completedFiles, 2);
        expect(completions, hasLength(1));
        await manager.flushPersistence();
        expect(completions, hasLength(1));
      } finally {
        if (!releaseWrite.isCompleted) releaseWrite.complete();
        rejectWrite = false;
        await manager.shutdown();
        await server.close(force: true);
        await tempDir.delete(recursive: true);
      }
    });
  }

  test(
    'shutdown propagates final persistence failure and still closes streams',
    () async {
      final manager = AsmrDownloadManager(
        persistenceWriter: (_) async => throw StateError('final_write_failed'),
      );
      await manager.initialize();
      manager.debugSetCurrentTaskForTesting(
        _failedTaskSnapshot(Directory.systemTemp.path),
      );
      final idsClosed = manager.taskIdsStream.drain<void>();
      final tasksClosed = manager.taskStream(_key(1)).drain<void>();
      final buttonsClosed = manager.buttonViewStateStream.drain<void>();
      final completedClosed = manager.completedTasks.drain<void>();
      final shutdown = manager.shutdown();
      expect(identical(shutdown, manager.shutdown()), isTrue);
      await expectLater(shutdown, throwsStateError);
      await Future.wait([
        idsClosed,
        tasksClosed,
        buttonsClosed,
        completedClosed,
      ]);
      await expectLater(manager.shutdown(), throwsStateError);
    },
  );

  test(
    'failed task removal preserves the destination claim and a retryable record',
    () async {
      final destination = await Directory.systemTemp.createTemp('asmr_removal_');
      addTearDown(() => destination.delete(recursive: true));
      String? persisted;
      var rejectRemoval = true;
      final writingRemoval = Completer<void>();
      final releaseRemoval = Completer<void>();
      final manager = AsmrDownloadManager(
        persistenceWriter: (payload) async {
          if (payload == null && rejectRemoval) {
            writingRemoval.complete();
            await releaseRemoval.future;
            rejectRemoval = false;
            throw StateError('removal_write_failed');
          }
          persisted = payload;
        },
      );
      try {
        await manager.initialize();
        manager.debugSetCurrentTaskForTesting(
          _failedTaskSnapshot(destination.path).copyWith(
            selectedRoots: [
              _file(downloadUrl: 'https://example.invalid/track.mp3'),
            ],
          ),
        );
        final deletion = expectLater(manager.deleteTask(_key(1)), throwsStateError);
        await writingRemoval.future.timeout(const Duration(seconds: 5));
        expect(manager.getTask(_key(1)), isNull);
        await expectLater(
          manager
              .startDownload(
                work: _work(id: 2),
                selectedRoots: [
                  _file(downloadUrl: 'https://example.invalid/track.mp3'),
                ],
                destinationRoot: destination.path,
                customWorkFolderName: 'Work',
                conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
                saveMetadata: false,
                saveCover: false,
              )
              .timeout(const Duration(seconds: 5)),
          throwsA(isA<FileSystemException>()),
        );
        releaseRemoval.complete();
        await deletion;
        expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.failed);
        expect(decodePersistedDownloadTasks(persisted!).tasks, hasLength(1));
        await manager.deleteTask(_key(1));
        expect(manager.getTask(_key(1)), isNull);
        expect(persisted, isNull);
      } finally {
        if (!releaseRemoval.isCompleted) releaseRemoval.complete();
        rejectRemoval = false;
        await manager.shutdown();
      }
    },
  );

  test('resuming a failed download waits for its final save', () async {
    final temp = await Directory.systemTemp.createTemp('asmr_resume_failed_');
    addTearDown(() => temp.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    server.listen((request) async {
      if (++requests == 1) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        request.response.contentLength = 3;
        request.response.add([1, 2, 3]);
      }
      await request.response.close();
    });
    final writeStarted = Completer<void>();
    final releaseWrite = Completer<void>();
    final manager = AsmrDownloadManager(
      maxConcurrentDownloads: 2,
      stagingDirectoryProvider: () async => temp,
      persistenceReader: () async => null,
      persistenceWriter: (payload) async {
        if (payload == null || writeStarted.isCompleted) return;
        final tasks = decodePersistedDownloadTasks(payload).tasks;
        if (tasks.single.task.status == AsmrDownloadTaskStatus.failed) {
          writeStarted.complete();
          await releaseWrite.future;
        }
      },
    );
    addTearDown(() async {
      if (!releaseWrite.isCompleted) releaseWrite.complete();
      await manager.shutdown();
    });

    await manager.startDownload(
      work: _work(),
      selectedRoots: [
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/Track.mp3',
          size: 3,
        ),
      ],
      destinationRoot: temp.path,
      conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      saveMetadata: false,
      saveCover: false,
    );
    await writeStarted.future.timeout(const Duration(seconds: 5));
    expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.failed);
    expect(manager.hasLiveTask, isTrue);
    final resume = manager.resumeTask(_key(1));
    await Future<void>.delayed(Duration.zero);
    expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.failed);
    expect(requests, 1);

    releaseWrite.complete();
    await resume.timeout(const Duration(seconds: 5));
    await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
    expect(requests, 2);
    final output = File(path.join(temp.path, 'Work', 'Track.mp3'));
    expect(await output.readAsBytes(), [1, 2, 3]);
  });

  test('cancellation drains before the same download can be restarted', () async {
    final temp = await Directory.systemTemp.createTemp('asmr_cancel_restart_');
    addTearDown(() => temp.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    server.listen((request) async {
      requests++;
      request.response.contentLength = 3;
      request.response.add([1, 2, 3]);
      await request.response.close();
    });
    final deletionStarted = Completer<void>();
    final releaseDeletion = Completer<void>();
    const destinationRoot = 'content://downloads/tree/root';
    const oldOutput = '$destinationRoot::Work/Old.mp3';
    final gateway = _StatefulSafGateway(
      beforeDelete: (path) async {
        if (path != oldOutput) return;
        deletionStarted.complete();
        await releaseDeletion.future;
      },
    )..existingPaths.add(oldOutput);
    final manager = AsmrDownloadManager(
      fileCacheGateway: gateway,
      stagingDirectoryProvider: () async => temp,
      persistTasks: false,
    );
    addTearDown(() async {
      if (!releaseDeletion.isCompleted) releaseDeletion.complete();
      await manager.shutdown();
    });
    final track = _file(
      downloadUrl: 'http://${server.address.host}:${server.port}/Track.mp3',
      size: 3,
    );
    final failedTask = _failedTaskSnapshot(destinationRoot).copyWith(
      selectedRoots: [track],
      failedFilePaths: {'Track.mp3'},
    );
    await manager.initialize();
    manager.debugSetCurrentTaskForTesting(failedTask);
    manager.debugRecordCreatedOutputPathForTesting(_key(1), oldOutput);

    final cancellation = manager.cancelTask(_key(1));
    await deletionStarted.future.timeout(const Duration(seconds: 5));
    expect(await manager.retryFailedFile(_key(1), 'Track.mp3'), isFalse);
    await manager.resumeTask(_key(1));
    expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.failed);
    expect(manager.hasLiveTask, isFalse);

    final restart = manager.startDownload(
      work: _work(),
      selectedRoots: [track],
      destinationRoot: destinationRoot,
      conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      saveMetadata: false,
      saveCover: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.failed);
    expect(manager.hasLiveTask, isFalse);
    expect(requests, 0);

    releaseDeletion.complete();
    await cancellation;
    await restart.timeout(const Duration(seconds: 5));
    await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
    expect(gateway.existingPaths, {'$destinationRoot::Work/Track.mp3'});
    expect(requests, 1);
  });

  for (final deletionFails in [false, true]) {
    test('shutdown drains native deletion before closing store '
        '(failure: $deletionFails)', () async {
      final temp = await Directory.systemTemp.createTemp('asmr_delete_shutdown_');
      final started = Completer<void>();
      final release = Completer<void>();
      final gateway = _StatefulSafGateway(
        beforeDelete: (_) async {
          started.complete();
          await release.future;
        },
      )..rejectDelete = deletionFails;
      const output = 'content://downloads/tree/root::Work/Track.mp3';
      gateway.existingPaths.add(output);
      String? persisted;
      final manager = AsmrDownloadManager(
        fileCacheGateway: gateway,
        stagingDirectoryProvider: () async => temp,
        persistenceWriter: (payload) async => persisted = payload,
      );
      try {
        await manager.initialize();
        manager.debugSetCurrentTaskForTesting(
          _failedTaskSnapshot('content://downloads/tree/root').copyWith(
            selectedRoots: [
              _file(downloadUrl: 'https://example.invalid/track.mp3'),
            ],
          ),
        );
        manager.debugRecordCreatedOutputPathForTesting(_key(1), output);
        final deletion = manager.deleteTask(_key(1));
        final checkedDeletion = deletionFails
            ? expectLater(deletion, throwsA(isA<FileSystemException>()))
            : deletion;
        await started.future.timeout(const Duration(seconds: 5));
        final cancellation = manager.cancelTask(_key(1));
        expect(identical(deletion, cancellation), isTrue);
        var stopped = false;
        final shutdown = manager.shutdown().then((_) => stopped = true);
        final checkedShutdown = deletionFails
            ? expectLater(shutdown, throwsA(isA<FileSystemException>()))
            : shutdown;
        await Future<void>.delayed(Duration.zero);
        expect(stopped, isFalse);
        release.complete();
        await Future.wait([checkedDeletion, checkedShutdown]);
        if (deletionFails) {
          expect(
            manager.getTask(_key(1))?.status,
            AsmrDownloadTaskStatus.failed,
          );
          expect(decodePersistedDownloadTasks(persisted!).tasks, hasLength(1));
        } else {
          expect(manager.getTask(_key(1)), isNull);
          expect(persisted, isNull);
        }
      } finally {
        if (!release.isCompleted) release.complete();
        await temp.delete(recursive: true);
      }
    });
  }

  for (final action in ['shutdown', 'delete', 'delete_failure', 'cancel_shutdown']) {
    test('SAF commit drains before $action captures ownership', () async {
      final temp = await Directory.systemTemp.createTemp('asmr_saf_drain_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.headers.set(HttpHeaders.etagHeader, '"entity"');
        request.response.contentLength = 3;
        request.response.add([1, 2, 3]);
        await request.response.close();
      });
      final started = Completer<void>();
      final release = Completer<void>();
      final gateway = _StatefulSafGateway(
        beforeCopy: (_) async {
          started.complete();
          await release.future;
        },
      );
      String? persisted;
      final manager = AsmrDownloadManager(
        fileCacheGateway: gateway,
        persistenceWriter: (payload) async => persisted = payload,
        stagingDirectoryProvider: () async => temp,
      );
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              downloadUrl: 'http://${server.address.host}:${server.port}/track',
              size: 3,
            ),
          ],
          destinationRoot: 'content://downloads/tree/root',
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          saveCover: false,
        );
        await started.future.timeout(const Duration(seconds: 5));
        gateway.rejectDelete = action == 'delete_failure';
        final interrupted = switch (action) {
          'shutdown' => manager.shutdown(),
          'cancel_shutdown' => manager.cancelTask(_key(1)),
          _ => manager.deleteTask(_key(1)),
        };
        final checked = action == 'delete_failure'
            ? expectLater(interrupted, throwsA(isA<FileSystemException>()))
            : interrupted;
        Future<void>? overlappingShutdown;
        if (action == 'cancel_shutdown') {
          await Future<void>.delayed(Duration.zero);
          expect(manager.getTask(_key(1))?.message, 'canceling');
          overlappingShutdown = manager.shutdown();
          await Future<void>.delayed(Duration.zero);
        }
        release.complete();
        await checked.timeout(const Duration(seconds: 5));
        await overlappingShutdown;
        if (action == 'shutdown') {
          final restored = AsmrDownloadManager(
            fileCacheGateway: gateway,
            persistenceReader: () async => persisted,
            persistenceWriter: (payload) async => persisted = payload,
            stagingDirectoryProvider: () async => temp,
          );
          try {
            await restored.initialize();
            await restored.deleteTask(_key(1));
          } finally {
            await restored.shutdown();
          }
        } else if (action == 'delete_failure') {
          expect(
            manager.getTask(_key(1))?.status,
            AsmrDownloadTaskStatus.failed,
          );
          expect(decodePersistedDownloadTasks(persisted!).tasks, hasLength(1));
          gateway.rejectDelete = false;
          await manager.deleteTask(_key(1));
        }
        expect(gateway.existingPaths, isEmpty);
        if (action == 'cancel_shutdown') expect(persisted, isNull);
        expect(
          manager.getTask(_key(1)),
          action == 'shutdown' ? isNotNull : isNull,
        );
      } finally {
        if (!release.isCompleted) release.complete();
        gateway.rejectDelete = false;
        await manager.shutdown();
        await server.close(force: true);
        await temp.delete(recursive: true);
      }
    });
  }

  test('completion stream closes without any listeners', () async {
    final manager = _manager();
    await manager.shutdown().timeout(const Duration(seconds: 5));
    expect(await manager.completedTasks.toList(), isEmpty);
  });

  test('explicit persistence errors do not poison later writes', () async {
    var rejectWrite = true;
    final manager = AsmrDownloadManager(
      persistenceWriter: (_) async {
        if (rejectWrite) throw StateError('write_failed');
      },
    );
    try {
      manager.debugSetCurrentTaskForTesting(
        _failedTaskSnapshot(Directory.systemTemp.path),
      );
      await expectLater(manager.flushPersistence(), throwsStateError);
      rejectWrite = false;
      await manager.flushPersistence();
    } finally {
      rejectWrite = false;
      await manager.shutdown();
    }
  });

  test(
    'small files skip per-file full-queue persistence while large files persist sidecar ETag before bytes',
    () async {
      final temp = await Directory.systemTemp.createTemp('asmr_entity_sidecar_');
      const largeSize = 1024 * 1024;
      final largePayload = Uint8List(largeSize)..fillRange(0, largeSize, 7);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final largeFirstChunkSent = Completer<void>();
      final releaseLarge = Completer<void>();
      var largeRequests = 0;
      final largeRangeStarts = <int>[];
      final largeIfRanges = <String?>[];
      unawaited(
        server.forEach((request) async {
          if (request.uri.path == '/small.lrc') {
            request.response.headers.set(HttpHeaders.etagHeader, '"small-tag"');
            request.response.contentLength = 5;
            request.response.add([1, 2, 3, 4, 5]);
            await request.response.close();
            return;
          }
          largeRequests++;
          final range = request.headers.value(HttpHeaders.rangeHeader);
          final start =
              int.tryParse(
                RegExp(r'^bytes=(\d+)-$').firstMatch(range ?? '')?.group(1) ??
                    '',
              ) ??
              0;
          largeRangeStarts.add(start);
          largeIfRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
          request.response.headers.set(HttpHeaders.etagHeader, '"large-tag"');
          if (start > 0) {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${largeSize - 1}/$largeSize',
            );
          }
          request.response.contentLength = largeSize - start;
          try {
            if (largeRequests == 1) {
              request.response.add(largePayload.sublist(0, 16384));
              await request.response.flush();
              if (!largeFirstChunkSent.isCompleted) {
                largeFirstChunkSent.complete();
              }
              await releaseLarge.future;
            }
            final offset = largeRequests == 1 ? 16384 : start;
            request.response.add(largePayload.sublist(offset));
          } catch (_) {
            // Pause closes the first streaming response.
          } finally {
            await request.response.close().catchError((_) {});
          }
        }),
      );
      var entityTagFlushes = 0;
      final manager = AsmrDownloadManager(
        persistenceWriter: (payload) async {
          if (payload == null) return;
          final tasks = (jsonDecode(payload) as Map)['tasks'] as List;
          for (final task in tasks) {
            final tags = (task as Map)['fileEntityTags'] as Map;
            if (tags.containsKey('small.lrc')) {
              entityTagFlushes++;
            }
          }
        },
      );
      final smallTarget = File(path.join(temp.path, 'Work', 'small.lrc'));
      final largeTarget = File(path.join(temp.path, 'Work', 'Large.mp3'));
      final largeStaging = File('${largeTarget.path}.doujin.part');
      final largeSidecar = File('${largeStaging.path}.etag');
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              title: 'small.lrc',
              downloadUrl:
                  'http://${server.address.host}:${server.port}/small.lrc',
              size: 5,
            ),
            _file(
              title: 'Large.mp3',
              downloadUrl:
                  'http://${server.address.host}:${server.port}/large.mp3',
              size: largeSize,
            ),
          ],
          destinationRoot: temp.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await largeFirstChunkSent.future.timeout(const Duration(seconds: 5));
        await _waitForFiles([largeStaging, largeSidecar]);
        expect(await largeSidecar.exists(), isTrue);
        expect(await largeSidecar.readAsString(), '"large-tag"');
        expect(entityTagFlushes, 0);

        await manager.pauseTask(_key(1));
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.paused);
        expect(await largeSidecar.exists(), isTrue);
        expect(await smallTarget.readAsBytes(), [1, 2, 3, 4, 5]);

        releaseLarge.complete();
        await manager.resumeTask(_key(1));
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        expect(largeRangeStarts, hasLength(2));
        expect(largeRangeStarts.first, 0);
        expect(largeRangeStarts.last, greaterThan(0));
        expect(largeIfRanges.last, '"large-tag"');
        expect(await largeTarget.length(), largeSize);
        expect(await largeStaging.exists(), isFalse);
        expect(await largeSidecar.exists(), isFalse);
      } finally {
        if (!releaseLarge.isCompleted) releaseLarge.complete();
        await manager.shutdown();
        await server.close(force: true);
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    },
  );

  test(
    'sidecar ETag write failure prevents writing bytes to staging or target',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'asmr_entity_sidecar_fail_',
      );
      const largeSize = 1024 * 1024;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.headers.set(HttpHeaders.etagHeader, '"verified"');
        request.response.contentLength = largeSize;
        request.response.add(Uint8List(largeSize));
        await request.response.close();
      });
      final manager = _manager();
      final target = File(path.join(temp.path, 'Work', 'Track.mp3'));
      final staging = File('${target.path}.doujin.part');
      final sidecarBlocker = Directory('${staging.path}.etag');
      try {
        await target.parent.create(recursive: true);
        await target.writeAsBytes([9]);
        // Occupying the sidecar path with a directory forces sidecar write failure.
        await sidecarBlocker.create();
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              downloadUrl: 'http://${server.address.host}:${server.port}/track',
              size: largeSize,
            ),
          ],
          destinationRoot: temp.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );
        expect(await staging.exists(), isFalse);
        expect(await target.readAsBytes(), [9]);
        expect(manager.getTask(_key(1))?.fileEntityTags, isEmpty);
      } finally {
        await manager.shutdown();
        await server.close(force: true);
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    },
  );

  for (final responseKind in ['partial', 'compressed']) {
    test(
      'full download rejects $responseKind responses before commit',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'asmr_invalid_full_',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
          expect(
            request.headers.value(HttpHeaders.acceptEncodingHeader),
            'identity',
          );
          if (responseKind == 'partial') {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-2/3',
            );
          } else {
            request.response.headers.set(
              HttpHeaders.contentEncodingHeader,
              'gzip',
            );
          }
          request.response.contentLength = 3;
          request.response.add([1, 2, 3]);
          await request.response.close();
        });
        final manager = AsmrDownloadManager(
          persistTasks: false,
          automaticFileRetryDelay: Duration.zero,
        );
        try {
          await manager.startDownload(
            work: _work(),
            selectedRoots: [
              _file(
                downloadUrl:
                    'http://${server.address.host}:${server.port}/track',
                size: 3,
              ),
            ],
            destinationRoot: temp.path,
            saveMetadata: false,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          );
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.failed,
            allowFailure: true,
          );
          expect(
            await File(path.join(temp.path, 'Work', 'Track.mp3')).exists(),
            isFalse,
          );
          expect(
            await File(
              path.join(temp.path, 'Work', 'Track.mp3.doujin.part'),
            ).exists(),
            isFalse,
          );
        } finally {
          await manager.shutdown();
          await server.close(force: true);
          await temp.delete(recursive: true);
        }
      },
    );
  }

  test('ASMR media requests include the scoped gateway language header', () {
    final headers = asmrMediaRequestHeadersForUrl(
      'https://raw.kiko-play-niptan.one/media/stream/work/track.mp3',
    );

    expect(
      headers[HttpHeaders.acceptLanguageHeader],
      'zh-CN,zh;q=0.9,en;q=0.8',
    );
    expect(
      asmrMediaRequestHeadersForUrl('https://example.com/track.mp3'),
      isEmpty,
    );
    expect(
      asmrMediaRequestHeadersForUrl('https://pic.weeabo0.xyz/RJ123456_img_main.jpg'),
      {'Referer': 'https://japaneseasmr.com/'},
    );
    expect(
      asmrMediaRequestHeadersForUrl('https://pic.weeabo0.xyz.example.com/cover.jpg'),
      isEmpty,
    );
  });

  test('partial download response must match the requested byte range', () {
    expect(
      isValidDownloadContentRange(
        'bytes 128-255/256',
        expectedStart: 128,
        responseLength: 128,
        expectedTotal: 256,
      ),
      isTrue,
    );
    for (final invalid in <String?>[
      null,
      'bytes 0-127/256',
      'bytes 128-255/512',
      'bytes 128-200/256',
      'bytes 128-255/*',
      'bytes 128-255/128',
    ]) {
      expect(
        isValidDownloadContentRange(
          invalid,
          expectedStart: 128,
          responseLength: 128,
          expectedTotal: 256,
        ),
        isFalse,
        reason: '$invalid',
      );
    }
  });

  test('destinationExists checks local download folders', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_destination_',
    );
    final manager = _manager();
    try {
      expect(await manager.destinationExists(tempDir.path), isTrue);
      await tempDir.delete(recursive: true);
      expect(await manager.destinationExists(tempDir.path), isFalse);
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });

  test(
    'SAF starts deduplicate a work and isolate different work roots',
    () async {
      final gateway = _ExistingJsonSafGateway();
      final manager = AsmrDownloadManager(
        fileCacheGateway: gateway,
        temporaryDirectoryProvider: () async => Directory.systemTemp,
        persistTasks: false,
      );
      const destinationRoot =
          'content://com.android.externalstorage.documents/tree/primary%3ADownload';

      try {
        Future<void> start() => manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(downloadUrl: 'https://example.invalid/track.mp3'),
          ],
          destinationRoot: destinationRoot,
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          saveMetadata: false,
        );
        await Future.wait<void>(<Future<void>>[start(), start()]);
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        await manager.startDownload(
          work: _work(id: 2),
          selectedRoots: <AsmrTrackFile>[
            _file(downloadUrl: 'https://example.invalid/track.mp3'),
          ],
          destinationRoot: destinationRoot,
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          saveMetadata: false,
        );
        await _waitForTaskStatus(manager, 2, AsmrDownloadTaskStatus.completed);

        expect(gateway.ensureFolderCount, 2);
        expect(gateway.ensuredRelativePaths.toSet(), hasLength(2));
        expect(gateway.ensuredRelativePaths, contains(endsWith('Work')));
        expect(gateway.ensuredRelativePaths, contains(endsWith('Work 2')));
        expect(manager.getTask(_key(2))?.workRootPath, endsWith('Work 2'));
      } finally {
        manager.dispose();
      }
    },
  );

  test('work folder name strictly follows the selected field order', () {
    final work = AsmrWork(
      id: 1,
      title: 'Work',
      circleName: 'Circle',
      sourceId: 'RJ123456',
      sourceType: 'asmr',
      sourceUrl: '',
      coverUrl: '',
      thumbnailUrl: '',
      mainCoverUrl: '',
      releaseDate: null,
      createDate: null,
      duration: Duration.zero,
      dlCount: 0,
      reviewCount: 0,
      rating: 0,
      voiceActors: const <String>['Voice A', 'Voice B', 'Voice A'],
      tags: const <String>[],
    );

    expect(
      buildAsmrDownloadWorkFolderName(work, const [
        AsmrDownloadFolderNameField.rjCode,
        AsmrDownloadFolderNameField.voiceActors,
        AsmrDownloadFolderNameField.circleName,
        AsmrDownloadFolderNameField.workTitle,
      ]),
      'RJ123456 - Voice A、Voice B - Circle - Work',
    );
    expect(buildAsmrDownloadWorkFolderName(work, const []), 'Work');
  });

  test('sanitized folder names do not add fields outside settings', () {
    final first = _work(title: 'Same:Title');
    final second = _work(id: 2, title: 'Same/Title');

    expect(buildAsmrDownloadWorkFolderName(first, const []), 'Same_Title');
    expect(buildAsmrDownloadWorkFolderName(second, const []), 'Same_Title');
  });

  test('startDownload rejects a non-positive work id', () async {
    final manager = _manager();
    addTearDown(manager.dispose);

    await expectLater(
      manager.startDownload(
        work: _work(id: 0),
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: 'https://example.invalid/track.mp3'),
        ],
        destinationRoot: Directory.systemTemp.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      ),
      throwsArgumentError,
    );
  });

  test('task snapshot exposes a decoded destination path for SAF folders', () {
    const destinationRoot =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    const workFolderName = 'RJ123456 - 羊娘';
    final task = AsmrDownloadTaskSnapshot(
      work: AsmrWork(
        id: 1,
        title: '羊娘',
        circleName: 'Circle',
        sourceId: 'RJ123456',
        sourceType: 'asmr',
        sourceUrl: '',
        coverUrl: '',
        thumbnailUrl: '',
        mainCoverUrl: '',
        releaseDate: null,
        createDate: null,
        duration: Duration.zero,
        dlCount: 0,
        reviewCount: 0,
        rating: 0,
        voiceActors: const <String>[],
        tags: const <String>[],
      ),
      destinationRoot: destinationRoot,
      workFolderName: workFolderName,
      conflictPolicy: AsmrDownloadConflictPolicy.skip,
      status: AsmrDownloadTaskStatus.downloading,
      totalFiles: 1,
      completedFiles: 0,
      skippedFiles: 0,
      failedFiles: 0,
      totalBytes: 0,
      downloadedBytes: 0,
      startedAt: DateTime(2026),
    );

    expect(task.workRootPath, '$destinationRoot::$workFolderName');
    expect(task.displayDestinationPath, 'Download/$workFolderName');
  });

  test(
    'download progress notifications are throttled but completion is immediate',
    () async {
      final manager = _manager();
      final notifications = <AsmrDownloadTaskSnapshot?>[];
      final completions = <AsmrDownloadTaskSnapshot>[];
      manager.completedTasks.listen(completions.add);
      manager.taskStream(_key(1)).listen((task) {
        if (task != null) notifications.add(task);
      });
      await Future<void>.delayed(Duration.zero);

      final startedAt = DateTime(2026);
      final work = _work();
      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: work,
          destinationRoot: 'C:\\Downloads',
          workFolderName: 'RJ123456 - Work',
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          status: AsmrDownloadTaskStatus.downloading,
          totalFiles: 2,
          completedFiles: 0,
          skippedFiles: 0,
          failedFiles: 0,
          totalBytes: 1024,
          downloadedBytes: 0,
          startedAt: startedAt,
        ),
      );

      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: work,
          destinationRoot: 'C:\\Downloads',
          workFolderName: 'RJ123456 - Work',
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          status: AsmrDownloadTaskStatus.downloading,
          totalFiles: 2,
          completedFiles: 0,
          skippedFiles: 0,
          failedFiles: 0,
          totalBytes: 1024,
          downloadedBytes: 1,
          startedAt: startedAt,
        ),
        progressOnly: true,
      );

      expect(notifications, hasLength(1));

      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(notifications, hasLength(2));
      expect(notifications.last?.downloadedBytes, 1);

      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: work,
          destinationRoot: 'C:\\Downloads',
          workFolderName: 'RJ123456 - Work',
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          status: AsmrDownloadTaskStatus.completed,
          totalFiles: 2,
          completedFiles: 2,
          skippedFiles: 0,
          failedFiles: 0,
          totalBytes: 1024,
          downloadedBytes: 1024,
          startedAt: startedAt,
        ),
      );

      expect(notifications, hasLength(3));
      expect(notifications.last?.status, AsmrDownloadTaskStatus.completed);
      expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.completed,
      );
      expect(completions, isEmpty);
      expect(manager.taskIds, isEmpty);
      expect(manager.buttonViewState.visible, isFalse);
      expect(manager.taskShellViewState.hasTask, isFalse);
      manager.dispose();
    },
  );

  test('completed task bytes remain in aggregate progress while active', () {
    final manager = _manager();
    final startedAt = DateTime(2026);
    manager.debugSetCurrentTaskForTesting(
      AsmrDownloadTaskSnapshot(
        work: _work(),
        destinationRoot: 'C:\\Downloads',
        workFolderName: 'Work',
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        status: AsmrDownloadTaskStatus.completed,
        totalFiles: 1,
        completedFiles: 1,
        skippedFiles: 0,
        failedFiles: 0,
        totalBytes: 1024,
        downloadedBytes: 1024,
        startedAt: startedAt,
      ),
    );
    manager.debugSetCurrentTaskForTesting(
      AsmrDownloadTaskSnapshot(
        work: _work(id: 2),
        destinationRoot: 'C:\\Downloads',
        workFolderName: 'Work 2',
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        status: AsmrDownloadTaskStatus.downloading,
        totalFiles: 1,
        completedFiles: 0,
        skippedFiles: 0,
        failedFiles: 0,
        totalBytes: 2048,
        downloadedBytes: 512,
        startedAt: startedAt,
      ),
    );

    expect(manager.taskIds, [_key(2)]);
    expect(manager.buttonViewState.visible, isTrue);
    expect(manager.buttonViewState.progress, 0.5);
    expect(manager.taskShellViewState.hasTask, isTrue);
    manager.dispose();
  });

  test('only the latest completed task snapshot is retained', () {
    final manager = _manager();
    final startedAt = DateTime(2026);

    AsmrDownloadTaskSnapshot completedTask(int workId) {
      return AsmrDownloadTaskSnapshot(
        work: _work(id: workId),
        destinationRoot: 'C:\\Downloads',
        workFolderName: 'Work $workId',
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        status: AsmrDownloadTaskStatus.completed,
        totalFiles: 1,
        completedFiles: 1,
        skippedFiles: 0,
        failedFiles: 0,
        totalBytes: 1024,
        downloadedBytes: 1024,
        startedAt: startedAt,
      );
    }

    manager.debugSetCurrentTaskForTesting(completedTask(1));
    manager.debugSetCurrentTaskForTesting(completedTask(2));

    expect(manager.getTask(_key(1)), isNull);
    expect(manager.getTask(_key(2))?.status, AsmrDownloadTaskStatus.completed);
    expect(manager.tasks, hasLength(1));
    expect(manager.taskIds, isEmpty);
    manager.dispose();
  });

  test('all non-completed task statuses remain visible', () {
    const visibleStatuses = <AsmrDownloadTaskStatus>[
      AsmrDownloadTaskStatus.idle,
      AsmrDownloadTaskStatus.preparing,
      AsmrDownloadTaskStatus.downloading,
      AsmrDownloadTaskStatus.paused,
      AsmrDownloadTaskStatus.failed,
    ];

    for (final status in visibleStatuses) {
      final manager = _manager();
      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: _work(),
          destinationRoot: 'C:\\Downloads',
          workFolderName: 'Work',
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          status: status,
          totalFiles: 1,
          completedFiles: 0,
          skippedFiles: 0,
          failedFiles: status == AsmrDownloadTaskStatus.failed ? 1 : 0,
          totalBytes: 1024,
          downloadedBytes: 0,
          startedAt: DateTime(2026),
        ),
      );

      expect(manager.taskIds, [_key(1)], reason: '$status');
      expect(manager.buttonViewState.visible, isTrue, reason: '$status');
      expect(manager.taskShellViewState.hasTask, isTrue, reason: '$status');
      manager.dispose();
    }
  });

  test(
    'download chunks only publish immutable snapshots at the throttle',
    () async {
      final manager = _manager();
      final work = _work();
      final initial = AsmrDownloadTaskSnapshot(
        work: work,
        destinationRoot: 'C:\\Downloads',
        workFolderName: 'RJ123456 - Work',
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        status: AsmrDownloadTaskStatus.downloading,
        totalFiles: 1,
        completedFiles: 0,
        skippedFiles: 0,
        failedFiles: 0,
        totalBytes: 1024,
        downloadedBytes: 0,
        startedAt: DateTime(2026),
      );
      manager.debugSetCurrentTaskForTesting(initial);
      var notifications = 0;
      manager.taskStream(_key(1)).skip(1).listen((_) => notifications++);

      for (var index = 0; index < 20; index++) {
        manager.debugRecordDownloadChunkForTesting(
          _key(1),
          'track.mp3',
          1,
          index + 1,
        );
      }

      expect(identical(manager.getTask(_key(1)), initial), isTrue);
      expect(notifications, 0);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(notifications, 1);
      expect(manager.getTask(_key(1))?.downloadedBytes, 20);
      expect(manager.getTask(_key(1))?.fileDownloadedBytes['track.mp3'], 20);
      manager.dispose();
    },
  );

  test(
    'large download chunks cannot bypass the notification interval',
    () async {
      final manager = _manager();
      final work = _work();
      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: work,
          destinationRoot: 'C:\\Downloads',
          workFolderName: 'RJ123456 - Work',
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          status: AsmrDownloadTaskStatus.downloading,
          totalFiles: 1,
          completedFiles: 0,
          skippedFiles: 0,
          failedFiles: 0,
          totalBytes: 1024 * 1024,
          downloadedBytes: 0,
          startedAt: DateTime(2026),
        ),
      );
      var notifications = 0;
      manager.taskStream(_key(1)).skip(1).listen((_) => notifications++);

      for (var index = 0; index < 4; index++) {
        manager.debugRecordDownloadChunkForTesting(
          _key(1),
          'track.mp3',
          256 * 1024,
          (index + 1) * 256 * 1024,
        );
      }

      expect(notifications, 0);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(notifications, 1);
      expect(manager.getTask(_key(1))?.downloadedBytes, 1024 * 1024);
      manager.dispose();
    },
  );

  test(
    'single-task progress does not notify unrelated task or task ids',
    () async {
      final manager = _manager();
      final startedAt = DateTime(2026);
      for (var workId = 1; workId <= 100; workId++) {
        manager.debugSetCurrentTaskForTesting(
          AsmrDownloadTaskSnapshot(
            work: _work(id: workId),
            destinationRoot: 'C:\\Downloads',
            workFolderName: 'Work $workId',
            conflictPolicy: AsmrDownloadConflictPolicy.skip,
            status: AsmrDownloadTaskStatus.downloading,
            totalFiles: 1,
            completedFiles: 0,
            skippedFiles: 0,
            failedFiles: 0,
            totalBytes: 1024,
            downloadedBytes: 0,
            startedAt: startedAt,
          ),
        );
      }
      var targetEvents = 0;
      var unrelatedEvents = 0;
      var taskIdEvents = 0;
      manager.taskStream(_key(1)).skip(1).listen((_) => targetEvents++);
      manager.taskStream(_key(2)).skip(1).listen((_) => unrelatedEvents++);
      manager.taskIdsStream.skip(1).listen((_) => taskIdEvents++);

      manager.debugSetCurrentTaskForTesting(
        manager.getTask(_key(1))!.copyWith(downloadedBytes: 1),
        progressOnly: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(targetEvents, 1);
      expect(unrelatedEvents, 0);
      expect(taskIdEvents, 0);
      manager.dispose();
    },
  );

  test('download progress does not change persisted URI references', () async {
    final manager = _manager();
    manager.debugSetCurrentTaskForTesting(
      AsmrDownloadTaskSnapshot(
        work: _work(),
        destinationRoot:
            'content://com.android.externalstorage.documents/tree/primary%3AMusic',
        workFolderName: 'RJ123456 - Work',
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        status: AsmrDownloadTaskStatus.downloading,
        totalFiles: 1,
        completedFiles: 0,
        skippedFiles: 0,
        failedFiles: 0,
        totalBytes: 1024,
        downloadedBytes: 0,
        startedAt: DateTime(2026),
      ),
    );
    final initialRevision = manager.persistedUriReferenceRevision;
    final revisions = <int>[];
    final subscription = manager.persistedUriReferenceRevisions.listen(
      revisions.add,
    );

    for (var index = 0; index < 20; index++) {
      manager.debugRecordDownloadChunkForTesting(
        _key(1), 'track.mp3', 1, index + 1,
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(manager.persistedUriReferenceRevision, initialRevision);
    expect(revisions, isEmpty);
    await subscription.cancel();
    manager.dispose();
  });

  test('initialization emits URI readiness even when no tasks exist', () async {
    final manager = _manager();
    final revisions = <int>[];
    final subscription = manager.persistedUriReferenceRevisions.listen(
      revisions.add,
    );

    await manager.initialize();

    expect(manager.persistedUriReferencesReady, isTrue);
    expect(revisions, <int>[1]);
    await subscription.cancel();
    manager.dispose();
  });

  test('downloads files from one work with bounded concurrency', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_parallel_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final allRequestsStarted = Completer<void>();
    var requestCount = 0;
    var activeRequests = 0;
    var maxActiveRequests = 0;
    unawaited(
      server.forEach((request) async {
        requestCount++;
        activeRequests++;
        if (activeRequests > maxActiveRequests) {
          maxActiveRequests = activeRequests;
        }
        if (requestCount == 3 && !allRequestsStarted.isCompleted) {
          allRequestsStarted.complete();
        }
        try {
          await allRequestsStarted.future.timeout(
            const Duration(milliseconds: 500),
          );
        } on TimeoutException {
          // A serial downloader reaches this timeout before starting the next file.
        }
        request.response.headers.contentLength = 256;
        request.response.add(List<int>.filled(256, requestCount));
        await request.response.close();
        activeRequests--;
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          for (var index = 0; index < 3; index++)
            _file(
              title: 'Track $index.mp3',
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track-$index.mp3',
              size: 256,
            ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(requestCount, 3);
      expect(maxActiveRequests, greaterThanOrEqualTo(2));
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('saves the preferred cover inside the work cover folder', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_cover_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((request) async {
        if (request.uri.path == '/cover') {
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.contentLength = 4;
          request.response.add(const <int>[1, 2, 3, 4]);
        } else {
          request.response.contentLength = 3;
          request.response.add(const <int>[5, 6, 7]);
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      final baseUrl = 'http://${server.address.host}:${server.port}';
      await manager.startDownload(
        work: _work(mainCoverUrl: '$baseUrl/cover'),
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: '$baseUrl/track.mp3', size: 3),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      final task = manager.getTask(_key(1))!;
      final cover = File(path.join(task.workRootPath, 'cover', 'cover.png'));
      expect(await cover.readAsBytes(), const <int>[1, 2, 3, 4]);
      expect(manager.getTask(_key(1))?.totalFiles, 2);
      expect(manager.getTask(_key(1))?.totalBytes, 3);
      expect(manager.getTask(_key(1))?.downloadedBytes, 3);
      expect(manager.getTask(_key(1))?.coverOutputPath, cover.path);

      await manager.deleteTask(_key(1));
      expect(await cover.exists(), isFalse);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test(
    'failed cover marks the task failed and retry only fetches cover',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_cover_retry_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var audioRequests = 0;
      var coverRequests = 0;
      var coverSucceeds = false;
      unawaited(
        server.forEach((request) async {
          if (request.uri.path == '/cover.jpg') {
            coverRequests++;
            if (!coverSucceeds) {
              request.response.statusCode = HttpStatus.serviceUnavailable;
            } else {
              request.response.headers.contentType = ContentType(
                'image',
                'jpeg',
              );
              request.response.contentLength = 2;
              request.response.add(const <int>[8, 9]);
            }
          } else {
            audioRequests++;
            request.response.contentLength = 1;
            request.response.add(const <int>[7]);
          }
          await request.response.close();
        }),
      );
      final manager = AsmrDownloadManager(
        temporaryDirectoryProvider: () async => Directory.systemTemp,
        automaticFileRetryDelay: Duration.zero,
        persistTasks: false,
      );
      try {
        final baseUrl = 'http://${server.address.host}:${server.port}';
        await manager.startDownload(
          work: _work(mainCoverUrl: '$baseUrl/cover.jpg'),
          selectedRoots: <AsmrTrackFile>[
            _file(downloadUrl: '$baseUrl/track.mp3'),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          automaticFileRetryCount: 3,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );
        expect(audioRequests, 1);
        expect(coverRequests, 4);
        expect(manager.getTask(_key(1))?.failedFiles, 1);

        coverSucceeds = true;
        await manager.startDownload(
          work: _work(mainCoverUrl: '$baseUrl/cover.jpg'),
          selectedRoots: <AsmrTrackFile>[
            _file(downloadUrl: '$baseUrl/track.mp3'),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          automaticFileRetryCount: 3,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(audioRequests, 1);
        expect(coverRequests, 5);
        expect(
          await File(
            path.join(manager.getTask(_key(1))!.workRootPath, 'cover', 'cover.jpg',
            ),
          ).readAsBytes(),
          const <int>[8, 9],
        );
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('rejects a non-image response even when the URL ends in jpg', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_cover_content_type_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((request) async {
        if (request.uri.path == '/cover.jpg') {
          request.response.headers.contentType = ContentType.html;
          request.response.contentLength = 4;
          request.response.write('oops');
        } else {
          request.response.contentLength = 1;
          request.response.add(const <int>[1]);
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      final baseUrl = 'http://${server.address.host}:${server.port}';
      await manager.startDownload(
        work: _work(mainCoverUrl: '$baseUrl/cover.jpg'),
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: '$baseUrl/track.mp3'),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(
        manager,
        1,
        AsmrDownloadTaskStatus.failed,
        allowFailure: true,
      );

      expect(manager.getTask(_key(1))?.failedFiles, 1);
      expect(
        await File(
          path.join(manager.getTask(_key(1))!.workRootPath, 'cover', 'cover.jpg',
          ),
        ).exists(),
        isFalse,
      );
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('pauses and resumes a partial cover download', () async {
    const coverBytes = 512 * 1024;
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_cover_resume_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final firstCoverStarted = Completer<void>();
    var coverRequests = 0;
    final coverRangeStarts = <int>[];
    unawaited(
      server.forEach((request) async {
        if (request.uri.path != '/cover.jpg') {
          request.response.contentLength = 1;
          request.response.add(const <int>[1]);
          await request.response.close();
          return;
        }

        coverRequests++;
        if (!firstCoverStarted.isCompleted) firstCoverStarted.complete();
        final range = request.headers.value(HttpHeaders.rangeHeader);
        final start =
            int.tryParse(
              RegExp(r'^bytes=(\d+)-$').firstMatch(range ?? '')?.group(1) ?? '',
            ) ??
            0;
        coverRangeStarts.add(start);
        request.response.headers.set(HttpHeaders.etagHeader, '"cover"');
        if (start > 0) {
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${coverBytes - 1}/$coverBytes',
          );
        }
        request.response.headers.contentType = ContentType('image', 'jpeg');
        request.response.contentLength = coverBytes - start;
        try {
          for (var offset = start; offset < coverBytes; offset += 4096) {
            final length = (coverBytes - offset).clamp(0, 4096);
            request.response.add(List<int>.filled(length, 6));
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
        } catch (_) {
          // Pausing closes the first response while preserving its staging file.
        } finally {
          await request.response.close().catchError((_) {});
        }
      }),
    );
    final manager = AsmrDownloadManager(
      temporaryDirectoryProvider: () async => Directory.systemTemp,
      automaticFileRetryDelay: Duration.zero,
      persistTasks: false,
    );
    try {
      final baseUrl = 'http://${server.address.host}:${server.port}';
      await manager.startDownload(
        work: _work(mainCoverUrl: '$baseUrl/cover.jpg'),
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: '$baseUrl/track.mp3'),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await firstCoverStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await manager.pauseTask(_key(1));
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.paused);
      final staging = File(
        path.join(
          manager.getTask(_key(1))!.workRootPath,
          'cover',
          'cover.cover.doujin.part',
        ),
      );
      final pausedBytes = await staging.length();
      expect(pausedBytes, greaterThan(0));
      expect(pausedBytes, lessThan(coverBytes));

      await manager.resumeTask(_key(1));
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(coverRequests, greaterThanOrEqualTo(2));
      expect(coverRangeStarts, contains(pausedBytes));
      expect(await staging.exists(), isFalse);
      expect(
        await File(
          path.join(manager.getTask(_key(1))!.workRootPath, 'cover', 'cover.jpg',
          ),
        ).length(),
        coverBytes,
      );
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('saves a cover through an Android SAF destination', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((request) async {
        request.response.headers.contentType = request.uri.path.endsWith('.png')
            ? ContentType('image', 'png')
            : ContentType.binary;
        request.response.contentLength = 1;
        request.response.add(const <int>[1]);
        await request.response.close();
      }),
    );
    final gateway = _RecordingSafGateway();
    final manager = AsmrDownloadManager(
      fileCacheGateway: gateway,
      temporaryDirectoryProvider: () async => Directory.systemTemp,
      automaticFileRetryDelay: Duration.zero,
      persistTasks: false,
    );
    const destinationRoot =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    try {
      final baseUrl = 'http://${server.address.host}:${server.port}';
      await manager.startDownload(
        work: _work(mainCoverUrl: '$baseUrl/cover.png'),
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: '$baseUrl/track.mp3'),
        ],
        destinationRoot: destinationRoot,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(gateway.copiedRelativePaths, contains('Track.mp3'));
      expect(gateway.copiedRelativePaths, contains('cover/cover.png'));
      expect(gateway.ensuredRelativePaths, contains('cover'));

      await manager.deleteTask(_key(1));
      expect(
        gateway.deletedPaths.any((p) => p.endsWith('cover/cover.png')),
        isTrue,
      );
    } finally {
      manager.dispose();
      await server.close(force: true);
    }
  });

  test('completed tasks retain their roots while persistence drains', () async {
    final root = await Directory.systemTemp.createTemp(
      'download_completion_owner_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final releaseFirst = Completer<void>();
    final releaseSecond = Completer<void>();
    final secondCopyStarted = Completer<void>();
    final persistenceStarted = Completer<void>();
    final releasePersistence = Completer<void>();
    server.listen((request) async {
      if (request.uri.path == '/1') await releaseFirst.future;
      request.response.add([7]);
      await request.response.close();
    });
    final gateway = _StatefulSafGateway(
      beforeCopy: (relativePath) async {
        if (relativePath == 'Second.mp3') {
          secondCopyStarted.complete();
          await releaseSecond.future;
        }
      },
    );
    late final AsmrDownloadManager manager;
    manager = AsmrDownloadManager(
      maxConcurrentDownloads: 2,
      fileCacheGateway: gateway,
      stagingDirectoryProvider: () async => root,
      persistenceReader: () async => null,
      persistenceWriter: (_) async {
        if (manager.getTask(_key(1))?.status == AsmrDownloadTaskStatus.completed) {
          if (!persistenceStarted.isCompleted) persistenceStarted.complete();
          await releasePersistence.future;
        }
      },
    );
    Future<void> start(int id, String title) => manager.startDownload(
      work: _work(id: id, title: title),
      selectedRoots: [
        _file(
          downloadUrl: 'http://127.0.0.1:${server.port}/$id',
          title: '$title.mp3',
        ),
      ],
      destinationRoot: 'content://downloads/root',
      conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      saveMetadata: false,
      saveCover: false,
    );
    try {
      await start(1, 'First');
      await start(2, 'Second');
      await secondCopyStarted.future.timeout(const Duration(seconds: 5));
      releaseFirst.complete();
      await persistenceStarted.future.timeout(const Duration(seconds: 5));
      releaseSecond.complete();
      await _waitForTaskStatus(manager, 2, AsmrDownloadTaskStatus.completed);
      expect(manager.getTask(_key(1)), isNotNull);
      await expectLater(
        start(3, 'First').timeout(const Duration(seconds: 5)),
        throwsA(isA<FileSystemException>()),
      );
    } finally {
      if (!releaseFirst.isCompleted) releaseFirst.complete();
      if (!releaseSecond.isCompleted) releaseSecond.complete();
      if (!releasePersistence.isCompleted) releasePersistence.complete();
      await manager.shutdown();
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  });

  for (final conflictPolicy in AsmrDownloadConflictPolicy.values) {
    test(
      'different works cannot share an owned output root ($conflictPolicy)',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'download_root_owner_',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final started = Completer<void>();
        final release = Completer<void>();
        var requests = 0;
        final payload = List<int>.filled(131072, 65);
        unawaited(
          server.forEach((request) async {
            requests++;
            request.response.contentLength = payload.length;
            request.response.headers.set(HttpHeaders.etagHeader, '"original"');
            request.response.add(payload.sublist(0, 65536));
            await request.response.flush();
            if (!started.isCompleted) started.complete();
            await release.future;
            request.response.add(payload.sublist(65536));
            await request.response.close().catchError((_) {});
          }),
        );
        final manager = AsmrDownloadManager(
          persistTasks: false,
          maxConcurrentDownloads: 2,
          stagingDirectoryProvider: () async => root,
        );
        Future<void> start(int id) => manager.startDownload(
          work: _work(id: id, title: 'Same title'),
          selectedRoots: [
            _file(
              downloadUrl: 'http://127.0.0.1:${server.port}/$id',
              size: payload.length,
            ),
          ],
          destinationRoot: root.path,
          conflictPolicy: conflictPolicy,
          saveMetadata: false,
          saveCover: false,
        );
        try {
          await start(1);
          await started.future.timeout(const Duration(seconds: 5));
          await expectLater(start(2), throwsA(isA<FileSystemException>()));
          expect(manager.getTask(_key(2)), isNull);
          expect(requests, 1);
          release.complete();
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.completed,
          );
          final output = File(path.join(root.path, 'Same title', 'Track.mp3'));
          expect(await output.readAsBytes(), payload);
          // Completed records are hidden; a new task releases the old record
          // while preserving the files and their ordinary conflict policy.
          while (manager.hasLiveTask) {
            await Future<void>.delayed(Duration.zero);
          }
          await start(2);
          expect(manager.getTask(_key(1)), isNull);
          await _waitForTaskStatus(
            manager,
            2,
            AsmrDownloadTaskStatus.completed,
          );
          expect(
            requests,
            conflictPolicy == AsmrDownloadConflictPolicy.skip ? 1 : 2,
          );
          expect(await output.readAsBytes(), payload);
        } finally {
          if (!release.isCompleted) release.complete();
          await manager.shutdown();
          await server.close(force: true);
          await root.delete(recursive: true);
        }
      },
    );
  }

  for (final paths in [
    (
      root: Directory.systemTemp.path,
      folder: 'Work',
      candidate: path.join(Directory.systemTemp.path, 'Work'),
      name: 'Child',
    ),
    (
      root: path.join(Directory.systemTemp.path, 'Work'),
      folder: 'Child',
      candidate: Directory.systemTemp.path,
      name: 'Work',
    ),
    if (Platform.isWindows)
      (
        root: r'C:\downloads',
        folder: 'Work',
        candidate: r'C:\downloads\work',
        name: 'Child',
      ),
    if (Platform.isWindows)
      (
        root: r'C:\downloads\Work',
        folder: 'Child',
        candidate: r'C:\downloads',
        name: 'WORK',
      ),
    (
      root: 'content://provider/tree/primary%3ADownload',
      folder: 'Work',
      candidate: 'content://provider/tree/primary%3ADownload%2FWork',
      name: 'Child',
    ),
    (
      root: 'content://provider/tree/primary%3ADownload%2FWork',
      folder: 'Child',
      candidate: 'content://provider/tree/primary%3ADownload',
      name: 'Work',
    ),
  ]) {
    test(
      'download ownership rejects overlapping roots ${paths.candidate}/${paths.name}',
      () async {
        final manager = AsmrDownloadManager(persistTasks: false);
        manager.debugSetCurrentTaskForTesting(
          AsmrDownloadTaskSnapshot(
            work: _work(),
            destinationRoot: paths.root,
            workFolderName: paths.folder,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
            status: AsmrDownloadTaskStatus.paused,
            totalFiles: 1,
            completedFiles: 0,
            skippedFiles: 0,
            failedFiles: 0,
            totalBytes: 1,
            downloadedBytes: 0,
            startedAt: DateTime(2026),
          ),
        );
        try {
          await expectLater(
            manager.startDownload(
              work: _work(id: 2),
              selectedRoots: [
                _file(downloadUrl: 'https://example.invalid/track'),
              ],
              destinationRoot: paths.candidate,
              customWorkFolderName: paths.name,
              conflictPolicy: AsmrDownloadConflictPolicy.skip,
              saveMetadata: false,
              saveCover: false,
            ),
            throwsA(isA<FileSystemException>()),
          );
          expect(manager.taskIds, [_key(1)]);
        } finally {
          await manager.shutdown();
        }
      },
    );
  }

  for (final retry in [false, true]) {
    test(
      'restored overlapping output reports a task failure (retry=$retry)',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'restored_output_owner_',
        );
        final partial = File(
          path.join(root.path, 'Work', 'Track.mp3.doujin.part'),
        );
        await partial.parent.create();
        await partial.writeAsString('retained partial');
        final manager = AsmrDownloadManager(persistTasks: false);
        for (var id = 1; id <= 2; id++) {
          manager.debugSetCurrentTaskForTesting(
            AsmrDownloadTaskSnapshot(
              work: _work(id: id),
              destinationRoot: root.path,
              workFolderName: 'Work',
              conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
              status: retry
                  ? AsmrDownloadTaskStatus.failed
                  : AsmrDownloadTaskStatus.paused,
              totalFiles: 1,
              completedFiles: 0,
              skippedFiles: 0,
              failedFiles: retry ? 1 : 0,
              totalBytes: 1,
              downloadedBytes: 0,
              startedAt: DateTime(2026),
              selectedRoots: [
                _file(downloadUrl: 'https://example.invalid/track'),
              ],
              failedFilePaths: retry ? {'Track.mp3'} : {},
              saveMetadata: false,
            ),
          );
        }
        try {
          if (retry) {
            expect(await manager.retryFailedFile(_key(2), 'Track.mp3'), isTrue);
          } else {
            await manager.resumeTask(_key(2));
          }
          await _waitForTaskStatus(
            manager,
            2,
            AsmrDownloadTaskStatus.failed,
            allowFailure: true,
          );
          expect(
            manager.getTask(_key(2))!.error,
            contains('Another download task owns'),
          );
          expect(await partial.readAsString(), 'retained partial');
          expect(
            manager.getTask(_key(1))!.status,
            retry
                ? AsmrDownloadTaskStatus.failed
                : AsmrDownloadTaskStatus.paused,
          );
        } finally {
          await manager.shutdown();
          await root.delete(recursive: true);
        }
      },
    );
  }

  test(
    'updates concurrent work scheduling without canceling active tasks',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_work_concurrency_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final release = Completer<void>();
      var requests = 0;
      unawaited(
        server.forEach((request) async {
          requests++;
          await release.future;
          request.response.contentLength = 1;
          request.response.add(const <int>[1]);
          await request.response.close();
        }),
      );
      final manager = AsmrDownloadManager(
        temporaryDirectoryProvider: () async => Directory.systemTemp,
        maxConcurrentDownloads: 1,
        persistTasks: false,
      );
      try {
        final baseUrl = 'http://${server.address.host}:${server.port}';
        for (var id = 1; id <= 2; id++) {
          await manager.startDownload(
            work: _work(id: id),
            selectedRoots: <AsmrTrackFile>[
              _file(downloadUrl: '$baseUrl/$id.mp3'),
            ],
            destinationRoot: tempDir.path,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
            saveMetadata: false,
          );
        }
        await _waitForRequestCount(() => requests, 1);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(requests, 1);

        manager.setMaxConcurrentDownloads(2);
        await _waitForRequestCount(() => requests, 2);
        manager.setMaxConcurrentDownloads(1);
        await manager.startDownload(
          work: _work(id: 3),
          selectedRoots: <AsmrTrackFile>[_file(downloadUrl: '$baseUrl/3.mp3')],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(requests, 2);

        release.complete();
        await _waitForRequestCount(() => requests, 3);
        final outputFiles = <File>[
          for (var id = 1; id <= 3; id++)
            File(
              path.join(
                tempDir.path,
                id == 1 ? 'Work' : 'Work $id',
                'Track.mp3',
              ),
            ),
        ];
        await _waitForFiles(outputFiles);
        for (var id = 1; id <= 3; id++) {
          expect(await outputFiles[id - 1].readAsBytes(), const <int>[1]);
        }
        expect(requests, 3);
      } finally {
        if (!release.isCompleted) release.complete();
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'parallel file completion does not reset aggregate byte progress',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_parallel_progress_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((request) async {
          request.response.headers.contentLength = 1024;
          for (var chunk = 0; chunk < 4; chunk++) {
            request.response.add(List<int>.filled(256, chunk));
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 8));
          }
          await request.response.close();
        }),
      );
      final manager = _manager();
      final observed = <int>[];
      manager.taskStream(_key(1)).skip(1).listen((task) {
        if (task != null && task.status == AsmrDownloadTaskStatus.downloading) {
          observed.add(task.downloadedBytes);
        }
      });
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            for (var index = 0; index < 3; index++)
              _file(
                title: 'Track $index.mp3',
                downloadUrl:
                    'http://${server.address.host}:${server.port}/track-$index.mp3',
                size: 1024,
              ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(observed, isNotEmpty);
        for (var index = 1; index < observed.length; index++) {
          expect(
            observed[index],
            greaterThanOrEqualTo(observed[index - 1]),
            reason: 'aggregate progress regressed: $observed',
          );
        }
        expect(manager.getTask(_key(1))?.downloadedBytes, 3072);
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('local downloads stage beside the target without using cache', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_local_stage_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((request) async {
        request.response.headers.contentLength = 256;
        request.response.add(List<int>.filled(256, 7));
        await request.response.close();
      }),
    );
    var cacheDirectoryRequests = 0;
    final manager = AsmrDownloadManager(
      temporaryDirectoryProvider: () async {
        cacheDirectoryRequests++;
        return Directory.systemTemp;
      },
      persistTasks: false,
    );
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
            size: 256,
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(cacheDirectoryRequests, 0);
      expect(manager.getTask(_key(1))?.workFolderName, 'Work');
      expect(
        await File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}Track.mp3',
        ).length(),
        256,
      );
      expect(manager.getTask(_key(1))?.progress, 1);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test(
    'local library downloads save covers across drives and retry transient files',
    () async {
      final tempDir =
          await (Platform.isWindows ? Directory.current : Directory.systemTemp)
              .createTemp('asmr_download_library_cover_');
      const folderName = 'RJ123456 已有作品';
      final workDir = Directory(path.join(tempDir.path, folderName));
      await workDir.create();
      final metadata = File(path.join(workDir.path, 'doujin-audio.json'));
      const metadataJson = '{"workTitle":"existing metadata"}';
      await metadata.writeAsString(metadataJson);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      const coverBytes = <int>[1, 2, 3, 4];
      const trackBytes = <int>[5, 6, 7];
      var trackRequests = 0;
      var coverRequests = 0;
      server.listen((request) async {
        if (request.uri.path == '/cover') {
          coverRequests++;
          request.response.headers.contentType = ContentType('image', 'png');
          request.response
            ..contentLength = coverBytes.length
            ..add(coverBytes);
        } else {
          trackRequests++;
          if (trackRequests == 1) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
          } else {
            request.response
              ..contentLength = trackBytes.length
              ..add(trackBytes);
          }
        }
        await request.response.close();
      });
      var cacheDirectoryRequests = 0;
      final manager = AsmrDownloadManager(
        stagingDirectoryProvider: () async {
          cacheDirectoryRequests++;
          return Directory.systemTemp;
        },
        automaticFileRetryDelay: Duration.zero,
        persistTasks: false,
      );
      try {
        final baseUrl = 'http://${server.address.host}:${server.port}';
        await manager.startDownload(
          work: _work(mainCoverUrl: '$baseUrl/cover'),
          selectedRoots: [
            _file(downloadUrl: '$baseUrl/track.mp3', size: trackBytes.length),
          ],
          destinationRoot: tempDir.path,
          customWorkFolderName: folderName,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(cacheDirectoryRequests, 0);
        expect(coverRequests, 1);
        expect(trackRequests, 2);
        expect(manager.getTask(_key(1))?.failedFiles, 0);
        expect(manager.getTask(_key(1))?.skippedFiles, 1);
        expect(await metadata.readAsString(), metadataJson);
        expect(
          await File(path.join(workDir.path, 'Track.mp3')).readAsBytes(),
          trackBytes,
        );
        expect(
          await File(
            path.join(workDir.path, 'cover', 'cover.png'),
          ).readAsBytes(),
          coverBytes,
        );
        expect(
          await workDir
              .list(recursive: true)
              .where((entry) => entry.path.endsWith('.doujin.part'))
              .toList(),
          isEmpty,
        );
      } finally {
        await manager.shutdown();
        await server.close(force: true);
        await tempDir.delete(recursive: true);
      }
    },
  );

  test('failed local replacement restores the previous file', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_replace_failure_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final target = File('${tempDir.path}${Platform.pathSeparator}track.mp3');
    final staging = File('${target.path}.doujin.part');
    await target.writeAsBytes(<int>[1, 2, 3], flush: true);
    await staging.writeAsBytes(<int>[7, 8, 9], flush: true);
    var renameCount = 0;

    await expectLater(
      commitLocalDownloadedFile(
        staging: staging,
        target: target,
        rename: (file, destination) async {
          renameCount++;
          if (renameCount == 2) {
            throw const FileSystemException('injected commit failure');
          }
          return file.rename(destination);
        },
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(await target.readAsBytes(), <int>[1, 2, 3]);
    expect(await File('${target.path}.doujin.bak').exists(), isFalse);
    expect(await staging.exists(), isTrue);
  });

  test(
    'skip preserves an existing wrong-sized local file without a network request',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_skip_existing_',
      );
      final workDir = Directory('${tempDir.path}${Platform.pathSeparator}Work');
      await workDir.create(recursive: true);
      final target = File('${workDir.path}${Platform.pathSeparator}Track.mp3');
      await target.writeAsBytes(<int>[1, 2, 3], flush: true);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      unawaited(
        server.forEach((request) async {
          requestCount++;
          request.response.add(List<int>.filled(256, 7));
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              size: 256,
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        final task = manager.getTask(_key(1));
        expect(requestCount, 0);
        expect(await target.readAsBytes(), <int>[1, 2, 3]);
        expect(await File('${target.path}.doujin.part').exists(), isFalse);
        expect(task?.skippedFiles, 1);
        expect(task?.fileDownloadedBytes['Track.mp3'], 256);
        expect(task?.downloadedBytes, task?.totalBytes);
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'local replacement recovers an interrupted backup and cleans artifacts',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_replace_recovery_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final target = File('${tempDir.path}${Platform.pathSeparator}track.mp3');
      final backup = File('${target.path}.doujin.bak');
      final staging = File('${target.path}.doujin.part');
      await backup.writeAsBytes(<int>[1, 2, 3], flush: true);
      await staging.writeAsBytes(<int>[7, 8, 9], flush: true);

      await commitLocalDownloadedFile(staging: staging, target: target);

      expect(await target.readAsBytes(), <int>[7, 8, 9]);
      expect(await backup.exists(), isFalse);
      expect(await staging.exists(), isFalse);
    },
  );

  for (final saveMetadata in [false, true]) {
    test(
      'SAF follows the actual long work folder name through transfer and restore '
      '(metadata: $saveMetadata)',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('saf_long_name_');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final longTitle = List.filled(87, '名').join();
        final actualName =
            '${longTitle.substring(0, 42)}...'
            '${longTitle.substring(45)}';
        const destination = 'content://downloads/tree/root';
        final actualRoot = '$destination::$actualName';
        final gateway = _StatefulSafGateway(
          resolveFolderName: (name) => name == longTitle ? actualName : name,
        );
        final documents = _CompletionMetadataStore(
          tempDir.path,
          requiredFolder: actualRoot,
        )..releaseWrite.complete();
        final manager = AsmrDownloadManager(
          fileCacheGateway: gateway,
          jsonDocumentStore: documents,
          persistTasks: false,
          stagingDirectoryProvider: () async => tempDir,
        );
        server.listen((request) async {
          if (saveMetadata) {
            expect(documents.location?.basePath, actualRoot);
          }
          request.response
            ..contentLength = 1
            ..add([7]);
          await request.response.close();
        });
        try {
          expect(utf8.encode(longTitle), hasLength(261));
          expect(utf8.encode(actualName), hasLength(255));
          final work = _work(
            id: 1716098, title: longTitle, sourceId: 'RJ01716098',
          );
          await manager.startDownload(
            work: work,
            selectedRoots: [
              _file(
                downloadUrl:
                    'http://${server.address.host}:${server.port}/track.mp3',
              ),
            ],
            destinationRoot: destination,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
            saveMetadata: saveMetadata,
          );
          await _waitForTaskStatus(
            manager,
            1716098,
            AsmrDownloadTaskStatus.completed,
            workKey: work.workKey,
          );
          final task = manager.getTask(work.workKey)!;
          expect(task.workFolderName, actualName);
          expect(task.requestedWorkFolderName, longTitle);
          expect(task.workRootPath, actualRoot);
          expect(gateway.copiedFolders, [actualRoot]);
          expect(task.work.title, longTitle);
          if (saveMetadata) {
            final metadata =
                jsonDecode(
                      await File(
                        path.join(tempDir.path, 'doujin-audio.json'),
                      ).readAsString(),
                    )
                    as Map<String, dynamic>;
            expect(metadata['workTitle'], longTitle);
          }
          final restored = downloadTaskFromJson(
            downloadTaskToJson(
              task,
              createdOutputPaths: const {},
              createdJsonDocuments: const {},
            ),
          ).task;
          expect(restored.workRootPath, actualRoot);
          expect(restored.requestedWorkFolderName, longTitle);
          expect(
            restored
                .copyWith(status: AsmrDownloadTaskStatus.paused)
                .workFolderName,
            actualName,
          );
          await manager.deleteTask(work.workKey);
          expect(gateway.deletedPaths, contains('$actualRoot/Track.mp3'));
        } finally {
          await manager.shutdown();
          await server.close(force: true);
          await tempDir.delete(recursive: true);
        }
      },
    );
  }

  for (final usesSaf in [false, true]) {
    test(
      'metadata commits before files and blocks transfers on write failure '
      '(SAF: $usesSaf)',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'asmr_metadata_commit_',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        var requests = 0;
        final metadata = File(path.join(tempDir.path, 'doujin-audio.json'));
        String? titleAtFirstRequest;
        server.listen((request) async {
          requests++;
          titleAtFirstRequest = (jsonDecode(await metadata.readAsString())
              as Map<String, dynamic>)['workTitle'] as String?;
          request.response
            ..contentLength = 1
            ..add([7]);
          await request.response.close();
        });
        final gateway = _StatefulSafGateway(
          resolveFolderName: (name) =>
              usesSaf && name == 'Work' ? 'Provider Work' : name,
        );
        final documents = _CompletionMetadataStore(
          tempDir.path,
          requiredFolder: usesSaf
              ? 'content://downloads/tree/root::Provider Work'
              : null,
        );
        final manager = AsmrDownloadManager(
          fileCacheGateway: gateway,
          jsonDocumentStore: documents,
          persistTasks: false,
          stagingDirectoryProvider: () async => tempDir,
        );
        final completions = <AsmrDownloadTaskSnapshot>[];
        final completed = Completer<AsmrDownloadTaskSnapshot>();
        manager.completedTasks.listen((task) {
          completions.add(task);
          if (!completed.isCompleted) completed.complete(task);
        });
        final destination = usesSaf
            ? 'content://downloads/tree/root'
            : tempDir.path;
        try {
          await manager.startDownload(
            work: _work(),
            selectedRoots: [
              _file(
                downloadUrl:
                    'http://${server.address.host}:${server.port}/track.mp3',
              ),
            ],
            destinationRoot: destination,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          );
          await documents.writeStarted.future.timeout(
            const Duration(seconds: 5));
          expect(requests, 0);
          expect(manager.getTask(_key(1))?.completedFilePaths, isEmpty);
          if (usesSaf) {
            expect(gateway.copiedRelativePaths, isEmpty);
          } else {
            expect(
              await File(
                path.join(tempDir.path, 'Work', 'Track.mp3')).exists(),
              isFalse,
            );
          }
          expect(
            documents.location?.basePath,
            manager.getTask(_key(1))?.workRootPath,
          );
          expect(documents.location?.usesSaf, usesSaf);
          expect(
            manager.getTask(_key(1))?.status,
            AsmrDownloadTaskStatus.preparing,
          );
          expect(await metadata.exists(), isFalse);
          expect(completions, isEmpty);

          documents.rejectWrite = true;
          documents.releaseWrite.complete();
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.failed,
            allowFailure: true,
          );
          expect(manager.getTask(_key(1))?.error, contains('metadata_write_failed'),
        );
          expect(manager.getTask(_key(1))?.completedFiles, 0);
          expect(requests, 0);
          expect(completions, isEmpty);

          documents.rejectWrite = false;
          final startedAt = manager.getTask(_key(1))!.startedAt;
          await manager.startDownload(
            work: _work(),
            selectedRoots: [
              _file(
                downloadUrl:
                    'http://${server.address.host}:${server.port}/track.mp3',
              ),
            ],
            destinationRoot: destination,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          );
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.completed);
          await completed.future.timeout(const Duration(seconds: 5));
          expect(completions, hasLength(1));
          expect(requests, 1);
          expect(titleAtFirstRequest, 'Work');
          expect(manager.getTask(_key(1))!.startedAt, startedAt);
          expect(manager.getTask(_key(1))?.completedFiles, 2);
          expect(
            manager.getTask(_key(1))?.downloadedBytes,
            manager.getTask(_key(1))?.totalBytes,
          );
          final detail = const AudioDetailJsonCodec().decode(
            await metadata.readAsBytes(),
            AudioDetailTarget.libraryRootFolder(
              manager.getTask(_key(1))!.workRootPath,
            ),
          );
          expect(detail.rjCode, 'RJ123456');
          expect(detail.workTitle, 'Work');
        } finally {
          if (!documents.releaseWrite.isCompleted) {
            documents.releaseWrite.complete();
          }
          await manager.shutdown();
          await server.close(force: true);
          await tempDir.delete(recursive: true);
        }
      });
  }

  for (final usesSaf in [false, true]) {
    for (final action in [
      'pause',
      'cancel_keep',
      'cancel_delete',
      'delete',
      'delete_failure',
      'shutdown',
    ]) {
      test('metadata committed during $action retains correct ownership '
          '(SAF: $usesSaf)', () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'asmr_early_metadata_',
        );
        final documents = _CompletionMetadataStore(tempDir.path);
        documents.rejectDelete = action == 'delete_failure';
        String? persisted;
        final gateway = _StatefulSafGateway();
        final manager = AsmrDownloadManager(
          fileCacheGateway: gateway,
          jsonDocumentStore: documents,
          persistTasks: action == 'shutdown',
          persistenceWriter: (payload) async => persisted = payload,
          stagingDirectoryProvider: () async => tempDir,
        );
        final metadata = File(path.join(tempDir.path, 'doujin-audio.json'));
        try {
          await manager.startDownload(
            work: _work(),
            selectedRoots: [
              _file(downloadUrl: 'https://example.invalid/track.mp3'),
            ],
            destinationRoot: usesSaf
                ? 'content://downloads/tree/root'
                : tempDir.path,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          );
          await documents.writeStarted.future.timeout(
            const Duration(seconds: 5),
          );
          final interrupted = switch (action) {
            'pause' => manager.pauseTask(_key(1)),
            'delete' => manager.deleteTask(_key(1)),
            'delete_failure' => manager.deleteTask(_key(1)),
            'shutdown' => manager.shutdown(),
            _ => manager.cancelTask(
              _key(1),
              deleteDownloaded: action == 'cancel_delete',
            ),
          };
          final checked = action == 'delete_failure'
              ? expectLater(interrupted, throwsA(isA<FileSystemException>()))
              : interrupted;
          documents.releaseWrite.complete();
          await checked.timeout(const Duration(seconds: 5));
          expect(
            await metadata.exists(),
            !['cancel_delete', 'delete'].contains(action),
          );
          if (action == 'shutdown') {
            final restored = AsmrDownloadManager(
              fileCacheGateway: gateway,
              jsonDocumentStore: documents,
              persistenceReader: () async => persisted,
              persistenceWriter: (payload) async => persisted = payload,
              stagingDirectoryProvider: () async => tempDir,
            );
            try {
              await restored.initialize();
              expect(restored.getTask(_key(1))?.completedFiles, 1);
              await restored.deleteTask(_key(1));
              expect(await metadata.exists(), isFalse);
            } finally {
              await restored.shutdown();
            }
          } else if (action == 'delete_failure') {
            expect(
              manager.getTask(_key(1))?.status,
              AsmrDownloadTaskStatus.failed,
            );
            documents.rejectDelete = false;
            await manager.deleteTask(_key(1));
            expect(await metadata.exists(), isFalse);
          } else if (action == 'pause') {
            final paused = manager.getTask(_key(1))!;
            expect(paused.status, AsmrDownloadTaskStatus.paused);
            expect(paused.completedFiles, 1);
            expect(paused.skippedFiles, 0);
            expect(paused.completedFilePaths, isEmpty);
            expect(paused.downloadedBytes, await metadata.length());
            await manager.deleteTask(_key(1));
            expect(await metadata.exists(), isFalse);
          } else {
            expect(manager.getTask(_key(1)), isNull);
          }
        } finally {
          if (!documents.releaseWrite.isCompleted) {
            documents.releaseWrite.complete();
          }
          await manager.shutdown();
          await tempDir.delete(recursive: true);
        }
      });
    }
  }

  test(
    'manual file retry saves missing metadata without double counting',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_retry_metadata_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var failDownload = true;
      server.listen((request) async {
        if (failDownload) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          request.response
            ..contentLength = 1
            ..add([7]);
        }
        await request.response.close();
      });
      final manager = _manager();
      final metadata = File(
        path.join(tempDir.path, 'Work', 'doujin-audio.json'),
      );
      final completions = <AsmrDownloadTaskSnapshot>[];
      final completed = Completer<AsmrDownloadTaskSnapshot>();
      manager.completedTasks.listen((task) {
        completions.add(task);
        if (!completed.isCompleted) completed.complete(task);
      });
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          automaticFileRetryCount: 0,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );
        expect(await metadata.exists(), isTrue);
        expect(manager.getTask(_key(1))?.completedFiles, 1);
        expect(completions, isEmpty);
        await metadata.delete();
        failDownload = false;
        expect(await manager.retryFailedFile(_key(1), 'Track.mp3'), isTrue);
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        await completed.future.timeout(const Duration(seconds: 5));
        expect(completions, hasLength(1));
        expect(await metadata.exists(), isTrue);
        expect(manager.getTask(_key(1))?.completedFiles, 2);
        expect(manager.getTask(_key(1))?.skippedFiles, 0);
        expect(manager.getTask(_key(1))?.failedFiles, 0);
      } finally {
        await manager.shutdown();
        await server.close(force: true);
        await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'generated metadata takes priority over a remote file with the same name',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_metadata_name_',
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            _file(
              downloadUrl: 'https://example.invalid/metadata.json',
              title: 'doujin-audio.json',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        final workRoot = manager.getTask(_key(1))!.workRootPath;
        final detail = const AudioDetailJsonCodec().decode(
          await File(path.join(workRoot, 'doujin-audio.json')).readAsBytes(),
          AudioDetailTarget.libraryRootFolder(workRoot),
        );
        expect(detail.rjCode, 'RJ123456');
        expect(detail.workTitle, 'Work');
        expect(manager.getTask(_key(1))?.completedFiles, 1);
        expect(manager.getTask(_key(1))?.skippedFiles, 1);
      } finally {
        await manager.shutdown();
        await tempDir.delete(recursive: true);
      }
    },
  );

  group('download metadata lookup', () {
    final preferred = DlsiteMetadata(
      rjCode: 'RJ123456',
      workTitle: 'DLsite 作品',
      circleName: 'DLsite 社团',
      voiceActors: ['DLsite 声优'],
      tags: ['DLsite 标签'],
      releaseDate: DateTime(2026, 10, 3),
      rating: 4.9,
    );

    for (final usesSaf in [false, true]) {
      for (final fails in [false, true]) {
        test('saves ${fails ? "catalog fallback" : "preferred lookup data"} '
            'before media (SAF: $usesSaf)', () async {
          final root = await Directory.systemTemp.createTemp('lookup_backup_');
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final documents = _CompletionMetadataStore(root.path)
            ..releaseWrite.complete();
          final json = File(path.join(root.path, 'doujin-audio.json'));
          final codes = <String>[];
          var requests = 0;
          server.listen((request) async {
            requests++;
            expect(await json.exists(), isTrue);
            request.response
              ..contentLength = 1
              ..add([7]);
            await request.response.close();
          });
          final manager = AsmrDownloadManager(
            fileCacheGateway: _StatefulSafGateway(),
            jsonDocumentStore: documents,
            stagingDirectoryProvider: () async => root,
            persistTasks: false,
            metadataLookup: (code) async {
              codes.add(code);
              if (fails) throw const SocketException('metadata unavailable');
              return preferred;
            },
          );
          try {
            await manager.startDownload(
              work: _work(
                voiceActors: ['Catalog actor'],
                tags: ['Catalog tag'],
                releaseDate: DateTime(2024, 5, 6),
                duration: const Duration(minutes: 20),
                dlCount: 1234,
                rating: 3.5,
              ),
              selectedRoots: [
                _file(downloadUrl: 'http://127.0.0.1:${server.port}/track.mp3'),
              ],
              destinationRoot: usesSaf
                  ? 'content://downloads/tree/root'
                  : root.path,
              conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
              saveCover: false,
            );
            await _waitForTaskStatus(
              manager,
              1,
              AsmrDownloadTaskStatus.completed,
            );
            final task = manager.getTask(_key(1))!;
            final bytes = await json.readAsBytes();
            final detail = const AudioDetailJsonCodec().decode(
              bytes,
              AudioDetailTarget.libraryRootFolder(task.workRootPath),
            );
            expect(codes, ['RJ123456']);
            expect(requests, 1);
            expect(detail.workTitle, fails ? 'Work' : preferred.workTitle);
            expect(detail.circleName, fails ? 'Circle' : preferred.circleName);
            expect(
              detail.voiceActors,
              fails ? ['Catalog actor'] : preferred.voiceActors,
            );
            expect(detail.tags, fails ? ['Catalog tag'] : preferred.tags);
            expect(
              detail.releaseDate,
              fails ? DateTime(2024, 5, 6) : preferred.releaseDate,
            );
            expect(detail.rating, fails ? 3.5 : preferred.rating);
            expect(detail.duration, const Duration(minutes: 20));
            expect(detail.salesCount, 1234);
            expect(task.totalBytes, bytes.length + 1);
            expect(task.downloadedBytes, task.totalBytes);
            expect(task.completedFiles, 2);
          } finally {
            await manager.shutdown();
            await server.close(force: true);
            await root.delete(recursive: true);
          }
        });
      }
    }

    for (final missingRj in [false, true]) {
      test(
        'skips lookup when ${missingRj ? "RJ is absent" : "metadata is disabled"}',
        () async {
          final root = await Directory.systemTemp.createTemp(
            'lookup_disabled_',
          );
          var calls = 0;
          final manager = _manager(
            metadataLookup: (code) async {
              calls++;
              return preferred;
            },
          );
          final work = _work(sourceId: missingRj ? '' : null);
          try {
            await manager.startDownload(
              work: work,
              selectedRoots: [
                AsmrTrackFile.fromJson(const {
                  'type': 'folder',
                  'title': 'Empty',
                  'children': <Object?>[],
                }),
              ],
              destinationRoot: root.path,
              conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
              saveMetadata: missingRj,
              saveCover: false,
            );
            await _waitForTaskStatus(
              manager,
              1,
              AsmrDownloadTaskStatus.completed,
              workKey: work.workKey,
            );
            expect(calls, 0);
            final json = File(
              path.join(
                manager.getTask(work.workKey)!.workRootPath,
                'doujin-audio.json',
              ),
            );
            expect(await json.exists(), missingRj);
          } finally {
            await manager.shutdown();
            await root.delete(recursive: true);
          }
        },
      );
    }

    test('preserves existing JSON despite preferred lookup data', () async {
      final root = await Directory.systemTemp.createTemp('lookup_existing_');
      final json = File(path.join(root.path, 'Work', 'doujin-audio.json'));
      const saved = '{"workTitle":"User edited metadata"}';
      await json.parent.create(recursive: true);
      await json.writeAsString(saved);
      final manager = _manager(metadataLookup: (_) async => preferred);
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: [
            AsmrTrackFile.fromJson(const {
              'type': 'folder',
              'title': 'Empty',
              'children': <Object?>[],
            }),
          ],
          destinationRoot: root.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveCover: false,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        expect(await json.readAsString(), saved);
      } finally {
        await manager.shutdown();
        await root.delete(recursive: true);
      }
    });

    for (final usesSaf in [false, true]) {
      for (final action in ['pause', 'cancel', 'shutdown']) {
        test('$action interrupts lookup before JSON or media '
            '(SAF: $usesSaf)', () async {
          final root = await Directory.systemTemp.createTemp(
            'lookup_interrupt_',
          );
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final documents = _CompletionMetadataStore(root.path)
            ..releaseWrite.complete();
          final firstLookup = Completer<DlsiteMetadata>();
          final lookupStarted = Completer<void>();
          var calls = 0;
          var requests = 0;
          server.listen((request) async {
            requests++;
            request.response
              ..contentLength = 1
              ..add([7]);
            await request.response.close();
          });
          final manager = AsmrDownloadManager(
            fileCacheGateway: _StatefulSafGateway(),
            jsonDocumentStore: documents,
            stagingDirectoryProvider: () async => root,
            persistTasks: false,
            metadataLookup: (_) {
              calls++;
              if (calls != 1) return Future.value(preferred);
              lookupStarted.complete();
              return firstLookup.future;
            },
          );
          Future<void> start() => manager.startDownload(
            work: _work(),
            selectedRoots: [
              _file(downloadUrl: 'http://127.0.0.1:${server.port}/track.mp3'),
            ],
            destinationRoot: usesSaf
                ? 'content://downloads/tree/root'
                : root.path,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
            saveCover: false,
          );
          try {
            await start();
            await lookupStarted.future.timeout(const Duration(seconds: 5));
            final interrupt = switch (action) {
              'pause' => manager.pauseTask(_key(1)),
              'cancel' => manager.cancelTask(_key(1)),
              _ => manager.shutdown(),
            };
            await interrupt.timeout(const Duration(seconds: 2));
            expect(documents.writeStarted.isCompleted, isFalse);
            expect(requests, 0);
            firstLookup.complete(preferred.copyWith(workTitle: 'Stale result'));
            await Future<void>.delayed(const Duration(milliseconds: 20));
            expect(documents.writeStarted.isCompleted, isFalse);
            expect(requests, 0);
            if (action == 'shutdown') return;
            if (action == 'pause') {
              await manager.resumeTask(_key(1));
            } else {
              await start();
            }
            await _waitForTaskStatus(
              manager,
              1,
              AsmrDownloadTaskStatus.completed,
            );
            expect(calls, 2);
            expect(requests, 1);
            final detail = const AudioDetailJsonCodec().decode(
              await File(
                path.join(root.path, 'doujin-audio.json'),
              ).readAsBytes(),
              AudioDetailTarget.libraryRootFolder(
                manager.getTask(_key(1))!.workRootPath,
              ),
            );
            expect(detail.workTitle, preferred.workTitle);
          } finally {
            if (!firstLookup.isCompleted) firstLookup.complete(preferred);
            await manager.shutdown();
            await server.close(force: true);
            await root.delete(recursive: true);
          }
        });
      }
    }
  });

  test('download backup includes ASMR.ONE extended metadata', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_backup_',
    );
    final manager = _manager();
    final work = _work(
      releaseDate: DateTime(2024, 5, 6),
      duration: const Duration(hours: 1, minutes: 2, seconds: 3),
      dlCount: 1234,
      rating: 4.5,
    );
    try {
      await manager.startDownload(
        work: work,
        selectedRoots: <AsmrTrackFile>[
          AsmrTrackFile(
            hash: 'folder',
            title: 'Folder',
            type: 'folder',
            streamUrl: null,
            downloadUrl: null,
            lowQualityUrl: null,
            duration: Duration.zero,
            size: 0,
            children: const <AsmrTrackFile>[],
            workId: 1,
            workTitle: 'Work',
            sourceId: 'RJ123456',
            relativePath: 'Folder',
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      final backupPath =
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}doujin-audio.json';
      final detail = const AudioDetailJsonCodec().decode(
        File(backupPath).readAsBytesSync(),
        AudioDetailTarget.libraryRootFolder(
          '${tempDir.path}${Platform.pathSeparator}Work',
        ),
      );
      expect(detail.releaseDate, DateTime(2024, 5, 6));
      expect(detail.duration, const Duration(hours: 1, minutes: 2, seconds: 3));
      expect(detail.salesCount, 1234);
      expect(detail.rating, 4.5);
    } finally {
      manager.dispose();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });

  test(
    'download preserves every existing JSON file for every conflict policy',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      server.listen((request) async {
        requestCount++;
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentLength = 2
          ..write('{}');
        await request.response.close();
      });
      try {
        for (final policy in AsmrDownloadConflictPolicy.values) {
          final tempDir = await Directory.systemTemp.createTemp(
            'asmr_download_preserve_any_json_',
          );
          final manager = _manager();
          try {
            final workFolder = Directory(
              '${tempDir.path}${Platform.pathSeparator}Work',
            );
            await workFolder.create();
            final jsonFile = File(
              '${workFolder.path}${Platform.pathSeparator}Metadata.JSON',
            );
            final backup = File(
              '${workFolder.path}${Platform.pathSeparator}doujin-audio.json',
            );
            const originalJson = '{\n  "external": true\n}\n';
            const originalBackup = '{"externalMetadata":true}';
            await jsonFile.writeAsString(originalJson, flush: true);
            await backup.writeAsString(originalBackup, flush: true);

            await manager.startDownload(
              work: _work(),
              selectedRoots: <AsmrTrackFile>[
                _file(
                  downloadUrl:
                      'http://${server.address.host}:${server.port}/metadata.json',
                  size: 2,
                  title: 'Metadata.JSON ',
                ),
              ],
              destinationRoot: tempDir.path,
              conflictPolicy: policy,
            );
            await _waitForTaskStatus(
              manager,
              1,
              AsmrDownloadTaskStatus.completed,
            );

            expect(await jsonFile.readAsString(), originalJson);
            expect(await backup.readAsString(), originalBackup);
            expect(manager.getTask(_key(1))?.skippedFiles, 2);
          } finally {
            manager.dispose();
            if (await tempDir.exists()) await tempDir.delete(recursive: true);
          }
        }
        expect(requestCount, 0);
      } finally {
        await server.close(force: true);
      }
    },
  );

  test('new local JSON download commits through the document store', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_new_json_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    const payload = '{"remote":true}';
    server.listen((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.set(HttpHeaders.etagHeader, '"metadata"')
        ..headers.contentLength = utf8.encode(payload).length
        ..write(payload);
      await request.response.close();
    });
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl:
                'http://${server.address.host}:${server.port}/metadata.json',
            size: utf8.encode(payload).length,
            title: 'Metadata.JSON',
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      final target = File(
        '${tempDir.path}${Platform.pathSeparator}Work'
        '${Platform.pathSeparator}Metadata.JSON',
      );
      expect(await target.readAsString(), payload);
      expect(await File('${target.path}.doujin.part').exists(), isFalse);
      expect(manager.getTask(_key(1))?.completedFiles, 1);
      expect(manager.getTask(_key(1))?.skippedFiles, 0);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('SAF download never copies over an existing JSON file', () async {
    final gateway = _ExistingJsonSafGateway();
    final manager = AsmrDownloadManager(
      fileCacheGateway: gateway,
      temporaryDirectoryProvider: () async => Directory.systemTemp,
      persistTasks: false,
    );
    const destinationRoot =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl: 'https://example.invalid/Metadata.JSON',
            size: 128,
            title: 'Metadata.JSON',
          ),
        ],
        destinationRoot: destinationRoot,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(manager.getTask(_key(1))?.skippedFiles, 1);
      expect(gateway.copyCount, 0);
    } finally {
      manager.dispose();
    }
  });

  test('cancel never deletes a SAF root whose existence check failed', () async {
    final gateway = _UnknownExistingRootSafGateway();
    final manager = AsmrDownloadManager(
      fileCacheGateway: gateway,
      temporaryDirectoryProvider: () async => Directory.systemTemp,
      persistTasks: false,
    );
    const destinationRoot =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl: 'https://example.invalid/track.mp3',
            size: 128,
            title: 'track.mp3',
          ),
        ],
        destinationRoot: destinationRoot,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(
        manager,
        1,
        AsmrDownloadTaskStatus.failed,
        allowFailure: true,
      );

      final workRoot = manager.getTask(_key(1))!.workRootPath;
      await manager.cancelTask(_key(1));

      expect(gateway.deletedPaths, isNot(contains(workRoot)));
    } finally {
      manager.dispose();
    }
  });

  test(
    'metadata backup can be disabled without affecting file totals',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_without_metadata_',
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            AsmrTrackFile(
              hash: 'folder',
              title: 'Folder',
              type: 'folder',
              streamUrl: null,
              downloadUrl: null,
              lowQualityUrl: null,
              duration: Duration.zero,
              size: 0,
              children: const <AsmrTrackFile>[],
              workId: 1,
              workTitle: 'Work',
              sourceId: 'RJ123456',
              relativePath: 'Folder',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.skip,
          saveMetadata: false,
          folderNameFields: const [
            AsmrDownloadFolderNameField.rjCode,
            AsmrDownloadFolderNameField.workTitle,
          ],
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        final task = manager.getTask(_key(1))!;
        expect(task.workFolderName, 'RJ123456 - Work');
        expect(task.saveMetadata, isFalse);
        expect(task.totalFiles, 0);
        expect(task.completedFiles, 0);
        expect(task.totalBytes, 0);
        expect(task.downloadedBytes, 0);
        expect(
          await File(
            '${tempDir.path}${Platform.pathSeparator}RJ123456 - Work'
            '${Platform.pathSeparator}doujin-audio.json',
          ).exists(),
          isFalse,
        );
      } finally {
        manager.dispose();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('removing a task entry keeps downloaded files', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_remove_entry_',
    );
    final downloadedFile = File(
      '${tempDir.path}${Platform.pathSeparator}Work'
      '${Platform.pathSeparator}Track.mp3',
    );
    await downloadedFile.create(recursive: true);
    await downloadedFile.writeAsBytes(const <int>[1, 2, 3]);
    final manager = _manager();
    manager.debugSetCurrentTaskForTesting(_failedTaskSnapshot(tempDir.path));

    try {
      await manager.cancelTask(_key(1), deleteDownloaded: false);

      expect(manager.getTask(_key(1)), isNull);
      expect(await downloadedFile.readAsBytes(), const <int>[1, 2, 3]);
    } finally {
      manager.dispose();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('deleting a task removes downloaded content', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_delete_task_',
    );
    final workDir = Directory('${tempDir.path}${Platform.pathSeparator}Work');
    final downloadedFile = File(
      '${workDir.path}${Platform.pathSeparator}Track.mp3',
    );
    await downloadedFile.create(recursive: true);
    await downloadedFile.writeAsBytes(const <int>[1, 2, 3]);
    final manager = _manager();
    manager.debugSetCurrentTaskForTesting(_failedTaskSnapshot(tempDir.path));
    manager.debugRecordCreatedOutputPathForTesting(
      _key(1), downloadedFile.path,
    );

    try {
      await manager.deleteTask(_key(1));

      expect(manager.getTask(_key(1)), isNull);
      expect(await workDir.exists(), isFalse);
    } finally {
      manager.dispose();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('SAF skip preserves existing files and reports failed writes', () async {
    final tempDir = await Directory.systemTemp.createTemp('asmr_saf_skip_');
    addTearDown(() => tempDir.delete(recursive: true));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String>[];
    server.listen((request) async {
      requests.add(request.uri.path);
      request.response
        ..contentLength = 1
        ..add(const [1]);
      await request.response.close();
    });
    const root = 'content://downloads/tree/root';
    final gateway = _StatefulSafGateway()
      ..existingPaths.add('$root::Work/Existing.mp3')
      ..rejectCopy = true;
    final manager = AsmrDownloadManager(
      fileCacheGateway: gateway,
      stagingDirectoryProvider: () async => tempDir,
      persistTasks: false,
    );
    addTearDown(manager.shutdown);

    await manager.startDownload(
      work: _work(),
      selectedRoots: [
        for (final name in ['Existing.mp3', 'Missing.mp3'])
          _file(
            title: name,
            downloadUrl: 'http://${server.address.host}:${server.port}/$name',
          ),
      ],
      destinationRoot: root,
      customWorkFolderName: 'Work',
      conflictPolicy: AsmrDownloadConflictPolicy.skip,
      saveMetadata: false,
    );
    await _waitForTaskStatus(
      manager,
      1,
      AsmrDownloadTaskStatus.failed,
      allowFailure: true,
    );

    final task = manager.getTask(_key(1))!;
    expect(task.skippedFiles, 1);
    expect(task.failedFilePaths, {'Missing.mp3'});
    expect(gateway.existingPaths, {'$root::Work/Existing.mp3'});
    expect(requests, ['/Missing.mp3']);
  });

  test('deleting a task preserves pre-existing skipped media and metadata', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_skip_preserves_',
    );
    final existingFile = File(
      '${tempDir.path}${Platform.pathSeparator}Work'
      '${Platform.pathSeparator}Track.mp3',
    );
    await existingFile.create(recursive: true);
    await existingFile.writeAsBytes(const <int>[1, 2, 3]);
    final existingMetadata = File(
      '${tempDir.path}${Platform.pathSeparator}Work'
      '${Platform.pathSeparator}doujin-audio.json',
    );
    await existingMetadata.writeAsString('user metadata');
    final existingCover = File(
      '${tempDir.path}${Platform.pathSeparator}Work'
      '${Platform.pathSeparator}cover${Platform.pathSeparator}cover.jpg',
    );
    await existingCover.create(recursive: true);
    await existingCover.writeAsBytes(const <int>[4, 5, 6]);
    final manager = _manager();
    manager.debugSetCurrentTaskForTesting(
      _failedTaskSnapshot(tempDir.path).copyWith(
        coverOutputPath: existingCover.path,
        completedFilePaths: const {'Track.mp3', 'cover/cover.cover'},
        skippedFiles: 3,
        completedFiles: 0,
      ),
    );

    try {
      await manager.deleteTask(_key(1));

      expect(manager.getTask(_key(1)), isNull);
      expect(await existingFile.readAsBytes(), const <int>[1, 2, 3]);
      expect(await existingMetadata.readAsString(), 'user metadata');
      expect(await existingCover.readAsBytes(), const <int>[4, 5, 6]);
    } finally {
      manager.dispose();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  },
  );

  test('starting the same work again does not retain old output ownership', () async {
    final oldRoot = await Directory.systemTemp.createTemp('asmr_download_old_',
      );
    final newRoot = await Directory.systemTemp.createTemp('asmr_download_new_',
      );
    final oldFile = File(path.join(oldRoot.path, 'Work', 'Track.mp3'));
    final newFile = File(path.join(newRoot.path, 'Work', 'Track.mp3'));
    await oldFile.create(recursive: true);
    await oldFile.writeAsBytes(const <int>[1, 2, 3]);
    await newFile.create(recursive: true);
    await newFile.writeAsBytes(const <int>[4, 5, 6]);
    final manager = _manager();
    manager.debugSetCurrentTaskForTesting(
      _failedTaskSnapshot(oldRoot.path,
        ).copyWith(
        status: AsmrDownloadTaskStatus.completed),
    );
    manager.debugRecordCreatedOutputPathForTesting(_key(1), oldFile.path);

    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: 'https://example.invalid/track.mp3', size: 3),
        ],
        destinationRoot: newRoot.path,
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        saveMetadata: false,
        saveCover: false,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
      await manager.deleteTask(_key(1));

      expect(await oldFile.readAsBytes(), const <int>[1, 2, 3]);
      expect(await newFile.readAsBytes(), const <int>[4, 5, 6]);
    } finally {
      manager.dispose();
      if (await oldRoot.exists()) await oldRoot.delete(recursive: true);
      if (await newRoot.exists()) await newRoot.delete(recursive: true);
    }
  },
  );

  test('restored task deletes only files it created before restart', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppPreferences.init();
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_restored_delete_',
    );
    final createdFile = File(path.join(tempDir.path, 'Work', 'Owned.mp3'));
    final skippedFile = File(path.join(tempDir.path, 'Work', 'Track.mp3'));
    await createdFile.create(recursive: true);
    await createdFile.writeAsBytes(const <int>[1, 2, 3]);
    await skippedFile.writeAsBytes(const <int>[4, 5, 6]);
    final firstManager = AsmrDownloadManager();
    AsmrDownloadManager? restoredManager;

    try {
      firstManager.debugSetCurrentTaskForTesting(
        _failedTaskSnapshot(tempDir.path).copyWith(
          status: AsmrDownloadTaskStatus.paused,
          completedFilePaths: const {'Owned.mp3', 'Track.mp3'},
          completedFiles: 1,
          skippedFiles: 1,
          selectedRoots: <AsmrTrackFile>[
            _file(
              title: 'Owned.mp3',
              downloadUrl: 'https://example.invalid/owned.mp3',
            ),
            _file(downloadUrl: 'https://example.invalid/track.mp3'),
          ],
        ),
      );
      firstManager.debugRecordCreatedOutputPathForTesting(
        _key(1),
        createdFile.path,
      );
      await firstManager.flushPersistence();
      await firstManager.shutdown();

      restoredManager = AsmrDownloadManager();
      await restoredManager.initialize();
      expect(restoredManager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.paused,
      );
      await restoredManager.deleteTask(_key(1));

      expect(await createdFile.exists(), isFalse);
      expect(await skippedFile.readAsBytes(), const <int>[4, 5, 6]);
    } finally {
      await restoredManager?.shutdown();
      await firstManager.shutdown();
      await AppPreferences.remove(AppPreferences.asmrDownloadTasksKey);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('deleting a task only removes its files and preserves unrelated files in folder', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_delete_preserves_',
    );
    final workDir = Directory('${tempDir.path}${Platform.pathSeparator}Work');
    final downloadedTrack = File(
      '${workDir.path}${Platform.pathSeparator}Track.mp3',
    );
    final unrelatedFile = File(
      '${workDir.path}${Platform.pathSeparator}unrelated_user_note.txt',
    );
    final subDir = Directory('${workDir.path}${Platform.pathSeparator}SubFolder',
      );
    final unrelatedSubFile = File(
      '${subDir.path}${Platform.pathSeparator}other.txt',
    );
    await downloadedTrack.create(recursive: true);
    await downloadedTrack.writeAsBytes(const <int>[1, 2, 3]);
    await unrelatedFile.create(recursive: true);
    await unrelatedFile.writeAsString('keep me');
    await unrelatedSubFile.create(recursive: true);
    await unrelatedSubFile.writeAsString('keep sub');

    final manager = _manager();
    manager.debugSetCurrentTaskForTesting(
      _failedTaskSnapshot(tempDir.path));
    manager.debugRecordCreatedOutputPathForTesting(
        _key(1), downloadedTrack.path,
      );

    try {
      await manager.deleteTask(_key(1));

      expect(manager.getTask(_key(1)), isNull);
      expect(await downloadedTrack.exists(), isFalse);
      expect(await unrelatedFile.exists(), isTrue);
      expect(await unrelatedFile.readAsString(), 'keep me');
      expect(await unrelatedSubFile.exists(), isTrue);
      expect(await unrelatedSubFile.readAsString(), 'keep sub');
      expect(await workDir.exists(), isTrue);
    } finally {
      manager.dispose();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  },
  );

  test(
    'deleting a task prunes only empty ancestors of its downloaded files',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_prune_sub_',
      );
      final workDir = Directory(path.join(tempDir.path, 'Work'));
      final discDir = Directory(path.join(workDir.path, 'Disc1'));
      final nestedDir = Directory(path.join(discDir.path, 'Nested'));
      final trackFile = File(path.join(nestedDir.path, 'Track.mp3'));
      final userFile = File(path.join(workDir.path, 'user.txt'));
      final unrelatedEmptyDir = Directory(path.join(workDir.path, 'Empty'));

      await trackFile.create(recursive: true);
      await trackFile.writeAsBytes(const <int>[1, 2, 3]);
      await userFile.writeAsString('user content');
      await unrelatedEmptyDir.create();

      final manager = _manager();
      manager.debugSetCurrentTaskForTesting(
        _failedTaskSnapshot(
          tempDir.path,
          completedFilePaths: const {'Disc1/Nested/Track.mp3'},
        ),
      );
      manager.debugRecordCreatedOutputPathForTesting(_key(1), trackFile.path);

      try {
        await manager.deleteTask(_key(1));

        expect(manager.getTask(_key(1)), isNull);
        expect(await trackFile.exists(), isFalse);
        expect(await nestedDir.exists(), isFalse);
        expect(await discDir.exists(), isFalse);
        expect(await userFile.exists(), isTrue);
        expect(await unrelatedEmptyDir.exists(), isTrue);
      } finally {
        await manager.shutdown();
        await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'canceling a paused download removes task and downloaded files',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_cancel_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((request) async {
          if (request.uri.path == '/other.mp3') {
            request.response.headers.contentLength = 3;
            request.response.add(const <int>[1, 2, 3]);
            await request.response.close();
            return;
          }
          request.response.statusCode = HttpStatus.ok;
          request.response.headers.contentLength = 1024 * 1024;
          final chunk = List<int>.filled(16 * 1024, 7);
          try {
            for (var i = 0; i < 64; i++) {
              request.response.add(chunk);
              await request.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          } catch (_) {
            // The downloader closes the socket when cancellation is requested.
          } finally {
            await request.response.close().catchError((_) {});
          }
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(id: 2),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/other.mp3',
              size: 3,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 2, AsmrDownloadTaskStatus.completed);
        final otherFile = File(
          path.join(manager.getTask(_key(2))!.workRootPath, 'Track.mp3'),
        );
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
              size: 1024 * 1024,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );

        await _waitForLiveTask(manager);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await manager.pauseTask(_key(1));
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.paused);
        await manager.cancelTask(_key(1)).timeout(const Duration(seconds: 5));

        expect(manager.getTask(_key(1)), isNull);
        final workDirectory = Directory(
          '${tempDir.path}${Platform.pathSeparator}Work',
        );
        expect(await workDirectory.exists(), isTrue);
        expect(await workDirectory.list().toList(), isEmpty);
        expect(await otherFile.readAsBytes(), const <int>[1, 2, 3]);
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    },
  );

  test(
    'canceling preserves a work directory that existed before the task',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_existing_',
      );
      final workDir = Directory('${tempDir.path}${Platform.pathSeparator}Work');
      await workDir.create(recursive: true);
      final sentinel = File('${workDir.path}${Platform.pathSeparator}keep.txt');
      await sentinel.writeAsString('keep');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((request) async {
          request.response.headers.contentLength = 1024 * 1024;
          final chunk = List<int>.filled(16 * 1024, 7);
          try {
            for (var i = 0; i < 64; i++) {
              request.response.add(chunk);
              await request.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          } finally {
            await request.response.close().catchError((_) {});
          }
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
              size: 1024 * 1024,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForLiveTask(manager);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await manager.cancelTask(_key(1)).timeout(const Duration(seconds: 5));

        expect(await sentinel.readAsString(), 'keep');
        expect(
          await File(
            '${workDir.path}${Platform.pathSeparator}Track.mp3.doujin.part',
          ).exists(),
          isFalse,
        );
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'cancel completion allows an immediate retry of the same work',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_retry_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      final firstRequestStarted = Completer<void>();
      unawaited(
        server.forEach((request) async {
          requestCount++;
          if (requestCount == 1 && !firstRequestStarted.isCompleted) {
            firstRequestStarted.complete();
          }
          const chunks = 64;
          request.response.headers.contentLength = 1024 * 1024;
          try {
            for (var i = 0; i < chunks; i++) {
              request.response.add(List<int>.filled(16 * 1024, 7));
              await request.response.flush();
              if (requestCount == 1) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
            }
          } catch (_) {
            // The first request is expected to be closed by cancellation.
          } finally {
            await request.response.close().catchError((_) {});
          }
        }),
      );
      final manager = _manager();
      try {
        final file = _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/track.mp3',
          size: 1024 * 1024,
        );
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[file],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.downloading,
        );
        await firstRequestStarted.future.timeout(const Duration(seconds: 5));
        await manager.cancelTask(_key(1));

        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[file],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(requestCount, 2);
        expect(
          await File(
            '${tempDir.path}${Platform.pathSeparator}Work'
            '${Platform.pathSeparator}Track.mp3',
          ).length(),
          1024 * 1024,
        );
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('rejects download paths that can escape the work directory', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_invalid_path_',
    );
    final manager = _manager();
    try {
      for (final invalidPath in <String>[
        '../outside.mp3',
        r'..\outside.mp3',
        '/absolute.mp3',
        r'C:\absolute.mp3',
        '//server/share.mp3',
        'folder//track.mp3',
        './track.mp3',
      ]) {
        await expectLater(
          manager.startDownload(
            work: _work(),
            selectedRoots: <AsmrTrackFile>[
              _file(title: invalidPath, downloadUrl: 'http://localhost/file'),
            ],
            destinationRoot: tempDir.path,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          ),
          throwsFormatException,
          reason: invalidPath,
        );
      }

      expect(
        await Directory(
          '${tempDir.path}${Platform.pathSeparator}Work',
        ).exists(),
        isFalse,
      );
    } finally {
      manager.dispose();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test(
    'a transient file failure retries without blocking sibling downloads',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_file_retry_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      const bytes = <int>[1, 2, 3, 4];
      final retryResponseStarted = Completer<void>();
      final releaseRetryResponse = Completer<void>();
      var retryRequests = 0;
      var siblingRequests = 0;
      unawaited(
        server.forEach((request) async {
          if (request.uri.path.endsWith('retry.mp3')) {
            retryRequests++;
            if (retryRequests == 1) {
              request.response.statusCode = HttpStatus.serviceUnavailable;
              await request.response.close();
              return;
            }
            retryResponseStarted.complete();
            await releaseRetryResponse.future;
          } else {
            siblingRequests++;
          }
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
        }),
      );
      final manager = _manager();
      var observedRetry = false;
      manager.taskStream(_key(1)).skip(1).listen((task) {
        observedRetry =
            observedRetry || task?.fileRetryAttempts['retry.mp3'] == 1;
      });
      try {
        final baseUrl = 'http://${server.address.host}:${server.port}';
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              title: 'retry.mp3',
              downloadUrl: '$baseUrl/retry.mp3',
              size: bytes.length,
            ),
            _file(
              title: 'sibling.mp3',
              downloadUrl: '$baseUrl/sibling.mp3',
              size: bytes.length,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForFileRetryAttempt(manager, 1, 'retry.mp3', 1);
        await retryResponseStarted.future.timeout(const Duration(seconds: 5));

        final retryingTask = manager.getTask(_key(1));
        expect(retryingTask?.status, AsmrDownloadTaskStatus.downloading);
        expect(retryingTask?.fileRetryAttempts, isEmpty);

        releaseRetryResponse.complete();
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(retryRequests, 2);
        expect(siblingRequests, 1);
        expect(observedRetry, isTrue);
        expect(manager.getTask(_key(1))?.failedFiles, 0);
        expect(manager.getTask(_key(1))?.fileRetryAttempts, isEmpty);
        expect(
          await File(
            '${tempDir.path}${Platform.pathSeparator}Work'
            '${Platform.pathSeparator}retry.mp3',
          ).readAsBytes(),
          bytes,
        );
      } finally {
        if (!releaseRetryResponse.isCompleted) releaseRetryResponse.complete();
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('a truncated file resumes from its partial staging file', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_truncated_retry_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bytes = List<int>.generate(1024, (index) => index % 251);
    final rangeStarts = <int>[];
    unawaited(
      server.forEach((request) async {
        request.response.headers.set(HttpHeaders.etagHeader, '"stable"');
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range == null) {
          rangeStarts.add(0);
          request.response.add(bytes.take(128).toList());
        } else {
          final start = int.parse(
            RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
          );
          rangeStarts.add(start);
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${bytes.length - 1}/${bytes.length}',
          );
          final remaining = bytes.sublist(start);
          request.response.contentLength = remaining.length;
          request.response.add(remaining);
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            title: 'track.mp3',
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
            size: bytes.length,
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(rangeStarts, <int>[0, 128]);
      expect(
        manager.getTask(_key(1))?.downloadedBytes,
        manager.getTask(_key(1))?.totalBytes,
      );
      expect(
        await File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}track.mp3',
        ).readAsBytes(),
        bytes,
      );
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test(
    'changed entity restarts instead of mixing staging bytes',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_changed_entity_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final firstBytes = List<int>.filled(1024, 1);
      final replacementBytes = List<int>.filled(1024, 2);
      final ranges = <String?>[];
      final ifRanges = <String?>[];
      var requestCount = 0;
      unawaited(
        server.forEach((request) async {
          requestCount++;
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          ifRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
          if (requestCount == 1) {
            request.response.headers.set(HttpHeaders.etagHeader, '"entity-a"');
            request.response.add(firstBytes.take(128).toList());
          } else if (requestCount == 2) {
            const start = 128;
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers
              ..set(HttpHeaders.etagHeader, '"entity-b"')
              ..set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-${replacementBytes.length - 1}/'
                '${replacementBytes.length}',
              );
            final remaining = replacementBytes.sublist(start);
            request.response.contentLength = remaining.length;
            request.response.add(remaining);
          } else {
            request.response.headers.set(HttpHeaders.etagHeader, '"entity-b"');
            request.response.contentLength = replacementBytes.length;
            request.response.add(replacementBytes);
          }
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              title: 'changed.mp3',
              downloadUrl:
                  'http://${server.address.host}:${server.port}/changed.mp3',
              size: replacementBytes.length,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(ranges, <String?>[null, 'bytes=128-', null]);
        expect(ifRanges, <String?>[null, '"entity-a"', null]);
        expect(
          await File(
            '${tempDir.path}${Platform.pathSeparator}Work'
            '${Platform.pathSeparator}changed.mp3',
          ).readAsBytes(),
          replacementBytes,
        );
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    });

  test('a ranged request receiving 200 overwrites the partial file', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_range_200_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final oldBytes = List<int>.filled(1024, 1);
    final currentBytes = List<int>.filled(1024, 2);
    final ranges = <String?>[];
    final ifRanges = <String?>[];
    var requestCount = 0;
    unawaited(
      server.forEach((request) async {
        requestCount++;
        ranges.add(request.headers.value(HttpHeaders.rangeHeader));
        ifRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
        if (requestCount == 1) {
          request.response.headers.set(HttpHeaders.etagHeader, '"old"');
          request.response.add(oldBytes.take(128).toList());
        } else {
          request.response.headers.set(HttpHeaders.etagHeader, '"current"');
          request.response.contentLength = currentBytes.length;
          request.response.add(currentBytes);
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            title: 'range-200.mp3',
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
            size: currentBytes.length,
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(ranges, <String?>[null, 'bytes=128-']);
      expect(ifRanges, <String?>[null, '"old"']);
      expect(
        await File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}range-200.mp3',
        ).readAsBytes(),
        currentBytes,
      );
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('a 206 response without a validator restarts the download', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_206_no_validator_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bytes = List<int>.generate(1024, (index) => index % 233);
    final ranges = <String?>[];
    var requestCount = 0;
    unawaited(
      server.forEach((request) async {
        requestCount++;
        ranges.add(request.headers.value(HttpHeaders.rangeHeader));
        if (requestCount == 1) {
          request.response.headers.set(HttpHeaders.etagHeader, '"first"');
          request.response.add(bytes.take(128).toList());
        } else if (requestCount == 2) {
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 128-${bytes.length - 1}/${bytes.length}',
          );
          final remaining = bytes.sublist(128);
          request.response.contentLength = remaining.length;
          request.response.add(remaining);
        } else {
          request.response.headers.set(HttpHeaders.etagHeader, '"current"');
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            title: 'missing-validator.mp3',
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
            size: bytes.length,
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(ranges, <String?>[null, 'bytes=128-', null]);
      expect(
        await File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}missing-validator.mp3',
        ).readAsBytes(),
        bytes,
      );
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  for (final invalidRange in [
    'unknown-total',
    'early-end',
    'wrong-length',
    'weak-tag',
  ]) {
    test(
      'invalid resumed response restarts from zero ($invalidRange)',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'asmr_invalid_range_',
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final bytes = List<int>.generate(1024, (index) => index % 227);
        final ranges = <String?>[];
        server.listen((request) async {
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          request.response.headers.set(HttpHeaders.etagHeader, '"stable"');
          if (ranges.length == 1) {
            request.response.add(bytes.sublist(0, 128));
          } else if (ranges.length == 2) {
            expect(
              request.headers.value(HttpHeaders.ifRangeHeader),
              '"stable"',
            );
            request.response.statusCode = HttpStatus.partialContent;
            final total = invalidRange == 'unknown-total' ? '*' : '1024';
            final end = invalidRange == 'early-end' ? 511 : 1023;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 128-$end/$total',
            );
            if (invalidRange == 'weak-tag') {
              request.response.headers.set(
                HttpHeaders.etagHeader,
                'W/"stable"',
              );
            }
            final body = invalidRange == 'wrong-length'
                ? bytes.sublist(128, 512)
                : bytes.sublist(128);
            request.response.contentLength = body.length;
            request.response.add(body);
          } else {
            request.response.contentLength = bytes.length;
            request.response.add(bytes);
          }
          await request.response.close();
        });
        final manager = _manager();
        try {
          await manager.startDownload(
            work: _work(),
            selectedRoots: [
              _file(
                downloadUrl:
                    'http://${server.address.host}:${server.port}/track',
                size: bytes.length,
              ),
            ],
            destinationRoot: temp.path,
            saveMetadata: false,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          );
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.completed,
          );
          expect(ranges, [null, 'bytes=128-', null]);
          expect(
            await File(path.join(temp.path, 'Work', 'Track.mp3')).readAsBytes(),
            bytes,
          );
          expect(manager.getTask(_key(1))?.downloadedBytes, bytes.length);
          expect(manager.getTask(_key(1))?.fileEntityTags, isEmpty);
        } finally {
          await manager.shutdown();
          await server.close(force: true);
          await temp.delete(recursive: true);
        }
      },
    );
  }

  test('weak ETags restart without Range or Last-Modified fallback', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_last_modified_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bytes = List<int>.generate(1024, (index) => index % 227);
    const lastModified = 'Wed, 21 Oct 2015 07:28:00 GMT';
    final ifRanges = <String?>[];
    var requestCount = 0;
    unawaited(
      server.forEach((request) async {
        requestCount++;
        final range = request.headers.value(HttpHeaders.rangeHeader);
        ifRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
        request.response.headers
          ..set(HttpHeaders.etagHeader, 'W/"weak"')
          ..set(HttpHeaders.lastModifiedHeader, lastModified);
        if (requestCount == 1) {
          request.response.add(bytes.take(128).toList());
        } else {
          expect(range, isNull);
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            title: 'last-modified.mp3',
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
            size: bytes.length,
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

      expect(ifRanges, <String?>[null, null]);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test(
    'partial file without a validator restarts without a range request',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_no_validator_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final bytes = List<int>.generate(1024, (index) => index % 239);
      final ranges = <String?>[];
      var requestCount = 0;
      unawaited(
        server.forEach((request) async {
          requestCount++;
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          if (requestCount == 1) {
            request.response.add(bytes.take(128).toList());
          } else {
            request.response.contentLength = bytes.length;
            request.response.add(bytes);
          }
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              title: 'no-validator.mp3',
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
              size: bytes.length,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(ranges, <String?>[null, null]);
        expect(
          await File(
            '${tempDir.path}${Platform.pathSeparator}Work'
            '${Platform.pathSeparator}no-validator.mp3',
          ).readAsBytes(),
          bytes,
        );
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'an equal-sized legacy staging file is downloaded again',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_complete_staging_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final bytes = List<int>.filled(1024, 9);
      final ranges = <String?>[];
      unawaited(
        server.forEach((request) async {
          ranges.add(request.headers.value(HttpHeaders.rangeHeader));
          request.response.headers.set(HttpHeaders.etagHeader, '"fresh"');
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
        }),
      );
      final workRoot = path.join(tempDir.path, 'Work');
      final staging = File(path.join(workRoot, 'Track.mp3.doujin.part'));
      await staging.parent.create(recursive: true);
      await staging.writeAsBytes(
        List<int>.filled(bytes.length, 1),
        flush: true);
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
              size: bytes.length,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(ranges, <String?>[null]);
        expect(
          await File(path.join(workRoot, 'Track.mp3')).readAsBytes(),
          bytes);
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    });

  test(
    'transient failures exhaust configured retries and count one failure',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_retry_exhausted_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      unawaited(
        server.forEach((request) async {
          requests++;
          request.response.statusCode = HttpStatus.serviceUnavailable;
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          automaticFileRetryCount: 3,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );

        expect(requests, 4);
        expect(manager.getTask(_key(1))?.automaticFileRetryCount, 3);
        expect(manager.getTask(_key(1))?.failedFiles, 1);
        expect(manager.getTask(_key(1))?.failedFilePaths, <String>{'Track.mp3',
        });
        expect(manager.getTask(_key(1))?.fileRetryAttempts, isEmpty);
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'manual file retry resets attempts and retries only the failed file',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_manual_file_retry_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      var manualRetryStarted = false;
      unawaited(
        server.forEach((request) async {
          requests++;
          if (!manualRetryStarted || requests < 8) {
            request.response.statusCode = HttpStatus.serviceUnavailable;
          } else {
            request.response.contentLength = 1;
            request.response.add(const <int>[7]);
          }
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          automaticFileRetryCount: 3,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );

        expect(requests, 4);
        expect(manager.getTask(_key(1))?.failedFilePaths, <String>{'Track.mp3',
        });
        manualRetryStarted = true;
        expect(await manager.retryFailedFile(_key(1), 'Track.mp3'), isTrue);
        expect(manager.getTask(_key(1))?.fileRetryAttempts, isEmpty);
        expect(await manager.retryFailedFile(_key(1), 'Track.mp3'), isFalse);
        for (var attempt = 1; attempt <= 3; attempt++) {
          await _waitForFileRetryAttempt(manager, 1, 'Track.mp3', attempt);
          expect(requests, 4 + attempt);
        }
        expect(
          manager.getTask(_key(1))?.manuallyRetryingFilePaths,
          contains('Track.mp3'),
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        final completed = manager.getTask(_key(1));
        expect(requests, 8);
        expect(completed?.automaticFileRetryCount, 3);
        expect(completed?.fileRetryAttempts, isEmpty);
        expect(completed?.failedFiles, 0);
        expect(completed?.failedFilePaths, isEmpty);
        expect(completed?.manuallyRetryingFilePaths, isEmpty);
        expect(completed?.completedFilePaths, contains('Track.mp3'));
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'manual file retry resets its full retry budget while a sibling downloads',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_manual_retry_active_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final retryStarted = Completer<void>();
      final releaseRetry = Completer<void>();
      final releaseSlow = Completer<void>();
      var failedRequests = 0;
      var slowRequests = 0;
      unawaited(
        server.forEach((request) async {
          if (request.uri.path.endsWith('failed.mp3')) {
            failedRequests++;
            if (failedRequests < 8) {
              request.response.statusCode = HttpStatus.serviceUnavailable;
            } else {
              retryStarted.complete();
              await releaseRetry.future;
              request.response.contentLength = 1;
              request.response.add(const <int>[1]);
            }
          } else {
            slowRequests++;
            await releaseSlow.future;
            request.response.contentLength = 1;
            request.response.add(const <int>[2]);
          }
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/failed.mp3',
              title: 'Failed.mp3',
            ),
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/slow.mp3',
              title: 'Slow.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          automaticFileRetryCount: 3,
        );
        await _waitForFailedFilePath(manager, 1, 'Failed.mp3');

        expect(failedRequests, 4);
        expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.downloading,
        );
        expect(await manager.retryFailedFile(_key(1), 'Failed.mp3'), isTrue);
        expect(manager.getTask(_key(1))?.fileRetryAttempts, isEmpty);
        expect(await manager.retryFailedFile(_key(1), 'Failed.mp3'), isFalse);
        for (var attempt = 1; attempt <= 3; attempt++) {
          await _waitForFileRetryAttempt(manager, 1, 'Failed.mp3', attempt);
          expect(failedRequests, 4 + attempt);
        }
        await retryStarted.future.timeout(const Duration(seconds: 5));
        expect(releaseSlow.isCompleted, isFalse);
        expect(
          manager.getTask(_key(1))?.manuallyRetryingFilePaths,
          contains('Failed.mp3'),
        );

        releaseRetry.complete();
        releaseSlow.complete();
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        expect(failedRequests, 8);
        expect(slowRequests, 1);
        expect(manager.getTask(_key(1))?.automaticFileRetryCount, 3);
        expect(manager.getTask(_key(1))?.fileRetryAttempts, isEmpty);
        expect(manager.getTask(_key(1))?.failedFiles, 0);
        expect(manager.getTask(_key(1))?.completedFiles, 2);
        expect(manager.getTask(_key(1))?.manuallyRetryingFilePaths, isEmpty);
      } finally {
        if (!releaseRetry.isCompleted) releaseRetry.complete();
        if (!releaseSlow.isCompleted) releaseSlow.complete();
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('manual file retry leaves unrelated failures untouched', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_manual_retry_selected_only_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var retryFirstFile = false;
    var firstRequests = 0;
    var secondRequests = 0;
    unawaited(
      server.forEach((request) async {
        if (request.uri.path.endsWith('first.mp3')) {
          firstRequests++;
          if (retryFirstFile) {
            request.response.contentLength = 1;
            request.response.add(const <int>[1]);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
        } else {
          secondRequests++;
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl:
                'http://${server.address.host}:${server.port}/first.mp3',
            title: 'First.mp3',
          ),
          _file(
            downloadUrl:
                'http://${server.address.host}:${server.port}/second.mp3',
            title: 'Second.mp3',
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        saveMetadata: false,
      );
      await _waitForTaskStatus(
        manager,
        1,
        AsmrDownloadTaskStatus.failed,
        allowFailure: true,
      );
      expect(manager.getTask(_key(1))?.failedFilePaths, <String>{
        'First.mp3',
        'Second.mp3',
      });

      retryFirstFile = true;
      expect(await manager.retryFailedFile(_key(1), 'First.mp3'), isTrue);
      await _waitForFailedFilePaths(manager, 1, <String>{'Second.mp3'});

      final task = manager.getTask(_key(1));
      expect(firstRequests, 2);
      expect(secondRequests, 1);
      expect(task?.status, AsmrDownloadTaskStatus.failed);
      expect(task?.failedFiles, 1);
      expect(task?.completedFilePaths, contains('First.mp3'));
      expect(task?.manuallyRetryingFilePaths, isEmpty);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test(
    'pausing a queued manual retry task clears retry-only state before resume',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_queued_retry_pause_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final blockerStarted = Completer<void>();
      final releaseBlocker = Completer<void>();
      var fixSecondTask = false;
      unawaited(
        server.forEach((request) async {
          if (request.uri.path.endsWith('blocker.mp3')) {
            if (!blockerStarted.isCompleted) blockerStarted.complete();
            await releaseBlocker.future;
            request.response.contentLength = 1;
            request.response.add(const <int>[1]);
          } else if (fixSecondTask) {
            request.response.contentLength = 1;
            request.response.add(const <int>[2]);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          await request.response.close();
        }),
      );
      final manager = AsmrDownloadManager(
        maxConcurrentDownloads: 1,
        temporaryDirectoryProvider: () async => Directory.systemTemp,
        automaticFileRetryDelay: const Duration(milliseconds: 200),
        persistTasks: false,
      );
      try {
        await manager.startDownload(
          work: _work(id: 2),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/first.mp3',
              title: 'First.mp3',
            ),
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/second.mp3',
              title: 'Second.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(
          manager,
          2,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );

        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/blocker.mp3',
              title: 'Blocker.mp3',
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await blockerStarted.future;

        fixSecondTask = true;
        expect(await manager.retryFailedFile(_key(2), 'First.mp3'), isTrue);
        expect(manager.getTask(_key(2))?.status, AsmrDownloadTaskStatus.idle);

        await manager.pauseTask(_key(2));
        expect(manager.getTask(_key(2))?.status, AsmrDownloadTaskStatus.paused);

        releaseBlocker.complete();
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        await manager.resumeTask(_key(2));
        await _waitForTaskStatus(manager, 2, AsmrDownloadTaskStatus.completed);

        final completed = manager.getTask(_key(2));
        expect(
          completed?.completedFilePaths,
          containsAll(<String>['First.mp3', 'Second.mp3']),
        );
        expect(completed?.failedFiles, 0);
      } finally {
        if (!releaseBlocker.isCompleted) releaseBlocker.complete();
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('a permanent HTTP failure is not retried', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_no_retry_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    unawaited(
      server.forEach((request) async {
        requests++;
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForTaskStatus(
        manager,
        1,
        AsmrDownloadTaskStatus.failed,
        allowFailure: true,
      );

      expect(requests, 1);
      expect(manager.getTask(_key(1))?.failedFiles, 1);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  test('pausing during retry backoff prevents another request', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'asmr_download_retry_pause_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    unawaited(
      server.forEach((request) async {
        requests++;
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
      }),
    );
    final manager = _manager();
    try {
      await manager.startDownload(
        work: _work(),
        selectedRoots: <AsmrTrackFile>[
          _file(
            downloadUrl:
                'http://${server.address.host}:${server.port}/track.mp3',
          ),
        ],
        destinationRoot: tempDir.path,
        conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
      );
      await _waitForFileRetryAttempt(manager, 1, 'Track.mp3', 1);
      await manager.pauseTask(_key(1));

      expect(requests, 1);
      expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.paused);
      expect(manager.getTask(_key(1))?.fileRetryAttempts, isEmpty);
    } finally {
      manager.dispose();
      await server.close(force: true);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  });

  for (final cancel in <bool>[false, true]) {
    test(
      '${cancel ? 'cancel' : 'pause'} drains HTTP, retry and SAF transfers before restart',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final copyStarted = Completer<void>();
        final releaseCopy = Completer<void>();
        final stalledRequest = Completer<void>();
        var restarting = false;
        var retryRequests = 0;
        final gateway = _StatefulSafGateway(
          beforeCopy: (path) async {
            if (path == 'Copy.mp3' && !copyStarted.isCompleted) {
              copyStarted.complete();
              await releaseCopy.future;
            }
          },
        );
        unawaited(
          server.forEach((request) async {
            if (request.uri.path == '/retry.mp3') {
              retryRequests++;
              if (!restarting) {
                request.response.statusCode = HttpStatus.serviceUnavailable;
              } else {
                request.response.add(<int>[1]);
              }
            } else if (request.uri.path == '/stall.mp3' && !restarting) {
              if (!stalledRequest.isCompleted) stalledRequest.complete();
              await releaseCopy.future;
            } else {
              request.response.add(<int>[1]);
            }
            await request.response.close().catchError((_) {});
          }),
        );
        final manager = AsmrDownloadManager(
          fileCacheGateway: gateway,
          temporaryDirectoryProvider: () async => Directory.systemTemp,
          automaticFileRetryDelay: const Duration(milliseconds: 500),
          persistTasks: false,
        );
        final roots = <AsmrTrackFile>[
          for (final name in <String>['Retry', 'Copy', 'Stall'])
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/${name.toLowerCase()}.mp3',
              title: '$name.mp3',
              ),
        ];
        Future<void> start() => manager.startDownload(
          work: _work(),
          selectedRoots: roots,
          destinationRoot: 'content://test/tree/downloads',
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          saveCover: false,
        );
        final completions = <AsmrDownloadTaskSnapshot>[];
        final completed = Completer<AsmrDownloadTaskSnapshot>();
        manager.completedTasks.listen((task) {
          completions.add(task);
          if (!completed.isCompleted) completed.complete(task);
        });
        try {
          await start();
          await copyStarted.future.timeout(const Duration(seconds: 5));
          await stalledRequest.future.timeout(const Duration(seconds: 5));
          await _waitForFileRetryAttempt(manager, 1, 'Retry.mp3', 1);
          var interruptionReturned = false;
          final interruption =
              (cancel ? manager.cancelTask(_key(1)) : manager.pauseTask(_key(1))).then(
                (_) => interruptionReturned = true);
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(interruptionReturned, isFalse);
          expect(gateway.deletedPaths, isEmpty);
          releaseCopy.complete();
          await interruption.timeout(const Duration(seconds: 5));
          expect(completions, isEmpty);
          expect(retryRequests, 1);
          if (cancel) {
            expect(manager.getTask(_key(1)), isNull);
            expect(gateway.existingPaths, isEmpty);
          } else {
            expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.paused,
            );
            expect(
              manager.getTask(_key(1))?.completedFilePaths,
              contains('Copy.mp3'),
            );
          }
          restarting = true;
          await start();
          await _waitForTaskStatus(
            manager,
            1,
            AsmrDownloadTaskStatus.completed,
          );
          await completed.future.timeout(const Duration(seconds: 5));
          expect(completions, hasLength(1));
          expect(retryRequests, 2);
          expect(manager.getTask(_key(1))?.completedFiles, 3);
          expect(
            gateway.copiedRelativePaths.where((p) => p == 'Copy.mp3').length,
            cancel ? 2 : 1,
          );
        } finally {
          if (!releaseCopy.isCompleted) releaseCopy.complete();
          await manager.shutdown();
          await server.close(force: true);
        }
      },
    );
  }

  test(
    'truncated responses fail without committing the final media file',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_truncated_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(
        server.forEach((request) async {
          request.response.add(List<int>.filled(128, 3));
          await request.response.close();
        }),
      );
      final manager = _manager();
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
              size: 1024,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        await _waitForTaskStatus(
          manager,
          1,
          AsmrDownloadTaskStatus.failed,
          allowFailure: true,
        );

        final output = File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}track.mp3',
        );
        expect(await output.exists(), isFalse);
        final task = manager.getTask(_key(1));
        expect(task?.failedFiles, 1);
        expect(task?.downloadedBytes, lessThan(task!.totalBytes));
        expect(task.progress, lessThan(1));
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('v0.18 accepts an unknown-size empty audio response', () async {
    final result = await _downloadUnknownSizeResponse(
      responseBytes: const [],
      expectedStatus: AsmrDownloadTaskStatus.completed,
    );

    expect(result.requests, 1);
    expect(result.failedFiles, 0);
    expect(result.outputExists, isTrue);
    expect(result.outputBytes, isEmpty);
    expect(result.stagingExists, isFalse);
  });

  test('unknown-size non-empty chunked audio completes', () async {
    const bytes = <int>[1, 2, 3, 4];
    final result = await _downloadUnknownSizeResponse(
      responseBytes: bytes,
      expectedStatus: AsmrDownloadTaskStatus.completed,
    );

    expect(result.outputBytes, bytes);
  });

  test('unknown-size empty non-media sidecar remains valid', () async {
    final result = await _downloadUnknownSizeResponse(
      responseBytes: const [],
      expectedStatus: AsmrDownloadTaskStatus.completed,
      title: 'empty.txt',
      type: 'text',
    );

    expect(result.outputExists, isTrue);
    expect(result.outputBytes, isEmpty);
  });

  test(
    'pausing preserves completed files and their recorded progress',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_pause_progress_',
      );
      const fastBytes = 1024;
      const slowBytes = 256 * 1024;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var fastRequests = 0;
      unawaited(
        server.forEach((request) async {
          final isFast = request.uri.path.endsWith('/fast.mp3');
          if (isFast) {
            fastRequests++;
            request.response.contentLength = fastBytes;
            request.response.add(List<int>.filled(fastBytes, 3));
            await request.response.close();
            return;
          }

          final range = request.headers.value(HttpHeaders.rangeHeader);
          final start = range == null
              ? 0
              : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
          if (start > 0) {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${slowBytes - 1}/$slowBytes',
            );
          }
          request.response.contentLength = slowBytes - start;
          try {
            for (var offset = start; offset < slowBytes; offset += 8192) {
              final length = (slowBytes - offset).clamp(0, 8192);
              request.response.add(List<int>.filled(length, 7));
              await request.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 4));
            }
          } catch (_) {
            // Pausing closes the active response while retaining its progress.
          } finally {
            await request.response.close().catchError((_) {});
          }
        }),
      );

      final manager = _manager();
      final selectedRoots = <AsmrTrackFile>[
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/fast.mp3',
          size: fastBytes,
          title: 'Fast.mp3',
        ),
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/slow.mp3',
          size: slowBytes,
          title: 'Slow.mp3',
        ),
      ];
      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: selectedRoots,
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );

        final workDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}Work',
        );
        final fastFile = File(
          '${workDir.path}${Platform.pathSeparator}Fast.mp3',
        );
        final slowPart = File(
          '${workDir.path}${Platform.pathSeparator}Slow.mp3.doujin.part',
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while ((!await fastFile.exists() ||
                !await slowPart.exists() ||
                await slowPart.length() < 32768) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        await manager.pauseTask(_key(1));
        final paused = manager.getTask(_key(1));
        expect(paused?.status, AsmrDownloadTaskStatus.paused);
        expect(paused?.completedFiles, 1);
        expect(paused?.completedFilePaths, contains('Fast.mp3'));
        expect(paused?.fileDownloadedBytes['Fast.mp3'], fastBytes);
        expect(paused?.downloadedBytes, greaterThan(fastBytes));
        expect(await fastFile.length(), fastBytes);

        await manager.startDownload(
          work: _work(),
          selectedRoots: selectedRoots,
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        final completed = manager.getTask(_key(1));
        expect(completed?.completedFiles, 2);
        expect(completed?.skippedFiles, 0);
        expect(fastRequests, 1);
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'SAF download pausing and resuming does not re-download completed files',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var fastRequests = 0;
      var slowRequests = 0;
      const fastBytes = 4096;
      const slowBytes = 65536;
      unawaited(
        server.forEach((request) async {
          if (request.uri.path == '/fast.mp3') {
            fastRequests++;
            request.response.contentLength = fastBytes;
            request.response.add(List<int>.filled(fastBytes, 1));
            await request.response.close();
            return;
          }
          if (request.uri.path == '/slow.mp3') {
            slowRequests++;
            request.response.contentLength = slowBytes;
            for (var offset = 0; offset < slowBytes; offset += 4096) {
              request.response.add(List<int>.filled(4096, 2));
              await request.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await request.response.close();
            return;
          }
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
        }),
      );

      final gateway = _StatefulSafGateway();
      final manager = AsmrDownloadManager(
        fileCacheGateway: gateway,
        temporaryDirectoryProvider: () async => Directory.systemTemp,
        automaticFileRetryDelay: Duration.zero,
        persistTasks: false,
      );
      const destinationRoot =
          'content://com.android.externalstorage.documents/tree/primary%3ADownload';
      final selectedRoots = <AsmrTrackFile>[
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/fast.mp3',
          size: fastBytes,
          title: 'Fast.mp3',
        ),
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/slow.mp3',
          size: slowBytes,
          title: 'Slow.mp3',
        ),
      ];

      try {
        await manager.startDownload(
          work: _work(),
          selectedRoots: selectedRoots,
          destinationRoot: destinationRoot,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );

        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!gateway.copiedRelativePaths.contains('Fast.mp3') &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        await manager.pauseTask(_key(1));
        final paused = manager.getTask(_key(1));
        expect(paused?.status, AsmrDownloadTaskStatus.paused);
        expect(paused?.completedFiles, 1);
        expect(paused?.completedFilePaths, contains('Fast.mp3'));
        expect(
          gateway.copiedRelativePaths.where((p) => p == 'Fast.mp3').length,
          1,
        );

        // Resume download
        await manager.startDownload(
          work: _work(),
          selectedRoots: selectedRoots,
          destinationRoot: destinationRoot,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
        );
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);
        final completed = manager.getTask(_key(1));
        expect(completed?.completedFiles, 2);
        expect(completed?.skippedFiles, 0);
        // Fast.mp3 must NOT have been requested again
        expect(fastRequests, 1);
        expect(slowRequests, greaterThanOrEqualTo(1));
        // Fast.mp3 must NOT have been copied again
        expect(
          gateway.copiedRelativePaths.where((p) => p == 'Fast.mp3').length,
          1,
        );
        // Downloaded bytes must match total bytes
        expect(completed!.downloadedBytes, completed.totalBytes);
        // Ensure no path checked had multiple ::
        expect(
          gateway.checkedPaths.any((p) => RegExp(r'::.*::').hasMatch(p)),
          isFalse,
        );
      } finally {
        manager.dispose();
        await server.close(force: true);
      }
    },
  );

  test(
    'v0.18 redownloads a local file when completed-path state is stale',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_resume_completed_',
      );
      const fileBytes = 4096;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requestCount = 0;
      unawaited(
        server.forEach((request) async {
          requestCount++;
          request.response.contentLength = fileBytes;
          request.response.add(List<int>.filled(fileBytes, 9));
          await request.response.close();
        }),
      );
      final selectedRoots = <AsmrTrackFile>[
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/track.mp3',
          size: fileBytes,
        ),
      ];
      final target = File(
        '${tempDir.path}${Platform.pathSeparator}Work [1]'
        '${Platform.pathSeparator}Track.mp3',
      );
      await target.parent.create(recursive: true);
      await target.writeAsBytes(List<int>.filled(fileBytes, 7), flush: true);
      final manager = _manager();
      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: _work(),
          destinationRoot: tempDir.path,
          workFolderName: 'Work [1]',
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          status: AsmrDownloadTaskStatus.paused,
          totalFiles: 1,
          completedFiles: 0,
          skippedFiles: 0,
          failedFiles: 0,
          totalBytes: fileBytes,
          downloadedBytes: fileBytes,
          startedAt: DateTime(2026),
          fileDownloadedBytes: const <String, int>{'Track.mp3': fileBytes},
          fileTotalBytes: const <String, int>{'Track.mp3': fileBytes},
          selectedRoots: selectedRoots,
        ),
      );

      try {
        await manager.resumeTask(_key(1));
        await _waitForTaskStatus(manager, 1, AsmrDownloadTaskStatus.completed);

        expect(requestCount, 1);
        expect(manager.getTask(_key(1))?.completedFiles, 1);
        expect(manager.getTask(_key(1))?.skippedFiles, 0);
        expect(manager.getTask(_key(1))?.completedFilePaths, contains('Track.mp3'),
        );
        expect(await target.readAsBytes(), List<int>.filled(fileBytes, 9));
      } finally {
        manager.dispose();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test('legacy task with resume validators restores safely', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppPreferences.init();
    final payload = jsonEncode(<String, Object?>{
      'version': 1,
      'tasks': <Object?>[
        <String, Object?>{
          'work': _work().toJson(),
          'destinationRoot': Directory.systemTemp.path,
          'workFolderName': 'Work',
          'conflictPolicy': AsmrDownloadConflictPolicy.overwrite.name,
          'saveMetadata': false,
          'totalFiles': 1,
          'totalBytes': 1024,
          'downloadedBytes': 128,
          'startedAt': DateTime(2026).toIso8601String(),
          'fileDownloadedBytes': <String, int>{'Track.mp3': 128},
          'fileResumeValidators': <String, String>{
            'Track.mp3': '"legacy-etag"',
          },
          'fileTotalBytes': <String, int>{'Track.mp3': 1024},
          'completedFilePaths': <String>[],
          'selectedRoots': <Object?>[
            <String, Object?>{
              'title': 'Track.mp3',
              'type': 'audio',
              'downloadUrl': 'https://example.invalid/track.mp3',
              'size': 1024,
              'relativePath': 'Track.mp3',
              'children': <Object?>[],
            },
          ],
          'createdOutputPaths': <String>[],
          'createdJsonDocuments': <String, Object?>{},
        },
      ],
    });
    await AppPreferences.setString(
      AppPreferences.asmrDownloadTasksKey,
      payload,
    );
    final manager = AsmrDownloadManager();
    final completions = <AsmrDownloadTaskSnapshot>[];
    manager.completedTasks.listen(completions.add);
    try {
      await manager.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(completions, isEmpty);

      expect(manager.getTask(_key(1))?.status, AsmrDownloadTaskStatus.paused);
      expect(manager.getTask(_key(1))?.workFolderName, 'Work');
      expect(manager.getTask(_key(1))?.saveCover, isFalse);
      expect(manager.getTask(_key(1))?.failedFilePaths, isEmpty);
      expect(
        manager.getTask(_key(1))?.automaticFileRetryCount,
        kMaxAsmrDownloadRetryCount,
      );
      expect(
        manager.getTask(_key(1))?.workRootPath,
        path.join(Directory.systemTemp.path, 'Work'),
      );
      await manager.flushPersistence();
      final rewritten =
          jsonDecode(
                (await AppPreferences.getString(
                  AppPreferences.asmrDownloadTasksKey,
                ))!,
              )
              as Map<String, dynamic>;
      expect(
        ((rewritten['tasks'] as List).single as Map).containsKey(
          'fileResumeValidators',
        ),
        isFalse,
      );
    } finally {
      manager.dispose();
      await AppPreferences.remove(AppPreferences.asmrDownloadTasksKey);
    }
  });

  test('failed file paths persist while manual retry state does not', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppPreferences.init();
    final selectedRoots = <AsmrTrackFile>[
      _file(downloadUrl: 'https://example.invalid/track.mp3'),
    ];
    final manager = AsmrDownloadManager();
    AsmrDownloadManager? restoredManager;
    try {
      await manager.initialize();
      manager.debugSetCurrentTaskForTesting(
        AsmrDownloadTaskSnapshot(
          work: _work(),
          destinationRoot: Directory.systemTemp.path,
          workFolderName: 'Work',
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          status: AsmrDownloadTaskStatus.failed,
          totalFiles: 1,
          completedFiles: 0,
          skippedFiles: 0,
          failedFiles: 1,
          totalBytes: 1,
          downloadedBytes: 0,
          startedAt: DateTime(2026),
          failedFilePaths: const <String>{'Track.mp3'},
          manuallyRetryingFilePaths: const <String>{'Track.mp3'},
          selectedRoots: selectedRoots,
        ),
      );
      await manager.flushPersistence();

      final persisted =
          jsonDecode(
                (await AppPreferences.getString(
                  AppPreferences.asmrDownloadTasksKey,
                ))!,
              )
              as Map<String, dynamic>;
      final persistedTask = (persisted['tasks'] as List).single as Map;
      expect(persistedTask['failedFilePaths'], <String>['Track.mp3']);
      expect(persistedTask.containsKey('manuallyRetryingFilePaths'), isFalse);

      await manager.shutdown();
      restoredManager = AsmrDownloadManager();
      await restoredManager.initialize();
      expect(restoredManager.getTask(_key(1))?.failedFilePaths, <String>{
        'Track.mp3',
      });
      expect(restoredManager.getTask(_key(1))?.manuallyRetryingFilePaths, isEmpty,
      );
    } finally {
      await restoredManager?.shutdown();
      await manager.shutdown();
      await AppPreferences.remove(AppPreferences.asmrDownloadTasksKey);
    }
  });

  test(
    'paused download survives restart and resumes its partial file',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await AppPreferences.init();
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_resume_',
      );
      const totalBytes = 512 * 1024;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final rangeStarts = <int>[];
      var rejectedRange = false;
      unawaited(
        server.forEach((request) async {
          final range = request.headers.value(HttpHeaders.rangeHeader);
          final start = range == null
              ? 0
              : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
          rangeStarts.add(start);
          request.response.headers.set(HttpHeaders.etagHeader, '"resume"');
          if (start > 0 && !rejectedRange) {
            rejectedRange = true;
            request.response.statusCode =
                HttpStatus.requestedRangeNotSatisfiable;
            request.response.contentLength = 0;
            await request.response.close();
            return;
          }
          if (start > 0) {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${totalBytes - 1}/$totalBytes',
            );
          }
          request.response.contentLength = totalBytes - start;
          try {
            for (var offset = start; offset < totalBytes; offset += 8192) {
              final length = (totalBytes - offset).clamp(0, 8192);
              request.response.add(List<int>.filled(length, 7));
              await request.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 4));
            }
          } catch (_) {
            // Pausing closes the first request while retaining its staging file.
          } finally {
            await request.response.close().catchError((_) {});
          }
        }),
      );

      final firstManager = AsmrDownloadManager(
        temporaryDirectoryProvider: () async => Directory.systemTemp,
      );
      AsmrDownloadManager? restoredManager;
      try {
        final target = File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}Track.mp3',
        );
        await target.parent.create(recursive: true);
        await target.writeAsBytes(const <int>[1, 2, 3], flush: true);
        await firstManager.startDownload(
          work: _work(),
          selectedRoots: <AsmrTrackFile>[
            _file(
              downloadUrl:
                  'http://${server.address.host}:${server.port}/track.mp3',
              size: totalBytes,
            ),
          ],
          destinationRoot: tempDir.path,
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
        );
        final part = File(
          '${tempDir.path}${Platform.pathSeparator}Work'
          '${Platform.pathSeparator}Track.mp3.doujin.part',
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while ((!await part.exists() || await part.length() < 32768) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await firstManager.pauseAllTasks();
        await _waitForTaskStatus(
          firstManager,
          1,
          AsmrDownloadTaskStatus.paused,
        );
        final pausedBytes = await part.length();
        expect(pausedBytes, greaterThan(0));
        expect(pausedBytes, lessThan(totalBytes));

        final persistDeadline = DateTime.now().add(const Duration(seconds: 5));
        while ((await AppPreferences.getString(
                  AppPreferences.asmrDownloadTasksKey,
                )) ==
                null &&
            DateTime.now().isBefore(persistDeadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        restoredManager = AsmrDownloadManager(
          temporaryDirectoryProvider: () async => Directory.systemTemp,
        );
        await restoredManager.initialize();
        final restoredTask = restoredManager.getTask(_key(1));
        expect(restoredTask?.fileEntityTags['Track.mp3'], '"resume"');
        expect(restoredTask?.status, AsmrDownloadTaskStatus.paused);
        expect(restoredManager.taskIds, [_key(1)]);
        expect(restoredManager.buttonViewState.visible, isTrue);
        expect(
          restoredTask?.fileDownloadedBytes['Track.mp3'],
          greaterThanOrEqualTo(pausedBytes),
        );
        await restoredManager.resumeTask(_key(1));
        await _waitForTaskStatus(
          restoredManager,
          1,
          AsmrDownloadTaskStatus.completed,
        );
        expect(rangeStarts, contains(pausedBytes));
        expect(rangeStarts.last, 0);
        expect(await target.length(), totalBytes);
        expect(
          restoredManager.getTask(_key(1))?.downloadedBytes,
          restoredManager.getTask(_key(1))?.totalBytes,
        );
      } finally {
        firstManager.dispose();
        restoredManager?.dispose();
        await server.close(force: true);
        await AppPreferences.remove(AppPreferences.asmrDownloadTasksKey);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'dispose cancels active downloads and does not start queued work',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'asmr_download_dispose_',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final releaseResponses = Completer<void>();
      var requestCount = 0;
      unawaited(
        server.forEach((request) async {
          requestCount++;
          request.response.contentLength = 1024;
          request.response.add(List<int>.filled(128, requestCount));
          try {
            await releaseResponses.future;
            await request.response.close();
          } catch (_) {
            // Forced client shutdown is the behavior under test.
          }
        }),
      );
      final manager = _manager();
      var notificationCount = 0;
      manager.taskIdsStream.skip(1).listen((_) => notificationCount++);
      final completions = <AsmrDownloadTaskSnapshot>[];
      manager.completedTasks.listen(completions.add);
      try {
        final downloadUrl =
            'http://${server.address.host}:${server.port}/track.mp3';
        for (var workId = 1; workId <= 4; workId++) {
          await manager.startDownload(
            work: _work(id: workId),
            selectedRoots: <AsmrTrackFile>[
              _file(downloadUrl: downloadUrl, size: 1024),
            ],
            destinationRoot: tempDir.path,
            conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          );
        }
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (requestCount < 3 && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(requestCount, 3);

        manager.dispose();
        final notificationsAtDispose = notificationCount;
        releaseResponses.complete();
        await Future<void>.delayed(const Duration(milliseconds: 300));

        expect(requestCount, 3);
        expect(notificationCount, notificationsAtDispose);
        await manager.shutdown();
        expect(completions, isEmpty);
        for (var workId = 1; workId <= 4; workId++) {
          final title = workId == 1 ? 'Work' : 'Work $workId';
          final output = File(
            '${tempDir.path}${Platform.pathSeparator}$title'
            '${Platform.pathSeparator}track.mp3',
          );
          expect(await output.exists(), isFalse);
        }
      } finally {
        if (!releaseResponses.isCompleted) releaseResponses.complete();
        await server.close(force: true);
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    },
  );

  test(
    'startDownload respects customWorkFolderName instead of default title-based folder name',
    () async {
      final manager = _manager();
      addTearDown(manager.dispose);

      final work = _work(
        id: 777, title: 'Remote Work Title', sourceId: 'RJ777777',
      );
      await manager.startDownload(
        work: work,
        selectedRoots: <AsmrTrackFile>[
          _file(downloadUrl: 'https://example.invalid/track.mp3'),
        ],
        destinationRoot: 'E:\\Audio\\Works',
        conflictPolicy: AsmrDownloadConflictPolicy.skip,
        saveMetadata: false,
        customWorkFolderName: 'MyCustomLocalFolder',
      );

      final task = manager.getTask(work.workKey);
      expect(task, isNotNull);
      expect(task!.workFolderName, 'MyCustomLocalFolder');
      expect(task.destinationRoot, 'E:\\Audio\\Works');
      expect(
        task.workRootPath,
        path.join('E:\\Audio\\Works', 'MyCustomLocalFolder'),
      );
    },
  );
}

Future<
  ({
    int requests,
    int? failedFiles,
    bool outputExists,
    bool stagingExists,
    List<int> outputBytes,
  })
>
_downloadUnknownSizeResponse({
  required List<int> responseBytes,
  required AsmrDownloadTaskStatus expectedStatus,
  String title = 'Track.mp3',
  String type = 'audio',
}) async {
  final tempDir = await Directory.systemTemp.createTemp(
    'asmr_download_unknown_size_',
  );
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var requests = 0;
  unawaited(
    server.forEach((request) async {
      requests++;
      request.response.headers.chunkedTransferEncoding = true;
      request.response.add(responseBytes);
      await request.response.close();
    }),
  );
  final manager = AsmrDownloadManager(
    temporaryDirectoryProvider: () async => Directory.systemTemp,
    automaticFileRetryDelay: Duration.zero,
    persistTasks: false,
  );
  try {
    await manager.startDownload(
      work: _work(),
      selectedRoots: <AsmrTrackFile>[
        _file(
          downloadUrl: 'http://${server.address.host}:${server.port}/$title',
          size: 0,
          title: title,
          type: type,
        ),
      ],
      destinationRoot: tempDir.path,
      conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
    );
    await _waitForTaskStatus(
      manager,
      1,
      expectedStatus,
      allowFailure: expectedStatus == AsmrDownloadTaskStatus.failed,
    );

    final output = File(path.join(tempDir.path, 'Work', title));
    final outputExists = await output.exists();
    return (
      requests: requests,
      failedFiles: manager.getTask(_key(1))?.failedFiles,
      outputExists: outputExists,
      stagingExists: await File('${output.path}.doujin.part').exists(),
      outputBytes: outputExists ? await output.readAsBytes() : const <int>[],
    );
  } finally {
    manager.dispose();
    await server.close(force: true);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  }
}

AsmrDownloadManager _manager({
  Future<DlsiteMetadata> Function(String)? metadataLookup,
}) {
  return AsmrDownloadManager(
    metadataLookup: metadataLookup,
    temporaryDirectoryProvider: () async => Directory.systemTemp,
    automaticFileRetryDelay: const Duration(milliseconds: 200),
    persistTasks: false,
  );
}

String _restorableTaskPayload() => encodePersistedDownloadTasks([
  PersistedDownloadTask(
    task: _failedTaskSnapshot(Directory.systemTemp.path).copyWith(
      selectedRoots: [_file(downloadUrl: 'https://example.invalid/track.mp3')],
    ),
    createdOutputPaths: const {},
    createdJsonDocuments: const {},
  ),
]);

AsmrDownloadTaskSnapshot _failedTaskSnapshot(
  String destinationRoot, {
  Set<String> completedFilePaths = const {'Track.mp3'},
}) {
  return AsmrDownloadTaskSnapshot(
    work: _work(),
    destinationRoot: destinationRoot,
    workFolderName: 'Work',
    conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
    status: AsmrDownloadTaskStatus.failed,
    totalFiles: 1,
    completedFiles: 1,
    skippedFiles: 0,
    failedFiles: 1,
    totalBytes: 3,
    downloadedBytes: 3,
    startedAt: DateTime(2026),
    completedFilePaths: completedFilePaths,
  );
}

final class _CompletionMetadataStore implements JsonDocumentStore {
  _CompletionMetadataStore(this.folder, {this.requiredFolder});

  final String folder;
  final String? requiredFolder;
  final _delegate = DefaultJsonDocumentStore();
  final writeStarted = Completer<void>();
  final releaseWrite = Completer<void>();
  JsonDocumentLocation? location;
  bool rejectWrite = false;
  bool rejectDelete = false;

  JsonDocumentLocation _local(JsonDocumentLocation value) =>
      JsonDocumentLocation.folderChild(folder: folder, name: value.name);

  @override
  Future<JsonDocumentReadResult> read(JsonDocumentLocation location) =>
      _delegate.read(_local(location));

  @override
  Future<JsonDocumentWriteResult> write({
    required JsonDocumentLocation location,
    required Uint8List bytes,
    required JsonDocumentWriteMode mode,
    String? expectedRevision,
  }) async {
    this.location = location;
    if (!writeStarted.isCompleted) writeStarted.complete();
    await releaseWrite.future;
    if (rejectWrite ||
        (requiredFolder != null && location.basePath != requiredFolder)) {
      return const JsonDocumentWriteResult(
        status: JsonDocumentWriteStatus.conflict,
        error: 'metadata_write_failed',
      );
    }
    return _delegate.write(
      location: _local(location),
      bytes: bytes,
      mode: mode,
      expectedRevision: expectedRevision,
    );
  }

  @override
  Future<JsonDocumentDeleteResult> delete({
    required JsonDocumentLocation location,
    required String expectedRevision,
  }) => rejectDelete
      ? Future.value(
          const JsonDocumentDeleteResult(
            status: JsonDocumentDeleteStatus.conflict,
            error: 'delete_failed',
          ),
        )
      : _delegate.delete(
          location: _local(location),
          expectedRevision: expectedRevision,
        );
}

final class _ExistingJsonSafGateway extends FileCachePlatformGateway {
  _ExistingJsonSafGateway() : super(isAndroid: () => true);

  int copyCount = 0;
  int ensureFolderCount = 0;
  final List<String> ensuredRelativePaths = <String>[];

  @override
  Future<bool> documentPathExists(String path) async => true;

  @override
  Future<bool?> documentPathExistence(String path) async => true;

  @override
  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    ensureFolderCount++;
    ensuredRelativePaths.add(relativePath);
    return relativePath;
  }

  @override
  Future<bool> copyFileToFolder({
    required String sourcePath,
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    copyCount++;
    return false;
  }
}

final class _RecordingSafGateway extends FileCachePlatformGateway {
  _RecordingSafGateway() : super(isAndroid: () => true);

  final List<String> ensuredRelativePaths = <String>[];
  final List<String> copiedRelativePaths = <String>[];
  final List<String> deletedPaths = <String>[];

  @override
  Future<bool> documentPathExists(String path) async => false;

  @override
  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    ensuredRelativePaths.add(relativePath);
    return relativePath;
  }

  @override
  Future<bool> copyFileToFolder({
    required String sourcePath,
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    copiedRelativePaths.add(relativePath);
    return true;
  }

  @override
  Future<bool> deleteDocumentPath(String path) async {
    deletedPaths.add(path);
    return true;
  }
}

final class _StatefulSafGateway extends FileCachePlatformGateway {
  _StatefulSafGateway({
    this.beforeCopy,
    this.beforeDelete,
    this.resolveFolderName,
  }) : super(isAndroid: () => true);

  final Future<void> Function(String)? beforeCopy;
  final Future<void> Function(String)? beforeDelete;
  final String Function(String)? resolveFolderName;
  bool rejectCopy = false;
  bool rejectDelete = false;

  final Set<String> existingPaths = <String>{};
  final List<String> copiedRelativePaths = <String>[];
  final List<String> copiedFolders = <String>[];
  final List<String> checkedPaths = <String>[];
  final List<String> deletedPaths = <String>[];

  @override
  Future<bool> documentPathExists(String path) async {
    checkedPaths.add(path);
    return existingPaths.contains(path);
  }

  @override
  Future<bool?> documentPathExistence(String path) => documentPathExists(path);

  @override
  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async => resolveFolderName?.call(relativePath) ?? relativePath;

  @override
  Future<bool> copyFileToFolder({
    required String sourcePath,
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    await beforeCopy?.call(relativePath);
    if (rejectCopy) return false;
    copiedFolders.add(folder);
    copiedRelativePaths.add(relativePath);
    final targetPath = folder.contains('::')
        ? '${folder.replaceAll(RegExp(r'/+$'), '')}/$relativePath'
        : '${folder.replaceAll(RegExp(r'/+$'), '')}::$relativePath';
    existingPaths.add(targetPath);
    return true;
  }

  @override
  Future<bool> deleteDocumentPath(String path) async {
    await beforeDelete?.call(path);
    if (rejectDelete) return false;
    deletedPaths.add(path);
    existingPaths.remove(path);
    return true;
  }
}

final class _UnknownExistingRootSafGateway extends FileCachePlatformGateway {
  _UnknownExistingRootSafGateway() : super(isAndroid: () => true);

  final List<String> deletedPaths = <String>[];

  @override
  Future<bool> documentPathExists(String path) =>
      Future<bool>.error(const FileSystemException('query failed'));

  @override
  Future<bool?> documentPathExistence(String path) async => null;

  @override
  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async => relativePath;

  @override
  Future<bool> deleteDocumentPath(String path) async {
    deletedPaths.add(path);
    return true;
  }
}

Future<void> _waitForLiveTask(AsmrDownloadManager manager) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (manager.hasLiveTask) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for a live download task');
}

Future<void> _waitForRequestCount(int Function() readCount, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (readCount() >= count) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for $count download requests.');
}

Future<void> _waitForFiles(Iterable<File> files) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if ((await Future.wait(
      files.map((file) => file.exists()),
    )).every((exists) => exists)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for downloaded files.');
}

Future<void> _waitForFileRetryAttempt(
  AsmrDownloadManager manager,
  int workId,
  String relativePath,
  int attempt,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (manager.getTask(_key(workId))?.fileRetryAttempts[relativePath] == attempt) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  final task = manager.getTask(_key(workId));
  fail(
    'Timed out waiting for retry $attempt of $relativePath; '
    'status=${task?.status} retries=${task?.fileRetryAttempts} '
    'message=${task?.message} error=${task?.error}',
  );
}

Future<void> _waitForFailedFilePath(
  AsmrDownloadManager manager,
  int workId,
  String relativePath,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (manager.getTask(_key(workId))?.failedFilePaths.contains(relativePath) ==
        true) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for failed download path $relativePath.');
}

Future<void> _waitForFailedFilePaths(
  AsmrDownloadManager manager,
  int workId,
  Set<String> expectedPaths,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final actualPaths = manager.getTask(_key(workId))?.failedFilePaths;
    if (actualPaths != null &&
        actualPaths.length == expectedPaths.length &&
        actualPaths.containsAll(expectedPaths)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail(
    'Timed out waiting for failed download paths $expectedPaths; '
    'actual=${manager.getTask(_key(workId))?.failedFilePaths}.',
  );
}

Future<void> _waitForTaskStatus(
  AsmrDownloadManager manager,
  int workId,
  AsmrDownloadTaskStatus status, {
  bool allowFailure = false,
  String? workKey,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final task = manager.getTask(workKey ?? _key(workId));
    if (task?.status == status) return;
    if (!allowFailure && task?.status == AsmrDownloadTaskStatus.failed) {
      fail('Download task failed: ${task?.error ?? task?.message}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Timed out waiting for task $workId to reach $status');
}

AsmrWork _work({
  int id = 1,
  String? title,
  String? sourceId,
  String coverUrl = '',
  String thumbnailUrl = '',
  String mainCoverUrl = '',
  DateTime? releaseDate,
  Duration duration = Duration.zero,
  int dlCount = 0,
  double rating = 0,
  List<String> voiceActors = const [],
  List<String> tags = const [],
}) {
  return AsmrWork(
    id: id,
    title: title ?? (id == 1 ? 'Work' : 'Work $id'),
    circleName: 'Circle',
    sourceId: sourceId ?? (id == 1 ? 'RJ123456' : 'RJ12345$id'),
    sourceType: 'asmr',
    sourceUrl: '',
    coverUrl: coverUrl,
    thumbnailUrl: thumbnailUrl,
    mainCoverUrl: mainCoverUrl,
    releaseDate: releaseDate,
    createDate: null,
    duration: duration,
    dlCount: dlCount,
    reviewCount: 0,
    rating: rating,
    voiceActors: voiceActors,
    tags: tags,
  );
}

AsmrTrackFile _file({
  required String downloadUrl,
  int size = 1,
  String title = 'Track.mp3',
  String type = 'audio',
}) {
  return AsmrTrackFile(
    hash: title,
    title: title,
    type: type,
    streamUrl: null,
    downloadUrl: downloadUrl,
    lowQualityUrl: null,
    duration: Duration.zero,
    size: size,
    children: const <AsmrTrackFile>[],
    workId: 1,
    workTitle: 'Work',
    sourceId: 'RJ123456',
    relativePath: title,
  );
}

String _key(int id) => _work(id: id).workKey;
