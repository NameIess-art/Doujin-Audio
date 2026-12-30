import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:doujin_audio/core/errors/native_result.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/power_platform_service.dart';
import 'package:doujin_audio/core/platform/windows_desktop_service.dart';
import 'package:doujin_audio/features/player/application/native_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/native_playback_repository.dart';
import 'package:doujin_audio/features/player/application/windows_playback_bridge.dart';
import 'package:doujin_audio/features/player/application/playback_session.dart';
import 'package:doujin_audio/features/player/presentation/session_video_surface.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/domain/playback_persistence_repository.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart'
    as playback;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/fake_platform_player.dart';
import 'support/test_persistence_repository.dart';

typedef _Player = FakePlatformPlayer;

class _OutputPlayer implements NativePlayer {
  final player = FakePlatformPlayer();

  @override
  PlayerState get state => player.state;
  @override
  PlayerStream get stream => player.stream;
  @override
  Future<void> open(Playable playable, {bool play = true, bool synchronized = true}) =>
      player.open(playable, play: play);
  @override
  Future<void> play({bool synchronized = true}) => player.play();
  @override
  Future<void> pause({bool synchronized = true}) => player.pause();
  @override
  Future<void> dispose({bool synchronized = true}) => player.dispose();
  @override
  Future<void> setRate(double rate, {bool synchronized = true}) => player.setRate(rate);
  @override
  Future<void> setVolume(double volume, {bool synchronized = true}) => player.setVolume(volume);
  @override
  Future<void> setPlaylistMode(PlaylistMode mode, {bool synchronized = true}) =>
      player.setPlaylistMode(mode);
  @override
  Future<void> setShuffle(bool shuffle, {bool synchronized = true}) => player.setShuffle(shuffle);

  final loopProperties = <String, String>{};
  @override
  List<Media> current = [];
  @override
  set state(PlayerState value) => player.state = value;

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    expect(command, ['playlist-clear']);
  }

  final outputs = <String>[];
  String device = 'auto';
  bool rejectAuto = false;

  @override
  final onLoadHooks = <Future<void> Function()>[];

  @override
  Future<void> setProperty(String property, String value, {
    bool waitForInitialization = true,
  }) async {
    if (property.startsWith('ab-loop-')) loopProperties[property] = value;
    if (property != 'audio-device') return;
    outputs.add(value);
    if (rejectAuto && value == 'auto') return;
    if (value != 'wasapi/missing') device = value;
  }

  @override
  Future<String> getProperty(String property, {
    bool waitForInitialization = true,
  }) async => switch (property) {
    'audio-device' => device,
    'playlist-playing-pos' || 'playlist-pos' => '0',
    'playlist-count' || 'playlist/0/id' => '1',
    _ => '',
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  AppRuntimeTestFixture.initialize();
  late WindowsPlaybackBridge bridge;
  late List<_Player> players;
  late Duration elapsed;
  late int playlistReads;
  String? headphoneOutput;
  const headset = WindowsAudioOutputDevice(
    id: 'wasapi/usb', name: 'USB', isHeadphone: true, isDefault: false,
  );
  const speakers = WindowsAudioOutputDevice(
    id: 'wasapi/speakers', name: 'Speakers', isHeadphone: false, isDefault: true,
  );
  List<WindowsAudioOutputDevice>? outputs;
  _OutputPlayer? nativeOutput;
  Future<String> Function(Player)? playlistGetter;
  void Function(_Player)? configureNextPlayer;
  (Completer<void>, Completer<void>) blockNextOpen() {
    final gate = Completer<void>();
    final started = Completer<void>();
    configureNextPlayer = (player) {
      player.openGate = gate;
      player.openStarted = started;
    };
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    return (gate, started);
  }

  setUp(() {
    players = [];
    headphoneOutput = null;
    outputs = [];
    nativeOutput = null;
    configureNextPlayer = null;
    playlistGetter = null;
    playlistReads = 0;
    elapsed = Duration.zero;
    bridge = WindowsPlaybackBridge(
      headphoneOutput: () async => headphoneOutput,
      listAudioOutputs: () async => outputs,
      clock: () => DateTime.utc(2026).add(elapsed),
      monotonicElapsed: () => elapsed,
      idleReleaseDelay: Duration.zero,
      readNativePlaylist: (player) async {
        playlistReads++;
        return playlistGetter?.call(player) ?? _playlistJson(player);
      },
      createPlayer: () {
        if (nativeOutput != null) return Player(platformPlayer: nativeOutput);
        final platform = _Player();
        configureNextPlayer?.call(platform);
        configureNextPlayer = null;
        players.add(platform);
        return Player(platformPlayer: platform);
      },
    )..startListening();
  });
  tearDown(() => bridge.dispose());

  group('persisted Windows playback usage', () {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory workspace;
    late Directory storage;
    late File usageFile;
    late WindowsPlaybackBridge persistentBridge;

    setUp(() async {
      workspace = await Directory.systemTemp.createTemp('windows_usage_');
      storage = Directory('${workspace.path}/support');
      usageFile = File('${storage.path}/playback_usage.json');
      persistentBridge = WindowsPlaybackBridge(persistUsage: true);
      messenger.setMockMethodCallHandler(channel, (_) async => storage.path);
    });
    tearDown(() async {
      try {
        await persistentBridge.dispose();
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
        await workspace.delete(recursive: true);
      }
    });

    test('retries a temporary load failure on the same bridge', () async {
      final obstruction = await File(storage.path).create();
      await expectLater(persistentBridge.readUsage(), throwsA(isA<FileSystemException>()));
      await obstruction.delete();
      await storage.create();
      await usageFile.writeAsString(
        '{"epoch":"saved","sequence":1,"batches":[{"id":"saved-1","days":[]}]}',
      );
      expect((await persistentBridge.readUsage()).single.id, 'saved-1');
    });

    test('replaces a malformed usage ledger when reading', () async {
      await storage.create();
      await usageFile.writeAsString('{"epoch":"saved","sequence":1,"batches":[{}]}');
      expect(await persistentBridge.readUsage(), isEmpty);
      expect((jsonDecode(await usageFile.readAsString()) as Map)['batches'], isEmpty);
    });

    test('can reset unreadable JSON before the first usage read', () async {
      await storage.create();
      await usageFile.writeAsString('{');
      await persistentBridge.resetUsage();
      expect((jsonDecode(await usageFile.readAsString()) as Map)['batches'], isEmpty);
    });
  });

  Future<NativeResult<NativePlaybackSnapshot>> queueNext() => bridge.updateQueue(
    'one',
    queue: [
      {'uri': 'https://example.com/one.wav', 'title': 'one'},
      {'uri': 'https://example.com/next.wav', 'title': 'next'},
    ],
    queueRevision: 1,
  );

  Future<NativeResult<NativePlaybackSnapshot>> prepareOne(
    String url,
    String title, {
    String? path,
    List<Map<String, Object?>>? queue,
    int? queueStartIndex,
    Duration startPosition = Duration.zero,
    double speed = 1,
  }) => bridge.prepareSession(
    sessionId: 'one',
    uri: Uri.parse(url),
    title: title,
    path: path,
    queue: queue,
    queueStartIndex: queueStartIndex,
    startPosition: startPosition,
    speed: speed,
    autoPlay: true,
  );

  Future<void> prepare(
    String id, {
    bool deferred = false,
    Duration position = Duration.zero,
  }) async {
    final result = await bridge.prepareSession(
      sessionId: id,
      uri: Uri.parse('https://example.com/$id.wav'),
      title: id,
      deferPlayerCreation: deferred,
      autoPlay: !deferred,
      startPosition: position,
    );
    expect(result.isOk, true, reason: result.errorOrNull);
  }

  test('remote stalls seek once then reopen with backoff', () async {
    final stallPlayers = <_Player>[];
    var stallElapsed = Duration.zero;
    final stallBridge = WindowsPlaybackBridge(
      monotonicElapsed: () => stallElapsed,
      idleReleaseDelay: Duration.zero,
      stallRecoveryDelay: const Duration(milliseconds: 30),
      readNativePlaylist: (player) async => _playlistJson(player),
      createPlayer: () {
        final platform = _Player();
        stallPlayers.add(platform);
        return Player(platformPlayer: platform);
      },
    )..startListening();
    addTearDown(stallBridge.dispose);

    final prepared = await stallBridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/one.wav'),
      title: 'one',
      autoPlay: true,
    );
    expect(prepared.isOk, isTrue);
    final player = stallPlayers.single;
    player.emitPosition(const Duration(seconds: 7));
    player.setBuffering(true);
    await Future<void>.delayed(Duration.zero);

    stallElapsed = const Duration(milliseconds: 30);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(player.seeks, [const Duration(seconds: 7)]);
    expect(player.opens, 1);

    stallElapsed += const Duration(milliseconds: 60);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(player.opens, 2);
    player.emitDuration(const Duration(minutes: 3));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(player.seeks.last, const Duration(seconds: 7));

    stallElapsed += const Duration(milliseconds: 120);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(player.opens, 2);
    expect(player.seeks, hasLength(2));
  });

  test('manual seek restarts stall deadline and local files stay idle', () async {
    final stallPlayers = <_Player>[];
    var stallElapsed = Duration.zero;
    final stallBridge = WindowsPlaybackBridge(
      monotonicElapsed: () => stallElapsed,
      idleReleaseDelay: Duration.zero,
      stallRecoveryDelay: const Duration(milliseconds: 40),
      readNativePlaylist: (player) async => _playlistJson(player),
      createPlayer: () {
        final platform = _Player();
        stallPlayers.add(platform);
        return Player(platformPlayer: platform);
      },
    )..startListening();
    addTearDown(stallBridge.dispose);

    await stallBridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/one.wav'),
      title: 'one',
      autoPlay: true,
    );
    final player = stallPlayers.single;
    stallElapsed = const Duration(milliseconds: 25);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    await stallBridge.seek('one', const Duration(seconds: 5));
    stallElapsed += const Duration(milliseconds: 20);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(player.seeks, hasLength(1));

    await stallBridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('file:///C:/Music/local.wav'),
      title: 'local',
      autoPlay: true,
    );
    final opens = player.opens;
    player.setBuffering(true);
    stallElapsed += const Duration(milliseconds: 120);
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(player.opens, opens);
    expect(player.seeks, hasLength(1));
  });

  test('chapter playback uses bounded media, relative seek and restored position', () async {
    const stream = 'https://v.weeab0o.xyz/RJ1.m3u8';
    final queue = [
      for (var i = 0; i < 2; i++)
        <String, Object?>{
          'uri': stream,
          'path':
              '$stream#eara-chapter=${10000 + i * 20000},${30000 + i * 20000}',
          'title': 'chapter $i',
          'clipStartMs': 10000 + i * 20000,
          'clipEndMs': 30000 + i * 20000,
        },
    ];
    final prepared = await bridge.prepareSession(
      sessionId: 'chapters',
      uri: Uri.parse(stream),
      title: 'chapter 0',
      queue: queue,
      autoPlay: true,
      startPosition: const Duration(seconds: 4),
    );
    expect(prepared.isOk, true, reason: prepared.errorOrNull);
    final player = players.single;
    expect(player.state.playlist.medias.map((media) => media.start), [
      const Duration(seconds: 10),
      const Duration(seconds: 30),
    ]);
    expect(player.state.playlist.medias.map((media) => media.end), [
      const Duration(seconds: 30),
      const Duration(seconds: 50),
    ]);
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    expect(player.seeks.last, const Duration(seconds: 14));
    await bridge.seek('chapters', const Duration(seconds: 7));
    expect(player.seeks.last, const Duration(seconds: 17));
    var snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.position, const Duration(seconds: 7));
    expect(snapshot.duration, const Duration(seconds: 20));
    await bridge.seek('chapters', const Duration(minutes: 1));
    expect(player.seeks.last, const Duration(seconds: 30));
    player.completeBeforePlayingEvent();
    await Future<void>.delayed(Duration.zero);
    snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.playWhenReady, true);
    expect(snapshot.processingState, isNot('completed'));
    expect(player.disposed, false);
    player.advance(1);
    await Future<void>.delayed(Duration.zero);
    snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.queueIndex, 1);
    expect(snapshot.position, Duration.zero);
    await bridge.seek('chapters', const Duration(seconds: 2));
    expect(player.seeks.last, const Duration(seconds: 32));
    expect(
      (await bridge.updateQueue(
        'chapters',
        queue: [
          queue[1],
          {
            'uri': stream,
            'path': '$stream#eara-chapter=50000,70000',
            'title': 'chapter 2',
            'clipStartMs': 50000,
            'clipEndMs': 70000,
          },
        ],
        queueRevision: 1,
      )).isOk,
      true,
    );
    expect(player.opens, 1);
    expect(player.state.playlist.medias.map((media) => media.start), [
      const Duration(seconds: 30),
      const Duration(seconds: 50),
    ]);
    expect(player.state.playlist.medias.map((media) => media.end), [
      const Duration(seconds: 50),
      const Duration(seconds: 70),
    ]);
    snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.position, const Duration(seconds: 2));
    expect(snapshot.queueIndex, 0);
  });

  test('chapter retries keep clipping and headers on the candidate stream', () async {
    const stream = 'https://example.com/chapters.m3u8';
    const mirror = '$stream?mirror=2';
    final result = await bridge.prepareSession(
      sessionId: 'chapter',
      uri: Uri.parse(stream),
      title: 'Chapter',
      autoPlay: true,
      queue: [
        {
          'uri': stream,
          'path': '$stream#eara-chapter=10000,20000',
          'title': 'Chapter',
          'clipStartMs': 10000,
          'clipEndMs': 20000,
          'candidateUris': [stream, mirror],
          'httpHeaders': {'Referer': 'https://japaneseasmr.com/'},
        },
      ],
    );
    expect(result.isOk, true);
    final player = players.single;
    player.loaded();
    await bridge.seek('chapter', const Duration(seconds: 2));
    player.emitError('connection reset');
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await bridge.snapshot();
    final media = player.state.playlist.medias.single;
    expect(media.uri, mirror);
    expect(media.start, const Duration(seconds: 10));
    expect(media.end, const Duration(seconds: 20));
    expect(media.httpHeaders, {'Referer': 'https://japaneseasmr.com/'});
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    expect(player.seeks.last, const Duration(seconds: 12));
  });

  test('chapter retry uses the replacement URI range for progress', () async {
    final first = Uri.parse('https://example.com/one.m3u8#eara-chapter=10000,20000');
    final mirror = Uri.parse('https://example.com/two.m3u8#eara-chapter=30000,45000');
    final prepared = await bridge.prepareSession(
      sessionId: 'chapter-retry',
      title: 'Chapter',
      uri: first,
      autoPlay: true,
      startPosition: const Duration(seconds: 2),
      candidateUris: [first, mirror],
    );
    expect(prepared.valueOrNull?.duration, const Duration(seconds: 10));
    final player = players.single;
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.setVolume('chapter-retry', 1);
    player.emitError('connection reset');
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await bridge.setVolume('chapter-retry', 1);
    expect(player.state.playlist.medias.single.uri, 'https://example.com/two.m3u8');
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.setVolume('chapter-retry', 1);
    expect(player.seeks.last, const Duration(seconds: 32));

    final progress = <NativePlaybackProgressUpdate>[];
    final subscription = bridge.progressUpdates.listen(progress.add);
    addTearDown(subscription.cancel);
    player.emitPosition(const Duration(seconds: 33));
    await Future<void>.delayed(Duration.zero);
    expect(progress.single.position, const Duration(seconds: 3));
    expect(progress.single.duration, const Duration(seconds: 15));
  });

  test(
    'usage excludes buffering and pause, ignores seeks and speed, and unions sessions',
    () async {
      await prepare('RJ123456-a');
      await prepare('RJ123456-b');
      await Future<void>.delayed(Duration.zero);
      elapsed += const Duration(seconds: 1);
      players.first.setBuffering(true);
      await bridge.pause('RJ123456-b');
      await Future<void>.delayed(Duration.zero);
      elapsed += const Duration(seconds: 10);
      players.first.setBuffering(false);
      await Future<void>.delayed(Duration.zero);
      await bridge.setSpeed('RJ123456-a', 2);
      await bridge.seek('RJ123456-a', const Duration(minutes: 4));
      elapsed += const Duration(seconds: 2);
      await bridge.pause('RJ123456-a');
      final batches = await bridge.readUsage();
      expect(batches.expand((b) => b.days).fold<int>(0, (sum, d) => sum + d.totalMs), 3000);
      expect(
        batches
            .expand((b) => b.days)
            .expand((d) => d.works)
            .fold<int>(0, (sum, w) => sum + w.milliseconds),
        3000,
      );
      expect(
        batches
            .expand((b) => b.days)
            .expand((d) => d.works)
            .map((w) => w.key)
            .toSet(),
        {'rj:RJ123456'},
      );
    },
  );

  test('a single item prepare reads the whole native playlist once', () async {
    await prepare('one');
    expect(playlistReads, 1);
    expect(players.single.state.playing, true);
  });

  for (final overdue in [true, false]) {
    test('cold timer restore prepares muted sessions (overdue=$overdue)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final target = DateTime.now().add(
        overdue ? const Duration(minutes: -1) : const Duration(minutes: 5),
      );
      final tracks = [
        for (final name in ['saved-a', 'saved-b'])
          testMusicTrack(
            name: name,
            path: 'https://example.com/$name.wav',
            groupKey: 'saved',
            groupTitle: 'saved',
          ),
      ];
      SharedPreferences.setMockInitialValues({
        'timer_runtime_v1': jsonEncode({
          'timerMode': null,
          'timerDurationMs': null,
          'timerWaitingForPlayback': false,
          'autoResumeEnabled': true,
          'autoResumeHour': target.hour,
          'autoResumeMinute': target.minute,
          'autoResumeAtMs': target.millisecondsSinceEpoch,
          'pausedSessionIds': tracks
              .map((track) => track.displayName)
              .toList(),
          'generation': 3,
        }),
      });
      final graph = createTestRuntimeGraph(
        persistenceRepository: _RestoredSessionRepository(tracks),
        nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
        powerPlatformService: PowerPlatformService(isAndroidOverride: false),
      );
      addTearDown(graph.runtime.dispose);
      graph.library.addTracks(tracks, persist: false);
      await graph.playback.loadPersistedState();
      expect((await bridge.snapshot()).valueOrNull!.sessions, isEmpty);
      await graph.timer.loadRuntimeFromSystem();
      if (!overdue) {
        expect(players, isEmpty);
        expect(graph.timer.hasArmedRuntime, isTrue);
        // Arm a near deadline only after restoration, so a slow runner
        // cannot turn the future-runtime case into an overdue restore.
        graph.timer.scheduleAutoResumeTimer(
          DateTime.now().add(const Duration(milliseconds: 100)),
        );
        await Future<void>.delayed(const Duration(milliseconds: 550));
      }
      expect((await bridge.snapshot()).valueOrNull!.sessions, hasLength(2));
      expect(graph.timer.hasArmedRuntime, isFalse);
      for (final player in players) {
        player.loaded();
      }
      await Future<void>.delayed(Duration.zero);
      await bridge.snapshot();
      expect(players, hasLength(2));
      for (final player in players) {
        expect(player.actions, contains('mute'));
        expect(
          player.actions.indexOf('play'),
          greaterThan(player.actions.indexOf('mute')),
          reason: 'Mute must be applied before the first native play.',
        );
        expect(player.seeks, contains(const Duration(seconds: 1)));
      }
    });
  }

  test('edited queue restores its scope after loop mode round trip', () async {
    final graph = createTestRuntimeGraph(
      nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
    );
    addTearDown(graph.runtime.dispose);
    final tracks = [
      for (final name in ['a1', 'a2', 'b1'])
        MusicTrack(
          path: 'https://example.com/$name.wav',
          displayName: name,
          groupKey: name[0],
          groupTitle: name[0],
          groupSubtitle: '',
          isSingle: false,
        ),
    ];
    graph.library.addTracks(tracks, persist: false);
    final session = graph.playback.createTrackSession(tracks.first, customQueueTracks: tracks);
    session.customQueueTracks = List<MusicTrack>.from(tracks);
    await graph.playback.toggleSessionPlayPause(session.id);
    expect(
      _singleSession(await bridge.snapshot()).retainedUris,
      tracks.take(2).map((track) => track.path),
    );
    for (final mode in [
      playback.SessionLoopMode.crossSequential,
      playback.SessionLoopMode.folderSequential,
      playback.SessionLoopMode.crossSequential,
    ]) {
      session.loopMode = mode;
      await graph.playbackCommands.synchronizeLoopMode(session, mode);
      expect(
        _singleSession(await bridge.snapshot()).retainedUris,
        (mode.isCrossFolder ? tracks : tracks.take(2)).map((track) => track.path),
      );
    }
  });

  test('unchanged loop mode avoids native writes but every open applies it', () async {
    await prepare('one');
    final player = players.single;
    expect(player.playlistModeWrites, 1);
    expect((await bridge.setRepeatOne('one', false)).isOk, true);
    expect(
      (await bridge.updateQueue(
        'one',
        queue: [{'uri': 'https://example.com/one.wav', 'title': 'updated'}],
      )).isOk,
      true,
    );
    expect(player.playlistModeWrites, 1);
    expect((await bridge.setRepeatOne('one', true)).isOk, true);
    expect(player.state.playlistMode, PlaylistMode.single);
    expect(player.playlistModeWrites, 2);
    expect((await bridge.setRepeatOne('one', true)).isOk, true);
    expect(player.playlistModeWrites, 2);
    await prepare('one');
    expect(players, hasLength(1));
    expect(player.playlistModeWrites, 3);
    expect(player.state.playlistMode, PlaylistMode.none);
    await prepare('one');
    expect(player.playlistModeWrites, 4);
  });

  test('failed loop change reasserts the previous mode even when state matches', () async {
    await prepare('one');
    final player = players.single;
    player.playlistModeError = StateError('second loop property failed');
    expect((await bridge.setRepeatOne('one', true)).isFailure, true);
    expect(player.state.playlistMode, PlaylistMode.none);
    expect(player.playlistModeWrites, 2);
    expect((await bridge.setRepeatOne('one', false)).isOk, true);
    expect(player.playlistModeWrites, 3);
    expect(player.state.playlistMode, PlaylistMode.none);
  });

  for (final raw in [
    'not JSON',
    '{}',
    '[{}]',
    '[{"id":"1"}]',
    '[{"id":1.5}]',
    '[{"id":1},{"id":1}]',
    '[]',
  ]) {
    test('invalid playlist $raw fails without starting playback', () async {
      playlistGetter = (_) async => raw;
      final result = await prepareOne('https://example.com/one.wav', 'one');
      expect(result.errorCodeOrNull, NativeErrorCode.playerError);
      expect(playlistReads, 1);
      expect(players.single.plays, 0);
    });
  }

  for (final action in ['replace', 'remove']) {
    test('$action during native playlist read discards its old mapping', () async {
      final gate = Completer<String>();
      final started = Completer<void>();
      playlistGetter = (player) async {
        if (!started.isCompleted) {
          started.complete();
          return gate.future;
        }
        return _playlistJson(player);
      };
      final old = prepareOne('https://example.com/old.wav', 'old');
      await started.future;
      final ids = _playlistJson(bridge.playerForSession('one')!);
      final next = action == 'replace'
          ? prepareOne(
              'https://example.com/new.wav',
              'new',
            )
          : bridge.removeSession('one');
      gate.complete(ids);
      expect((await old).isFailure, true);
      expect((await next).isOk, true);
      if (action == 'replace') {
        expect(players.single.opens, 2);
        expect(players.single.plays, 1);
        expect(_singleSession(await bridge.snapshot()).title, 'new');
      } else {
        expect(bridge.playerForSession('one'), isNull);
        expect((await bridge.snapshot()).valueOrNull!.sessions, isEmpty);
      }
    });
  }

  test('failed live seek preserves position, playback intent and source error', () async {
    await prepare('one');
    final player = players.single;
    player.loaded();
    await bridge.seek('one', const Duration(seconds: 7));
    player.seekError = StateError('seek failed');
    final result = await bridge.seek('one', const Duration(seconds: 20));
    expect(result.errorCodeOrNull, NativeErrorCode.playerError);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.position, const Duration(seconds: 7));
    expect(snapshot.playing, true);
    expect(snapshot.playWhenReady, true);
    expect(snapshot.error, isNull);
    expect(player.disposed, false);
    player.seekError = null;
    expect((await bridge.seek('one', const Duration(seconds: 30))).isOk, true);
  });

  for (final pause in [true, false]) {
    test('queued reuse respects a newer ${pause ? "pause" : "full prepare"}', () async {
      await prepare('one');
      expect((await queueNext()).isOk, isTrue);
      final player = players.single;
      final plays = player.plays;
      final gate = player.seekGate = Completer<void>();
      final started = player.seekStarted = Completer<void>();
      final seek = bridge.seek('one', const Duration(seconds: 3));
      await started.future;
      final reuse = bridge.prepareSession(
        sessionId: 'one',
        uri: Uri.parse('https://example.com/next.wav'),
        title: 'next',
        queueStartIndex: 1,
        reuseExistingQueue: true,
        autoPlay: true,
      );
      final latest = pause
          ? bridge.pause('one')
          : prepareOne('https://example.com/new.wav', 'new');
      gate.complete();
      expect((await seek).isOk, isTrue);
      expect((await reuse).isOk, pause);
      final result = await latest;
      expect(result.isOk, isTrue, reason: result.errorOrNull);
      final snapshot = _singleSession(await bridge.snapshot());
      expect(snapshot.playWhenReady, !pause);
      expect(snapshot.playing, !pause);
      expect(snapshot.title, pause ? 'next' : 'new');
      expect(player.jumps, 0);
      if (pause) expect(player.plays, plays);
    });
  }

  test('a live seek publishes its target only after the player succeeds', () async {
    await prepare('one');
    final player = players.single;
    player.loaded();
    await bridge.seek('one', const Duration(seconds: 7));
    player
      ..seekGate = Completer()
      ..seekStarted = Completer();
    final seek = bridge.seek('one', const Duration(seconds: 20));
    await player.seekStarted!.future;
    expect(_singleSession(await bridge.snapshot()).position, const Duration(seconds: 7));
    player.seekGate!.complete();
    expect((await seek).valueOrNull!.position, const Duration(seconds: 20));
  });

  test('deferred sessions create a player only while playing', () async {
    await prepare('one', deferred: true);
    expect(players, isEmpty);
    expect(bridge.playerForSession('one'), isNull);
    await bridge.play('one', transportCommandId: 10);
    final first = bridge.playerForSession('one');
    await bridge.pause('one', transportCommandId: 11);
    await bridge.play('one', transportCommandId: 12);
    expect(bridge.playerForSession('one'), isNot(same(first)));
    expect(players.first.disposed, true);
    expect(players, hasLength(2));
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.transportCommandId, 12);
    expect(snapshot.playing, true);
  });

  test('timer reset restores fade on a released Windows session', () async {
    await prepare('one');
    final graph = createTestRuntimeGraph(
      nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
    );
    addTearDown(graph.runtime.dispose);
    graph.playback.registerSession(
      PlaybackSession(
        id: 'one',
        currentTrackPath: 'https://example.com/one.wav',
        loopMode: playback.SessionLoopMode.single,
        nonSingleLoopMode: playback.SessionLoopMode.folderSequential,
        volume: 1,
        createdAt: DateTime.now(),
        state: const playback.PlayerState(false, playback.ProcessingState.idle),
      ),
    );
    await bridge.setFadeMultiplier('one', 0);
    await bridge.pause('one');
    graph.playback.applyFadeMultiplierToPlayingSessions(1);
    await bridge.play('one');
    expect(players.last.state.volume, 100);
  });

  test('track stop limits native queue without reloading the current decoder', () async {
    final queue = [
      for (final name in ['a', 'b', 'c'])
        <String, Object?>{'uri': 'https://example.com/$name.wav', 'path': name},
    ];
    await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse(queue[1]['uri']! as String),
      title: 'b',
      queue: queue,
      queueStartIndex: 1,
      repeatAll: true,
      autoPlay: true,
    );
    await bridge.seek('one', const Duration(seconds: 12));
    final result = await bridge.setStopAfterCurrentTrack('one', true);
    expect(result.isOk, true);
    expect(players.single.opens, 1);
    expect(players.single.state.playlist.medias, hasLength(1));
    expect(players.single.state.position, const Duration(seconds: 12));
    expect(players.single.state.playlistMode, PlaylistMode.none);
    expect(_singleSession(await bridge.snapshot()).retainedUris, hasLength(3));
    await bridge.setStopAfterCurrentTrack('one', false);
    expect(players.single.state.playlist.medias, hasLength(3));
    expect(players.single.state.playlist.index, 1);
    expect(players.single.opens, 1);
    expect(players.single.state.position, const Duration(seconds: 12));
    expect(players.single.state.playlistMode, PlaylistMode.loop);
  });

  test('track stop synchronizes a long queue before a queued seek', () async {
    final queue = [
      for (var i = 0; i < 2000; i++)
        <String, Object?>{'uri': 'https://example.com/$i.wav', 'path': '$i.wav'},
    ];
    await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse(queue[1234]['uri'] as String),
      title: 'current',
      queue: queue,
      queueStartIndex: 1234,
      autoPlay: true,
    );
    final player = players.single;
    final current = player.state.playlist.medias[1234];
    player.removeGate = Completer<void>();
    player.removeStarted = Completer<void>();
    final stopping = bridge.setStopAfterCurrentTrack('one', true);
    await player.removeStarted!.future;
    final seeking = bridge.seek('one', const Duration(seconds: 15));
    player.removeGate!.complete();
    expect((await stopping).isOk, isTrue);
    expect((await seeking).isOk, isTrue);
    expect(player.removes, queue.length - 1);
    expect(player.opens, 1);
    expect(player.state.playlist.medias.single, same(current));
    expect(player.state.position, const Duration(seconds: 15));
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.queueIndex, 1234);
    expect(snapshot.retainedUris, hasLength(2000));
    expect(snapshot.playWhenReady, isTrue);

    expect((await bridge.setStopAfterCurrentTrack('one', false)).isOk, true);
    expect(player.adds, queue.length - 1);
    expect(player.moves, 1);
    expect(player.opens, 1);
    final playlist = player.state.playlist;
    expect(playlist.medias.map((media) => media.uri), queue.map((item) => item['uri']));
    expect(playlist.medias[1234], same(current));
    expect(player.state.position, const Duration(seconds: 15));
  });

  test('track stop native failure releases the decoder but retains the queue', () async {
    await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/a.wav'),
      title: 'a',
      queue: [
        {'uri': 'https://example.com/a.wav', 'path': 'a.wav'},
        {'uri': 'https://example.com/b.wav', 'path': 'b.wav'},
      ],
      autoPlay: true,
    );
    final player = players.single;
    player.removeError = StateError('playlist-remove failed');
    final result = await bridge.setStopAfterCurrentTrack('one', true);
    expect(result.errorCodeOrNull, NativeErrorCode.playerError);
    expect(player.disposed, isTrue);
    expect(bridge.playerForSession('one'), isNull);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.stopAfterCurrentTrack, isFalse);
    expect(snapshot.playWhenReady, isFalse);
    expect(snapshot.retainedUris, hasLength(2));
    expect(snapshot.error, contains('playlist-remove failed'));
  });

  for (final disconnect in [false, true]) {
    test(
      '${disconnect ? 'device disconnect' : 'pause all'} cancels video track stop and restores native queue',
      () async {
        final queue = [
          for (final name in ['a', 'b'])
            <String, Object?>{'uri': 'https://example.com/$name.mp4', 'path': '$name.mp4'},
        ];
        expect(
          (await bridge.prepareSession(
            sessionId: 'one',
            uri: Uri.parse(queue[0]['uri'] as String),
            title: 'a',
            queue: queue,
            repeatAll: true,
            autoPlay: true,
          )).isOk,
          true,
        );
        final decoder = bridge.playerForSession('one');
        final player = players.single;
        player.loaded();
        await bridge.seek('one', const Duration(seconds: 12));
        expect((await bridge.setStopAfterCurrentTrack('one', true)).isOk, true);
        expect(player.state.playlist.medias, hasLength(1));

        if (disconnect) {
          await bridge.handleDeviceDisconnected();
        } else {
          expect((await bridge.pauseAll()).isOk, true);
        }
        final paused = _singleSession(await bridge.snapshot());
        expect(paused.playWhenReady, false);
        expect(paused.stopAfterCurrentTrack, false);
        expect(bridge.playerForSession('one'), same(decoder));
        expect(player.disposed, false);
        expect(player.state.position, const Duration(seconds: 12));
        expect(player.state.playlist.medias, hasLength(2));
        expect(player.state.playlistMode, PlaylistMode.loop);

        // Timer reconciliation repeats cancellation after receiving the pause.
        expect((await bridge.setStopAfterCurrentTrack('one', false)).isOk, true);
        expect((await bridge.play('one')).isOk, true);
        expect(
          (await bridge.setRepeatOne(
            'one',
            false,
            repeatAll: true,
            shuffle: true,
          )).isOk,
          true,
        );
        expect(player.state.playlist.medias, hasLength(2));
        expect(player.state.playlistMode, PlaylistMode.loop);
        player.advance(1);
        await Future<void>.delayed(Duration.zero);
        final next = _singleSession(await bridge.snapshot());
        expect(next.path, 'b.mp4');
        expect(next.queueIndex, 1);
        expect(next.playWhenReady, true);
        expect(player.opens, 1);
      },
    );
  }

  test('sessions play concurrently and exclusive play pauses only others', () async {
    await prepare('one');
    await prepare('two');
    await bridge.play('one');
    await bridge.play('two');
    expect(players.every((p) => p.state.playing), true);
    await bridge.play('one', exclusive: true);
    expect(players[0].state.playing, true);
    expect(players[1].state.playing, false);
  });

  test(
    'shuffle reordering preserves duplicate logical entries across track-stop cancellation',
    () async {
      configureNextPlayer = (player) => player.reorderOnShuffle = true;
      final queue = [
        for (final name in ['a', 'b', 'c'])
          <String, Object?>{'uri': 'https://example.com/same.wav', 'path': name},
      ];
      await bridge.prepareSession(
        sessionId: 'shuffle',
        uri: Uri.parse(queue[1]['uri'] as String),
        title: 'b',
        queue: queue,
        queueStartIndex: 1,
        autoPlay: true,
        shuffle: true,
        repeatAll: true,
      );
      await bridge.seek('shuffle', const Duration(seconds: 12));
      final decoder = bridge.playerForSession('shuffle');
      for (var cycle = 0; cycle < 2; cycle++) {
        expect((await bridge.setStopAfterCurrentTrack('shuffle', true)).isOk, true);
        expect((await bridge.setStopAfterCurrentTrack('shuffle', false)).isOk, true);
        await Future<void>.delayed(Duration.zero);
        final restored = _singleSession(await bridge.snapshot());
        expect(restored.queueIndex, 1);
        expect(restored.path, 'b');
        expect(restored.position, const Duration(seconds: 12));
        expect(bridge.playerForSession('shuffle'), same(decoder));
      }
      await bridge.setStopAfterCurrentTrack('shuffle', true);
      players.single.completeBeforePlayingEvent();
      await Future<void>.delayed(Duration.zero);
      final stopped = _singleSession(await bridge.snapshot());
      expect(stopped.queueIndex, 1);
      expect(stopped.path, 'b');
    },
  );

  test('queue edits reconcile shuffled duplicate entries without replacing the decoder', () async {
    configureNextPlayer = (player) => player.reorderOnShuffle = true;
    final queue = [
      for (final name in ['a', 'b', 'c', 'd'])
        <String, Object?>{'uri': 'https://example.com/same.wav', 'path': name},
    ];
    await bridge.prepareSession(
      sessionId: 'shuffle',
      uri: Uri.parse(queue[1]['uri'] as String),
      title: 'b',
      queue: queue.take(3).toList(),
      queueStartIndex: 1,
      autoPlay: true,
      shuffle: true,
    );
    await Future<void>.delayed(Duration.zero);
    await bridge.seek('shuffle', const Duration(seconds: 12));
    final player = players.single;
    final before = player.state.playlist;
    final decoder = before.medias[before.index];
    final third = before.medias.first;
    expect(
      (await bridge.updateQueue(
        'shuffle',
        queue: [queue[2], queue[1], queue[3]],
        queueRevision: 1,
        shuffle: true,
      )).isOk,
      true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(player.state.playlist.medias.first, same(third));
    expect(player.state.playlist.medias[1], same(decoder));
    final updated = _singleSession(await bridge.snapshot());
    expect(updated.path, 'b');
    expect(updated.queueIndex, 1);
    expect(updated.position, const Duration(seconds: 12));
    player.advance(0);
    await Future<void>.delayed(Duration.zero);
    final advanced = _singleSession(await bridge.snapshot());
    expect(advanced.path, 'c');
    expect(advanced.queueIndex, 0);
    expect(player.opens, 1);
  });

  test('a shuffled queue edit preserves physical order until shuffle is disabled', () async {
    configureNextPlayer = (player) => player.reorderOnShuffle = true;
    final queue = [
      for (var index = 0; index < 1000; index++)
        <String, Object?>{'uri': 'https://example.com/shared.wav', 'path': 'track/$index'},
    ];
    expect(
      (await bridge.prepareSession(
        sessionId: 'shuffle',
        uri: Uri.parse(queue.first['uri']! as String),
        title: 'current',
        queue: queue,
        autoPlay: true,
        shuffle: true,
      )).isOk,
      isTrue,
    );
    final player = players.single;
    final before = player.state.playlist;
    final current = before.medias[before.index];
    final removed = before.medias[500];
    final edited = [
      queue.first,
      ...queue.skip(1).take(498),
      ...queue.skip(500).toList().reversed,
    ];
    expect((await bridge.updateQueue( 'shuffle', queue: edited, shuffle: true, )).isOk, isTrue);
    expect(player.removes, 1);
    expect(player.moves, 0);
    expect(
      player.state.playlist.medias,
      orderedEquals(before.medias.where((media) => !identical(media, removed))),
    );
    expect(player.state.playlist.medias[player.state.playlist.index], same(current));

    expect((await bridge.setRepeatOne('shuffle', false)).isOk, isTrue);
    expect(player.state.playlist.medias.first, same(current));
    expect(player.state.playlist.medias[499], same(before.medias.first));
    player.advance(499);
    await Future<void>.delayed(Duration.zero);
    final session = _singleSession(await bridge.snapshot());
    expect(session.path, 'track/999');
    expect(session.queueIndex, 499);
    expect(player.opens, 1);
  });

  test('gain fade and temporary speed preserve independent saved values', () async {
    await prepare('one');
    await prepare('two');
    await bridge.setVolume('one', 2.5);
    await bridge.setFadeMultiplier('one', 0.2);
    await bridge.setSpeed('one', 1.5);
    await bridge.setTemporarySpeed('one', 2);
    final snapshot = (await bridge.snapshot()).valueOrNull!.sessions.first;
    expect(snapshot.volume, 2.5);
    expect(snapshot.speed, 1.5);
    expect(players[0].state.volume, 50);
    expect(players[0].state.rate, 2);
    expect(players[1].state.volume, 100);
    await bridge.setTemporarySpeed('one', null);
    expect(players[0].state.rate, 1.5);
  });

  test(
    'pause clears temporary speed before cold resume without affecting another session',
    () async {
      await prepare('one');
      await prepare('two');
      players.first.loaded();
      await bridge.seek('one', const Duration(seconds: 22));
      await bridge.setSpeed('one', 1.5);
      await bridge.setTemporarySpeed('one', 2);
      await bridge.setTemporarySpeed('two', 2);
      final other = bridge.playerForSession('two');
      await bridge.pause('one');
      expect(players.first.disposed, true);
      expect(bridge.playerForSession('one'), isNull);

      // A paused UI clears its gesture locally, so resume must not depend on
      // receiving a native temporary-speed reset after the decoder is gone.
      await bridge.prepareSession(
        sessionId: 'one',
        uri: Uri.parse('https://example.com/one.wav'),
        title: 'one',
        speed: 1.5,
        startPosition: const Duration(seconds: 22),
      );
      expect(players, hasLength(2));
      await bridge.play('one');
      final resumed = players.last;
      resumed.loaded();
      await Future<void>.delayed(Duration.zero);
      await bridge.snapshot();
      expect(resumed.state.rate, 1.5);
      expect(resumed.seeks, [const Duration(seconds: 22)]);
      expect(resumed.state.playing, true);
      expect(bridge.playerForSession('two'), same(other));
      expect(players[1].state.rate, 2);
      expect(players[1].state.playing, true);
      expect(players[1].disposed, false);
    },
  );

  test('invalid exclusive play leaves other sessions playing', () async {
    await prepare('one');
    final result = await bridge.play('missing', exclusive: true);
    expect(result.errorCodeOrNull, NativeErrorCode.invalidArgument);
    expect(players.single.state.playing, true);
    expect(_singleSession(await bridge.snapshot()).playWhenReady, true);
  });

  test('exclusive play reports a failed pause before starting its player', () async {
    await prepare('one', deferred: true);
    await prepare('two');
    players.single.pauseError = StateError('pause failed');
    final result = await bridge.play('one', exclusive: true);
    expect(result.errorCodeOrNull, NativeErrorCode.playerError);
    expect(result.errorOrNull, contains('pause failed'));
    expect(bridge.playerForSession('one'), isNull);
    expect(players.single.state.playing, true);
  });

  test('restore waits for loaded duration before seeking and playing', () async {
    await prepareOne(
      'https://example.com/one.wav',
      'one',
      startPosition: const Duration(seconds: 45),
    );
    expect(players.single.seeks, isEmpty);
    expect(players.single.state.playing, false);
    players.single.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.snapshot();
    expect(players.single.seeks, [const Duration(seconds: 45)]);
    expect(players.single.state.playing, true);
  });

  test('pause during load releases its player and restores pending seek on resume', () async {
    await prepare('one', position: const Duration(seconds: 22));
    await bridge.play('one');
    await bridge.pause('one');
    expect(players.single.seeks, isEmpty);
    expect(players.single.disposed, true);
    expect(bridge.playerForSession('one'), isNull);
    final paused = _singleSession(await bridge.snapshot());
    expect(paused.position, const Duration(seconds: 22));
    expect(paused.processingState, 'idle');
    expect(paused.playWhenReady, false);
    await bridge.play('one');
    final resumed = players.last;
    expect(resumed.state.playing, false);
    resumed.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.snapshot();
    expect(resumed.seeks, [const Duration(seconds: 22)]);
    expect(resumed.state.playing, true);
  });

  test('resuming audio keeps the last duration and position until restore seek finishes', () async {
    const position = Duration(seconds: 45);
    const duration = Duration(minutes: 5);
    await prepare('one');
    players.single.loaded();
    await bridge.seek('one', position);
    await bridge.pause('one');

    final snapshots = <NativePlaybackSnapshot>[];
    final progress = <NativePlaybackProgressUpdate>[];
    final snapshotSub = bridge.snapshots.listen(snapshots.add);
    final progressSub = bridge.progressUpdates.listen(progress.add);
    addTearDown(snapshotSub.cancel);
    addTearDown(progressSub.cancel);
    final resumed = (await bridge.play('one')).valueOrNull!;
    await Future<void>.delayed(Duration.zero);
    final player = players.last;
    final seekGate = player.seekGate = Completer<void>();
    final seekStarted = player.seekStarted = Completer<void>();
    player.loaded();
    await seekStarted.future;
    try {
      player.emitPosition(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    } finally {
      seekGate.complete();
    }
    await bridge.setVolume('one', 1);
    final nextPosition = position + const Duration(seconds: 1);
    player.emitPosition(nextPosition);
    await Future<void>.delayed(Duration.zero);
    expect(resumed.duration, duration);
    expect(snapshots, isNotEmpty);
    expect(snapshots.map((sample) => sample.duration), everyElement(duration));
    expect(
      progress.map((sample) => sample.position),
      everyElement(greaterThanOrEqualTo(position)),
    );
    expect(progress.last.position, nextPosition);
    expect(player.seeks, [position]);
    expect(player.state.playing, isTrue);
  });

  test('a superseded restore seek cannot autoplay the previous source', () async {
    await prepare('one', position: const Duration(seconds: 22));
    final player = players.single;
    final gate = Completer<void>();
    final started = Completer<void>();
    player.seekGate = gate;
    player.seekStarted = started;
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    player.loaded();
    await started.future;
    final replacement = prepareOne(
      'https://example.com/replacement.wav',
      'replacement',
      startPosition: const Duration(seconds: 30),
    );
    gate.complete();
    expect((await replacement).isOk, true);
    expect(player.plays, 0);
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.setVolume('one', 1);
    expect(player.seeks, [const Duration(seconds: 22), const Duration(seconds: 30)]);
    expect(player.plays, 1);
  });

  test('queue removal retains current media and position before advancing', () async {
    await prepare('one');
    await bridge.seek('one', const Duration(seconds: 12));
    await bridge.setRepeatOne(
      'one',
      false,
      repeatAll: true,
      shuffle: true,
      queue: [{'uri': 'https://example.com/two.wav', 'title': 'two'}],
    );
    final player = players.single;
    expect(player.opens, 1, reason: 'queue edits must not restart the current decoder');
    expect(player.state.playlist.medias, hasLength(2));
    expect(player.state.playlist.medias.first.uri, 'https://example.com/one.wav');
    expect(player.state.playlistMode, PlaylistMode.loop);
    expect(player.state.shuffle, true);
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.snapshot();
    expect(player.seeks.last, const Duration(seconds: 12));
    player.advance(1);
    await Future<void>.delayed(Duration.zero);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.title, 'two');
    expect(snapshot.queueIndex, 0);
    expect(player.state.playlist.medias, hasLength(1));
  });

  test('duplicate media URIs keep their distinct queue positions', () async {
    final result = await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/repeated.wav'),
      title: 'first',
      autoPlay: true,
      queue: [
        {'uri': 'https://example.com/repeated.wav', 'title': 'first'},
        {'uri': 'https://example.com/repeated.wav', 'title': 'second'},
      ],
    );
    expect(result.isOk, true, reason: result.errorOrNull);

    players.single.advance(1);
    await Future<void>.delayed(Duration.zero);
    final snapshot = _singleSession(await bridge.snapshot());

    expect(snapshot.queueIndex, 1);
    expect(snapshot.title, 'second');
  });

  test('idle sessions retain data without players or periodic events', () async {
    final snapshots = <NativePlaybackSnapshot>[];
    final progress = <NativePlaybackProgressUpdate>[];
    final snapshotSub = bridge.snapshots.listen(snapshots.add);
    final progressSub = bridge.progressUpdates.listen(progress.add);
    addTearDown(snapshotSub.cancel);
    addTearDown(progressSub.cancel);
    for (var i = 0; i < 50; i++) {
      final result = await bridge.prepareSession(
        sessionId: 'idle-$i',
        uri: Uri.parse('https://example.com/$i.wav'),
        title: '$i',
      );
      expect(result.isOk, true);
    }
    await bridge.setVolume('idle-0', 1.5);
    await bridge.setSpeed('idle-0', 1.25);
    await Future<void>.delayed(Duration.zero);
    final eventCount = snapshots.length;
    await bridge.setVolume('idle-0', 1.5);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(players, isEmpty);
    expect(progress, isEmpty);
    expect(snapshots, hasLength(eventCount));
    expect((await bridge.snapshot()).valueOrNull!.sessions, hasLength(50));
  });

  test('one blocked open does not delay another session transport', () async {
    final (gate, started) = blockNextOpen();
    final opening = prepare('one');
    await started.future;
    await prepare('two').timeout(const Duration(seconds: 1));
    expect((await bridge.pause('two').timeout(const Duration(seconds: 1))).isOk, true);
    expect(
      (await bridge
              .seek('two', const Duration(seconds: 4))
              .timeout(const Duration(seconds: 1)))
          .isOk,
      true,
    );
    expect(players[1].state.playing, false);
    expect(players[1].seeks, isEmpty);
    expect(players[1].disposed, true);
    expect(
      (await bridge.snapshot()).valueOrNull!.sessions.last.position,
      const Duration(seconds: 4),
    );
    expect(gate.isCompleted, false);
    gate.complete();
    await opening;
  });

  test('superseded open and pause during open cannot start stale audio', () async {
    final (gate, started) = blockNextOpen();
    final opening = prepareOne('https://example.com/old.wav', 'old');
    await started.future;
    final latest = prepareOne('https://example.com/new.wav', 'new');
    final pausing = bridge.pause('one', transportCommandId: 7);
    gate.complete();
    expect((await opening).isFailure, true);
    expect((await latest).isOk, true);
    expect((await pausing).isOk, true);
    expect(players.single.plays, 0);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.title, 'new');
    expect(snapshot.playWhenReady, false);
  });

  test('pauseAll and clearAll dispatch to all session lanes concurrently', () async {
    await prepare('one');
    await prepare('two');
    final pauseGate = Completer<void>();
    final pauseStarted = Completer<void>();
    players[0].pauseGate = pauseGate;
    players[0].pauseStarted = pauseStarted;
    addTearDown(() {
      if (!pauseGate.isCompleted) pauseGate.complete();
    });
    final pausing = bridge.pauseAll();
    await pauseStarted.future;
    await bridge.setVolume('two', 1).timeout(const Duration(seconds: 1));
    expect(players[1].state.playing, false);
    expect(pauseGate.isCompleted, false);
    pauseGate.complete();
    expect((await pausing).isOk, true);

    await bridge.play('one');
    await bridge.play('two');
    final first = players.lastWhere(
      (player) =>
          player.state.playing &&
          player.state.playlist.medias.first.uri.endsWith('one.wav'),
    );
    final second = players.lastWhere(
      (player) =>
          player.state.playing &&
          player.state.playlist.medias.first.uri.endsWith('two.wav'),
    );
    final disposeGate = Completer<void>();
    final firstStarted = Completer<void>();
    final secondStarted = Completer<void>();
    first.disposeGate = disposeGate;
    first.disposeStarted = firstStarted;
    second.disposeStarted = secondStarted;
    addTearDown(() {
      if (!disposeGate.isCompleted) disposeGate.complete();
    });
    final clearing = bridge.clearAll();
    await firstStarted.future;
    await secondStarted.future.timeout(const Duration(seconds: 1));
    expect(second.disposed, true);
    expect((await bridge.snapshot()).valueOrNull!.sessions, isEmpty);
    expect(disposeGate.isCompleted, false);
    disposeGate.complete();
    expect((await clearing).isOk, true);
  });

  test('blocked queue edits and disposal stay within their session', () async {
    await prepare('one');
    await prepare('two');
    final first = players[0];
    final addGate = Completer<void>();
    final addStarted = Completer<void>();
    first.addGate = addGate;
    first.addStarted = addStarted;
    addTearDown(() {
      if (!addGate.isCompleted) addGate.complete();
    });
    final editing = queueNext();
    await addStarted.future;
    expect((await bridge.pause('two').timeout(const Duration(seconds: 1))).isOk, true);
    expect(addGate.isCompleted, false);
    addGate.complete();
    expect((await editing).isOk, true);

    final disposeGate = Completer<void>();
    final disposeStarted = Completer<void>();
    first.disposeGate = disposeGate;
    first.disposeStarted = disposeStarted;
    addTearDown(() {
      if (!disposeGate.isCompleted) disposeGate.complete();
    });
    final removing = bridge.removeSession('one');
    await disposeStarted.future;
    expect((await bridge.play('two').timeout(const Duration(seconds: 1))).isOk, true);
    expect(bridge.playerForSession('one'), isNull);
    expect(disposeGate.isCompleted, false);
    disposeGate.complete();
    expect((await removing).isOk, true);
  });

  test('removal invalidates an open result before autoplay and emission', () async {
    final (gate, started) = blockNextOpen();
    final snapshots = <NativePlaybackSnapshot>[];
    final sub = bridge.snapshots.listen(snapshots.add);
    addTearDown(sub.cancel);
    final opening = prepareOne('https://example.com/one.wav', 'one');
    await started.future;
    final removing = bridge.removeSession('one');
    await prepare('two').timeout(const Duration(seconds: 1));
    gate.complete();
    expect((await opening).isFailure, true);
    expect((await removing).isOk, true);
    await Future<void>.delayed(Duration.zero);
    expect(players[0].plays, 0);
    expect(players[0].disposed, true);
    expect(snapshots.where((snapshot) => snapshot.sessionId == 'one'), isEmpty);
  });

  test('pause releases even the focused player and preserves its data for resume', () async {
    await prepare('one');
    final first = bridge.playerForSession('one');
    players.single.loaded();
    await bridge.seek('one', const Duration(seconds: 45));
    await bridge.setVolume('one', 1.4);
    await bridge.setSpeed('one', 1.2);
    await bridge.pause('one');
    expect(bridge.playerForSession('one'), isNull);
    expect(players.single.disposed, true);
    final paused = _singleSession(await bridge.snapshot());
    expect(paused.position, const Duration(seconds: 45));
    expect(paused.duration, const Duration(minutes: 5));
    expect(paused.volume, 1.4);
    expect(paused.speed, 1.2);
    expect(paused.queueIndex, 0);
    await prepare('two');
    await bridge.play('one');
    expect(players, hasLength(3));
    expect(bridge.playerForSession('one'), isNot(same(first)));
    players.last.loaded();
    await Future<void>.delayed(Duration.zero);
    expect(players.last.seeks, [const Duration(seconds: 45)]);
    expect(players.last.state.volume, 140);
    expect(players.last.state.rate, 1.2);
  });

  testWidgets(
    'a video player opened while hidden can shut down without another frame',
    (tester) async {
      const sessionId = 'background-video';
      await tester.runAsync(() async {
        final prepared = await bridge.prepareSession(
          sessionId: sessionId,
          uri: Uri.parse('https://example.com/clip.mp4'),
          title: 'Clip',
        );
        expect(prepared.isOk, isTrue);
      });
      await tester.pumpWidget(
        NativeSessionVideoSurface(
          sessionId: sessionId,
          nativeRepository: NativePlaybackRepository(bridge: bridge),
        ),
      );
      expect(bridge.playerForSession(sessionId), isNull);

      final lifecycle = tester.binding.lifecycleState;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      try {
        await tester.runAsync(() async {
          final opened = bridge.snapshots.firstWhere((snapshot) => snapshot.sessionId == sessionId);
          final played = await bridge.play(sessionId);
          expect(played.isOk, isTrue);
          await opened.timeout(const Duration(seconds: 1));
          await Future<void>.delayed(Duration.zero);
          final platform = players.single;
          try {
            await bridge.dispose().timeout(const Duration(seconds: 1));
            expect(platform.disposed, isTrue);
            expect(platform.isVideoControllerAttached, isFalse);
          } finally {
            // Release the fake player if the regression blocks its command queue.
            if (!platform.videoControllerCompleter.isCompleted) {
              platform.videoControllerCompleter.complete();
            }
          }
        });
      } finally {
        tester.binding.handleAppLifecycleStateChanged(lifecycle ?? AppLifecycleState.resumed);
      }
    },
    skip: !Platform.isWindows,
  );

  for (final useLocalPath in [false, true]) {
    test('pause before video tracks load retains the source (local path: $useLocalPath)', () async {
      final result = await bridge.prepareSession(
        sessionId: 'one',
        uri: Uri.parse(
          useLocalPath
              ? 'https://example.com/stream'
              : 'https://example.com/one.mp4',
        ),
        path: useLocalPath ? r'C:\媒体文件\Video Clip.mp4' : null,
        title: 'one',
        autoPlay: true,
        startPosition: const Duration(seconds: 12),
      );
      expect(result.isOk, true);
      final player = bridge.playerForSession('one');
      final platform = players.single;
      expect(
        platform.state.tracks.video.where((track) => track.id != 'auto' && track.id != 'no'),
        isEmpty,
      );
      expect(platform.state.videoParams.w, isNull);
      final paused = await bridge.pause('one');
      expect(paused.isOk, true);
      expect(bridge.playerForSession('one'), same(player));
      expect(platform.disposed, false);
      platform.loaded();
      await bridge.setVolume('one', 1);
      expect(platform.seeks, [const Duration(seconds: 12)]);
      expect(platform.state.playing, false);
      final controller = bridge.videoControllerForSession('one');
      expect(controller, isNotNull);
      platform.videoControllerCompleter.complete();
      await bridge.setVolume('one', 1);
      expect(bridge.videoControllerForSession('one'), same(controller));
      expect((await bridge.stop('one')).isOk, true);
      expect(platform.disposed, true);
    });
  }

  for (final pause in ['single', 'global', 'device disconnect']) {
    for (final video in [false, true]) {
      test('$pause keeps native source state through the runtime (video=$video)', () async {
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        final graph = createTestRuntimeGraph(
          nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
        );
        addTearDown(() async {
          await graph.runtime.dispose();
          await AppRuntimeTestFixture.disposeSharedDatabase(database);
        });
        await graph.runtime.start();
        final track = testMusicTrack(
          name: 'Paused source',
          path: 'https://example.com/source.${video ? 'mp4' : 'wav'}',
          groupKey: 'paused-source',
          groupTitle: 'Paused source',
        ).copyWith(isVideo: video);
        final tracks = [
          testMusicTrack(
            name: 'First',
            path: 'https://example.com/first.wav',
            groupKey: track.groupKey,
            groupTitle: track.groupTitle,
          ),
          testMusicTrack(
            name: 'Other',
            path: 'https://example.com/other.wav',
            groupKey: 'other-group',
            groupTitle: 'Other group',
          ),
          track,
        ];
        graph.library.addTracks(tracks, persist: false);
        final session = graph.playback.createTrackSession(track, customQueueTracks: tracks);
        await graph.playback.toggleSessionPlayPause(session.id);
        final platform = players.single;
        platform.loaded();
        await Future<void>.delayed(Duration.zero);
        await graph.playback.seekSession(session.id, const Duration(seconds: 12));
        expect(session.currentQueueIndex, 2);
        expect(_singleSession(await bridge.snapshot()).queueIndex, 1);

        switch (pause) {
          case 'single':
            await graph.playback.toggleSessionPlayPause(session.id);
          case 'global':
            expect(await graph.playback.pauseAllSessions(), true);
          case 'device disconnect':
            await graph.playback.handleAudioDeviceDisconnected();
        }
        expect(graph.playback.canResumeLastPlayback, true);
        expect(session.playbackRequested, false);
        expect(session.effectivePlaying, false);
        expect(session.position, const Duration(seconds: 12));
        expect(session.currentQueueIndex, 2);
        expect(session.loadedPath, video ? track.path : null);
        expect(
          session.state.processingState,
          video
              ? playback.ProcessingState.ready
              : playback.ProcessingState.idle,
        );
        expect(platform.disposed, !video);
        await graph.playback.seekSession(session.id, const Duration(seconds: 20));
        expect(platform.seeks.last, Duration(seconds: video ? 20 : 12));
        expect(platform.state.playing, false);
        expect(await graph.playback.resumeLastPlayback(), true);
        expect(players, hasLength(video ? 1 : 2));
        players.last.loaded();
        await Future<void>.delayed(Duration.zero);
        await bridge.setVolume(session.id, 1);
        expect(players.last.state.playing, true);
        expect(players.last.seeks.last, const Duration(seconds: 20));
      });
    }
  }

  test('device disconnect settles a playback start in flight', () async {
    final database = await AppRuntimeTestFixture.installSharedDatabase();
    final graph = createTestRuntimeGraph(
      nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
    );
    addTearDown(() async {
      await graph.runtime.dispose();
      await AppRuntimeTestFixture.disposeSharedDatabase(database);
    });
    await graph.runtime.start();
    final track = testMusicTrack(
      name: 'Video',
      path: 'https://example.com/video.mp4',
      groupKey: 'video',
      groupTitle: 'Video',
    ).copyWith(isVideo: true);
    graph.library.addTracks([track], persist: false);
    final session = graph.playback.createTrackSession(track);
    await graph.playback.toggleSessionPlayPause(session.id);
    final player = players.single;
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    await graph.playback.toggleSessionPlayPause(session.id);
    expect(session.effectivePlaying, false);

    final gate = player.playGate = Completer<void>();
    final started = player.playStarted = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final playing = graph.playback.toggleSessionPlayPause(session.id);
    await started.future.timeout(const Duration(seconds: 5));
    expect(session.effectivePlaying, true);
    final disconnecting = graph.playback.handleAudioDeviceDisconnected();
    gate.complete();
    await playing;
    await disconnecting;

    expect(player.state.playing, false);
    expect(graph.playback.sessionSnapshotById(session.id)?.effectivePlaying, false);
    expect(graph.playback.canResumeLastPlayback, true);
    expect(await graph.playback.resumeLastPlayback(), true);
    expect(player.state.playing, true);
  });

  test('device disconnect cancels cold preparation in flight without restarting', () async {
    final database = await AppRuntimeTestFixture.installSharedDatabase();
    final graph = createTestRuntimeGraph(
      nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
    );
    addTearDown(() async {
      await graph.runtime.dispose();
      await AppRuntimeTestFixture.disposeSharedDatabase(database);
    });
    await graph.runtime.start();
    final track = testMusicTrack(
      name: 'Audio',
      path: 'https://example.com/audio.wav',
      groupKey: 'audio',
      groupTitle: 'Audio',
    );
    graph.library.addTracks([track], persist: false);
    final session = graph.playback.createTrackSession(track);
    final (openGate, openStarted) = blockNextOpen();

    final starting = graph.playback.toggleSessionPlayPause(session.id);
    await openStarted.future.timeout(const Duration(seconds: 5));
    expect(session.playbackRequested, true);

    final disconnecting = graph.playback.handleAudioDeviceDisconnected();
    openGate.complete();
    await Future.wait([starting, disconnecting]);

    expect(players.single.state.playing, false);
    expect(session.playbackRequested, false);
    expect(session.effectivePlaying, false);
    expect(
      graph.playback.sessionSnapshotById(session.id)?.playbackRequested,
      false,
    );
  });

  test('external mpv pause after stable playback clears wantsPlay and UI icon', () async {
    final database = await AppRuntimeTestFixture.installSharedDatabase();
    final graph = createTestRuntimeGraph(
      nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
    );
    addTearDown(() async {
      await graph.runtime.dispose();
      await AppRuntimeTestFixture.disposeSharedDatabase(database);
    });
    await graph.runtime.start();
    final track = testMusicTrack(
      name: 'Audio',
      path: 'https://example.com/external-pause.wav',
      groupKey: 'audio',
      groupTitle: 'Audio',
    );
    graph.library.addTracks([track], persist: false);
    final session = graph.playback.createTrackSession(track);
    await graph.playback.toggleSessionPlayPause(session.id);
    final player = players.single;
    player.loaded();
    await Future<void>.delayed(Duration.zero);
    expect(session.playbackRequested, true);
    expect(player.state.playing, true);

    // Buffering with a transient playing=false must not drop playback intent.
    player.setBuffering(true);
    player.emitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    expect(session.playbackRequested, true);
    player.setBuffering(false);
    player.emitPlaying(true);
    await Future<void>.delayed(Duration.zero);
    expect(session.playbackRequested, true);

    // A genuine external pause while stably playing converges wantsPlay & UI.
    player.emitPlaying(false);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(session.playbackRequested, false);
    expect(session.effectivePlaying, false);
    expect(
      graph.playback.sessionSnapshotById(session.id)?.playbackRequested,
      false,
    );
    expect(_singleSession(await bridge.snapshot()).playWhenReady, false);
  });

  test('never-loaded paused video preparation stays lazy', () async {
    await prepare('one', deferred: true);
    expect(bridge.videoControllerForSession('one'), isNull);
    expect(players, isEmpty);
    await bridge.setVolume('one', 1);
    expect(players, isEmpty);
    expect(bridge.playerForSession('one'), isNull);
  });

  test('pause retains the video player and controller across surfaces', () async {
    await prepareOne('https://example.com/one.mp4', 'one');
    final player = bridge.playerForSession('one');
    final platform = players.single;
    platform.loaded();
    final controller = bridge.videoControllerForSession('one');
    expect(controller, isNotNull);
    platform.videoControllerCompleter.complete();
    await bridge.setTemporarySpeed('one', 2);
    await bridge.seek('one', const Duration(seconds: 18));
    final paused = await bridge.pause('one');
    expect(paused.isOk, true);
    expect(paused.valueOrNull!.playing, false);
    expect(paused.valueOrNull!.playWhenReady, false);
    expect(bridge.playerForSession('one'), same(player));
    expect(bridge.videoControllerForSession('one'), same(controller));
    expect(platform.disposed, false);
    expect(platform.state.rate, 1);
    await bridge.seek('one', const Duration(seconds: 24));
    expect(platform.seeks.last, const Duration(seconds: 24));
    expect(platform.state.playing, false);
    await bridge.play('one');
    expect(players, hasLength(1));
    expect(bridge.playerForSession('one'), same(player));
    expect(bridge.videoControllerForSession('one'), same(controller));
    expect((await bridge.stop('one')).isOk, true);
    expect(bridge.playerForSession('one'), isNull);
    expect(bridge.videoControllerForSession('one'), isNull);
    expect(platform.disposed, true);
    await bridge.removeSession('one');
    expect(platform.disposed, true);
  });

  test('an earlier video controller does not retain a paused audio track', () async {
    await prepare('one');
    final platform = players.single;
    platform.loaded();
    expect(bridge.videoControllerForSession('one'), isNotNull);
    platform.videoControllerCompleter.complete();
    await bridge.pause('one');
    expect(bridge.playerForSession('one'), isNull);
    expect(platform.disposed, true);
  });

  test('loaded video stays available when first attached after pause', () async {
    await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/two.mp4'),
      title: 'two',
      queue: [
        {'uri': 'https://example.com/one.mp4', 'title': 'one'},
        {'uri': 'https://example.com/two.mp4', 'title': 'two'},
      ],
      queueStartIndex: 1,
      autoPlay: true,
    );
    final player = bridge.playerForSession('one');
    final platform = players.single;
    platform.loaded();
    platform.state = platform.state.copyWith(
      tracks: const Tracks(video: [VideoTrack('1', null, null, w: 320, h: 180)]),
    );
    await bridge.seek('one', const Duration(seconds: 32));
    await bridge.pause('one');
    expect(bridge.playerForSession('one'), same(player));
    expect(platform.disposed, false);
    final controller = bridge.videoControllerForSession('one');
    expect(controller, isNotNull);
    platform.videoControllerCompleter.complete();
    await bridge.setVolume('one', 1);
    expect(players, hasLength(1));
    expect(platform.opens, 1);
    expect(platform.state.playlist.index, 1);
    expect(platform.plays, 1);
    expect(platform.seeks, [const Duration(seconds: 32)]);
    expect(platform.state.playing, false);
    expect(bridge.videoControllerForSession('one'), same(controller));
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.position, const Duration(seconds: 32));
    expect(snapshot.playWhenReady, false);
    expect(snapshot.queueIndex, 1);
    await bridge.pause('one');
    expect(platform.disposed, false);
  });

  test('completed playback releases its decoder even before the playing event arrives', () async {
    await prepare('one');
    final player = players.single;
    player.loaded();
    await bridge.seek('one', const Duration(seconds: 45));
    player.completeBeforePlayingEvent();
    await Future<void>.delayed(Duration.zero);
    await bridge.setVolume('one', 1);
    expect(bridge.playerForSession('one'), isNull);
    expect(player.disposed, true);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.playing, false);
    expect(snapshot.playWhenReady, false);
    expect(snapshot.position, const Duration(seconds: 45));
  });

  for (final oneShot in [true, false]) {
    test(
      oneShot
          ? 'completed one-shot remains completed through the runtime and replays from zero'
          : 'completed playback advances through the runtime without losing the completion event',
      () async {
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        final graph = createTestRuntimeGraph(
          nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
        );
        addTearDown(() async {
          await graph.runtime.dispose();
          await AppRuntimeTestFixture.disposeSharedDatabase(database);
        });
        await graph.runtime.start();
        final tracks = [
          for (final name in ['first', 'second'])
            MusicTrack(
              path: 'https://example.com/$name.wav',
              displayName: name,
              groupKey: 'completion',
              groupTitle: 'Completion',
              groupSubtitle: 'Completion',
              isSingle: false,
            ),
        ];
        graph.library.addTracks(tracks, persist: false);
        final session = graph.playback.createTrackSession(
          tracks.first,
          customQueueTracks: tracks,
          loopMode: oneShot
              ? playback.SessionLoopMode.folderOnce
              : playback.SessionLoopMode.folderSequential,
        );
        await graph.playback.toggleSessionPlayPause(session.id);
        final first = players.single;
        first.loaded();
        await Future<void>.delayed(Duration.zero);
        await graph.playback.seekSession(session.id, const Duration(minutes: 5));
        final advancedPlayback = Completer<void>();
        if (!oneShot) {
          configureNextPlayer = (player) {
            unawaited(
              player.stream.playing
                  .firstWhere((playing) => playing)
                  .then((_) => advancedPlayback.complete()),
            );
          };
        }
        first.completeBeforePlayingEvent();

        if (oneShot) {
          await Future<void>.delayed(Duration.zero);
          await bridge.setVolume(session.id, 1);
          await Future<void>.delayed(Duration.zero);
          expect(first.disposed, true);
          expect(bridge.playerForSession(session.id), isNull);
          expect(session.loadedPath, isNull);
          expect(session.state.processingState, playback.ProcessingState.completed);
          expect(session.position, const Duration(minutes: 5));
          expect(session.playbackRequested, false);
          await graph.playback.pauseAllSessions();
          await Future<void>.delayed(Duration.zero);
          expect(session.state.processingState, playback.ProcessingState.completed);
          await graph.playback.toggleSessionPlayPause(session.id);
          expect(players, hasLength(2));
          expect(players.last.state.playing, true);
          expect(players.last.seeks, isEmpty);
          expect(session.position, Duration.zero);
          expect(_singleSession(await bridge.snapshot()).position, Duration.zero);
        } else {
          await graph.playback
              .sessionStates(session.id)
              .firstWhere(
                (state) =>
                    state?.currentTrackPath == tracks.last.path &&
                    state!.effectivePlaying,
              )
              .timeout(const Duration(seconds: 2));
          await advancedPlayback.future.timeout(const Duration(seconds: 2));
          expect(first.disposed, true);
          expect(players, hasLength(2));
          expect(players.last.state.playlist.index, 1);
          expect(players.last.state.playing, true);
          expect(session.currentQueueIndex, 1);
          expect(session.isAdvancingAfterCompletion, false);
        }
      },
    );
  }

  test('paused preparation releases an existing decoder without reopening it', () async {
    await prepare('one');
    final player = players.single;
    final result = await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/replacement.wav'),
      title: 'replacement',
      startPosition: const Duration(seconds: 7),
    );
    expect(result.isOk, true);
    expect(player.disposed, true);
    expect(player.opens, 1);
    expect(bridge.playerForSession('one'), isNull);
    expect(result.valueOrNull!.title, 'replacement');
    expect(result.valueOrNull!.position, const Duration(seconds: 7));
    expect(result.valueOrNull!.processingState, 'idle');
  });

  test(
    'blocked pause disposal cannot block another session or invalidate new preparation',
    () async {
      await prepare('one');
      await prepare('two', deferred: true);
      final first = players.single;
      final gate = Completer<void>();
      final started = Completer<void>();
      first.disposeGate = gate;
      first.disposeStarted = started;
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final pausing = bridge.pause('one');
      await started.future;
      expect(bridge.playerForSession('one'), isNull);
      final replacing = bridge.prepareSession(
        sessionId: 'one',
        uri: Uri.parse('https://example.com/new.wav'),
        title: 'new',
        startPosition: const Duration(seconds: 20),
      );
      expect((await bridge.play('two').timeout(const Duration(seconds: 1))).isOk, true);
      expect((await bridge.setVolume('two', 0.7).timeout(const Duration(seconds: 1))) .isOk, true);
      expect(gate.isCompleted, false);
      gate.complete();
      expect((await pausing).isOk, true);
      expect((await replacing).isOk, true);
      expect(bridge.playerForSession('one'), isNull);
      await bridge.play('one');
      final resumed = players.last;
      expect(resumed.state.playlist.medias.single.uri, 'https://example.com/new.wav');
      resumed.loaded();
      await Future<void>.delayed(Duration.zero);
      expect(resumed.seeks, [const Duration(seconds: 20)]);
      expect(resumed.state.playing, true);
    },
  );

  test('resume while pause is in flight keeps the latest playback intent', () async {
    await prepare('one');
    final player = players.single;
    final (gate, started) = _blockPause(player);
    final pausing = bridge.pause('one', transportCommandId: 4);
    await started.future;
    final resuming = bridge.play('one', transportCommandId: 5);
    gate.complete();
    expect((await pausing).isOk, true);
    expect((await resuming).isOk, true);
    expect(player.disposed, false);
    expect(player.state.playing, true);
    expect(players, hasLength(1));
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.transportCommandId, 5);
    expect(snapshot.playWhenReady, true);
  });

  test('structure events deduplicate and carry retained URIs only on edits', () async {
    final snapshots = <NativePlaybackSnapshot>[];
    final sub = bridge.snapshots.listen(snapshots.add);
    addTearDown(sub.cancel);
    await prepare('one', deferred: true);
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.single.hasRetainedUrisPayload, true);
    final retained = _singleSession(await bridge.snapshot()).retainedUris;
    expect(_singleSession(await bridge.snapshot()).retainedUris, same(retained));
    await bridge.setVolume('one', 2);
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.last.hasRetainedUrisPayload, false);
    final count = snapshots.length;
    await bridge.setVolume('one', 2);
    await Future<void>.delayed(Duration.zero);
    expect(snapshots, hasLength(count));
    await queueNext();
    await Future<void>.delayed(Duration.zero);
    expect(snapshots.last.hasRetainedUrisPayload, true);
    expect(snapshots.last.retainedUris, hasLength(2));
  });

  test('queue edits reuse unchanged entries and invalidate stale revisions', () async {
    final original = [
      {'uri': 'https://example.com/one.wav', 'title': 'one'},
      {'uri': 'https://example.com/two.wav', 'title': 'two'},
      {'uri': 'https://example.com/three.wav', 'title': 'three'},
    ];
    await prepareOne('https://example.com/one.wav', 'one', queue: original);
    final player = players.single;
    await bridge.updateQueue('one', queue: [original[0], original[2]], queueRevision: 2);
    expect(player.opens, 1);
    expect(player.removes, 1);
    expect(player.adds, 0);
    expect(player.moves, 0);
    await bridge.updateQueue('one', queue: original, queueRevision: 1);
    expect(player.state.playlist.medias, hasLength(2));
    expect(player.adds, 0);
  });

  test('queue head and tail drags each move once while retaining the current decoder', () async {
    final original = [
      for (var i = 0; i < 1000; i++)
        {'uri': 'https://example.com/$i.wav', 'path': '/$i', 'title': '$i'},
    ];
    await prepareOne(original.first['uri']!, '0', path: '/0', queue: original);
    final player = players.single;
    final decoder = player.state.playlist.medias.first;
    player.loaded();
    await bridge.seek('one', const Duration(seconds: 42));
    final rotated = [...original.skip(1), original.first];
    for (final (revision, queue, currentIndex) in [
      (1, rotated, 999),
      (2, original, 0),
    ]) {
      final result = await bridge.updateQueue('one', queue: queue, queueRevision: revision);
      expect(result.isOk, true, reason: result.errorOrNull);
      expect(player.moves, revision);
      expect(
        player.state.playlist.medias.map((media) => media.uri),
        queue.map((item) => item['uri']),
      );
      expect(player.state.playlist.medias[currentIndex], same(decoder));
      expect(player.state.playlist.index, currentIndex);
      final snapshot = _singleSession(await bridge.snapshot());
      expect(snapshot.queueIndex, currentIndex);
      expect(snapshot.path, '/0');
      expect(snapshot.position, const Duration(seconds: 42));
      expect(snapshot.playing, true);
    }
    expect(player.opens, 1);
    expect(player.adds, 0);
    expect(player.removes, 0);
  });

  test('reverse queue uses one move per displaced entry', () async {
    const count = 1024;
    final original = [
      for (var i = 0; i < count; i++) {'uri': 'https://example.com/$i.wav'},
    ];
    await prepareOne(original[2]['uri']!, '2', queue: original, queueStartIndex: 2);
    final player = players.single;
    final decoder = player.state.playlist.medias[2];
    final result = await bridge.updateQueue(
      'one',
      queue: original.reversed.toList(),
      queueRevision: 1,
    );
    expect(result.isOk, true, reason: result.errorOrNull);
    expect(player.moves, count - 1);
    expect(
      player.state.playlist.medias.map((media) => media.uri),
      original.reversed.map((item) => item['uri']),
    );
    expect(player.state.playlist.medias[count - 3], same(decoder));
    expect(player.opens, 1);
  });

  test('mixed queue edits preserve the selected occurrence of duplicate media', () async {
    final original = [
      for (final name in ['same', 'b', 'same', 'c', 'd'])
        {'uri': 'https://example.com/shared.wav', 'path': '/$name'},
    ];
    await prepareOne(
      original[2]['uri']!,
      'same',
      path: '/same',
      queue: original,
      queueStartIndex: 2,
    );
    final player = players.single;
    final before = [...player.state.playlist.medias];
    player.loaded();
    await bridge.seek('one', const Duration(seconds: 12));
    final added = {'uri': 'https://example.com/new.wav', 'path': '/new'};
    final result = await bridge.updateQueue(
      'one',
      queue: [original[4], original[2], added, original[1], original[0]],
      queueStartIndex: 1,
      queueRevision: 1,
    );
    expect(result.isOk, true, reason: result.errorOrNull);
    final after = player.state.playlist;
    expect(after.medias[0], same(before[4]));
    expect(after.medias[1], same(before[2]));
    expect(after.medias[2].uri, added['uri']);
    expect(after.medias[3], same(before[1]));
    expect(after.medias[4], same(before[0]));
    expect(after.index, 1);
    expect(player.adds, 1);
    expect(player.removes, 1);
    expect(player.moves, 4);
    expect(player.opens, 1);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.queueIndex, 1);
    expect(snapshot.path, '/same');
    expect(snapshot.position, const Duration(seconds: 12));
    player.advance(3);
    await Future<void>.delayed(Duration.zero);
    expect(_singleSession(await bridge.snapshot()).path, '/b');
  });

  test('queue move failure retains applied edits and can retry', () async {
    final original = [
      for (var i = 0; i < 4; i++)
        {'uri': 'https://example.com/$i.wav', 'path': '/$i'},
    ];
    await prepareOne(original[1]['uri']!, '1', path: '/1', queue: original, queueStartIndex: 1);
    final player = players.single;
    final decoder = player.state.playlist.medias[1];
    player.moveErrorAt = 2;
    final target = original.reversed.toList();
    final failed = await bridge.updateQueue('one', queue: target, queueRevision: 1);
    expect(failed.errorCodeOrNull, NativeErrorCode.playerError);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(
      snapshot.retainedUris,
      [
        original[1],
        original[0],
        original[2],
        original[3],
      ].map((item) => item['uri']),
    );
    expect(snapshot.queueIndex, 0);
    expect(player.state.playlist.medias.first, same(decoder));
    player.advance(1);
    await Future<void>.delayed(Duration.zero);
    final advanced = _singleSession(await bridge.snapshot());
    expect(advanced.queueIndex, 1);
    expect(advanced.path, '/0');
    player.advance(0);
    await Future<void>.delayed(Duration.zero);
    final retried = await bridge.updateQueue('one', queue: target, queueRevision: 1);
    expect(retried.isOk, true, reason: retried.errorOrNull);
    expect(
      player.state.playlist.medias.map((media) => media.uri),
      target.map((item) => item['uri']),
    );
    expect(player.state.playlist.medias[2], same(decoder));
    expect(player.opens, 1);
    expect(_singleSession(await bridge.snapshot()).queueIndex, 2);
  });

  test('a partial queue edit cleans the removed current entry after advancing', () async {
    final original = [
      for (final name in ['a', 'b', 'c', 'd'])
        {'uri': 'https://example.com/$name.wav', 'path': '/$name'},
    ];
    await prepareOne(original[2]['uri']!, 'c', path: '/c', queue: original, queueStartIndex: 2);
    final player = players.single;
    final added = {'uri': 'https://example.com/e.wav', 'path': '/e'};
    player.moveErrorAt = 2;
    final failed = await bridge.updateQueue(
      'one',
      queue: [original[1], added, original[3]],
      queueRevision: 1,
    );
    expect(failed.errorCodeOrNull, NativeErrorCode.playerError);
    final partial = _singleSession(await bridge.snapshot());
    expect(partial.queueIndex, 1);
    expect(partial.path, '/c');
    player.advance(2);
    await Future<void>.delayed(Duration.zero);
    final advanced = _singleSession(await bridge.snapshot());
    expect(advanced.path, '/e');
    expect(advanced.queueIndex, 1);
    expect(advanced.retainedUris, [original[1], added, original[3]].map((item) => item['uri']));
    expect(player.state.playlist.medias.map((media) => media.uri), advanced.retainedUris);
    expect(player.opens, 1);
  });

  test('removing a session interrupts a blocked queue move', () async {
    final original = [
      for (var i = 0; i < 4; i++) {'uri': 'https://example.com/$i.wav'},
    ];
    await prepareOne(original.first['uri']!, '0', queue: original);
    await prepare('two');
    final player = players.first;
    final gate = Completer<void>(), started = Completer<void>();
    player.moveGate = gate;
    player.moveStarted = started;
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final updating = bridge.updateQueue('one', queue: original.reversed.toList(), queueRevision: 1);
    await started.future;
    final removing = bridge.removeSession('one');
    expect((await bridge.pause('two')).isOk, true);
    gate.complete();
    expect((await updating).isFailure, true);
    expect((await removing).isOk, true);
    expect(player.moves, 1);
    expect(player.disposed, true);
    expect(bridge.playerForSession('one'), isNull);
    expect(_singleSession(await bridge.snapshot()).sessionId, 'two');
  });

  test('long queue tail edits retain the decoder and untouched prefix', () async {
    final original = [
      for (var i = 0; i < 10000; i++)
        {'uri': 'https://example.com/$i.wav', 'path': '/$i', 'title': '$i'},
    ];
    await prepareOne(
      original[5000]['uri']!,
      '5000',
      path: original[5000]['path'],
      queue: original,
      queueStartIndex: 5000,
    );
    final player = players.single;
    expect(playlistReads, 1);
    player.loaded();
    await bridge.seek('one', const Duration(seconds: 17));
    final added = {'uri': 'https://example.com/last.wav', 'path': '/last'};
    expect(
      (await bridge.updateQueue(
        'one',
        queue: [...original, added],
        queueRevision: 1,
      )).isOk,
      true,
    );
    expect(player.adds, 1);
    expect(player.moves, 0);
    expect(player.removes, 0);
    expect(playlistReads, 3);
    expect((await bridge.updateQueue( 'one', queue: original, queueRevision: 2, )).isOk, true);
    expect(player.opens, 1);
    expect(player.removes, 1);
    expect(player.moves, 0);
    expect(playlistReads, 4);
    expect(
      player.state.playlist.medias.map((item) => item.uri),
      original.map((item) => item['uri']),
    );
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.queueIndex, 5000);
    expect(snapshot.position, const Duration(seconds: 17));
    expect(snapshot.path, '/5000');
  });

  test('many repeated queue entries preserve the selected occurrence', () async {
    final original = [
      for (var i = 0; i < 3000; i++)
        {
          'uri': 'https://example.com/repeated.wav',
          'path': '/same',
          'title': '$i',
        },
    ];
    await prepareOne(
      original.first['uri']!,
      '1500',
      path: '/same',
      queue: original,
      queueStartIndex: 1500,
    );
    final result = await bridge.updateQueue(
      'one',
      queue: [...original, original.first],
      queueRevision: 1,
    );
    expect(result.isOk, true, reason: result.errorOrNull);
    final player = players.single;
    expect(player.opens, 1);
    expect(player.adds, 1);
    expect(player.moves, 0);
    expect(player.removes, 0);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.queueIndex, 1500);
    expect(snapshot.title, '1500');
    expect(snapshot.retainedUris, hasLength(3001));
  });

  test('retained current media is removed after advancing to an equal URI', () async {
    await prepareOne('https://example.com/shared.wav', 'old', path: '/old');
    await bridge.setRepeatOne(
      'one',
      false,
      queue: [{ 'uri': 'https://example.com/shared.wav', 'path': '/new', 'title': 'new', }],
    );

    players.single.advance(1);
    await Future<void>.delayed(Duration.zero);
    final snapshot = _singleSession(await bridge.snapshot());

    expect(snapshot.title, 'new');
    expect(snapshot.queueIndex, 0);
    expect(players.single.state.playlist.medias, hasLength(1));
  });

  test('late retained-item advancement cleans cold data without using a disposed player', () async {
    await prepareOne('https://example.com/shared.wav', 'old', path: '/old');
    await bridge.updateQueue(
      'one',
      queue: [{ 'uri': 'https://example.com/shared.wav', 'path': '/new', 'title': 'new', }],
      queueRevision: 1,
    );
    final player = players.single;
    final (gate, started) = _blockPause(player);
    final pausing = bridge.pause('one');
    await started.future;
    player.advance(1);
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    expect((await pausing).isOk, true);
    await bridge.setVolume('one', 1);
    expect(player.disposed, true);
    expect(player.removes, 0);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.title, 'new');
    expect(snapshot.queueIndex, 0);
    expect(snapshot.retainedUris, ['https://example.com/shared.wav']);
    expect(snapshot.processingState, 'idle');
  });

  test('queue edits can retry after a native add fails midway', () async {
    final current = {
      'uri': 'https://example.com/current.wav',
      'title': 'current',
    };
    await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse(current['uri']!),
      title: 'current',
      autoPlay: true,
      queue: [
        current,
        {'uri': 'https://example.com/old-1.wav'},
        {'uri': 'https://example.com/old-2.wav'},
      ],
    );
    final player = players.single;
    player.addError = StateError('add failed');
    final replacement = [current, {'uri': 'https://example.com/next.wav', 'title': 'next'}];
    final failed = await bridge.updateQueue('one', queue: replacement, queueRevision: 1);
    expect(failed.errorCodeOrNull, NativeErrorCode.playerError);
    final snapshot = _singleSession(await bridge.snapshot());
    expect(snapshot.retainedUris, [current['uri']]);
    expect(snapshot.queueIndex, 0);
    expect(player.state.playlist.medias, hasLength(1));

    final retried = await bridge.updateQueue('one', queue: replacement, queueRevision: 1);
    expect(retried.isOk, true, reason: retried.errorOrNull);
    expect(player.state.playlist.medias.map((media) => media.uri), [
      current['uri'],
      replacement.last['uri'],
    ]);
    expect(player.opens, 1);
    expect(bridge.playerForSession('one')!.platform, same(player));
  });

  test('repeat modes map to one native queue without a second player', () async {
    await prepare('one');
    for (final repeatOne in [false, true]) {
      for (final repeatAll in [false, true]) {
        await bridge.setRepeatOne('one', repeatOne, repeatAll: repeatAll);
        expect(
          players.single.state.playlistMode,
          repeatOne
              ? PlaylistMode.single
              : repeatAll
              ? PlaylistMode.loop
              : PlaylistMode.none,
        );
      }
    }
  });

  test('errors retry next candidate and preserve source position', () async {
    await bridge.prepareSession(
      sessionId: 'one',
      title: 'one',
      uri: Uri.parse('https://example.com/bad.wav'),
      autoPlay: true,
      candidateUris: [
        Uri.parse('https://example.com/bad.wav'),
        Uri.parse('https://example.com/good.wav'),
      ],
    );
    await bridge.seek('one', const Duration(seconds: 9));
    players.single.emitError('connection reset');
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await bridge.snapshot();
    expect(players.single.opens, 2);
    expect(players.single.state.playlist.medias.single.uri, 'https://example.com/good.wav');
    players.single.loaded();
    await Future<void>.delayed(Duration.zero);
    await bridge.snapshot();
    expect(players.single.seeks.last, const Duration(seconds: 9));
  });

  test('pause cancels scheduled network retry', () async {
    await prepare('one');
    await bridge.play('one');
    players.single.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    await bridge.pause('one');
    await Future<void>.delayed(const Duration(milliseconds: 550));
    expect(players.single.opens, 1);
  });

  test('native queue advance cancels the previous track retry', () async {
    const first = 'https://example.com/first.wav';
    const next = 'https://example.com/next.wav';
    expect(
      (await bridge.prepareSession(
        sessionId: 'one',
        title: 'one',
        uri: Uri.parse(first),
        autoPlay: true,
        queue: [
          {
            'uri': first,
            'candidateUris': [first, 'https://mirror.example.com/first.wav'],
          },
          {'uri': next},
        ],
      )).isOk,
      isTrue,
    );
    final player = players.single;
    player.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    expect(_singleSession(await bridge.snapshot()).error, 'connection reset');

    player.advance(1);
    await Future<void>.delayed(Duration.zero);
    player.emitPosition(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 550));

    final snapshot = _singleSession(await bridge.snapshot());
    expect(player.opens, 1);
    expect(snapshot.uri, next);
    expect(snapshot.position, const Duration(seconds: 3));
    expect(snapshot.retainedUris, [first, next]);
  });

  test('network recovery timeout releases only the failed session', () async {
    await prepare('one');
    await prepare('two');
    final failed = players.first;
    final otherPlayer = bridge.playerForSession('two');
    final events = <NativePlaybackSnapshot>[];
    final subscription = bridge.snapshots.listen(events.add);
    addTearDown(subscription.cancel);

    failed.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    var snapshot = (await bridge.snapshot()).valueOrNull!.sessions.singleWhere(
      (session) => session.sessionId == 'one',
    );
    expect(snapshot.playWhenReady, isTrue);
    elapsed = const Duration(minutes: 10);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    failed.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    snapshot = (await bridge.snapshot()).valueOrNull!.sessions.singleWhere(
      (session) => session.sessionId == 'one',
    );

    expect(snapshot.playWhenReady, isFalse);
    expect(snapshot.error, 'connection reset');
    expect(bridge.playerForSession('one'), isNull);
    expect(bridge.playerForSession('two'), same(otherPlayer));
    expect(events.lastWhere((event) => event.sessionId == 'one').playWhenReady, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    expect(failed.opens, 2);

    await bridge.play('one');
    final restarted = players.last;
    restarted.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    expect(bridge.playerForSession('one'), isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    expect(restarted.opens, 2);
  });

  test('unrecoverable local error clears playback intent and decoder', () async {
    await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.file('C:/audio/one.wav'),
      title: 'one',
      autoPlay: true,
    );
    await prepare('two');
    final otherPlayer = bridge.playerForSession('two');
    players.first.emitError('file unavailable');
    await Future<void>.delayed(Duration.zero);
    final snapshot = (await bridge.snapshot()).valueOrNull!.sessions
        .singleWhere((session) => session.sessionId == 'one');
    expect(snapshot.playWhenReady, isFalse);
    expect(snapshot.error, 'file unavailable');
    expect(bridge.playerForSession('one'), isNull);
    expect(bridge.playerForSession('two'), same(otherPlayer));
  });

  test('queue replacement rebinds network recovery to the updated queue', () async {
    await prepare('one');
    players.single.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    await queueNext();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(players.single.opens, 2);
    expect(players.single.state.playlist.medias, hasLength(2));
  });

  test('loop queue edit retries candidates from the updated scope', () async {
    await prepare('one');
    players.single.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    final result = await bridge.setRepeatOne(
      'one',
      true,
      queue: [
        {
          'uri': 'https://example.com/one.wav',
          'title': 'one',
          'candidateUris': ['https://example.com/one.wav', 'https://new.example.com/one.wav'],
        },
      ],
    );
    expect(result.isOk, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(players.single.opens, 2);
    expect(players.single.state.playlist.medias.single.uri, 'https://new.example.com/one.wav');
    expect(players.single.state.playlistMode, PlaylistMode.single);
  });

  test('queued edits bind recovery only to the final candidate scope', () async {
    await prepare('one');
    players.single.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    final started = Completer<void>();
    final release = Completer<void>();
    var reads = 0;
    playlistGetter = (player) async {
      if (reads++ == 0) {
        started.complete();
        await release.future;
      }
      return _playlistJson(player);
    };
    List<Map<String, Object?>> scope(String host) => [
      {
        'uri': 'https://example.com/one.wav',
        'title': 'one',
        'candidateUris': ['https://example.com/one.wav', 'https://$host/one.wav'],
      },
    ];
    final first = bridge.updateQueue('one', queue: scope('first.example.com'), queueRevision: 1);
    await started.future;
    final second = bridge.updateQueue('one', queue: scope('final.example.com'), queueRevision: 2);
    release.complete();
    for (final result in await Future.wait([first, second])) {
      expect(result.isOk, isTrue);
    }
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    expect(players.single.opens, 2);
    expect(players.single.state.playlist.medias.single.uri, 'https://final.example.com/one.wav');
  });

  test('invalid queue edit preserves pending network recovery', () async {
    await prepare('one');
    players.single.emitError('connection reset');
    await Future<void>.delayed(Duration.zero);
    expect((await bridge.updateQueue('one', queue: [])).isFailure, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(players.single.opens, 2);
    expect(players.single.state.playlist.medias.single.uri, 'https://example.com/one.wav');
  });

  Future<NativeResult<void>> headphonesOnly(
    bool enabled, {
    String? preferred,
    bool pause = false,
    bool resume = false,
  }) =>
      NativePlaybackRepository(bridge: bridge).setPlaybackBehavior(
        headphonesOnly: enabled,
        audioOutputDeviceId: preferred,
        resumeOnHeadphoneReconnect: resume,
        privatePlayback: false,
        pauseOnAudioDeviceDisconnect: pause,
        requestAudioFocus: false,
        pauseOnTransientAudioFocusLoss: false,
        resumeAfterTransientAudioFocusGain: false,
      );

  test('desktop output list normalizes IDs and rejects malformed responses', () async {
    const channel = MethodChannel('test/windows/audioOutputs');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final service = WindowsDesktopService(channel: channel);
    final entries = [
      for (final device in [speakers, headset])
        {
          'id': device.isDefault ? 'speakers' : device.id,
          'name': device.name,
          'isHeadphone': device.isHeadphone,
          'isDefault': device.isDefault,
        },
    ];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listAudioOutputs');
      return {'ok': true, 'value': entries};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await service.listAudioOutputs(), [speakers, headset]);
    entries.first.remove('isHeadphone');
    await expectLater(service.listAudioOutputs(), throwsStateError);
  });

  Future<_OutputPlayer> startOutputPlayer() async {
    nativeOutput = _OutputPlayer();
    final result = await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.file(r'C:\audio.wav', windows: true),
      title: 'one',
      autoPlay: true,
    );
    expect(result.isOk, isTrue, reason: result.errorOrNull);
    return nativeOutput!;
  }

  for (final outcome in ['cancel', 'switch', 'complete']) {
    test('mpv track stop suspends A-B until matching cancellation ($outcome)', () async {
      playlistGetter = (_) async => '[{"id":1}]';
      final output = await startOutputPlayer();
      final loop = await bridge.setAbLoop(
        'one',
        start: const Duration(seconds: 2),
        end: const Duration(seconds: 5),
      );
      expect(loop.valueOrNull, isTrue);
      final active = {'ab-loop-a': '2.0', 'ab-loop-b': '5.0'};
      final disabled = {'ab-loop-a': 'no', 'ab-loop-b': 'no'};
      expect(output.loopProperties, active);
      final armed = await bridge.setStopAfterCurrentTrack('one', true);
      expect(armed.isOk, isTrue, reason: armed.errorOrNull);
      expect(output.loopProperties, disabled);
      if (outcome == 'switch') {
        expect((await prepareOne('file:///C:/other.wav', 'other')).isOk, isTrue);
      } else if (outcome == 'complete') {
        output.player.emitCompleted();
        await Future<void>.delayed(Duration.zero);
        expect(_singleSession(await bridge.snapshot()).processingState, 'completed');
      }
      final cleared = await bridge.setStopAfterCurrentTrack('one', false);
      expect(cleared.isOk, isTrue, reason: cleared.errorOrNull);
      expect(output.loopProperties, outcome == 'cancel' ? active : disabled);
    });
  }

  test('pins, switches and clears mpv output without restarting playback', () async {
    outputs = [headset, speakers];
    await headphonesOnly(false, preferred: '  ${headset.id} ');
    final player = await startOutputPlayer();
    expect(player.device, headset.id);
    await headphonesOnly(false, preferred: speakers.id);
    expect(player.device, speakers.id);
    await headphonesOnly(false, preferred: '  ');
    expect(player.device, 'auto');
    await headphonesOnly(false, preferred: 'wasapi/missing');
    expect(player.outputs, [headset.id, speakers.id, 'auto', 'wasapi/missing', 'auto']);
    expect(player.state.playing, isTrue);
    expect(player.player.opens, 1);
  });

  test('headphones only validates the preferred endpoint before pinning', () async {
    outputs = [headset, speakers];
    await headphonesOnly(true, preferred: headset.id);
    final player = await startOutputPlayer();
    expect(player.device, headset.id);
    headphoneOutput = 'wasapi/default';
    await headphonesOnly(true, preferred: speakers.id);
    expect(player.device, headphoneOutput);
    expect(player.state.playing, isTrue);
    headphoneOutput = null;
    await headphonesOnly(true, preferred: headset.id);
    await headphonesOnly(true, preferred: speakers.id);
    expect(player.state.playing, isFalse);
    expect(player.outputs, isNot(contains(speakers.id)));
    expect(_singleSession(await bridge.snapshot()).error, headphonesRequired);
  });

  test('default device loss spares an available independent output', () async {
    outputs = [headset];
    await headphonesOnly(false, preferred: headset.id, pause: true);
    await prepare('one');
    expect(await bridge.handleDeviceDisconnected(), isFalse);
    expect(players.single.state.playing, isTrue);
    outputs = [];
    expect(await bridge.handleDeviceDisconnected(), isTrue);
    expect(players.single.state.playing, isFalse);
  });

  test('play revalidates the pin and restores auto when it disappears', () async {
    outputs = [headset];
    await headphonesOnly(false, preferred: headset.id);
    final player = await startOutputPlayer();
    outputs = [speakers];
    expect((await bridge.play('one')).isOk, isTrue);
    expect(player.device, 'auto');
    outputs = [headset];
    expect((await bridge.play('one')).isOk, isTrue);
    expect(player.outputs, [headset.id, 'auto', headset.id]);
  });

  test('reconnecting preferred speakers never resumes headphone-only recovery', () async {
    outputs = [speakers, headset];
    await headphonesOnly(false, preferred: speakers.id, pause: true, resume: true);
    final player = await startOutputPlayer();
    expect(player.device, speakers.id);
    outputs = [headset];
    headphoneOutput = headset.id;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    outputs = [speakers, headset];
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    expect(player.state.playing, isFalse);
    expect(_singleSession(await bridge.snapshot()).playWhenReady, isFalse);
  });

  test('headphones only reconnects via headphones despite preferred speakers', () async {
    outputs = [speakers, headset];
    headphoneOutput = headset.id;
    await headphonesOnly(true, preferred: speakers.id, resume: true);
    final player = await startOutputPlayer();
    expect(player.device, headset.id);
    expect(await bridge.handleDeviceDisconnected(), isFalse);
    expect(player.state.playing, isTrue);
    outputs = [speakers];
    headphoneOutput = null;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    expect(player.player.disposed, isTrue);
    final reconnected = nativeOutput = _OutputPlayer();
    outputs = [speakers, headset];
    headphoneOutput = headset.id;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    expect(reconnected.state.playing, isTrue);
    expect(reconnected.device, headset.id);
  });

  test('reconnect leaves replacement content paused under the same ID', () async {
    await headphonesOnly(false, pause: true, resume: true);
    await prepare('one');
    expect(await bridge.handleDeviceDisconnected(), isTrue);
    final replacement = await bridge.prepareSession(
      sessionId: 'one',
      uri: Uri.parse('https://example.com/replacement.wav'),
      title: 'replacement',
    );
    expect(replacement.isOk, isTrue);
    headphoneOutput = headset.id;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    expect(_singleSession(await bridge.snapshot()).playWhenReady, isFalse);
  });

  test('failed enumeration neither pauses nor unpins an active output', () async {
    outputs = [headset];
    await headphonesOnly(false, preferred: headset.id, pause: true);
    final player = await startOutputPlayer();
    outputs = null;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    expect(await bridge.handleDeviceDisconnected(), isFalse);
    expect(player.state.playing, isTrue);
    expect((await bridge.play('one')).isOk, isTrue);
    expect(player.outputs, [headset.id]);
  });

  test('identical behavior retries a failed output change', () async {
    outputs = [headset];
    await headphonesOnly(false, preferred: headset.id);
    final player = await startOutputPlayer();
    player.rejectAuto = true;
    expect((await headphonesOnly(false)).isFailure, isTrue);
    expect((await headphonesOnly(false)).isFailure, isTrue);
    player.rejectAuto = false;
    expect((await headphonesOnly(false)).isOk, isTrue);
    expect(player.outputs, [headset.id, 'auto', 'auto', 'auto']);
    expect(player.device, 'auto');
  });

  test('custom route loss pauses only until the preferred output returns', () async {
    outputs = [headset, speakers];
    await headphonesOnly(false, preferred: headset.id, pause: true, resume: true);
    await prepare('one');
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    outputs = [speakers];
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    expect(players.last.state.playing, isFalse);
    headphoneOutput = 'wasapi/other';
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    outputs = [headset];
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    expect(players.last.state.playing, isTrue);
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
  });

  test('only disconnect-paused sessions resume at the ten minute boundary', () async {
    await headphonesOnly(false, pause: true, resume: true);
    await prepare('one');
    await prepare('two');
    await prepare('idle', deferred: true);
    expect(await bridge.handleDeviceDisconnected(), isTrue);
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    await bridge.pause('two');
    elapsed = const Duration(minutes: 10);
    headphoneOutput = headset.id;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    final sessions = (await bridge.snapshot()).valueOrNull!.sessions;
    expect(sessions.where((s) => s.playWhenReady).map((s) => s.sessionId), ['one']);
  });

  for (final action in ['expire', 'disable', 'pauseAll', 'stop', 'remove', 'clear', 'play']) {
    test('reconnect cannot override $action', () async {
      await headphonesOnly(false, pause: true, resume: true);
      await prepare('one');
      expect(await bridge.handleDeviceDisconnected(), isTrue);
      switch (action) {
        case 'expire':
          elapsed = const Duration(minutes: 10, milliseconds: 1);
        case 'disable':
          await headphonesOnly(false, pause: true);
          await headphonesOnly(false, pause: true, resume: true);
        case 'pauseAll':
          await bridge.pauseAll();
        case 'stop':
          await bridge.stop('one');
        case 'remove':
          await bridge.removeSession('one');
          await prepare('one', deferred: true);
        case 'clear':
          await bridge.clearAll();
          await prepare('one', deferred: true);
        case 'play':
          await bridge.play('one');
      }
      headphoneOutput = headset.id;
      expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
      expect(_singleSession(await bridge.snapshot()).playWhenReady, action == 'play');
    });
  }

  test('headphones only blocks speakers, resumes manually and overrides continue', () async {
    await prepare('one', deferred: true);
    expect((await headphonesOnly(true)).isOk, isTrue);
    expect((await bridge.play('one')).errorOrNull, headphonesRequired);
    expect(players.single.plays, 0);
    expect(_singleSession(await bridge.snapshot()).playWhenReady, isFalse);
    headphoneOutput = 'wasapi/headphones';
    expect((await bridge.play('one')).isOk, isTrue);
    expect(players.last.state.playing, isTrue);
    headphoneOutput = null;
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isTrue);
    expect(players.last.state.playing, isFalse);
    expect((await bridge.play('one')).errorOrNull, headphonesRequired);
    await headphonesOnly(false);
    expect((await bridge.play('one')).isOk, isTrue);
    expect(await bridge.handleDeviceDisconnected(routeChanged: true), isFalse);
    expect(players.last.state.playing, isTrue);
  });

  test('enabling headphones only stops all active speaker sessions', () async {
    await prepare('one');
    await prepare('two');
    expect((await headphonesOnly(true)).isOk, isTrue);
    expect(players.every((player) => !player.state.playing), isTrue);
    final sessions = (await bridge.snapshot()).valueOrNull!.sessions;
    expect(sessions.every((session) => !session.playWhenReady), isTrue);
    expect(sessions.every((session) => session.error == headphonesRequired), isTrue);
  });

  test('device disconnect follows the configured preference', () async {
    final repository = NativePlaybackRepository(bridge: bridge);
    await prepare('one');
    await bridge.play('one');
    await bridge.setPlaybackBehavior(
      headphonesOnly: false,
      privatePlayback: false,
      pauseOnAudioDeviceDisconnect: false,
      requestAudioFocus: false,
      pauseOnTransientAudioFocusLoss: false,
      resumeAfterTransientAudioFocusGain: false,
    );
    expect(await repository.handleDeviceDisconnected(), false);
    expect(players.single.state.playing, true);
    await bridge.setPlaybackBehavior(
      headphonesOnly: false,
      privatePlayback: false,
      pauseOnAudioDeviceDisconnect: true,
      requestAudioFocus: false,
      pauseOnTransientAudioFocusLoss: false,
      resumeAfterTransientAudioFocusGain: false,
    );
    expect(await repository.handleDeviceDisconnected(), true);
    expect(players.single.state.playing, false);
  });

  test('invalid transport arguments fail without creating a player', () async {
    final missing = await bridge.play('missing');
    expect(missing.errorCodeOrNull, NativeErrorCode.invalidArgument);
    final invalid = await bridge.prepareSession(
      sessionId: '',
      title: 'one',
      uri: Uri.parse('file:///one.wav'),
    );
    expect(invalid.errorCodeOrNull, NativeErrorCode.invalidArgument);
    expect(players, isEmpty);
  });

  test('removing session closes player and empties retained URI snapshot', () async {
    await prepare('one');
    await bridge.removeSession('one');
    expect(players.single.disposed, true);
    expect(bridge.playerForSession('one'), isNull);
    expect((await bridge.snapshot()).valueOrNull!.sessions, isEmpty);
  });

  test('pitch compensation stays within one safe tempo stage', () {
    for (final (pitch, rate, tempo) in [(0.5, 24000, 2.0), (2.0, 96000, 0.5)]) {
      final filter = windowsAudioFilter(NativeAudioEffects(
        channelSwapEnabled: false,
        state: AudioEffectsState(pitch: pitch),
      ));
      expect(filter, contains('aresample=48000,asetrate=$rate,aresample=48000,atempo=$tempo'));
    }
  });

  test('mono precedes balance and orbit, limiter is last without makeup gain', () {
    final effects = NativeAudioEffects(
      channelSwapEnabled: true,
      state: AudioEffectsState(
        stereoWidth: 0,
        panning: 0.5,
        autoOrbitEnabled: true,
        peakLimiterEnabled: true,
        frontBack: 0.5,
      ),
    );
    for (final path in [null, 'front.wav']) {
      final filter = windowsAudioFilter(effects, spatialImpulsePath: path);
      expect(filter, contains('c0=0.5*c0+0.5*c1|c1=0.5*c0+0.5*c1'));
      expect(filter, contains('apulsator=mode=sine:hz=0.0625:amount=0.65,alimiter='));
      expect(filter, contains('attack=5:release=50:asc=0:level=0'));
    }
  });

  test('audio filters compose EQ normalization denoise and channel balance', () {
    expect(windowsEqCapabilities.minGainDb, -18);
    expect(windowsEqCapabilities.maxGainDb, 18);
    final filter = windowsAudioFilter(
      NativeAudioEffects(
        channelSwapEnabled: true,
        state: AudioEffectsState(
          eqEnabled: true,
          eqBandLevels: {1000: 3},
          noiseReductionEnabled: true,
          volumeNormalizationEnabled: true,
          panning: 0.5,
        ),
      ),
    );
    expect(filter, contains('afftdn=nf=-25'));
    expect(filter, contains('equalizer=f=1000:t=o:w=1:g=3.0'));
    expect(
      windowsAudioFilter(
        NativeAudioEffects(
          channelSwapEnabled: false,
          state: AudioEffectsState(eqEnabled: true, eqBandLevels: {1000: 18, 3000: -18}),
        ),
      ),
      allOf(contains('g=18.0'), contains('g=-18.0')),
    );
    expect(filter, contains('dynaudnorm'));
    expect(filter, contains('pan=args=stereo|c0=0.5*c1|c1=1.0*c0'));
    expect(
      windowsAudioFilter(
        NativeAudioEffects(state: AudioEffectsState.flat, channelSwapEnabled: false),
      ),
      '',
    );
  });

  test(
    'paused seek emits updated snapshot and restoreNativeQueue preserves retainedCurrentIndex',
    () async {
      final emitted = <NativePlaybackSnapshot>[];
      final sub = bridge.snapshots.listen(emitted.add);
      addTearDown(sub.cancel);
      await prepare('one');
      final player = players.single;
      player.loaded();
      await bridge.pause('one');
      emitted.clear();

      await bridge.seek('one', const Duration(seconds: 15));
      await Future<void>.delayed(Duration.zero);
      expect(emitted.any((s) => s.position == const Duration(seconds: 15)), isTrue);

      await bridge.prepareSession(
        sessionId: 'two',
        uri: Uri.parse('https://example.com/a.mp4'),
        title: 'a',
        autoPlay: true,
        queue: [
          {'uri': 'https://example.com/a.mp4', 'title': 'a'},
          {'uri': 'https://example.com/b.mp4', 'title': 'b'},
        ],
      );
      players.last.loaded();
      await bridge.updateQueue(
        'two',
        queue: [{'uri': 'https://example.com/b.mp4', 'title': 'b'}],
        queueRevision: 1,
      );
      expect(
        (await bridge.snapshot()).valueOrNull!.sessions.last.retainedUris,
        ['https://example.com/a.mp4', 'https://example.com/b.mp4'],
      );
      await bridge.setStopAfterCurrentTrack('two', true);
      await bridge.setStopAfterCurrentTrack('two', false);
      players.last.advance(1);
      await Future<void>.delayed(Duration.zero);
      await bridge.setVolume('two', 1);
      expect(
        (await bridge.snapshot()).valueOrNull!.sessions.last.retainedUris,
        ['https://example.com/b.mp4'],
      );
    },
  );

  group('Windows same-queue jump fast path and delayed audio idle release', () {
    test('switching tracks within the same queue uses jump without reopening libmpv', () async {
      final database = await AppRuntimeTestFixture.installSharedDatabase();
      final graph = createTestRuntimeGraph(
        nativePlaybackRepository: NativePlaybackRepository(bridge: bridge),
      );
      addTearDown(() async {
        await graph.runtime.dispose();
        await AppRuntimeTestFixture.disposeSharedDatabase(database);
      });
      await graph.runtime.start();
      final tracks = [
        for (var i = 0; i < 4; i++)
          testMusicTrack(
            name: 'Track $i',
            path: 'https://example.com/track-$i.wav',
            groupKey: 'jump-album',
            groupTitle: 'Jump album',
          ),
      ];
      graph.library.addTracks(tracks, persist: false);
      final session = graph.playback.createTrackSession(tracks.first, customQueueTracks: tracks);

      await graph.playback.toggleSessionPlayPause(session.id);
      final player = players.single;
      expect(player.opens, 1);
      expect(player.jumps, 0);
      expect(playlistReads, 1);
      expect(player.state.playlist.index, 0);

      await graph.playback.seekSessionToNext(session.id);
      expect(players, hasLength(1));
      expect(player.disposed, isFalse);
      expect(player.opens, 1);
      expect(player.jumps, 1);
      expect(playlistReads, 1);
      expect(player.state.playlist.index, 1);
      expect(player.state.playing, isTrue);

      await graph.playback.switchSessionQueueTrack(session.id, 3);
      expect(players, hasLength(1));
      expect(player.opens, 1);
      expect(player.jumps, 2);
      expect(playlistReads, 1);
      expect(player.state.playlist.index, 3);
      expect(player.state.playing, isTrue);
    });

    test(
      'shuffled same-queue switch jumps to the shuffled physical entry without reopening',
      () async {
        configureNextPlayer = (player) => player.reorderOnShuffle = true;
        final queue = [
          for (final name in ['a', 'b', 'c'])
            <String, Object?>{'uri': 'https://example.com/$name.wav', 'path': name, 'title': name},
        ];
        expect(
          (await bridge.prepareSession(
            sessionId: 'shuffled',
            uri: Uri.parse(queue[0]['uri'] as String),
            title: 'a',
            queue: queue,
            queueStartIndex: 0,
            shuffle: true,
            autoPlay: true,
          )).isOk,
          isTrue,
        );
        final player = players.single;
        expect(player.opens, 1);
        expect(player.jumps, 0);

        expect(
          (await bridge.prepareSession(
            sessionId: 'shuffled',
            uri: Uri.parse(queue[2]['uri'] as String),
            title: 'c',
            queue: queue,
            queueStartIndex: 2,
            shuffle: true,
            autoPlay: true,
          )).isOk,
          isTrue,
        );
        expect(players, hasLength(1));
        expect(player.opens, 1);
        expect(player.jumps, 1);
        expect(player.state.playlist.medias[player.state.playlist.index].uri, queue[2]['uri']);
      },
    );

    test(
      'paused audio retains libmpv during idle window, resumes instantly, and releases on timeout',
      () async {
        expect(WindowsPlaybackBridge.defaultIdleReleaseDelay, const Duration(seconds: 45));
        final delayedPlayers = <_Player>[];
        final delayedBridge = WindowsPlaybackBridge(
          idleReleaseDelay: const Duration(milliseconds: 90),
          readNativePlaylist: (player) async => _playlistJson(player),
          createPlayer: () {
            final platform = _Player();
            delayedPlayers.add(platform);
            return Player(platformPlayer: platform);
          },
        )..startListening();
        addTearDown(delayedBridge.dispose);

        await delayedBridge.prepareSession(
          sessionId: 'audio',
          uri: Uri.parse('https://example.com/audio.wav'),
          title: 'Audio',
          autoPlay: true,
        );
        final first = delayedPlayers.single;
        first.loaded();
        await delayedBridge.seek('audio', const Duration(seconds: 18));
        await delayedBridge.setTemporarySpeed('audio', 2);

        final paused = await delayedBridge.pause('audio');
        expect(paused.isOk, isTrue);
        expect(paused.valueOrNull!.playing, isFalse);
        expect(paused.valueOrNull!.playWhenReady, isFalse);
        expect(paused.valueOrNull!.processingState, 'ready');
        expect(first.disposed, isFalse);
        expect(first.state.rate, 1);
        expect(delayedBridge.playerForSession('audio'), isNotNull);

        // Resume before the idle window expires reuses the live player and cancels release.
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect((await delayedBridge.play('audio')).isOk, isTrue);
        expect(delayedPlayers, hasLength(1));
        expect(first.opens, 1);
        expect(first.state.playing, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(first.disposed, isFalse);
        expect(first.state.playing, isTrue);

        // Pause again and allow the idle release timer to reclaim libmpv.
        expect((await delayedBridge.pause('audio')).isOk, isTrue);
        expect(first.disposed, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 140));
        expect(first.disposed, isTrue);
        expect(delayedBridge.playerForSession('audio'), isNull);
        final idleSnapshot = (await delayedBridge.snapshot()).valueOrNull!.sessions.single;
        expect(idleSnapshot.processingState, 'idle');
        expect(idleSnapshot.position, const Duration(seconds: 18));
        expect(idleSnapshot.duration, const Duration(minutes: 5));

        // Cold resume recreates libmpv and restores saved position.
        expect((await delayedBridge.play('audio')).isOk, isTrue);
        expect(delayedPlayers, hasLength(2));
        final reopened = delayedPlayers.last;
        reopened.loaded();
        await Future<void>.delayed(Duration.zero);
        await delayedBridge.snapshot();
        expect(reopened.seeks, [const Duration(seconds: 18)]);
        expect(reopened.state.playing, isTrue);
      },
    );

    test(
      'paused track switch stops old retained audio player so idle timer cannot revert track',
      () async {
        final delayedPlayers = <_Player>[];
        final delayedBridge = WindowsPlaybackBridge(
          idleReleaseDelay: const Duration(milliseconds: 70),
          readNativePlaylist: (player) async => _playlistJson(player),
          createPlayer: () {
            final platform = _Player();
            delayedPlayers.add(platform);
            return Player(platformPlayer: platform);
          },
        )..startListening();
        final database = await AppRuntimeTestFixture.installSharedDatabase();
        final graph = createTestRuntimeGraph(
          nativePlaybackRepository: NativePlaybackRepository(bridge: delayedBridge),
        );
        addTearDown(() async {
          await graph.runtime.dispose();
          await AppRuntimeTestFixture.disposeSharedDatabase(database);
        });
        await graph.runtime.start();
        final tracks = [
          testMusicTrack(
            name: 'First',
            path: 'https://example.com/first.wav',
            groupKey: 'g',
            groupTitle: 'G',
          ),
          testMusicTrack(
            name: 'Second',
            path: 'https://example.com/second.wav',
            groupKey: 'g',
            groupTitle: 'G',
          ),
        ];
        graph.library.addTracks(tracks, persist: false);
        final session = graph.playback.createTrackSession(tracks.first, customQueueTracks: tracks);

        await graph.playback.toggleSessionPlayPause(session.id);
        final player = delayedPlayers.single;
        player.loaded();
        await graph.playback.toggleSessionPlayPause(session.id);
        expect(player.disposed, isFalse);

        await graph.playback.switchSessionQueueTrack(session.id, 1);
        expect(session.currentTrackPath, tracks[1].path);
        expect(session.currentQueueIndex, 1);
        expect(player.disposed, isTrue);

        // Waiting past idleReleaseDelay must not revert currentTrackPath to track 0.
        await Future<void>.delayed(const Duration(milliseconds: 110));
        expect(session.currentTrackPath, tracks[1].path);
        expect(session.currentQueueIndex, 1);
      },
    );

    test(
      'rejected queue reuse on paused session does not mutate playWhenReady or cancel idle release',
      () async {
        final delayedPlayers = <_Player>[];
        final delayedBridge = WindowsPlaybackBridge(
          idleReleaseDelay: const Duration(milliseconds: 90),
          readNativePlaylist: (player) async => _playlistJson(player),
          createPlayer: () {
            final platform = _Player();
            delayedPlayers.add(platform);
            return Player(platformPlayer: platform);
          },
        )..startListening();
        addTearDown(delayedBridge.dispose);

        await delayedBridge.prepareSession(
          sessionId: 'reuse-reject',
          uri: Uri.parse('https://example.com/a.wav'),
          path: 'a',
          title: 'A',
          queue: const [
            {'uri': 'https://example.com/a.wav', 'path': 'a', 'title': 'A'},
            {'uri': 'https://example.com/b.wav', 'path': 'b', 'title': 'B'},
          ],
          queueStartIndex: 0,
          autoPlay: true,
        );
        final player = delayedPlayers.single;
        player.loaded();
        expect((await delayedBridge.pause('reuse-reject')).isOk, isTrue);

        // Request an invalid reuse (mismatched track URI) with autoPlay: true.
        final rejected = await delayedBridge.prepareSession(
          sessionId: 'reuse-reject',
          uri: Uri.parse('https://example.com/wrong.wav'),
          path: 'wrong',
          title: 'Wrong',
          queueStartIndex: 1,
          autoPlay: true,
          reuseExistingQueue: true,
        );
        expect(rejected.isFailure, isTrue);
        expect(
          (rejected as NativeFailure<NativePlaybackSnapshot>).code,
          nativePlaybackQueueResyncRequiredCode,
        );

        // Paused session must remain paused with playWhenReady=false and keep
        // its idle release timer active.
        final snap = _singleSession(await delayedBridge.snapshot());
        expect(snap.playing, isFalse);
        expect(snap.playWhenReady, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 140));
        expect(player.disposed, isTrue);
      },
    );

    test(
      'queued autoPlay=false queue reuse preserves a newer play() command',
      () async {
        final queue = [
          for (final name in ['a', 'b'])
            <String, Object?>{
              'uri': 'https://example.com/$name.wav',
              'path': name,
              'title': name,
            },
        ];
        expect(
          (await bridge.prepareSession(
            sessionId: 'reuse-play',
            uri: Uri.parse(queue[0]['uri'] as String),
            path: 'a',
            title: 'a',
            queue: queue,
            queueStartIndex: 0,
            autoPlay: true,
          )).isOk,
          isTrue,
        );
        final player = players.single;
        player.loaded();
        final (pauseGate, pauseStarted) = _blockPause(player);
        final pauseFuture = bridge.pause('reuse-play');
        await pauseStarted.future;

        // Queue an autoPlay=false reuse behind the blocked pause, then issue a newer play().
        final reuseFuture = bridge.prepareSession(
          sessionId: 'reuse-play',
          uri: Uri.parse(queue[1]['uri'] as String),
          path: 'b',
          title: 'b',
          queueStartIndex: 1,
          reuseExistingQueue: true,
        );
        final playFuture = bridge.play('reuse-play');

        pauseGate.complete();
        await Future.wait([pauseFuture, reuseFuture, playFuture]);

        final snap = _singleSession(await bridge.snapshot());
        expect(snap.uri, queue[1]['uri']);
        expect(snap.playing, isTrue);
        expect(snap.playWhenReady, isTrue);
      },
    );

    test(
      'queued autoPlay=true queue reuse does not override a newer stop() command',
      () async {
        final queue = [
          for (final name in ['a', 'b'])
            <String, Object?>{
              'uri': 'https://example.com/$name.wav',
              'path': name,
              'title': name,
            },
        ];
        expect(
          (await bridge.prepareSession(
            sessionId: 'reuse-stop',
            uri: Uri.parse(queue[0]['uri'] as String),
            path: 'a',
            title: 'a',
            queue: queue,
            queueStartIndex: 0,
            autoPlay: true,
          )).isOk,
          isTrue,
        );
        final player = players.single;
        player.loaded();
        final (pauseGate, pauseStarted) = _blockPause(player);
        final pauseFuture = bridge.pause('reuse-stop');
        await pauseStarted.future;

        final reuseFuture = bridge.prepareSession(
          sessionId: 'reuse-stop',
          uri: Uri.parse(queue[1]['uri'] as String),
          path: 'b',
          title: 'b',
          queueStartIndex: 1,
          autoPlay: true,
          reuseExistingQueue: true,
        );
        final stopFuture = bridge.stop('reuse-stop');

        pauseGate.complete();
        await Future.wait([pauseFuture, reuseFuture, stopFuture]);

        final snap = _singleSession(await bridge.snapshot());
        expect(snap.playing, isFalse);
        expect(snap.playWhenReady, isFalse);
      },
    );
  });
}

class _RestoredSessionRepository extends TestPersistenceRepository {
  _RestoredSessionRepository(this.tracks);
  final List<MusicTrack> tracks;
  @override
  Future<List<PersistedPlaybackSession>> loadAllSessions() async => [
    for (final track in tracks)
      PersistedPlaybackSession(
        id: track.displayName,
        trackPath: track.path,
        loopModeIndex: 0,
        volume: 1,
        positionMs: 1000,
        durationMs: 300000,
        customQueueTracks: [track],
        channelSwapEnabled: false,
        sortOrder: 0,
      ),
  ];
}

String _playlistJson(Player player) => jsonEncode([
  for (final media in player.state.playlist.medias)
    {'id': mockMediaId(media), 'filename': media.uri},
]);

NativePlaybackSnapshot _singleSession(
  NativeResult<NativePlaybackBundleSnapshot> result,
) => result.valueOrNull!.sessions.single;

(Completer<void>, Completer<void>) _blockPause(_Player player) {
  final gate = Completer<void>();
  final started = Completer<void>();
  player.pauseGate = gate;
  player.pauseStarted = started;
  addTearDown(() {
    if (!gate.isCompleted) gate.complete();
  });
  return (gate, started);
}
