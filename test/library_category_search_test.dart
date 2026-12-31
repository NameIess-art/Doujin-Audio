import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/widgets/search_highlight.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/voice_actor_label.dart';
import 'package:doujin_audio/features/library/presentation/library_search_page.dart';
import 'package:doujin_audio/features/library/presentation/library_search_all_results.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_tree_widgets.dart';
import 'package:doujin_audio/features/library/presentation/library_tab_ui_helpers.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/application/library_snapshot_cache_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/runtime_test_models.dart';

class _FixedCategorySnapshotCache extends LibrarySnapshotCacheService {
  _FixedCategorySnapshotCache({
    required super.libraryService,
    required super.detailCacheService,
    required this.snapshot,
  }) : super(
         treeSnapshotBuilder: (payload) async => LibraryTreeSnapshot(
           tree: payload.tracks.map(TrackNode.new).toList(),
           leafFolderCount: 0,
         ),
       );

  AudioLibraryCategorySnapshot snapshot;
  int requests = 0;
  @override
  AudioLibraryCategorySnapshot get categorySnapshotSync => snapshot;

  @override
  Future<AudioLibraryCategorySnapshot> categorySnapshot({
    required VoidCallback onCommitted,
    bool Function()? isActive,
  }) async {
    requests++;
    return snapshot;
  }
}

void main() {
  AppRuntimeTestFixture.initialize();
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'cold search waits for route entrance before querying on $platform',
      (tester) async {
        final interaction = UiInteractionCoordinator.instance;
        interaction.resetForTest();
        addTearDown(interaction.resetForTest);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final cache = _FixedCategorySnapshotCache(
          libraryService: fixture.libraryService,
          detailCacheService: fixture.library.detailCacheService,
          snapshot: AudioLibraryCategorySnapshot(
            entries: const [],
            structureRevision: -1,
            detailRevision: -1,
          ),
        );
        final library = LibraryFacade.create(
          databaseRepository: fixture.persistenceRepository,
          service: fixture.libraryService,
          detailCacheService: fixture.library.detailCacheService,
          snapshotCacheService: cache,
          coverArtworkCacheService: fixture.library.coverArtworkCacheService,
        );
        final observer = UiInteractionNavigatorObserver();
        addTearDown(observer.dispose);
        await tester.pumpWidget(
          fixture.build(
            const Text('Search home'),
            navigatorObservers: [observer],
            overrides: [libraryFacadeProvider.overrideWithValue(library)],
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.text('Search home'));
        unawaited(
          Navigator.of(context).push(
            buildAppPageRoute<void>(
              context: context,
              child: const LibrarySearchPage(),
              separateHeader: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(interaction.isVisualUpdateDeferred, isTrue);
        expect(cache.requests, 0);
        await tester.pumpAndSettle();
        expect(cache.requests, 1);
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'local search suggests terms and waits for confirmation on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        UiInteractionCoordinator.instance.resetForTest();
        addTearDown(UiInteractionCoordinator.instance.resetForTest);
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final tracks = [
          for (final title in ['Alpha', 'Beta'])
            testMusicTrack(
              name: title,
              path: '/$title.mp3',
              groupKey: '/$title.mp3',
              groupTitle: title,
              isSingle: true,
            ),
        ];
        fixture.library.addTracks(tracks, persist: false);
        final cache = _FixedCategorySnapshotCache(
          libraryService: fixture.libraryService,
          detailCacheService: fixture.library.detailCacheService,
          snapshot: AudioLibraryCategorySnapshot(
            entries: [
              for (final title in ['Alpha', 'Beta'])
                _createEntry(
                  title: title,
                  path: '/$title.mp3',
                  tags: ['ASMR', if (title == 'Alpha') 'Sleep'],
                  voiceActors: ['Voice'],
                  circleName: 'Circle',
                ),
            ],
            structureRevision: fixture.library.structureRevision,
            detailRevision: fixture.library.detailCacheService.revision,
          ),
        );
        final library = LibraryFacade.create(
          databaseRepository: fixture.persistenceRepository,
          service: fixture.libraryService,
          detailCacheService: fixture.library.detailCacheService,
          snapshotCacheService: cache,
          coverArtworkCacheService: fixture.library.coverArtworkCacheService,
        );
        await tester.runAsync(
          fixture.library.coverArtworkCacheService.initialize,
        );
        await tester.pumpWidget(
          fixture.build(
            const LibrarySearchPage(),
            overrides: [libraryFacadeProvider.overrideWithValue(library)],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsOneWidget,
        );
        expect(find.byType(LibraryTreeItem), findsNothing);
        final scaffold = tester
            .widget<AppSearchPageScaffold<AudioLibraryCategoryType>>(
              find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
            );
        expect(scaffold.categories, isEmpty);
        expect(scaffold.onConfirm, isNull);
        expect(find.text('搜索历史'), findsOneWidget);
        expect(find.text('声优'), findsOneWidget);
        expect(find.text('标签'), findsOneWidget);
        final voice = find.descendant(
          of: find.byKey(const ValueKey('library_search_voices')),
          matching: find.byType(VoiceActorLabel),
        );
        expect(tester.widget<VoiceActorLabel>(voice).name, 'Voice');
        final avatar = find.descendant(of: voice, matching: find.byType(ClipOval));
        final name = find.descendant(of: voice, matching: find.text('Voice'));
        expect(tester.getRect(avatar).right, lessThan(tester.getRect(name).left));
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('library_search_tags')),
            matching: find.byType(VoiceActorLabel),
          ),
          findsNothing,
        );
        await tester.tap(avatar);
        await tester.pumpAndSettle();
        final field = find.byKey(const ValueKey('app_search_field'));
        expect(tester.widget<TextField>(field).controller!.text, 'Voice');
        expect(
          tester
              .widget<AppSearchSuggestionSection>(
                find.byKey(const ValueKey('library_search_voices')),
              )
              .isSelected('Voice'),
          isTrue,
        );
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('library_search_voices')),
            matching: find.text('Voice'),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        await tester.enterText(field, 'Alpha, ASMR');
        await tester.pumpAndSettle();
        final draftScaffold = tester.widget(
          find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
        );
        await tester.enterText(field, 'Alpha, AS');
        await tester.pumpAndSettle();
        expect(
          tester.widget(
            find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
          ),
          same(draftScaffold),
          reason: 'Ongoing draft input only updates suggestion selections.',
        );
        await tester.enterText(field, 'Alpha, ASMR');
        await tester.pumpAndSettle();
        expect(find.byType(LibraryTreeItem), findsNothing);
        expect(fixture.settings.librarySearchHistory, isEmpty);
        tester
            .widget<AppSearchPageScaffold<AudioLibraryCategoryType>>(
              find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
            )
            .onConfirm!();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('search_/Alpha.mp3')), findsOneWidget);
        expect(find.byKey(const ValueKey('search_/Beta.mp3')), findsNothing);
        expect(fixture.settings.librarySearchHistory, ['Alpha, ASMR']);
        final resultElement = tester.element(
          find.byType(LibrarySearchAllResults),
        );
        tester
            .widget<AppSearchPageScaffold<AudioLibraryCategoryType>>(
              find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
            )
            .onSubmitted('Alpha, ASMR');
        await tester.pumpAndSettle();
        expect(
          tester.element(find.byType(LibrarySearchAllResults)),
          same(resultElement),
          reason: 'Repeated confirmation reuses the existing query cache.',
        );
        final item = tester.widget<LibraryTreeItem>(
          find.byType(LibraryTreeItem).first,
        );
        item.onLongPress!();
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<LibraryTreeItem>(find.byType(LibraryTreeItem).first)
              .isSelected,
          isTrue,
        );
        expect(
          tester
              .widget<AppSearchPageScaffold<AudioLibraryCategoryType>>(
                find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
              )
              .showConfirmButton,
          isFalse,
        );
        expect(find.byKey(const ValueKey('app_search_confirm')), findsNothing);
        (tester
                    .widget<AppSearchPageScaffold<AudioLibraryCategoryType>>(
                      find.byType(
                        AppSearchPageScaffold<AudioLibraryCategoryType>,
                      ),
                    )
                    .controlsOverlay
                as LibraryBatchSelectionHeader)
            .onExit();
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('app_search_element_summary')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search_/Alpha.mp3')), findsOneWidget);
        await tester.enterText(field, 'Beta');
        await tester.pumpAndSettle();
        expect(find.byType(LibraryTreeItem), findsNothing);
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsOneWidget,
        );
        final historyItem = find.descendant(
          of: find.byKey(const ValueKey('library_search_history')),
          matching: find.text('Alpha, ASMR'),
        );
        Future<void> openHistoryMenu(Finder item) async {
          if (platform == TargetPlatform.windows) {
            await tester.tap(
              item,
              buttons: kSecondaryMouseButton,
              kind: PointerDeviceKind.mouse,
            );
          } else {
            await tester.longPress(item);
          }
          await tester.pumpAndSettle();
        }

        final messenger = tester.binding.defaultBinaryMessenger;
        String? copiedQuery;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copiedQuery = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await openHistoryMenu(historyItem);
        await tester.tap(find.text('复制关键词'));
        await tester.pumpAndSettle();
        expect(copiedQuery, 'Alpha, ASMR');
        expect(tester.widget<TextField>(field).controller!.text, 'Beta');
        expect(find.byType(LibraryTreeItem), findsNothing);

        await tester.tap(historyItem);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search_/Alpha.mp3')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('app_search_element_summary')));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, 'Alpha, ASMR');
        await tester.enterText(field, 'Beta');
        await tester.showKeyboard(field);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search_/Beta.mp3')), findsOneWidget);
        tester
            .widget<AppSearchPageScaffold<AudioLibraryCategoryType>>(
              find.byType(AppSearchPageScaffold<AudioLibraryCategoryType>),
            )
            .onCloseOrClear();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsOneWidget,
        );
        expect(find.byType(LibraryTreeItem), findsNothing);
        await tester.enterText(field, 'Keep draft');
        await tester.pumpAndSettle();
        await openHistoryMenu(
          find.descendant(
            of: find.byKey(const ValueKey('library_search_history')),
            matching: find.text('Beta'),
          ),
        );
        await tester.tap(find.text('移除这条历史'));
        await tester.pumpAndSettle();
        expect(fixture.settings.slice.state.librarySearchHistory, [
          'Alpha, ASMR',
        ]);
        expect(tester.widget<TextField>(field).controller!.text, 'Keep draft');
        expect(find.byType(LibraryTreeItem), findsNothing);
        final historyBeforeClear =
            fixture.settings.slice.state.librarySearchHistory;
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('library_search_history')),
            matching: find.byTooltip('清空'),
          ),
        );
        await tester.pumpAndSettle();
        expect(fixture.settings.slice.state.librarySearchHistory, isEmpty);
        expect(tester.widget<TextField>(field).controller!.text, 'Keep draft');
        expect(find.text('搜索历史已清空'), findsOneWidget);
        await tester.tap(find.text('撤销 (5s)'));
        await tester.pumpAndSettle();
        expect(
          fixture.settings.slice.state.librarySearchHistory,
          historyBeforeClear,
        );
        expect(tester.widget<TextField>(field).controller!.text, 'Keep draft');
        expect(tester.takeException(), isNull);
        await tester.enterText(field, 'ASMR');
        await tester.pumpAndSettle();
        await tester.tap(find.text('至少包含 0'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('library_search_tags')),
            matching: find.text('ASMR'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('必须包含 0'), findsOneWidget);
        expect(find.text('至少包含 1'), findsOneWidget);
        expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '至少包含 1'))
              .showCheckmark,
          isFalse,
        );
        await tester.enterText(field, 'ASMR（Sleep）(Ocean)');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search_/Alpha.mp3')), findsOneWidget);
        expect(find.byKey(const ValueKey('search_/Beta.mp3')), findsNothing);
        final summary = find.byKey(
          const ValueKey('app_search_element_summary'),
        );
        final sleep = find.descendant(
          of: summary,
          matching: find.widgetWithText(InputChip, 'Sleep'),
        );
        tester.widget<InputChip>(sleep).onDeleted!();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search_/Alpha.mp3')), findsNothing);
        final ocean = find.descendant(
          of: summary,
          matching: find.widgetWithText(InputChip, 'Ocean'),
        );
        tester.widget<InputChip>(ocean).onDeleted!();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('search_/Beta.mp3')), findsOneWidget);
        final asmr = find.descendant(
          of: summary,
          matching: find.widgetWithText(InputChip, 'ASMR'),
        );
        tester.widget<InputChip>(asmr).onDeleted!();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('library_search_suggestions')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  group('SearchHighlightScope.withTerms', () {
    testWidgets(
      'provides custom terms list to descendant SearchHighlightedText',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SearchHighlightScope.withTerms(
                terms: ['alpha', 'beta'],
                child: SearchHighlightedText(
                  text: 'alpha test beta',
                  style: TextStyle(),
                ),
              ),
            ),
          ),
        );

        expect(find.byType(RichText), findsOneWidget);
        final richText = tester.widget<RichText>(find.byType(RichText));
        final textSpan = richText.text as TextSpan;
        expect(textSpan.children, isNotNull);
        expect(textSpan.children!.length, greaterThan(1));
      },
    );
  });
}

AudioLibraryCategoryEntry _createEntry({
  required String title,
  required String path,
  required List<String> tags,
  required List<String> voiceActors,
  required String circleName,
}) {
  final target = AudioDetailTarget.singleAudioFile(path);
  return AudioLibraryCategoryEntry(
    target: target,
    title: title,
    path: path,
    isFolder: false,
    detail: AudioDetail(
      target: target,
      rjCode: '',
      workTitle: title,
      circleName: circleName,
      voiceActors: voiceActors,
      tags: tags,
    ),
    tracks: const [],
  );
}
