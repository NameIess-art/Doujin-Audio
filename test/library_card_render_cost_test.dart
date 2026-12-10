import 'dart:ui' show Tristate;

import 'support/test_helpers.dart';
import 'package:doujin_audio/app/presentation/element_action_menu.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/library_like_cards.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _lines = [
  LibraryLikeInfoLineData('Voice', 'Actor', icon: Icons.record_voice_over),
  LibraryLikeInfoLineData('Circle', 'Studio', icon: Icons.storefront),
  LibraryLikeInfoLineData('Tags', 'ASMR', icon: Icons.label),
  LibraryLikeInfoLineData(
    'Date',
    '2026-10-29',
    icon: Icons.event,
    isSecondary: true,
  ),
  LibraryLikeInfoLineData('Rating', '4.5', icon: Icons.star, isSecondary: true),
];

({int elements, int renderObjects, int states}) _countTree(Element root) {
  var elements = 0;
  var renderObjects = 0;
  var states = 0;
  void visit(Element element) {
    elements++;
    if (element is RenderObjectElement) renderObjects++;
    if (element is StatefulElement) states++;
    element.visitChildren(visit);
  }

  visit(root);
  return (elements: elements, renderObjects: renderObjects, states: states);
}

void main() {
  double scaleOf(WidgetTester tester, IconData icon) {
    final transforms = find.ancestor(
      of: find.byIcon(icon),
      matching: find.byType(Transform),
    );
    return tester
        .widgetList<Transform>(transforms)
        .where((widget) => !widget.transformHitTests)
        .fold<double>(1.0, (scale, t) => scale * t.transform.entry(0, 0));
  }

  testWidgets(
    'Windows card actions paint a bounded highlight without Material ink',
    (tester) async {
      final hoverColor = ValueNotifier(Colors.black26);
      addTearDown(hoverColor.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder(
          valueListenable: hoverColor,
          builder: (context, color, child) => MaterialApp(
            theme: ThemeData(hoverColor: color),
            home: child,
          ),
          child: Material(
            child: Center(
              child: LibraryLikeCardActions(
                addLabel: 'Add',
                playLabel: 'Play',
                onAdd: () {},
                onPlay: () {},
              ),
            ),
          ),
        ),
      );
      final add = find.byTooltip('Add');
      final play = find.byTooltip('Play');
      final dynamic material = Material.of(tester.element(add));
      Iterable<InteractiveInkFeature> visibleInk() =>
          (material.debugInkFeatures as List<InkFeature>? ?? [])
              .whereType<InteractiveInkFeature>()
              .where((feature) => feature.color.a > 0);
      Color? iconColor(IconData icon) =>
          tester.widget<Icon>(find.byIcon(icon)).color;

      final cs = Theme.of(
        tester.element(find.byType(LibraryLikeCardActions)),
      ).colorScheme;

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      for (final (action, activeIcon, otherIcon) in [
        (add, Icons.add_circle_rounded, Icons.play_arrow_rounded),
        (play, Icons.play_arrow_rounded, Icons.add_circle_rounded),
      ]) {
        await mouse.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        final center = tester.getCenter(action);
        final otherAction = find.ancestor(
          of: find.byIcon(otherIcon),
          matching: find.bySubtype<InkResponse>(),
        );
        final retainedOtherAction = tester.widget<InkResponse>(otherAction);
        final hitRegion = find.ancestor(
          of: find.byIcon(activeIcon),
          matching: find.bySubtype<InkResponse>(),
        );
        final size = tester.getSize(hitRegion);
        final fillShape = RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(size.shortestSide / 2),
        );
        await mouse.moveTo(center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 15));
        expect(
          tester.widget<InkResponse>(otherAction),
          same(retainedOtherAction),
        );
        for (var frame = 0; frame < 10; frame++) {
          await tester.pump(const Duration(milliseconds: 15));
          expect(scaleOf(tester, activeIcon), 1.0);
          if (frame == 2) {
            hoverColor.value = hoverColor.value == Colors.black26
                ? Colors.black12
                : Colors.black26;
            await tester.pump();
            expect(scaleOf(tester, activeIcon), 1.0);
          }
        }
        expect(scaleOf(tester, activeIcon), 1.0);
        expect(scaleOf(tester, otherIcon), 1.0);
        expect(iconColor(activeIcon), cs.primary);
        expect(iconColor(otherIcon), cs.onSurfaceVariant);
        expect(
          hitRegion,
          paints..rrect(rrect: fillShape, color: appHoverTint(cs)),
        );
        expect(visibleInk(), isEmpty);
        await mouse.down(center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        expect(
          hitRegion,
          paints..rrect(rrect: fillShape, color: appPressedTint(cs)),
        );
        expect(scaleOf(tester, activeIcon), 1.0);
        expect(scaleOf(tester, otherIcon), 1.0);
        expect(visibleInk(), isEmpty);
        await mouse.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(scaleOf(tester, activeIcon), 1.0);
      }
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 15));
        expect(scaleOf(tester, Icons.play_arrow_rounded), 1.0);
      }
      expect(scaleOf(tester, Icons.add_circle_rounded), 1.0);
      expect(scaleOf(tester, Icons.play_arrow_rounded), 1.0);
      expect(iconColor(Icons.add_circle_rounded), cs.onSurfaceVariant);
      expect(iconColor(Icons.play_arrow_rounded), cs.onSurfaceVariant);
      expect(visibleInk(), isEmpty);
      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'large font cards retain their row height on $platform',
      (tester) async {
        final cards = [
          const LibraryLikeSingleAudioCardContent(
            title: 'Title',
            lines: _lines,
          ),
          LibraryLikeWorkCardContent(
            title: 'Title',
            lines: _lines,
            coverBuilder: (width) => SizedBox(width: width, height: 90),
          ),
        ];
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Material(
                child: SizedBox(width: 420, child: ListView(children: cards)),
              ),
            ),
          ),
        );
        for (final card in cards) {
          expect(tester.getSize(find.byWidget(card)).height, 90);
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
    for (final uncovered in [false, true]) {
      testWidgets(
        'card render cost ${uncovered ? 'uncovered' : 'covered'} on $platform',
        (tester) async {
          final actions = LibraryLikeCardActions(
            addLabel: 'Add',
            playLabel: 'Play',
            onAdd: () {},
            onPlay: () {},
          );
          final content = uncovered
              ? LibraryLikeSingleAudioCardContent(
                  title: 'A work title',
                  lines: _lines,
                  trailingActions: actions,
                )
              : LibraryLikeWorkCardContent(
                  title: 'A work title',
                  lines: _lines,
                  trailingActions: actions,
                  coverBuilder: (width) => SizedBox(width: width, height: 90),
                );
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: Material(
                child: Center(child: SizedBox(width: 420, child: content)),
              ),
            ),
          );
          final root = find.byWidget(content).evaluate().single;
          final cost = _countTree(root);
          // The previous row mounted 256-258 elements, 144-146 render objects
          // and 42 states, before adding actual artwork or a swipe shell.
          expect(cost.elements, lessThanOrEqualTo(215));
          expect(cost.renderObjects, lessThanOrEqualTo(130));
          expect(cost.states, lessThanOrEqualTo(32));
          expect(
            find.descendant(
              of: find.byType(LibraryLikeCardActions),
              matching: find.byType(Material),
            ),
            findsNothing,
          );
          expect(tester.getSize(find.byWidget(content)).height, 90);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant({platform}),
      );
    }

    testWidgets(
      'compact card actions keep pointer keyboard and disabled semantics on $platform',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          var additions = 0;
          var plays = 0;
          Widget page({required bool enabled}) => MaterialApp(
            home: Material(
              child: Center(
                child: LibraryLikeCardActions(
                  addLabel: 'Add',
                  playLabel: 'Play',
                  onAdd: enabled ? () => additions++ : null,
                  onPlay: enabled ? () => plays++ : null,
                ),
              ),
            ),
          );
          await tester.pumpWidget(page(enabled: true));
          await tester.tap(find.byTooltip('Add'));
          await tester.tap(find.byTooltip('Play'));
          expect(additions, 1);
          expect(plays, 1);
          final addContext = tester.element(
            find.byIcon(Icons.add_circle_rounded),
          );
          Focus.of(addContext).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(additions, 2);
          await tester.pumpWidget(page(enabled: false));
          for (final label in ['Add', 'Play']) {
            final node = tester.getSemantics(find.bySemanticsLabel(label));
            final flags = node.getSemanticsData().flagsCollection;
            expect(flags.isButton, isTrue);
            expect(flags.isEnabled, Tristate.isFalse);
            await tester.tap(find.byTooltip(label));
          }
          await tester.pump();
          expect(additions, 2);
          expect(plays, 1);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'work card with ElementActionMenu and 12 tags stays lightweight on $platform',
      (tester) async {
        final lines = buildLibraryLikeInfoLines(
          metadata: LibraryLikeInfoMetadata(
            voiceActors: const ['Voice Actor A', 'Voice Actor B'],
            circleName: 'Studio Circle',
            workCode: 'RJ01001234',
            tags: const [
              'ASMR',
              'Ear Cleaning',
              'Binaural',
              'Whispering',
              'Healing',
              'Sleep Aid',
              'Gentle',
              'Roleplay',
              'Sweet',
              'Ear Licking',
              'Headpat',
              'Japanese',
            ],
            releaseDate: DateTime(2026, 5),
            rating: 4.8,
            userRating: 5,
            hasReviewNote: true,
          ),
          voiceActorLabel: 'Voice',
          circleLabel: 'Circle',
          tagsLabel: 'Tags',
          releaseDateLabel: 'Release',
          ratingLabel: 'Rating',
          userRatingLabel: 'My rating',
          reviewNoteLabel: 'Review note',
        );
        final content = LibraryLikeWorkCardContent(
          title: 'A realistic work title',
          lines: lines,
          elementBuilder: ElementActionMenu.workCard,
          trailingActions: LibraryLikeCardActions(
            addLabel: 'Add',
            playLabel: 'Play',
            onAdd: () {},
            onPlay: () {},
          ),
          coverBuilder: (width) => SizedBox(width: width, height: 90),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: Material(
              child: Center(child: SizedBox(width: 420, child: content)),
            ),
          ),
        );
        final root = find.byWidget(content).evaluate().single;
        final cost = _countTree(root);
        // Before optimizing ElementActionMenu.workCard, inline element sequences,
        // and lazy card tooltips, this subtree mounted >520 elements, >280
        // render objects, and >90 states.
        expect(cost.elements, lessThanOrEqualTo(260));
        // One Align keeps the single studio element's action bounds on its text.
        expect(cost.renderObjects, lessThanOrEqualTo(146));
        expect(cost.states, lessThanOrEqualTo(28));
        expect(find.byType(OverlayPortal), findsNothing);
        expect(find.byTooltip('Voice'), findsOneWidget);
        expect(find.byTooltip('Add'), findsOneWidget);

        if (platform == TargetPlatform.windows) {
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(tester.getCenter(find.byTooltip('Voice')));
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.text('Voice'), findsOneWidget);
          await mouse.moveTo(Offset.zero);
          await tester.pump();
          expect(find.text('Voice'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }
}
