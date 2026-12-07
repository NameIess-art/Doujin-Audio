import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:doujin_audio/core/platform/update_platform_service.dart';
import 'package:doujin_audio/core/platform/app_lifecycle_platform_service.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/platform/subtitle_overlay_platform_service.dart';
import 'package:doujin_audio/core/platform/windows_desktop_service.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/platform/windows_media_tools.dart';
import 'package:doujin_audio/features/player/application/windows_playback_bridge.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';

import 'windows_video_playback_test.dart';
import 'windows_end_session_test.dart';
import 'windows_chapter_playback_test.dart';

class _RecordingNativePlayer extends NativePlayer {
  _RecordingNativePlayer() : super(configuration: const PlayerConfiguration());

  final queueLoadCommands = <String>[];

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) {
    final name = command.first;
    if (name == 'loadfile' || name == 'loadlist') queueLoadCommands.add(name);
    return super.command(command, waitForInitialization: waitForInitialization);
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows caption command maximizes and restores the window', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
    final desktop = WindowsDesktopService.instance;
    await desktop.attach((_) async {});
    await tester.pumpAndSettle();
    final initial = desktop.maximized.value;

    Future<void> toggleMaximized() async {
      final changed = Completer<void>();
      final before = desktop.maximized.value;
      void onChange() {
        if (desktop.maximized.value != before && !changed.isCompleted) {
          changed.complete();
        }
      }

      desktop.maximized.addListener(onChange);
      try {
        await desktop.runWindowCommand(WindowsWindowCommand.toggleMaximized);
        await changed.future.timeout(const Duration(seconds: 5));
      } finally {
        desktop.maximized.removeListener(onChange);
      }
    }

    try {
      await toggleMaximized();
      expect(desktop.maximized.value, !initial);
    } finally {
      if (desktop.maximized.value != initial) await toggleMaximized();
    }
    expect(desktop.maximized.value, initial);
  });

  testWidgets(
    'Windows native channels and real multi-session playback',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.runAsync(() async {
        final version = await UpdatePlatformService().getAppVersion();
        expect(version.isOk, true, reason: version.errorOrNull);
        expect(version.valueOrNull!.platform, 'windows');
        expect(version.valueOrNull!.versionName, isNot(contains('+')));
        final storage = await FileCachePlatformGateway.instance
            .readStorageUsage();
        expect(storage, isNotNull);
        const network = MethodChannel('doujin_audio/network');
        for (final url in [null, '', 'file:///C:/audio.wav', 'https:///']) {
          final invalid = await network.invokeMapMethod<String, Object?>(
            'resolveSystemProxy',
            {'url': url},
          );
          expect(invalid?['ok'], isFalse);
          expect(invalid?['errorCode'], 'invalid_argument');
        }
        final systemProxies = await Future.wait(
          List.generate(
            12,
            (index) => network.invokeMapMethod<String, Object?>(
              'resolveSystemProxy',
              {'url': 'https://example.com/proxy-check/$index'},
            ),
          ),
        );
        for (final proxy in systemProxies) {
          expect(proxy?['ok'], isTrue);
          expect(proxy?['value'], isA<String>());
        }
        sqfliteFfiInit();
        final database = await databaseFactoryFfi.openDatabase(
          inMemoryDatabasePath,
        );
        try {
          await database.execute('CREATE TABLE smoke (name TEXT NOT NULL)');
          await database.insert('smoke', {'name': '音声 Windows'});
          expect((await database.query('smoke')).single['name'], '音声 Windows');
        } finally {
          await database.close();
        }
        final overlay = SubtitleOverlayPlatformService();
        expect(await overlay.canDrawOverlays(), true);
        await overlay.updateStyle({
          'fontSize': 24.0,
          'textColor': '#ffffff',
          'backgroundOpacity': 0.0,
        });
        await overlay.updateSubtitle('Windows subtitle smoke test');
        expect(await overlay.startOverlay(), isTrue);
        await overlay.updateSubtitle(
          List.filled(30, '多行字幕 Windows wrapping').join(' '),
        );
        await overlay.updateStyle({'fontSize': 36.0, 'borderDepth': 0.5});
        const overlayChannel = MethodChannel('doujin_audio/subtitle_overlay');
        for (final key in ['fontSize', 'borderDepth', 'backgroundOpacity']) {
          for (final value in [double.nan, double.infinity]) {
            await expectLater(
              overlayChannel.invokeMethod<Object?>('updateStyle', {key: value}),
              throwsA(
                isA<PlatformException>().having(
                  (error) => error.code,
                  'code',
                  'invalid_argument',
                ),
              ),
            );
          }
        }
        await overlay.updateSubtitle('Short subtitle');
        await overlay.stopOverlay();
        await WindowsDesktopService.instance.setFullscreen(true);
        await WindowsDesktopService.instance.setFullscreen(false);
        expect(
          await AppLifecyclePlatformService().syncAppTheme(
            preset: 'rose',
            themeMode: 'system',
          ),
          isTrue,
        );
        expect(
          await AppLifecyclePlatformService().syncTrayMenu(
            open: '開く',
            toggle: '再生 / 一時停止',
            previous: '前の曲',
            next: '次の曲',
            exit: '終了',
          ),
          isTrue,
        );
        const desktop = MethodChannel('doujin_audio/windows_desktop');
        final hotkeys = await desktop.invokeMapMethod<String, bool>(
          'getHotkeyStatus',
        );
        expect(
          hotkeys?.keys,
          unorderedEquals(['toggle', 'previous', 'next', 'showWindow']),
        );
        expect(hotkeys?.values, everyElement(isA<bool>()));
        final resumed = Completer<void>();
        await WindowsDesktopService.instance.attach((action) async {
          if (action == 'resume' && !resumed.isCompleted) resumed.complete();
        });
        final secondInstance = await Process.run(Platform.resolvedExecutable, [
          '--background',
        ]);
        expect(secondInstance.exitCode, 0);
        await resumed.future.timeout(const Duration(seconds: 5));
        const power = MethodChannel('doujin_audio/power');
        final timer = <String, Object?>{
          'timerMode': 0,
          'timerDurationMs': 3600000,
          'timerWaitingForPlayback': false,
          'timerEndsAtWallClockMs': DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
          'autoResumeEnabled': false,
          'autoResumeHour': 0,
          'autoResumeMinute': 0,
          'autoResumeAtMs': null,
          'pausedSessionIds': <String>[],
          'generation': 1,
        };
        try {
          final result = await power.invokeMapMethod<String, Object?>(
            'syncPlaybackTimerAlarms',
            timer,
          );
          expect(result?['ok'], true);
          const taskPrefix = kDebugMode
              ? 'DoujinAudio-Timer-Debug-'
              : 'DoujinAudio-Timer-';
          final scheduled = await Process.run('powershell.exe', [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value; '
                "\$task = Get-ScheduledTask -TaskPath '\\' -TaskName ('$taskPrefix' + \$sid) -ErrorAction Stop; "
                r'[pscustomobject]@{ triggers = @($task.Triggers | ForEach-Object { $_.CimClass.CimClassName }); '
                r'startWhenAvailable = $task.Settings.StartWhenAvailable; wakeToRun = $task.Settings.WakeToRun } '
                r'| ConvertTo-Json -Compress',
          ]);
          expect(scheduled.exitCode, 0, reason: scheduled.stderr.toString());
          final schedule =
              jsonDecode(scheduled.stdout as String) as Map<String, dynamic>;
          expect(schedule['triggers'], ['MSFT_TaskTimeTrigger']);
          expect(schedule['startWhenAvailable'], isFalse);
          expect(schedule['wakeToRun'], isTrue);
          final invalidTimers = <Map<String, Object?>>[
            for (final key in [
              'timerEndsAtWallClockMs',
              'autoResumeAtMs',
              'timerMode',
              'timerDurationMs',
              'pausedSessionIds',
            ])
              {...timer}..remove(key),
            {...timer, 'timerEndsAtWallClockMs': -1},
            {...timer, 'timerEndsAtWallClockMs': 9223372036854775807},
            {...timer, 'autoResumeAtMs': -1},
            {...timer, 'timerMode': 2},
            {...timer, 'timerDurationMs': 0},
            {...timer, 'generation': -1},
            {...timer, 'generation': 2147483648},
            {...timer, 'autoResumeHour': 24},
            {...timer, 'autoResumeMinute': 60},
            {
              ...timer,
              'pausedSessionIds': ['duplicate', ' duplicate '],
            },
          ];
          for (final payload in invalidTimers) {
            await expectLater(
              power.invokeMethod<Object?>('syncPlaybackTimerAlarms', payload),
              throwsA(
                isA<PlatformException>().having(
                  (error) => error.code,
                  'code',
                  'invalid_argument',
                ),
              ),
            );
          }
        } finally {
          timer['timerMode'] = null;
          timer['timerEndsAtWallClockMs'] = null;
          final result = await power.invokeMapMethod<String, Object?>(
            'syncPlaybackTimerAlarms',
            timer,
          );
          expect(result?['ok'], true);
        }
        // Wrong field types use the same error code as missing fields.
        await expectLater(
          power.invokeMethod<Object?>('syncPlaybackTimerAlarms', {
            ...timer,
            'timerEndsAtWallClockMs': 'invalid',
          }),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'invalid_argument',
            ),
          ),
        );
        MediaKit.ensureInitialized();
        final directory = await Directory.systemTemp.createTemp(
          'doujin_windows_playback_',
        );
        const fileCache = MethodChannel('doujin_audio/file_cache');
        final invalidFolderPath = throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'invalid_argument',
          ),
        );
        for (final path in [
          null,
          '',
          'relative.wav',
          '${directory.path}\u0000',
        ]) {
          await expectLater(
            fileCache.invokeMethod<Object?>('openContainingFolder', {
              'path': ?path,
            }),
            invalidFolderPath,
          );
        }
        // Missing absolute targets are rejected by the filesystem worker. Each
        // concurrent request must reply exactly once and preserve its error code.
        await Future.wait([
          for (var index = 0; index < 8; index++)
            expectLater(
              fileCache.invokeMethod<Object?>('openContainingFolder', {
                'path': '${directory.path}/missing-$index.wav',
              }),
              invalidFolderPath,
            ),
          desktop.invokeMapMethod<String, bool>('getHotkeyStatus').then((
            value,
          ) {
            expect(value?.keys, contains('toggle'));
          }),
        ]).timeout(const Duration(seconds: 5));
        final track = File('${directory.path}/音声 test.wav');
        const rate = 48000, seconds = 10;
        final bytes = ByteData(44 + rate * seconds * 2);
        void text(int offset, String value) {
          for (var i = 0; i < value.length; i++) {
            bytes.setUint8(offset + i, value.codeUnitAt(i));
          }
        }

        text(0, 'RIFF');
        bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
        text(8, 'WAVEfmt ');
        bytes.setUint32(16, 16, Endian.little);
        bytes.setUint16(20, 1, Endian.little);
        bytes.setUint16(22, 1, Endian.little);
        bytes.setUint32(24, rate, Endian.little);
        bytes.setUint32(28, rate * 2, Endian.little);
        bytes.setUint16(32, 2, Endian.little);
        bytes.setUint16(34, 16, Endian.little);
        text(36, 'data');
        bytes.setUint32(40, rate * seconds * 2, Endian.little);
        for (var sample = 0; sample < rate * seconds; sample++) {
          bytes.setInt16(
            44 + sample * 2,
            sample < rate * 3
                ? 0
                : (math.sin(sample * 2 * math.pi * 440 / rate) * 1000).round(),
            Endian.little,
          );
        }
        await track.writeAsBytes(bytes.buffer.asUint8List());
        final video = File('${directory.path}/视频 test.mp4');
        final conversion = await WindowsMediaTools.instance.start('ffmpeg', [
          '-nostdin',
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=black:s=320x180:r=24',
          '-i',
          track.path,
          '-t',
          '2',
          '-c:v',
          'mpeg4',
          '-c:a',
          'aac',
          video.path,
        ]);
        final conversionOutput = Future.wait([
          conversion.stdout.drain<void>(),
          conversion.stderr.drain<void>(),
        ]);
        expect(await conversion.exitCode, 0);
        await conversionOutput;
        final frame = await WindowsMediaTools.instance.extractImage(
          video.path,
          videoFrame: true,
        );
        expect(frame, isNotNull);
        expect(await File(frame!).length(), greaterThan(0));
        await File(frame).delete();
        expect(
          await WindowsMediaTools.instance.readDuration(track.path),
          const Duration(seconds: 10),
        );
        final players = <Player>[];
        final bridge = WindowsPlaybackBridge(
          idleReleaseDelay: Duration.zero,
          createPlayer: () {
            final native = _RecordingNativePlayer();
            final player = Player(platformPlayer: native);
            players.add(player);
            unawaited(native.setProperty('mute', 'yes'));
            if (const bool.fromEnvironment('WINDOWS_TEST_NULL_AUDIO')) {
              unawaited(native.setProperty('ao', 'null'));
            }
            return player;
          },
        )..startListening();
        var idleStructureEvents = 0, idleProgressEvents = 0;
        final structureSub = bridge.snapshots.listen((snapshot) {
          if (snapshot.sessionId.startsWith('idle-')) idleStructureEvents++;
        });
        final progressSub = bridge.progressUpdates.listen((progress) {
          if (progress.sessionId.startsWith('idle-')) idleProgressEvents++;
        });
        try {
          for (var i = 0; i < 50; i++) {
            final result = await bridge.prepareSession(
              sessionId: 'idle-$i',
              uri: track.uri,
              title: 'Idle $i',
              startPosition: const Duration(seconds: 2),
            );
            expect(result.isOk, true, reason: result.errorOrNull);
          }
          await Future<void>.delayed(Duration.zero);
          final registeredEvents = idleStructureEvents;
          final observation = Stopwatch()..start();
          while (observation.elapsed < const Duration(seconds: 60)) {
            await Future<void>.delayed(const Duration(seconds: 1));
            expect(players, isEmpty);
            expect(idleStructureEvents, registeredEvents);
            expect(idleProgressEvents, 0);
          }
          expect(players, isEmpty);
          expect(idleStructureEvents, registeredEvents);
          expect(idleProgressEvents, 0);
          final idleReport = <String, Object>{
            'sessionCount': 50,
            'observationMs': observation.elapsedMilliseconds,
            'playersCreated': players.length,
            'structuralEvents': idleStructureEvents - registeredEvents,
            'progressEvents': idleProgressEvents,
          };
          binding.reportData = {'windowsIdlePlayback': idleReport};
          debugPrint('WINDOWS_IDLE_PLAYBACK ${jsonEncode(idleReport)}');
          for (final id in ['one', 'two']) {
            final result = await bridge.prepareSession(
              sessionId: id,
              uri: track.uri,
              path: track.path,
              title: id,
              volume: id == 'one' ? 2.7 : 0,
              autoPlay: true,
              startPosition: const Duration(seconds: 1),
              audioEffects: NativeAudioEffects(
                channelSwapEnabled: true,
                state: AudioEffectsState(
                  eqEnabled: true,
                  eqBandLevels: {1000: 3},
                  noiseReductionEnabled: true,
                  volumeNormalizationEnabled: true,
                  skipSilenceEnabled: true,
                  panning: 0.3,
                ),
              ),
            );
            expect(result.isOk, true, reason: result.errorOrNull);
          }
          final deadline = DateTime.now().add(const Duration(seconds: 20));
          var playing = false;
          while (DateTime.now().isBefore(deadline)) {
            final state = (await bridge.snapshot()).valueOrNull!;
            if (state.sessions
                .where((s) => s.sessionId == 'one' || s.sessionId == 'two')
                .every(
                  (s) => s.playing && s.position > const Duration(seconds: 3),
                )) {
              playing = true;
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          final state = (await bridge.snapshot()).valueOrNull!;
          expect(
            playing,
            true,
            reason: state.sessions
                .map((s) => '${s.processingState}: ${s.error} @ ${s.position}')
                .join(', '),
          );
          final player = bridge.playerForSession('one');
          final nativePlayer = player!.platform! as _RecordingNativePlayer;
          expect(
            double.parse(await nativePlayer.getProperty('volume-max')),
            300,
          );
          expect(
            await nativePlayer.getProperty('audio-pitch-correction'),
            'yes',
          );
          final runtimeEffects = NativeAudioEffects(
            channelSwapEnabled: true,
            state: AudioEffectsState(eqEnabled: true, eqBandLevels: {1000: -3}),
          );
          expect(
            (await bridge.setAudioEffects('one', runtimeEffects)).isOk,
            true,
          );
          expect(await nativePlayer.getProperty('af'), contains('equalizer'));
          expect(
            double.parse(await nativePlayer.getProperty('volume-max')),
            300,
          );
          expect(
            await nativePlayer.getProperty('audio-pitch-correction'),
            'yes',
          );
          expect(
            double.parse(await nativePlayer.getProperty('volume')),
            closeTo(270, 0.01),
          );
          final queue = [
            for (var i = 0; i < 1000; i++)
              <String, Object?>{
                'uri': track.uri.toString(),
                'path': i == 0 ? track.path : '${track.path}#$i',
                'title': 'Queue $i',
              },
          ];
          final editing = bridge.updateQueue(
            'one',
            queue: queue,
            queueStartIndex: 0,
            queueRevision: 1,
            repeatOne: true,
          );
          final pauseStarted = Stopwatch()..start();
          final pausedOther = await bridge
              .pause('two')
              .timeout(const Duration(seconds: 2));
          expect(pausedOther.isOk, true, reason: pausedOther.errorOrNull);
          expect(pauseStarted.elapsed, lessThan(const Duration(seconds: 2)));
          expect(bridge.playerForSession('two'), isNull);
          expect((await editing).isOk, true);
          expect(bridge.playerForSession('one'), same(player));
          expect(players, hasLength(2));
          final entryBefore = await nativePlayer.getProperty('playlist/0/id');
          final positionBefore = player.state.position;
          final moved = await bridge.updateQueue(
            'one',
            queue: [...queue.skip(1), queue.first],
            queueStartIndex: 999,
            queueRevision: 2,
            repeatOne: true,
          );
          expect(moved.isOk, true, reason: moved.errorOrNull);
          expect(bridge.playerForSession('one'), same(player));
          expect(players, hasLength(2));
          expect(
            await nativePlayer.getProperty('playlist/999/id'),
            entryBefore,
          );
          expect(await nativePlayer.getProperty('playlist-pos'), '999');
          expect(
            player.state.position.inMilliseconds,
            inInclusiveRange(
              positionBefore.inMilliseconds - 100,
              positionBefore.inMilliseconds + 2000,
            ),
          );
          expect(idleStructureEvents, registeredEvents);
          expect(idleProgressEvents, 0);
          final limited = await bridge.setStopAfterCurrentTrack('one', true);
          expect(limited.isOk, isTrue, reason: limited.errorOrNull);
          expect(await nativePlayer.getProperty('playlist-count'), '1');
          nativePlayer.queueLoadCommands.clear();
          final restoreWatch = Stopwatch()..start();
          final restored = await bridge.setStopAfterCurrentTrack('one', false);
          restoreWatch.stop();
          debugPrint(
            'Windows 1000-entry queue restore: ${restoreWatch.elapsedMilliseconds} ms',
          );
          expect(restored.isOk, isTrue, reason: restored.errorOrNull);
          expect(nativePlayer.queueLoadCommands, ['loadlist']);
          expect(bridge.playerForSession('one'), same(player));
          expect(await nativePlayer.getProperty('playlist-count'), '1000');
          expect(
            await nativePlayer.getProperty('playlist/999/id'),
            entryBefore,
          );
          expect(await nativePlayer.getProperty('playlist-pos'), '999');
          await bridge.setRepeatOne(
            'one',
            true,
            queue: [
              {
                'uri': track.uri.toString(),
                'path': track.path,
                'title': 'same',
              },
            ],
          );
          expect(bridge.playerForSession('one'), same(player));
          await bridge.pause('one');
          expect(
            (await bridge.snapshot()).valueOrNull!.sessions
                .singleWhere((s) => s.sessionId == 'one')
                .playing,
            false,
          );
          expect(bridge.playerForSession('one'), isNull);
          expect(bridge.playerForSession('two'), isNull);
          const resumePosition = Duration(seconds: 4);
          expect((await bridge.seek('one', resumePosition)).isOk, true);
          final resumeSamples = <({Duration position, Duration? duration})>[];
          final resumeProgressSub = bridge.progressUpdates
              .where((sample) => sample.sessionId == 'one')
              .listen((sample) {
                resumeSamples.add((
                  position: sample.position,
                  duration: sample.duration,
                ));
              });
          try {
            final resumed = await bridge.play('one');
            expect(resumed.isOk, true, reason: resumed.errorOrNull);
            expect(resumed.valueOrNull!.position, resumePosition);
            expect(resumed.valueOrNull!.duration, const Duration(seconds: 10));
            await bridge.progressUpdates
                .firstWhere(
                  (sample) =>
                      sample.sessionId == 'one' &&
                      sample.position > resumePosition,
                )
                .timeout(const Duration(seconds: 5));
            expect(resumeSamples, isNotEmpty);
            for (final sample in resumeSamples) {
              expect(sample.position, greaterThanOrEqualTo(resumePosition));
              expect(sample.duration, const Duration(seconds: 10));
            }
          } finally {
            await resumeProgressSub.cancel();
          }
          expect(bridge.playerForSession('one'), isNot(same(player)));
          expect(players, hasLength(3));
          await bridge.pause('one');
          expect(bridge.playerForSession('one'), isNull);

          for (final mode in [
            'repeatOne',
            'repeatAll',
            'shuffle',
            'sequential',
            'oneShot',
          ]) {
            final queue = [
              for (var index = 0; index < (mode == 'oneShot' ? 1 : 3); index++)
                <String, Object?>{
                  'uri': track.uri.toString(),
                  'path': '${track.path}#$index',
                  'title': '$mode $index',
                },
            ];
            final index = queue.length == 1 ? 0 : 1;
            final prepared = await bridge.prepareSession(
              sessionId: mode,
              uri: track.uri,
              title: mode,
              queue: queue,
              queueStartIndex: index,
              repeatOne: mode == 'repeatOne',
              repeatAll: mode == 'repeatAll' || mode == 'shuffle',
              shuffle: mode == 'shuffle',
              autoPlay: true,
              startPosition: const Duration(seconds: 2),
            );
            expect(prepared.isOk, true, reason: prepared.errorOrNull);
            final decoder = bridge.playerForSession(mode)!;
            final readyUntil = DateTime.now().add(const Duration(seconds: 15));
            while ((!decoder.state.playing ||
                    decoder.state.position < const Duration(seconds: 1)) &&
                DateTime.now().isBefore(readyUntil)) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            expect(decoder.state.playing, true, reason: mode);
            final position = decoder.state.position;
            expect(
              (await bridge.setStopAfterCurrentTrack(mode, true)).isOk,
              true,
            );
            expect(decoder.state.playlist.medias, hasLength(1), reason: mode);
            expect(
              (await bridge.setStopAfterCurrentTrack(mode, false)).isOk,
              true,
            );
            expect(bridge.playerForSession(mode), same(decoder), reason: mode);
            expect(
              decoder.state.playlist.medias,
              hasLength(queue.length),
              reason: mode,
            );
            expect(
              decoder.state.position.inMilliseconds,
              inInclusiveRange(
                position.inMilliseconds - 100,
                position.inMilliseconds + 2000,
              ),
              reason: 'Cancellation must retain decoder position for $mode',
            );
            final restored = (await bridge.snapshot()).valueOrNull!.sessions
                .singleWhere((session) => session.sessionId == mode);
            expect(restored.queueIndex, index, reason: mode);
            expect(
              restored.retainedUris,
              hasLength(queue.length),
              reason: mode,
            );
            expect(
              (await bridge.setStopAfterCurrentTrack(mode, true)).isOk,
              true,
            );
            expect(
              (await bridge.seek(mode, const Duration(seconds: 9))).isOk,
              true,
            );
            final stoppedUntil = DateTime.now().add(
              const Duration(seconds: 15),
            );
            while (bridge.playerForSession(mode) != null &&
                DateTime.now().isBefore(stoppedUntil)) {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            final stopped = (await bridge.snapshot()).valueOrNull!.sessions
                .singleWhere((session) => session.sessionId == mode);
            expect(stopped.playWhenReady, false, reason: mode);
            expect(stopped.processingState, 'completed', reason: mode);
            expect(stopped.queueIndex, index, reason: mode);
            expect(stopped.retainedUris, hasLength(queue.length), reason: mode);
            expect(bridge.playerForSession(mode), isNull, reason: mode);
            await bridge.removeSession(mode);
          }
        } finally {
          await structureSub.cancel();
          await progressSub.cancel();
          await bridge.dispose();
          await directory.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Windows front-back rendering follows the decoder layout and resets',
    (tester) async {
      await tester.runAsync(() async {
        MediaKit.ensureInitialized();
        final directory = await Directory.systemTemp.createTemp('sound-field-');
        final bridge = WindowsPlaybackBridge(
          idleReleaseDelay: Duration.zero,
          createPlayer: () {
            final player = Player();
            final native = player.platform! as NativePlayer;
            unawaited(native.setProperty('ao', 'null'));
            return player;
          },
        );

        NativeAudioEffects effects(double frontBack) => NativeAudioEffects(
          state: AudioEffectsState(frontBack: frontBack),
          channelSwapEnabled: false,
        );

        try {
          final queue = <Map<String, Object?>>[];
          for (final channels in [2, 1]) {
            final output = File('${directory.path}/$channels.wav');
            final process = await WindowsMediaTools.instance.start('ffmpeg', [
              '-nostdin',
              '-v',
              'error',
              '-f',
              'lavfi',
              '-i',
              'sine=frequency=440:sample_rate=44100:duration=15',
              '-ac',
              '$channels',
              output.path,
            ]);
            final drained = Future.wait([
              process.stdout.drain<void>(),
              process.stderr.drain<void>(),
            ]);
            expect(await process.exitCode, 0);
            await drained;
            queue.add({
              'uri': '${output.uri}',
              'path': output.path,
              'title': '$channels',
            });
          }

          const id = 'sound-field';
          final prepared = await bridge.prepareSession(
            sessionId: id,
            uri: Uri.parse(queue.first['uri'] as String),
            title: 'Stereo',
            autoPlay: true,
            queue: queue,
            audioEffects: effects(0.6),
          );
          expect(prepared.isOk, true, reason: prepared.errorOrNull);
          expect(prepared.valueOrNull!.audioEffects.frontBack, 0.6);
          final player = bridge.playerForSession(id)!;
          final native = player.platform! as NativePlayer;

          Future<void> expectFilter(String channels, Matcher matcher) async {
            final deadline = DateTime.now().add(const Duration(seconds: 5));
            var filter = '';
            var count = '';
            while (DateTime.now().isBefore(deadline)) {
              filter = await native.getProperty('af');
              count = await native.getProperty('audio-params/channel-count');
              if (count == channels && matcher.matches(filter, {})) return;
              await Future<void>.delayed(const Duration(milliseconds: 25));
            }
            expect(count, channels);
            expect(filter, matcher);
          }

          await expectFilter('2', contains('spatial_front.wav'));
          final adjusted = await bridge.setAudioEffects(id, effects(-0.5));
          expect(adjusted.isOk, true, reason: adjusted.errorOrNull);
          expect(adjusted.valueOrNull!.audioEffects.frontBack, -0.5);
          await expectFilter('2', contains('spatial_back.wav'));

          await player.jump(1);
          await expectFilter('1', isNot(contains('spatial_back.wav')));
          await player.jump(0);
          await expectFilter('2', contains('spatial_back.wav'));

          final reset = await bridge.setAudioEffects(id, effects(0));
          expect(reset.isOk, true, reason: reset.errorOrNull);
          expect(reset.valueOrNull!.audioEffects.frontBack, 0);
          await expectFilter('2', isNot(contains('spatial_back.wav')));
        } finally {
          await bridge.dispose();
          await directory.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Windows keeps media request headers and query parameters after queue edits',
    (tester) async {
      await tester.runAsync(() async {
        MediaKit.ensureInitialized();
        final bridge = WindowsPlaybackBridge(
          createPlayer: () {
            final player = Player();
            unawaited(
              (player.platform! as NativePlayer).setProperty('ao', 'null'),
            );
            return player;
          },
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final requests = <String, Completer<(Uri, String?)>>{
          '/first.wav': Completer(),
          '/second.wav': Completer(),
        };
        final directory = await Directory.systemTemp.createTemp(
          'doujin_native_http_',
        );
        try {
          final audio = File('${directory.path}/fixture.wav');
          final ffmpeg = await WindowsMediaTools.instance.start('ffmpeg', [
            '-nostdin',
            '-v',
            'error',
            '-f',
            'lavfi',
            '-i',
            'sine=frequency=440:sample_rate=8000:duration=20',
            audio.path,
          ]);
          final drained = Future.wait([
            ffmpeg.stdout.drain<void>(),
            ffmpeg.stderr.drain<void>(),
          ]);
          expect(await ffmpeg.exitCode, 0);
          await drained;
          final payload = await audio.readAsBytes();
          server.listen((request) async {
            final received = requests[request.uri.path];
            if (received != null && !received.isCompleted) {
              received.complete((
                request.uri,
                request.headers.value('x-media-fixture'),
              ));
            }
            request.response.headers.contentType = ContentType('audio', 'wav');
            request.response.contentLength = payload.length;
            request.response.add(payload);
            await request.response.close();
          });

          Uri source(String name) => Uri(
            scheme: 'http',
            host: server.address.address,
            port: server.port,
            path: '/$name.wav',
            queryParameters: {'version': '$name+fixture'},
          );
          Map<String, Object?> item(String name) => {
            'uri': source(name).toString(),
            'title': name,
            'httpHeaders': {'X-Media-Fixture': name},
          };
          Future<void> expectRequest(String name) async {
            final (uri, header) = await requests['/$name.wav']!.future.timeout(
              const Duration(seconds: 5),
            );
            expect(uri.queryParameters, {'version': '$name+fixture'});
            expect(uri.hasFragment, isFalse);
            expect(header, name);
          }

          const session = 'native-http';
          final prepared = await bridge.prepareSession(
            sessionId: session,
            uri: source('first'),
            title: 'first',
            queue: [item('first')],
            autoPlay: true,
          );
          expect(prepared.isOk, isTrue, reason: prepared.errorOrNull);
          await expectRequest('first');

          final edited = await bridge.updateQueue(
            session,
            queue: [item('first'), item('second')],
            queueRevision: 1,
          );
          expect(edited.isOk, isTrue, reason: edited.errorOrNull);
          final player = bridge.playerForSession(session)!;
          await player.jump(1);
          await expectRequest('second');
        } finally {
          await bridge.dispose();
          await server.close(force: true);
          await directory.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );
  registerWindowsVideoPlaybackTest();
  registerWindowsEndSessionTest();
  registerWindowsChapterPlaybackTest();
}
