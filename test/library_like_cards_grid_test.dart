import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/core/widgets/duration_overlay.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/sliver_masonry_grid.dart';
import 'package:doujin_audio/core/widgets/work_listen_status_badge.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_tab.dart';
import 'package:doujin_audio/features/library/domain/library_node.dart';
import 'package:doujin_audio/features/library/presentation/library_tree_list.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/asmr_controller_test_fixture.dart';

void main() {
  testWidgets('work cards follow locale changes in list and grid views', (
    tester,
  ) async {
    for (final entry in const {'en': ', ', 'ja': '、', 'zh': '，'}.entries) {
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(entry.key),
          supportedLocales: const [Locale('en'), Locale('ja'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: Column(
              children: [
                for (final mode in [
                  WorkLibraryDisplayMode.list,
                  WorkLibraryDisplayMode.grid,
                ])
                  LibraryLikeMetadataWorkCardContent(
                    title: 'Work',
                    metadata: const LibraryLikeInfoMetadata(
                      voiceActors: ['Alice', 'Bob'],
                    ),
                    voiceActorLabel: 'VA',
                    circleLabel: 'Circle',
                    tagsLabel: 'Tags',
                    releaseDateLabel: 'Date',
                    ratingLabel: 'Rating',
                    displayMode: mode,
                    coverBuilder: (_) => const SizedBox(height: 80),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final expected = 'Alice${entry.value}Bob';
      final list = tester.widget<LibraryLikeWorkCardContent>(
        find.byType(LibraryLikeWorkCardContent),
      );
      expect(list.lines.first.text, expected);
      expect(list.lines.first.separator, entry.value);
      expect(
        find.descendant(
          of: find.byType(LibraryLikeSingleAudioGridCardContent),
          matching: find.text(expected),
        ),
        findsOneWidget,
      );
    }
  });

  test('responsiveLibraryGridColumnCount and cardColumnCount adapt with ultrawide caps', () {
    expect(responsiveLibraryGridColumnCount(320), 2);
    expect(responsiveLibraryGridColumnCount(400), 2);
    expect(responsiveLibraryGridColumnCount(600), 3);
    expect(responsiveLibraryGridColumnCount(960), 5);
    expect(responsiveLibraryGridColumnCount(1280), greaterThanOrEqualTo(6));
    expect(responsiveLibraryGridColumnCount(4000), kMaxResponsiveLibraryGridColumns);
    expect(responsiveLibraryCardColumnCount(4000), kMaxResponsiveLibraryCardColumns);
  });

  testWidgets('grid card displays all tags completely without truncation', (
    tester,
  ) async {
    final tags = List<String>.generate(20, (i) => 'Tag$i');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            child: LibraryLikeSingleAudioGridCardContent(
              title: 'Many tags work',
              metadata: LibraryLikeInfoMetadata(tags: tags),
              voiceActorLabel: 'VA',
              circleLabel: 'Circle',
              tagsLabel: 'Tags',
              releaseDateLabel: 'Date',
              ratingLabel: 'Rating',
            ),
          ),
        ),
      ),
    );
    for (final tag in tags) {
      expect(find.text('#$tag'), findsOneWidget);
    }
    expect(find.text('+8'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('grid card metadata paints after the text cache evicts entries', (
    tester,
  ) async {
    Widget card(LibraryLikeInfoMetadata metadata) =>
        LibraryLikeMetadataWorkCardContent(
          title: 'Work title',
          metadata: metadata,
          voiceActorLabel: 'Voice actors',
          circleLabel: 'Circle',
          tagsLabel: 'Tags',
          releaseDateLabel: 'Release date',
          ratingLabel: 'Rating',
          displayMode: WorkLibraryDisplayMode.grid,
          coverBuilder: (_) => const SizedBox(height: 80),
        );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => WorkCardThemeScope.provide(
              context,
              child: Stack(
                children: [
                  SizedBox(
                    width: 200,
                    child: card(
                      const LibraryLikeInfoMetadata(
                        circleName: 'Visible studio',
                        voiceActors: ['Visible actor'],
                        tags: ['Visible tag'],
                      ),
                    ),
                  ),
                  // Lay out enough distinct labels to evict the visible card's
                  // text before the first paint without painting these labels.
                  Offstage(
                    child: UnconstrainedBox(
                      constrainedAxis: Axis.horizontal,
                      child: card(
                        LibraryLikeInfoMetadata(
                          tags: List.generate(520, (index) => 'Other tag $index'),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    for (final label in ['Visible studio', 'Visible actor', '#Visible tag']) {
      final text = find.byWidgetPredicate(
        (widget) => widget is RichText && widget.text.toPlainText() == label,
      );
      expect(text, paints..paragraph());
    }
  });

  testWidgets(
    'grid card orders metadata vertically, prioritizes full RJ code, shows all tags, and keeps cover overlays',
    (tester) async {
      final tags = <String>[
        'TagOne',
        'TagTwo',
        'TagThree',
        'TagFour',
        'TagFive',
        'TagSix',
        'TagSeven',
      ];
      double? receivedCoverWidth;
      var addCount = 0;
      var playCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 144,
                child: LibraryLikeMetadataWorkCardContent(
                  title:
                      'A Very Long Work Title That Spans Across Multiple Lines In A Narrow Mobile Grid Column For Verification',
                  metadata: LibraryLikeInfoMetadata(
                    circleName:
                        'VeryLongCircleStudioNameThatShouldTruncateBeforeRjCode',
                    workCode: 'RJ01683351',
                    voiceActors: const ['VA Alpha', 'VA Beta'],
                    tags: tags,
                    rating: 4.8,
                    releaseDate: DateTime(2026, 10, 2),
                  ),
                  voiceActorLabel: '声优',
                  circleLabel: '社团',
                  tagsLabel: '标签',
                  releaseDateLabel: '发售',
                  ratingLabel: '评分',
                  displayMode: WorkLibraryDisplayMode.grid,
                  trailingActions: LibraryLikeCardActions(
                    compact: true,
                    addLabel: 'Add',
                    playLabel: 'Play',
                    onAdd: () => addCount++,
                    onPlay: () => playCount++,
                  ),
                  coverBuilder: (coverWidth) {
                    receivedCoverWidth = coverWidth;
                    return SizedBox(
                      key: const ValueKey<String>('grid_cover'),
                      width: coverWidth,
                      height:
                          coverWidth / LibraryLikeCardMetrics.coverAspectRatio,
                      child: const Stack(
                        children: [
                          Positioned(
                            left: 4,
                            top: 4,
                            child: WorkListenStatusBadge(
                              status: WorkListenStatus.listening,
                              label: '在听',
                            ),
                          ),
                          Positioned(
                            left: 4,
                            bottom: 4,
                            child: DurationOverlay(
                              duration: Duration(hours: 1, minutes: 23),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(receivedCoverWidth, closeTo(144, 0.1));

      // Cover overlays remain intact.
      expect(find.text('在听'), findsOneWidget);
      expect(find.text('01:23:00'), findsOneWidget);

      expect(find.byType(LibraryLikeCardActions), findsOneWidget);

      // Title maxLines is 3.
      final titleFinder = find.textContaining('A Very Long Work Title');
      expect(titleFinder, findsOneWidget);
      final titleText = tester.widget<Text>(titleFinder);
      expect(titleText.maxLines, 3);
      expect(titleText.overflow, TextOverflow.ellipsis);

      // Circle + RJ code on same row, RJ code displayed in full without ellipsis.
      final circleFinder = find.textContaining('VeryLongCircleStudioName');
      final rjFinder = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == 'RJ01683351',
      );
      expect(circleFinder, findsOneWidget);
      expect(rjFinder, findsOneWidget);
      final rjRichText = tester.widget<RichText>(rjFinder);
      expect(rjRichText.overflow, TextOverflow.visible);

      // All tags are rendered in full.
      for (final tag in tags) {
        expect(find.text('#$tag'), findsOneWidget);
      }

      // Rating and release date are both visible on the bottom row.
      final ratingFinder = find.text('4.8');
      final dateFinder = find.text('2026-10-02');
      expect(ratingFinder, findsOneWidget);
      expect(dateFinder, findsOneWidget);

      // Verify strict vertical order: Cover -> Title -> Circle/RJ -> VA -> Tags -> Rating/Date.
      final coverRect = tester.getRect(
        find.byKey(const ValueKey<String>('grid_cover')),
      );
      final titleRect = tester.getRect(titleFinder);
      final circleRect = tester.getRect(circleFinder);
      final rjRect = tester.getRect(rjFinder);
      final vaRect = tester.getRect(find.text('VA Alpha, VA Beta'));
      final firstTagRect = tester.getRect(find.text('#TagOne'));
      final lastTagRect = tester.getRect(find.text('#TagSeven'));
      final ratingRect = tester.getRect(ratingFinder);
      final dateRect = tester.getRect(dateFinder);

      expect(coverRect.bottom, lessThan(titleRect.top));
      expect(titleRect.bottom, lessThan(circleRect.top));
      expect((circleRect.center.dy - rjRect.center.dy).abs(), lessThan(4));
      expect(rjRect.left, greaterThan(circleRect.left));
      expect(circleRect.bottom, lessThan(vaRect.top));
      expect(vaRect.bottom, lessThan(firstTagRect.top));
      expect(lastTagRect.bottom, lessThan(ratingRect.top));
      expect((ratingRect.center.dy - dateRect.center.dy).abs(), lessThan(4));
      expect(ratingRect.left, lessThan(dateRect.left));
      final actionsRect = tester.getRect(find.byType(LibraryLikeCardActions));
      expect(actionsRect.left, greaterThan(dateRect.right));
      expect(actionsRect.center.dy, closeTo(dateRect.center.dy, 0.1));
      expect(actionsRect.right, closeTo(coverRect.right, 0.1));
      final contentRect = tester.getRect(
        find.byType(LibraryLikeSingleAudioGridCardContent),
      );
      expect(actionsRect.bottom, closeTo(contentRect.bottom, 0.1));
      final addCenter = tester.getCenter(find.byTooltip('Add'));
      final playCenter = tester.getCenter(find.byTooltip('Play'));
      expect(
        playCenter.dx - addCenter.dx,
        Theme.of(tester.element(find.byType(LibraryLikeCardActions))).platform ==
                TargetPlatform.windows
            ? 19
            : 26,
      );
      final playIconRect = tester.getRect(find.byIcon(Icons.play_arrow_rounded));
      expect(playIconRect.right, closeTo(actionsRect.right, 0.1));
      await tester.tap(find.byTooltip('Add'));
      await tester.tap(find.byTooltip('Play'));
      await tester.pumpAndSettle();
      expect(addCount, 1);
      expect(playCount, 1);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('AsmrTab switches to SliverMasonryGrid in grid display mode', (
    tester,
  ) async {
    setTestViewport(tester, const Size(400, 800));

    final works = <AsmrWork>[
      AsmrWork.fromJson(const {
        'id': 1001,
        'source_id': 'RJ01001001',
        'title': 'Short Work',
        'name': 'Circle A',
        'vas': [
          {'name': 'VA One'},
        ],
        'tags': [
          {'name': 'ShortTag'},
        ],
        'rate_average_2dp': 4.5,
        'release': '2026-10-01',
      }),
      AsmrWork.fromJson(const {
        'id': 1002,
        'source_id': 'RJ01002002',
        'title': 'Tall Work With Many Tags',
        'name': 'Circle B',
        'vas': [
          {'name': 'VA Two'},
        ],
        'tags': [
          {'name': 'TagA'},
          {'name': 'TagB'},
          {'name': 'TagC'},
          {'name': 'TagD'},
          {'name': 'TagE'},
          {'name': 'TagF'},
          {'name': 'TagG'},
          {'name': 'TagH'},
        ],
        'rate_average_2dp': 4.9,
        'release': '2026-10-02',
      }),
      AsmrWork.fromJson(const {
        'id': 1003,
        'source_id': 'RJ01003003',
        'title': 'Third Work Packs Under Short',
        'name': 'Circle C',
        'vas': [
          {'name': 'VA Three'},
        ],
        'tags': [
          {'name': 'TagZ'},
        ],
        'rate_average_2dp': 4.2,
        'release': '2026-10-03',
      }),
    ];

    final services = createTestAsmrServices();
    final controller = _GridTestAsmrController(services, works);
    final fixture = AppRuntimeWidgetTestFixture();
    fixture.settings
      ..workLibraryDisplayMode = WorkLibraryDisplayMode.grid
      ..syncSlice(isInitialized: true);
    addTearDown(controller.dispose);
    addTearDown(fixture.dispose);

    await tester.pumpWidget(
      fixture.build(
        const AsmrTab(),
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      ),
    );
    await pumpUntilFound(tester, find.text('Third Work Packs Under Short'));
    await tester.pump(const Duration(milliseconds: 500));

    final liveGrid = find.descendant(
      of: find.byKey(const PageStorageKey(AsmrCategoryType.collected)),
      matching: find.byType(SliverMasonryGrid),
    );
    expect(liveGrid, findsOneWidget);
    expect(find.byType(LibraryLikeCardActions), findsNWidgets(3));
    expect(find.text('Short Work'), findsOneWidget);
    expect(find.text('Tall Work With Many Tags'), findsOneWidget);
    expect(find.text('Third Work Packs Under Short'), findsOneWidget);

    // Third work packs in left column directly under the shorter first work,
    // above the bottom of the taller second work.
    final card1Box = tester.getRect(
      find.byKey(ValueKey<String>('asmr-work-${works[0].workKey}')),
    );
    final card2Box = tester.getRect(
      find.byKey(ValueKey<String>('asmr-work-${works[1].workKey}')),
    );
    final card3Box = tester.getRect(
      find.byKey(ValueKey<String>('asmr-work-${works[2].workKey}')),
    );
    expect(card2Box.left, closeTo(card1Box.right, 1.0));
    expect(card3Box.left, closeTo(card1Box.left, 1.0));
    expect(card3Box.top, closeTo(card1Box.bottom, 1.0));
    expect(card3Box.top, lessThan(card2Box.bottom));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('local grid lays out imported works between mounted cards', (
    tester,
  ) async {
    final width = defaultTargetPlatform == TargetPlatform.windows ? 730.0 : 400.0;
    setTestViewport(tester, Size(width, 800));
    final fixture = AppRuntimeWidgetTestFixture();
    fixture.settings
      ..workLibraryDisplayMode = WorkLibraryDisplayMode.grid
      ..syncSlice(isInitialized: true);
    final scrollController = ScrollController();
    final revision = ValueNotifier(1);
    addTearDown(scrollController.dispose);
    addTearDown(revision.dispose);
    addTearDown(fixture.dispose);

    final first = FolderNode('First work', 'E:/Works/RJ111111');
    final second = FolderNode('Second work', 'E:/Works/RJ222222');
    final imported = FolderNode('Imported work', 'E:/Works/RJ333333');

    await tester.pumpWidget(
      fixture.build(
        Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: revision,
            builder: (_, value, _) => LibraryTreeList(
              tree: [first, if (value > 1) imported, second],
              structureRevision: value,
              selectedPaths: const <String>{},
              isSelectionMode: false,
              scrollController: scrollController,
              i18n: fixture.languageProvider,
              topPadding: 0,
              bottomPadding: 0,
              cacheExtent: 200,
              physics: null,
              loadFolder: (_) async => null,
              currentStructureRevision: () => revision.value,
              onLongPress: (_) {},
              onToggleSelect: (_) {},
            ),
          ),
        ),
      ),
    );
    final firstCard = find.text(first.name);
    final secondCard = find.text(second.name);
    await pumpUntilFound(tester, secondCard);
    expect(find.byType(SliverMasonryGrid), findsOneWidget);
    expect(find.byType(LibraryLikeCardActions), findsNWidgets(2));
    final formerSecondPosition = tester.getTopLeft(secondCard);
    expect(formerSecondPosition.dx, greaterThan(tester.getTopLeft(firstCard).dx));

    revision.value++;
    final importedCard = find.text(imported.name);
    await pumpUntilFound(tester, importedCard);
    expect(find.byType(LibraryLikeCardActions), findsNWidgets(3));
    expect(tester.getTopLeft(importedCard), formerSecondPosition);
    expect(tester.getTopLeft(secondCard), isNot(formerSecondPosition));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  }, variant: kBothPlatforms);
}

class _GridTestAsmrController extends LoadedEmptyAsmrLibraryController {
  _GridTestAsmrController(super.services, this._works);

  final List<AsmrWork> _works;

  @override
  AsmrCategoryViewState categoryViewState(
    AsmrCategoryType category, {
    String searchQuery = '',
    bool searchSession = false,
  }) {
    return AsmrCategoryViewState(
      category: category,
      works: _works,
      isLoading: false,
      isLoadingMore: false,
      isRefreshing: false,
      isStale: false,
      hasAttemptedLoad: true,
      hasMore: false,
      needsLoadMoreRetry: false,
      totalCount: _works.length,
      activeQuery: searchQuery,
      lastError: null,
      operationError: null,
      revision: 1,
    );
  }
}
