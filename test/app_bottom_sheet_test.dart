import 'support/test_helpers.dart';
import 'dart:async';

import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/widgets/app_bottom_sheet.dart';
import 'package:doujin_audio/core/widgets/interaction_effects.dart';
import 'package:doujin_audio/core/widgets/drag_only_scrollbar.dart';
import 'package:doujin_audio/core/widgets/sort_options_bottom_sheet.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'sheet fades in but slides out without fading',
    (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      unawaited(
        AppBottomSheet.show<void>(
          context: pageContext,
          builder: (_) =>
              const SizedBox(height: 120, child: Text('Sheet content')),
        ),
      );
      double opacity() => tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.byType(BottomSheet),
                  matching: find.bySubtype<FadeTransition>(),
                )
                .first,
          )
          .opacity
          .value;
      final blur = find.byType(BackdropFilter);
      await tester.pump();
      expect(opacity(), 0);
      expect(blur, findsNothing);
      await tester.pump(AppInteractionEffects.of(pageContext).sheetEnterDuration ~/ 2);
      expect(opacity(), inExclusiveRange(0, 1));
      final openingBlur = tester.widget<BackdropFilter>(blur).filter;
      await tester.pump(AppInteractionEffects.of(pageContext).sheetEnterDuration ~/ 2);
      expect(opacity(), 1);
      final settledBlur = tester.widget<BackdropFilter>(blur).filter;
      expect(openingBlur, isNot(settledBlur));
      final settledTop = tester.getTopLeft(find.byType(BottomSheet)).dy;
      Navigator.of(pageContext).pop();
      await tester.pump();
      await tester.pump(AppInteractionEffects.of(pageContext).sheetExitDuration ~/ 2 - const Duration(milliseconds: 1));
      expect(opacity(), 1);
      expect(tester.widget<BackdropFilter>(blur).filter, isNot(settledBlur));
      expect(
        tester.getTopLeft(find.byType(BottomSheet)).dy,
        greaterThan(settledTop),
      );
      await tester.pump(AppInteractionEffects.of(pageContext).sheetExitDuration ~/ 2 - const Duration(milliseconds: 1));
      expect(opacity(), 1);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(blur, findsNothing);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'Windows sheet opens as a centered dialog with scale-fade transition and blur',
    (tester) async {
      setTestViewport(tester, const Size(1280, 800));
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      unawaited(
        AppBottomSheet.show<void>(
          context: pageContext,
          builder: (_) =>
              const SizedBox(height: 120, child: Text('Dialog sheet content')),
        ),
      );
      final dialog = find.byKey(AppBottomSheet.dialogSurfaceKey);
      final blur = find.byType(BackdropFilter);
      await tester.pump();
      expect(find.byType(BottomSheet), findsNothing);
      expect(dialog, findsOneWidget);
      expect(blur, findsNothing);

      final effects = AppInteractionEffects.of(pageContext);
      await tester.pump(effects.overlayEnterDuration ~/ 2);
      final openingBlur = tester.widget<BackdropFilter>(blur).filter;
      await tester.pumpAndSettle();
      expect(tester.widget<BackdropFilter>(blur).filter, isNot(openingBlur));

      final rect = tester.getRect(dialog);
      expect(rect.center, const Offset(640, 400));
      final material = tester.widget<Material>(
        find
            .descendant(of: dialog, matching: find.byType(Material))
            .first,
      );
      final tokens = AppDesignTokens.of(pageContext);
      expect(
        (material.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(tokens.radiusOverlay),
      );

      Navigator.of(pageContext).pop();
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(blur, findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'dragging a sheet down keeps it opaque through dismissal',
    (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      unawaited(
        AppBottomSheet.show<void>(
          context: pageContext,
          builder: (_) =>
              const SizedBox(height: 200, child: Text('Drag content')),
        ),
      );
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      double opacity() => tester
          .widget<FadeTransition>(
            find.ancestor(of: sheet, matching: find.bySubtype<FadeTransition>()).first,
          )
          .opacity
          .value;
      final settledTop = tester.getTopLeft(sheet).dy;
      final gesture = await tester.startGesture(tester.getCenter(sheet));
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getTopLeft(sheet).dy, greaterThan(settledTop));
      expect(opacity(), 1);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(opacity(), 1);
      expect(tester.getTopLeft(sheet).dy, closeTo(settledTop, 0.01));
      await tester.drag(sheet, const Offset(0, 180));
      await tester.pump();
      expect(opacity(), 1);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    },
    variant: kAndroidPlatform,
  );

  testWidgets('closing during entrance holds the reached sheet opacity', (
    tester,
  ) async {
    late BuildContext pageContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              pageContext = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    unawaited(
      AppBottomSheet.show<void>(
        context: pageContext,
        builder: (_) =>
            const SizedBox(height: 200, child: Text('Early close content')),
      ),
    );
    final sheet = find.byType(BottomSheet);
    double opacity() => tester
        .widget<FadeTransition>(
          find.ancestor(of: sheet, matching: find.bySubtype<FadeTransition>()).first,
        )
        .opacity
        .value;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final reachedOpacity = opacity();
    expect(reachedOpacity, inExclusiveRange(0, 1));
    Navigator.of(pageContext).pop();
    await tester.pump();
    expect(opacity(), reachedOpacity);
    await tester.pump(const Duration(milliseconds: 75));
    expect(opacity(), reachedOpacity);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('sheet header wraps large text beside its icon and action', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 320,
              child: AppBottomSheetHeader(
                icon: Icons.subtitles_rounded,
                title: 'Subtitle settings and script selection',
                trailing: Icon(Icons.arrow_back_rounded),
              ),
            ),
          ),
        ),
      ),
    );
    final title = find.text('Subtitle settings and script selection');
    expect(tester.getSize(title).height, greaterThan(44));
    expect(
      tester.getRect(find.byIcon(Icons.subtitles_rounded)).right,
      lessThan(tester.getRect(title).left),
    );
    expect(
      tester.getRect(title).right,
      lessThan(tester.getRect(find.byIcon(Icons.arrow_back_rounded)).left),
    );
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      '$platform bottom sheet uses platform scrollbars and remains scrollable',
      (tester) async {
        final sheetController = ScrollController();
        addTearDown(sheetController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            scrollBehavior: const AppScrollBehavior().copyWith(
              scrollbars: true,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => ListView.builder(
                  itemCount: 30,
                  itemExtent: 48,
                  itemBuilder: (_, index) => index == 0
                      ? TextButton(
                          onPressed: () => AppBottomSheet.show<void>(
                            context: context,
                            builder: (_) => ListView.builder(
                              controller: sheetController,
                              itemCount: 50,
                              itemExtent: 48,
                              itemBuilder: (_, item) =>
                                  Text('Sheet item $item'),
                            ),
                          ),
                          child: const Text('Open'),
                        )
                      : Text('Page item $index'),
                ),
              ),
            ),
          ),
        );
        expect(find.byType(DragOnlyScrollbar), findsOneWidget);

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        final isWindows = platform == TargetPlatform.windows;
        final sheet = isWindows
            ? find.byKey(AppBottomSheet.dialogSurfaceKey)
            : find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(
          isWindows
              ? find.byType(BottomSheet)
              : find.byKey(AppBottomSheet.dialogSurfaceKey),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.byType(DragOnlyScrollbar)),
          isWindows ? findsOneWidget : findsNothing,
        );
        expect(find.byType(DragOnlyScrollbar), findsNWidgets(isWindows ? 2 : 1));

        final list = find.descendant(of: sheet, matching: find.byType(ListView));
        if (isWindows) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(list),
              scrollDelta: const Offset(0, 250),
            ),
          );
        } else {
          await tester.drag(list, const Offset(0, -250));
        }
        await tester.pumpAndSettle();
        expect(sheetController.offset, greaterThan(0));
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final windowWidth in [960.0, 1280.0, 1920.0]) {
      testWidgets(
        '$platform sheet width in a $windowWidth window',
        (tester) async {
          setTestViewport(tester, Size(windowWidth, 800));

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => AppBottomSheet.show<void>(
                      context: context,
                      builder: (_) =>
                          const SizedBox(width: double.infinity, height: 120),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();

          final isWindows = platform == TargetPlatform.windows;
          final container = isWindows
              ? find.byKey(AppBottomSheet.dialogSurfaceKey)
              : find.byType(BottomSheet);
          final material = find.descendant(
            of: container,
            matching: find.byType(Material),
          );
          final rect = tester.getRect(material.first);
          final expectedWidth = (windowWidth * 0.5).clamp(420.0, 600.0);
          expect(rect.width, expectedWidth);
          expect(rect.center.dx, windowWidth / 2);
          if (isWindows) {
            expect(find.byType(BottomSheet), findsNothing);
            expect(rect.center.dy, 400);
          } else {
            expect(rect.bottom, 800);
          }
          expect(tester.takeException(), isNull);

          if (isWindows) {
            for (final resizedWidth in [960.0, 1920.0]) {
              tester.view.physicalSize = Size(resizedWidth, 800);
              await tester.pumpAndSettle();
              final resizedRect = tester.getRect(material.first);
              expect(
                resizedRect.width,
                (resizedWidth * 0.5).clamp(420.0, 600.0),
              );
              expect(resizedRect.center.dx, resizedWidth / 2);
              expect(resizedRect.center.dy, 400);
              expect(tester.takeException(), isNull);
            }
            await tester.tapAt(const Offset(20, 780));
            await tester.pumpAndSettle();
            expect(container, findsNothing);
          }
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets(
    'Windows sheet renders as a centered dialog without header close button',
    (tester) async {
      setTestViewport(tester, const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AppBottomSheet.show<void>(
                  context: context,
                  builder: (_) => const Padding(
                    padding: AppBottomSheet.contentPadding,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppBottomSheetHeader(
                          icon: Icons.tune_rounded,
                          title: 'Options',
                        ),
                      ],
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      final dialog = find.byKey(AppBottomSheet.dialogSurfaceKey);
      expect(dialog, findsOneWidget);
      expect(tester.getRect(dialog).center, const Offset(640, 400));
      expect(
        find.byKey(const ValueKey<String>('app_bottom_sheet_close_button')),
        findsNothing,
      );
      expect(find.byIcon(Icons.close_rounded), findsNothing);
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows sheet header shows trailing widgets without close button and aligns action heights',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AppBottomSheet.show<void>(
                  context: context,
                  builder: (_) => Padding(
                    padding: AppBottomSheet.contentPadding,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const AppBottomSheetHeader(
                          icon: Icons.queue_music_rounded,
                          title: 'Switch audio',
                          trailing: Text('12'),
                        ),
                        const SizedBox(height: 12),
                        AppBottomSheetActions(
                          cancelLabel: 'Cancel',
                          confirmLabel: 'Confirm',
                          onCancel: () {},
                          onConfirm: () {},
                        ),
                      ],
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('12'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('app_bottom_sheet_close_button')),
        findsNothing,
      );
      final cancelButton = find.widgetWithText(TextButton, 'Cancel');
      final confirmButton = find.widgetWithText(FilledButton, 'Confirm');
      expect(
        tester
            .widget<TextButton>(cancelButton)
            .style
            ?.minimumSize
            ?.resolve(const <WidgetState>{}),
        const Size(56, 40),
      );
      expect(
        tester
            .widget<FilledButton>(confirmButton)
            .style
            ?.minimumSize
            ?.resolve(const <WidgetState>{}),
        const Size(64, 40),
      );
      expect(
        tester.getSize(cancelButton).height,
        tester.getSize(confirmButton).height,
      );
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'sort options and their highlights stay between the fixed title and actions',
    (tester) async {
      if (defaultTargetPlatform == TargetPlatform.android) {
        setTestViewport(tester, const Size(360, 780));
      }
      final captureKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              RepaintBoundary(key: captureKey, child: child),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSortOptionsBottomSheet<int>(
                  context: context,
                  options: [
                    for (var index = 0; index < 20; index++)
                      SortOption(value: index, label: 'Option $index'),
                  ],
                  selectedCriterion: 0,
                  ascending: true,
                  groupByLibrary: false,
                  title: 'Sort by',
                  descriptionLabel: 'Order',
                  ascendingLabel: 'Ascending',
                  descendingLabel: 'Descending',
                  groupByLibraryLabel: 'By library',
                  cancelLabel: 'Cancel',
                  confirmLabel: 'Confirm',
                ),
                child: const Text('Open sort options'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open sort options'));
      await tester.pumpAndSettle();

      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      final container = isWindows
          ? find.byKey(AppBottomSheet.dialogSurfaceKey)
          : find.byType(BottomSheet);
      final header = find.byType(AppBottomSheetHeader);
      final actions = find.byType(AppBottomSheetActions);
      final body = find.byType(SingleChildScrollView);
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: body, matching: find.byType(Scrollable)),
      );
      final headerRect = tester.getRect(header);
      final actionsRect = tester.getRect(actions);
      final bodyTop = tester.getTopLeft(body).dy;
      expect(bodyTop - headerRect.bottom, AppBottomSheet.headerSpacing);
      expect(
        headerRect.top - tester.getTopLeft(container).dy,
        isWindows ? AppBottomSheet.dialogTopPadding : kMinInteractiveDimension,
      );
      final sampleX = headerRect.right - 60;

      Future<(int, int, int)> highlightPixels() async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = boundary.toImageSync();
        try {
          final bytes = (await tester.runAsync(image.toByteData))!;
          int pixel(double y) =>
              bytes.getUint32((y.floor() * image.width + sampleX.floor()) * 4);
          return (
            pixel(headerRect.bottom - 6),
            pixel(bodyTop + 4),
            pixel(bodyTop + 35),
          );
        } finally {
          image.dispose();
        }
      }

      final firstOptionHeight = tester
          .getSize(find.byType(RadioListTile<int>).first)
          .height;
      final (headerBackground, optionHighlight, _) = await highlightPixels();
      expect(optionHighlight, isNot(headerBackground));
      // Move the first option behind the title while keeping it partly visible.
      final partialScroll = firstOptionHeight - 16;
      scroll.position.jumpTo(partialScroll);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Option 1'));
      await tester.pumpAndSettle();
      await tester.tapAt(Offset(sampleX, bodyTop + 4));
      await tester.pumpAndSettle();
      expect(await highlightPixels(), (
        headerBackground,
        optionHighlight,
        headerBackground,
      ));

      await tester.drag(body, const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(scroll.position.pixels, greaterThan(partialScroll));
      expect(tester.getRect(header), headerRect);
      expect(tester.getRect(actions), actionsRect);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(container, findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Android portrait sheet keeps the full page width',
    (tester) async {
      setTestViewport(tester, const Size(800, 960));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AppBottomSheet.show<void>(
                  context: context,
                  builder: (_) =>
                      const SizedBox(width: double.infinity, height: 120),
                ),
                child: const Text('Open portrait'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open portrait'));
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(BottomSheet)).width, 800);
    },
    variant: kAndroidPlatform,
  );
}
