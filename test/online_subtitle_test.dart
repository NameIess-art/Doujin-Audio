import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:doujin_audio/app/application/asmr_download_subtitles.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/application/asmr_work_content_mapping.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_download.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/subtitle_ai_engine.dart';
import 'package:doujin_audio/features/player/application/subtitle_generation.dart';
import 'package:doujin_audio/features/player/domain/online_subtitle_store.dart';
import 'package:doujin_audio/features/player/domain/playback_track_cache.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_online_subtitle_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const cue = SubtitleCue(
  start: Duration(seconds: 1),
  end: Duration(seconds: 2),
  text: 'edited',
);
const draft = SubtitleDraft(
  kind: SubtitleDraftKind.transcription,
  sourceLanguage: 'ja',
  cues: [cue],
);

class _Cache implements PlaybackTrackCache {
  final result = Completer<String?>();
  String? owner;
  @override
  Future<String?> cacheTrack(
    MusicTrack track, {
    String? playedPath,
    String? ownerId,
  }) {
    owner = ownerId;
    return result.future;
  }

  @override
  void releaseOwner(String ownerId) {
    expect(ownerId, owner);
    owner = null;
  }

  @override
  Future<void> dispose() async {}
}

class _Engine extends SubtitleAiEngine {
  @override
  Future<SubtitleDraft?> prepareScript(
    String trackPath,
    String scriptPath, {
    SubtitleProgressCallback? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) async {
    expect(trackPath, 'cached.m4a');
    expect(await File(scriptPath).readAsString(), '台本');
    return const SubtitleDraft(
      kind: SubtitleDraftKind.script,
      sourceLanguage: 'ja',
      cues: [cue],
    );
  }

  @override
  Future<SubtitleDraft?> prepareTranscription(
    String trackPath, {
    String? language,
    SubtitleProgressCallback? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) async {
    expect(trackPath, 'cached.m4a');
    return draft;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Database db;
  late AppDatabase app;
  late Map<String, Object?> metadata;
  const audio = 'https://one.test/audio.mp3?token=1';
  const mirror = 'https://two.test/audio.mp3?token=2';
  const srt = '1\n00:00:01,000 --> 00:00:02,000\noriginal\n';
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppCacheService.scheduledEnforceEnabled = false;
    root = await Directory.systemTemp.createTemp('subtitles test ');
    db = await SqliteDatabase.open(inMemoryDatabasePath);
    await AppDatabase.createSchemaForTest(db);
    app = AppDatabase.test(db);
    metadata = {'id': 100, 'trackStableKey': 'hash:abc'};
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
    AppCacheService.resetForTest();
  });
  PlaybackSubtitleService service({
    PlaybackTrackCache? cache,
    AppDatabase? database,
    String? originalUrl,
  }) {
    final s = PlaybackSubtitleService(
      trackResolver: (url) => MusicTrack(
        path: originalUrl ?? url,
        displayName: 'track',
        groupKey: 'work',
        groupTitle: 'work',
        groupSubtitle: '',
        isSingle: false,
        remoteMetadataKind: originalUrl == null ? 'asmr.one' : 'jp-asmr',
        remoteMetadata: metadata,
      ),
      onlineStore: SqliteOnlineSubtitleStore(database ?? app),
      audioCache: cache,
      aiEngine: _Engine(),
      subtitlesDirectoryResolver: () async =>
          Directory(p.join(root.path, '字幕')),
      remoteSubtitlesDirectoryResolver: () async =>
          Directory(p.join(root.path, 'cache')),
    );
    addTearDown(s.dispose);
    return s;
  }

  for (final conflict in [false, true]) {
    test(
      'download exports saved subtitles before completion, conflict=$conflict',
      () async {
        final previous = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previous);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          request.response.contentLength = 3;
          request.response.add([1, 2, 3]);
          unawaited(request.response.close());
        });
        final work = AsmrWork.fromJson(const {'id': 42, 'title': '作品'});
        final node = AsmrTrackFile.fromJson({
          'type': 'audio',
          'title': '第 1 话.mp3',
          'size': 3,
          if (conflict) 'hash': 'abc',
          'mediaDownloadUrl': 'http://127.0.0.1:${server.port}/song.mp3',
        }, parentPath: 'japaneseasmr.com/Disc 1');
        final track = flattenAsmrPlayableTracks(work, [node]).single;
        final store = SqliteOnlineSubtitleStore(app);
        final playback = PlaybackSubtitleService(
          trackResolver: (_) => track,
          onlineStore: store,
          subtitlesDirectoryResolver: () async =>
              Directory(p.join(root.path, '字幕')),
        );
        addTearDown(playback.dispose);
        final source = await File(
          p.join(root.path, 'source.srt'),
        ).writeAsString(srt);
        await playback.importSubtitle(track.path, source.path);
        await playback.saveDraft(track.path, draft);
        final directory = await Directory(
          p.join(root.path, '作品', 'Disc 1'),
        ).create(recursive: true);
        final primary = File(p.join(directory.path, '第 1 话.srt'));
        if (conflict) await primary.writeAsString('local');
        for (var i = 0; i < 2; i++) {
          final manager = AsmrDownloadManager(
            persistTasks: false,
            subtitles: (task) => downloadSubtitlesForTask(task, store),
          );
          addTearDown(manager.shutdown);
          final done = manager.completedTasks.first;
          await manager.startDownload(
            work: work,
            selectedRoots: [node],
            destinationRoot: root.path,
            conflictPolicy: AsmrDownloadConflictPolicy.skip,
            saveMetadata: false,
            saveCover: false,
            customWorkFolderName: '作品',
          );
          await done.timeout(
            const Duration(seconds: 5),
            onTimeout: () {
              throw StateError(
                'Download failed: ${manager.getTask(work.workKey)?.error}',
              );
            },
          );
          final files = await findSubtitleFilesForAudio(
            p.join(directory.path, '第 1 话.mp3'),
          );
          expect(files, hasLength(conflict ? 3 : 2));
          expect(files.first.path, primary.path);
          final contents = await Future.wait(
            files.map((file) => file.readAsString()),
          );
          expect(contents.first, conflict ? 'local' : contains('edited'));
          expect(contents, contains(srt));
          expect(contents.any((text) => text.contains('edited')), isTrue);
          if (!conflict && i == 0) {
            final offline = PlaybackSubtitleService(trackResolver: (_) => null);
            addTearDown(offline.dispose);
            final loaded = await offline.load(
              p.join(directory.path, '第 1 话.mp3'),
            );
            expect(loaded?.cues.single.text, 'edited');
          }
        }
      },
    );
  }

  test('cached online chapter shares imports and offsets with its URL', () async {
    const chapter = 'https://one.test/list.m3u8#eara-chapter=5000,9000';
    const other = 'https://one.test/list.m3u8#eara-chapter=9000,12000';
    final cached = p.join(root.path, 'asmr_playback_cache', 'v3-audio.m4a');
    final s = service(originalUrl: chapter);
    expect(s.canEditSubtitle(cached), isTrue);
    final source = await File(p.join(root.path, 'source.srt')).writeAsString(srt);
    final saved = (await s.importSubtitle(cached, source.path))!;
    expect(await source.exists(), isTrue);
    expect(s.trackSync(chapter)?.sourcePath, saved.sourcePath);
    await s.setTrackOffset(cached, const Duration(milliseconds: 175));
    await s.shutdown();
    final restored = service(originalUrl: chapter);
    expect((await restored.load(chapter))?.offset.inMilliseconds, 175);
    expect((await restored.availableSubtitleFiles(cached)).single.sourcePath, saved.sourcePath);
    expect(await service(originalUrl: other).load(other), isNull);
  });

  test(
    'copy, edit, switch and restore on another mirror from a snapshot',
    () async {
      final s = service();
      final source = await File(
        p.join(root.path, 'source.srt'),
      ).writeAsString(srt);
      final imported = (await s.importSubtitle(audio, source.path))!;
      expect(await source.readAsString(), srt);
      final edited = await s.saveEditedSubtitle(audio, [cue], source: imported);
      expect(edited.sourcePath, isNot(imported.sourcePath));
      expect(await File(imported.sourcePath).readAsString(), srt);
      await s.saveEditedSubtitle(audio, [cue], source: edited);
      expect(await s.availableSubtitleFiles(audio), hasLength(2));
      await s.setTrackOffset(audio, const Duration(milliseconds: -230));
      await s.shutdown();
      final snapshot = await app.createPortableSnapshot(
        p.join(root.path, 'snapshot.db'),
      );
      await File(edited.sourcePath).delete();
      final restored = await SqliteDatabase.open(snapshot.path);
      addTearDown(restored.close);
      final other = service(database: AppDatabase.test(restored));
      final result = (await other.load(mirror))!;
      expect(result.cues.single.text, 'edited');
      expect(result.offset.inMilliseconds, -230);
      expect(await File(result.sourcePath).exists(), isTrue);
      await other.selectSubtitleFile(mirror, imported.sourcePath);
      expect(other.trackSync(mirror)?.cues.single.text, 'original');
      expect(
        await other.selectSubtitleFile(mirror, edited.sourcePath),
        isA<SubtitleTrack>(),
      );
      metadata = {...metadata, 'id': 101};
      expect(await other.load(mirror), isNull);
    },
  );
  test(
    'online choices do not download until selected and original survives edits',
    () async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((req) async {
        requests++;
        req.response.write(srt.replaceFirst('original', req.uri.path));
        await req.response.close();
      });
      final host = 'http://127.0.0.1:${server.port}';
      metadata.addAll({
        'subtitleUrl': '$host/main.srt',
        'availableSubtitles': [
          {'url': '$host/other.srt', 'name': 'other.srt'},
        ],
      });
      final s = service();
      final choices = await s.availableSubtitleFiles(audio);
      expect(requests, 0);
      expect(choices, hasLength(2));
      final selected = await s.selectSubtitleFile(
        audio,
        choices.last.sourcePath,
      );
      expect(selected.cues.single.text, '/other.srt');
      expect((await service().load(audio))?.cues.single.text, '/other.srt');
      final edited = await s.saveEditedSubtitle(audio, [cue], source: selected);
      expect(
        await File(selected.sourcePath).readAsString(),
        contains('/other.srt'),
      );
      await Directory(p.join(root.path, 'cache')).delete(recursive: true);
      expect((await service().load(audio))?.sourcePath, edited.sourcePath);
      expect(
        (await s.selectSubtitleFile(audio, 'original')).cues.single.text,
        '/main.srt',
      );
      expect((await service().load(audio))?.cues.single.text, '/main.srt');
    },
  );
  test(
    'chapter boundaries isolate generated subtitles and cancellation releases the cache owner',
    () async {
      final cache = _Cache()..result.complete('cached.m4a');
      final s = service(cache: cache);
      const first = 'https://one.test/list.m3u8#eara-chapter=0,3000';
      const second = 'https://one.test/list.m3u8#eara-chapter=3000,6000';
      final generated = await s.prepareTranscriptionSubtitle(first);
      expect(cache.owner, isNull);
      await s.saveDraft(first, generated!);
      expect(await service().load(second), isNull);
      expect((await service().load(first))?.cues.single.text, 'edited');
      final pending = _Cache();
      final cancel = Completer<void>();
      final job = service(
        cache: pending,
      ).prepareTranscriptionSubtitle(second, cancellation: cancel.future);
      cancel.complete();
      await expectLater(job, throwsA(isA<SubtitleTaskCancelled>()));
      expect(pending.owner, isNull);
    },
  );
  test(
    'remote script is staged temporarily and translations remain selectable',
    () async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.add(utf8.encode('台本'));
        await req.response.close();
      });
      final script = 'http://127.0.0.1:${server.port}/script.md';
      metadata['availableScripts'] = [
        {'name': 'script.md', 'path': 'text/script.md', 'url': script},
      ];
      final s = service(cache: _Cache()..result.complete('cached.m4a'));
      final matched = await s.prepareScriptSubtitle(
        audio,
        s.onlineScripts(audio).single.path,
      );
      final saved = await s.saveDraft(audio, matched!);
      expect(
        await Directory(p.join(root.path, 'cache')).list().isEmpty,
        isTrue,
      );
      await s.saveDraft(
        audio,
        const SubtitleDraft(
          kind: SubtitleDraftKind.translation,
          sourceLanguage: 'ja',
          targetLanguage: 'en',
          cues: [cue],
        ),
      );
      expect(await s.availableSubtitleFiles(audio), hasLength(2));
      expect(
        (await service().load(mirror))?.sourcePath,
        isNot(saved.sourcePath),
      );
    },
  );

  test(
    'legacy selection and offset migrate once, leaving unrelated preferences intact',
    () async {
      final folder = await Directory(p.join(root.path, '字幕')).create();
      final file = await File(
        p.join(folder.path, 'legacy.srt'),
      ).writeAsString(srt);
      SharedPreferences.setMockInitialValues({
        'subtitle_custom_paths': ['$audio|${file.path}', 'local.mp3|local.srt'],
        'subtitle_track_offsets': ['$audio|125', 'local.mp3|70'],
      });
      final first = service();
      expect((await first.load(audio))?.offset.inMilliseconds, 125);
      final restored = service();
      expect((await restored.load(mirror))?.cues.single.text, 'original');
      expect(restored.getOffset('local.mp3').inMilliseconds, 70);
      expect(restored.customPathFor('local.mp3'), 'local.srt');
      expect(await file.exists(), isTrue);
    },
  );

  test('selected online variant follows URL changes without restarting', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.write(srt.replaceFirst('original', request.uri.path));
      await request.response.close();
    });
    final host = 'http://127.0.0.1:${server.port}';
    void update(String name) {
      metadata = {
        ...metadata,
        'subtitleUrl': '$host/main.srt',
        'availableSubtitles': [
          {'url': '$host/$name.srt', 'name': 'other.srt', 'path': 'ja/other.srt'},
        ],
      };
    }
    update('first');
    final s = service();
    final choice = (await s.availableSubtitleFiles(audio)).last;
    await s.selectSubtitleFile(audio, choice.sourcePath);
    expect(s.trackSync(audio)?.cues.single.text, '/first.srt');
    update('second');
    expect((await s.load(audio))?.cues.single.text, '/second.srt');
  });

  test('changing a cached track during import cannot move the source beside cached audio', () async {
    const chapter = 'https://one.test/work.m3u8#eara-chapter=5000,9000';
    final cached = p.join(root.path, 'v3-cached.m4a');
    final s = service(originalUrl: chapter);
    final file = await File(p.join(root.path, 'import.srt')).writeAsString(srt);
    final importing = s.importSubtitle(cached, file.path);
    metadata = {...metadata, 'trackStableKey': 'hash:different'};
    expect(await importing, isNull);
    expect(await file.readAsString(), srt);
    expect(await s.availableSubtitleFiles(cached), isEmpty);
  });

  test('a v31 restore gains the online subtitle tables', () async {
    final file = await app.createPortableSnapshot(
      p.join(root.path, 'legacy.db'),
    );
    final old = await SqliteDatabase.open(file.path);
    await old.execute('DROP TABLE online_subtitle_tracks');
    await old.execute('DROP TABLE online_subtitle_files');
    await old.setVersion(31);
    await old.close();
    expect(await app.validateAndMigrateRestoreCandidate(file.path), 31);
    final migrated = await SqliteDatabase.open(file.path);
    addTearDown(migrated.close);
    expect(
      await AppDatabase.test(migrated).listOnlineSubtitles('missing'),
      isEmpty,
    );
  });

  test('updating an existing online subtitle file refreshes its name', () async {
    await app.writeOnlineSubtitle(
      'track-1',
      'sub-1',
      file: (id: 'sub-1', name: 'old.srt', content: Uint8List.fromList([1])),
    );
    await app.writeOnlineSubtitle(
      'track-1',
      'sub-1',
      file: (id: 'sub-1', name: 'new.srt', content: Uint8List.fromList([2])),
    );
    final loaded = await app.readOnlineSubtitle('track-1');
    expect(loaded?.file?.name, 'new.srt');
    expect(loaded?.file?.content, [2]);
  });

  test('malformed stored online subtitle id is skipped when listing choices', () async {
    final s = service();
    final saved = await s.saveDraft(audio, draft);
    expect(saved.cues.single.text, 'edited');
    final tracks = await db.query('online_subtitle_tracks');
    final trackKey = tracks.single['track_key']! as String;
    await db.insert('online_subtitle_files', <String, Object?>{
      'track_key': trackKey,
      'id': '../corrupt.srt',
      'name': 'corrupt.srt',
      'content': Uint8List.fromList(utf8.encode(srt)),
      'updated_at': 1,
    });
    final choices = await s.availableSubtitleFiles(audio);
    expect(choices.any((c) => c.name == 'corrupt.srt'), isFalse);
    expect(choices, isNotEmpty);
    await app.writeOnlineSubtitle(trackKey, '../corrupt.srt');
    final restored = service();
    expect(await restored.load(audio), isNull);
    final recovered = await restored.selectSubtitleFile(audio, saved.sourcePath);
    expect(recovered.cues.single.text, 'edited');
  });

  test(
    'shutdown awaits an already-running online offset write before completing',
    () async {
      final writeEntered = Completer<void>();
      final allowWriteFinish = Completer<void>();
      final baseStore = SqliteOnlineSubtitleStore(app);
      final blockingStore = _BlockingSelectOnlineSubtitleStore(
        baseStore,
        onSetOffsetStarted: () {
          if (!writeEntered.isCompleted) writeEntered.complete();
          return allowWriteFinish.future;
        },
      );
      final s = PlaybackSubtitleService(
        trackResolver: (_) => MusicTrack(
          path: audio,
          displayName: 'track',
          groupKey: 'work',
          groupTitle: 'work',
          groupSubtitle: '',
          isSingle: false,
          remoteMetadataKind: 'asmr.one',
          remoteMetadata: metadata,
        ),
        aiEngine: _Engine(),
        onlineStore: blockingStore,
        subtitlesDirectoryResolver: () async =>
            Directory(p.join(root.path, 'subtitles')),
        remoteSubtitlesDirectoryResolver: () async =>
            Directory(p.join(root.path, 'cache')),
      );
      addTearDown(s.dispose);

      await s.saveDraft(audio, draft);
      await s.setTrackOffset(audio, const Duration(milliseconds: 750));
      // Wait until the debounce timer has actually started the in-flight write.
      await writeEntered.future;

      var shutdownDone = false;
      final shutdownFuture = s.shutdown().then((_) => shutdownDone = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(shutdownDone, isFalse);

      allowWriteFinish.complete();
      await shutdownFuture;
      expect(shutdownDone, isTrue);

      final restarted = service();
      final loaded = await restarted.load(audio);
      expect(loaded?.offset, const Duration(milliseconds: 750));
    },
  );

  test(
    'online restoration does not overwrite an offset edit already pending at restoration entry',
    () async {
      final s0 = service();
      await s0.saveDraft(audio, draft);
      await s0.setTrackOffset(audio, const Duration(milliseconds: 200));
      await s0.shutdown();

      final readEntered = Completer<void>();
      final allowReadFinish = Completer<void>();
      final writeCompleted = Completer<void>();
      final baseStore = SqliteOnlineSubtitleStore(app);
      final racingStore = _BlockingSelectOnlineSubtitleStore(
        baseStore,
        onReadStarted: () {
          if (!readEntered.isCompleted) readEntered.complete();
          return allowReadFinish.future;
        },
        onSetOffsetFinished: () {
          if (!writeCompleted.isCompleted) writeCompleted.complete();
        },
      );
      final s = PlaybackSubtitleService(
        trackResolver: (_) => MusicTrack(
          path: audio,
          displayName: 'track',
          groupKey: 'work',
          groupTitle: 'work',
          groupSubtitle: '',
          isSingle: false,
          remoteMetadataKind: 'asmr.one',
          remoteMetadata: metadata,
        ),
        aiEngine: _Engine(),
        onlineStore: racingStore,
        subtitlesDirectoryResolver: () async =>
            Directory(p.join(root.path, 'subtitles')),
        remoteSubtitlesDirectoryResolver: () async =>
            Directory(p.join(root.path, 'cache')),
      );
      addTearDown(s.dispose);

      // Edit offset BEFORE calling load(), so a debounced write is already pending.
      await s.setTrackOffset(audio, const Duration(milliseconds: 900));
      final loadFuture = s.load(audio);
      await readEntered.future;
      // Let the pending debounced write complete while restore is suspended.
      await writeCompleted.future;
      allowReadFinish.complete();

      final loaded = await loadFuture;
      expect(s.getOffset(audio), const Duration(milliseconds: 900));
      expect(loaded?.offset, const Duration(milliseconds: 900));
    },
  );

  test(
    'resetting an online offset to zero while restoring is not overwritten by stale store value',
    () async {
      final s = service();
      await s.saveDraft(audio, draft);
      await s.setTrackOffset(audio, const Duration(milliseconds: 500));
      await s.shutdown();

      final restored = service();
      final loading = restored.load(audio);
      await restored.setTrackOffset(audio, Duration.zero);
      final loaded = await loading;
      expect(restored.getOffset(audio), Duration.zero);
      expect(loaded?.offset ?? Duration.zero, Duration.zero);
    },
  );

  test(
    'cancelling online translation once store commit starts does not report cancelled',
    () async {
      final selectEntered = Completer<void>();
      final allowSelectFinish = Completer<void>();
      final baseStore = SqliteOnlineSubtitleStore(app);
      final blockingStore = _BlockingSelectOnlineSubtitleStore(
        baseStore,
        onSelectStarted: () {
          if (!selectEntered.isCompleted) selectEntered.complete();
          return allowSelectFinish.future;
        },
      );
      final s = PlaybackSubtitleService(
        trackResolver: (_) => MusicTrack(
          path: audio,
          displayName: 'track',
          groupKey: 'work',
          groupTitle: 'work',
          groupSubtitle: '',
          isSingle: false,
          remoteMetadataKind: 'asmr.one',
          remoteMetadata: metadata,
        ),
        aiEngine: _TranslationEngine(),
        onlineStore: blockingStore,
        subtitleLoader: (_, _) async =>
            SubtitleTrack(sourcePath: 'original.srt', cues: const [cue]),
        subtitlesDirectoryResolver: () async =>
            Directory(p.join(root.path, 'subtitles')),
        remoteSubtitlesDirectoryResolver: () async =>
            Directory(p.join(root.path, 'cache')),
      );
      addTearDown(s.dispose);

      expect(s.startTranslationGeneration(audio, 'zh'), isTrue);
      await selectEntered.future;

      // Cancel arrives after DB commit has started; it must be ignored.
      s.cancelGeneration();
      allowSelectFinish.complete();
      for (var i = 0; i < 200; i++) {
        if (s.generationJob?.status != SubtitleGenerationStatus.running) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect(s.generationJob?.status, SubtitleGenerationStatus.completed);
      expect(s.trackSync(audio)?.cues.single.text, 'translated');
      final stored = await baseStore.read(
        (await db.query('online_subtitle_tracks')).single['track_key']!
            as String,
      );
      expect(stored?.file, isNotNull);
    },
  );
}

class _TranslationEngine extends SubtitleAiEngine {
  @override
  Future<SubtitleDraft> prepareTranslation(
    List<SubtitleCue> sourceCues,
    String targetLanguage, {
    String? sourceLanguage,
    String? trackPath,
    SubtitleProgressCallback? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) async => const SubtitleDraft(
    kind: SubtitleDraftKind.translation,
    sourceLanguage: 'ja',
    targetLanguage: 'zh',
    cues: [
      SubtitleCue(
        start: Duration(seconds: 1),
        end: Duration(seconds: 2),
        text: 'translated',
      ),
    ],
  );
}

class _BlockingSelectOnlineSubtitleStore implements OnlineSubtitleStore {
  _BlockingSelectOnlineSubtitleStore(
    this._inner, {
    this.onSelectStarted,
    this.onSetOffsetStarted,
    this.onSetOffsetFinished,
    this.onReadStarted,
  });

  final OnlineSubtitleStore _inner;
  final Future<void> Function()? onSelectStarted;
  final Future<void> Function()? onSetOffsetStarted;
  final void Function()? onSetOffsetFinished;
  final Future<void> Function()? onReadStarted;

  @override
  Future<({Duration offset, String? selected, OnlineSubtitleFile? file})?> read(
    String trackKey,
  ) async {
    final result = await _inner.read(trackKey);
    if (onReadStarted != null) await onReadStarted!();
    return result;
  }

  @override
  Future<List<({String id, String name})>> versions(String trackKey) =>
      _inner.versions(trackKey);

  @override
  Future<OnlineSubtitleFile?> file(String trackKey, String id) =>
      _inner.file(trackKey, id);

  @override
  Future<void> select(
    String trackKey,
    String? id, {
    OnlineSubtitleFile? file,
    Duration? initialOffset,
  }) async {
    if (onSelectStarted != null) await onSelectStarted!();
    return _inner.select(
      trackKey,
      id,
      file: file,
      initialOffset: initialOffset,
    );
  }

  @override
  Future<void> setOffset(String trackKey, Duration offset) async {
    if (onSetOffsetStarted != null) await onSetOffsetStarted!();
    await _inner.setOffset(trackKey, offset);
    onSetOffsetFinished?.call();
  }
}
