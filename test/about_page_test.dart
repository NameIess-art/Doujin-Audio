import 'dart:async';

import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:flutter/foundation.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/widgets/app_brand_icon.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/features/settings/application/app_update_service.dart';
import 'package:doujin_audio/features/settings/presentation/about_page.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tile_theme.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  AppRuntimeTestFixture.initialize();

  for (final cached in [false, true]) {
    testWidgets(
      'about route displays cached=$cached content immediately and retains scroll',
      (tester) async {
        final fixture = AppRuntimeWidgetTestFixture();
        addTearDown(fixture.dispose);
        final version = Completer<AppVersionInfo>();
        const versionInfo = AppVersionInfo(
          versionName: '1.2.3',
          buildNumber: 123,
        );
        await tester.pumpWidget(
          fixture.build(const SizedBox(key: ValueKey('about_source'))),
        );
        final context = tester.element(
          find.byKey(const ValueKey('about_source')),
        );
        final navigator = Navigator.of(context);
        unawaited(
          navigator.push(
            buildAppPageRoute<void>(
              context: context,
              child: AboutPage(
                versionFuture: cached
                    ? SynchronousFuture(versionInfo)
                    : version.future,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(AppBrandIcon, skipOffstage: false), findsOneWidget);
        await tester.pump();
        expect(find.byType(TopPageHeader), findsOneWidget);
        expect(find.bySubtype<BackButton>(), findsOneWidget);
        expect(find.byType(AppBrandIcon), findsOneWidget);
        if (cached) expect(find.text('1.2.3'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(AppBrandIcon), findsOneWidget);
        if (!cached) version.complete(versionInfo);
        await tester.pumpAndSettle();
        expect(find.byType(AppBrandIcon), findsOneWidget);
        expect(find.text('1.2.3'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, -180));
        await tester.pumpAndSettle();
        final scrollable = find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        );
        final state = tester.state<ScrollableState>(scrollable);
        final offset = state.position.pixels;
        expect(offset, greaterThan(0));
        unawaited(
          navigator.push(
            buildAppPageRoute<void>(
              context: tester.element(find.byType(AboutPage)),
              child: const Scaffold(body: Text('Cover about')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pumpAndSettle();
        expect(tester.state<ScrollableState>(scrollable), same(state));
        expect(state.position.pixels, offset);
        expect(find.text('1.2.3'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  for (final openResult in [true, false]) {
    testWidgets(
      'feedback opens the platform destination with open result $openResult',
      (tester) async {
        final harness = AppRuntimeWidgetTestFixture();
        final updateService = _FakeAppUpdateService(openResult: openResult);
        addTearDown(harness.dispose);
        await tester.pumpWidget(
          harness.build(
            ProviderScope(
              overrides: [
                appUpdateServiceProvider.overrideWithValue(updateService),
              ],
              child: AboutPage(
                versionFuture: Future.value(
                  const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final i18n = harness.languageProvider;
        final feedback = find.text(i18n.tr('about_feedback'));
        await tester.ensureVisible(feedback);
        await tester.tap(feedback);
        await tester.pump();
        const email = 'likenshonameless@gmail.com';
        final isWindows = defaultTargetPlatform == TargetPlatform.windows;
        expect(
          updateService.openedUrl,
          isWindows
              ? '${AppUpdateService.repositoryPage}/issues'
              : 'mailto:$email',
        );
        final failureKey = isWindows
            ? 'about_feedback_page_open_failed'
            : 'about_feedback_open_failed';
        expect(
          find.text(i18n.tr(failureKey, {'email': email})),
          openResult ? findsNothing : findsOneWidget,
        );
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'about page renders grouped identity, links, author, and reward',
    (tester) async {
      final harness = AppRuntimeWidgetTestFixture();
      addTearDown(harness.dispose);

      await tester.pumpWidget(
        harness.build(
          AboutPage(
            versionFuture: Future.value(
              const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final i18n = harness.languageProvider;
      expect(find.text(i18n.tr('about')), findsOneWidget);
      expect(find.text(i18n.tr('app_title')), findsOneWidget);
      expect(find.text(i18n.tr('about_version')), findsOneWidget);
      expect(find.text('1.2.3'), findsOneWidget);
      expect(find.text(i18n.tr('about_source_code')), findsOneWidget);
      expect(find.text(i18n.tr('about_wiki')), findsOneWidget);
      expect(find.text(i18n.tr('about_author')), findsOneWidget);
      expect(find.text(i18n.tr('about_reward')), findsOneWidget);
      expect(find.byType(AppBrandIcon), findsOneWidget);
      final rewardButton = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, i18n.tr('about_reward')),
      );
      expect(rewardButton.onPressed, isNotNull);
      expect(find.text('NameIess-art'), findsOneWidget);
      expect(find.bySubtype<BackButton>(), findsOneWidget);

      for (final text in [
        i18n.tr('about_version'),
        i18n.tr('about_source_code'),
        i18n.tr('about_wiki'),
        i18n.tr('about_feedback'),
        i18n.tr('about_author'),
        '1.2.3',
        'NameIess-art',
      ]) {
        expect(
          tester
              .renderObject<RenderParagraph>(find.text(text))
              .text
              .style
              ?.fontSize,
          16,
        );
      }
      final rewardText = find.text(i18n.tr('about_reward'));
      expect(tester.widget<Text>(rewardText).style, isNull);
      for (final tile in tester.widgetList<ListTile>(find.byType(ListTile))) {
        final icon = find.descendant(
          of: find.byWidget(tile.leading!),
          matching: find.byType(Icon),
        );
        final glyph = tester.widget<Icon>(icon);
        expect(
          glyph.size,
          AppDesignTokens.opticalIconSize(
            glyph.icon,
            SettingsTileTheme.iconSize,
          ),
        );
        expect(
          tester.getSize(find.byWidget(tile)).height,
          greaterThanOrEqualTo(64),
        );
      }

      final headerRect = tester.getRect(find.byType(TopPageHeader));
      expect(
        tester.getSize(
          find.ancestor(
            of: find.bySubtype<BackButton>(),
            matching: find.byType(HeaderFloatingButton),
          ),
        ),
        const Size.square(38),
      );
      final appTitle = find.text(i18n.tr('app_title'));
      final appTitleContext = tester.element(appTitle);
      final aboutCardFinder = find
          .ancestor(of: appTitle, matching: find.byType(Card))
          .first;
      final aboutCard = tester.widget<Card>(aboutCardFinder);
      expect(
        aboutCard.color,
        Theme.of(appTitleContext).colorScheme.surfaceContainerLow,
      );
      expect(
        aboutCard.shape,
        const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
        ),
      );
      expect(
        CardTheme.of(appTitleContext).color,
        Theme.of(appTitleContext).colorScheme.surfaceContainerLow,
      );
      final aboutSurfaceRect = tester.getRect(aboutCardFinder);
      expect(
        aboutSurfaceRect.top - headerRect.bottom,
        closeTo(AppSpacing.xs, 2.0),
      );

      final versionY = tester.getTopLeft(find.text('1.2.3')).dy;
      final sourceY = tester
          .getTopLeft(find.text(i18n.tr('about_source_code')))
          .dy;
      final wikiY = tester.getTopLeft(find.text(i18n.tr('about_wiki'))).dy;
      final authorY = tester.getTopLeft(find.text(i18n.tr('about_author'))).dy;
      expect(versionY, lessThan(wikiY));
      expect(versionY, lessThan(sourceY));
      expect(sourceY, lessThan(wikiY));
      expect(wikiY, lessThan(authorY));
    },
    variant: kBothPlatforms,
  );

  testWidgets('about identity shows its app name below the centered icon', (
    tester,
  ) async {
    setTestViewport(tester, const Size(320, 800));
    final harness = AppRuntimeWidgetTestFixture();
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        AboutPage(
          versionFuture: Future.value(
            const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titleFinder = find.text(harness.languageProvider.tr('app_title'));
    final title = tester.widget<Text>(titleFinder);
    final iconRect = tester.getRect(find.byType(AppBrandIcon));
    final titleRect = tester.getRect(titleFinder);

    expect(tester.getSize(find.byType(AppBrandIcon)), const Size.square(104));
    expect(title.maxLines, 1);
    expect(title.softWrap, isFalse);
    expect(
      find.ancestor(of: titleFinder, matching: find.byType(FittedBox)),
      findsOneWidget,
    );
    expect(titleRect.top, greaterThan(iconRect.bottom));
    expect(titleRect.center.dx, closeTo(iconRect.center.dx, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reward opens the Afdian custom sponsorship order page', (
    tester,
  ) async {
    final harness = AppRuntimeWidgetTestFixture();
    final updateService = _FakeAppUpdateService(openResult: true);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        ProviderScope(
          overrides: [
            appUpdateServiceProvider.overrideWithValue(updateService),
          ],
          child: AboutPage(
            versionFuture: Future.value(
              const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final rewardFinder = find.text(harness.languageProvider.tr('about_reward'));
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(rewardFinder);
    await tester.pump();

    expect(
      updateService.openedUrl,
      'https://ifdian.net/order/create?user_id='
      'c6acfc3a646d11f0ae8a5254001e7c00',
    );
  });

  testWidgets('wiki opens the repository GitHub Wiki', (tester) async {
    final harness = AppRuntimeWidgetTestFixture();
    final updateService = _FakeAppUpdateService(openResult: true);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        ProviderScope(
          overrides: [
            appUpdateServiceProvider.overrideWithValue(updateService),
          ],
          child: AboutPage(
            versionFuture: Future.value(
              const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(harness.languageProvider.tr('about_wiki')));
    await tester.pump();

    expect(
      updateService.openedUrl,
      'https://github.com/NameIess-art/doujin-audio/wiki',
    );
  }, variant: kBothPlatforms);

  testWidgets('reward shows a warning when the sponsorship page cannot open', (
    tester,
  ) async {
    final harness = AppRuntimeWidgetTestFixture();
    final updateService = _FakeAppUpdateService(openResult: false);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        ProviderScope(
          overrides: [
            appUpdateServiceProvider.overrideWithValue(updateService),
          ],
          child: AboutPage(
            versionFuture: Future.value(
              const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final i18n = harness.languageProvider;
    final rewardFinder = find.text(i18n.tr('about_reward'));
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(rewardFinder);
    await tester.pump();

    expect(find.text(i18n.tr('about_reward_open_failed')), findsOneWidget);
  });

  testWidgets('source code shows GitHub failure message when it cannot open', (
    tester,
  ) async {
    final harness = AppRuntimeWidgetTestFixture();
    final updateService = _FakeAppUpdateService(openResult: false);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        ProviderScope(
          overrides: [
            appUpdateServiceProvider.overrideWithValue(updateService),
          ],
          child: AboutPage(
            versionFuture: Future.value(
              const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final i18n = harness.languageProvider;
    await tester.tap(find.text(i18n.tr('about_source_code')));
    await tester.pump();

    expect(find.text(i18n.tr('about_github_open_failed')), findsOneWidget);
  });

  testWidgets('about links highlight only the row on hover and press', (
    tester,
  ) async {
    final harness = AppRuntimeWidgetTestFixture();
    final updateService = _FakeAppUpdateService(openResult: true);
    addTearDown(harness.dispose);

    await tester.pumpWidget(
      harness.build(
        Theme(
          data: ThemeData.dark().copyWith(platform: TargetPlatform.windows),
          child: ProviderScope(
            overrides: [
              appUpdateServiceProvider.overrideWithValue(updateService),
            ],
            child: AboutPage(
              versionFuture: Future.value(
                const AppVersionInfo(versionName: '1.2.3', buildNumber: 123),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final i18n = harness.languageProvider;
    final sourceText = find.text(i18n.tr('about_source_code'));
    final sourceTile = find.ancestor(
      of: sourceText,
      matching: find.byType(ListTile),
    );
    final sourceCard = find.ancestor(
      of: sourceTile,
      matching: find.byType(Card),
    );
    final cs = Theme.of(tester.element(sourceText)).colorScheme;

    expect(
      tester.widget<Card>(sourceCard.first).shape,
      const RoundedRectangleBorder(borderRadius: AppRadius.borderCard),
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    await mouse.moveTo(tester.getCenter(sourceText));
    await tester.pumpAndSettle();

    final dynamic controller = Material.of(tester.element(sourceTile));
    Iterable<InteractiveInkFeature> visibleInk() =>
        (controller.debugInkFeatures as List<InkFeature>? ?? [])
            .whereType<InteractiveInkFeature>()
            .where((feature) => feature.color.a > 0);
    final hover = visibleInk().single.color;
    expect(hover, appHoverTint(cs));
    expect(tester.widget<Text>(sourceText).style?.color, cs.onSurface);

    final rowBounds = tester.getRect(sourceTile);
    await mouse.down(tester.getCenter(sourceText));
    await tester.pumpAndSettle();
    expect(
      visibleInk().map((feature) => feature.color),
      contains(appPressedTint(cs)),
    );
    expect(tester.getRect(sourceTile), rowBounds);
    expect(tester.widget<Text>(sourceText).style?.color, cs.onSurface);

    await mouse.up();
    await tester.pump();
    expect(updateService.openedUrl, AppUpdateService.repositoryPage);
  });
}

final class _FakeAppUpdateService extends AppUpdateService {
  _FakeAppUpdateService({required this.openResult});

  final bool openResult;
  String? openedUrl;

  @override
  Future<bool> openReleasePage(String url) async {
    openedUrl = url;
    return openResult;
  }
}
