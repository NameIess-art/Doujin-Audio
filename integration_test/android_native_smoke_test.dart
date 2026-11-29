import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/app_lifecycle_platform_service.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_startup_test_helper.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android native playback isolates concurrent sessions and idles when paused',
    (tester) async {
      await startAppForTest(tester, app.main);
      await enterMainScreen(tester);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(MainScreen)),
        listen: false,
      );
      final version = await container
          .read(appUpdateServiceProvider)
          .currentAppVersion();
      expect(
        version.versionName,
        matches(RegExp(r'^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$')),
      );
      expect(version.buildNumber, greaterThan(0));
      expect(const <String>{
        'arm64',
        'armv7',
        'x64',
        'universal',
      }, contains(version.androidAssetVariant));

      final preferences = await SharedPreferences.getInstance();
      await preferences.reload();
      final savedPreset = preferences.getString('appThemeColor');
      final savedMode = preferences.getString('themeMode');
      final lifecycle = AppLifecyclePlatformService();
      try {
        expect(
          await lifecycle.syncAppTheme(
            preset: savedPreset == 'mint' ? 'rose' : 'mint',
            themeMode: savedMode == 'dark' ? 'light' : 'dark',
          ),
          isTrue,
        );
        await preferences.reload();
        expect(preferences.getString('appThemeColor'), savedPreset);
        expect(preferences.getString('themeMode'), savedMode);
      } finally {
        expect(
          await lifecycle.syncAppTheme(
            preset: savedPreset ?? 'rose',
            themeMode: savedMode ?? 'system',
          ),
          isTrue,
        );
      }

      final playback = container.read(playbackFacadeProvider);
      final wav = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'doujin_audio_native_smoke_${DateTime.now().microsecondsSinceEpoch}.wav',
      );
      final secondWav = File('${wav.path}.second.wav');
      await wav.writeAsBytes(
        _pcmWav(seconds: 60, channelCount: 2),
        flush: true,
      );
      await secondWav.writeAsBytes(
        _pcmWav(seconds: 60, sampleRate: 48000),
        flush: true,
      );

      try {
        await playback.launchQueue(
          <MusicTrack>[await _trackForWav(wav, 'Native smoke WAV')],
          autoPlay: true,
          loopMode: SessionLoopMode.folderSequential,
        );

        await _waitFor(
          tester,
          () =>
              playback.state.activeSessions.length == 1 &&
              playback.state.activeSessions.single.effectivePlaying,
          'native playback did not start',
        );
        final sessionId = playback.state.activeSessions.single.id;
        await _waitFor(
          tester,
          () async =>
              (await _nativeSession(playback, sessionId)).position >
              const Duration(milliseconds: 300),
          'native playback did not advance',
        );

        await playback.setSessionSoundField(
          sessionId,
          panning: 0.25,
          frontBack: 0.75,
        );
        final spatialSession = await _nativeSession(playback, sessionId);
        expect(spatialSession.audioEffects.panning, 0.25);
        expect(spatialSession.audioEffects.frontBack, 0.75);
        await _waitFor(
          tester,
          () async =>
              (await _nativeSession(playback, sessionId)).position >
              spatialSession.position + const Duration(milliseconds: 300),
          'native playback did not continue after enabling front-back rendering',
        );

        await playback.toggleSessionPlayPause(sessionId);
        await _waitFor(
          tester,
          () => playback.state.activeSessions
              .where((s) => s.id == sessionId)
              .every((s) => !s.effectivePlaying),
          'native playback did not pause',
        );
        // Pausing the focused audio session while the UI is attached retains
        // the native player warm during the idle grace window for fast seek
        // and resume.
        var retainedSession = _retainedSession(playback, sessionId);
        expect(retainedSession.playbackRequested, isFalse);
        expect(retainedSession.loadedPath, wav.path);
        expect(retainedSession.audioEffects.frontBack, 0.75);
        final pausedNativeSession = await _nativeSession(playback, sessionId);
        expect(pausedNativeSession.playWhenReady, isFalse);
        expect(pausedNativeSession.audioEffects.frontBack, 0.75);

        const seekPosition = Duration(seconds: 2);
        await playback.seekSession(sessionId, seekPosition);
        retainedSession = _retainedSession(playback, sessionId);
        expect(
          retainedSession.position.inMilliseconds,
          inInclusiveRange(1500, 2500),
        );

        await tester.pump();
        expect(
          container.read(playlistHeaderUiProvider).canResumeLastPlayback,
          isTrue,
        );
        expect(await playback.resumeLastPlayback(), isTrue);
        await _waitFor(
          tester,
          () => playback.state.activeSessions
              .where((s) => s.id == sessionId)
              .any((s) => s.effectivePlaying),
          'native playback did not resume after seek',
        );
        expect(
          (await _nativeSession(playback, sessionId)).position.inMilliseconds,
          greaterThanOrEqualTo(1500),
        );
        expect(
          (await _nativeSession(playback, sessionId)).audioEffects.frontBack,
          0.75,
        );
        await _waitFor(
          tester,
          () async =>
              (await _nativeSession(playback, sessionId)).position >
              const Duration(milliseconds: 2300),
          'native playback position did not advance after seek',
        );

        await playback.setSessionSoundField(
          sessionId,
          panning: 0,
          frontBack: -0.5,
        );
        expect(
          (await _nativeSession(playback, sessionId)).audioEffects.frontBack,
          -0.5,
        );
        await playback.setSessionSoundField(
          sessionId,
          panning: 0,
          frontBack: 0,
        );
        expect(
          (await _nativeSession(playback, sessionId)).audioEffects.frontBack,
          0.0,
        );

        final beforeBackground = await _nativeSession(playback, sessionId);
        _transitionToPaused(tester);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        var nativeSession = await _nativeSession(playback, sessionId);
        expect(nativeSession.playWhenReady, isTrue);
        expect(nativeSession.position, greaterThan(beforeBackground.position));

        _transitionToResumed(tester);
        await _waitFor(
          tester,
          () => playback.state.activeSessions
              .where((s) => s.id == sessionId)
              .any((s) => s.position > nativeSession.position),
          'playback did not reconcile after foreground resume',
        );

        await playback.launchQueue(
          <MusicTrack>[await _trackForWav(secondWav, 'Concurrent native WAV')],
          autoPlay: true,
          loopMode: SessionLoopMode.folderSequential,
        );
        await _waitFor(
          tester,
          () =>
              playback.activeSessions.length == 2 &&
              playback.activeSessions.every(
                (session) => session.effectivePlaying,
              ),
          'concurrent native sessions did not play together',
        );
        final secondSessionId = playback.activeSessions
            .singleWhere((session) => session.id != sessionId)
            .id;
        expect(await playback.setSessionVolume(sessionId, .25), isTrue);
        expect(await playback.setSessionVolume(secondSessionId, .65), isTrue);
        expect(
          (await _nativeSession(playback, sessionId)).volume,
          closeTo(.25, .001),
        );
        expect(
          (await _nativeSession(playback, secondSessionId)).volume,
          closeTo(.65, .001),
        );
        final beforeOtherPause = await _nativeSession(
          playback,
          secondSessionId,
        );
        await playback.toggleSessionPlayPause(sessionId);
        await _waitFor(
          tester,
          () => !_retainedSession(playback, sessionId).playbackRequested,
          'first session did not pause independently',
        );
        expect(_retainedSession(playback, sessionId).loadedPath, isNull);
        await playback.seekSession(sessionId, const Duration(seconds: 5));
        expect(
          _retainedSession(playback, sessionId).position.inMilliseconds,
          inInclusiveRange(4500, 5500),
        );
        await _waitFor(tester, () async {
          final second = await _nativeSession(playback, secondSessionId);
          return second.playWhenReady &&
              second.position >
                  beforeOtherPause.position + const Duration(milliseconds: 300);
        }, 'pausing and seeking one session disrupted the other');

        expect(await playback.pauseAllSessions(), isTrue);
        await _waitFor(tester, () {
          final first = _retainedSession(playback, sessionId);
          final second = _retainedSession(playback, secondSessionId);
          return !first.playbackRequested && !second.playbackRequested;
        }, 'all native sessions did not pause');
        await Future<void>.delayed(const Duration(milliseconds: 800));
        await tester.pump();
        final firstPaused = _retainedSession(playback, sessionId);
        final secondPaused = _retainedSession(playback, secondSessionId);
        expect(firstPaused.loadedPath, isNull);
        expect(secondPaused.loadedPath, isNull);
        expect(
          container.read(playlistHeaderUiProvider).canResumeLastPlayback,
          isTrue,
        );
        var progressEvents = 0;
        var stateEvents = 0;
        final progressSubscription = playback.nativeRepository.progressUpdates
            .listen((_) => progressEvents++);
        final stateSubscription = playback.nativeRepository.snapshots.listen(
          (_) => stateEvents++,
        );
        try {
          final idleObservation = Stopwatch()..start();
          while (idleObservation.elapsed < const Duration(seconds: 60)) {
            await Future<void>.delayed(const Duration(seconds: 1));
            await tester.pump();
          }
          expect(
            progressEvents,
            0,
            reason: 'paused retained sessions emitted periodic progress',
          );
          expect(
            stateEvents,
            0,
            reason: 'paused retained sessions emitted periodic state',
          );
          expect(
            _retainedSession(playback, sessionId).position,
            firstPaused.position,
          );
          expect(
            _retainedSession(playback, secondSessionId).position,
            secondPaused.position,
          );
          debugPrint(
            'ANDROID_NATIVE_IDLE_OBSERVATION '
            'durationMs=${idleObservation.elapsedMilliseconds} '
            'pausedSessions=2 progressEvents=$progressEvents '
            'stateEvents=$stateEvents',
          );
        } finally {
          await progressSubscription.cancel();
          await stateSubscription.cancel();
        }
        expect(await playback.resumeLastPlayback(), isTrue);
        await _waitFor(
          tester,
          () => _retainedSession(playback, secondSessionId).playbackRequested,
          'the last native pause batch did not resume',
        );
        expect(
          _retainedSession(playback, sessionId).playbackRequested,
          isFalse,
        );

        expect(await playback.clearAllSessions(), isTrue);
        final directTracks = [
          await _trackForWav(wav, 'Stereo WAV'),
          await _trackForWav(secondWav, 'Mono WAV at a different sample rate'),
        ];
        expect(
          await playback.playDirect(
            directTracks,
            loopMode: SessionLoopMode.crossOnce,
          ),
          isTrue,
        );
        final directId = playback.activeSessions.single.id;
        await _waitFor(tester, () async {
          final current = await _nativeSession(playback, directId);
          return current.playing && current.path == wav.path;
        }, 'stereo playback did not start through the direct entry');
        await playback.seekSession(
          directId,
          const Duration(milliseconds: 59_500),
        );
        await _waitFor(
          tester,
          () async {
            final current = await _nativeSession(playback, directId);
            return current.playing &&
                current.path == secondWav.path &&
                current.position > const Duration(milliseconds: 250);
          },
          'native playback did not advance across the audio format change',
        );

        await playback.seekSession(
          directId,
          const Duration(milliseconds: 59_500),
        );
        await _waitFor(
          tester,
          () =>
              _retainedSession(playback, directId).state.processing ==
              PlaybackProcessingStatus.completed,
          'the last track did not drain and finish',
        );
        expect(
          await playback.playDirect(
            directTracks,
            startIndex: 1,
            loopMode: SessionLoopMode.crossOnce,
          ),
          isTrue,
        );
        final replayId = playback.activeSessions.single.id;
        await _waitFor(tester, () async {
          final current = await _nativeSession(playback, replayId);
          return current.playing &&
              current.path == secondWav.path &&
              current.position > const Duration(milliseconds: 250) &&
              current.position < const Duration(seconds: 10);
        }, 'the completed track did not restart from the beginning');
      } finally {
        _transitionToResumed(tester);
        await playback.clearAllSessions();
        if (await wav.exists()) await wav.delete();
        if (await secondWav.exists()) await secondWav.delete();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    },
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

Future<MusicTrack> _trackForWav(File file, String title) async => MusicTrack(
  path: file.path,
  displayName: title,
  groupKey: file.path,
  groupTitle: 'Integration test',
  groupSubtitle: '',
  isSingle: true,
  fileSizeBytes: await file.length(),
  duration: const Duration(seconds: 60),
);

void _transitionToPaused(WidgetTester tester) {
  switch (tester.binding.lifecycleState) {
    case AppLifecycleState.resumed:
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    case AppLifecycleState.inactive:
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    case AppLifecycleState.paused:
    case AppLifecycleState.hidden:
      return;
    case AppLifecycleState.detached:
    case null:
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }
}

void _transitionToResumed(WidgetTester tester) {
  switch (tester.binding.lifecycleState) {
    case AppLifecycleState.paused:
    case AppLifecycleState.hidden:
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    case AppLifecycleState.inactive:
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    case AppLifecycleState.resumed:
      return;
    case AppLifecycleState.detached:
    case null:
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  FutureOr<bool> Function() condition,
  String failureMessage,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (!await condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (!await condition()) throw TestFailure(failureMessage);
}

PlaybackSessionSnapshot _retainedSession(
  PlaybackFacade playback,
  String sessionId,
) => playback.state.activeSessions.singleWhere(
  (session) => session.id == sessionId,
);

Future<NativePlaybackSnapshot> _nativeSession(
  PlaybackFacade playback,
  String sessionId,
) async {
  final result = await playback.nativeRepository.snapshot();
  expect(
    result.isOk,
    isTrue,
    reason: '${result.errorCodeOrNull}: ${result.errorOrNull}',
  );
  return result.valueOrNull!.sessions.singleWhere(
    (session) => session.sessionId == sessionId,
  );
}

Uint8List _pcmWav({
  required int seconds,
  int channelCount = 1,
  int sampleRate = 44100,
}) {
  const bitsPerSample = 16;
  const bytesPerSample = bitsPerSample ~/ 8;
  final dataLength = seconds * sampleRate * channelCount * bytesPerSample;
  final bytes = Uint8List(44 + dataLength);
  final data = ByteData.view(bytes.buffer);

  bytes.setAll(0, 'RIFF'.codeUnits);
  data.setUint32(4, 36 + dataLength, Endian.little);
  bytes.setAll(8, 'WAVE'.codeUnits);
  bytes.setAll(12, 'fmt '.codeUnits);
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, channelCount, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * channelCount * bytesPerSample, Endian.little);
  data.setUint16(32, channelCount * bytesPerSample, Endian.little);
  data.setUint16(34, bitsPerSample, Endian.little);
  bytes.setAll(36, 'data'.codeUnits);
  data.setUint32(40, dataLength, Endian.little);
  return bytes;
}
