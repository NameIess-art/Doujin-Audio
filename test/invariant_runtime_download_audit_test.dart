import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_download.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'cancellation retains SAF output ownership for retry after restart',
    () async {
      final root = await Directory.systemTemp.createTemp('invariant_cancel_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final copyStarted = Completer<void>();
      final releaseCopy = Completer<void>();
      final deleteAttempted = Completer<void>();
      final gateway = _RejectingDeleteGateway(
        copyStarted: copyStarted,
        releaseCopy: releaseCopy,
        deleteAttempted: deleteAttempted,
      );
      server.listen((request) async {
        request.response.contentLength = 3;
        request.response.add([1, 2, 3]);
        await request.response.close();
      });
      String? persisted;
      final manager = AsmrDownloadManager(
        fileCacheGateway: gateway,
        persistenceReader: () async => null,
        persistenceWriter: (payload) async => persisted = payload,
        stagingDirectoryProvider: () async => root,
      );
      final work = AsmrWork.fromJson(const {
        'id': 701,
        'title': 'Invariant witness',
      });
      AsmrDownloadManager? restored;
      try {
        await manager.startDownload(
          work: work,
          selectedRoots: [
            AsmrTrackFile.fromJson({
              'type': 'audio',
              'title': 'track.mp3',
              'size': 3,
              'mediaDownloadUrl': 'http://127.0.0.1:${server.port}/track',
            }),
          ],
          destinationRoot: 'content://invariant-audit/tree/root',
          customWorkFolderName: 'work',
          conflictPolicy: AsmrDownloadConflictPolicy.overwrite,
          saveMetadata: false,
          saveCover: false,
        );
        await copyStarted.future.timeout(const Duration(seconds: 5));
        final cancelStarted = manager
            .taskStream(work.workKey)
            .firstWhere((task) => task?.message == 'canceling');
        final cancellation = manager.cancelTask(work.workKey);
        final rejected = expectLater(
          cancellation.timeout(const Duration(seconds: 5)),
          throwsA(isA<FileSystemException>()),
        );
        await cancelStarted.timeout(const Duration(seconds: 5));
        releaseCopy.complete();
        await rejected;
        expect(deleteAttempted.isCompleted, isTrue);
        expect(gateway.remainingPaths, hasLength(1));
        expect(
          manager.getTask(work.workKey)?.status,
          AsmrDownloadTaskStatus.failed,
        );
        expect(manager.hasLiveTask, isFalse);
        await manager.shutdown();

        gateway.rejectDelete = false;
        restored = AsmrDownloadManager(
          fileCacheGateway: gateway,
          persistenceReader: () async => persisted,
          persistenceWriter: (payload) async => persisted = payload,
          stagingDirectoryProvider: () async => root,
        );
        await restored.cancelTask(work.workKey);
        expect(gateway.remainingPaths, isEmpty);
        expect(restored.getTask(work.workKey), isNull);
        expect(persisted, isNull);
      } finally {
        if (!releaseCopy.isCompleted) releaseCopy.complete();
        await restored?.shutdown();
        await manager.shutdown();
        await server.close(force: true);
        await root.delete(recursive: true);
      }
    },
  );
}

final class _RejectingDeleteGateway extends FileCachePlatformGateway {
  _RejectingDeleteGateway({
    required this.copyStarted,
    required this.releaseCopy,
    required this.deleteAttempted,
  }) : super(isAndroid: () => true);

  final Completer<void> copyStarted;
  final Completer<void> releaseCopy;
  final Completer<void> deleteAttempted;
  final Set<String> remainingPaths = {};
  final Map<String, Uint8List> _contents = {};
  bool rejectDelete = true;

  @override
  Future<bool?> documentPathExistence(String path) async =>
      remainingPaths.contains(path);

  @override
  Future<void> withLanDocument(
    String uri,
    Future<void> Function(int length, Stream<Uint8List> Function(int, int) read)
    serve,
  ) async {
    final bytes = _contents[uri];
    if (bytes == null) return;
    await serve(
      bytes.length,
      (start, end) => Stream<Uint8List>.value(
        Uint8List.sublistView(bytes, start, end),
      ),
    );
  }

  @override
  Future<String?> ensureFolderPath({
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async => relativePath;

  @override
  Future<bool> copyFileToFolder({
    required String sourcePath,
    required String folder,
    required String relativePath,
    required bool overwrite,
  }) async {
    copyStarted.complete();
    await releaseCopy.future;
    final target = '$folder/$relativePath';
    remainingPaths.add(target);
    _contents[target] = await File(sourcePath).readAsBytes();
    return true;
  }

  @override
  Future<bool> deleteDocumentPath(String path) async {
    if (!deleteAttempted.isCompleted) deleteAttempted.complete();
    if (rejectDelete) return false;
    _contents.remove(path);
    return remainingPaths.remove(path);
  }
}
