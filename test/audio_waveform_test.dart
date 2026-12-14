import 'dart:io';

import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/core/platform/windows_media_tools.dart';
import 'package:doujin_audio/features/player/application/audio_waveform.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/presentation/playlist/audio_waveform_track.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_progress_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preserves silence and normalizes relative peaks', () {
    const prefix = 'lavfi.astats.Overall.Peak_level=';
    expect(
      parseWaveformLevels('frame:0\n$prefix-inf\n$prefix-32\n$prefix-12'),
      [0, 81, 255],
    );
    expect(parseWaveformLevels('$prefix-inf'), [0]);
    expect(parseWaveformLevels('${prefix}NaN'), isNull);
    expect(parseWaveformLevels(''), isNull);
  });

  test('remote sources and cancelled requests skip decoding', () async {
    for (final path in [
      'https://example.org/audio.mp3',
      p.absolute('pubspec.yaml'),
    ]) {
      expect(
        await loadAudioWaveform((
          path: path,
          durationMs: 1200,
          modifiedMs: null,
          size: null,
        ), cancelled: () => p.isAbsolute(path)),
        isNull,
      );
    }
  });

  testWidgets(
    'waveform switch stops loading and keeps the same seek slider',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const path = '/library/sample.wav';
      final session = PlaybackSession(
        id: 'waveform',
        currentTrackPath: path,
        loopMode: SessionLoopMode.single,
        nonSingleLoopMode: SessionLoopMode.single,
        volume: 1,
        createdAt: DateTime(2026),
        state: const PlayerState(false, ProcessingState.ready),
      );
      addTearDown(session.shutdown);
      final shape = AudioWaveformTrack(Uint8List.fromList([0, 120, 255, 60]));
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      var loads = 0;
      var disposed = false;
      final snapshot = PlaybackSessionSnapshot.fromRuntime(session);
      Duration? seek;
      await tester.pumpWidget(
        fixture.build(
          AudioWaveformProgress(
            session: snapshot,
            path: path,
            track: null,
            child: SessionProgressBar(
              session: snapshot,
              playback: fixture.playback,
              onManualSeek: (value) => seek = value,
            ),
          ),
          overrides: [
            audioWaveformProvider.overrideWith(
              (ref, source) async {
                loads++;
                ref.onDispose(() => disposed = true);
                return source.durationMs == 10000 ? shape : null;
              },
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final slider = find.byType(Slider);
      final element = tester.element(slider);
      expect(
        SliderTheme.of(element).trackShape,
        isNot(isA<AudioWaveformTrack>()),
      );
      await fixture.settingsRepository.setAudioWaveformEnabled(false);
      session.setOptimisticDuration(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(loads, 0);
      await fixture.settingsRepository.setAudioWaveformEnabled(true);
      await tester.pumpAndSettle();
      expect(tester.element(slider), same(element));
      expect(SliderTheme.of(element).trackShape, same(shape));
      await tester.tapAt(tester.getRect(slider).center);
      await tester.pumpAndSettle();
      expect(seek?.inMilliseconds, closeTo(5000, 25));
      await fixture.settingsRepository.setAudioWaveformEnabled(false);
      await tester.pumpAndSettle();
      expect(disposed, isTrue);
      expect(tester.element(slider), same(element));
      expect(
        SliderTheme.of(element).trackShape,
        isNot(isA<AudioWaveformTrack>()),
      );
    },
  );

  final dir = p.absolute('build', 'windows', 'x64', 'runner', 'Debug');
  final ffmpeg = p.join(dir, 'tools', 'ffmpeg.exe');
  test(
    'bundled FFmpeg measures stereo peaks and reuses the cache',
    () async {
      final root = await Directory.systemTemp.createTemp("wave 'test ");
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => root.path);
      AppCacheService.scheduledEnforceEnabled = false;
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        AppCacheService.scheduledEnforceEnabled = true;
        await root.delete(recursive: true);
      });
      final path = p.join(root.path, 'stereo test.wav');
      final result = await Process.run(ffmpeg, [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        r'aevalsrc=0|sin(440*2*PI*t)*gte(t\,1):d=2',
        path,
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final source = (
        path: path,
        durationMs: 2000,
        modifiedMs: null,
        size: null,
      );
      final peaks = await loadAudioWaveform(
        source,
        cancelled: () => false,
        windowsTools: WindowsMediaTools(executableDirectory: dir),
      );
      expect(peaks, isNotNull);
      expect(peaks!.take(450), everyElement(0));
      expect(peaks.skip(550), everyElement(greaterThan(230)));
      final missing = WindowsMediaTools(executableDirectory: root.path);
      expect(
        await loadAudioWaveform(
          source,
          cancelled: () => false,
          windowsTools: missing,
        ),
        peaks,
      );
      await File(path).writeAsBytes([0], mode: FileMode.append);
      expect(
        await loadAudioWaveform(
          source,
          cancelled: () => false,
          windowsTools: missing,
        ),
        isNull,
      );
    },
    skip: !Platform.isWindows || !File(ffmpeg).existsSync(),
  );
}
