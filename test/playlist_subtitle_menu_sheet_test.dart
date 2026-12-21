import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// The plugin exposes its platform test seam from this library.
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/widgets/app_bottom_sheet.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:doujin_audio/features/library/application/work_text_service.dart';
import 'package:doujin_audio/features/library/domain/audio_detail_store.dart';
import 'package:doujin_audio/features/library/domain/library_persistence_repository.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/subtitle_ai_engine.dart';
import 'package:doujin_audio/features/player/application/subtitle_generation.dart';
import 'package:doujin_audio/features/player/application/subtitle_model_store.dart';
import 'package:doujin_audio/features/player/domain/audio_effects.dart';
import 'package:doujin_audio/features/player/domain/playback_mode.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_subtitle_menu_sheet.dart';
import 'package:doujin_audio/features/player/presentation/playlist/subtitle_editor_page.dart';
import 'package:doujin_audio/features/player/presentation/playlist/subtitle_generation_dialog.dart';

final class _SubtitleFilePicker extends FilePickerPlatform {
  _SubtitleFilePicker(this.file);

  final File file;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    void Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async => FilePickerResult([
    PlatformFile(
      name: file.uri.pathSegments.last,
      path: file.path,
      size: file.lengthSync(),
    ),
  ]);
}

Future<void> _waitForImportAction(
  WidgetTester tester,
  bool Function() finished,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (finished()) {
      await tester.pump(const Duration(milliseconds: 300));
      return;
    }
  }
  fail('Subtitle import did not finish');
}

class _ReadyModelStore extends SubtitleModelStore {
  @override
  Future<SubtitleModelStatus> status(SubtitleModelSpec spec) async =>
      const SubtitleModelStatus(ready: true, bytes: 0, availableBytes: null);
}

class _LibraryRepository extends Fake
    implements LibraryPersistenceRepository, AudioDetailStore {}

LibraryFacade _workLibrary(String folderPath, String trackPath) {
  final libraryService = LibraryService()
    ..addWatchedFolder(folderPath)
    ..libraryByPath[trackPath] = MusicTrack(
      path: trackPath,
      displayName: 'audio',
      groupKey: folderPath,
      groupTitle: 'work',
      groupSubtitle: folderPath,
      isSingle: false,
    );
  return LibraryFacade.create(
    databaseRepository: _LibraryRepository(),
    service: libraryService,
  );
}

class _WorkTexts extends WorkTextService {
  _WorkTexts(this.files);

  final List<WorkTextFile> files;
  String? requestedFolder;

  @override
  Future<List<WorkTextFile>> findWorkTextFiles(String workFolderPath) async {
    requestedFolder = workFolderPath;
    return files;
  }
}

class _ScriptSelectionService extends PlaybackSubtitleService {
  _ScriptSelectionService()
    : super(
        trackResolver: (_) => null,
        aiEngine: SubtitleAiEngine(models: _ReadyModelStore()),
      );

  String? selectedScript;

  @override
  bool startScriptGeneration(
    String trackPath,
    String scriptPath, {
    VoidCallback? onApplied,
  }) {
    selectedScript = scriptPath;
    return false;
  }
}

class _RecordingModelStore extends SubtitleModelStore {
  int checks = 0;

  @override
  Future<SubtitleModelStatus> status(SubtitleModelSpec spec) async {
    checks++;
    return const SubtitleModelStatus(
      ready: true,
      bytes: 0,
      availableBytes: null,
    );
  }
}

class _PendingGenerationEngine extends SubtitleAiEngine {
  _PendingGenerationEngine({SubtitleModelStore? models})
    : super(models: models ?? _ReadyModelStore());

  final result = Completer<SubtitleDraft>();

  @override
  Future<SubtitleDraft> prepareTranslation(
    List<SubtitleCue> source,
    String targetLanguage, {
    required String trackPath,
    void Function(SubtitleTaskProgress)? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) => result.future;
}

class _RecordingGenerationService extends PlaybackSubtitleService {
  _RecordingGenerationService(_PendingGenerationEngine engine)
    : super(
        trackResolver: (_) => null,
        aiEngine: engine,
        subtitleLoader: (_, _) async => SubtitleTrack(
          sourcePath: 'japanese.srt',
          cues: const [
            SubtitleCue(
              start: Duration(seconds: 1),
              end: Duration(seconds: 3),
              text: '今日は天気がいいですね。どこへ行きましょうか。',
            ),
          ],
        ),
      );
}

class _FailedTranslationJob extends SubtitleGenerationJob {
  _FailedTranslationJob(this.key)
    : super(trackPath: 'audio.mp3', kind: SubtitleDraftKind.translation);

  final String key;

  @override
  SubtitleGenerationStatus get status => SubtitleGenerationStatus.failed;

  @override
  String get errorMessageKey => key;
}

class _FailedTranslationService extends PlaybackSubtitleService {
  _FailedTranslationService(this.job) : super(trackResolver: (_) => null);

  final SubtitleGenerationJob job;

  @override
  SubtitleGenerationJob get generationJob => job;
}

class _SubtitleSelectionService extends PlaybackSubtitleService {
  _SubtitleSelectionService(this.files) : super(trackResolver: (_) => null);

  List<({String sourcePath, String name})> files;
  String current = 'original.srt';
  String? selected;
  bool failLoading = false;
  bool failSelection = false;
  SubtitleGenerationJob? job;
  Completer<void>? listingWait;
  Completer<void>? selectionWait;

  @override
  SubtitleGenerationJob? get generationJob => job;

  @override
  bool hasResult(String trackPath) => true;

  @override
  SubtitleTrack trackSync(String trackPath) => SubtitleTrack(
    sourcePath: current,
    cues: const [
      SubtitleCue(start: Duration.zero, end: Duration(seconds: 1), text: '原字幕'),
    ],
  );

  @override
  Future<List<({String sourcePath, String name})>> availableSubtitleFiles(
    String trackPath,
  ) async {
    await listingWait?.future;
    if (failLoading) throw StateError('Unable to list subtitles');
    return files;
  }

  @override
  Future<SubtitleTrack> selectSubtitleFile(
    String trackPath,
    String sourcePath,
  ) async {
    await selectionWait?.future;
    if (failSelection) throw StateError('Unable to read subtitle');
    selected = current = sourcePath;
    notifyListeners();
    return trackSync(trackPath);
  }
}

class _SavingJob extends SubtitleGenerationJob {
  _SavingJob(SubtitleDraftKind kind)
    : super(trackPath: 'audio.mp3', kind: kind);

  @override
  SubtitleTaskProgress get progress =>
      const SubtitleTaskProgress('saving', 0, '');
}

PlaybackSessionSnapshot _createSnapshot({required String trackPath}) {
  return PlaybackSessionSnapshot(
    id: 'test-session',
    createdAt: DateTime(2026),
    lastPlayedAt: null,
    currentTrackPath: trackPath,
    loadedPath: trackPath,
    loopMode: SessionLoopMode.single,
    nonSingleLoopMode: SessionLoopMode.crossSequential,
    volume: 1,
    channelSwapEnabled: false,
    position: Duration.zero,
    duration: const Duration(minutes: 1),
    bufferedPosition: Duration.zero,
    speed: 1,
    audioEffects: AudioEffectsState.flat,
    eqCapabilities: EqCapabilities.unsupported,
    state: const PlaybackStatus(
      playing: true,
      processing: PlaybackProcessingStatus.ready,
    ),
    effectivePlaying: true,
    playbackRequested: true,
    isLoading: false,
    isPlaybackLoading: false,
    playbackError: null,
    currentQueueIndex: 0,
    playbackQueue: null,
    customQueueTracks: null,
    positionStream: const Stream<Duration>.empty(),
    durationStream: const Stream<Duration?>.empty(),
    progressStream: const Stream.empty(),
  );
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpSelectionMenu(
    WidgetTester tester,
    PlaybackSubtitleService service,
    AppLanguageProvider language, {
    double textScale = 1,
    String trackPath = 'audio.mp3',
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: trackPath),
            ),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'subtitle import omits description text on $platform',
      (tester) async {
        final language = AppLanguageProvider();
        addTearDown(language.dispose);
        final service = _SubtitleSelectionService([]);
        addTearDown(service.dispose);
        for (final remote in [false, true]) {
          await pumpSelectionMenu(
            tester,
            service,
            language,
            trackPath: remote ? 'https://example.test/audio.mp3' : 'audio.mp3',
          );
          final tile = tester.widget<ListTile>(
            find.byKey(const ValueKey('subtitle_import_tile')),
          );
          expect(tile.subtitle, isNull);
          expect((tile.title! as Text).data, language.tr('import_subtitle'));
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'subtitle selection shows full filenames and switches on $platform',
      (tester) async {
        tester.view.physicalSize = platform == TargetPlatform.windows
            ? const Size(960, 600)
            : const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final longName =
            '${List.filled(5, '長い字幕文件名_with_words_').join()}audio.mp3.translated.zh-CN.2.srt';
        final service = _SubtitleSelectionService([
          (sourcePath: 'original.srt', name: 'original.srt'),
          (sourcePath: 'translation.srt', name: longName),
        ]);
        addTearDown(service.dispose);
        final language = AppLanguageProvider();
        addTearDown(language.dispose);
        await pumpSelectionMenu(tester, service, language, textScale: 1.8);
        final tile = find.byKey(const ValueKey('subtitle_select_tile'));
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('subtitle_file_selection')),
          findsOneWidget,
        );
        expect(find.bySubtype<SimpleDialog>(), findsNothing);
        final original = find.byKey(const ValueKey('original.srt'));
        expect(
          find.descendant(
            of: original,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        final longTitle = find.text(longName);
        expect(
          tester.renderObject<RenderParagraph>(longTitle).didExceedMaxLines,
          isFalse,
        );
        await tester.ensureVisible(longTitle);
        await tester.tap(longTitle);
        await tester.pumpAndSettle();
        expect(service.selected, 'translation.srt');
        expect(
          find.byKey(const ValueKey('subtitle_file_selection')),
          findsNothing,
        );
        expect(find.text(language.tr('subtitle_selected')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'online audio disables subtitle selection on $platform',
      (tester) async {
        final language = AppLanguageProvider();
        addTearDown(language.dispose);
        final service = _SubtitleSelectionService([
          (sourcePath: 'original.srt', name: 'original.srt'),
          (sourcePath: 'translation.srt', name: 'translation.srt'),
        ]);
        addTearDown(service.dispose);
        for (final trackPath in [
          'https://example.com/audio.mp3',
          'http://example.com/audio.mp3',
        ]) {
          await pumpSelectionMenu(
            tester,
            service,
            language,
            trackPath: trackPath,
          );
          final tile = find.byKey(const ValueKey('subtitle_select_tile'));
          await tester.ensureVisible(tile);
          final widget = tester.widget<ListTile>(tile);
          final disabledColor = Theme.of(
            tester.element(tile),
          ).colorScheme.onSurface.withValues(alpha: 0.38);
          expect(widget.enabled, isFalse);
          expect(widget.onTap, isNull);
          expect((widget.title! as Text).style!.color, disabledColor);
          expect((widget.leading! as Icon).color, disabledColor);
          await tester.tap(tile);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('subtitle_file_selection')),
            findsNothing,
          );
          expect(service.selected, isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('subtitle selection is only enabled when work has multiple subtitles', (
    tester,
  ) async {
    final language = AppLanguageProvider();
    addTearDown(language.dispose);
    final service = _SubtitleSelectionService([]);
    addTearDown(service.dispose);
    await pumpSelectionMenu(tester, service, language);
    final tile = find.byKey(const ValueKey('subtitle_select_tile'));
    await tester.ensureVisible(tile);

    // 0 subtitles -> disabled
    expect(tester.widget<ListTile>(tile).enabled, isFalse);
    expect(tester.widget<ListTile>(tile).onTap, isNull);

    // 1 subtitle -> disabled
    service.files = [
      (sourcePath: 'sub1.srt', name: 'sub1.srt'),
    ];
    service.notifyListeners();
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(tile).enabled, isFalse);
    expect(tester.widget<ListTile>(tile).onTap, isNull);

    // 2 subtitles -> enabled
    service.files = [
      (sourcePath: 'sub1.srt', name: 'sub1.srt'),
      (sourcePath: 'sub2.srt', name: 'sub2.srt'),
    ];
    service.notifyListeners();
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(tile).enabled, isTrue);
    expect(tester.widget<ListTile>(tile).onTap, isNotNull);
  });

  testWidgets('subtitle selection reports empty and loading errors', (
    tester,
  ) async {
    final language = AppLanguageProvider();
    addTearDown(language.dispose);
    final service = _SubtitleSelectionService([
      (sourcePath: 'original.srt', name: 'original.srt'),
      (sourcePath: 'translation.srt', name: 'audio.mp3.translated.en.srt'),
    ]);
    addTearDown(service.dispose);
    await pumpSelectionMenu(tester, service, language);
    final tile = find.byKey(const ValueKey('subtitle_select_tile'));
    await tester.ensureVisible(tile);
    service.files = [];
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text(language.tr('subtitle_selection_empty')), findsOneWidget);
    service.files = [
      (sourcePath: 'original.srt', name: 'original.srt'),
      (sourcePath: 'translation.srt', name: 'audio.mp3.translated.en.srt'),
    ];
    service.failLoading = true;
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text(language.tr('subtitle_load_failed')), findsOneWidget);
    expect(service.selected, isNull);
    expect(find.byKey(const ValueKey('subtitle_file_selection')), findsNothing);
  });

  for (final selecting in [false, true]) {
    testWidgets('late subtitle ${selecting ? 'selection' : 'listing'} ignores track changes', (tester) async {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      final service = _SubtitleSelectionService([
        (sourcePath: 'original.srt', name: 'original.srt'),
        (sourcePath: 'translation.srt', name: 'audio.mp3.translated.en.srt'),
      ]);
      addTearDown(service.dispose);
      await pumpSelectionMenu(tester, service, language);
      final wait = Completer<void>();
      if (!selecting) service.listingWait = wait;
      final tile = find.byKey(const ValueKey('subtitle_select_tile'));
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      if (selecting) {
        await tester.pumpAndSettle();
        service.selectionWait = wait;
        await tester.tap(find.text('audio.mp3.translated.en.srt'));
      }
      await tester.pump();
      await pumpSelectionMenu(tester, service, language, trackPath: 'other.mp3', settle: false);
      wait.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('subtitle_file_selection')), findsNothing);
      expect(find.text(language.tr('subtitle_selected')), findsNothing);
      expect(tester.widget<ListTile>(tile).enabled, isTrue);
    });
  }

  testWidgets(
    'subtitle selection is disabled during generation and preserves selection on failure',
    (tester) async {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      final service = _SubtitleSelectionService([
        (sourcePath: 'original.srt', name: 'original.srt'),
        (sourcePath: 'translation.srt', name: 'audio.mp3.translated.en.srt'),
      ]);
      addTearDown(service.dispose);
      service.job = _SavingJob(SubtitleDraftKind.translation);
      await pumpSelectionMenu(tester, service, language, settle: false);
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('subtitle_generation_status_tile')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      final tile = find.byKey(const ValueKey('subtitle_select_tile'));
      expect(tester.widget<ListTile>(tile).onTap, isNull);
      service.job = null;
      service.notifyListeners();
      await tester.pumpAndSettle();
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      service.failSelection = true;
      await tester.tap(find.text('audio.mp3.translated.en.srt'));
      await tester.pumpAndSettle();
      expect(service.current, 'original.srt');
      expect(find.text(language.tr('subtitle_load_failed')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subtitle_file_selection')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('subtitle_selection_back')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('subtitle_file_selection')),
        findsNothing,
      );
    },
  );

  for (final kind in SubtitleDraftKind.values) {
    testWidgets('saving cancellation only enabled for translation: $kind', (
      tester,
    ) async {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      final service = _SubtitleSelectionService([])..job = _SavingJob(kind);
      addTearDown(service.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
          ],
          child: MaterialApp(
            home: Scaffold(body: SubtitleGenerationDialog(service: service)),
          ),
        ),
      );
      final cancelButton = find.ancestor(
        of: find.text(language.tr('subtitle_cancel_task')),
        matching: find.byType(AppSecondaryButton),
      );
      expect(
        tester.widget<AppSecondaryButton>(cancelButton).onPressed != null,
        kind == SubtitleDraftKind.translation,
      );
    });
  }

  for (final languageCode in AppLanguage.values) {
    testWidgets('translation errors are localized in ${languageCode.name}', (
      tester,
    ) async {
      final language = AppLanguageProvider();
      addTearDown(language.dispose);
      await language.setLanguage(languageCode);
      for (final key in const [
        'work_translation_unavailable',
        'work_translation_invalid_response',
        'work_translation_rate_limited',
        'work_translation_unusual_traffic',
      ]) {
        final service = _FailedTranslationService(_FailedTranslationJob(key));
        addTearDown(service.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appLanguageProviderInstanceProvider.overrideWithValue(language),
            ],
            child: MaterialApp(
              home: Scaffold(body: SubtitleGenerationDialog(service: service)),
            ),
          ),
        );
        expect(find.text(language.tr(key)), findsOneWidget);
        expect(find.text(key), findsNothing);
      }
    });
  }

  for (final (name, hasExisting, confirm) in const [
    ('cancelled subtitle import preserves both files', true, false),
    ('confirmed subtitle import replaces and moves the local file', true, true),
    ('first subtitle import moves the file without confirmation', false, true),
  ]) {
    testWidgets(name, (tester) async {
      final root = Directory.systemTemp.createTempSync('subtitle_import_');
      addTearDown(() => root.deleteSync(recursive: true));
      final audioDirectory = Directory(p.join(root.path, 'audio'))
        ..createSync();
      final audioFile = File(p.join(audioDirectory.path, 'voice.mp3'))
        ..writeAsBytesSync([0]);
      final existing = File(p.join(audioDirectory.path, 'voice.lrc'));
      const original = '[00:01.00]原字幕\n[00:03.00]\n';
      if (hasExisting) existing.writeAsStringSync(original);
      final selected = File(p.join(root.path, 'selected.srt'))
        ..writeAsStringSync('1\n00:00:01,000 --> 00:00:03,000\n新字幕\n');
      final destination = File(p.join(audioDirectory.path, 'voice.srt'));
      final previousPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _SubtitleFilePicker(selected);
      addTearDown(() => FilePickerPlatform.instance = previousPicker);
      final service = PlaybackSubtitleService(trackResolver: (_) => null);
      await tester.runAsync(() => service.load(audioFile.path));
      final language = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: _createSnapshot(trackPath: audioFile.path),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final importTile = find.byKey(const ValueKey('subtitle_import_tile'));
      await tester.ensureVisible(importTile);
      await tester.tap(importTile);
      await _waitForImportAction(
        tester,
        () => hasExisting
            ? find.byType(AppDialog).evaluate().isNotEmpty
            : service.trackSync(audioFile.path)?.sourcePath == destination.path,
      );
      if (hasExisting) {
        expect(
          find.text(language.tr('subtitle_import_overwrite_title')),
          findsOneWidget,
        );
        expect(existing.readAsStringSync(), original);
        expect(selected.existsSync(), isTrue);
        expect(destination.existsSync(), isFalse);
        await tester.tap(
          find.text(
            language.tr(confirm ? 'subtitle_import_overwrite' : 'cancel'),
          ),
        );
        if (confirm) {
          await _waitForImportAction(
            tester,
            () =>
                service.trackSync(audioFile.path)?.sourcePath ==
                destination.path,
          );
        } else {
          await tester.pumpAndSettle();
          expect(existing.readAsStringSync(), original);
          expect(selected.existsSync(), isTrue);
          expect(destination.existsSync(), isFalse);
          expect(service.trackSync(audioFile.path)?.sourcePath, existing.path);
        }
      } else {
        expect(find.byType(AppDialog), findsNothing);
      }
      if (confirm) {
        expect(selected.existsSync(), isFalse);
        expect(existing.existsSync(), isFalse);
        expect(destination.readAsStringSync(), contains('新字幕'));
        final restarted = PlaybackSubtitleService(trackResolver: (_) => null);
        final reloaded = await tester.runAsync(
          () => restarted.load(audioFile.path),
        );
        expect(reloaded?.sourcePath, destination.path);
        expect(reloaded?.cues.single.text, '新字幕');
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'SubtitleMenuSheet disables and greys out switches and sync controls when no subtitle',
    (tester) async {
      final service = PlaybackSubtitleService(trackResolver: (_) => null);
      final session = _createSnapshot(
        trackPath: '/path/to/no_subtitle_audio.mp3',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(
              AppLanguageProvider(),
            ),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: session,
                onToggleGlobalSubtitle: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Find both SwitchListTiles
      final switchTiles = tester
          .widgetList<SwitchListTile>(find.byType(SwitchListTile))
          .toList(growable: false);
      expect(switchTiles.length, 2);

      // Both switch tiles should be disabled (onChanged == null)
      expect(switchTiles[0].onChanged, isNull);
      expect(switchTiles[1].onChanged, isNull);

      // Verify sync buttons are all disabled (onPressed == null)
      final buttons = tester
          .widgetList<OutlinedButton>(find.byType(OutlinedButton))
          .toList(growable: false);
      // There are 5 sync control buttons
      expect(buttons.length, 5);
      for (final button in buttons) {
        expect(button.onPressed, isNull);
      }
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('subtitle_script_tile')),
            )
            .enabled,
        subtitleGenerationUnavailableReason == null,
      );
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('subtitle_translate_tile')),
            )
            .enabled,
        isFalse,
      );
    },
  );

  testWidgets(
    'SubtitleMenuSheet enables switches and sync controls when subtitle is present',
    (tester) async {
      const audioPath = '/path/to/has_subtitle_audio.mp3';
      final service = PlaybackSubtitleService(
        trackResolver: (_) => null,
        subtitleLoader: (trackPath, track) async => SubtitleTrack(
          sourcePath: 'sub.lrc',
          cues: const [
            SubtitleCue(
              start: Duration(seconds: 1),
              end: Duration(seconds: 5),
              text:
                  'This is a long English subtitle without Japanese characters.',
            ),
          ],
        ),
      );

      await service.load(audioPath);

      final session = _createSnapshot(trackPath: audioPath);
      final theme = ThemeProvider(loadPersistedState: false);
      addTearDown(theme.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(
              AppLanguageProvider(),
            ),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            theme: theme.darkTheme,
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: session,
                onToggleGlobalSubtitle: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Find both SwitchListTiles
      final switchTiles = tester
          .widgetList<SwitchListTile>(find.byType(SwitchListTile))
          .toList(growable: false);
      expect(switchTiles.length, 2);

      // Both switch tiles should be enabled (onChanged != null)
      expect(switchTiles[0].onChanged, isNotNull);
      expect(switchTiles[1].onChanged, isNotNull);

      // Verify step sync buttons (-0.5s, -0.1s, +0.1s, +0.5s) are enabled
      final buttons = tester
          .widgetList<OutlinedButton>(find.byType(OutlinedButton))
          .toList(growable: false);
      expect(buttons.length, 5);
      expect(buttons[0].onPressed, isNotNull); // -0.5s
      expect(buttons[1].onPressed, isNotNull); // -0.1s
      // buttons[2] is reset, offset is zero so reset is null
      expect(buttons[3].onPressed, isNotNull); // +0.1s
      expect(buttons[4].onPressed, isNotNull); // +0.5s
      if (theme.darkTheme.platform == TargetPlatform.windows) {
        final increase = find.widgetWithText(OutlinedButton, '+0.5s');
        final viewport = find.ancestor(
          of: increase,
          matching: find.byType(SingleChildScrollView),
        ).first;
        final menu = tester.getRect(find.byType(SubtitleMenuSheet));
        expect(tester.getRect(viewport).right, closeTo(menu.right, 1));
        await tester.ensureVisible(increase);
        await tester.pumpAndSettle();
        final surface = find.descendant(
          of: increase,
          matching: find.byType(Material),
        ).first;
        final bounds = tester.getRect(increase);
        expect(tester.getRect(surface), bounds);
        final restColor = tester.widget<Material>(surface).color;
        final restShape = tester.widget<Material>(surface).shape;
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        final outside = bounds.topCenter - const Offset(0, 1);
        await mouse.addPointer(location: outside);
        for (final edge in [
          bounds.topCenter + const Offset(0, 1),
          bounds.bottomCenter - const Offset(0, 1),
          bounds.centerLeft + const Offset(1, 0),
          bounds.centerRight - const Offset(1, 0),
        ]) {
          await mouse.moveTo(edge);
          await tester.pumpAndSettle();
          final material = tester.widget<Material>(surface);
          expect(material.color, isNot(restColor), reason: 'Pointer at $edge');
          expect(material.shape, restShape);
          expect(tester.getRect(surface), bounds);

          await mouse.moveTo(outside);
          await tester.pumpAndSettle();
          expect(tester.widget<Material>(surface).color, restColor);
          expect(tester.widget<Material>(surface).shape, restShape);
        }
        final topEdge = bounds.topCenter + const Offset(0, 1);
        await mouse.down(topEdge);
        await mouse.up();
        await tester.pumpAndSettle();
        expect(service.getOffset(audioPath), const Duration(milliseconds: 500));
        await mouse.removePointer();
      }
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('subtitle_translate_tile')),
            )
            .enabled,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      service.dispose();
    },
    variant: kBothPlatforms,
  );

  testWidgets('SubtitleMenuSheet allows translating Japanese subtitles', (
    tester,
  ) async {
    const audioPath = '/path/to/japanese_audio.mp3';
    final service = PlaybackSubtitleService(
      trackResolver: (_) => null,
      subtitleLoader: (trackPath, track) async => SubtitleTrack(
        sourcePath: 'sub.srt',
        cues: const [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 5),
            text: '今日は天気がいいですね。どこへ行きましょうか。',
          ),
        ],
      ),
    );
    await service.load(audioPath);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: audioPath),
              generationUnavailableReason: () => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const ValueKey('subtitle_translate_tile')),
          )
          .enabled,
      isTrue,
    );
  });

  testWidgets(
    'subtitle edit entry keeps cue rows out of the opening animation',
    (tester) async {
      const trackPath = '/music/subtitle-editor.mp3';
      final track = SubtitleTrack(
        sourcePath: '/music/subtitle-editor.srt',
        cues: List.generate(
          2000,
          (index) => SubtitleCue(
            start: Duration(seconds: index),
            end: Duration(seconds: index + 1),
            text: 'Cue $index',
          ),
        ),
      );
      final service = PlaybackSubtitleService(
        trackResolver: (_) => null,
        subtitleLoader: (_, _) async => track,
      );
      final language = AppLanguageProvider();
      addTearDown(service.dispose);
      addTearDown(language.dispose);
      await service.load(trackPath);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: _createSnapshot(trackPath: trackPath),
              ),
            ),
          ),
        ),
      );
      final entry = find.byKey(const ValueKey('subtitle_edit_tile'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final editor = find.byType(SubtitleEditorPage);
      expect(editor, findsOneWidget);
      expect(
        ModalRoute.of(tester.element(editor))!.animation!.status,
        AnimationStatus.forward,
      );
      expect(
        find.descendant(
          of: editor,
          matching: find.text(language.tr('subtitle_edit')),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('subtitle_text_0')), findsNothing);

      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('subtitle_text_0')).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Cue 1999'), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets('ASMR.ONE subtitle edit entry is disabled', (tester) async {
    const audioPath = 'https://example.com/asmr.mp3';
    final service = PlaybackSubtitleService(
      trackResolver: (_) => MusicTrack(
        path: audioPath,
        displayName: 'ASMR audio',
        groupKey: 'work',
        groupTitle: 'Work',
        groupSubtitle: '',
        isSingle: false,
        remoteMetadataKind: MusicTrack.remoteMetadataKindAsmrOne,
      ),
      subtitleLoader: (_, _) async => SubtitleTrack(
        sourcePath: 'remote.vtt',
        cues: const [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 2),
            text: '字幕',
          ),
        ],
      ),
    );
    await service.load(audioPath);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: audioPath),
            ),
          ),
        ),
      ),
    );
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('subtitle_edit_tile')))
          .enabled,
      isFalse,
    );
  });

  testWidgets('32-bit restriction only disables script matching', (
    tester,
  ) async {
    const audioPath = '/path/to/japanese_audio.mp3';
    final service = _RecordingGenerationService(_PendingGenerationEngine());
    await service.load(audioPath);
    final language = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: audioPath),
              generationUnavailableReason: () => 'subtitle_unsupported_32bit',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('subtitle_script_tile')))
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('subtitle_script_tile')))
          .subtitle,
      isNull,
    );
    final translation = find.byKey(const ValueKey('subtitle_translate_tile'));
    expect(tester.widget<ListTile>(translation).enabled, isTrue);
    await tester.ensureVisible(translation);
    await tester.tap(translation);
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
    expect(find.text(language.tr('subtitle_choose_language')), findsOneWidget);
  });

  testWidgets(
    'online translation skips model checks and can continue in background',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'subtitle_translation_',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final audioFile = File('${directory.path}/japanese_audio.mp3')
        ..writeAsBytesSync([0]);
      final audioPath = audioFile.path;
      final models = _RecordingModelStore();
      final engine = _PendingGenerationEngine(models: models);
      final service = _RecordingGenerationService(engine);
      await service.load(audioPath);
      final language = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: _createSnapshot(trackPath: audioPath),
                generationUnavailableReason: () => null,
              ),
            ),
          ),
        ),
      );
      final translation = find.byKey(const ValueKey('subtitle_translate_tile'));
      await tester.ensureVisible(translation);
      await tester.tap(translation);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsOneWidget);
      expect(find.text(language.tr('subtitle_choose_language')), findsOneWidget);
      await tester.tap(find.text(language.tr('subtitle_language_zh')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(models.checks, 0);
      expect(service.generationJob?.status, SubtitleGenerationStatus.running);
      expect(find.byType(SubtitleGenerationDialog), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subtitle_generation_progress')),
        findsOneWidget,
      );
      await tester.tap(find.text(language.tr('subtitle_run_in_background')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(SubtitleGenerationDialog), findsNothing);
      expect(find.byType(SubtitleMenuSheet), findsOneWidget);
      engine.result.complete(
        const SubtitleDraft(
          cues: [],
          kind: SubtitleDraftKind.translation,
          sourceLanguage: 'ja',
          targetLanguage: 'zh',
        ),
      );
    },
  );

  testWidgets('changing tracks while choosing a translation language skips '
      'generation', (tester) async {
    const audioPath = '/path/to/japanese_audio.mp3';
    const nextPath = '/path/to/next_audio.mp3';
    final trackPath = ValueNotifier(audioPath);
    final service = _RecordingGenerationService(_PendingGenerationEngine());
    final language = AppLanguageProvider();
    addTearDown(trackPath.dispose);
    addTearDown(service.dispose);
    addTearDown(language.dispose);
    await service.load(audioPath);
    await service.load(nextPath);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<String>(
              valueListenable: trackPath,
              builder: (_, path, _) => SubtitleMenuSheet(
                session: _createSnapshot(trackPath: path),
                generationUnavailableReason: () => null,
              ),
            ),
          ),
        ),
      ),
    );
    final translation = find.byKey(const ValueKey('subtitle_translate_tile'));
    await tester.ensureVisible(translation);
    await tester.tap(translation);
    await tester.pumpAndSettle();
    expect(find.text(language.tr('subtitle_choose_language')), findsOneWidget);

    trackPath.value = nextPath;
    await tester.pumpAndSettle();
    await tester.tap(find.text(language.tr('subtitle_language_zh')));
    await tester.pump(const Duration(milliseconds: 300));

    expect(service.generationJob, isNull);
  });

  testWidgets('SubtitleMenuSheet allows script matching for remote audio', (
    tester,
  ) async {
    final service = PlaybackSubtitleService(trackResolver: (_) => null);
    final language = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: 'https://example.com/a.mp3'),
              generationUnavailableReason: () => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ListTile>(find.byKey(const ValueKey('subtitle_script_tile')))
          .enabled,
      isTrue,
    );
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const ValueKey('subtitle_translate_tile')),
          )
          .enabled,
      isFalse,
    );
  });

  testWidgets('script menu lists only TXT and MD files from the work', (
    tester,
  ) async {
    const folder = r'E:\作品\测试';
    const scriptPath = r'E:\作品\测试\台本\トラック１.md';
    final texts = _WorkTexts(const [
      WorkTextFile(
        name: '説明.TXT',
        relativePath: '説明.TXT',
        path: r'E:\作品\测试\説明.TXT',
      ),
      WorkTextFile(
        name: 'トラック１.md',
        relativePath: '台本/トラック１.md',
        path: scriptPath,
      ),
      WorkTextFile(
        name: 'book.pdf',
        relativePath: 'book.pdf',
        path: r'E:\作品\测试\book.pdf',
      ),
    ]);
    final service = _ScriptSelectionService();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          playbackSubtitleServiceProvider.overrideWithValue(service),
          libraryFacadeProvider.overrideWithValue(
            _workLibrary(folder, r'E:\作品\测试\01.mp3'),
          ),
          workTextServiceProvider.overrideWithValue(texts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: r'E:\作品\测试\01.mp3'),
              generationUnavailableReason: () => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final script = find.byKey(const ValueKey('subtitle_script_tile'));
    await tester.ensureVisible(script);
    await tester.tap(script);
    await tester.pumpAndSettle();

    expect(texts.requestedFolder, folder);
    expect(
      find.byKey(const ValueKey('subtitle_script_selection')),
      findsOneWidget,
    );
    expect(find.bySubtype<SimpleDialog>(), findsNothing);
    expect(find.text('説明.TXT'), findsOneWidget);
    expect(find.text('台本/トラック１.md'), findsOneWidget);
    expect(find.text('book.pdf'), findsNothing);

    await tester.tap(find.text('台本/トラック１.md'));
    await tester.pumpAndSettle();
    expect(service.selectedScript, scriptPath);
  });

  testWidgets('script matching warns when the audio already has subtitles', (
    tester,
  ) async {
    const audioPath = '/path/to/subtitled_audio.mp3';
    final service = PlaybackSubtitleService(
      trackResolver: (_) => null,
      subtitleLoader: (_, _) async => SubtitleTrack(
        sourcePath: 'existing.lrc',
        cues: const [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 3),
            text: '已有字幕',
          ),
        ],
      ),
    );
    await service.load(audioPath);
    final language = AppLanguageProvider();
    final texts = _WorkTexts(const [
      WorkTextFile(
        name: 'script.md',
        relativePath: 'script.md',
        path: '/path/to/script.md',
      ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
          libraryFacadeProvider.overrideWithValue(
            _workLibrary('/path/to', audioPath),
          ),
          workTextServiceProvider.overrideWithValue(texts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: audioPath),
              generationUnavailableReason: () => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final script = find.byKey(const ValueKey('subtitle_script_tile'));
    await tester.ensureVisible(script);
    await tester.tap(script);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('subtitle_script_selection')),
      findsOneWidget,
    );
    expect(find.byType(AppDialog), findsNothing);
    await tester.tap(find.text('script.md'));
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
    expect(
      find.text(language.tr('subtitle_script_existing_title')),
      findsOneWidget,
    );
    expect(
      find.text(language.tr('subtitle_script_existing_hint')),
      findsOneWidget,
    );
    expect(find.text(language.tr('subtitle_script_continue')), findsOneWidget);

    await tester.tap(find.text(language.tr('cancel')));
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsNothing);
    expect(find.byType(SubtitleMenuSheet), findsOneWidget);
  });

  testWidgets('SubtitleMenuSheet asks before translating uncertain language', (
    tester,
  ) async {
    const audioPath = '/path/to/uncertain_audio.mp3';
    final service = PlaybackSubtitleService(
      trackResolver: (_) => null,
      subtitleLoader: (trackPath, track) async => SubtitleTrack(
        sourcePath: 'sub.srt',
        cues: const [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 5),
            text: 'はい。',
          ),
        ],
      ),
    );
    await service.load(audioPath);
    final language = AppLanguageProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SubtitleMenuSheet(
              session: _createSnapshot(trackPath: audioPath),
              generationUnavailableReason: () => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final translation = find.byKey(const ValueKey('subtitle_translate_tile'));
    expect(tester.widget<ListTile>(translation).enabled, isTrue);
    await tester.ensureVisible(translation);
    await tester.tap(translation);
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
    expect(
      find.text(language.tr('subtitle_source_confirm_japanese')),
      findsOneWidget,
    );
    expect(find.text(language.tr('subtitle_choose_language')), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byType(AppDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsOneWidget);
    expect(find.text(language.tr('subtitle_choose_language')), findsOneWidget);
    expect(find.text(language.tr('subtitle_language_zh')), findsOneWidget);
    expect(find.text(language.tr('subtitle_language_en')), findsOneWidget);
  });

  testWidgets(
    'subtitle controls scroll below the fixed menu header',
    (tester) async {
      setTestViewport(tester, const Size(550, 320));
      final captureKey = GlobalKey();
      final directory = Directory.systemTemp.createTempSync('subtitle_sheet_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final audioFile = File(
        '${directory.path}/very_long_subtitle_filename_with_multiple_words_and_japanese_字幕ファイル名を表示してもシート内に収まります.mp3',
      )..writeAsBytesSync([0]);
      final audioPath = audioFile.path;
      final service = PlaybackSubtitleService(
        trackResolver: (_) => null,
        subtitlesDirectoryResolver: () async => directory,
      );
      await tester.runAsync(
        () => service.saveDraft(
          audioPath,
          const SubtitleDraft(
            kind: SubtitleDraftKind.script,
            sourceLanguage: 'ja',
            cues: [
              SubtitleCue(
                start: Duration(seconds: 1),
                end: Duration(seconds: 3),
                text: '字幕の本文です。',
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(
              AppLanguageProvider(),
            ),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            builder: (context, child) =>
                RepaintBoundary(key: captureKey, child: child),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => showSubtitleMenuBottomSheet(
                    context: context,
                    session: _createSnapshot(trackPath: audioPath),
                    onToggleGlobalSubtitle: null,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('subtitle_version_tile')), findsNothing);
      final tile = find.byKey(const ValueKey('subtitle_import_tile'));
      final header = find.byKey(const ValueKey('subtitle_menu_header'));
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      final container = isWindows
          ? find.byKey(AppBottomSheet.dialogSurfaceKey)
          : find.byType(BottomSheet);
      final headerRect = tester.getRect(header);
      expect(
        headerRect.top - tester.getTopLeft(container).dy,
        isWindows ? AppBottomSheet.dialogTopPadding : kMinInteractiveDimension,
      );
      final tileTop = tester.getTopLeft(tile).dy;
      final scrollable = find.descendant(
        of: find.byType(SubtitleMenuSheet),
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.maxScrollExtent, greaterThan(0));

      Future<int> headerBackgroundPixel() async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = boundary.toImageSync();
        try {
          final bytes = (await tester.runAsync(image.toByteData))!;
          final point = Offset(headerRect.right - 70, headerRect.center.dy);
          return bytes.getUint32(
            (point.dy.floor() * image.width + point.dx.floor()) * 4,
          );
        } finally {
          image.dispose();
        }
      }

      final headerBackground = await headerBackgroundPixel();
      final transcribeTile = find.byKey(const ValueKey('subtitle_transcribe_tile'));
      // Put the transcription tile behind the title to expose ink escaping the viewport.
      position.jumpTo(tester.getCenter(transcribeTile).dy - headerRect.center.dy);
      await tester.pumpAndSettle();
      expect(
        tester
            .getRect(transcribeTile)
            .contains(Offset(headerRect.center.dx, headerRect.center.dy)),
        isTrue,
      );
      expect(await headerBackgroundPixel(), headerBackground);

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getRect(header), headerRect);
      expect(tester.getTopLeft(tile).dy, lessThan(tileTop));
      expect(tester.getTopLeft(scrollable).dy, greaterThan(headerRect.bottom));
      expect(
        tester.getTopLeft(scrollable).dy - headerRect.bottom,
        AppBottomSheet.headerSpacing,
      );

      await tester.tapAt(headerRect.center);
      await tester.pumpAndSettle();
      expect(find.bySubtype<SimpleDialog>(), findsNothing);
    },
    variant: kBothPlatforms,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final fileCount in [2, 30]) {
      testWidgets(
        'script selection keeps subtitle sheet geometry on $platform with $fileCount files',
        (tester) async {
          tester.view.physicalSize = platform == TargetPlatform.windows
              ? const Size(1280, 800)
              : const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          const folder = '/library/work';
          const audioPath = '/library/work/audio.mp3';
          const scriptPath = '/library/work/script.md';
          final longScriptName =
              '${List.filled(6, '長い台本ファイル名_完整显示_test_').join()}notes.txt';
          final texts = _WorkTexts([
            WorkTextFile(
              name: longScriptName,
              relativePath: longScriptName,
              path: '/library/work/$longScriptName',
            ),
            const WorkTextFile(
              name: 'script.md',
              relativePath: 'subfolder/script.md',
              path: scriptPath,
            ),
            for (var index = 2; index < fileCount; index++)
              WorkTextFile(
                name: 'script_$index.md',
                relativePath: 'very_long_script_folder_name/script_$index.md',
                path: '/library/work/script_$index.md',
              ),
          ]);
          final service = _ScriptSelectionService();
          addTearDown(service.dispose);
          final language = AppLanguageProvider();
          await language.setLanguage(AppLanguage.zh);
          addTearDown(language.dispose);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appLanguageProviderInstanceProvider.overrideWithValue(language),
                playbackSubtitleServiceProvider.overrideWithValue(service),
                libraryFacadeProvider.overrideWithValue(
                  _workLibrary(folder, audioPath),
                ),
                workTextServiceProvider.overrideWithValue(texts),
              ],
              child: MaterialApp(
                home: Scaffold(
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () => AppBottomSheet.show<void>(
                        context: context,
                        builder: (_) => ClipRect(
                          child: SubtitleMenuSheet(
                            session: _createSnapshot(trackPath: audioPath),
                            generationUnavailableReason: () => null,
                          ),
                        ),
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          final sheet = platform == TargetPlatform.windows
              ? find.byKey(AppBottomSheet.dialogSurfaceKey)
              : find.byType(BottomSheet);
          final originalRect = tester.getRect(sheet);
          final header = find.byKey(const ValueKey('subtitle_script_header'));
          final originalHeaderStyle = tester
              .widget<Text>(find.text(language.tr('subtitles')))
              .style;
          final scriptTile = find.byKey(const ValueKey('subtitle_script_tile'));
          Future<void> openScriptSelection() async {
            await tester.ensureVisible(scriptTile);
            await tester.tap(scriptTile);
            await tester.pump();
            await tester.pump(kAppFadeDuration ~/ 2);
            final selectionFade = find
                .ancestor(
                  of: find.byKey(const ValueKey('subtitle_script_selection')),
                  matching: find.bySubtype<FadeTransition>(),
                )
                .first;
            expect(
              tester.widget<FadeTransition>(selectionFade).opacity.value,
              closeTo(0.5, 0.03),
            );
            expect(tester.getRect(sheet), originalRect);
            await tester.pumpAndSettle();
          }

          await openScriptSelection();
          final selection = find.byKey(
            const ValueKey('subtitle_script_selection'),
          );
          final back = find.byKey(const ValueKey('subtitle_script_back'));
          expect(selection, findsOneWidget);
          expect(find.bySubtype<SimpleDialog>(), findsNothing);
          expect(tester.getRect(sheet), originalRect);
          expect(
            find.text('台本选择'),
            findsOneWidget,
          );
          expect(
            find.text(language.tr('subtitle_script_generate')),
            findsOneWidget,
          );
          expect(
            find.text(language.tr('subtitle_script_generate')).hitTestable(),
            findsNothing,
          );
          expect(
            tester
                .widget<Text>(
                  find.text('台本选择'),
                )
                .style,
            originalHeaderStyle,
          );
          expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
          expect(
            tester.getCenter(back).dx,
            greaterThan(tester.getCenter(header).dx),
          );
          expect(
            tester.getCenter(back).dy,
            closeTo(tester.getCenter(header).dy, 0.01),
          );
          final longTitle = find.text(longScriptName);
          expect(longTitle, findsOneWidget);
          expect(find.text('subfolder/script.md'), findsOneWidget);
          final longRow = find.ancestor(
            of: longTitle,
            matching: find.byType(ListTile),
          );
          final shortRow = find.ancestor(
            of: find.text('subfolder/script.md'),
            matching: find.byType(ListTile),
          );
          final longIcon = find.descendant(
            of: longRow,
            matching: find.byIcon(Icons.text_snippet_rounded),
          );
          expect(
            tester.renderObject<RenderParagraph>(longTitle).didExceedMaxLines,
            isFalse,
          );
          expect(
            tester.getSize(longRow).height,
            greaterThan(tester.getSize(shortRow).height),
          );
          expect(
            tester.getRect(longTitle).bottom,
            lessThanOrEqualTo(tester.getRect(longRow).bottom),
          );
          expect(
            tester.getTopLeft(longIcon).dy,
            closeTo(tester.getTopLeft(longTitle).dy, 0.01),
          );
          expect(
            tester.getCenter(longIcon).dx,
            lessThan(tester.getTopLeft(longTitle).dx),
          );
          expect(
            find.descendant(
              of: selection,
              matching: find.byWidgetPredicate(
                (widget) => widget is RawScrollbar,
              ),
            ),
            findsNothing,
          );
          if (fileCount > 2) {
            final scrollable = tester.state<ScrollableState>(
              find.descendant(of: selection, matching: find.byType(Scrollable)),
            );
            expect(scrollable.position.maxScrollExtent, greaterThan(0));
            scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
            await tester.pump();
            expect(
              find
                  .text(
                    'very_long_script_folder_name/script_${fileCount - 1}.md',
                  )
                  .hitTestable(),
              findsOneWidget,
            );
            expect(tester.getRect(sheet), originalRect);
          }
          await tester.tap(back);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(selection, findsOneWidget);
          expect(tester.getRect(sheet), originalRect);
          await tester.pumpAndSettle();
          expect(selection, findsNothing);
          expect(find.text(language.tr('subtitles')), findsOneWidget);
          expect(tester.getRect(sheet), originalRect);
          await openScriptSelection();
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(selection, findsNothing);
          expect(sheet, findsOneWidget);
          expect(tester.getRect(sheet), originalRect);
          await openScriptSelection();
          await tester.tap(find.text('subfolder/script.md'));
          await tester.pumpAndSettle();
          expect(service.selectedScript, scriptPath);
          expect(selection, findsNothing);
          expect(sheet, findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(sheet, findsNothing);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }
  }

  testWidgets(
    'translation language dialog displays styled header, language badges, and close button',
    (tester) async {
      const audioPath = '/path/to/japanese_audio.mp3';
      final service = PlaybackSubtitleService(
        trackResolver: (_) => null,
        subtitleLoader: (trackPath, track) async => SubtitleTrack(
          sourcePath: 'sub.srt',
          cues: const [
            SubtitleCue(
              start: Duration(seconds: 1),
              end: Duration(seconds: 5),
              text: '今日は天気がいいですね。どこへ行きましょうか。',
            ),
          ],
        ),
      );
      await service.load(audioPath);
      final language = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: _createSnapshot(trackPath: audioPath),
                generationUnavailableReason: () => null,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final translateTile = find.byKey(const ValueKey('subtitle_translate_tile'));
      await tester.ensureVisible(translateTile);
      await tester.tap(translateTile);
      await tester.pumpAndSettle();

      final dialogFinder = find.byType(AppDialog);
      expect(dialogFinder, findsOneWidget);
      expect(
        find.descendant(
          of: dialogFinder,
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(
        find.byIcon(Icons.translate_rounded),
        findsNWidgets(2),
      ); // tile + dialog header
      expect(
        find.text(language.tr('subtitle_choose_language')),
        findsOneWidget,
      );
      expect(find.text(language.tr('subtitle_translate_hint')), findsOneWidget);
      expect(find.text('ZH'), findsOneWidget);
      expect(find.text('EN'), findsOneWidget);
      expect(
        find.text(language.tr('subtitle_language_en_secondary')),
        findsOneWidget,
      );
      expect(find.text(language.tr('subtitle_language_zh')), findsOneWidget);
      expect(find.text(language.tr('subtitle_language_en')), findsOneWidget);

      final expectedRadius = BorderRadius.circular(
        AppDesignTokens.of(tester.element(dialogFinder)).radiusCard,
      );
      // Verify item highlight indicators are rounded rectangles conforming to items
      final langInkWells = tester.widgetList<AppEntryInkWell>(
        find.descendant(
          of: dialogFinder,
          matching: find.byType(AppEntryInkWell),
        ),
      ).where((i) => i.borderRadius != null).toList();
      expect(langInkWells, hasLength(2));
      for (final inkWell in langInkWells) {
        expect(inkWell.borderRadius, expectedRadius);
      }

      final langMaterials = tester.widgetList<Material>(
        find.descendant(
          of: dialogFinder,
          matching: find.byType(Material),
        ),
      ).where((m) => m.shape is RoundedRectangleBorder && (m.shape as RoundedRectangleBorder).borderRadius == expectedRadius);
      expect(langMaterials, hasLength(2));

      // Verify cancel button dismisses dialog
      final cancelButton = find.descendant(
        of: dialogFinder,
        matching: find.text(language.tr('cancel')),
      );
      expect(cancelButton, findsOneWidget);
      await tester.tap(cancelButton);
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsNothing);
    },
  );

  testWidgets(
    'subtitle menu action rows omit description text',
    (tester) async {
      const audioPath = '/path/to/japanese_audio.mp3';
      final service = _RecordingGenerationService(_PendingGenerationEngine());
      await service.load(audioPath);
      final language = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: _createSnapshot(trackPath: audioPath),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final importTile = tester.widget<ListTile>(
        find.byKey(const ValueKey('subtitle_import_tile')),
      );
      final scriptTile = tester.widget<ListTile>(
        find.byKey(const ValueKey('subtitle_script_tile')),
      );
      final translateTile = tester.widget<ListTile>(
        find.byKey(const ValueKey('subtitle_translate_tile')),
      );

      expect(importTile.subtitle, isNull);
      expect(scriptTile.subtitle, isNull);
      expect(translateTile.subtitle, isNull);
      expect(find.text(language.tr('subtitle_script_hint')), findsNothing);
      expect(find.text(language.tr('subtitle_translate_hint')), findsNothing);
    },
  );

  testWidgets(
    'subtitle import and timed script selection keep captured trackPath and mark importing',
    (tester) async {
      const folderPath = '/work/folder';
      const trackA = '$folderPath/track_a.mp3';
      const trackB = '$folderPath/track_b.mp3';
      const scriptPath = '$folderPath/timed_script.txt';
      final service = _CapturedTrackSubtitleService();
      final library = _workLibrary(folderPath, trackA);
      final workTexts = _WorkTexts(const [
        WorkTextFile(
          name: 'timed_script.txt',
          path: scriptPath,
          relativePath: 'timed_script.txt',
        ),
      ]);
      final language = AppLanguageProvider();
      final pickerCompleter = Completer<FilePickerResult?>();
      final previousPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _AsyncSubtitleFilePicker(
        pickerCompleter.future,
      );
      addTearDown(() => FilePickerPlatform.instance = previousPicker);

      final currentTrack = ValueNotifier<String>(trackA);
      addTearDown(currentTrack.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
            libraryFacadeProvider.overrideWithValue(library),
            workTextServiceProvider.overrideWithValue(workTexts),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<String>(
                valueListenable: currentTrack,
                builder: (_, path, _) => SubtitleMenuSheet(
                  session: _createSnapshot(trackPath: path),
                  generationUnavailableReason: () => null,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Start _pickSubtitleFile on trackA, then switch session to trackB while picker is open.
      await tester.tap(find.byKey(const ValueKey('subtitle_import_tile')));
      await tester.pump();
      currentTrack.value = trackB;
      await tester.pump();
      pickerCompleter.complete(
        FilePickerResult([
          PlatformFile(
            name: 'imported.srt',
            path: '$folderPath/imported.srt',
            size: 16,
          ),
        ]),
      );
      await tester.pumpAndSettle();

      expect(service.overwriteCheckedPaths, [trackA]);
      expect(service.importedTrackPaths, [trackA]);

      // Let import feedback close before tapping the compact file-selection menu.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      // 2) Reset back to trackA, open script list, pick timed script, and switch to trackB
      //    while isTimedSubtitleFile is pending.
      currentTrack.value = trackA;
      await tester.pumpAndSettle();
      service.overwriteCheckedPaths.clear();
      service.importedTrackPaths.clear();
      service.timedCheckGate = Completer<bool>();

      await tester.tap(find.byKey(const ValueKey('subtitle_script_tile')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('timed_script.txt'));
      await tester.pump();

      // _selectScriptFile sets _importing = true while awaiting isTimedSubtitleFile,
      // so the import tile is disabled during the async check.
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('subtitle_import_tile')),
            )
            .onTap,
        isNull,
      );

      currentTrack.value = trackB;
      await tester.pump();
      service.timedCheckGate!.complete(true);
      await tester.pumpAndSettle();

      expect(service.overwriteCheckedPaths, [trackA]);
      expect(service.importedTrackPaths, [trackA]);
    },
  );

  testWidgets(
    'transcribe tile confirms overwrite, writes same-name SRT preserving translations, and handles noMatch',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'subtitle_transcribe_menu_',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final audioFile = File(p.join(directory.path, 'voice.mp3'))
        ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
      final oldLrc = File(p.join(directory.path, 'voice.lrc'))
        ..writeAsStringSync('[00:01.00]旧字幕\n[00:02.00]\n');
      final alternate = File(p.join(directory.path, 'voice.vtt'))
        ..writeAsStringSync('WEBVTT\n\n00:01.000 --> 00:02.000\n別の字幕\n');
      final existingTranslated = File(
        p.join(directory.path, 'voice.mp3.translated.zh-CN.srt'),
      )..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n旧字幕\n旧译文\n');

      final engine = _StubTranscriptionEngine(
        models: _ReadyModelStore(),
        cues: const [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 4),
            text: '耳元で囁いています。',
          ),
        ],
      );
      final service = PlaybackSubtitleService(
        trackResolver: (_) => null,
        aiEngine: engine,
        subtitlesDirectoryResolver: () async => directory,
      );
      addTearDown(service.dispose);
      await tester.runAsync(() => service.load(audioFile.path));

      final language = AppLanguageProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SubtitleMenuSheet(
                session: _createSnapshot(trackPath: audioFile.path),
                generationUnavailableReason: () => null,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final transcribeTile = find.byKey(
        const ValueKey('subtitle_transcribe_tile'),
      );
      expect(tester.widget<ListTile>(transcribeTile).enabled, isTrue);

      // 1) Cancel overwrite confirmation -> old LRC remains untouched.
      await tester.ensureVisible(transcribeTile);
      await tester.tap(transcribeTile);
      await _waitForImportAction(
        tester,
        () => find.byType(AppDialog).evaluate().isNotEmpty,
      );
      expect(
        find.text(language.tr('subtitle_transcribe_overwrite_hint')),
        findsOneWidget,
      );
      await tester.tap(find.text(language.tr('cancel')));
      await tester.pumpAndSettle();
      expect(oldLrc.existsSync(), isTrue);
      expect(service.generationJob, isNull);

      // 2) Confirm overwrite -> writes voice.srt, removes old voice.lrc, keeps translation.
      await tester.tap(transcribeTile);
      await _waitForImportAction(
        tester,
        () => find.byType(AppDialog).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(language.tr('subtitle_import_overwrite')));
      await _waitForImportAction(
        tester,
        () =>
            service.generationJob?.status == SubtitleGenerationStatus.completed,
      );
      await tester.pumpAndSettle();

      final generatedSrt = File(p.join(directory.path, 'voice.srt'));
      expect(generatedSrt.existsSync(), isTrue);
      expect(generatedSrt.readAsStringSync(), contains('耳元で囁いています。'));
      expect(oldLrc.existsSync(), isFalse);
      expect(alternate.existsSync(), isTrue);
      expect(existingTranslated.existsSync(), isTrue);
      expect(
        service.trackSync(audioFile.path)?.cues.single.text,
        '耳元で囁いています。',
      );

      // Close completed dialog.
      await tester.tap(find.text(language.tr('close')));
      await tester.pumpAndSettle();

      // 3) Run again with empty cues -> shows speech-specific noMatch text.
      engine.cues = const [];
      await tester.ensureVisible(transcribeTile);
      await tester.tap(transcribeTile);
      await _waitForImportAction(
        tester,
        () => find.byType(AppDialog).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(language.tr('subtitle_import_overwrite')));
      await _waitForImportAction(
        tester,
        () => service.generationJob?.status == SubtitleGenerationStatus.noMatch,
      );
      await tester.pumpAndSettle();
      expect(
        find.text(language.tr('subtitle_no_speech_detected')),
        findsWidgets,
      );
    },
  );
}

final class _AsyncSubtitleFilePicker extends FilePickerPlatform {
  _AsyncSubtitleFilePicker(this.resultFuture);

  final Future<FilePickerResult?> resultFuture;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    void Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) => resultFuture;
}

class _CapturedTrackSubtitleService extends PlaybackSubtitleService {
  _CapturedTrackSubtitleService() : super(trackResolver: (_) => null);

  final List<String> overwriteCheckedPaths = <String>[];
  final List<String> importedTrackPaths = <String>[];
  Completer<bool>? timedCheckGate;

  @override
  Future<bool> isTimedSubtitleFile(String filePath) =>
      timedCheckGate?.future ?? Future<bool>.value(false);

  @override
  Future<bool> hasLocalSubtitleFile(
    String trackPath, {
    bool includeImported = true,
  }) async {
    overwriteCheckedPaths.add(trackPath);
    return false;
  }

  @override
  Future<SubtitleTrack?> importSubtitle(
    String trackPath,
    String subtitlePath, {
    String? fileName,
    bool overwrite = false,
  }) async {
    importedTrackPaths.add(trackPath);
    return SubtitleTrack(
      sourcePath: subtitlePath,
      cues: const [
        SubtitleCue(
          start: Duration.zero,
          end: Duration(seconds: 2),
          text: 'Imported',
        ),
      ],
    );
  }
}

class _StubTranscriptionEngine extends SubtitleAiEngine {
  _StubTranscriptionEngine({required super.models, required this.cues});

  List<SubtitleCue> cues;

  @override
  Future<SubtitleDraft?> prepareTranscription(
    String trackPath, {
    SubtitleProgressCallback? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) async {
    onProgress?.call(const SubtitleTaskProgress('transcribing', 0.5, '50%'));
    if (cues.isEmpty) return null;
    return SubtitleDraft(
      cues: cues,
      kind: SubtitleDraftKind.transcription,
      sourceLanguage: 'ja',
    );
  }
}
