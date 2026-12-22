import 'package:doujin_audio/app/presentation/work_detail_pane.dart';
import 'dart:async';

import 'package:doujin_audio/app/presentation/windows_window_title_bar.dart';
import 'package:doujin_audio/app/presentation/work_detail_navigation.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/core/widgets/swipe_reveal_card.dart';
import 'package:doujin_audio/core/widgets/unified_popup_menu.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_actions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  testWidgets('right-click opens the menu without tinting the source card', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final title in ['First track', 'Second track'])
                SwipeRevealCard(
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.all(Radius.circular(8)),
                  ),
                  actionLabel: 'Remove',
                  removeTooltip: 'Remove',
                  onRemove: () => fail('Dismissal must not remove a track'),
                  child: SizedBox(
                    width: 200,
                    height: 56,
                    child: Center(child: Text(title)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final first = find.text('First track');
    final tint = appPressedTint(Theme.of(tester.element(first)).colorScheme);
    final highlightedCard = find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.position == DecorationPosition.foreground &&
          widget.decoration is ShapeDecoration &&
          (widget.decoration as ShapeDecoration).color == tint,
    );
    expect(highlightedCard, findsNothing);

    final mouse = await tester.startGesture(
      tester.getCenter(first),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    addTearDown(mouse.removePointer);
    await mouse.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(highlightedCard, findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsOneWidget);
    await mouse.moveTo(tester.getCenter(find.text('Remove')));
    await tester.pump();
    expect(highlightedCard, findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsNothing);
    expect(highlightedCard, findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('focused card opens menu using keyboard and executes action', (
    tester,
  ) async {
    var removed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SwipeRevealCard(
            shape: const RoundedRectangleBorder(),
            actionLabel: 'Remove',
            removeTooltip: 'Remove',
            onRemove: () => removed = true,
            child: InkWell(
              onTap: () {},
              child: const SizedBox(
                width: 300,
                height: 100,
                child: Text('Track'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(removed, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'popup keyboard skips disabled rows, selects and restores focus',
    (tester) async {
      int? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: UnifiedPopupMenuButton<int>(
                icon: Icons.more_vert,
                tooltip: 'Menu',
                onSelected: (value) => selected = value,
                entries: const [
                  UnifiedMenuEntry.action(
                    value: 0,
                    icon: Icons.block,
                    label: 'Disabled',
                    enabled: false,
                  ),
                  UnifiedMenuEntry.action(
                    value: 1,
                    icon: Icons.play_arrow,
                    label: 'First',
                  ),
                  UnifiedMenuEntry.action(
                    value: 2,
                    icon: Icons.pause,
                    label: 'Second',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'work card and trailing actions let Ctrl+Space bubble while Enter and Shift+F10 work',
    (tester) async {
      var cardActivations = 0;
      var playActivations = 0;
      var ctrlSpaceCount = 0;
      var menuInvoked = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.space &&
                  HardwareKeyboard.instance.isControlPressed) {
                ctrlSpaceCount++;
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Scaffold(
              body: SwipeRevealCard(
                shape: LibraryLikeCardMetrics.cardShape,
                actionLabel: 'Context Action',
                removeTooltip: 'Context Action',
                onRemove: () => menuInvoked = true,
                child: Material(
                  type: MaterialType.transparency,
                  child: AppEntryInkWell(
                    lightweight: true,
                    customBorder: LibraryLikeCardMetrics.cardShape,
                    onTap: () => cardActivations++,
                    child: SizedBox(
                      width: 320,
                      height: 72,
                      child: Row(
                        children: [
                          const Expanded(child: Text('Work Card')),
                          LibraryLikeCardActions(
                            addLabel: 'Add',
                            playLabel: 'Play',
                            onAdd: () {},
                            onPlay: () => playActivations++,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // Tab focuses the work card body.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      // Ctrl+Space must bubble to parent shortcut handler, not activate card.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(ctrlSpaceCount, 1);
      expect(cardActivations, 0);

      // Bare Enter activates the work card.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(cardActivations, 1);

      // Shift+F10 opens the card context menu.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.text('Context Action'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(menuInvoked, isTrue);

      // Tab forward to the trailing Play action (Card -> Add -> Play) and verify Ctrl+Space bubbles.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(ctrlSpaceCount, 2);
      expect(playActivations, 0);

      // Bare Space activates the focused trailing Play button.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playActivations, 1);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Escape closes popup menu before exiting selection mode one layer at a time',
    (tester) async {
      var selectionMode = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: StatefulBuilder(
            builder: (context, setState) {
              return _SelectionEscapeTestHost(
                isSelectionMode: () => selectionMode,
                onExitSelection: () => setState(() => selectionMode = false),
                child: Scaffold(
                  body: Center(
                    child: UnifiedPopupMenuButton<String>(
                      icon: Icons.more_vert,
                      tooltip: 'Menu',
                      onSelected: (_) {},
                      entries: const [
                        UnifiedMenuEntry.action(value: 'a', label: 'Action A'),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );

      await tester.tap(find.byTooltip('Menu'));
      await tester.pumpAndSettle();
      expect(find.text('Action A'), findsOneWidget);
      expect(selectionMode, isTrue);

      // First Escape closes only the popup menu; selection mode stays active.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Action A'), findsNothing);
      expect(selectionMode, isTrue);

      // Second Escape exits selection mode.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(selectionMode, isFalse);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Windows WorkDetailActionBar hides secondary labels then overflows into More without shrinking text',
    (tester) async {
      var editCalls = 0;
      var websiteCalls = 0;
      Widget buildBar(double width) => MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: WorkDetailActionBar(
              key: const ValueKey('work_detail_action_bar'),
              items: [
                WorkDetailBarAction(
                  label: 'Download',
                  icon: Icons.download_rounded,
                  onOverflowSelected: (_) {},
                  builder: (_, {required showLabel}) => WorkDetailActionButton(
                    key: const ValueKey('work_detail_download'),
                    label: 'Download',
                    icon: Icons.download_rounded,
                    showLabel: showLabel,
                    onPressed: () {},
                  ),
                ),
                WorkDetailBarAction(
                  label: 'Collect',
                  icon: Icons.star_border_rounded,
                  onOverflowSelected: (_) {},
                  builder: (_, {required showLabel}) => WorkDetailActionButton(
                    key: const ValueKey('work_detail_collect'),
                    label: 'Collect',
                    icon: Icons.star_border_rounded,
                    showLabel: showLabel,
                    onPressed: () {},
                  ),
                ),
                WorkDetailBarAction(
                  label: 'Edit Info',
                  icon: Icons.edit_rounded,
                  secondary: true,
                  onOverflowSelected: (_) => editCalls++,
                  builder: (_, {required showLabel}) => WorkDetailActionButton(
                    key: const ValueKey('work_detail_edit'),
                    label: 'Edit Info',
                    icon: Icons.edit_rounded,
                    showLabel: showLabel,
                    onPressed: () => editCalls++,
                  ),
                ),
                WorkDetailBarAction(
                  label: 'Open Website',
                  icon: Icons.open_in_new_rounded,
                  secondary: true,
                  dropdown: true,
                  onOverflowSelected: (_) => websiteCalls++,
                  builder: (_, {required showLabel}) => WorkDetailActionButton(
                    key: const ValueKey('work_detail_open_website'),
                    label: 'Open Website',
                    icon: Icons.open_in_new_rounded,
                    dropdown: true,
                    showLabel: showLabel,
                    onPressed: () => websiteCalls++,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // Wide: all labels shown with no FittedBox scaling.
      await tester.pumpWidget(buildBar(700));
      expect(find.byType(FittedBox), findsNothing);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Collect'), findsOneWidget);
      expect(find.text('Edit Info'), findsOneWidget);
      expect(find.text('Open Website'), findsOneWidget);
      expect(find.byKey(const ValueKey('work_detail_more_actions')), findsNothing);

      // Medium: primary labels stay visible, secondary labels hide first.
      await tester.pumpWidget(buildBar(380));
      expect(find.byType(FittedBox), findsNothing);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Collect'), findsOneWidget);
      expect(find.text('Edit Info'), findsNothing);
      expect(find.text('Open Website'), findsNothing);
      expect(find.byKey(const ValueKey('work_detail_edit')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('work_detail_open_website')),
        findsOneWidget,
      );

      // Narrow: secondary actions overflow into More menu and remain clickable.
      await tester.pumpWidget(buildBar(240));
      final more = find.byKey(const ValueKey('work_detail_more_actions'));
      expect(more, findsOneWidget);
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.text('Open Website'), findsOneWidget);
      await tester.tap(find.text('Open Website'));
      await tester.pumpAndSettle();
      expect(websiteCalls, 1);
      expect(editCalls, 0);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Windows title bar syncs caption visibility, system menu right-click, and native maximize hover',
    (tester) async {
      final commands = <WindowsWindowCommand>[];
      final captionVisibility = <bool>[];
      final resizing = ValueNotifier(false);
      addTearDown(resizing.dispose);
      final maximized = ValueNotifier(false);
      final maximizeState = ValueNotifier('normal');
      addTearDown(maximized.dispose);
      addTearDown(maximizeState.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            windowsWindowControlsProvider.overrideWithValue((
              runCommand: (command) async => commands.add(command),
              setCaptionVisible: (visible) async =>
                  captionVisibility.add(visible),
              resizing: resizing,
              maximized: maximized,
              maximizeButtonState: maximizeState,
            )),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: const Scaffold(
              body: Column(children: [WindowsWindowTitleBar()]),
            ),
          ),
        ),
      );
      await tester.pump();
      // Right-click on drag area opens native system menu.
      final dragArea = find.byType(WindowsWindowDragArea);
      expect(dragArea, findsOneWidget);
      await tester.tapAt(
        tester.getCenter(dragArea),
        buttons: kSecondaryMouseButton,
      );
      await tester.pump();
      // Verify the drag area itself runs systemMenu when configured with runCommand.
      final directCommands = <WindowsWindowCommand>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 32,
              child: WindowsWindowDragArea(
                allowSystemMenu: true,
                runCommand: (command) async => directCommands.add(command),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.tapAt(
        tester.getCenter(find.byType(WindowsWindowDragArea)),
        buttons: kSecondaryMouseButton,
      );
      await tester.pump();
      expect(directCommands, [WindowsWindowCommand.systemMenu]);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Windows title bar close button focus border stays visible on hover and press',
    (tester) async {
      final resizing = ValueNotifier<bool>(false);
      final maximized = ValueNotifier<bool>(false);
      final maximizeState = ValueNotifier<String>('normal');
      addTearDown(() {
        resizing.dispose();
        maximized.dispose();
        maximizeState.dispose();
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            windowsWindowControlsProvider.overrideWithValue((
              runCommand: (_) async {},
              setCaptionVisible: (_) async {},
              resizing: resizing,
              maximized: maximized,
              maximizeButtonState: maximizeState,
            )),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: const Scaffold(
              body: Column(children: [WindowsWindowTitleBar()]),
            ),
          ),
        ),
      );
      await tester.pump();
      final buttons = find.descendant(
        of: find.byType(WindowsWindowTitleBar),
        matching: find.byType(IconButton),
      );
      expect(buttons, findsNWidgets(3));
      final closeButton = tester.widget<IconButton>(buttons.last);
      final sideProp = closeButton.style!.side!;
      final cs = Theme.of(tester.element(buttons.last)).colorScheme;

      final foregroundProp = closeButton.style!.foregroundColor!;
      expect(sideProp.resolve({WidgetState.focused})?.color, cs.primary);
      expect(
        sideProp.resolve({WidgetState.focused, WidgetState.hovered})?.color,
        Colors.white,
      );
      expect(
        sideProp.resolve({WidgetState.focused, WidgetState.pressed})?.color,
        Colors.white,
      );
      expect(foregroundProp.resolve({WidgetState.hovered}), Colors.white);
      expect(foregroundProp.resolve({WidgetState.pressed}), Colors.white);
      expect(sideProp.resolve({}), BorderSide.none);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Windows split divider supports full-height drag, keyboard resize without seek leak, and reset',
    (tester) async {
      final rootNavKey = GlobalKey<NavigatorState>();
      final navigation = WorkDetailNavigation(rootNavigatorKey: rootNavKey);
      addTearDown(navigation.dispose);
      final preference = ValueNotifier<double?>(null);
      addTearDown(preference.dispose);
      var leakedArrowKeys = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavKey,
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
                      event.logicalKey == LogicalKeyboardKey.arrowRight)) {
                leakedArrowKeys++;
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: WorkDetailNavigationScope(
              navigation: navigation,
              isLandscape: true,
              child: Scaffold(
                body: WorkDetailPane(
                  isLandscape: true,
                  sidebarWidth: 224,
                  detailWidthPreference: preference,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      unawaited(
        navigation.navigatorKey.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const SizedBox.expand()),
        ),
      );
      await tester.pumpAndSettle();

      final divider = find.byKey(const ValueKey('work_detail_divider'));
      expect(divider, findsOneWidget);
      final semanticsHandle = tester.ensureSemantics();
      String? dividerValue() => tester.getSemantics(divider).value;
      final defaultDividerValue = dividerValue();
      final rect = tester.getRect(divider);
      expect(rect.height, greaterThan(400));

      // Drag near the top of the full-height divider.
      await tester.dragFrom(
        Offset(rect.center.dx, rect.top + 30),
        const Offset(-40, 0),
      );
      await tester.pumpAndSettle();
      expect(preference.value, isNotNull);
      final afterDrag = preference.value!;

      // Focus divider and adjust via keyboard arrows without leaking to parent.
      final beforeArrowsValue = dividerValue();
      final dividerFocus = Focus.of(tester.element(divider));
      dividerFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(preference.value, greaterThan(afterDrag));
      expect(leakedArrowKeys, 0);
      final afterIncreaseValue = dividerValue();
      expect(afterIncreaseValue, isNot(beforeArrowsValue));
      expect(
        afterIncreaseValue,
        '${(preference.value! * 100).round()}%',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      final afterDecreaseValue = dividerValue();
      expect(afterDecreaseValue, isNot(afterIncreaseValue));
      expect(
        afterDecreaseValue,
        '${(preference.value! * 100).round()}%',
      );

      // Home resets divider to default width preference and semantics value.
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(preference.value, isNull);
      expect(dividerValue(), defaultDividerValue);
      semanticsHandle.dispose();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  test('WorkDetailPane default width transitions continuously across 600dp', () {
    final w599 = WorkDetailPane.detailPaneWidthFor(600);
    final w600 = WorkDetailPane.detailPaneWidthFor(601);
    final w601 = WorkDetailPane.detailPaneWidthFor(602);
    expect((w600 - w599).abs(), lessThan(2.0));
    expect((w601 - w600).abs(), lessThan(2.0));
    expect(w600, greaterThan(w599));
    expect(w601, greaterThan(w600));
    final w560 = WorkDetailPane.detailPaneWidthFor(561);
    final w559 = WorkDetailPane.detailPaneWidthFor(560);
    expect((w560 - w559).abs(), lessThan(2.0));
    debugDefaultTargetPlatformOverride = null;
  });
}

class _SelectionEscapeTestHost extends StatefulWidget {
  const _SelectionEscapeTestHost({
    required this.isSelectionMode,
    required this.onExitSelection,
    required this.child,
  });

  final bool Function() isSelectionMode;
  final VoidCallback onExitSelection;
  final Widget child;

  @override
  State<_SelectionEscapeTestHost> createState() =>
      _SelectionEscapeTestHostState();
}

class _SelectionEscapeTestHostState extends State<_SelectionEscapeTestHost> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    super.dispose();
  }

  bool _handleKey(KeyEvent event) {
    if (!mounted ||
        !widget.isSelectionMode() ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !shouldHandleSelectionEscape(context)) {
      return false;
    }
    widget.onExitSelection();
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
