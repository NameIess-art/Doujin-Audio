import 'support/asmr_controller_test_fixture.dart';
import 'support/test_helpers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart'
    show AppButtonPointerRegion;
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/core/ui/visual_settings_providers.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/application/asmr_preferences.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/asmr/presentation/voice_actor_label.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_metadata.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_asmr_repository.dart';
import 'package:doujin_audio/core/widgets/horizontal_edge_fade_scroll.dart';

class _InMemoryAsmrPreferencesStore extends AsmrPreferencesStore {
  _InMemoryAsmrPreferencesStore()
    : super(repository: SqliteAsmrRepository(database: AppDatabase.instance));

  AsmrTagPreferences _tags = AsmrTagPreferences();
  AsmrTagPreferences _voices = AsmrTagPreferences();
  AsmrTagPreferences _circles = AsmrTagPreferences();

  @override
  Future<
    ({
      AsmrTagPreferences tags,
      AsmrTagPreferences voiceActors,
      AsmrTagPreferences circles,
    })
  >
  loadAllInterestPreferences() async => (
    tags: AsmrTagPreferences.fromJson(
      _tags.toJson(),
      catalog: _tags.toCatalogJson(),
    ),
    voiceActors: AsmrTagPreferences.fromJson(
      _voices.toJson(),
      catalog: _voices.toCatalogJson(),
    ),
    circles: AsmrTagPreferences.fromJson(
      _circles.toJson(),
      catalog: _circles.toCatalogJson(),
    ),
  );

  @override
  Future<void> saveTagPreferences(AsmrTagPreferences value) async {
    _tags = AsmrTagPreferences.fromJson(
      value.toJson(),
      catalog: value.toCatalogJson(),
    );
  }

  @override
  Future<void> saveVoiceActorPreferences(AsmrTagPreferences value) async {
    _voices = AsmrTagPreferences.fromJson(
      value.toJson(),
      catalog: value.toCatalogJson(),
    );
  }

  @override
  Future<void> saveCirclePreferences(AsmrTagPreferences value) async {
    _circles = AsmrTagPreferences.fromJson(
      value.toJson(),
      catalog: value.toCatalogJson(),
    );
  }
}

Future<List<int>> _pixel(
  WidgetTester tester,
  GlobalKey capture,
  Offset globalPoint,
) async => (await tester.runAsync(() async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(capture),
  );
  final point = boundary.globalToLocal(globalPoint);
  final image = await boundary.toImage();
  final bytes = (await image.toByteData())!;
  final offset = (point.dy.floor() * image.width + point.dx.floor()) * 4;
  final result = bytes.buffer
      .asUint8List(bytes.offsetInBytes + offset, 4)
      .toList();
  image.dispose();
  return result;
}))!;

void main() {
  for (final scenario in [
    (name: 'top left', rect: const Rect.fromLTWH(12, 12, 80, 28)),
    (name: 'top right', rect: const Rect.fromLTWH(298, 12, 80, 28)),
    (name: 'bottom left', rect: const Rect.fromLTWH(12, 660, 80, 28)),
    (name: 'bottom right', rect: const Rect.fromLTWH(298, 660, 80, 28)),
    (name: 'wide row', rect: const Rect.fromLTWH(12, 320, 366, 28)),
    (name: 'tall left row', rect: const Rect.fromLTWH(12, 12, 80, 676)),
    (name: 'tall right row', rect: const Rect.fromLTWH(298, 12, 80, 676)),
    (name: 'work card', rect: const Rect.fromLTWH(160, 320, 80, 28)),
    (name: 'oversized row', rect: const Rect.fromLTWH(12, 12, 366, 676)),
  ]) {
    testWidgets(
      'element menu avoids its ${scenario.name} source inside an offset pane',
      (tester) async {
        setTestViewport(tester, const Size(800, 800));
        var copies = 0;
        const elementKey = ValueKey('corner-menu-source');
        const child = SizedBox.expand(key: elementKey, child: Text('Tag'));
        final workCard = scenario.name == 'work card';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    left: 60,
                    top: 40,
                    width: 390,
                    height: 700,
                    child: Navigator(
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          body: Stack(
                            children: [
                              Positioned.fromRect(
                                rect: scenario.rect,
                                child: workCard
                                    ? const ElementActionMenu.workCard(
                                        'Tag',
                                        child,
                                      )
                                    : ElementActionMenu(
                                        value: 'Tag',
                                        onCopy: () => copies++,
                                        child: child,
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final source = find.byKey(elementKey);
        final itemRect = tester.getRect(source);
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            source,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(source);
        }
        await tester.pumpAndSettle();
        final card = find
            .ancestor(of: find.text('Copy'), matching: find.byType(ClipRRect))
            .first;
        final menuRect = tester.getRect(card);
        expect(menuRect.left, greaterThanOrEqualTo(70));
        expect(menuRect.right, lessThanOrEqualTo(440));
        expect(menuRect.top, greaterThanOrEqualTo(48));
        expect(menuRect.bottom, lessThanOrEqualTo(732));
        if (scenario.name != 'oversized row') {
          expect(menuRect.overlaps(itemRect), isFalse);
          expect(
            [
              (menuRect.top - itemRect.bottom - 4).abs(),
              (itemRect.top - menuRect.bottom - 4).abs(),
              (menuRect.left - itemRect.right - 4).abs(),
              (itemRect.left - menuRect.right - 4).abs(),
            ].any((gap) => gap < 0.01),
            isTrue,
          );
        } else {
          // With no free side, move to a pane edge to minimize overlap.
          expect(menuRect.overlaps(itemRect), isTrue);
          expect(
            menuRect.left == 70 ||
                menuRect.right == 440 ||
                menuRect.top == 48 ||
                menuRect.bottom == 732,
            isTrue,
          );
        }
        if (workCard) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.tap(find.text('Copy'));
        }
        await tester.pumpAndSettle();
        expect(find.text('Copy'), findsNothing);
        expect(copies, workCard ? 0 : 1);
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'ElementActionMenu.workCard omits Focus, CallbackShortcuts, and AppButtonPointerRegion',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: ElementActionMenu.workCard('Tag', Text('#Tag')),
            ),
          ),
        ),
      );
      final region = find.byType(ElementActionMenu);
      expect(
        find.descendant(of: region, matching: find.byType(Focus)),
        findsNothing,
      );
      expect(
        find.descendant(of: region, matching: find.byType(CallbackShortcuts)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: region,
          matching: find.byType(AppButtonPointerRegion),
        ),
        findsNothing,
      );
    },
    variant: kBothPlatforms,
  );
  for (final brightness in Brightness.values) {
    testWidgets(
      'metadata capsule hover paints and clears in $brightness',
      (tester) async {
        final capture = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: RepaintBoundary(
                key: capture,
                child: SizedBox(
                  width: 320,
                  child: WorkDetailMetadata(
                    voiceActors: const ['Voice'],
                    tags: const ['Tag'],
                    onCopy: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(500, 500));
        addTearDown(mouse.removePointer);
        for (final name in ['voice_actor_Voice', 'tag_#Tag']) {
          final capsule = find.byKey(ValueKey('work_detail_$name'));
          final rect = tester.getRect(capsule);
          final point = Offset(rect.center.dx, rect.top + 3);
          final before = await _pixel(tester, capture, point);
          await mouse.moveTo(rect.center);
          await tester.pumpAndSettle();
          expect(
            await _pixel(tester, capture, point),
            isNot(before),
            reason: name,
          );
          await mouse.moveTo(const Offset(500, 500));
          await tester.pumpAndSettle();
          expect(await _pixel(tester, capture, point), before, reason: name);
        }
      },
      variant: kWindowsPlatform,
    );

    testWidgets(
      'work card element press paints within its own bounds in $brightness',
      (tester) async {
        final capture = GlobalKey();
        const element = ValueKey('work-card-element');
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: RepaintBoundary(
                key: capture,
                child: const Material(
                  child: Center(
                    child: ElementActionMenu.workCard(
                      'Tag',
                      SizedBox(
                        key: element,
                        width: 80,
                        height: 24,
                        child: Center(child: Text('#Tag')),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final rect = tester.getRect(find.byKey(element));
        final inside = rect.centerLeft + const Offset(8, 0);
        final outside = rect.centerLeft - const Offset(8, 0);
        final isWindows = defaultTargetPlatform == TargetPlatform.windows;
        final pointer = await tester.createGesture(
          kind: isWindows ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
        );
        await pointer.addPointer(location: outside);
        addTearDown(pointer.removePointer);
        await tester.pumpAndSettle();
        final before = await _pixel(tester, capture, inside);
        final outsideBefore = await _pixel(tester, capture, outside);

        if (isWindows) {
          await pointer.moveTo(inside);
          await tester.pumpAndSettle();
          expect(await _pixel(tester, capture, inside), isNot(before));
        }
        final beforePress = await _pixel(tester, capture, inside);
        await pointer.down(inside);
        await tester.pump(const Duration(milliseconds: 200));
        // Primary mouse clicks open the parent work card rather than the chip
        // context menu, so Windows retains hover without flashing press ink.
        expect(
          await _pixel(tester, capture, inside),
          isWindows ? beforePress : isNot(beforePress),
        );
        expect(await _pixel(tester, capture, outside), outsideBefore);

        await pointer.cancel();
        await tester.pumpAndSettle();
        expect(await _pixel(tester, capture, inside), beforePress);
        if (isWindows) {
          await pointer.moveTo(outside);
          await tester.pumpAndSettle();
        }
        expect(await _pixel(tester, capture, inside), before);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'metadata stays still until manually scrolled on both platforms',
    (tester) async {
      Future<void> pumpMetadata({required bool overflowing}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                child: WorkDetailMetadata(
                  key: ValueKey(overflowing),
                  voiceActors: overflowing
                      ? List.generate(12, (index) => 'Voice actor $index')
                      : const ['Voice'],
                  tags: overflowing
                      ? List.generate(12, (index) => 'Work tag $index')
                      : const ['ASMR'],
                  onCopy: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      ScrollPosition position(String prefix) => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(ValueKey('work_detail_${prefix}_scroller')),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      await pumpMetadata(overflowing: true);
      for (final prefix in ['voice_actor', 'tag']) {
        expect(position(prefix).maxScrollExtent, greaterThan(0));
        expect(position(prefix).pixels, 0);
      }
      await pumpMetadata(overflowing: false);
      for (final prefix in ['voice_actor', 'tag']) {
        expect(position(prefix).maxScrollExtent, 0);
        expect(position(prefix).pixels, 0);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    },
    variant: kBothPlatforms,
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'metadata builds visible capsules and keeps all items reachable at scale $scale',
      (tester) async {
        final copied = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  size: tester.view.physicalSize / tester.view.devicePixelRatio,
                  textScaler: TextScaler.linear(scale),
                  disableAnimations: true,
                ),
                child: SizedBox(
                  width: 320,
                  child: WorkDetailMetadata(
                    voiceActors: List.generate(60, (i) => 'Voice actor $i'),
                    tags: List.generate(60, (i) => 'Long work tag $i'),
                    onCopy: copied.add,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('Voice actor 0'), findsOneWidget);
        expect(find.text('#Long work tag 0'), findsOneWidget);
        expect(find.text('Voice actor 59'), findsNothing);
        expect(find.text('#Long work tag 59'), findsNothing);
        expect(find.byType(InkWell).evaluate().length, lessThan(30));
        for (final prefix in ['voice_actor', 'tag']) {
          final fade = find.byKey(ValueKey('work_detail_${prefix}_edge_fade'));
          expect(tester.widget(fade), isA<HorizontalEdgeFadeScroll>());
          expect(
            find.descendant(
              of: fade,
              matching: find.byWidgetPredicate(
                (widget) => widget is ShaderMask,
              ),
            ),
            findsOneWidget,
          );
          final list = find.byKey(ValueKey('work_detail_${prefix}_scroller'));
          final scrollable = find.descendant(
            of: list,
            matching: find.byType(Scrollable),
          );
          final state = tester.state<ScrollableState>(scrollable);
          if (defaultTargetPlatform == TargetPlatform.windows) {
            await tester.sendEventToBinding(
              PointerScrollEvent(
                position: tester.getCenter(list),
                scrollDelta: const Offset(0, 100),
              ),
            );
            await tester.pump();
            expect(state.position.pixels, greaterThan(0));
          }
          final last = find.text(
            prefix == 'tag' ? '#Long work tag 59' : 'Voice actor 59',
          );
          await tester.scrollUntilVisible(
            last,
            600,
            scrollable: scrollable,
            maxScrolls: 200,
          );
          await tester.ensureVisible(last);
          await tester.pumpAndSettle();
          // A long label can be wider than the viewport at large text scales.
          final position = tester
              .getRect(last)
              .intersect(tester.getRect(list))
              .center;
          if (defaultTargetPlatform == TargetPlatform.windows) {
            await tester.tapAt(
              position,
              buttons: kSecondaryMouseButton,
              kind: PointerDeviceKind.mouse,
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text('Copy').hitTestable());
          } else {
            await tester.tapAt(position);
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        expect(copied, ['Voice actor 59', 'Long work tag 59']);
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'Metadata copies on tap and opens the platform action menu',
    (tester) async {
      final copied = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkDetailMetadata(
              voiceActors: const ['Voice'],
              tags: const ['#Tag'],
              onCopy: copied.add,
            ),
          ),
        ),
      );
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      final label = find.byType(VoiceActorLabel);
      expect(tester.widget<VoiceActorLabel>(label).name, 'Voice');
      final avatar = find.descendant(of: label, matching: find.byType(ClipOval));
      expect(tester.getSize(avatar), const Size.square(18));
      expect(
        tester.getRect(find.text('Voice')).left - tester.getRect(avatar).right,
        closeTo(VoiceActorLabel.gap, 0.01),
      );
      expect(find.byIcon(Icons.person_rounded), findsNothing);
      await tester.tap(avatar);
      expect(copied, isWindows ? isEmpty : ['Voice']);
      await tester.tap(find.text('#Tag'));
      expect(copied, isWindows ? isEmpty : ['Voice', 'Tag']);
      expect(
        tester
                .getRect(find.byKey(const ValueKey('work_detail_voice_actor_Voice')))
                .left -
            tester.getRect(find.byIcon(Icons.record_voice_over_rounded)).right,
        closeTo(8, 0.01),
      );
      expect(
        tester
                .getRect(find.byKey(const ValueKey('work_detail_tag_#Tag')))
                .left -
            tester.getRect(find.byIcon(Icons.local_offer_rounded)).right,
        closeTo(8, 0.01),
      );
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('work_detail_tag_#Tag')),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.button == !isWindows &&
                widget.properties.label == '#Tag',
          ),
        ),
        findsOneWidget,
      );

      if (isWindows) {
        await tester.tap(
          find.text('#Tag'),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
      } else {
        await tester.longPress(find.text('#Tag'));
      }
      await tester.pumpAndSettle();

      expect(copied, isWindows ? isEmpty : ['Voice', 'Tag']);
      expect(find.text('Search online'), findsOneWidget);
      expect(find.text('Search locally'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copied, isWindows ? ['Tag'] : ['Voice', 'Tag', 'Tag']);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Tag, voice actor, and circle context menus toggle interest/disinterest with undo prompts',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final controller = LoadedEmptyAsmrLibraryController(
        createTestAsmrServices(
          preferencesStore: _InMemoryAsmrPreferencesStore(),
        ),
      );
      addTearDown(controller.dispose);
      await controller.ensureTagInterests(localTracks: const []);

      Future<void> openMenuOn(Finder target) async {
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            target,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(target);
        }
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
      }

      Future<void> tapAndSettleShort(Finder target) async {
        await tester.tap(target);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ElementActionMenu(
                      value: '耳舐め',
                      kind: LibraryLikeElementKind.tag,
                      onCopy: () {},
                      child: const Text('#耳舐め'),
                    ),
                    const ElementActionMenu.workCard(
                      '声优A',
                      Text('声优A'),
                      kind: LibraryLikeElementKind.voiceActor,
                    ),
                    ElementActionMenu(
                      value: '社团B',
                      kind: LibraryLikeElementKind.circle,
                      onCopy: () {},
                      child: const Text('社团B'),
                    ),
                    const ElementActionMenu.workCard(
                      'RJ123456',
                      Text('RJ123456'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // Non-interest elements (e.g. RJ code) do not show interest/disinterest actions.
      await openMenuOn(find.text('RJ123456'));
      expect(find.text('添加感兴趣'), findsNothing);
      expect(find.text('添加不感兴趣'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Tag: add interest -> undo restores to neither -> add interest again ->
      // add disinterest (switches from interested to excluded) -> undo restores interested!
      await openMenuOn(find.text('#耳舐め'));
      expect(find.text('添加感兴趣'), findsOneWidget);
      expect(find.text('添加不感兴趣'), findsOneWidget);
      await tapAndSettleShort(find.text('添加感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '耳舐め'),
        (interested: true, excluded: false, autoSelected: false),
      );
      expect(find.text('已添加感兴趣：耳舐め'), findsOneWidget);
      await tapAndSettleShort(find.textContaining('撤销'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '耳舐め'),
        (interested: false, excluded: false, autoSelected: false),
      );

      await openMenuOn(find.text('#耳舐め'));
      await tapAndSettleShort(find.text('添加感兴趣'));
      await openMenuOn(find.text('#耳舐め'));
      expect(find.text('取消感兴趣'), findsOneWidget);
      expect(find.text('添加不感兴趣'), findsOneWidget);
      await tapAndSettleShort(find.text('添加不感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '耳舐め'),
        (interested: false, excluded: true, autoSelected: false),
      );
      expect(find.text('已添加不感兴趣：耳舐め'), findsOneWidget);
      await tapAndSettleShort(find.textContaining('撤销'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '耳舐め'),
        (interested: true, excluded: false, autoSelected: false),
      );

      // Tag: remove interest -> undo restores interested.
      await openMenuOn(find.text('#耳舐め'));
      await tapAndSettleShort(find.text('取消感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '耳舐め'),
        (interested: false, excluded: false, autoSelected: false),
      );
      expect(find.text('已取消感兴趣：耳舐め'), findsOneWidget);
      await tapAndSettleShort(find.textContaining('撤销'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '耳舐め'),
        (interested: true, excluded: false, autoSelected: false),
      );

      // Voice actor (workCard): add disinterest -> remove disinterest -> undo restores excluded.
      await openMenuOn(find.text('声优A'));
      await tapAndSettleShort(find.text('添加不感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.voiceActor, '声优A'),
        (interested: false, excluded: true, autoSelected: false),
      );
      await openMenuOn(find.text('声优A'));
      expect(find.text('添加感兴趣'), findsOneWidget);
      expect(find.text('取消不感兴趣'), findsOneWidget);
      await tapAndSettleShort(find.text('取消不感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.voiceActor, '声优A'),
        (interested: false, excluded: false, autoSelected: false),
      );
      expect(find.text('已取消不感兴趣：声优A'), findsOneWidget);
      await tapAndSettleShort(find.textContaining('撤销'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.voiceActor, '声优A'),
        (interested: false, excluded: true, autoSelected: false),
      );

      // Circle: add interest works too.
      await openMenuOn(find.text('社团B'));
      await tapAndSettleShort(find.text('添加感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.circle, '社团B'),
        (interested: true, excluded: false, autoSelected: false),
      );
      expect(find.text('已添加感兴趣：社团B'), findsOneWidget);

      // Drain undo countdown timer before test teardown.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Auto-selected top 20 interests cannot be added or canceled via context menu or controller',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final controller = LoadedEmptyAsmrLibraryController(
        createTestAsmrServices(
          preferencesStore: _InMemoryAsmrPreferencesStore(),
        ),
      );
      addTearDown(controller.dispose);
      await controller.ensureTagInterests(localTracks: const []);
      // Mark 自动标签02 manually first, then record listening for 21 tags so
      // 自动标签01..自动标签20 become the auto-selected top 20 and 自动标签21 is #21.
      await controller.setInterestPreferenceByName(
        AsmrInterestKind.tag,
        '自动标签02',
        interested: true,
        excluded: false,
      );
      await controller.recordTagListeningBatch(
        batchId: 'test:1',
        contributions: [
          for (var i = 1; i <= 21; i++)
            (
              tags: ['自动标签${i.toString().padLeft(2, '0')}'],
              duration: Duration(minutes: 22 - i),
            ),
        ],
      );

      // Controller guards prevent adding or canceling interest on auto-selected top 20.
      await controller.setInterestPreferenceByName(
        AsmrInterestKind.tag,
        '自动标签01',
        interested: true,
        excluded: false,
      );
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '自动标签01'),
        (interested: false, excluded: false, autoSelected: true),
      );
      await controller.setInterestPreferenceByName(
        AsmrInterestKind.tag,
        '自动标签02',
        interested: false,
        excluded: false,
      );
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '自动标签02'),
        (interested: true, excluded: false, autoSelected: true),
      );

      Future<void> openMenuOn(Finder target) async {
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await tester.tap(
            target,
            buttons: kSecondaryMouseButton,
            kind: PointerDeviceKind.mouse,
          );
        } else {
          await tester.longPress(target);
        }
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
      }

      Future<void> tapAndSettleShort(Finder target) async {
        await tester.tap(target);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            asmrLibraryControllerProvider.overrideWithValue(controller),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ElementActionMenu(
                      value: '自动标签01',
                      kind: LibraryLikeElementKind.tag,
                      onCopy: () {},
                      child: const Text('#自动标签01'),
                    ),
                    ElementActionMenu(
                      value: '自动标签02',
                      kind: LibraryLikeElementKind.tag,
                      onCopy: () {},
                      child: const Text('#自动标签02'),
                    ),
                    const ElementActionMenu.workCard(
                      '自动标签21',
                      Text('#自动标签21'),
                      kind: LibraryLikeElementKind.tag,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // Rank #1 (auto-selected): cannot add or cancel interest, can still exclude.
      await openMenuOn(find.text('#自动标签01'));
      expect(find.text('添加感兴趣'), findsNothing);
      expect(find.text('取消感兴趣'), findsNothing);
      expect(find.text('添加不感兴趣'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Rank #2 (auto-selected + legacy manual flag): still cannot add or cancel interest.
      await openMenuOn(find.text('#自动标签02'));
      expect(find.text('添加感兴趣'), findsNothing);
      expect(find.text('取消感兴趣'), findsNothing);
      expect(find.text('添加不感兴趣'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Rank #21 (outside top 20): can add interest normally.
      await openMenuOn(find.text('#自动标签21'));
      expect(find.text('添加感兴趣'), findsOneWidget);
      expect(find.text('添加不感兴趣'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Excluding #1 promotes #21 into the auto-selected top 20; #1 can only un-exclude.
      await openMenuOn(find.text('#自动标签01'));
      await tapAndSettleShort(find.text('添加不感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '自动标签01'),
        (interested: false, excluded: true, autoSelected: true),
      );
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '自动标签21'),
        (interested: false, excluded: false, autoSelected: true),
      );

      await openMenuOn(find.text('#自动标签21'));
      expect(find.text('添加感兴趣'), findsNothing);
      expect(find.text('取消感兴趣'), findsNothing);
      expect(find.text('添加不感兴趣'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      await openMenuOn(find.text('#自动标签01'));
      expect(find.text('添加感兴趣'), findsNothing);
      expect(find.text('取消不感兴趣'), findsOneWidget);
      await tapAndSettleShort(find.text('取消不感兴趣'));
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '自动标签01'),
        (interested: false, excluded: false, autoSelected: true),
      );
      expect(
        controller.interestStatusForName(AsmrInterestKind.tag, '自动标签21'),
        (interested: false, excluded: false, autoSelected: false),
      );

      // Drain undo countdown timer before test teardown.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'LibraryLikeMetadataWorkCardContent passes element kinds for list and grid cards',
    (tester) async {
      for (final mode in [
        WorkLibraryDisplayMode.list,
        WorkLibraryDisplayMode.grid,
      ]) {
        final built = <(String, LibraryLikeElementKind)>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: mode == WorkLibraryDisplayMode.grid ? 260 : 520,
                child: LibraryLikeMetadataWorkCardContent(
                  title: 'Work Title',
                  metadata: LibraryLikeInfoMetadata(
                    workCode: 'RJ000001',
                    circleName: 'CircleOne',
                    voiceActors: const ['ActorOne'],
                    tags: const ['TagOne'],
                    releaseDate: DateTime(2026, 1, 2),
                  ),
                  voiceActorLabel: 'CV',
                  circleLabel: 'Circle',
                  tagsLabel: 'Tags',
                  releaseDateLabel: 'Date',
                  ratingLabel: 'Rating',
                  displayMode: mode,
                  gridContentWidth: mode == WorkLibraryDisplayMode.grid
                      ? 260
                      : null,
                  coverBuilder: (_) => const SizedBox(width: 80, height: 80),
                  elementBuilder:
                      (
                        value,
                        child, {
                        LibraryLikeElementKind kind =
                            LibraryLikeElementKind.other,
                      }) {
                        built.add((value, kind));
                        return child;
                      },
                ),
              ),
            ),
          ),
        );
        expect(
          built,
          containsAll([
            ('CircleOne', LibraryLikeElementKind.circle),
            ('ActorOne', LibraryLikeElementKind.voiceActor),
            ('TagOne', LibraryLikeElementKind.tag),
            ('RJ000001', LibraryLikeElementKind.other),
          ]),
        );
      }
    },
  );
}
