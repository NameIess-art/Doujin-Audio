import 'package:doujin_audio/app/presentation/main_destination.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/widgets/playlist_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('PlaylistIcon inherits IconTheme size and color', (tester) async {
    const customColor = Color(0xFF4F46E5);
    await tester.pumpWidget(
      const MaterialApp(
        home: IconTheme(
          data: IconThemeData(size: 30, color: customColor),
          child: Center(child: PlaylistIcon(filled: false)),
        ),
      ),
    );

    final box = tester.widget<SizedBox>(
      find.descendant(
        of: find.byType(PlaylistIcon),
        matching: find.byType(SizedBox),
      ),
    );
    expect(box.width, 30);
    expect(box.height, 30);

    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(PlaylistIcon),
        matching: find.byType(CustomPaint),
      ),
    );
    final painter = paint.painter! as PlaylistIconPainter;
    expect(painter.filled, isFalse);
    expect(painter.color, customColor);
  });

  test('PlaylistIconPainter repaints only when relevant inputs change', () {
    const base = PlaylistIconPainter(filled: false, color: Colors.black);
    const same = PlaylistIconPainter(filled: false, color: Colors.black);
    const filledChanged = PlaylistIconPainter(filled: true, color: Colors.black);
    const colorChanged = PlaylistIconPainter(filled: false, color: Colors.white);
    const addBase = PlaylistIconPainter(
      filled: false,
      color: Colors.black,
      variant: PlaylistIconVariant.add,
    );
    const addFilledFlag = PlaylistIconPainter(
      filled: true,
      color: Colors.black,
      variant: PlaylistIconVariant.add,
    );

    expect(base.shouldRepaint(same), isFalse);
    expect(base.shouldRepaint(filledChanged), isTrue);
    expect(base.shouldRepaint(colorChanged), isTrue);
    expect(base.shouldRepaint(addBase), isTrue);
    expect(addBase.shouldRepaint(addFilledFlag), isFalse);
  });

  testWidgets('PlaylistIcon.add uses frameless plus-and-bars glyph and inherits IconTheme', (
    tester,
  ) async {
    const customColor = Color(0xFF059669);
    await tester.pumpWidget(
      const MaterialApp(
        home: IconTheme(
          data: IconThemeData(size: 20, color: customColor),
          child: Center(child: PlaylistIcon.add()),
        ),
      ),
    );

    final box = tester.widget<SizedBox>(
      find.descendant(
        of: find.byType(PlaylistIcon),
        matching: find.byType(SizedBox),
      ),
    );
    expect(box.width, 20);
    expect(box.height, 20);

    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(PlaylistIcon),
        matching: find.byType(CustomPaint),
      ),
    );
    final painter = paint.painter! as PlaylistIconPainter;
    expect(painter.variant, PlaylistIconVariant.add);
    expect(painter.filled, isFalse);
    expect(painter.color, customColor);

    final canvas = TestRecordingCanvas();
    painter.paint(canvas, const Size(24, 24));
    final calls = canvas.invocations.map((call) => call.invocation).toList();
    expect(calls.any((c) => c.memberName == #saveLayer), isFalse);
    expect(calls.any((c) => c.memberName == #drawRRect), isFalse);
    expect(calls.any((c) => c.memberName == #drawPath), isFalse);

    final lines = calls
        .where((c) => c.memberName == #drawLine)
        .map(
          (c) => (
            c.positionalArguments[0] as Offset,
            c.positionalArguments[1] as Offset,
          ),
        )
        .toList();
    expect(lines, hasLength(5));
    // Left plus (horizontal + vertical) sits strictly to the left of the three right bars.
    final plusLines = lines.take(2).toList();
    final barLines = lines.skip(2).toList();
    expect(barLines, hasLength(3));
    final plusMaxX = plusLines
        .expand((line) => [line.$1.dx, line.$2.dx])
        .reduce((a, b) => a > b ? a : b);
    final barsMinX = barLines
        .expand((line) => [line.$1.dx, line.$2.dx])
        .reduce((a, b) => a < b ? a : b);
    expect(plusMaxX, lessThan(barsMinX));
    // All three bars are horizontal and stacked vertically.
    for (final bar in barLines) {
      expect(bar.$1.dy, bar.$2.dy);
      expect(bar.$2.dx, greaterThan(bar.$1.dx));
    }
    expect(barLines[0].$1.dy, lessThan(barLines[1].$1.dy));
    expect(barLines[1].$1.dy, lessThan(barLines[2].$1.dy));
  });

  testWidgets('PlaylistIcon paints hollow outline vs solid filled layer', (
    tester,
  ) async {
    Future<List<Invocation>> paintInvocations(bool filled) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: PlaylistIcon(filled: filled, size: 24, color: Colors.black),
          ),
        ),
      );
      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(PlaylistIcon),
          matching: find.byType(CustomPaint),
        ),
      );
      final canvas = TestRecordingCanvas();
      paint.painter!.paint(canvas, const Size(24, 24));
      return canvas.invocations.map((call) => call.invocation).toList();
    }

    final hollowCalls = await paintInvocations(false);
    final solidCalls = await paintInvocations(true);

    expect(hollowCalls.any((c) => c.memberName == #saveLayer), isFalse);
    expect(solidCalls.any((c) => c.memberName == #saveLayer), isFalse);
    expect(solidCalls.any((c) => c.memberName == #drawPath), isTrue);
  });

  test('opticalIconSize normalizes navigation icon glyphs uniformly', () {
    expect(
      AppDesignTokens.opticalIconSize(Icons.cloud_outlined, 28),
      closeTo(28 * 0.92, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.cloud_rounded, 22),
      closeTo(22 * 0.92, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.library_music_outlined, 28),
      closeTo(28 * 0.96, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.library_music_rounded, 18),
      closeTo(18 * 0.96, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.person_outline_rounded, 28),
      closeTo(28 * 1.18, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.person_rounded, 13),
      closeTo(13 * 1.18, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.settings_outlined, 28),
      closeTo(28 * 0.98, 0.001),
    );
    expect(
      AppDesignTokens.opticalIconSize(Icons.settings_rounded, 22),
      closeTo(22 * 0.98, 0.001),
    );
    expect(AppDesignTokens.opticalIconSize(Icons.tune_rounded, 24), 24);

    final destinations = resolveMainDestinations(
      showLocalLibrary: true,
      showAsmrOne: true,
    );
    for (final destination in destinations) {
      final widget = destination.buildIcon(selected: true, size: 28);
      if (destination.type == MainDestinationType.playlist) {
        expect(widget, isA<PlaylistIcon>());
        expect((widget as PlaylistIcon).size, 28);
      } else {
        final icon = widget as Icon;
        expect(
          icon.size,
          closeTo(AppDesignTokens.opticalIconSize(icon.icon, 28), 0.001),
        );
      }
    }
  });
}
