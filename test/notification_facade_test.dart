import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/application/app_runtime_graph.dart';
import 'package:doujin_audio/app/application/audio_path_coordinator.dart';
import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/notifications_platform_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_playback_cache_service.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/player/application/notification_facade.dart';
import 'package:doujin_audio/features/player/application/audio_state_services.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/playback_command_coordinator.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/timer_facade.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_persistence_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'taskbar thumbnail keeps the displayed audio through pause and falls back in order',
    () async {
      const channel = MethodChannel('test/taskbar_cover');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return <String, Object?>{'ok': true, 'value': null};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final temp = await createTempTestDir('taskbar_cover');

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawColor(const ui.Color(0xffff0000), ui.BlendMode.src);
      canvas.drawRect(
        const ui.Rect.fromLTWH(160, 0, 320, 240),
        ui.Paint()..color = const ui.Color(0xff0000ff),
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(640, 240);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      image.dispose();
      picture.dispose();
      final cover = await File(
        '${temp.path}/封面.png',
      ).writeAsBytes(png.buffer.asUint8List());
      final playingCover = await cover.copy('${temp.path}/playing.png');
      final laterCover = await cover.copy('${temp.path}/later.png');
      final invalidCover = await File(
        '${temp.path}/invalid.png',
      ).writeAsString('invalid image');
      final service = NotificationsPlatformService(
        channel: channel,
        isWindowsOverride: true,
      );
      final items = [
        {'id': 'paused', 'artPath': laterCover.path, 'playing': false},
        {
          'id': 'video',
          'artPath': laterCover.path,
          'playing': true,
          'isVideo': true,
        },
        {'id': 'playing', 'artPath': playingCover.path, 'playing': true},
        {'id': 'broken', 'artPath': invalidCover.path, 'playing': true},
        {'id': 'first-temp', 'artPath': cover.path, 'isTemporary': true},
        {'id': 'later-temp', 'artPath': laterCover.path, 'isTemporary': true},
      ];
      final payload = {'mainSessionId': 'paused', 'items': items};
      expect(
        (await service.syncUnifiedPlaybackNotifications(payload)).isOk,
        true,
      );
      expect(calls, hasLength(1));
      final inFlight = service.pendingCoverUpdate;
      await service.syncUnifiedPlaybackNotifications({...payload, 'volume': 1});
      expect(service.pendingCoverUpdate, same(inFlight));
      await inFlight;
      expect(calls.length, 3);
      expect(calls.last.arguments, containsPair('volume', 1));
      expect(
        (calls.first.arguments as Map).containsKey('taskbarCover'),
        isFalse,
      );
      final pixels = (calls.last.arguments as Map)['taskbarCover'] as Uint8List;
      expect(pixels.length, 320 * 240 * 4);
      expect(pixels.sublist(0, 4), [0, 0, 255, 255]);
      expect(pixels.sublist(pixels.length - 4), [0, 0, 255, 255]);
      expect(
        calls.last.arguments,
        containsPair('taskbarCoverKey', playingCover.path),
      );

      Future<void> sync(Map<String, dynamic> value) async {
        await service.syncUnifiedPlaybackNotifications(value);
        await service.pendingCoverUpdate;
      }

      await sync(payload);
      expect(
        (calls.last.arguments as Map).containsKey('taskbarCover'),
        isFalse,
      );
      await sync({
        'mainSessionId': 'video',
        'items': items.where((item) => item['id'] != 'playing').toList(),
      });
      expect(calls.last.arguments, containsPair('taskbarCoverKey', cover.path));
      await sync({
        'mainSessionId': 'paused',
        'items': items.take(2).toList(),
      });
      expect(calls.last.arguments, containsPair('taskbarCover', null));
      await service.syncUnifiedPlaybackNotifications(payload);
      final obsolete = service.pendingCoverUpdate;
      await service.clearUnifiedPlaybackNotifications();
      await obsolete;
      expect(calls.last.method, 'clearUnifiedPlaybackNotifications');
      await sync(payload);
      expect((calls.last.arguments as Map)['taskbarCover'], isA<Uint8List>());

      final firstAudio = {
        ...items[2],
        'taskbarTrackKey': 1,
        'taskbarPlaybackOrder': 1,
      };
      final secondAudio = {
        ...items[0],
        'playing': true,
        'taskbarTrackKey': 2,
        'taskbarPlaybackOrder': 2,
      };
      final pausedFirst = {...firstAudio, 'playing': false};
      final pausedSecond = {...secondAudio, 'playing': false};
      final temporary = items[4];

      // The first audio stays selected even though the second started later.
      await sync({
        'mainSessionId': firstAudio['id'],
        'items': [temporary, firstAudio, secondAudio],
      });
      await sync({
        'mainSessionId': temporary['id'],
        'items': [temporary, pausedFirst, pausedSecond],
      });
      expect(calls.last.arguments as Map, isNot(contains('taskbarCover')));

      await sync({
        'mainSessionId': firstAudio['id'],
        'items': [temporary, pausedFirst, secondAudio],
      });
      expect(
        calls.last.arguments,
        containsPair('taskbarCoverKey', laterCover.path),
      );
      await sync({
        'mainSessionId': firstAudio['id'],
        'items': [temporary, pausedFirst, pausedSecond],
      });
      expect(calls.last.arguments as Map, isNot(contains('taskbarCover')));

      await sync({
        'mainSessionId': firstAudio['id'],
        'items': [temporary, pausedFirst],
      });
      expect(
        calls.last.arguments,
        containsPair('taskbarCoverKey', playingCover.path),
      );
      await sync({
        'mainSessionId': firstAudio['id'],
        'items': [
          temporary,
          {...items[2], 'playing': false},
        ],
      });
      expect(calls.last.arguments, containsPair('taskbarCoverKey', cover.path));

      // Without a displayed audio, use the most recent played track with art.
      await sync({
        'mainSessionId': temporary['id'],
        'items': [temporary, pausedFirst, pausedSecond],
      });
      expect(
        calls.last.arguments,
        containsPair('taskbarCoverKey', laterCover.path),
      );
    },
  );

  test('Windows keeps late artwork after play and pause coalesce', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final covers = _RecordingNotificationCoverCache();
    final service = _RecordingPlaybackNotificationService();
    final fixture = _createNotificationFixture(service, coverCache: covers);
    addTearDown(fixture.dispose);
    final other = _additionalSession();
    fixture.session.state = const PlayerState(false, ProcessingState.ready);
    fixture.playback.registerSession(other);
    fixture.facade.setFocusedSession(fixture.session.id);
      fixture.facade.observeTaskbarPlayback(other, audible: false);
      other.state = const PlayerState(false, ProcessingState.ready);
      fixture.facade.syncRuntimePlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(Duration.zero);

      Map<String, dynamic> otherItem() =>
          (service.payloads.last['items'] as List<Map<String, dynamic>>)
              .singleWhere((item) => item['id'] == other.id);

      expect(otherItem(), isNot(contains('taskbarTrackKey')));
      expect(covers.requests, isNot(contains(other.currentTrackPath)));

      other.state = const PlayerState(true, ProcessingState.ready);
      fixture.facade.observeTaskbarPlayback(other, audible: true);
    other.state = const PlayerState(false, ProcessingState.ready);
      fixture.facade.observeTaskbarPlayback(other, audible: false);
    fixture.facade.syncRuntimePlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(Duration.zero);
      expect(service.payloads, hasLength(2));
    expect(otherItem(), containsPair('playing', false));
    expect(otherItem(), containsPair('taskbarTrackKey', isA<int>()));
    covers.requests[other.currentTrackPath]!.complete('/covers/paused.jpg');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(otherItem(), containsPair('artPath', '/covers/paused.jpg'));

    other.currentTrackPath = '/tracks/replacement.mp3';
    fixture.facade.syncRuntimePlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(Duration.zero);
    expect(otherItem(), isNot(contains('taskbarTrackKey')));
    expect(otherItem(), isNot(contains('artPath')));
    expect(covers.requests, isNot(contains(other.currentTrackPath)));
  });

  test(
    'Windows sync refreshes artwork from non-focused temporary sessions',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final covers = _RecordingNotificationCoverCache();
      final service = _RecordingPlaybackNotificationService();
      final fixture = _createNotificationFixture(service, coverCache: covers);
      addTearDown(fixture.dispose);
      fixture.session.state = const PlayerState(false, ProcessingState.ready);
      final temporary = _additionalSession()
        ..isTemporary = true
        ..state = const PlayerState(false, ProcessingState.ready);
      fixture.playback.registerSession(temporary);
      fixture.facade.setFocusedSession(fixture.session.id);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(Duration.zero);

      covers.requests[temporary.currentTrackPath]!.complete('/covers/temp.jpg');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(service.payloads.last['mainSessionId'], fixture.session.id);
      final items =
          service.payloads.last['items'] as List<Map<String, dynamic>>;
      expect(
        items.singleWhere((item) => item['id'] == temporary.id),
        allOf(
          containsPair('isTemporary', true),
          containsPair('artPath', '/covers/temp.jpg'),
        ),
      );
    },
  );

  test('remote session cover checks and payloads use owned metadata', () async {
    final service = _RecordingPlaybackNotificationService();
    final resolvedPaths = <String>[];
    final fixture = _createNotificationFixture(
      service,
      registerSession: false,
      trackByPath: (trackPath) {
        resolvedPaths.add(trackPath);
        return null;
      },
    );
    addTearDown(fixture.dispose);
    final tracks = List.generate(
      80,
      (index) => _notificationTrack(
        'https://audio.example.com/$index.mp3',
        'Remote audio $index',
      ),
    );
    for (final track in tracks) {
      fixture.playback.createTrackSession(track, customQueueTracks: [track]);
    }

    for (var lookup = 0; lookup < 12; lookup++) {
      expect(fixture.facade.isActiveCoverKey('unrelated:$lookup'), isFalse);
    }
    expect(resolvedPaths, isEmpty);

    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(resolvedPaths, isEmpty);
    final items = service.payloads.single['items'] as List;
    expect(items, hasLength(tracks.length));
    expect(
      items.map((item) => item['title']),
      unorderedEquals(tracks.map((track) => track.displayName)),
    );
  });

  test('privacy masks every session even when artwork finishes late', () async {
    var enabled = false;
    final covers = _RecordingNotificationCoverCache();
    final service = _RecordingPlaybackNotificationService();
    final fixture = _createNotificationFixture(
      service,
      coverCache: covers,
      privatePlayback: () => enabled,
    );
    addTearDown(fixture.dispose);
    fixture.playback.registerSession(_additionalSession());
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(Duration.zero);
    final original = service.payloads.last['items'] as List;
    enabled = true;
    fixture.facade.refreshPlaybackPrivacy();
    covers.requests.values.single.complete('/private.jpg');
    covers.requests.clear();
    await Future<void>.delayed(Duration.zero);
    final masked = service.payloads.last['items'] as List;
    expect(masked, hasLength(2));
    for (final item in masked) {
      expect(item['title'], 'Doujin Audio');
      expect(item, isNot(contains('artPath')));
      expect(item, isNot(contains('subtitle')));
      expect(item, contains('hasNext'));
    }
    enabled = false;
    fixture.facade.refreshPlaybackPrivacy();
    await Future<void>.delayed(Duration.zero);
    final restored = service.payloads.last['items'] as List;
    expect(restored.map((i) => i['title']), original.map((i) => i['title']));
  });

  test(
    'notification artwork follows focus without loading other covers',
    () async {
      final covers = _RecordingNotificationCoverCache();
      final service = _RecordingPlaybackNotificationService();
      final fixture = _createNotificationFixture(service, coverCache: covers);
      addTearDown(fixture.dispose);
      final fallback = _additionalSession();
      fixture.playback.registerSession(fallback);
      fixture.facade.setFocusedSession('missing-session');
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(Duration.zero);

      final firstPath = fallback.currentTrackPath;
      final secondPath = fixture.session.currentTrackPath;
      expect(covers.requests.keys, [firstPath]);
      expect(service.payloads.last['mainSessionId'], fallback.id);
      expect(service.payloads.last['items'], hasLength(2));

      fixture.facade.setFocusedSession(fixture.session.id);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(Duration.zero);
      expect(covers.requests.keys, [firstPath, secondPath]);
      expect(service.payloads.last['mainSessionId'], fixture.session.id);

      final syncCount = service.syncCount;
      covers.requests[firstPath]!.complete('/covers/first.jpg');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(service.syncCount, syncCount);

      covers.requests[secondPath]!.complete('/covers/second.jpg');
      await Future<void>.delayed(Duration.zero);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(Duration.zero);
      final items =
          service.payloads.last['items'] as List<Map<String, dynamic>>;
      expect(
        items.singleWhere(
          (item) => item['id'] == fixture.session.id,
        )['artPath'],
        '/covers/second.jpg',
      );
    },
  );

  for (final queueHasOriginalPath in [false, true]) {
    test(
      'notification metadata resolves ${queueHasOriginalPath ? 'original' : 'retargeted'} queue paths',
      () async {
        final service = _RecordingPlaybackNotificationService();
        final resolvedPaths = <String>[];
        final fixture = _createNotificationFixture(
          service,
          trackByPath: (trackPath) {
            resolvedPaths.add(trackPath);
            return null;
          },
        );
        addTearDown(fixture.dispose);
        const original = 'https://audio.example.com/before.mp3';
        const retargeted = 'https://audio.example.com/after.mp3';
        final track = _notificationTrack(
          queueHasOriginalPath ? original : retargeted,
          'Owned queue title',
        );
        fixture.session
          ..customQueueTracks = [track]
          ..currentTrackPath = queueHasOriginalPath ? retargeted : original;
        fixture.playback.rememberRetargetedPath(original, retargeted);

        expect(fixture.facade.isActiveCoverKey('unrelated'), isFalse);
        expect(resolvedPaths, isEmpty);
        fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(resolvedPaths, isEmpty);
        final items = service.payloads.single['items'] as List;
        expect(items.single['title'], track.displayName);
      },
    );
  }

  test('notification metadata falls back when queue has no track', () async {
    final service = _RecordingPlaybackNotificationService();
    final track = _notificationTrack(
      'https://audio.example.com/fallback.mp3',
      'Fallback title',
    );
    final resolvedPaths = <String>[];
    final fixture = _createNotificationFixture(
      service,
      trackByPath: (trackPath) {
        resolvedPaths.add(trackPath);
        return track;
      },
    );
    addTearDown(fixture.dispose);
    fixture.session.currentTrackPath = track.path;

    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(resolvedPaths, [track.path]);
    final items = service.payloads.single['items'] as List;
    expect(items.single['title'], track.displayName);
  });

  test(
    'disabled notifications never load subtitles on focused progress',
    () async {
      var loads = 0;
      final subtitles = PlaybackSubtitleService(
        trackResolver: (_) => null,
        subtitleLoader: (_, _) async {
          loads++;
          return null;
        },
      );
      addTearDown(subtitles.dispose);
      var enabled = false;
      final fixture = _createNotificationFixture(
        _RecordingPlaybackNotificationService(),
        subtitles: subtitles,
        notificationsEnabled: () => enabled,
      );
      addTearDown(fixture.dispose);
      fixture.facade.registerSessionFocus(fixture.session.id);
      for (var tick = 0; tick < 120; tick++) {
        fixture.facade.refreshSessionSubtitle(
          fixture.session,
          position: Duration(milliseconds: tick * 500),
          syncNotification: false,
        );
      }
      await Future<void>.delayed(Duration.zero);
      expect(loads, 0);

      enabled = true;
      fixture.facade.refreshSessionSubtitle(
        fixture.session,
        syncNotification: false,
      );
      await subtitles.load(fixture.session.currentTrackPath);
      expect(loads, 1);
    },
  );

  test(
    'enabled focused notifications limit failed remote subtitle retries',
    () async {
      var loads = 0;
      var now = DateTime(2026);
      final subtitles = PlaybackSubtitleService(
        trackResolver: (path) => MusicTrack(
          path: path,
          displayName: 'Remote track',
          groupKey: 'work',
          groupTitle: 'Work',
          groupSubtitle: 'ASMR',
          isSingle: false,
          remoteMetadataKind: 'asmr.one',
          remoteMetadata: const {
            'subtitleUrl': 'https://example.com/missing.vtt',
          },
        ),
        subtitleLoader: (_, _) async {
          loads++;
          return null;
        },
        now: () => now,
      );
      addTearDown(subtitles.dispose);
      final fixture = _createNotificationFixture(
        _RecordingPlaybackNotificationService(),
        subtitles: subtitles,
      );
      addTearDown(fixture.dispose);
      for (var tick = 0; tick < 120; tick++) {
        fixture.facade.refreshSessionSubtitle(
          fixture.session,
          position: Duration(milliseconds: tick * 500),
          syncNotification: false,
        );
        await Future<void>.delayed(Duration.zero);
        now = now.add(const Duration(milliseconds: 500));
      }
      expect(loads, 2);
    },
  );

  test(
    'failed platform synchronization is retried without caching success',
    () async {
      const channel = MethodChannel('test/notification_sync_failure');
      var attempts = 0;
      var fail = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        attempts++;
        return fail
            ? <String, Object?>{
                'ok': false,
                'errorCode': 'platform_error',
                'error': 'Power request failed.',
              }
            : <String, Object?>{'ok': true, 'value': null};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final fixture = _createNotificationFixture(
        PlaybackNotificationService(
          notificationsPlatformService: NotificationsPlatformService(
            channel: channel,
            isWindowsOverride: true,
          ),
        ),
      );
      addTearDown(fixture.dispose);

      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fixture.stateService.unifiedNotificationSyncKey, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(attempts, 1);

      fail = false;
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(attempts, 2);
      expect(fixture.stateService.unifiedNotificationSyncKey, isNotNull);

      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(attempts, 2);

      fail = true;
      fixture.session.setOptimisticState(playing: false);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(attempts, 3);
      expect(fixture.stateService.unifiedNotificationSyncKey, isNull);

      fail = false;
      fixture.session.setOptimisticState(playing: true);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(attempts, 4);
      expect(fixture.stateService.unifiedNotificationSyncKey, isNotNull);
    },
  );

  test('failed empty-session clear does not suppress the next clear', () async {
    final service = _RecordingPlaybackNotificationService()..failClear = true;
    final fixture = _createNotificationFixture(service, registerSession: false);
    addTearDown(fixture.dispose);

    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.clearCount, 1);
    expect(fixture.stateService.unifiedNotificationSyncKey, isNull);

    service.failClear = false;
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.clearCount, 2);
    expect(fixture.stateService.unifiedNotificationSyncKey, isNotNull);
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.clearCount, 2);
  });

  for (final pauseDuringSync in <bool>[true, false]) {
    test(
      pauseDuringSync
          ? 'failed in-flight sync preserves a newer paused payload'
          : 'failed in-flight sync does not immediately retry the same payload',
      () async {
        final service = _BlockingPlaybackNotificationService()
          ..failFirstSync = true;
        final fixture = _createNotificationFixture(service);
        addTearDown(fixture.dispose);

        fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
        await service.firstSyncStarted.future;
        if (pauseDuringSync) {
          fixture.session.setOptimisticState(playing: false);
        }
        fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
        service.releaseFirstSync.complete();
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(service.syncCount, pauseDuringSync ? 2 : 1);
        if (pauseDuringSync) {
          expect(
            (service.payloads.last['items'] as List).single['playing'],
            isFalse,
          );
          expect(fixture.stateService.unifiedNotificationSyncKey, isNotNull);
        } else {
          expect(fixture.stateService.unifiedNotificationSyncKey, isNull);
          fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(service.syncCount, 2);
        }
      },
    );
  }

  test(
    'nonfocused settings and progress reuse notification presentation',
    () async {
      final service = _RecordingPlaybackNotificationService();
      final commands = _NoopNotificationPlaybackCommands();
      final resolvedPaths = <String>[];
      final fixture = _createNotificationFixture(
        service,
        commands: commands,
        trackByPath: (trackPath) {
          resolvedPaths.add(trackPath);
          return null;
        },
      );
      addTearDown(fixture.dispose);
      final other = _additionalSession();
      fixture.playback.registerSession(other);
      fixture.facade.setFocusedSession(fixture.session.id);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final focusedItem = (service.payloads.single['items'] as List).firstWhere(
        (item) => item['id'] == fixture.session.id,
      );
      resolvedPaths.clear();
      commands.adjacentSessionIds.clear();

      other.volume = .35;
      other.speed = 1.4;
      other.lastKnownPosition = const Duration(seconds: 3);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(service.syncCount, 1);
      expect(resolvedPaths, isEmpty);
      expect(commands.adjacentSessionIds, isEmpty);

      other.customQueueTracks = const [];
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.syncCount, 1);
      expect(resolvedPaths, isEmpty);
      expect(commands.adjacentSessionIds, everyElement(other.id));

      other.currentTrackPath = '/tracks/changed.mp3';
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.syncCount, 2);
      expect(resolvedPaths, <String>[other.currentTrackPath]);
      final updatedFocusedItem = (service.payloads.last['items'] as List)
          .firstWhere((item) => item['id'] == fixture.session.id);
      expect(identical(updatedFocusedItem, focusedItem), isTrue);
    },
  );

  test(
    'notification membership and focus synchronize without metadata rebuild',
    () async {
      final service = _RecordingPlaybackNotificationService();
      final resolvedPaths = <String>[];
      final fixture = _createNotificationFixture(
        service,
        trackByPath: (trackPath) {
          resolvedPaths.add(trackPath);
          return null;
        },
      );
      addTearDown(fixture.dispose);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      resolvedPaths.clear();
      final other = _additionalSession();
      fixture.playback.registerSession(other);
      fixture.facade.setFocusedSession(fixture.session.id);
      fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.syncCount, 2);
      expect(resolvedPaths, <String>[other.currentTrackPath]);
      expect((service.payloads.last['items'] as List).length, 2);
      resolvedPaths.clear();

      fixture.facade.setFocusedSession(other.id);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(service.syncCount, 3);
      expect(service.payloads.last['mainSessionId'], other.id);
      expect(resolvedPaths, isEmpty);
    },
  );

  test('notification synchronization coalesces while paused', () async {
    final service = _RecordingPlaybackNotificationService();
    final fixture = _createNotificationFixture(service);
    addTearDown(fixture.dispose);

    fixture.facade.setSynchronizationPaused(true);
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.syncCount, 0);

    fixture.facade.setSynchronizationPaused(false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.syncCount, 1);
  });

  test('queued debounce survives synchronization pause', () async {
    final service = _RecordingPlaybackNotificationService();
    final fixture = _createNotificationFixture(service);
    addTearDown(fixture.dispose);

    fixture.facade.syncPlaybackState();
    expect(fixture.stateService.unifiedNotificationSyncTimer, isNotNull);

    fixture.facade.setSynchronizationPaused(true);
    expect(fixture.stateService.unifiedNotificationSyncTimer, isNull);
    expect(fixture.stateService.synchronizationPendingWhilePaused, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(service.syncCount, 0);

    fixture.facade.setSynchronizationPaused(false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.syncCount, 1);
    expect(fixture.stateService.synchronizationPendingWhilePaused, isFalse);
  });

  test('queued in-flight synchronization waits for resume', () async {
    final service = _BlockingPlaybackNotificationService();
    final fixture = _createNotificationFixture(service);
    addTearDown(fixture.dispose);

    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await service.firstSyncStarted.future;

    fixture.session.setOptimisticState(playing: false);
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    fixture.facade.setSynchronizationPaused(true);
    service.releaseFirstSync.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(service.syncCount, 1);
    expect(fixture.stateService.synchronizationPendingWhilePaused, isTrue);

    fixture.facade.setSynchronizationPaused(false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(service.syncCount, 2);
    expect(
      (service.payloads.last['items'] as List<dynamic>).single['playing'],
      isFalse,
    );
  });

  test('runtime changes reach system controls during interaction', () async {
    final service = _BlockingPlaybackNotificationService();
    final covers = _RecordingNotificationCoverCache();
    final fixture = _createNotificationFixture(service, coverCache: covers);
    addTearDown(fixture.dispose);

    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    await service.firstSyncStarted.future;
    final previousPath = fixture.session.currentTrackPath;

    fixture.facade.setSynchronizationPaused(true);
    fixture.session
      ..currentTrackPath = '/audio/next-track.mp3'
      ..setOptimisticState(playing: false);
    fixture.facade.syncRuntimePlaybackState();
    fixture.facade.syncPlaybackState(immediateUnifiedSync: true);
    service.releaseFirstSync.complete();
    await Future<void>.delayed(Duration.zero);

    expect(service.syncCount, 2);
    final item = (service.payloads.last['items'] as List).single as Map;
    expect(item['title'], 'next-track');
    expect(item['playing'], isFalse);
    expect(covers.requests.keys, [previousPath]);

    fixture.facade.setSynchronizationPaused(false);
    await Future<void>.delayed(Duration.zero);
    expect(covers.requests.keys, [previousPath, '/audio/next-track.mp3']);
    for (final request in covers.requests.values) {
      request.complete(null);
    }
  });

  test('pause and resume without pending work does not synchronize', () async {
    final service = _RecordingPlaybackNotificationService();
    final fixture = _createNotificationFixture(service);
    addTearDown(fixture.dispose);

    fixture.facade.setSynchronizationPaused(true);
    fixture.facade.setSynchronizationPaused(false);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(service.syncCount, 0);
  });

  test('NotificationFacade owns guarded pause action coordination', () async {
    SharedPreferences.setMockInitialValues(const {});
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository();
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final timer = TimerFacade.create();
    final facade = NotificationFacade.create(
      service: PlaybackNotificationService(),
    );
    final subtitles = PlaybackSubtitleService(trackResolver: (_) => null);
    final commands = PlaybackCommandCoordinator(
      library: library,
      playback: playback,
      timer: timer,
      notifications: facade,
      asmrPlaybackCacheEnabled: () => false,
      audioPaths: AudioPathCoordinator(library: library, playback: playback),
      subtitles: subtitles,
      activateAudioSession: () async => true,
      asmrPlaybackCacheService: AsmrPlaybackCacheService(),
      notifyPlaybackChanged: () {},
      syncNotificationState: ({bool immediateUnifiedSync = false}) {},
    );
    playback.attachCommandPort(commands);
    final session = PlaybackSession(
      id: 'notification-session',
      currentTrackPath: '/tracks/notification.mp3',
      loopMode: SessionLoopMode.folderSequential,
      nonSingleLoopMode: SessionLoopMode.folderSequential,
      volume: 1,
      createdAt: DateTime(2026),
      state: const PlayerState(true, ProcessingState.ready),
    );
    var focusedSessionId = '';
    addTearDown(() async {
      await session.shutdown();
      await commands.dispose();
      await timer.dispose();
      await facade.dispose();
      await playback.dispose();
      await library.dispose();
      subtitles.dispose();
    });
    playback.registerSession(session);
    facade.attachActions(
      playback: playback,
      resolveSession: ([sessionId]) =>
          sessionId == null || sessionId == session.id ? session : null,
      resolveActionSession: () => session,
      resumeSession: (_) async {},
      setFocusSessionId: (sessionId) => focusedSessionId = sessionId ?? '',
      notify: () {},
      syncKeepAlive: () {},
      notifyNotificationChanged: () {},
    );

    await facade.pausePrimarySession();

    expect(native.pausedSessionIds, <String>[session.id]);
    expect(session.state.playing, isFalse);
    expect(focusedSessionId, session.id);
  });

  test('notification pause failure keeps the session playing', () async {
    SharedPreferences.setMockInitialValues(const {});
    final library = _createLibraryFacade();
    final native = _RecordingNativePlaybackRepository()..failPause = true;
    final playback = PlaybackFacade.create(
      databaseRepository:
          library.databaseRepository as PlaybackPersistenceRepository,
      nativeRepository: native,
    )..configurePersistence(enabled: false);
    final timer = TimerFacade.create();
    final facade = NotificationFacade.create(
      service: PlaybackNotificationService(),
    );
    final subtitles = PlaybackSubtitleService(trackResolver: (_) => null);
    final commands = PlaybackCommandCoordinator(
      library: library,
      playback: playback,
      timer: timer,
      notifications: facade,
      asmrPlaybackCacheEnabled: () => false,
      audioPaths: AudioPathCoordinator(library: library, playback: playback),
      subtitles: subtitles,
      activateAudioSession: () async => true,
      asmrPlaybackCacheService: AsmrPlaybackCacheService(),
      notifyPlaybackChanged: () {},
      syncNotificationState: ({bool immediateUnifiedSync = false}) {},
    );
    playback.attachCommandPort(commands);
    final session = PlaybackSession(
      id: 'notification-pause-failure',
      currentTrackPath: '/tracks/failure.mp3',
      loopMode: SessionLoopMode.folderSequential,
      nonSingleLoopMode: SessionLoopMode.folderSequential,
      volume: 1,
      createdAt: DateTime(2026),
      state: const PlayerState(true, ProcessingState.ready),
    );
    playback.registerSession(session);
    facade.attachActions(
      playback: playback,
      resolveSession: ([sessionId]) => session,
      resolveActionSession: () => session,
      resumeSession: (_) async {},
      setFocusSessionId: (_) {},
      notify: () {},
      syncKeepAlive: () {},
      notifyNotificationChanged: () {},
    );
    addTearDown(() async {
      await commands.dispose();
      await timer.dispose();
      await facade.dispose();
      await playback.dispose();
      await library.dispose();
      subtitles.dispose();
    });

    await facade.pausePrimarySession();

    expect(session.state.playing, isTrue);
    expect(native.pausedSessionIds, <String>[session.id]);
  });

  test(
    'notification pause and toggle respect playbackRequested during buffering/starting',
    () async {
      SharedPreferences.setMockInitialValues(const {});
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      )..configurePersistence(enabled: false);
      final timer = TimerFacade.create();
      final facade = NotificationFacade.create(
        service: PlaybackNotificationService(),
      );
      final subtitles = PlaybackSubtitleService(trackResolver: (_) => null);
      final commands = PlaybackCommandCoordinator(
        library: library,
        playback: playback,
        timer: timer,
        notifications: facade,
        asmrPlaybackCacheEnabled: () => false,
        audioPaths: AudioPathCoordinator(library: library, playback: playback),
        subtitles: subtitles,
        activateAudioSession: () async => true,
        asmrPlaybackCacheService: AsmrPlaybackCacheService(),
        notifyPlaybackChanged: () {},
        syncNotificationState: ({bool immediateUnifiedSync = false}) {},
      );
      playback.attachCommandPort(commands);
      final session = PlaybackSession(
        id: 'starting-session',
        currentTrackPath: '/tracks/starting.mp3',
        loopMode: SessionLoopMode.folderSequential,
        nonSingleLoopMode: SessionLoopMode.folderSequential,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.loading),
      )
        ..loadedPath = '/tracks/starting.mp3'
        ..beginPreparation(showLoading: true, autoPlay: true);
      playback.registerSession(session);
      facade.attachActions(
        playback: playback,
        resolveSession: ([sessionId]) => session,
        resolveActionSession: () => session,
        resumeSession: (_) async {},
        setFocusSessionId: (_) {},
        notify: () {},
        syncKeepAlive: () {},
        notifyNotificationChanged: () {},
      );
      addTearDown(() async {
        await commands.dispose();
        await timer.dispose();
        await facade.dispose();
        await playback.dispose();
        await library.dispose();
        subtitles.dispose();
      });

      expect(session.playbackRequested, isTrue);
      await facade.toggleSessionPlayback(session.id);

      expect(native.pausedSessionIds, <String>[session.id]);
      expect(session.playbackRequested, isFalse);
      facade.detachRuntime();
    },
  );

  test(
    'SMTC and Spacebar play/pause route through timer state, fade reset, and completion restart',
    () async {
      SharedPreferences.setMockInitialValues(const {});
      final library = _createLibraryFacade();
      final native = _RecordingNativePlaybackRepository();
      final playback = PlaybackFacade.create(
        databaseRepository:
            library.databaseRepository as PlaybackPersistenceRepository,
        nativeRepository: native,
      );
      final timerService = TimerService();
      final timer = TimerFacade.create(service: timerService);
      final facade = NotificationFacade.create(
        service: _RecordingPlaybackNotificationService(),
      );
      final graph = createAppRuntimeGraph(
        library: library,
        playback: playback,
        timer: timer,
        notifications: facade,
        settings: SettingsRepository(),
        persistenceEnabled: false,
      );
      final session = PlaybackSession(
        id: 'smtc-session',
        currentTrackPath: '/tracks/smtc.mp3',
        loopMode: SessionLoopMode.folderSequential,
        nonSingleLoopMode: SessionLoopMode.folderSequential,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.ready),
      )..loadedPath = '/tracks/smtc.mp3';
      playback.registerSession(session);
      facade.setFocusedSession(session.id);
      addTearDown(graph.runtime.dispose);

      // 1. Trigger mode + timer-paused session: SMTC play clears timer pause,
      // resets fade multiplier to 1, and starts trigger countdown.
      timer.configureTimer(TimerMode.trigger, const Duration(minutes: 5));
      timerService.pausedByTimerSessionIds.add(session.id);
      await facade.playPrimarySession();
      expect(timerService.pausedByTimerSessionIds, isEmpty);
      expect(timerService.timerActive, isTrue);
      expect(native.fadeMultipliers, contains((session.id, 1.0)));
      expect(native.playedSessionIds, [session.id]);

      // 2. SMTC pause routes through PlaybackCommandPort.pauseSession and
      // clears timer pause state on manual stop.
      timerService.pausedByTimerSessionIds.add(session.id);
      await facade.pausePrimarySession();
      expect(timerService.pausedByTimerSessionIds, isEmpty);
      expect(native.pausedSessionIds, [session.id]);

      // 3. Spacebar / SMTC toggle on a completed session restarts from zero.
      session
        ..setOptimisticPosition(const Duration(seconds: 90))
        ..setOptimisticState(
          playing: false,
          processingState: ProcessingState.completed,
        );
      await facade.toggleSessionPlayback(session.id);
      expect(native.preparedStartPositions, [Duration.zero]);
    },
  );
}

MusicTrack _notificationTrack(String path, String title) => MusicTrack(
  path: path,
  displayName: title,
  groupKey: 'notification-work',
  groupTitle: 'Notification work',
  groupSubtitle: '',
  isSingle: false,
);

_NotificationFixture _createNotificationFixture(
  PlaybackNotificationService service, {
  bool registerSession = true,
  NotificationPlaybackCommands? commands,
  NotificationTrackResolver? trackByPath,
  PlaybackSubtitleService? subtitles,
  bool Function()? privatePlayback,
  bool Function()? notificationsEnabled,
  CoverArtworkCacheService? coverCache,
}) {
  final library = LibraryFacade.create(
    databaseRepository: TestPersistenceRepository(),
    coverArtworkCacheService: coverCache,
  );
  final playback = PlaybackFacade.create(
    databaseRepository:
        library.databaseRepository as PlaybackPersistenceRepository,
  );
  final stateService = NotificationCoordinatorService();
  final facade = NotificationFacade.create(
    service: service,
    stateService: stateService,
  );
  library.configureCoverArtworkRuntime(
    isActiveCoverKey: (_) => false,
    onActiveCoverChanged: () {},
  );
  final session = PlaybackSession(
    id: 'paused-notification-session',
    currentTrackPath: '/tracks/paused.mp3',
    loopMode: SessionLoopMode.folderSequential,
    nonSingleLoopMode: SessionLoopMode.folderSequential,
    volume: 1,
    createdAt: DateTime(2026),
    state: const PlayerState(true, ProcessingState.ready),
  );
  if (registerSession) playback.registerSession(session);
  facade.attachActions(
    playback: playback,
    resolveSession: ([sessionId]) => session,
    resolveActionSession: () => session,
    resumeSession: (_) async {},
    setFocusSessionId: (_) {},
    notify: () {},
    syncKeepAlive: () {},
    notifyNotificationChanged: () {},
  );
  facade.attachSynchronization(
    playbackCommands: commands ?? _NoopNotificationPlaybackCommands(),
    subtitles: subtitles ?? PlaybackSubtitleService(trackResolver: (_) => null),
    trackByPath: trackByPath ?? (_) => null,
    coverArtworkCacheService: library.coverArtworkCacheService,
    privatePlayback: privatePlayback ?? () => false,
    notificationsEnabled: notificationsEnabled ?? () => true,
  );
  return _NotificationFixture(library, playback, facade, stateService, session);
}

PlaybackSession _additionalSession() => PlaybackSession(
  id: 'other-notification-session',
  currentTrackPath: '/tracks/other.mp3',
  loopMode: SessionLoopMode.folderSequential,
  nonSingleLoopMode: SessionLoopMode.folderSequential,
  volume: 1,
  createdAt: DateTime(2026, 2),
  state: const PlayerState(true, ProcessingState.ready),
);

final class _NotificationFixture {
  const _NotificationFixture(
    this.library,
    this.playback,
    this.facade,
    this.stateService,
    this.session,
  );

  final LibraryFacade library;
  final PlaybackFacade playback;
  final NotificationFacade facade;
  final NotificationCoordinatorService stateService;
  final PlaybackSession session;

  Future<void> dispose() async {
    await session.shutdown();
    await facade.dispose();
    await playback.dispose();
    await library.dispose();
  }
}

final class _RecordingPlaybackNotificationService
    extends PlaybackNotificationService {
  int syncCount = 0;
  int clearCount = 0;
  bool failClear = false;
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];

  @override
  Future<NativeResult<void>> clearUnifiedNotifications() async {
    clearCount++;
    return failClear
        ? const NativeFailure<void>('Power release failed.')
        : const NativeSuccess<void>();
  }

  @override
  Future<NativeResult<void>> syncUnifiedNotifications(
    Map<String, dynamic> payload,
  ) async {
    syncCount++;
    payloads.add(payload);
    return const NativeSuccess<void>();
  }
}

final class _RecordingNotificationCoverCache extends CoverArtworkCacheService {
  _RecordingNotificationCoverCache() : super(libraryService: LibraryService());

  final requests = <String, Completer<String?>>{};

  @override
  Future<String?> futureForPlaybackTrack(
    MusicTrack? track, {
    String? trackPath,
  }) {
    final path = trackPath ?? track!.path;
    expect(requests.containsKey(path), isFalse);
    return (requests[path] = Completer<String?>()).future;
  }
}

final class _BlockingPlaybackNotificationService
    extends PlaybackNotificationService {
  final Completer<void> firstSyncStarted = Completer<void>();
  final Completer<void> releaseFirstSync = Completer<void>();
  final List<Map<String, dynamic>> payloads = <Map<String, dynamic>>[];
  int syncCount = 0;
  bool failFirstSync = false;

  @override
  Future<NativeResult<void>> syncUnifiedNotifications(
    Map<String, dynamic> payload,
  ) async {
    payloads.add(payload);
    syncCount++;
    if (syncCount == 1) {
      firstSyncStarted.complete();
      await releaseFirstSync.future;
      if (failFirstSync) {
        return const NativeFailure<void>('Power request failed.');
      }
    }
    return const NativeSuccess<void>();
  }
}

final class _NoopNotificationPlaybackCommands
    implements NotificationPlaybackCommands {
  final List<String> adjacentSessionIds = <String>[];
  @override
  bool hasAdjacent(PlaybackSession session, {required bool forward}) {
    adjacentSessionIds.add(session.id);
    return false;
  }
}

final class _RecordingNativePlaybackRepository
    extends NativePlaybackRepository {
  final List<String> pausedSessionIds = <String>[];
  final List<String> playedSessionIds = <String>[];
  final List<(String, double)> fadeMultipliers = <(String, double)>[];
  final List<Duration> preparedStartPositions = <Duration>[];
  bool failPause = false;

  @override
  Future<NativeResult<NativePlaybackSnapshot>> prepareSession({
    required String sessionId,
    required Uri uri,
    required String title,
    String? path,
    String? subtitle,
    Uri? artUri,
    Duration startPosition = Duration.zero,
    double volume = 1,
    bool repeatOne = false,
    bool autoPlay = false,
    double speed = 1,
    NativeAudioEffects? audioEffects,
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    bool repeatAll = false,
    bool shuffle = false,
    List<Uri>? candidateUris,
    bool deferPlayerCreation = false,
    bool isTemporary = false,
    bool reuseExistingQueue = false,
  }) async {
    preparedStartPositions.add(startPosition);
    return NativeSuccess(
      NativePlaybackSnapshot(
        sessionId: sessionId,
        path: path ?? uri.toString(),
        playing: autoPlay,
        playWhenReady: autoPlay,
        processingState: 'ready',
        position: startPosition,
        bufferedPosition: startPosition,
        volume: volume,
        boostGain: 1,
        channelSwapEnabled: false,
      ),
    );
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> play(
    String sessionId, {
    int transportCommandId = 0,
    bool exclusive = false,
  }) async {
    playedSessionIds.add(sessionId);
    return NativeSuccess(
      NativePlaybackSnapshot(
        sessionId: sessionId,
        playing: true,
        playWhenReady: true,
        processingState: 'ready',
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        volume: 1,
        boostGain: 1,
        channelSwapEnabled: false,
        transportCommandId: transportCommandId,
      ),
    );
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> setFadeMultiplier(
    String sessionId,
    double multiplier,
  ) async {
    fadeMultipliers.add((sessionId, multiplier));
    return const NativeSuccess<NativePlaybackSnapshot>();
  }

  @override
  Future<NativeResult<NativePlaybackSnapshot>> pause(
    String sessionId, {
    int transportCommandId = 0,
  }) async {
    pausedSessionIds.add(sessionId);
    if (failPause) {
      return const NativeFailure<NativePlaybackSnapshot>('pause failed');
    }
    return const NativeSuccess<NativePlaybackSnapshot>();
  }

  @override
  Future<void> dispose() async {}
}

LibraryFacade _createLibraryFacade() {
  return LibraryFacade.create(databaseRepository: TestPersistenceRepository());
}
