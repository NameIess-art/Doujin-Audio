import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'support/test_helpers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/widgets/app_bottom_sheet.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_edit_panel.dart';
import 'package:doujin_audio/core/widgets/app_glass_surface.dart';
import 'package:doujin_audio/core/widgets/app_tap_highlight.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/destination_picker.dart';
import 'package:doujin_audio/core/widgets/drag_only_scrollbar.dart';
import 'package:doujin_audio/core/widgets/interaction_effects.dart';
import 'package:doujin_audio/core/widgets/unified_dropdown.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';

double _effectiveScrimOpacity(WidgetTester tester, Finder scrim) {
  final canvas = TestRecordingCanvas();
  final size = tester.getSize(scrim);
  tester.widget<CustomPaint>(scrim).painter!.paint(canvas, size);
  if (canvas.invocations.isEmpty) return 0.0;
  final arguments = canvas.invocations.single.invocation.positionalArguments;
  expect(arguments.first, Offset.zero & size);
  return (arguments.last as Paint).color.a;
}

void main() {
  testWidgets(
    'successive centered menus crossfade over one steady scrim',
    (tester) async {
      late BuildContext page;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              page = context;
              return const Scaffold();
            },
          ),
        ),
      );
      final first = showAppDialog<int>(
        context: page,
        builder: (context) => TextButton(
          onPressed: () => Navigator.pop(context, 7),
          child: const Text('Next'),
        ),
      );
      await tester.pumpAndSettle();
      final scrim = find.byKey(const ValueKey('app_dialog_scrim'));
      final initial = _effectiveScrimOpacity(tester, scrim);
      await tester.tap(find.text('Next'));
      expect(await first, 7);
      final second = showAppOverlayPanel<String>(
        context: page,
        builder: (context) => TextButton(
          onPressed: () => Navigator.pop(context, 'saved'),
          child: const Text('Save'),
        ),
      );
      await tester.pump();
      final switchEnter = AppInteractionEffects.forPlatform(
        defaultTargetPlatform,
      ).menuSwitchEnterDuration;
      await tester.pump(switchEnter ~/ 2);
      expect(find.byType(AppModalBackground), findsOneWidget);
      expect(_effectiveScrimOpacity(tester, scrim), closeTo(initial, 0.001));
      for (final label in ['Next', 'Save']) {
        final fade = find.ancestor(
          of: find.text(label),
          matching: find.byType(AppFadeTransition),
        );
        expect(
          tester.widget<AppFadeTransition>(fade.first).opacity.value,
          inExclusiveRange(0.1, 0.9),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('Next'), findsNothing);
      expect(find.byType(AppModalBackground), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(await second, 'saved');
      expect(find.byType(AppModalBackground), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'nested menus share a route and restore the previous input',
    (tester) async {
      int? picked;
      String? result;
      var actionFromPage = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showAppOverlayPanel<String>(
                    context: context,
                    avoidViewInsets:
                        defaultTargetPlatform == TargetPlatform.windows,
                    builder: (parent) => Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const TextField(),
                        TextButton(
                          onPressed: () async {
                            picked = await showAppDialog<int>(
                              context: actionFromPage ? context : parent,
                              builder: (child) => TextButton(
                                onPressed: () => Navigator.pop(child, 7),
                                child: const Text('Choose'),
                              ),
                            );
                          },
                          child: const Text('Edit'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(parent, 'saved'),
                          child: const Text('Save'),
                        ),
                      ],
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'draft');
      final route = ModalRoute.of(tester.element(find.text('Edit')));
      final background = tester.state(find.byType(AppModalBackground));
      for (final action in ['immediate', 'back', 'outside', 'choose']) {
        actionFromPage = action == 'outside' || action == 'choose';
        await tester.tap(find.text('Edit'));
        await tester.pump();
        if (action == 'immediate') {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.text('Choose'), findsNothing);
          expect(find.text('draft'), findsOneWidget);
          continue;
        }
        final switchEnter = AppInteractionEffects.forPlatform(
          defaultTargetPlatform,
        ).menuSwitchEnterDuration;
        await tester.pump(switchEnter ~/ 2);
        expect(tester.state(find.byType(AppModalBackground)), same(background));
        expect(find.text('Edit').hitTestable(), findsNothing);
        await tester.pumpAndSettle();
        expect(find.text('draft'), findsNothing);
        expect(ModalRoute.of(tester.element(find.text('Choose'))), same(route));
        switch (action) {
          case 'back':
            await tester.binding.handlePopRoute();
          case 'outside':
            await tester.tapAt(const Offset(5, 5));
          case 'choose':
            await tester.tap(find.text('Choose'));
        }
        await tester.pumpAndSettle();
        expect(picked, action == 'choose' ? 7 : null);
        expect(find.text('draft'), findsOneWidget);
        expect(find.text('Choose'), findsNothing);
        expect(result, isNull);
      }
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(result, 'saved');
      expect(find.byType(AppModalBackground), findsNothing);
    },
    variant: kBothPlatforms,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final usePanel in [false, true]) {
      for (final interrupted in [false, true]) {
        testWidgets('platform overlay route ${platform.name} '
            '${usePanel ? 'panel' : 'dialog'} interrupted: $interrupted', (
          tester,
        ) async {
          setTestViewport(tester, const Size(960, 600));
          final windows = platform == TargetPlatform.windows;
          final enter = Duration(milliseconds: windows ? 150 : 260);
          final exit = Duration(milliseconds: windows ? 110 : 260);
          late BuildContext hostContext;
          late BuildContext overlayContext;
          late ModalRoute<dynamic> route;
          var underlyingTaps = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: Scaffold(
                body: Builder(
                  builder: (context) {
                    hostContext = context;
                    return TextButton(
                      onPressed: () => underlyingTaps++,
                      child: const Text('Underlying action'),
                    );
                  },
                ),
              ),
            ),
          );
          Widget foreground(BuildContext context) {
            overlayContext = context;
            route = ModalRoute.of(context)!;
            return const SizedBox(
              width: 240,
              height: 80,
              child: Center(child: Text('Stable overlay text')),
            );
          }

          final closed = usePanel
              ? showAppOverlayPanel<void>(
                  context: hostContext,
                  builder: foreground,
                )
              : showAppDialog<void>(context: hostContext, builder: foreground);
          await tester.pump();
          final text = find.text('Stable overlay text');
          expect(route.transitionDuration, enter);
          expect(route.reverseTransitionDuration, exit);
          final scale = find.ancestor(
            of: text,
            matching: find.byType(ScaleTransition),
          );
          expect(scale, windows ? findsNothing : findsOneWidget);
          if (!windows) {
            expect(tester.widget<ScaleTransition>(scale).scale.value, 0.88);
          }
          double opacity() => tester
              .widget<FadeTransition>(
                find
                    .ancestor(
                      of: text,
                      matching: find.bySubtype<FadeTransition>(),
                    )
                    .first,
              )
              .opacity
              .value;
          expect(opacity(), 0);
          final restingBounds = tester.getRect(text);
          await tester.pump(enter ~/ 2);
          expect(opacity(), inExclusiveRange(0, 1));
          if (windows) expect(tester.getRect(text), restingBounds);
          if (!interrupted) {
            await tester.pump(enter ~/ 2);
            expect(opacity(), 1);
            if (windows) expect(tester.getRect(text), restingBounds);
          }
          final beforeClose = opacity();
          Navigator.of(overlayContext).pop();
          await tester.pump();
          expect(opacity(), closeTo(beforeClose, 0.0001));
          var previousOpacity = beforeClose;
          for (var frame = 0; frame < 4; frame++) {
            await tester.pump(exit ~/ 4);
            if (text.evaluate().isEmpty) break;
            final current = opacity();
            expect(current, inInclusiveRange(0, previousOpacity));
            if (windows) expect(tester.getRect(text), restingBounds);
            previousOpacity = current;
          }
          if (text.evaluate().isNotEmpty) {
            expect(opacity(), closeTo(0, 0.0001));
          }
          await tester.pump(const Duration(milliseconds: 1));
          expect(text, findsNothing);
          await closed;
          expect(find.byType(BackdropFilter), findsNothing);
          await tester.tap(find.text('Underlying action'));
          await tester.pump();
          expect(underlyingTaps, 1);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final usePanel in [false, true]) {
    testWidgets(
      '${usePanel ? 'Overlay panel' : 'Dialog'} shows its own scrollbar only on Windows',
      (tester) async {
        const menuKey = ValueKey('scrollable_menu');
        await tester.pumpWidget(
          MaterialApp(
            scrollBehavior: const AppScrollBehavior(),
            home: Scaffold(
              body: ListView(
                children: [
                  Builder(
                    builder: (context) {
                      Widget buildMenu(BuildContext _) => const SizedBox(
                        width: 240,
                        height: 160,
                        child: SingleChildScrollView(
                          key: menuKey,
                          child: SizedBox(height: 640),
                        ),
                      );
                      return TextButton(
                        onPressed: () => usePanel
                            ? showAppOverlayPanel<void>(
                                context: context,
                                builder: buildMenu,
                              )
                            : showAppDialog<void>(
                                context: context,
                                builder: buildMenu,
                              ),
                        child: const Text('Open menu'),
                      );
                    },
                  ),
                  const SizedBox(height: 800),
                ],
              ),
            ),
          ),
        );
        final scrollbar = find.byWidgetPredicate(
          (widget) => widget is RawScrollbar,
        );
        expect(scrollbar, findsOneWidget);
        await tester.tap(find.text('Open menu'));
        await tester.pumpAndSettle();
        expect(
          scrollbar,
          findsNWidgets(
            defaultTargetPlatform == TargetPlatform.windows ? 2 : 1,
          ),
        );
        final menu = find.byKey(menuKey);
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: tester.getCenter(menu),
              scrollDelta: const Offset(0, 100),
            ),
          );
        } else {
          await tester.drag(menu, const Offset(0, -100));
        }
        await tester.pumpAndSettle();
        final scrollable = find.descendant(
          of: menu,
          matching: find.byType(Scrollable),
        );
        expect(
          tester.state<ScrollableState>(scrollable).position.pixels,
          greaterThan(0),
        );
        expect(
          scrollbar,
          findsNWidgets(
            defaultTargetPlatform == TargetPlatform.windows ? 2 : 1,
          ),
        );
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('the modal only creates a blur layer above its blur threshold', (
    tester,
  ) async {
    final animation = AnimationController(vsync: tester);
    addTearDown(animation.dispose);
    const scrimKey = ValueKey('test_scrim');
    await tester.pumpWidget(
      MaterialApp(
        home: AppModalBackground(
          animation: animation,
          scrimKey: scrimKey,
          curve: Curves.linear,
          reverseCurve: Curves.linear,
          blurReverseCurve: Curves.linear,
        ),
      ),
    );

    final scrimWidget = tester.widget(find.byKey(scrimKey));
    for (final progress in [0.0, 0.005, 0.25, 1.0, 0.005, 0.0]) {
      animation.value = progress;
      await tester.pump();
      final scrim = find.byKey(scrimKey);
      expect(tester.widget(scrim), same(scrimWidget));
      expect(scrim.hitTestable(), findsOneWidget);
      expect(
        _effectiveScrimOpacity(tester, scrim),
        closeTo(kSecondaryOverlayConfig.backgroundOpacity * progress, 1e-6),
      );
      final blurActive = progress >= 0.25;
      expect(
        find.byType(BackdropFilter),
        blurActive ? findsOneWidget : findsNothing,
      );
      expect(
        tester.layers.whereType<BackdropFilterLayer>(),
        hasLength(blurActive ? 1 : 0),
      );
    }

    animation.value = 0.25;
    await tester.pump();
    final blur = find.byType(BackdropFilter);
    final filter = tester.widget<BackdropFilter>(blur).filter;
    final layer = tester.layers.whereType<BackdropFilterLayer>().single;
    expect(filter.toString(), contains('ImageFilter.blur'));
    expect(filter.toString(), isNot(contains('ImageFilter.compose')));
    animation.value = 0.26;
    await tester.pump();
    expect(tester.widget<BackdropFilter>(blur).filter, same(filter));
    expect(tester.layers.whereType<BackdropFilterLayer>().single, same(layer));
    expect(
      _effectiveScrimOpacity(tester, find.byKey(scrimKey)),
      closeTo(kSecondaryOverlayConfig.backgroundOpacity * 0.26, 1e-6),
    );
  });

  for (final overlay in [
    'Dialog',
    'Overlay panel',
    'Dropdown',
    'Bottom sheet',
  ]) {
    testWidgets('$overlay blurs only the page behind it', (tester) async {
      final size = defaultTargetPlatform == TargetPlatform.windows
          ? const Size(960, 600)
          : const Size(390, 700);
      setTestViewport(tester, size);
      final captureKey = GlobalKey();
      const foreground = SizedBox(
        width: 160,
        height: 80,
        child: Row(
          key: ValueKey('modal_foreground'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: ColoredBox(color: Colors.red)),
            Expanded(child: ColoredBox(color: Colors.blue)),
          ],
        ),
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: captureKey,
          child: MaterialApp(
            home: Scaffold(
              body: Stack(
                fit: StackFit.expand,
                children: [
                  const Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: ColoredBox(color: Colors.black)),
                      Expanded(child: ColoredBox(color: Colors.white)),
                    ],
                  ),
                  Align(
                    alignment: Alignment.topLeft,
                    child: Builder(
                      builder: (context) => overlay == 'Dropdown'
                          ? SizedBox(
                              width: 172,
                              child: UnifiedDropdownButtonFormField<int>(
                                initialValue: 0,
                                decoration: const InputDecoration(),
                                multilineItems: true,
                                items: const [
                                  DropdownMenuItem(
                                    value: 0,
                                    child: Text('Open'),
                                  ),
                                  DropdownMenuItem(value: 1, child: foreground),
                                ],
                                onChanged: (_) {},
                              ),
                            )
                          : TextButton(
                              onPressed: () => switch (overlay) {
                                'Overlay panel' => showAppOverlayPanel<void>(
                                  context: context,
                                  builder: (_) => foreground,
                                ),
                                'Bottom sheet' => AppBottomSheet.show<void>(
                                  context: context,
                                  builder: (_) => foreground,
                                ),
                                _ => showAppDialog<void>(
                                  context: context,
                                  builder: (_) => foreground,
                                ),
                              },
                              child: const Text('Open'),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      Future<List<int>> redAt(List<Offset> points) async {
        final boundary =
            captureKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = boundary.toImageSync();
        final bytes = (await tester.runAsync(() => image.toByteData()))!;
        final samples = [
          for (final point in points)
            bytes.getUint8(
              (point.dy.floor() * image.width + point.dx.floor()) * 4,
            ),
        ];
        image.dispose();
        return samples;
      }

      final background = [
        Offset(size.width / 2 - 2, 40),
        Offset(size.width / 2 + 2, 40),
      ];
      expect(await redAt(background), [0, 255]);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final blurred = await redAt(background);
      expect(blurred.first, greaterThan(20));
      expect(blurred.last - blurred.first, lessThan(55));
      final center = tester.getCenter(
        find.byKey(const ValueKey('modal_foreground')).last,
      );
      expect(
        await redAt([center - const Offset(2, 0), center + const Offset(2, 0)]),
        [(Colors.red.r * 255).round(), (Colors.blue.r * 255).round()],
      );

      await tester.tapAt(Offset(size.width - 1, 1));
      await tester.pumpAndSettle();
      expect(await redAt(background), [0, 255]);
    }, variant: kBothPlatforms);
  }

  for (final menuKind in [
    'Popup button',
    'Dropdown button',
    'Dropdown form field',
  ]) {
    testWidgets(
      '$menuKind blur dissipates smoothly and feathers out on close',
      (tester) async {
        const size = Size(600, 500);
        setTestViewport(tester, size);
        final captureKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: captureKey,
            child: MaterialApp(
              home: Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    const Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: ColoredBox(color: Colors.black)),
                        Expanded(child: ColoredBox(color: Colors.white)),
                      ],
                    ),
                    Align(
                      alignment: Alignment.topLeft,
                      child: Builder(
                        builder: (context) => switch (menuKind) {
                          'Popup button' => UnifiedPopupMenuButton<int>(
                            icon: Icons.add,
                            tooltip: 'Open',
                            entries: const [
                              UnifiedMenuEntry.action(value: 1, label: 'Item'),
                            ],
                            onSelected: (_) {},
                          ),
                          'Dropdown button' => UnifiedDropdownButton<int>(
                            value: 0,
                            items: const [
                              DropdownMenuItem(value: 0, child: Text('Open')),
                              DropdownMenuItem(value: 1, child: Text('Item')),
                            ],
                            onChanged: (_) {},
                          ),
                          _ => SizedBox(
                            width: 140,
                            child: UnifiedDropdownButtonFormField<int>(
                              initialValue: 0,
                              decoration: const InputDecoration(),
                              items: const [
                                DropdownMenuItem(value: 0, child: Text('Open')),
                                DropdownMenuItem(value: 1, child: Text('Item')),
                              ],
                              onChanged: (_) {},
                            ),
                          ),
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        Future<int> contrastAtSeam() async {
          final boundary =
              captureKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = boundary.toImageSync();
          final bytes = (await tester.runAsync(() => image.toByteData()))!;
          final left = bytes.getUint8(
            (40 * image.width + (size.width / 2 - 2).floor()) * 4,
          );
          final right = bytes.getUint8(
            (40 * image.width + (size.width / 2 + 2).floor()) * 4,
          );
          image.dispose();
          return right - left;
        }

        await tester.tap(
          menuKind == 'Popup button'
              ? find.byTooltip('Open')
              : find.text('Open'),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(AppModalBackground),
            matching: find.byType(Opacity),
          ),
          findsNothing,
        );
        final openContrast = await contrastAtSeam();
        expect(openContrast, lessThan(55));

        await tester.tapAt(Offset(size.width - 1, 1));
        await tester.pump();

        if (menuKind == 'Popup button') {
          await tester.pump(const Duration(milliseconds: 50));
          final earlyContrast = await contrastAtSeam();
          expect(earlyContrast, inExclusiveRange(openContrast, 255));

          await tester.pump(const Duration(milliseconds: 50));
          final midContrast = await contrastAtSeam();
          expect(midContrast, inExclusiveRange(earlyContrast, 255));

          await tester.pump(const Duration(milliseconds: 70));
          final tailContrast = await contrastAtSeam();
          expect(tailContrast, greaterThan(230));
        } else {
          await tester.pump(const Duration(milliseconds: 75));
          final earlyContrast = await contrastAtSeam();
          expect(earlyContrast, greaterThan(openContrast + 30));
          expect(earlyContrast, lessThan(255));

          await tester.pump(const Duration(milliseconds: 75));
          final midContrast = await contrastAtSeam();
          expect(midContrast, inExclusiveRange(earlyContrast, 255));

          await tester.pump(const Duration(milliseconds: 70));
          final tailContrast = await contrastAtSeam();
          expect(tailContrast, greaterThan(240));

          await tester.pump(const Duration(milliseconds: 30));
          expect(
            find.descendant(
              of: find.byType(AppModalBackground),
              matching: find.byType(BackdropFilter),
            ),
            findsNothing,
          );
        }

        await tester.pumpAndSettle();
        expect(await contrastAtSeam(), 255);
        expect(find.byType(AppModalBackground), findsNothing);
      },
    );
  }

  for (final scenario in [
    (platform: TargetPlatform.android, textScale: 1.0),
    (platform: TargetPlatform.android, textScale: 2.0),
    (platform: TargetPlatform.windows, textScale: 1.0),
    (platform: TargetPlatform.windows, textScale: 2.0),
  ]) {
    final platform = scenario.platform;
    for (final material in [false, true]) {
      testWidgets(
        '${material ? 'Material' : 'App'} input dialog avoids live IME insets on $platform at ${scenario.textScale} text scale',
        (tester) async {
          final size = platform == TargetPlatform.android
              ? const Size(390, 700)
              : const Size(960, 600);
          setTestViewport(tester, size);
          addTearDown(tester.view.resetViewInsets);
          tester.platformDispatcher.textScaleFactorTestValue =
              scenario.textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          String? result;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      result = await showAppDialog<String>(
                        context: context,
                        builder: (dialogContext) {
                          final input = TextFormField(
                            initialValue: 'Track',
                            autofocus: true,
                          );
                          void save() =>
                              Navigator.of(dialogContext).pop('Track');
                          return material
                              ? AlertDialog(
                                  title: const Text('Rename'),
                                  content: input,
                                  actions: [
                                    TextButton(
                                      onPressed: save,
                                      child: const Text('Save'),
                                    ),
                                  ],
                                )
                              : AppDialog(
                                  title: 'Rename',
                                  icon: Icons.edit_rounded,
                                  content: input,
                                  actions: AppDialogActions(
                                    children: [
                                      AppSecondaryButton(
                                        onPressed: () =>
                                            Navigator.of(dialogContext).pop(),
                                        label: 'Cancel',
                                      ),
                                      AppPrimaryButton(
                                        onPressed: save,
                                        label: 'Save',
                                      ),
                                    ],
                                  ),
                                );
                        },
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          final surface = material
              ? find
                    .descendant(
                      of: find.byType(Dialog),
                      matching: find.byType(Material),
                    )
                    .first
              : find.byKey(const ValueKey('app_dialog_surface'));
          final initialBounds = tester.getRect(surface);
          // A keyboard that fits below the existing menu must not move it.
          tester.view.viewInsets = const FakeViewPadding(bottom: 80);
          await tester.pumpAndSettle();
          expect(tester.getRect(surface), initialBounds);
          final keyboardHeight = platform == TargetPlatform.android
              ? 320.0
              : 220.0;
          tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
          await tester.pumpAndSettle();
          final keyboardTop = size.height - keyboardHeight;
          expect(tester.getRect(surface).bottom, lessThan(keyboardTop));
          final bounds = tester.getRect(surface);
          if (initialBounds.bottom > keyboardTop - (material ? 32 : 8)) {
            expect(
              bounds.bottom,
              closeTo(keyboardTop - (material ? 32 : 8), 0.01),
            );
          } else {
            expect(bounds, initialBounds);
          }
          expect(
            MediaQuery.viewInsetsOf(tester.element(find.byType(TextFormField))),
            EdgeInsets.zero,
          );
          tester.view.viewInsets = FakeViewPadding.zero;
          await tester.pumpAndSettle();
          expect(tester.getRect(surface), initialBounds);
          tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(result, 'Track');
          expect(find.text('Rename'), findsNothing);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets('centered menus use solid surfaces over the blurred page', (
    tester,
  ) async {
    const surfaceColor = Color(0xff2196f3);
    final theme = ThemeData(
      extensions: [AppDesignTokens.light.copyWith(barGlassEnabled: true)],
    );
    for (final isDialog in [true, false]) {
      Widget content(BuildContext context) => AppGlassSurface(
        backgroundColor: surfaceColor,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => isDialog
                    ? showAppDialog<void>(context: context, builder: content)
                    : showAppOverlayPanel<void>(
                        context: context,
                        builder: content,
                      ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final fill = find.descendant(
        of: find.byType(AppGlassSurface),
        matching: find.byType(ColoredBox),
      );
      expect(tester.widget<ColoredBox>(fill.first).color, surfaceColor);
      expect(
        find.descendant(
          of: find.byType(AppModalBackground),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(fill, findsNothing);
    }
  });

  testWidgets('dialog preserves the opening local theme across its route', (
    tester,
  ) async {
    final appScheme = ColorScheme.fromSeed(seedColor: Colors.blue);
    final localScheme = ColorScheme.fromSeed(seedColor: Colors.red);
    final localTheme = ThemeData(
      colorScheme: localScheme,
      inputDecorationTheme: InputDecorationTheme(
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: localScheme.primary, width: 1.4),
        ),
      ),
    );
    ThemeData? builderTheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: appScheme),
        home: Theme(
          data: localTheme,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (dialogContext) {
                    builderTheme = Theme.of(dialogContext);
                    return const AppDialog(
                      title: 'Cover theme',
                      content: TextField(autofocus: true),
                    );
                  },
                ),
                child: const Text('Open local dialog'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open local dialog'));
    await tester.pumpAndSettle();

    expect(builderTheme!.colorScheme, localScheme);
    expect(
      Theme.of(tester.element(find.byType(TextField))).colorScheme,
      localScheme,
    );
    final decoration = tester.widget<InputDecorator>(
      find.byType(InputDecorator),
    );
    expect(decoration.isFocused, isTrue);
    expect(
      decoration.decoration.focusedBorder!.borderSide.color,
      localScheme.primary,
    );
    expect(
      Theme.of(
        tester.element(find.byKey(const ValueKey('app_dialog_scrim'))),
      ).colorScheme,
      localScheme,
    );
  });

  testWidgets('overlay ink background fades with the panel on dismissal', (
    tester,
  ) async {
    final captureKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppOverlayPanel<void>(
                  context: context,
                  builder: (_) => Ink(
                    key: const ValueKey('fading_ink'),
                    width: 200,
                    height: 100,
                    decoration: BoxDecoration(
                      color: Colors.red,
                      borderRadius: BorderRadius.circular(24),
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
    final center = tester.getCenter(find.byKey(const ValueKey('fading_ink')));
    Future<int> redAtCenter() async {
      final boundary =
          captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = boundary.toImageSync();
      final bytes = await tester.runAsync(() => image.toByteData());
      final red = bytes!.getUint8(
        (center.dy.floor() * image.width + center.dx.floor()) * 4,
      );
      image.dispose();
      return red;
    }

    final initialRed = await redAtCenter();
    expect(initialRed, greaterThan(0));
    await tester.tapAt(const Offset(1, 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 248));
    expect(await redAtCenter(), lessThan(initialRed / 2));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fading_ink')), findsNothing);
  });

  testWidgets('shared app dialog renders content and returns a typed result', (
    tester,
  ) async {
    String? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () async {
                  result = await showAppDialog<String>(
                    context: context,
                    builder: (dialogContext) {
                      return AppDialog(
                        title: 'Rename queue',
                        icon: Icons.edit_rounded,
                        content: const Text('Queue name'),
                        actions: AppDialogActions(
                          children: [
                            AppSecondaryButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop(),
                              label: 'Cancel',
                            ),
                            AppPrimaryButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop('Night'),
                              label: 'Save',
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
                child: const Text('Show dialog'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show dialog'));
    await tester.pump();

    final dialogScrim = find.byKey(const ValueKey('app_dialog_scrim'));
    expect(_effectiveScrimOpacity(tester, dialogScrim), closeTo(0, 0.001));

    await tester.pump(kAppOverlayDuration ~/ 2);
    expect(
      _effectiveScrimOpacity(tester, dialogScrim),
      closeTo(
        kSecondaryOverlayConfig.curve.transform(0.5) *
            kSecondaryOverlayConfig.backgroundOpacity,
        0.001,
      ),
    );
    await tester.pump(kAppOverlayDuration ~/ 2);

    expect(find.byType(AppDialog), findsOneWidget);
    expect(find.byKey(const ValueKey('app_dialog_surface')), findsOneWidget);
    final surface = tester.widget<Container>(
      find.byKey(const ValueKey('app_dialog_surface')),
    );
    final surfaceDecoration = surface.decoration! as BoxDecoration;
    expect(surfaceDecoration.color, isNull);
    expect(surfaceDecoration.boxShadow, hasLength(2));
    final glass = find.descendant(
      of: find.byType(AppDialog),
      matching: find.byType(AppGlassSurface),
    );
    expect(glass, findsOneWidget);
    expect(
      find.descendant(of: glass, matching: find.byType(BackdropFilter)),
      findsNothing,
    );
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
      tester.getRect(glass),
      tester.getRect(find.byKey(const ValueKey('app_dialog_surface'))),
    );
    expect(find.byIcon(Icons.edit_rounded), findsOneWidget);
    expect(find.text('Rename queue'), findsOneWidget);
    expect(find.text('Queue name'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('app_dialog_surface')),
        matching: find.byType(ScaleTransition),
      ),
      findsOneWidget,
    );
    final cancelButton = find.widgetWithText(TextButton, 'Cancel');
    final saveButton = find.widgetWithText(FilledButton, 'Save');
    expect(
      tester
          .widget<TextButton>(cancelButton)
          .style
          ?.shape
          ?.resolve(const <WidgetState>{}),
      isA<StadiumBorder>(),
    );
    expect(
      tester
          .widget<FilledButton>(saveButton)
          .style
          ?.shape
          ?.resolve(const <WidgetState>{}),
      isA<StadiumBorder>(),
    );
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
          .widget<FilledButton>(saveButton)
          .style
          ?.minimumSize
          ?.resolve(const <WidgetState>{}),
      const Size(64, 40),
    );
    expect(
      tester.getSize(cancelButton).height,
      tester.getSize(saveButton).height,
    );
    expect(
      tester.getRect(saveButton).left,
      greaterThan(tester.getRect(cancelButton).right),
    );

    await tester.tap(saveButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(
      _effectiveScrimOpacity(
        tester,
        find.byKey(const ValueKey('app_dialog_scrim')),
      ),
      inExclusiveRange(0, kSecondaryOverlayConfig.backgroundOpacity),
    );

    await tester.pumpAndSettle();

    expect(result, 'Night');
    expect(find.byType(AppDialog), findsNothing);
  });

  testWidgets('IME submission keeps an entering dialog scrim continuous', (
    tester,
  ) async {
    final coordinator = UiInteractionCoordinator.instance;
    final observer = UiInteractionNavigatorObserver();
    coordinator.resetForTest();
    addTearDown(() {
      observer.dispose();
      coordinator.resetForTest();
    });
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        builder: (_, child) => AppNavigationInputLock(
          navigationAllowed: coordinator.navigationAllowed,
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppDialog<void>(
                context: context,
                builder: (dialogContext) => AppDialog(
                  title: 'Rename',
                  content: TextFormField(
                    initialValue: 'Track',
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    double scrimOpacity() => _effectiveScrimOpacity(
      tester,
      find.byKey(const ValueKey('app_dialog_scrim')),
    );
    final beforeClose = scrimOpacity();
    expect(
      beforeClose,
      closeTo(
        kSecondaryOverlayConfig.curve.transform(
              110 / kAppOverlayDuration.inMilliseconds,
            ) *
            kSecondaryOverlayConfig.backgroundOpacity,
        0.001,
      ),
    );
    expect(coordinator.navigationAllowed.value, isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(scrimOpacity(), closeTo(beforeClose, 0.001));
    await tester.pump(const Duration(milliseconds: 16));
    expect(scrimOpacity(), inExclusiveRange(0, beforeClose));
    await tester.pumpAndSettle();
    expect(find.byType(AppDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'scrollable dialog paints row feedback above its surface',
    (tester) async {
      String? selection;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            highlightColor: Colors.transparent,
            splashColor: Colors.red,
            splashFactory: AppTapHighlightFactory.forPlatform(
              defaultTargetPlatform,
            ),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selection = await showAppDialog<String>(
                    context: context,
                    builder: (dialogContext) => AppDialog(
                      title: 'Choose a model',
                      scrollable: true,
                      content: ListTile(
                        title: const Text('Preferred model'),
                        onTap: () => Navigator.pop(dialogContext, 'chosen'),
                      ),
                    ),
                  );
                },
                child: const Text('Open model picker'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open model picker'));
      await tester.pumpAndSettle();

      final row = find.widgetWithText(ListTile, 'Preferred model');
      final position = tester.getRect(row).centerLeft + const Offset(6, 0);
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find
            .descendant(
              of: find.byType(AppGlassSurface),
              matching: find.byType(RepaintBoundary),
            )
            .first,
      );
      final pixel = boundary.globalToLocal(position);
      Future<int> sample() async => (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final bytes = (await image.toByteData())!;
          final offset = pixel.dy.floor() * image.width + pixel.dx.floor();
          return bytes.getUint32(offset * 4);
        } finally {
          image.dispose();
        }
      }))!;

      final before = await sample();
      final press = await tester.startGesture(position);
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump(const Duration(milliseconds: 50));
      expect(await sample(), isNot(before));
      await press.cancel();
      await tester.pumpAndSettle();
      expect(await sample(), before);
      expect(selection, isNull);

      await tester.tapAt(position);
      await tester.pump();
      expect(await sample(), isNot(before));
      await tester.pumpAndSettle();
      expect(selection, 'chosen');
    },
    variant: kBothPlatforms,
  );

  testWidgets('shared app dialog dismisses when tapping background scrim', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppDialog<void>(
                context: context,
                builder: (_) => const AppDialog(
                  title: 'Dismissable dialog',
                  content: Text('Content'),
                ),
              ),
              child: const Text('Open dialog'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();
    expect(find.text('Dismissable dialog'), findsOneWidget);

    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();
    expect(find.text('Dismissable dialog'), findsNothing);
  });

  testWidgets('dialog actions stack on a narrow viewport', (tester) async {
    setTestViewport(tester, const Size(240, 600));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () {
                  showAppDialog<void>(
                    context: context,
                    builder: (dialogContext) {
                      return AppDialog(
                        title: 'Narrow dialog',
                        content: const Text('Content'),
                        actions: AppDialogActions(
                          children: [
                            AppSecondaryButton(
                              onPressed: () {},
                              label: 'Cancel',
                            ),
                            AppPrimaryButton(
                              onPressed: () {},
                              label: 'Confirm',
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
                child: const Text('Show'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    final cancelRect = tester.getRect(
      find.widgetWithText(TextButton, 'Cancel'),
    );
    final confirmRect = tester.getRect(
      find.widgetWithText(FilledButton, 'Confirm'),
    );
    expect(confirmRect.top, greaterThanOrEqualTo(cancelRect.bottom));
    expect(confirmRect.right, closeTo(cancelRect.right, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shared overlay panel fades in and out over platform overlay duration',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppOverlayPanel<void>(
                  context: context,
                  builder: (_) => const SizedBox(
                    key: ValueKey('overlay_panel_content'),
                    height: 120,
                    child: Text('Overlay content'),
                  ),
                ),
                child: const Text('Open overlay'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open overlay'));
      await tester.pump();

      final openingScrim = find.byKey(
        const ValueKey('app_overlay_panel_scrim'),
      );
      expect(_effectiveScrimOpacity(tester, openingScrim), closeTo(0, 0.001));
      final route = ModalRoute.of(
        tester.element(find.byKey(const ValueKey('overlay_panel_content'))),
      )!;
      expect(route.transitionDuration, kAppOverlayDuration);
      expect(route.reverseTransitionDuration, kAppOverlayDuration);

      double panelOpacity() => tester
          .widget<FadeTransition>(
            find.ancestor(
              of: find.byKey(const ValueKey('overlay_panel_content')),
              matching: find.bySubtype<FadeTransition>(),
            ),
          )
          .opacity
          .value;
      double scrimOpacity() => _effectiveScrimOpacity(
        tester,
        find.byKey(const ValueKey('app_overlay_panel_scrim')),
      );
      await tester.pump(kAppOverlayDuration ~/ 2);
      final middleOpacity = kSecondaryOverlayConfig.curve.transform(0.5);
      expect(panelOpacity(), closeTo(middleOpacity, 0.001));
      expect(
        scrimOpacity(),
        closeTo(
          panelOpacity() * kSecondaryOverlayConfig.backgroundOpacity,
          0.001,
        ),
      );
      await tester.pump(
        kAppOverlayDuration ~/ 2 - const Duration(milliseconds: 1),
      );
      expect(panelOpacity(), lessThan(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(panelOpacity(), 1);

      expect(find.text('Overlay content'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('overlay_panel_content')),
          matching: find.bySubtype<FadeTransition>(),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('overlay_panel_content')),
          matching: find.byType(ScaleTransition),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('app_overlay_panel_scrim')),
        findsOneWidget,
      );

      await tester.tapAt(const Offset(1, 1));
      await tester.pump();
      await tester.pump(kAppOverlayDuration ~/ 2);

      expect(
        scrimOpacity(),
        closeTo(
          kSecondaryOverlayConfig.backgroundOpacity * middleOpacity,
          0.001,
        ),
      );
      expect(panelOpacity(), closeTo(middleOpacity, 0.001));

      await tester.pump(
        kAppOverlayDuration ~/ 2 - const Duration(milliseconds: 1),
      );
      expect(find.text('Overlay content'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(panelOpacity(), closeTo(0, 0.001));
      await tester.pumpAndSettle();
      expect(find.text('Overlay content'), findsNothing);
    },
  );

  testWidgets('closing a partially opened panel keeps the fade continuous', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppOverlayPanel<void>(
                context: context,
                builder: (_) => const Text('Partial overlay'),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    double opacity() => tester
        .widget<FadeTransition>(
          find.ancestor(
            of: find.text('Partial overlay'),
            matching: find.bySubtype<FadeTransition>(),
          ),
        )
        .opacity
        .value;
    double scrimOpacity() => _effectiveScrimOpacity(
      tester,
      find.byKey(const ValueKey('app_overlay_panel_scrim')),
    );

    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final beforeClose = opacity();
    final scrimBeforeClose = scrimOpacity();
    expect(beforeClose, inExclusiveRange(0, 1));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(opacity(), closeTo(beforeClose, 0.001));
    expect(scrimOpacity(), closeTo(scrimBeforeClose, 0.001));
    var previous = beforeClose;
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(opacity(), lessThan(previous));
      expect(
        scrimOpacity(),
        closeTo(opacity() * kSecondaryOverlayConfig.backgroundOpacity, 0.001),
      );
      previous = opacity();
    }
    await tester.pumpAndSettle();
    expect(find.text('Partial overlay'), findsNothing);
  });

  testWidgets('shared overlay panel closes with the back route', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppOverlayPanel<void>(
                context: context,
                builder: (_) => const Text('Back overlay'),
              ),
              child: const Text('Open back overlay'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open back overlay'));
    await tester.pumpAndSettle();
    expect(find.text('Back overlay'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Back overlay'), findsNothing);
  });

  testWidgets(
    'shared overlay panel centers by default on mobile and avoids IME',
    (tester) async {
      setTestViewport(tester, const Size(400, 800));
      addTearDown(tester.view.resetViewInsets);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppOverlayPanel<void>(
                  context: context,
                  maxHeight: 240,
                  builder: (_) => const SizedBox(
                    key: ValueKey('default_centered_mobile_overlay'),
                    height: 240,
                    child: TextField(autofocus: true),
                  ),
                ),
                child: const Text('Open centered overlay'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open centered overlay'));
      await tester.pumpAndSettle();

      final panel = find.byKey(
        const ValueKey('default_centered_mobile_overlay'),
      );
      final initialRect = tester.getRect(panel);
      expect(initialRect.height, 240);
      expect(initialRect.center.dy, 400);

      tester.view.viewInsets = const FakeViewPadding(bottom: 160);
      await tester.pumpAndSettle();
      expect(tester.getRect(panel), initialRect);

      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      final shiftedRect = tester.getRect(panel);
      expect(shiftedRect.bottom, closeTo(472, 0.01));
      expect(shiftedRect.height, initialRect.height);

      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(tester.getRect(panel), initialRect);
    },
  );

  testWidgets('shared overlay panel can be centered on mobile', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppOverlayPanel<void>(
                context: context,
                maxHeight: 560,
                mobileOuterPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 24,
                ),
                builder: (_) => const SizedBox(
                  key: ValueKey('centered_mobile_overlay'),
                  height: 560,
                ),
              ),
              child: const Text('Open centered overlay'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open centered overlay'));
    await tester.pumpAndSettle();

    final panel = find.byKey(const ValueKey('centered_mobile_overlay'));
    final panelRect = tester.getRect(panel);
    expect(panelRect.height, 560);
    expect(panelRect.center.dy, 400);
  });

  testWidgets('shared overlay panel honors reduced motion', (tester) async {
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          home: Scaffold(body: _ReducedMotionOverlayLauncher()),
        ),
      ),
    );

    await tester.tap(find.text('Open reduced overlay'));
    await tester.pump();

    expect(find.text('Reduced overlay'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Reduced overlay'),
        matching: find.byType(ScaleTransition),
      ),
      findsNothing,
    );
    expect(
      find.ancestor(
        of: find.text('Reduced overlay'),
        matching: find.bySubtype<FadeTransition>(),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'nested PopScope isolates parent and child pop guards',
    (tester) async {
      var parentCanPop = false;
      var childCanPop = false;
      var parentPopInvocations = 0;
      var childBlockedInvocations = 0;
      var childDidPopInvocations = 0;
      late StateSetter setParentState;
      late StateSetter setChildState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (parentContext) => StatefulBuilder(
                    builder: (parentContext, setState) {
                      setParentState = setState;
                      return PopScope(
                        canPop: parentCanPop,
                        onPopInvokedWithResult: (didPop, _) {
                          parentPopInvocations++;
                        },
                        child: TextButton(
                          onPressed: () => showAppDialog<String>(
                            context: parentContext,
                            builder: (childContext) => StatefulBuilder(
                              builder: (childContext, setState) {
                                setChildState = setState;
                                return PopScope(
                                  canPop: childCanPop,
                                  onPopInvokedWithResult: (didPop, _) {
                                    if (didPop) {
                                      childDidPopInvocations++;
                                    } else {
                                      childBlockedInvocations++;
                                    }
                                  },
                                  child: const Text('Protected child'),
                                );
                              },
                            ),
                          ),
                          child: const Text('Open child'),
                        ),
                      );
                    },
                  ),
                ),
                child: const Text('Open parent'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open parent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open child'));
      await tester.pumpAndSettle();

      // Child guard blocks both barrier tap and back route without notifying parent.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Protected child'), findsOneWidget);
      expect(childBlockedInvocations, 2);
      expect(parentPopInvocations, 0);

      // Releasing child guard allows child dismissal even while parent guard is active.
      setChildState(() => childCanPop = true);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Protected child'), findsNothing);
      expect(find.text('Open child'), findsOneWidget);
      expect(childDidPopInvocations, 1);
      expect(parentPopInvocations, 0);

      // Parent guard still blocks root dismissal until released.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Open child'), findsOneWidget);
      expect(parentPopInvocations, 1);

      setParentState(() => parentCanPop = true);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Open child'), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'AppMenuHandle dismiss is idempotent and never closes parent',
    (tester) async {
      AppMenuHandle? childHandle;
      String? childResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (parentContext) => TextButton(
                    onPressed: () async {
                      childResult = await showAppDialog<String>(
                        context: parentContext,
                        builder: (childContext) {
                          childHandle = AppMenuHandle.readOf(childContext);
                          return const Text('Child menu');
                        },
                      );
                    },
                    child: const Text('Parent menu'),
                  ),
                ),
                child: const Text('Launch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Parent menu'));
      await tester.pumpAndSettle();
      expect(childHandle?.isActive, isTrue);
      expect(childHandle?.isCurrent, isTrue);

      childHandle!.dismiss('first');
      await tester.pump(const Duration(milliseconds: 50));
      // Simulate a late async completion firing mid-exit.
      childHandle!.dismiss('second');
      await tester.pumpAndSettle();

      expect(childResult, 'first');
      expect(childHandle!.isActive, isFalse);
      expect(find.text('Child menu'), findsNothing);
      expect(find.text('Parent menu'), findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'dismissing covered root menu waits until child menu closes then exits',
    (tester) async {
      VoidCallback? dismissRoot;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: context,
                  onDismissReady: (dismiss) => dismissRoot = dismiss,
                  builder: (parentContext) => TextButton(
                    onPressed: () => showAppDialog<void>(
                      context: parentContext,
                      builder: (childContext) => TextButton(
                        onPressed: () => AppMenuHandle.dismissOf(childContext),
                        child: const Text('Close child'),
                      ),
                    ),
                    child: const Text('Progress root'),
                  ),
                ),
                child: const Text('Launch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Progress root'));
      await tester.pumpAndSettle();
      expect(find.text('Close child'), findsOneWidget);

      // Root progress finishes while covered by child menu.
      dismissRoot!();
      await tester.pumpAndSettle();
      expect(find.text('Close child'), findsOneWidget);

      // Closing the child menu automatically dismisses the completed root menu.
      await tester.tap(find.text('Close child'));
      await tester.pumpAndSettle();
      expect(find.text('Close child'), findsNothing);
      expect(find.text('Progress root'), findsNothing);
      expect(find.byType(AppModalBackground), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'rapid three-level nested menu switch preserves smooth transitions and unclipped size',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (ctxA) => TextButton(
                    onPressed: () => showAppDialog<void>(
                      context: ctxA,
                      builder: (ctxB) => TextButton(
                        onPressed: () => showAppDialog<void>(
                          context: ctxB,
                          builder: (_) => const SizedBox(
                            width: 320,
                            height: 220,
                            child: Text('Menu C'),
                          ),
                        ),
                        child: const Text('Menu B'),
                      ),
                    ),
                    child: const Text('Menu A'),
                  ),
                ),
                child: const Text('Launch A'),
              ),
            ),
          ),
        ),
      );

      final effects = AppInteractionEffects.forPlatform(defaultTargetPlatform);
      await tester.tap(find.text('Launch A'));
      await tester.pumpAndSettle();

      // Open B, then halfway through open C.
      await tester.tap(find.text('Menu A'));
      await tester.pump();
      await tester.pump(effects.menuSwitchEnterDuration ~/ 3);
      expect(find.byType(AnimatedSize), findsOneWidget);
      expect(
        tester.widget<AnimatedSize>(find.byType(AnimatedSize)).clipBehavior,
        Clip.none,
      );

      await tester.tap(find.text('Menu B'));
      await tester.pump();
      await tester.pump(effects.menuSwitchEnterDuration ~/ 3);
      // Both previous menus remain fading smoothly rather than snapping out.
      expect(find.text('Menu C'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.text('Menu C'), findsOneWidget);
      expect(find.text('Menu B'), findsNothing);
      expect(find.text('Menu A'), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'continuing from a mid-exit dialog resumes scrim smoothly without jumping to full',
    (tester) async {
      late BuildContext page;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              page = context;
              return const Scaffold();
            },
          ),
        ),
      );

      final effects = AppInteractionEffects.forPlatform(defaultTargetPlatform);
      final first = showAppDialog<void>(
        context: page,
        builder: (ctx) => TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('First'),
        ),
      );
      await tester.pumpAndSettle();
      final scrim = find.byKey(const ValueKey('app_dialog_scrim'));
      final fullAlpha = _effectiveScrimOpacity(tester, scrim);

      await tester.tap(find.text('First'));
      await first;
      await tester.pump();
      await tester.pump(effects.overlayExitDuration ~/ 2);
      final midExitAlpha = _effectiveScrimOpacity(tester, scrim);
      expect(midExitAlpha, lessThan(fullAlpha * 0.92));

      final second = showAppDialog<void>(
        context: page,
        builder: (ctx) => TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Second'),
        ),
      );
      await tester.pump();
      final handoffStartAlpha = _effectiveScrimOpacity(tester, scrim);
      // Should not snap instantaneously back to full opacity on frame 0.
      expect(handoffStartAlpha, lessThan(fullAlpha * 0.95));

      await tester.pumpAndSettle();
      expect(find.text('Second'), findsOneWidget);
      expect(_effectiveScrimOpacity(tester, scrim), closeTo(fullAlpha, 0.005));

      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      await second;
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'dialog opened over active mobile bottom sheet avoids stacking a second blur layer',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AppBottomSheet.show<void>(
                  context: context,
                  builder: (sheetCtx) => SizedBox(
                    height: 200,
                    child: Center(
                      child: TextButton(
                        onPressed: () => showAppDialog<void>(
                          context: sheetCtx,
                          builder: (_) => const AppDialog(
                            title: 'Over sheet',
                            content: Text('Body'),
                          ),
                        ),
                        child: const Text('Open nested dialog'),
                      ),
                    ),
                  ),
                ),
                child: const Text('Open sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open sheet'));
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsOneWidget);

      await tester.tap(find.text('Open nested dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Over sheet'), findsOneWidget);
      // Only the bottom sheet's blur layer should exist, not a stacked second blur.
      expect(find.byType(BackdropFilter), findsOneWidget);
    },
  );

  testWidgets(
    'showAppTextInputPanel reports inline validation error and clears on edit',
    (tester) async {
      int? parsed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  parsed = await showAppTextInputPanel<int>(
                    context: context,
                    header: const AppEditPanelHeader(
                      icon: Icons.volume_up_rounded,
                      title: 'Volume',
                    ),
                    initialValue: '',
                    cancelLabel: 'Cancel',
                    submitLabel: 'Confirm',
                    invalidMessage: 'Enter 0-150',
                    parse: (text) {
                      final value = int.tryParse(text.trim());
                      return value != null && value >= 0 && value <= 150
                          ? value
                          : null;
                    },
                  );
                },
                child: const Text('Open input'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open input'));
      await tester.pumpAndSettle();
      final inputScrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(AppEditPanelForm),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(inputScrollable.position.maxScrollExtent, 0);

      await tester.enterText(find.byType(TextField), '999');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Enter 0-150'), findsOneWidget);
      expect(inputScrollable.position.maxScrollExtent, 0);
      expect(parsed, isNull);

      await tester.enterText(find.byType(TextField), '80');
      await tester.pump();
      expect(find.text('Enter 0-150'), findsNothing);

      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(parsed, 80);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'showAppTextInputPanel parses once per submit even without invalidMessage',
    (tester) async {
      var parseCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppTextInputPanel<String>(
                  context: context,
                  header: const AppEditPanelHeader(
                    icon: Icons.edit_rounded,
                    title: 'Group',
                  ),
                  initialValue: '',
                  cancelLabel: 'Cancel',
                  submitLabel: 'Confirm',
                  parse: (text) {
                    parseCalls++;
                    return text.trim().isEmpty ? null : text.trim();
                  },
                ),
                child: const Text('Open single parse'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open single parse'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Confirm'));
      await tester.pump();
      expect(parseCalls, 1);

      await tester.enterText(find.byType(TextField), 'Favorites');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(parseCalls, 2);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'AppDialog and showAppTextInputPanel stay overflow-free on short landscape viewport with IME',
    (tester) async {
      setTestViewport(tester, const Size(800, 360));
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(800, 360),
            viewInsets: EdgeInsets.only(bottom: 180),
          ),
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Row(
                  children: [
                    TextButton(
                      onPressed: () => showAppDialog<void>(
                        context: context,
                        builder: (ctx) => AppDialog(
                          title: 'Short viewport dialog',
                          icon: Icons.info_outline_rounded,
                          scrollable: true,
                          content: const Text('Line 1\nLine 2\nLine 3\nLine 4'),
                          actions: AppDialogActions(
                            children: [
                              AppSecondaryButton(
                                onPressed: () => Navigator.pop(ctx),
                                label: 'Cancel',
                              ),
                              AppPrimaryButton(
                                onPressed: () => Navigator.pop(ctx),
                                label: 'Confirm',
                              ),
                            ],
                          ),
                        ),
                      ),
                      child: const Text('Open dialog'),
                    ),
                    TextButton(
                      onPressed: () => showAppTextInputPanel<String>(
                        context: context,
                        header: const AppEditPanelHeader(
                          icon: Icons.edit_rounded,
                          title: 'Rename',
                        ),
                        initialValue: 'Item',
                        cancelLabel: 'Cancel',
                        submitLabel: 'Confirm',
                        parse: (text) => text.trim().isEmpty ? null : text,
                      ),
                      child: const Text('Open text input'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open dialog'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Confirm'));
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Open text input'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Confirm'));
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'non-scrollable AppDialog hosting Flexible picker survives < 220px height and fractional padding',
    (tester) async {
      tester.view.devicePixelRatio = 2.75;
      tester.view.physicalSize = const Size(800 * 2.75, 260 * 2.75);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewPadding: const EdgeInsets.fromLTRB(24.3, 19.3, 24.3, 19.3),
              padding: const EdgeInsets.fromLTRB(24.3, 19.3, 24.3, 19.3),
              viewInsets: const EdgeInsets.only(bottom: 60.7),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppDialog<void>(
                  context: context,
                  builder: (dialogContext) => DestinationPicker(
                    title: 'Choose destination',
                    icon: Icons.queue_music_rounded,
                    centered: true,
                    createButton: TextButton(
                      onPressed: () {},
                      child: const Text('New'),
                    ),
                    list: ListView.builder(
                      shrinkWrap: true,
                      itemCount: 10,
                      itemBuilder: (_, index) =>
                          ListTile(title: Text('Item $index')),
                    ),
                    actions: AppBottomSheetActions(
                      cancelLabel: 'Cancel',
                      confirmLabel: 'Confirm',
                      onCancel: () => AppMenuHandle.dismissOf(dialogContext),
                      onConfirm: () => AppMenuHandle.dismissOf(dialogContext),
                    ),
                  ),
                ),
                child: const Text('Open picker'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open picker'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Choose destination'), findsOneWidget);
      await tester.ensureVisible(find.text('Cancel'));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );
}

class _ReducedMotionOverlayLauncher extends StatelessWidget {
  const _ReducedMotionOverlayLauncher();

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () => showAppOverlayPanel<void>(
        context: context,
        builder: (_) => const Text('Reduced overlay'),
      ),
      child: const Text('Open reduced overlay'),
    );
  }
}
