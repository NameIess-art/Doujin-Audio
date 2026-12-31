import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/playback_media_reference.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_media_transfer.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_internal_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_cache_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_request_cancellation.dart';

void main() {
  test(
    'HLS chapters share a stream but cache separate playable M4A outputs',
    () async {
      final directory = await Directory.systemTemp.createTemp('cache_hls_');
      final transfer = _HlsCacheTransfer();
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        hlsAudioTransfer: transfer,
        httpClientFactory: () =>
            throw StateError('HLS must not download the manifest as audio'),
      );
      addTearDown(() async { await service.dispose(); await directory.delete(recursive: true); });
      final outputs = <String>[];
      for (final start in [0, 1000]) {
        final reference = PlaybackMediaReference(
          streamUrl: 'https://v.weeab0o.xyz/work/audio.m3u8',
          startMs: start,
          endMs: start + 1000,
        );
        final track = _track(reference.logicalUrl, fileSizeBytes: 999999);
        final output = await service.cacheTrack(
        track, playedPath: reference.streamUrl,
      );
        expect(output, endsWith('.m4a'));
        expect(await File(output!).readAsBytes(), _hlsAudio);
        expect(await service.cacheTrack(track), output);
        outputs.add(output);
      }
      expect(outputs.toSet(), hasLength(2));
      expect(transfer.references.map((reference) => reference.startMs), [
        0,
        1000,
      ]);
      expect(
        transfer.references.every(
          (reference) =>
              reference.httpHeaders['Referer'] == 'https://japaneseasmr.com/',
        ),
        isTrue,
      );
      await File(
        outputs.first,
      ).writeAsString('#EXTM3U\nhttps://cdn.invalid/segment.ts');
      await service.cacheTrack(
        _track(
          const PlaybackMediaReference(
            streamUrl: 'https://v.weeab0o.xyz/work/audio.m3u8',
            endMs: 1000,
          ).logicalUrl,
        ),
      );
      expect(transfer.references, hasLength(3));
      expect(await File(outputs.first).readAsBytes(), _hlsAudio);
    },
  );

  test(
    'cache disposal interrupts HLS and never commits a partial chapter',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'cache_hls_cancel_',
      );
      final started = Completer<void>();
      final transfer = _HlsCacheTransfer(started: started);
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        hlsAudioTransfer: transfer,
      );
      addTearDown(() async { await service.dispose(); await directory.delete(recursive: true); });
      final caching = service.cacheTrack(
        _track('https://media.test/audio.m3u8'),
      );
      await started.future;
      await service.dispose();
      expect(await caching, isNull);
      expect(transfer.cancelled, isTrue);
      expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );

  for (final testCase
      in <({int status, int length, int? expected, bool success})>[
        (status: 200, length: 4, expected: 4, success: true),
        (status: 200, length: 5, expected: null, success: false),
        (status: 200, length: 3, expected: null, success: false),
        (status: 206, length: 4, expected: 4, success: false),
        (status: 200, length: -1, expected: null, success: true),
        (status: 200, length: -1, expected: 5, success: false),
      ]) {
    test('cache verifies EOF and lengths $testCase', () async {
      final directory = await Directory.systemTemp.createTemp('cache_length_');
      final client = _StreamClient(
        Stream.value(_mp3Header),
        status: testCase.status,
        length: testCase.length,
      );
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        httpClientFactory: () => client,
      );
      addTearDown(() async {
        await service.dispose();
        await directory.delete(recursive: true);
      });
      const url = 'https://example.test/audio.mp3';
      final result = await service.cacheTrack(
        _track(
          url,
          fileSizeBytes: testCase.expected,
          remoteMetadata: {
            'fullQualityPlaybackUrls': [url],
          },
        ),
      );
      expect(result != null, testCase.success);
      expect(client.autoUncompress, isFalse);
      expect(
        client.request.headers.value(HttpHeaders.acceptEncodingHeader),
        'identity',
      );
      final files = await Directory(
        '${directory.path}/${AsmrPlaybackCacheService.cacheDirectoryName}',
      ).list().toList();
      expect(files.where((file) => file.path.endsWith('.part')), isEmpty);
      if (testCase.success) {
        expect(result, contains('v3-'));
        expect(await File(result!).readAsBytes(), _mp3Header);
      } else {
        expect(files, isEmpty);
      }
    });
  }

  test(
    'low quality and old metadata use response size, not original size',
    () async {
      final directory = await Directory.systemTemp.createTemp('cache_quality_');
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        httpClientFactory: () =>
            _StreamClient(Stream.value(_mp3Header), length: 4),
      );
      addTearDown(() async {
        await service.dispose();
        await directory.delete(recursive: true);
      });
      for (final metadata in [
        <String, Object?>{},
        <String, Object?>{
          'fullQualityPlaybackUrls': ['https://example.test/full.mp3'],
        },
      ]) {
        final result = await service.cacheTrack(
          _track(
            'https://example.test/low-${metadata.length}.mp3',
            fileSizeBytes: 99,
            remoteMetadata: metadata,
          ),
        );
        expect(result, isNotNull);
      }
    },
  );

  test(
    'legacy cache is retired and damaged v2 hit is downloaded again',
    () async {
      final directory = await Directory.systemTemp.createTemp('cache_version_');
      final root = await Directory(
        '${directory.path}/${AsmrPlaybackCacheService.cacheDirectoryName}',
      ).create();
      const url = 'https://example.test/full.mp3';
      final name = '${sha1.convert(utf8.encode(url))}.mp3';
      final legacy = await File('${root.path}/$name').writeAsBytes([8]);
      final damagedV2 = await File('${root.path}/v2-$name').writeAsBytes([9]);
      final current = File('${root.path}/v3-$name');
      var requests = 0;
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        httpClientFactory: () {
          requests++;
          return _StreamClient(Stream.value(_mp3Header), length: 4);
        },
      );
      addTearDown(() async {
        await service.dispose();
        await directory.delete(recursive: true);
      });
      final track = _track(
        url,
        fileSizeBytes: 4,
        remoteMetadata: {
          'fullQualityPlaybackUrls': [url],
        },
      );
      expect(await service.cacheTrack(track), path.normalize(current.path));
      expect(await legacy.exists(), isFalse);
      expect(await damagedV2.exists(), isFalse);
      expect(await current.readAsBytes(), _mp3Header);
      expect(await service.cacheTrack(track), path.normalize(current.path));
      expect(requests, 1);
    },
  );

  test(
    'mirror-independent canonical key reuses cached track across ASMR mirrors',
    () async {
      final directory = await Directory.systemTemp.createTemp('cache_mirror_');
      var requests = 0;
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        httpClientFactory: () {
          requests++;
          return _StreamClient(Stream.value(_mp3Header), length: 4);
        },
      );
      addTearDown(() async {
        await service.dispose();
        await directory.delete(recursive: true);
      });

      final mirror1Track = _track(
        'https://api.asmr-200.com/api/media/stream/RJ123456/01.mp3?token=aaa',
        fileSizeBytes: 4,
      );
      final mirror2Track = _track(
        'https://api.asmr-300.com/api/media/stream/RJ123456/01.mp3?token=bbb',
        fileSizeBytes: 4,
      );

      final first = await service.cacheTrack(mirror1Track);
      expect(first, isNotNull);
      expect(requests, 1);

      final found = await service.findCachedTrackPath(mirror2Track);
      expect(found, first);

      final second = await service.cacheTrack(mirror2Track);
      expect(second, first);
      expect(requests, 1);
    },
  );

  test('a blocked file write pauses the download source', () async {
    final directory = await Directory.systemTemp.createTemp(
      'asmr_backpressure_',
    );
    final writeStarted = Completer<void>();
    final releaseWrite = Completer<void>();
    final originalIo = _OriginalIo();
    const chunkSize = 64 * 1024;
    const chunkCount = 20;
    var producedChunks = 0;
    Stream<List<int>> body() async* {
      for (var index = 0; index < chunkCount; index++) {
        producedChunks++;
        final chunk = List<int>.filled(chunkSize, index);
        if (index == 0) chunk.setAll(0, _mp3Header);
        yield chunk;
      }
    }

    final service = AsmrPlaybackCacheService(
      temporaryDirectory: () async => directory,
      httpClientFactory: () => _StreamClient(body()),
    );
    addTearDown(() async {
      if (!releaseWrite.isCompleted) releaseWrite.complete();
      await service.dispose();
      await directory.delete(recursive: true);
    });
    await IOOverrides.runZoned(
      () async {
        final result = service.cacheTrack(
          _track('https://example.test/audio.mp3'),
        );
        await writeStarted.future.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        // Two input chunks fill the playback cache's bounded write buffer.
        expect(producedChunks, 2);
        releaseWrite.complete();
        final cached = await result;
        expect(cached, isNotNull);
        final bytes = await File(cached!).readAsBytes();
        expect(bytes.length, chunkSize * chunkCount);
        for (var index = 0; index < chunkCount; index++) {
          expect(bytes[index * chunkSize], index == 0 ? _mp3Header.first : index);
        }
      },
      createFile: (filePath) {
        final file = originalIo.createFile(filePath);
        return filePath.endsWith('.part')
            ? _WriteGateFile(file, writeStarted, releaseWrite.future)
            : file;
      },
    );
  });

  test('distinct cache transfers are capped at two and queued FIFO', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_queue_');
    final requests = <String, HttpRequest>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => requests[request.uri.path] = request);
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      await directory.delete(recursive: true);
    });
    final first = service.cacheTrack(_track(_url(server, '/1.mp3')));
    final second = service.cacheTrack(_track(_url(server, '/2.mp3')));
    await _waitUntil(() => requests.length == 2);
    final thirdTrack = _track(_url(server, '/3.mp3'));
    final third = service.cacheTrack(thirdTrack);
    final duplicate = service.cacheTrack(thirdTrack);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final fourth = service.cacheTrack(_track(_url(server, '/4.mp3')));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(requests.keys, unorderedEquals(['/1.mp3', '/2.mp3']));
    requests['/1.mp3']!.response.add(_mp3Header);
    await requests['/1.mp3']!.response.close();
    await first;
    await _waitUntil(() => requests.length == 3);
    expect(requests.keys.last, '/3.mp3');
    requests['/2.mp3']!.response.add(_mp3Header);
    await requests['/2.mp3']!.response.close();
    await second;
    await _waitUntil(() => requests.length == 4);
    for (final key in ['/3.mp3', '/4.mp3']) {
      requests[key]!.response.add(_mp3Header);
      await requests[key]!.response.close();
    }
    final results = await Future.wait([third, duplicate, fourth]);
    expect(results.every((result) => result != null), isTrue);
    expect(results[0], results[1]);
    expect(requests.keys.skip(2), ['/3.mp3', '/4.mp3']);
  });

  test(
    'switching one owner preserves another owner of the same track',
    () async {
      final directory = await Directory.systemTemp.createTemp('asmr_owners_');
      final requests = <String, HttpRequest>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) => requests[request.uri.path] = request);
      final service = _service(directory);
      addTearDown(() async {
        await service.dispose();
        await server.close(force: true);
        await directory.delete(recursive: true);
      });
      final oldTrack = _track(_url(server, '/shared.mp3'));
      final first = service.cacheTrack(oldTrack, ownerId: 'a');
      final shared = service.cacheTrack(oldTrack, ownerId: 'b');
      await _waitUntil(() => requests.length == 1);
      final next = service.cacheTrack(
        _track(_url(server, '/next.mp3')),
        ownerId: 'a',
      );
      await _waitUntil(() => requests.length == 2);
      requests['/shared.mp3']!.response.add(_mp3Header);
      await requests['/shared.mp3']!.response.close();
      expect(await first, isNotNull);
      expect(await shared, await first);
      requests['/next.mp3']!.response.add(_mp3Header);
      await requests['/next.mp3']!.response.close();
      expect(await next, isNotNull);
      expect(requests, hasLength(2));
    },
  );

  test(
    'owner switching cancels active and obsolete queued transfers',
    () async {
      final directory = await Directory.systemTemp.createTemp('asmr_latest_');
      final requests = <String, HttpRequest>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requests[request.uri.path] = request;
        request.response.add(_mp3Header.take(1).toList());
        await request.response.flush();
      });
      final service = _service(directory);
      addTearDown(() async {
        await service.dispose();
        await server.close(force: true);
        await directory.delete(recursive: true);
      });
      final first = service.cacheTrack(
        _track(_url(server, '/first.mp3')),
        ownerId: 'a',
      );
      final other = service.cacheTrack(
        _track(_url(server, '/other.mp3')),
        ownerId: 'b',
      );
      await _waitUntil(() => requests.length == 2);
      final obsolete = service.cacheTrack(
        _track(_url(server, '/obsolete.mp3')),
        ownerId: 'c',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final latest = service.cacheTrack(
        _track(_url(server, '/latest.mp3')),
        ownerId: 'c',
      );
      service.releaseOwner('a');
      expect(await first.timeout(const Duration(seconds: 1)), isNull);
      expect(await obsolete.timeout(const Duration(seconds: 1)), isNull);
      await _waitUntil(() => requests.containsKey('/latest.mp3'));
      expect(requests.containsKey('/obsolete.mp3'), isFalse);
      requests['/latest.mp3']!.response.add(_mp3Header.sublist(1));
      await requests['/latest.mp3']!.response.close();
      expect(await latest, isNotNull);
      service.releaseOwner('b');
      expect(await other.timeout(const Duration(seconds: 1)), isNull);
      final files = await directory
          .list(recursive: true)
          .where((e) => e is File)
          .toList();
      expect(files, hasLength(1));
      expect(files.single.path.endsWith('.part'), isFalse);
    },
  );

  test('re-entry to a cancelled track waits for partial cleanup', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_reentry_');
    final requests = <HttpRequest>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.add(_mp3Header.take(1).toList());
      await request.response.flush();
      requests.add(request);
    });
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      await directory.delete(recursive: true);
    });
    final track = _track(_url(server, '/same.mp3'));
    final first = service.cacheTrack(track, ownerId: 'session');
    await _waitUntil(() => requests.length == 1);
    service.releaseOwner('session');
    final replacement = service.cacheTrack(track, ownerId: 'session');
    expect(await first, isNull);
    await _waitUntil(() => requests.length == 2);
    requests.last.response.add(_mp3Header.sublist(1));
    await requests.last.response.close();
    final output = await replacement;
    expect(output, isNotNull);
    expect(await File(output!).readAsBytes(), _mp3Header);
    expect(
      await directory.list(recursive: true)
          .where((e) => e.path.endsWith('.part')).toList(),
      isEmpty,
    );
  });

  test(
    'release before root lookup finishes does not start a request',
    () async {
      final root = Completer<Directory>();
      final directory = await Directory.systemTemp.createTemp(
        'asmr_early_stop_',
      );
      var requests = 0;
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () => root.future,
        httpClientFactory: () {
          requests++;
          return _StreamClient(Stream.value([1]));
        },
      );
      addTearDown(() async {
        await service.dispose();
        await directory.delete(recursive: true);
      });
      final pending = service.cacheTrack(
        _track('https://example.test/audio.mp3'),
        ownerId: 'session',
      );
      service.releaseOwner('session');
      root.complete(directory);
      expect(await pending, isNull);
      expect(requests, 0);
    },
  );

  test(
    'releasing an HLS owner cancels without committing a partial file',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'asmr_hls_owner_',
      );
      final started = Completer<void>();
      final transfer = _HlsCacheTransfer(started: started);
      final service = AsmrPlaybackCacheService(
        temporaryDirectory: () async => directory,
        hlsAudioTransfer: transfer,
      );
      addTearDown(() async {
        await service.dispose();
        await directory.delete(recursive: true);
      });
      final pending = service.cacheTrack(
        _track('https://example.test/audio.m3u8'),
        ownerId: 'session',
      );
      await started.future;
      service.releaseOwner('session');
      expect(await pending.timeout(const Duration(seconds: 1)), isNull);
      expect(transfer.cancelled, isTrue);
      expect(
        await directory.list(recursive: true).where((e) => e is File).toList(),
        isEmpty,
      );
    },
  );

  test('dispose finishes active and queued cache transfers', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_queue_stop_');
    var requests = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      request.response.add([1]);
      await request.response.flush();
    });
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      await directory.delete(recursive: true);
    });
    final pending = [
      for (var index = 0; index < 6; index++)
        service.cacheTrack(_track(_url(server, '/$index.mp3'))),
    ];
    await _waitUntil(() => requests == 2);
    await service.dispose().timeout(const Duration(seconds: 1));
    expect(await Future.wait(pending), everyElement(isNull));
    expect(requests, 2);
    expect(
      await service.cacheTrack(_track(_url(server, '/later.mp3'))),
      isNull,
    );
    expect(
      await directory.list(recursive: true).where((e) => e is File).toList(),
      isEmpty,
    );
  });

  test('same ASMR track shares one in-flight download', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_cache_');
    final release = Completer<void>();
    final requestStarted = Completer<void>();
    var requests = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      if (!requestStarted.isCompleted) requestStarted.complete();
      await release.future;
      request.response.add(_mp3Header);
      await request.response.close();
    });
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final track = _track(_url(server, '/audio.mp3'));

    final first = service.cacheTrack(track);
    final second = service.cacheTrack(track);
    await requestStarted.future.timeout(const Duration(seconds: 1));
    expect(requests, 1);
    release.complete();

    final paths = await Future.wait(<Future<String?>>[first, second]);
    expect(paths.first, isNotNull);
    expect(paths.last, paths.first);
    expect(await File(paths.first!).readAsBytes(), _mp3Header);
  });

  test('HTTP 200 documents cannot poison new or existing audio caches', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_document_');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((request) async {
      requests++;
      request.response.headers.contentType = ContentType.binary;
      request.response.add(requests == 1
          ? utf8.encode('  <html>Access denied</html>')
          : _hlsAudio);
      await request.response.close();
    });
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      await directory.delete(recursive: true);
    });
    final track = _track(_url(server, '/document.m4a'));
    expect(await service.cacheTrack(track), isNull);
    final file = File((await service.cacheTrack(track))!);
    await file.writeAsString('{"error":"expired"}');
    expect(await service.cacheTrack(track), file.path);
    expect(await file.readAsBytes(), _hlsAudio);
    expect(requests, 3);
  });

  test('failed ASMR cache download remains retryable', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_retry_');
    var requests = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests++;
      if (requests == 1) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else {
        request.response.add(_mp3Header);
      }
      await request.response.close();
    });
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final track = _track(_url(server, '/retry.mp3'));

    expect(await service.cacheTrack(track), isNull);
    final cached = await service.cacheTrack(track);

    expect(cached, isNotNull);
    expect(requests, 2);
  });

  test('stalled response times out and dispose removes partial file', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_timeout_');
    final requestStarted = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.add(<int>[1]);
      if (!requestStarted.isCompleted) requestStarted.complete();
    });
    final service = _service(
      directory,
      requestTimeout: const Duration(milliseconds: 100),
      idleTimeout: const Duration(milliseconds: 30),
    );
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    final future = service.cacheTrack(_track(_url(server, '/stalled.mp3')));
    await requestStarted.future.timeout(const Duration(seconds: 1));

    expect(await future.timeout(const Duration(seconds: 1)), isNull);
    await service.dispose();
    final partials = directory.existsSync()
        ? directory
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('.part'))
              .toList()
        : const <File>[];
    expect(partials, isEmpty);
  });

  test('stalled response headers respect the request timeout', () async {
    final directory = await Directory.systemTemp.createTemp(
      'asmr_header_timeout_',
    );
    final requestStarted = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      if (!requestStarted.isCompleted) requestStarted.complete();
    });
    final service = _service(
      directory,
      requestTimeout: const Duration(milliseconds: 30),
    );
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    final future = service.cacheTrack(_track(_url(server, '/headers.mp3')));
    await requestStarted.future.timeout(const Duration(seconds: 1));

    expect(await future.timeout(const Duration(seconds: 1)), isNull);
  });

  test('dispose cancels an active download before rename', () async {
    final directory = await Directory.systemTemp.createTemp('asmr_dispose_');
    final responseStarted = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.add(<int>[1]);
      await request.response.flush();
      if (!responseStarted.isCompleted) responseStarted.complete();
    });
    final service = _service(directory);
    addTearDown(() async {
      await service.dispose();
      await server.close(force: true);
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    final future = service.cacheTrack(_track(_url(server, '/dispose.mp3')));
    await responseStarted.future.timeout(const Duration(seconds: 1));
    await service.dispose().timeout(const Duration(seconds: 1));

    expect(await future, isNull);
    final files = directory.existsSync()
        ? directory.listSync(recursive: true).whereType<File>().toList()
        : const <File>[];
    expect(files.where((file) => file.path.endsWith('.part')), isEmpty);
    expect(files.where((file) => !file.path.endsWith('.part')), isEmpty);
  });

  test(
    'findCachedTrackPath rejects truncated or non-audio cached files',
    () async {
      final directory = await Directory.systemTemp.createTemp('asmr_corrupt_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.add(_mp3Header);
        await request.response.close();
      });
      final service = _service(directory);
      addTearDown(() async {
        await service.dispose();
        await server.close(force: true);
        if (await directory.exists()) await directory.delete(recursive: true);
      });

      final url = _url(server, '/corrupt.mp3');
      final track = _track(
        url,
        fileSizeBytes: 1024,
        remoteMetadata: <String, Object?>{
          'playbackUrls': <String>[url],
          'fullQualityPlaybackUrls': <String>[url],
        },
      );
      final validTrack = _track(url);
      final cachedPath = await service.cacheTrack(validTrack);
      expect(cachedPath, isNotNull);

      // Truncated relative to expected full-quality size -> miss.
      expect(await service.findCachedTrackPath(track), isNull);

      // Corrupt HTML payload replacing cached audio -> miss even without size.
      await File(cachedPath!).writeAsString('<html>error</html>');
      expect(await service.findCachedTrackPath(validTrack), isNull);
      // A later commit must be visible without an unrelated cache eviction.
      await File(cachedPath).writeAsBytes(_mp3Header);
      expect(await service.findCachedTrackPath(validTrack), cachedPath);
    },
  );
}

AsmrPlaybackCacheService _service(
  Directory directory, {
  Duration requestTimeout = const Duration(seconds: 1),
  Duration idleTimeout = const Duration(seconds: 1),
}) => AsmrPlaybackCacheService(
  temporaryDirectory: () async => directory,
  requestTimeout: requestTimeout,
  downloadIdleTimeout: idleTimeout,
);

MusicTrack _track(
  String url, {
  int? fileSizeBytes,
  Map<String, Object?>? remoteMetadata,
}) => MusicTrack(
  path: url,
  displayName: 'track.mp3',
  groupKey: 'asmr-work',
  groupTitle: 'ASMR Work',
  groupSubtitle: 'ASMR',
  isSingle: false,
  remoteMetadataKind: 'asmr.one',
  fileSizeBytes: fileSizeBytes,
  remoteMetadata:
      remoteMetadata ??
      <String, Object?>{
        'playbackUrls': <String>[url],
      },
);

String _url(HttpServer server, String path) =>
    'http://${server.address.address}:${server.port}$path';

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for requests');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

final class _OriginalIo extends IOOverrides {}

class _WriteGateFile implements File {
  _WriteGateFile(this.file, this.started, this.release);
  final File file;
  final Completer<void> started;
  final Future<void> release;
  @override
  String get path => file.path;
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<int> length() => file.length();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      file.delete(recursive: recursive);
  @override
  Future<File> rename(String newPath) => file.rename(newPath);
  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) =>
      IOSink(_WriteGateConsumer(file.openWrite(mode: mode), started, release));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _WriteGateConsumer implements StreamConsumer<List<int>> {
  _WriteGateConsumer(this.sink, this.started, this.release);
  final IOSink sink;
  final Completer<void> started;
  final Future<void> release;
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      if (!started.isCompleted) started.complete();
      await release;
      sink.add(chunk);
    }
    await sink.flush();
  }

  @override
  Future<void> close() async => sink.close();
}

class _StreamClient implements HttpClient {
  _StreamClient(this.body, {this.status = 200, this.length = -1});
  final Stream<List<int>> body;
  final int status;
  final int length;
  late _StreamRequest request;
  @override
  bool autoUncompress = true;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      request = _StreamRequest(body, status, length);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StreamRequest implements HttpClientRequest {
  _StreamRequest(this.body, this.status, this.length);
  final Stream<List<int>> body;
  final int status;
  final int length;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() async =>
      _StreamResponse(body, status, length);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StreamResponse extends Stream<List<int>> implements HttpClientResponse {
  _StreamResponse(this.body, this.statusCode, this.contentLength);
  final Stream<List<int>> body;
  @override
  final int statusCode;
  @override
  final int contentLength;
  @override
  final HttpHeaders headers = _Headers();
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => body.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  final values = <String, String>{};
  @override
  String? value(String name) => values[name.toLowerCase()];
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _mp3Header = [0xff, 0xfb, 0x90, 0x64];
const _hlsAudio = [0, 0, 0, 24, 102, 116, 121, 112, 77, 52, 65, 32];

class _HlsCacheTransfer extends AsmrHlsAudioTransfer {
  _HlsCacheTransfer({this.started});
  final Completer<void>? started;
  final references = <PlaybackMediaReference>[];
  bool cancelled = false;
  @override
  Future<void> save({
    required PlaybackMediaReference reference,
    required File output,
    AsmrRequestCancellationToken? cancellationToken,
    bool Function()? isCancelled,
    void Function(double fraction)? onProgress,
    void Function(int bytes)? onBytes,
  }) async {
    references.add(reference);
    await output.writeAsBytes(_hlsAudio);
    if (started != null) {
      started!.complete();
      final wait = Completer<void>();
      final remove = cancellationToken?.addListener(() {
        if (!wait.isCompleted) wait.complete();
      });
      try {
        if (cancellationToken != null) {
          await wait.future;
        } else {
          while (!(isCancelled?.call() ?? false)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
        }
      } finally {
        remove?.call();
      }
      cancelled = true;
      throw const DownloadCancelled();
    }
  }
}
