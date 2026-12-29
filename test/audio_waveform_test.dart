import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/windows_media_tools.dart';
import 'package:doujin_audio/features/player/application/audio_waveform.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/domain/playback_track_cache.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:doujin_audio/features/player/presentation/playlist/audio_waveform_track.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_progress_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'remote waveform only reads completed downloads and cache entries',
    () async {
      final root = await Directory.systemTemp.createTemp('waveform-source');
      addTearDown(() => root.delete(recursive: true));
      final file = File(p.join(root.path, 'track.wav'));
      final track = MusicTrack(
        path: 'https://example.org/song.wav',
        displayName: 'song.wav',
        groupKey: 'work',
        groupTitle: 'Title',
        groupSubtitle: '',
        isSingle: false,
        remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
        remoteMetadata: const {
          'workKey': 'work',
          'trackRelativePath': 'song.wav',
        },
      );
      final changes = StreamController<int>.broadcast();
      addTearDown(changes.close);
      final cache = _ReadOnlyCache();
      String? download;
      final service = PlaybackSubtitleService(
        trackResolver: (_) => track,
        audioCache: cache,
        downloadedAudio: (work, relative) async {
          expect((work, relative), ('work', 'song.wav'));
          return download;
        },
        downloadChanges: (_) => changes.stream,
      );
      addTearDown(service.dispose);
      final container = ProviderContainer(
        overrides: [playbackSubtitleServiceProvider.overrideWithValue(service)],
      );
      addTearDown(container.dispose);
      final provider = remoteWaveformSourceProvider((
        track: track,
        path: track.path,
        durationMs: 1250,
      ));
      final subscription = container.listen(provider, (_, _) {});
      addTearDown(subscription.close);
      expect(await container.read(provider.future), isNull);
      await file.writeAsBytes([1, 2, 3]);
      cache.path = file.path;
      container.invalidate(provider);
      final cached = await container.read(provider.future);
      expect(cached?.path, file.path);
      expect(cached?.size, 3);
      expect(
        cached?.modifiedMs,
        (await file.stat()).modified.millisecondsSinceEpoch,
      );
      download = (await file.copy(p.join(root.path, 'download.wav'))).path;
      changes.add(1);
      await container.pump();
      expect((await container.read(provider.future))?.path, download);
      for (final path in [
        'https://example.org/video.mp4',
        'https://example.org/stream.m3u8#eara-chapter=100,1000',
      ]) {
        final excluded = remoteWaveformSourceProvider((
          track: track,
          path: path,
          durationMs: 1250,
        ));
        expect(await container.read(excluded.future), isNull);
      }
      await file.delete();
      expect(await localWaveformSource(file.path, 1250), isNull);
    },
  );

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

class _ReadOnlyCache implements PlaybackTrackCache, PlaybackCacheReader {
  String? path;
  @override
  Future<String?> findCachedTrackPath(
    MusicTrack track, {
    String? playedPath,
  }) async => path;
  @override
  Future<String?> cacheTrack(
    MusicTrack track, {
    String? playedPath,
    String? ownerId,
  }) => throw StateError('Unexpected download');
  @override
  void releaseOwner(String ownerId) {}
  @override
  Future<void> dispose() async {}
}
