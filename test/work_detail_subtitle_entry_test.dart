import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/app/presentation/work_detail_navigation.dart';
import 'package:doujin_audio/app/presentation/work_detail_pane.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/app_edit_panel.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_work_detail_sheet.dart';
import 'package:doujin_audio/features/library/application/work_text_service.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_entries.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_entry_tile.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_page.dart';
import 'package:doujin_audio/features/library/presentation/work_text_viewer_page.dart';
import 'package:doujin_audio/features/player/presentation/playlist/subtitle_editor_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

class _WorkSubtitleGateway extends Fake implements FileCachePlatformGateway {
  _WorkSubtitleGateway(this.entries);

  final List<Map<String, String>> entries;

  @override
  Future<List<Map<String, String>>> discoverWorkTexts(String folderPath) async =>
      entries;

  @override
  Future<Uint8List?> readDocumentBytes(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }
}

class _RemoteSubtitleWork implements RemoteWorkDetail {
  _RemoteSubtitleWork(this.directory);

  final WorkDirectorySource directory;

  @override
  String get title => 'Remote Subtitle Work';
  @override
  String get folderName => '';
  @override
  Object get navigationKey => ('remote-subtitle-test', 'RJ999001');
  @override
  RemoteWorkDetail watchLatest(ref) => this;
  @override
  String get workCode => 'RJ999001';
  @override
  String get rjCode => 'RJ999001';
  @override
  String get circleName => 'Circle';
  @override
  bool get hasSubtitle => true;
  @override
  List<String> get voiceActors => const [];
  @override
  List<String> get tags => const [];
  @override
  String? get preferredCoverUrl => null;
  @override
  List<String?> get alternateCoverUrls => const [];
  @override
  WorkDirectorySource? cachedDirectory(ref) => directory;
  @override
  Future<void> initialize(ref) async {}
  @override
  Future<WorkDirectorySource> refreshDirectory(
    ref, {
    bool forceRefresh = true,
  }) async => directory;
  @override
  String directoryErrorLabel(i18n, error) => 'error';
  @override
  bool get supportsReview => false;
  @override
  watchReview(ref) => (listenStatus: null, userRating: null, reviewText: '');
  @override
  bool syncsReviewWithCloud(ref) => false;
  @override
  Future<void> saveReview(context, ref, draft) async {}
  @override
  bool get supportsEditInfo => false;
  @override
  Future<RemoteWorkDetail?> editInfo(context, ref) async => null;
  @override
  bool get supportsEntryMutation => false;
  @override
  bool get playable => true;
  @override
  Future<bool> renameEntry(context, ref, item) async => false;
  @override
  Future<bool> setEntryAsCover(context, ref, item) async => false;
  @override
  Future<void> download(context) async {}
  @override
  Future<bool> play(ref, item) async => true;
  @override
  Future<MusicTrack?> queueTrack(ref, item) async => null;
  @override
  Future<bool> addToPlaylist(ref, item) async => true;
}

Future<void> _settleWorkDetail(WidgetTester tester) async {
  await pumpAndSettleWithAsync(tester);
  await tester.pump(UiInteractionCoordinator.instance.idleDelay);
  await pumpAndSettleWithAsync(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'local work file tree displays subtitle files, opens editor in right pane, and preserves available context actions',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      setTestViewport(tester, const Size(1280, 800));
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('work_detail_subtitle_test_'),
      );
      addTearDown(() async {
        if (tempDir != null && await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final workDir = Directory(path.join(tempDir!.path, 'WorkA'));
      final audioFile = File(path.join(workDir.path, '01_track.mp3'));
      final subtitleFile = File(path.join(workDir.path, '01_track.srt'));
      final scriptFile = File(path.join(workDir.path, 'readme.txt'));
      await tester.runAsync(() async {
        await workDir.create(recursive: true);
        await audioFile.writeAsBytes(const <int>[0]);
        await subtitleFile.writeAsString(
          '1\n00:00:01,000 --> 00:00:03,000\nHello subtitle\n',
        );
        await scriptFile.writeAsString('Script text');
      });

      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      fixture.library.addWatchedFolder(workDir.path, notify: false);
      fixture.library.addTracks([
        MusicTrack(
          path: audioFile.path,
          displayName: '01_track.mp3',
          groupKey: workDir.path,
          groupTitle: 'WorkA',
          groupSubtitle: workDir.path,
          isSingle: false,
          fileSizeBytes: 120,
        ),
      ], persist: false);

      final gateway = _WorkSubtitleGateway([
        {
          'name': '01_track.srt',
          'relativePath': '01_track.srt',
          'path': subtitleFile.path,
          'fileSizeBytes': '${await tester.runAsync(subtitleFile.length)}',
        },
        {
          'name': 'readme.txt',
          'relativePath': 'readme.txt',
          'path': scriptFile.path,
          'fileSizeBytes': '${await tester.runAsync(scriptFile.length)}',
        },
      ]);
      final textService = WorkTextService(
        platformGateway: gateway,
        discoverImages: (_) async => const [],
      );
      addTearDown(textService.dispose);
      await tester.runAsync(() => textService.findWorkTextFiles(workDir.path));
      await tester.runAsync(() => textService.findWorkImageFiles(workDir.path));

      final rootKey = GlobalKey<NavigatorState>();
      final navigation = WorkDetailNavigation(rootNavigatorKey: rootKey);
      addTearDown(navigation.dispose);
      final target = AudioDetailTarget.libraryRootFolder(workDir.path);
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;

      await tester.pumpWidget(
        fixture.build(
          WorkDetailNavigationScope(
            navigation: navigation,
            isLandscape: isWindows,
            child: WorkDetailPane(
              isLandscape: isWindows,
              sidebarWidth: 0,
              child: const Scaffold(
                key: ValueKey('left_main_pane'),
                body: Center(child: Text('Left Main Content')),
              ),
            ),
          ),
          overrides: [workTextServiceProvider.overrideWithValue(textService)],
        ),
      );
      await tester.pumpAndSettle();

      unawaited(
        navigation.open<void>(
          ('local', target),
          (routeContext) => buildAppPageRoute<void>(
            context: routeContext,
            settings: const RouteSettings(name: workDetailRouteName),
            child: WorkDetailPage.forLocal(
              target: target,
              initialDetail: AudioDetail.empty(target),
            ),
          ),
        ),
      );
      await _settleWorkDetail(tester);

      final pane = find.byKey(const ValueKey('work_detail_pane'));
      final subtitleTile = find.descendant(
        of: pane,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is WorkDetailEntryTile &&
              widget.item.type == WorkEntryType.subtitle &&
              widget.item.name == '01_track.srt',
        ),
      );
      expect(subtitleTile, findsOneWidget);
      expect(
        find.descendant(
          of: subtitleTile,
          matching: find.byIcon(AppDesignTokens.subtitleFileIcon),
        ),
        findsOneWidget,
      );

      // Verify available actions in context menu on the subtitle file.
      final menuEntries = tester
          .widget<WorkDetailEntryTile>(subtitleTile)
          .menuEntries
          .where((entry) => entry.enabled && entry.value != null)
          .map((entry) => entry.value!)
          .toList();
      expect(
        menuEntries,
        isWindows
            ? [
                WorkEntryAction.open,
                WorkEntryAction.openContainingFolder,
                WorkEntryAction.copy,
                WorkEntryAction.rename,
              ]
            : [
                WorkEntryAction.open,
                WorkEntryAction.copy,
                WorkEntryAction.rename,
              ],
      );

      if (isWindows) {
        final gesture = await tester.startGesture(
          tester.getCenter(subtitleTile),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text(fixture.languageProvider.tr('open')), findsOneWidget);
        expect(
          find.text(fixture.languageProvider.tr('copy_name')),
          findsOneWidget,
        );
        expect(
          find.text(fixture.languageProvider.tr('rename')),
          findsOneWidget,
        );
        expect(
          find.text(fixture.languageProvider.tr('open_containing_folder')),
          findsOneWidget,
        );
        expect(find.text(fixture.languageProvider.tr('play')), findsNothing);
        expect(
          find.text(fixture.languageProvider.tr('audio_detail_set_cover')),
          findsNothing,
        );
        expect(find.text(fixture.languageProvider.tr('remove')), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }

      // Opening the plain text file should not include subtitles in script list.
      final textTile = find.descendant(
        of: pane,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is WorkDetailEntryTile &&
              widget.item.type == WorkEntryType.text &&
              widget.item.name == 'readme.txt',
        ),
      );
      await tester.tap(textTile);
      await _settleWorkDetail(tester);
      final viewer = tester.widget<WorkTextViewerPage>(
        find.descendant(of: pane, matching: find.byType(WorkTextViewerPage)),
      );
      expect(viewer.files.map((file) => file.name), ['readme.txt']);
      await navigation.navigatorKey.currentState!.maybePop();
      await _settleWorkDetail(tester);

      // Clicking the subtitle file enters SubtitleEditorPage inside the right pane.
      await tester.tap(subtitleTile);
      await _settleWorkDetail(tester);

      final editorInPane = find.descendant(
        of: pane,
        matching: find.byType(SubtitleEditorPage),
      );
      expect(editorInPane, findsOneWidget);
      if (isWindows) {
        expect(find.text('Left Main Content'), findsOneWidget);
      }
      expect(find.text('Hello subtitle'), findsOneWidget);

      // Edit and save from the right-pane subtitle editor.
      await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Edited in right pane');
      final saveInput = find.descendant(
        of: find.byType(AppEditPanelForm),
        matching: find.widgetWithText(
          FilledButton,
          fixture.languageProvider.tr('save'),
        ),
      );
      await tester.ensureVisible(saveInput);
      await tester.tap(saveInput);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subtitle_save_button')));
      await _settleWorkDetail(tester);

      final updatedDisk = await tester.runAsync(subtitleFile.readAsString);
      expect(updatedDisk, contains('Edited in right pane'));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'remote work file tree displays subtitle files with read-only editor and filtered menu',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      setTestViewport(tester, const Size(1280, 800));
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('work_detail_remote_sub_test_'),
      );
      addTearDown(() async {
        if (tempDir != null && await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final subFile = File(path.join(tempDir!.path, 'sub.lrc'));
      await tester.runAsync(
        () => subFile.writeAsString('[00:01.00]Remote lyric\n[00:03.00]\n'),
      );

      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      final directory = AsmrWorkDirectoryInput([
        AsmrTrackFile(
          hash: 'sub1',
          title: 'sub.lrc',
          type: 'text',
          streamUrl: subFile.path,
          downloadUrl: null,
          lowQualityUrl: null,
          duration: Duration.zero,
          size: 32,
          children: const [],
          workId: 1,
          workTitle: 'Remote Subtitle Work',
          sourceId: 'RJ999001',
          relativePath: 'sub.lrc',
        ),
      ]);
      await tester.runAsync(directory.load);

      final rootKey = GlobalKey<NavigatorState>();
      final navigation = WorkDetailNavigation(rootNavigatorKey: rootKey);
      addTearDown(navigation.dispose);

      await tester.pumpWidget(
        fixture.build(
          WorkDetailNavigationScope(
            navigation: navigation,
            isLandscape: true,
            child: const WorkDetailPane(
              isLandscape: true,
              sidebarWidth: 0,
              child: Scaffold(body: Text('Main')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final work = _RemoteSubtitleWork(directory);
      unawaited(
        navigation.open<void>(
          work.navigationKey,
          (routeContext) => buildAppPageRoute<void>(
            context: routeContext,
            settings: const RouteSettings(name: workDetailRouteName),
            child: WorkDetailPage.forRemote(work: work),
          ),
        ),
      );
      await _settleWorkDetail(tester);

      final pane = find.byKey(const ValueKey('work_detail_pane'));
      final subtitleTile = find.descendant(
        of: pane,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is WorkDetailEntryTile &&
              widget.item.type == WorkEntryType.subtitle &&
              widget.item.name == 'sub.lrc',
        ),
      );
      expect(subtitleTile, findsOneWidget);
      final menuEntries = tester
          .widget<WorkDetailEntryTile>(subtitleTile)
          .menuEntries
          .where((entry) => entry.enabled && entry.value != null)
          .map((entry) => entry.value!)
          .toList();
      expect(menuEntries, [WorkEntryAction.open, WorkEntryAction.copy]);

      await tester.tap(subtitleTile);
      await _settleWorkDetail(tester);

      final editorInPane = find.descendant(
        of: pane,
        matching: find.byType(SubtitleEditorPage),
      );
      expect(editorInPane, findsOneWidget);
      expect(find.text('Remote lyric'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('subtitle_save_button')),
        findsNothing,
      );
    },
  );
}
