import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:doujin_audio/core/cache/app_cache_service.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/subtitle_ai_engine.dart';
import 'package:doujin_audio/features/player/application/subtitle_generation.dart';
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
  }) {
    final s = PlaybackSubtitleService(
      trackResolver: (url) => MusicTrack(
        path: url,
        displayName: 'track',
        groupKey: 'work',
        groupTitle: 'work',
        groupSubtitle: '',
        isSingle: false,
        remoteMetadataKind: 'asmr.one',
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
}
