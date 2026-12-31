import 'dart:async';

import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/app/presentation/desktop_main_navigation.dart';
import 'package:doujin_audio/app/presentation/main_destination.dart';
import 'package:doujin_audio/app/presentation/main_screen.dart';
import 'package:doujin_audio/app/presentation/mobile_classic_bottom_dock.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/platform/notifications_platform_service.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/app_edge_fade_mask.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/core/widgets/app_search_page.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/core/widgets/header_search_field.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/scroll_activity_gate.dart';
import 'package:doujin_audio/core/widgets/sliding_selection_indicator.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/unified_dropdown.dart';
import 'package:doujin_audio/features/library/presentation/dlsite_metadata_review_navigation.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/playback_session_snapshot.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_shared_helpers.dart';
import 'package:doujin_audio/features/player/presentation/playlist/playlist_transport_controls.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_theme.dart';
import 'package:doujin_audio/features/player/presentation/playlist_view_models.dart';
import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_runtime_test_fixture.dart';
import 'support/runtime_test_models.dart';

ThemeData _classicTheme({
  bool glass = false,
  Brightness brightness = Brightness.light,
}) {
  final base = brightness == Brightness.dark
      ? ThemeData.dark(useMaterial3: true)
      : ThemeData.light(useMaterial3: true);
  final tokens =
      (brightness == Brightness.dark
              ? AppDesignTokens.dark
              : AppDesignTokens.light)
          .copyWith(
            shapeSettings: AppShapeSettings.classicSoft,
            barGlassEnabled: glass,
          );
  return base.copyWith(extensions: [tokens]);
}

void main() {
  group('Classic rectangular TopPageHeader', () {
    testWidgets(
      'renders 3-part pinned header without fade mask or scroll collapse',
      (tester) async {
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        var selectedCategory = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: Stack(
                  children: [
                    ListView.builder(
                      controller: scrollController,
                      itemExtent: 80,
                      itemCount: 40,
                      itemBuilder: (_, index) => Text('Row $index'),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: TopPageHeader(
                        icon: Icons.cloud_rounded,
                        topCapsuleTitle: '在线音频库',
                        topCapsuleData: '128 作品',
                        collapseController: scrollController,
                        titleWidget: HeaderSegmentedCategoryBar<int>(
                          items: const [0, 1, 2],
                          selected: selectedCategory,
                          onSelected: (value) =>
                              setState(() => selectedCategory = value),
                          labelBuilder: (i) => ['推荐', '热门', '最新'][i],
                        ),
                        trailing: IconButton(
                          key: const ValueKey('classic_search_btn'),
                          onPressed: () {},
                          icon: const Icon(Icons.search_rounded),
                          tooltip: 'Search',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('classic_page_header_surface')),
          findsOneWidget,
        );
        // Row 1 leading icon aligns vertically with Row 2's first tab text.
        expect(
          tester.getTopLeft(find.byIcon(Icons.cloud_rounded)).dx,
          closeTo(tester.getTopLeft(find.text('推荐')).dx, 1.0),
        );
        expect(find.byType(AppEdgeFadeMask), findsNothing);
        expect(find.byType(HeaderFloatingSurface), findsNothing);
        expect(find.text('在线音频库'), findsOneWidget);
        expect(find.text('128 作品'), findsOneWidget);
        expect(find.byKey(const ValueKey('classic_search_btn')), findsOneWidget);

        // Verify underline style on classic category strip.
        final indicatorPaint = tester.widget<CustomPaint>(
          find.byKey(const ValueKey<String>('header_category_indicator')),
        );
        final painter = indicatorPaint.painter! as SlidingSelectionPainter;
        expect(painter.style, SlidingSelectionStyle.underline);

        // Verify title bar stays pinned (does not collapse) on scroll.
        final initialHeight = tester.getSize(find.byType(TopPageHeader)).height;
        final expectedHeight = AppPageHeaderMetrics.headerHeight(
          tester.element(find.byType(TopPageHeader)),
          contentHeight: AppPageHeaderMetrics.expandedContentHeight,
        );
        expect(initialHeight, closeTo(expectedHeight, 1.0));

        scrollController.jumpTo(320);
        await tester.pump();
        expect(
          tester.getSize(find.byType(TopPageHeader)).height,
          initialHeight,
        );
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'displays full stats text whenever horizontal space remains beside title',
      (tester) async {
        setTestViewport(tester, const Size(400, 720));
        const statsText = '4首会话 · 0首播放中';

        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: Scaffold(
              body: TopPageHeader(
                icon: Icons.queue_music_rounded,
                topCapsuleTitle: '播放列表',
                topCapsuleData: statsText,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.timer_rounded),
                    ),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.bedtime_rounded),
                    ),
                    IconButton(
                      onPressed: () {},
                      icon: const Icon(Icons.sort_rounded),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final textWidget = tester.widget<Text>(find.text(statsText));
        final textElement = tester.element(find.text(statsText));
        final painter = TextPainter(
          text: TextSpan(
            text: statsText,
            style: DefaultTextStyle.of(textElement).style.merge(textWidget.style),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final renderedWidth = tester.getSize(find.text(statsText)).width;
        expect(renderedWidth, greaterThanOrEqualTo(painter.width - 1.0));
        painter.dispose();
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'places classicBottomTrailing actions on the bottom-right row beside categories',
      (tester) async {
        setTestViewport(tester, const Size(390, 720));

        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: Scaffold(
              body: TopPageHeader(
                topCapsuleChild: Row(
                  children: [
                    const HeaderFloatingButton(child: AppHeaderBackButton()),
                    TopPageHeader.buttonGap,
                    Expanded(
                      child: HeaderTopCapsule(
                        title: '我的收藏',
                        data: '24 作品',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              key: const ValueKey('top_play'),
                              onPressed: () {},
                              icon: const Icon(Icons.play_arrow_rounded),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                titleWidget: HeaderSegmentedCategoryBar<String>(
                  items: const ['全部', '本地', '远端', '在线'],
                  selected: '全部',
                  onSelected: (_) {},
                  labelBuilder: (s) => s,
                ),
                classicBottomTrailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: AppPageHeaderMetrics.classicButtonSpacing,
                  children: [
                    HeaderFloatingButton(
                      child: IconButton(
                        key: const ValueKey('bottom_search'),
                        onPressed: () {},
                        icon: const Icon(Icons.search_rounded),
                      ),
                    ),
                    HeaderFloatingButton(
                      child: IconButton(
                        key: const ValueKey('bottom_sort'),
                        onPressed: () {},
                        icon: const Icon(Icons.sort_rounded),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final titleRect = tester.getRect(find.text('我的收藏'));
        final tabRect = tester.getRect(find.text('全部'));
        final searchRect = tester.getRect(
          find.byKey(const ValueKey('bottom_search')),
        );
        final sortRect = tester.getRect(
          find.byKey(const ValueKey('bottom_sort')),
        );
        expect(titleRect.width, greaterThan(40));
        expect(searchRect.center.dy, closeTo(tabRect.center.dy, 2.0));
        expect(sortRect.center.dy, closeTo(tabRect.center.dy, 2.0));
        expect(searchRect.left, greaterThan(tabRect.right));
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'keeps transparent media overlay header without opaque bar surface',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: Scaffold(
              body: TopPageHeader(
                showFadeMask: false,
                titleWidget: const SizedBox.shrink(),
                leading: IconButton(
                  onPressed: () {},
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('classic_page_header_surface')),
          findsNothing,
        );
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'renders classic rectangular search field and search scaffold without fade mask',
      (tester) async {
        final searchController = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          searchController.dispose();
          focusNode.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: AppSearchPageScaffold<String>(
              controller: searchController,
              focusNode: focusNode,
              requestInitialFocus: false,
              hintText: '搜索作品',
              categories: const [
                AppSearchCategory(value: 'all', label: '全部'),
                AppSearchCategory(value: 'tag', label: '标签'),
              ],
              selectedCategory: 'all',
              onCategorySelected: (_) {},
              onChanged: (_) {},
              onSubmitted: (_) {},
              onCloseOrClear: () {},
              body: const SizedBox.expand(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AppEdgeFadeMask), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('app_search_field_shell')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('app_search_category_shell')),
          findsOneWidget,
        );

        // Also verify standalone HeaderSearchField in classic mode.
        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: Scaffold(
              body: TopPageHeader(
                title: '编辑库',
                leading: const AppHeaderBackButton(),
                additionalChild: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                  child: HeaderSearchField(
                    controller: searchController,
                    onChanged: (_) {},
                    hint: '搜索音频库',
                    clearLabel: '清除',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(HeaderFloatingSurface), findsNothing);
        expect(find.text('编辑库'), findsOneWidget);
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'AppFeedbackSurface adopts classic rectangular radius and icon chip in classic mode',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: const Scaffold(
              body: AppFeedbackSurface(
                tone: AppFeedbackTone.info,
                icon: Icons.info_outline_rounded,
                title: '已刷新',
                message: '共加载 128 个作品',
                countdownFraction: 0.5,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final tokens = AppDesignTokens.of(
          tester.element(find.byType(AppFeedbackSurface)),
        );
        expect(tokens.classicRadiusMicro, 4.0);
        expect(tokens.classicRadiusControl, 6.0);
        expect(tokens.classicRadiusField, 8.0);
        expect(tokens.classicRadiusSurface, 10.0);
        final glass = tester.widget<AppGlassSurface>(
          find.byType(AppGlassSurface),
        );
        expect(
          glass.borderRadius,
          BorderRadius.circular(tokens.toastRadius),
        );
        final iconChip = tester.widget<AnimatedContainer>(
          find.byType(AnimatedContainer),
        );
        final chipDecoration = iconChip.decoration! as BoxDecoration;
        expect(chipDecoration.shape, BoxShape.circle);
        expect(chipDecoration.borderRadius, isNull);
        final countdownPaint = find.descendant(
          of: find.byType(AppFeedbackSurface),
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.foregroundPainter != null,
          ),
        );
        expect(countdownPaint, findsOneWidget);
        expect(
          countdownPaint,
          paints
            ..circle()
            ..arc(),
        );
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'classic search field uses concentric field and clear button radii at 1.0x and 1.5x text scale',
      (tester) async {
        final searchController = TextEditingController(text: 'asmr');
        addTearDown(searchController.dispose);

        for (final scale in const [1.0, 1.5]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: _classicTheme(),
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: HeaderSearchField(
                    controller: searchController,
                    onChanged: (_) {},
                    hint: '搜索',
                    clearLabel: '清除',
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final tokens = AppDesignTokens.of(
            tester.element(find.byType(HeaderSearchField)),
          );
          final decorated = tester.widget<DecoratedBox>(
            find.descendant(
              of: find.byType(HeaderSearchField),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is DecoratedBox &&
                    w.decoration is BoxDecoration &&
                    (w.decoration as BoxDecoration).borderRadius != null,
              ),
            ),
          );
          expect(
            (decorated.decoration as BoxDecoration).borderRadius,
            BorderRadius.circular(tokens.classicRadiusField),
          );

          final clearButtonFinder = find.descendant(
            of: find.byType(HeaderSearchField),
            matching: find.byType(IconButton),
          );
          final clearButton = tester.widget<IconButton>(clearButtonFinder);
          final resolvedShape = clearButton.style?.shape?.resolve(
            const <WidgetState>{},
          );
          expect(
            resolvedShape,
            AppInsetRoundedRectBorder(
              inset: AppSearchCapsule.classicClearInset,
              radius: tokens.classicRadiusControl,
            ),
          );
          expect(
            tester.getSize(clearButtonFinder).height,
            AppSearchCapsule.classicHeight,
          );
        }
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'HeaderFloatingActionPill, HeaderFloatingSurface, and ReviewWorkNavigation adapt cleanly across classic and capsule modes',
      (tester) async {
        Widget buildSample(ThemeData theme, {bool skeleton = false}) =>
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const HeaderFloatingSurface(
                      key: ValueKey<String>('default_floating_surface'),
                      child: Text('Badge'),
                    ),
                    HeaderFloatingActionPill(
                      pillKey: const ValueKey<String>('floating_action_pill'),
                      icon: Icons.add_rounded,
                      label: '新增',
                      onTap: () {},
                    ),
                    ReviewWorkNavigation(
                      skeleton: skeleton,
                      batchIndex: 1,
                      batchTotal: 3,
                      canNavigatePrevious: true,
                      canNavigateNext: true,
                      saving: false,
                      previousLabel: '上一个',
                      nextLabel: '下一个',
                      onNavigatePrevious: () {},
                      onNavigateNext: () {},
                    ),
                  ],
                ),
              ),
            );

        final capsuleTheme = ThemeData.light(
          useMaterial3: true,
        ).copyWith(extensions: const [AppDesignTokens.light]);

        for (final isClassic in const [true, false, true]) {
          await tester.pumpWidget(
            buildSample(isClassic ? _classicTheme() : capsuleTheme),
          );
          await tester.pumpAndSettle();

          final surfaceFinder = find.byKey(
            const ValueKey<String>('default_floating_surface'),
          );
          final surfaceWidget = tester.widget<HeaderFloatingSurface>(
            surfaceFinder,
          );
          final surfaceContext = tester.element(surfaceFinder);
          final tokens = AppDesignTokens.of(surfaceContext);
          final expectedSurfaceRadius = isClassic
              ? tokens.classicRadiusSurface
              : AppPageHeaderMetrics.buttonSize / 2;
          expect(
            surfaceWidget.effectiveRadiusOf(surfaceContext),
            expectedSurfaceRadius,
          );
          expect(
            HeaderFloatingSurface.innerInsetOf(surfaceContext),
            isClassic
                ? tokens.classicRadiusSurface - tokens.classicRadiusControl
                : HeaderFloatingButton.highlightInset,
          );

          final pillFinder = find.byKey(
            const ValueKey<String>('floating_action_pill'),
          );
          final pillMaterial = tester.widget<Material>(
            find
                .descendant(of: pillFinder, matching: find.byType(Material))
                .first,
          );
          final pillInk = tester.widget<InkWell>(
            find
                .descendant(of: pillFinder, matching: find.byType(InkWell))
                .first,
          );
          expect(pillMaterial.shape, const StadiumBorder());
          expect(
            pillInk.borderRadius,
            BorderRadius.circular(tokens.radiusCapsule),
          );

          final navFinder = find.byKey(
            const ValueKey<String>('dlsite_review_work_navigation'),
          );
          final navSurface = tester.widget<HeaderFloatingSurface>(navFinder);
          final navSize = tester.getSize(navFinder);
          expect(
            navSurface.effectiveRadiusOf(tester.element(navFinder)),
            isClassic ? tokens.classicRadiusSurface : 23.0,
          );
          if (isClassic) {
            expect(navSize.height, 48.0);
            await tester.pumpWidget(
              buildSample(_classicTheme(), skeleton: true),
            );
            await tester.pump();
            final skeletonNavFinder = find.byKey(
              const ValueKey<String>('dlsite_review_skeleton_work_navigation'),
            );
            expect(tester.getSize(skeletonNavFinder).height, navSize.height);
            await tester.pumpWidget(buildSample(_classicTheme()));
            await tester.pump();
          }
        }
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'whole-app classic theme softens container radii while preserving circular icon buttons and capsule action buttons',
      (tester) async {
        final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
        for (final style in AppBarStyle.values) {
          final isClassic = style == AppBarStyle.classic;
          final theme = buildAppTheme(
            scheme: scheme,
            platform: defaultTargetPlatform,
            pureBlack: false,
            barGlassEnabled: false,
            shapeSettings: isClassic
                ? AppShapeSettings.classicSoft
                : AppShapeSettings.defaults,
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Builder(
                  builder: (context) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppPrimaryButton(
                        key: const ValueKey<String>('sample_primary_btn'),
                        label: '确定',
                        onPressed: () {},
                      ),
                      IconButton(
                        key: const ValueKey<String>('sample_icon_btn'),
                        onPressed: () {},
                        icon: const Icon(Icons.play_arrow_rounded),
                      ),
                      UnifiedDropdownButton<String>(
                        key: const ValueKey<String>('sample_dropdown'),
                        value: 'a',
                        items: const [
                          DropdownMenuItem(value: 'a', child: Text('A')),
                          DropdownMenuItem(value: 'b', child: Text('B')),
                        ],
                        onChanged: (_) {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final ctx = tester.element(find.byKey(const ValueKey<String>('sample_primary_btn')));
          expect(
            LibraryLikeCardMetrics.cardRadiusOf(ctx),
            isClassic ? 10.0 : 12.0,
          );
          expect(
            LibraryLikeCardMetrics.coverRadiusOf(ctx),
            isClassic ? 6.0 : 8.0,
          );
          expect(
            FileTreeRow.borderRadiusOf(ctx),
            BorderRadius.circular(isClassic ? 10.0 : 12.0),
          );
          expect(
            playlistRowShapeOf(ctx),
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(isClassic ? 6.0 : 8.0),
            ),
          );

          final filledBtn = tester.widget<FilledButton>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('sample_primary_btn')),
              matching: find.byType(FilledButton),
            ),
          );
          expect(
            filledBtn.style?.shape?.resolve(const <WidgetState>{}),
            const StadiumBorder(),
          );
          expect(
            theme.iconButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
            const CircleBorder(),
          );
          expect(
            theme.segmentedButtonTheme.style?.shape?.resolve(
              const <WidgetState>{},
            ),
            const StadiumBorder(),
          );

          final dropdown = tester.widget<DropdownButton<String>>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('sample_dropdown')),
              matching: find.byType(DropdownButton<String>),
            ),
          );
          expect(
            dropdown.borderRadius,
            BorderRadius.circular(isClassic ? 8.0 : 10.0),
          );
        }
      },
      variant: kBothPlatforms,
    );
  });

  group('Android MobileClassicBottomDock & platform scoping', () {
    testWidgets(
      'shows two rows with active sessions and hides playback row when empty',
      (tester) async {
        setTestViewport(tester, const Size(340, 720));

        final fixture = AppRuntimeWidgetTestFixture(
          providedNotificationService: PlaybackNotificationService(
            notificationsPlatformService: NotificationsPlatformService(
              isWindowsOverride: false,
            ),
          ),
        );
        addTearDown(fixture.dispose);
        final themeProvider = ThemeProvider(
          loadPersistedState: false,
          preferenceWriter: (_, _) async => true,
        );
        await themeProvider.setShapeSettings(AppShapeSettings.classicSoft);

        final activeIndex = ValueNotifier<int>(0);
        final dragPosition = ValueNotifier<double?>(null);
        final geometryKey = GlobalKey();
        addTearDown(() {
          activeIndex.dispose();
          dragPosition.dispose();
        });

        final destinations = resolveMainDestinations(
          showLocalLibrary: true,
          showAsmrOne: true,
        );
        final track = testMusicTrack(
          name: 'Track One',
          path: '/music/work/01.mp3',
          groupKey: '/music/work',
          groupTitle: 'Work',
        );
        final session = PlaybackSession(
          id: 'session-1',
          currentTrackPath: '/music/work/01.mp3',
          loopMode: SessionLoopMode.single,
          nonSingleLoopMode: SessionLoopMode.single,
          volume: 1,
          createdAt: DateTime(2026),
          customQueueTracks: [track],
          state: const PlayerState(false, ProcessingState.ready),
        );
        addTearDown(session.shutdown);
        fixture.playbackService.registerSession(session);
        final snapshot = PlaybackSessionSnapshot.fromRuntime(session);

        Widget buildDock(List<PlaybackSessionSnapshot> sessions) =>
            fixture.build(
              Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    const SizedBox.expand(),
                    MobileClassicBottomDock(
                      overlaySessions: sessions,
                      destinations: destinations,
                      activePageIndex: activeIndex,
                      pageDragPosition: dragPosition,
                      i18n: fixture.languageProvider,
                      mobilePlaybackGeometryKey: geometryKey,
                      isPlaybackHidden: false,
                      onSwitchPage: (index) => activeIndex.value = index,
                      onReportPlaybackCoverRect: () {},
                    ),
                  ],
                ),
              ),
              themeProvider: themeProvider,
            );

        // With active session: two rows visible (playback row + nav row).
        await tester.pumpWidget(buildDock([snapshot]));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('mobile_classic_bottom_dock')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('mobile_classic_playback_row')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('mobile_classic_nav_row')),
          findsOneWidget,
        );
        expect(
          tester
              .getSize(
                find.byKey(
                  const ValueKey<String>('mobile_classic_playback_row'),
                ),
              )
              .height,
          kClassicMobilePlaybackBarHeight,
        );
        expect(
          tester
              .getSize(
                find.byKey(const ValueKey<String>('mobile_classic_nav_row')),
              )
              .height,
          kClassicMobileNavBarHeight,
        );

        final dockTokens = AppDesignTokens.of(
          tester.element(find.byType(MobileClassicBottomDock)),
        );
        final expectedDockRadius = BorderRadius.circular(
          dockTokens.classicRadiusSurface,
        );
        final indicatorPaint = tester.widget<CustomPaint>(
          find.byKey(const ValueKey<String>('mobile_navigation_indicator')),
        );
        final dockPainter = indicatorPaint.painter! as SlidingSelectionPainter;
        expect(dockPainter.cornerRadius, dockTokens.classicRadiusSurface);
        final navInk = tester.widget<InkWell>(
          find.byKey(
            const ValueKey<String>('main_destination_ink_nav_settings'),
          ),
        );
        expect(navInk.borderRadius, expectedDockRadius);
        final navMaterial = tester.widget<Material>(
          find.ancestor(
            of: find.byKey(
              const ValueKey<String>('main_destination_ink_nav_settings'),
            ),
            matching: find.byType(Material),
          ).first,
        );
        expect(navMaterial.borderRadius, expectedDockRadius);

        // Tapping a destination updates activeIndex.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('main_destination_ink_nav_settings'),
          ),
        );
        await tester.pumpAndSettle();
        expect(activeIndex.value, destinations.length - 1);

        // Without sessions: playback row automatically hides, leaving only nav row.
        await tester.pumpWidget(buildDock(const []));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('mobile_classic_playback_row')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('mobile_classic_nav_row')),
          findsOneWidget,
        );
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'classic bottom dock glass keeps its blur sigma while scrolling fast',
      (tester) async {
        setTestViewport(tester, const Size(340, 720));

        final fixture = AppRuntimeWidgetTestFixture(
          providedNotificationService: PlaybackNotificationService(
            notificationsPlatformService: NotificationsPlatformService(
              isWindowsOverride: false,
            ),
          ),
        );
        addTearDown(fixture.dispose);
        final themeProvider = ThemeProvider(
          loadPersistedState: false,
          preferenceWriter: (_, _) async => true,
        );
        await themeProvider.setShapeSettings(AppShapeSettings.classicSoft);
        await themeProvider.setBarGlassEnabled(true);

        final activeIndex = ValueNotifier<int>(0);
        final dragPosition = ValueNotifier<double?>(null);
        final geometryKey = GlobalKey();
        addTearDown(() {
          activeIndex.dispose();
          dragPosition.dispose();
        });

        final destinations = resolveMainDestinations(
          showLocalLibrary: true,
          showAsmrOne: true,
        );

        late BuildContext listContext;
        await tester.pumpWidget(
          fixture.build(
            Scaffold(
              body: ScrollActivityGate(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Builder(
                      builder: (context) {
                        listContext = context;
                        return const SizedBox.expand();
                      },
                    ),
                    MobileClassicBottomDock(
                      overlaySessions: const [],
                      destinations: destinations,
                      activePageIndex: activeIndex,
                      pageDragPosition: dragPosition,
                      i18n: fixture.languageProvider,
                      mobilePlaybackGeometryKey: geometryKey,
                      isPlaybackHidden: false,
                      onSwitchPage: (index) => activeIndex.value = index,
                      onReportPlaybackCoverRect: () {},
                    ),
                  ],
                ),
              ),
            ),
            themeProvider: themeProvider,
          ),
        );
        await tester.pumpAndSettle();

        final glass = find.byKey(
          const ValueKey<String>('mobile_classic_bottom_dock'),
        );
        final backdrop = find.descendant(
          of: glass,
          matching: find.byType(BackdropFilter),
        );
        final renderFilter = tester.renderObject<RenderBackdropFilter>(
          backdrop,
        );
        final originalFilter = renderFilter.filterConfig;
        FixedScrollMetrics metrics(double pixels) => FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 5000,
          pixels: pixels,
          viewportDimension: 600,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        );

        ScrollStartNotification(
          metrics: metrics(0),
          context: listContext,
        ).dispatch(listContext);
        await tester.pump(const Duration(milliseconds: 16));
        ScrollUpdateNotification(
          metrics: metrics(80),
          context: listContext,
          scrollDelta: 80,
        ).dispatch(listContext);
        await tester.pump();
        expect(
          ScrollActivityGate.isFastScrollingWithoutDependencyOf(listContext),
          isTrue,
        );
        expect(
          tester.widget<AppGlassSurface>(glass).blurSigma,
          AppGlassSurface.defaultBlurSigma,
        );
        expect(renderFilter.filterConfig, originalFilter);

        ScrollEndNotification(
          metrics: metrics(80),
          context: listContext,
        ).dispatch(listContext);
        await tester.pump(const Duration(milliseconds: 160));
        expect(
          tester.widget<AppGlassSurface>(glass).blurSigma,
          AppGlassSurface.defaultBlurSigma,
        );
        expect(renderFilter.filterConfig, originalFilter);
      },
      variant: kAndroidPlatform,
    );

    testWidgets(
      'Windows classic mode keeps DesktopMainNavigation structure with sharp classic radii',
      (tester) async {
        setTestViewport(tester, const Size(1280, 800));
        final fixture = AppRuntimeWidgetTestFixture(
          providedNotificationService: PlaybackNotificationService(
            notificationsPlatformService: NotificationsPlatformService(
              isWindowsOverride: false,
            ),
          ),
          configureSettingsRepository: (settings) {
            settings.showAsmrOne = false;
            settings.showLocalLibrary = false;
          },
        );
        addTearDown(fixture.dispose);
        final themeProvider = ThemeProvider(
          loadPersistedState: false,
          preferenceWriter: (_, _) async => true,
        );
        await themeProvider.setShapeSettings(AppShapeSettings.classicSoft);
        fixture.settings.syncSlice(isInitialized: true);
        fixture.libraryService.syncSlice(isInitialized: true, detailRevision: 0);

        await tester.pumpWidget(
          fixture.build(
            const MainScreen(),
            themeProvider: themeProvider,
            overrides: [
              settingsStateProvider.overrideWithValue(
                AsyncData(fixture.settings.slice.state),
              ),
              mainOverlayUiProvider.overrideWithValue(
                const MainOverlayUiState(
                  overlaySessions: <PlaybackSessionSnapshot>[],
                  playingSessionCount: 0,
                  hasPlayingAudioSession: false,
                  activeSessionCount: 0,
                  isInitialized: true,
                  startupReady: true,
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 1));

        expect(find.byType(DesktopMainNavigation), findsOneWidget);
        expect(find.byType(MobileClassicBottomDock), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('classic_page_header_surface')),
          findsWidgets,
        );
        final railPaint = tester.widget<CustomPaint>(
          find
              .descendant(
                of: find.byKey(
                  const ValueKey<String>('desktop_navigation_indicator'),
                ),
                matching: find.byType(CustomPaint),
              )
              .first,
        );
        final railPainter = railPaint.painter! as SlidingSelectionPainter;
        expect(railPainter.style, SlidingSelectionStyle.roundedRect);
        expect(railPainter.cornerRadius, 10.0);
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'classic tab switch cuts header content directly without opacity fade',
      (tester) async {
        final tabIndex = ValueNotifier<int>(0);
        addTearDown(tabIndex.dispose);

        double? headerOpacity(Key headerKey) {
          final header = find.byKey(headerKey);
          if (header.evaluate().isEmpty) return null;
          final fade = find.descendant(
            of: header,
            matching: find.byWidgetPredicate(
              (widget) => widget is FadeTransition,
            ),
          );
          expect(fade, findsWidgets);
          var product = 1.0;
          for (final element in fade.evaluate()) {
            final render = element.renderObject;
            if (render is RenderAnimatedOpacity) {
              product *= render.opacity.value;
            }
          }
          return product;
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(glass: true),
            home: AppFadeThroughIndexedStack.lazy(
              indexListenable: tabIndex,
              itemCount: 2,
              separateHeader: true,
              itemBuilder: (context, index) => Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    AppPageContentTransition(
                      child: Center(child: Text('Body $index')),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: TopPageHeader(
                        key: ValueKey<String>('classic_tab_header_$index'),
                        topCapsuleTitle: 'Tab $index',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          headerOpacity(const ValueKey<String>('classic_tab_header_0')),
          1.0,
        );

        tabIndex.value = 1;
        await tester.pump();
        // Prepare frame for cold destination, then mid-transition frames.
        await tester.pump(const Duration(milliseconds: 16));
        for (final step in const [40, 80, 120]) {
          await tester.pump(Duration(milliseconds: step));
          final outgoing = headerOpacity(
            const ValueKey<String>('classic_tab_header_0'),
          );
          final incoming = headerOpacity(
            const ValueKey<String>('classic_tab_header_1'),
          );
          expect(outgoing, 0.0);
          expect(incoming, 1.0);
          final activeBackdrops = tester
              .renderObjectList<RenderBackdropFilter>(
                find.byType(BackdropFilter),
              )
              .where((filter) => filter.enabled)
              .length;
          expect(activeBackdrops, 1);
        }

        await tester.pumpAndSettle();
        expect(
          headerOpacity(const ValueKey<String>('classic_tab_header_1')),
          1.0,
        );
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'classic route push and pop cut header content directly without fade',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();

        double? headerOpacity(Key headerKey) {
          final header = find.byKey(headerKey);
          if (header.evaluate().isEmpty) return null;
          final fade = find.descendant(
            of: header,
            matching: find.byWidgetPredicate(
              (widget) => widget is FadeTransition,
            ),
          );
          expect(fade, findsWidgets);
          var product = 1.0;
          for (final element in fade.evaluate()) {
            final render = element.renderObject;
            if (render is RenderAnimatedOpacity) {
              product *= render.opacity.value;
            }
          }
          return product;
        }

        Widget buildRoutePage(String name) => Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              AppPageContentTransition(child: Center(child: Text(name))),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: TopPageHeader(
                  key: ValueKey<String>('route_header_$name'),
                  topCapsuleTitle: name,
                ),
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            theme: _classicTheme(glass: true).copyWith(
              platform: defaultTargetPlatform,
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: AppPageTransitionsBuilder(),
                  TargetPlatform.windows: AppPageTransitionsBuilder(
                    platform: TargetPlatform.windows,
                  ),
                },
              ),
            ),
            builder: (_, child) => AppPageTransitionHost(child: child!),
            home: buildRoutePage('home'),
          ),
        );
        await tester.pumpAndSettle();

        unawaited(
          navigatorKey.currentState!.push(
            buildAppPageRoute<void>(
              context: navigatorKey.currentContext!,
              child: buildRoutePage('detail'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 80));

        expect(headerOpacity(const ValueKey<String>('route_header_home')), 0.0);
        expect(
          headerOpacity(const ValueKey<String>('route_header_detail')),
          1.0,
        );

        await tester.pumpAndSettle();

        navigatorKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(headerOpacity(const ValueKey<String>('route_header_home')), 1.0);
        expect(
          headerOpacity(const ValueKey<String>('route_header_detail')),
          0.0,
        );

        await tester.pumpAndSettle();
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'classic AppHeaderTransition swaps mode immediately without cross-fade',
      (tester) async {
        final selecting = ValueNotifier<bool>(false);
        addTearDown(selecting.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: selecting,
                builder: (_, isSelecting, _) => AppHeaderTransition(
                  child: TopPageHeader(
                    key: ValueKey<bool>(isSelecting),
                    topCapsuleTitle: isSelecting ? 'Select' : 'Browse',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<bool>(false)), findsOneWidget);

        selecting.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byKey(const ValueKey<bool>(false)), findsNothing);
        expect(find.byKey(const ValueKey<bool>(true)), findsOneWidget);
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'classic mode preserves circular hero playback, overlay icon buttons, and capsule primary buttons',
      (tester) async {
        late BoxDecoration playDecoration;
        await tester.pumpWidget(
          MaterialApp(
            theme: _classicTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  playDecoration = sessionDetailPlayButtonDecoration(
                    context,
                    Theme.of(context).colorScheme.primary,
                    enabled: true,
                  );
                  return Row(
                    children: [
                      AppPrimaryButton(
                        key: const ValueKey('classic_primary_btn'),
                        onPressed: () {},
                        label: 'OK',
                        expanded: false,
                      ),
                      AppOverlayIconButton(
                        key: const ValueKey('classic_overlay_btn'),
                        tooltip: 'Close',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {},
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );

        expect(playDecoration.shape, BoxShape.circle);

        final overlayButton = tester.widget<IconButton>(
          find.descendant(
            of: find.byKey(const ValueKey('classic_overlay_btn')),
            matching: find.byType(IconButton),
          ),
        );
        expect(
          overlayButton.style?.shape?.resolve(const <WidgetState>{}),
          const CircleBorder(),
        );

        final primaryButton = tester.widget<FilledButton>(
          find.descendant(
            of: find.byKey(const ValueKey('classic_primary_btn')),
            matching: find.byType(FilledButton),
          ),
        );
        expect(
          primaryButton.style?.shape?.resolve(const <WidgetState>{}),
          const StadiumBorder(),
        );
      },
      variant: kBothPlatforms,
    );

    testWidgets(
      'header bar, menu bar, buttons, icon buttons, cards, and overlays customize independently',
      (tester) async {
        final scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
        const mixed = AppShapeSettings(
          headerBarStyle: AppBarStyle.classic,
          buttonRadiusLevel: 1,
          iconButtonRadiusLevel: 2,
          badgeRadiusLevel: 0,
          inputRadiusLevel: 3,
          cardRadiusLevel: 3,
          coverRadiusLevel: 0,
          overlayRadiusLevel: 0,
          toastRadiusLevel: 1,
        );
        final theme = buildAppTheme(
          scheme: scheme,
          platform: defaultTargetPlatform,
          pureBlack: false,
          barGlassEnabled: false,
          shapeSettings: mixed,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const TopPageHeader(title: 'Mixed'),
                    AppPrimaryButton(
                      key: const ValueKey<String>('mixed_primary_btn'),
                      label: '保存',
                      onPressed: () {},
                    ),
                    IconButton(
                      key: const ValueKey<String>('mixed_icon_btn'),
                      onPressed: () {},
                      icon: const Icon(Icons.favorite_rounded),
                    ),
                    PrimaryTransportButton(
                      key: const ValueKey<String>('mixed_transport_btn'),
                      tooltip: 'Rewind 5s',
                      constraints: const BoxConstraints.tightFor(
                        width: 44,
                        height: 44,
                      ),
                      enabled: true,
                      icon: Icons.replay_5_rounded,
                      iconSize: 24,
                      onPressed: () {},
                    ),
                    AppOverlayIconButton(
                      key: const ValueKey<String>('mixed_overlay_btn'),
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ctx = tester.element(
          find.byKey(const ValueKey<String>('mixed_primary_btn')),
        );
        final tokens = AppDesignTokens.of(ctx);
        expect(tokens.isClassicHeaderBarStyle, isTrue);
        final windows = defaultTargetPlatform == TargetPlatform.windows;
        expect(tokens.isClassicMenuBarStyle, windows);
        expect(
          find.byKey(const ValueKey<String>('classic_page_header_surface')),
          findsOneWidget,
        );
        expect(
          theme.navigationRailTheme.indicatorShape,
          windows
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(tokens.radiusCard),
                )
              : const CircleBorder(),
        );
        expect(LibraryLikeCardMetrics.cardRadiusOf(ctx), 16.0);
        expect(LibraryLikeCardMetrics.coverRadiusOf(ctx), 4.0);
        expect(tokens.radiusControl, 16.0);
        expect(tokens.badgeRadius, 4.0);
        expect(tokens.radiusOverlay, 10.0);
        expect(tokens.toastRadius, 10.0);
        expect(
          theme.iconButtonTheme.style?.shape?.resolve(const <WidgetState>{}),
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.0)),
        );
        final playDecoration = sessionDetailPlayButtonDecoration(
          ctx,
          theme.colorScheme.primary,
          enabled: true,
          buttonSize: 64,
        );
        expect(playDecoration.shape, BoxShape.rectangle);
        expect(playDecoration.borderRadius, BorderRadius.circular(17.0));
        final transportPlate =
            tester
                    .widget<Container>(
                      find
                          .descendant(
                            of: find.byKey(
                              const ValueKey<String>('mixed_transport_btn'),
                            ),
                            matching: find.byType(Container),
                          )
                          .first,
                    )
                    .decoration!
                as BoxDecoration;
        expect(transportPlate.shape, BoxShape.rectangle);
        expect(transportPlate.borderRadius, BorderRadius.circular(12.0));
        final overlayBtn = tester.widget<IconButton>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('mixed_overlay_btn')),
            matching: find.byType(IconButton),
          ),
        );
        expect(
          overlayBtn.style?.shape?.resolve(const <WidgetState>{}),
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.0)),
        );
        final primaryBtn = tester.widget<FilledButton>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('mixed_primary_btn')),
            matching: find.byType(FilledButton),
          ),
        );
        expect(
          primaryBtn.style?.shape?.resolve(const <WidgetState>{}),
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.0)),
        );
      },
      variant: kBothPlatforms,
    );
  });
}
