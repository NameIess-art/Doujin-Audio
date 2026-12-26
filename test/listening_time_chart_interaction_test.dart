import 'support/test_helpers.dart';
import 'dart:collection';

import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/presentation/listening_time_chart.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/drag_only_scrollbar.dart';
import 'package:doujin_audio/features/player/domain/listening_activity.dart';
import 'package:doujin_audio/features/settings/application/settings_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppLanguageProvider i18n;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final earlier = DateTime(today.year, today.month, today.day - 120);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'app_language': 'en'});
    await AppPreferences.init();
    i18n = AppLanguageProvider();
    await i18n.initialized;
  });
  tearDown(() => i18n.dispose());

  Future<void> pumpChart(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.android,
    bool reducedMotion = false,
    bool settle = true,
    double textScale = 1,
    List<ListeningDay> days = const [],
    ListeningChartStyle style = ListeningChartStyle.bar,
    Brightness brightness = Brightness.light,
    double width = 320,
    ThemeData? theme,
  }) async {
    var selectedStyle = style;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? ThemeData(platform: platform, brightness: brightness),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: MediaQuery(
                data: MediaQueryData(
                  disableAnimations: reducedMotion,
                  textScaler: TextScaler.linear(textScale),
                ),
                child: StatefulBuilder(
                  builder: (context, update) => ListeningTimeChart(
                    days: days,
                    i18n: i18n,
                    style: selectedStyle,
                    onStyleChanged: (value) =>
                        update(() => selectedStyle = value),
                    builder: (styles, chart) => Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(i18n.tr('my_listening_time'))),
                            styles,
                          ],
                        ),
                        chart,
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
    if (settle) await tester.pumpAndSettle();
  }

  final selector = find.byKey(const ValueKey('listening-date-selector'));
  for (final textScale in [1.0, 1.6]) {
    testWidgets('compact chart summary and spacing at text scale $textScale', (
      tester,
    ) async {
      await pumpChart(tester, textScale: textScale);
      final dateHeight = tester.getSize(selector).height;
      expect(dateHeight, greaterThanOrEqualTo(kMinInteractiveDimension));
      if (textScale == 1.0) {
        final paintedSurface = find.descendant(
          of: selector,
          matching: find.byType(Material),
        );
        expect(tester.getSize(paintedSurface).height, closeTo(32, 0.5));
      }
      final durationBounds = tester.getRect(
        find.byKey(const ValueKey('listening-duration')),
      );
      expect(
        tester.getCenter(selector).dy,
        closeTo(durationBounds.center.dy, 0.1),
      );
      expect(tester.getTopLeft(selector).dx, greaterThan(durationBounds.left));
      final bars = tester.getRect(
        find.byKey(const ValueKey('listening-chart-bars')),
      );
      final intervals = tester.getRect(
        find.byKey(const ValueKey('listening-chart-intervals')),
      );
      expect(intervals.top - bars.bottom, closeTo(2, 0.1));
      final chips = find.byType(ChoiceChip);
      final chipCenters = [
        for (var i = 0; i < chips.evaluate().length; i++)
          tester.getCenter(chips.at(i)).dy,
      ];
      expect(chipCenters.toSet().length, 1);
      final scroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('listening-chart-intervals')),
          )
          .controller!;
      if (textScale > 1) {
        expect(scroll.position.maxScrollExtent, greaterThan(0));
        await tester.drag(
          find.byKey(const ValueKey('listening-chart-intervals')),
          const Offset(-250, 0),
        );
        await tester.pumpAndSettle();
        expect(scroll.offset, greaterThan(0));
      }
      expect(tester.takeException(), isNull);
    });
  }
  ScrollController controller(WidgetTester tester) =>
      tester.widget<ListView>(find.byType(ListView)).controller!;

  Future<void> chooseDate(WidgetTester tester, DateTime date) async {
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(find.byType(CalendarDatePicker), findsOneWidget);
    final localizations = MaterialLocalizations.of(
      tester.element(find.byType(DatePickerDialog)),
    );
    await tester.tap(find.byTooltip(localizations.inputDateModeButtonLabel));
    await tester.pumpAndSettle();
    expect(find.byType(InputDatePickerFormField), findsOneWidget);
    await tester.enterText(
      find.byType(TextFormField),
      localizations.formatCompactDate(date),
    );
    await tester.tap(find.text(localizations.okButtonLabel));
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsNothing);
  }

  final heatmapSwitch = find.byKey(const ValueKey('listening-style-heatmap'));
  final barSwitch = find.byKey(const ValueKey('listening-style-bar'));

  for (final (brightness, accent) in [
    (Brightness.dark, const Color(0xFFFF9DB5)),
    (Brightness.light, const Color(0xFF782348)),
  ]) {
    testWidgets(
      'hover, press and selection share a contrasting bar color on $brightness',
      (tester) async {
        final yesterday = DateTime(today.year, today.month, today.day - 1);
        await pumpChart(
          tester,
          theme: ThemeData(
            platform: defaultTargetPlatform,
            colorScheme: ColorScheme.fromSeed(
              seedColor: accent,
              brightness: brightness,
            ).copyWith(primary: accent, primaryContainer: accent),
            tooltipTheme: const TooltipThemeData(
              waitDuration: Duration(milliseconds: 600),
            ),
          ),
          days: [
            ListeningDay(date: yesterday, duration: const Duration(hours: 1)),
            ListeningDay(date: today, duration: const Duration(hours: 2)),
          ],
        );
        final period = find.byKey(ValueKey(yesterday));
        final ink = tester.widget<InkWell>(period);
        expect(ink.hoverColor, Colors.transparent);
        expect(ink.highlightColor, Colors.transparent);
        expect(ink.splashFactory, NoSplash.splashFactory);
        final fill = find.descendant(
          of: period,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.position == DecorationPosition.background,
          ),
        );
        final bar = tester.getRect(fill);
        Color barColor() {
          expect(tester.getRect(fill), bar);
          return (tester.widget<DecoratedBox>(fill).decoration as BoxDecoration)
              .color!;
        }

        final idle = barColor();
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: bar.center);
        await tester.pump();
        final hovered = barColor();
        expect(appColorContrastRatio(hovered, idle), greaterThanOrEqualTo(2.5));
        final activeHsl = HSLColor.fromColor(hovered);
        expect(activeHsl.saturation, lessThanOrEqualTo(0.4));
        expect(activeHsl.hue, closeTo(HSLColor.fromColor(idle).hue, 2));
        await mouse.down(bar.center);
        await tester.pump();
        expect(barColor(), hovered);
        await mouse.up();
        await tester.pumpAndSettle();
        final semantics = find.ancestor(
          of: period,
          matching: find.byType(Semantics),
        );
        expect(
          tester.widget<Semantics>(semantics.first).properties.selected,
          isTrue,
        );
        await mouse.moveTo(
          tester.getRect(period).bottomCenter - const Offset(0, 4),
        );
        await tester.pump();
        final selected = barColor();
        expect(selected, hovered);
        await mouse.removePointer();
        final touch = await tester.startGesture(bar.center);
        await tester.pump();
        expect(barColor(), selected);
        await touch.up();
        await tester.pumpAndSettle();
        expect(barColor(), selected);
      },
      variant: kBothPlatforms,
    );
  }

  for (final (platform, width, dayColumns) in [
    (TargetPlatform.android, 280.0, 7),
    (TargetPlatform.windows, 720.0, 15),
  ]) {
    testWidgets(
      'bar chart fits $dayColumns days and keeps column widths on $platform',
      (tester) async {
        await pumpChart(
          tester,
          platform: platform,
          width: width,
          textScale: 1.6,
        );
        final list = find.byKey(const ValueKey('listening-chart-bar'));
        final bounds = tester.getRect(list);
        final columnWidth = bounds.width / dayColumns;
        void expectColumns(DateTime latest, DateTime oldest, int count) {
          final newestBar = tester.getRect(find.byKey(ValueKey(latest)));
          final oldestBar = tester.getRect(find.byKey(ValueKey(oldest)));
          expect(newestBar.right, closeTo(bounds.right, 0.01));
          expect(
            oldestBar.left,
            closeTo(bounds.right - columnWidth * count, 0.01),
          );
          expect(newestBar.width, closeTo(columnWidth, 0.01));
          expect(oldestBar.width, closeTo(columnWidth, 0.01));
        }

        expectColumns(
          today,
          DateTime(today.year, today.month, today.day - dayColumns + 1),
          dayColumns,
        );

        final year = today.year.toString().substring(2);
        for (final (interval, label) in [
          (ListeningInterval.week, null),
          (ListeningInterval.month, '$year/${today.month}'),
          (ListeningInterval.year, year),
        ]) {
          final chip = find.widgetWithText(
            ChoiceChip,
            i18n.tr('my_interval_${interval.name}'),
          );
          await tester.ensureVisible(chip);
          await tester.tap(chip);
          await tester.pumpAndSettle();
          final periods = aggregateListeningPeriods([], interval, now: today);
          expectColumns(
            periods.last.start,
            periods[periods.length - 7].start,
            7,
          );
          if (label != null) {
            expect(
              find
                  .descendant(of: list, matching: find.text(label))
                  .hitTestable(),
              findsOneWidget,
            );
          }
        }
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final reducedMotion in [false, true]) {
      testWidgets(
        'chart styles crossfade for 300 ms on $platform, reduced motion $reducedMotion',
        (tester) async {
          final days = _CountingDays([
            ListeningDay(date: today, duration: const Duration(minutes: 12)),
          ]);
          await pumpChart(
            tester,
            platform: platform,
            reducedMotion: reducedMotion,
            days: days,
          );
          final area = find.byKey(const ValueKey('listening-chart-bars'));
          final height = tester.getSize(area).height;
          final duration = find.text(
            listeningDurationText(i18n, const Duration(minutes: 12)),
          );
          final fades = find.descendant(
            of: area,
            matching: find.byType(FadeTransition),
          );
          days.reads = 0;
          await tester.tap(heatmapSwitch);
          await tester.pump();
          if (reducedMotion) {
            await tester.pump();
            expect(
              find.byKey(const ValueKey('listening-chart-bar')),
              findsNothing,
            );
            expect(tester.widget<FadeTransition>(fades).opacity.value, 1);
          } else {
            expect(
              find.byKey(const ValueKey('listening-chart-bar')),
              findsOneWidget,
            );
            expect(fades, findsNWidgets(2));
            await tester.pump(kAppFadeDuration ~/ 2);
            for (final fade in tester.widgetList<FadeTransition>(fades)) {
              expect(fade.opacity.value, inExclusiveRange(0.45, 0.55));
            }
            expect(tester.getSize(area).height, height);
            expect(duration, findsOneWidget);
            await tester.pump(
              kAppFadeDuration -
                  (kAppFadeDuration ~/ 2) -
                  const Duration(milliseconds: 1),
            );
            expect(fades, findsNWidgets(2));
            await tester.pump(const Duration(milliseconds: 1));
            final opacityValues =
                tester
                    .widgetList<FadeTransition>(fades)
                    .map((fade) => fade.opacity.value)
                    .toList()
                  ..sort();
            expect(opacityValues.first, closeTo(0, 0.001));
            expect(opacityValues.last, closeTo(1, 0.001));
            await tester.pump(const Duration(milliseconds: 16));
            expect(
              find.byKey(const ValueKey('listening-chart-bar')),
              findsNothing,
            );
          }
          expect(
            find.byKey(const ValueKey('listening-chart-heatmap')),
            findsOneWidget,
          );
          // Reverse twice before the outgoing chart has been removed.
          await tester.tap(barSwitch);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 75));
          await tester.tap(heatmapSwitch);
          await tester.pumpAndSettle();
          expect(find.byType(ListView), findsOneWidget);
          expect(controller(tester).positions, hasLength(1));
          expect(days.reads, 0);
          expect(tester.getSize(area).height, height);
          expect(duration, findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final style in ListeningChartStyle.values) {
    for (final reducedMotion in [false, true]) {
      testWidgets(
        '$style fades between listening intervals with reduced motion $reducedMotion',
        (tester) async {
          await pumpChart(tester, style: style, reducedMotion: reducedMotion);
          final area = find.byKey(const ValueKey('listening-chart-bars'));
          final height = tester.getSize(area).height;
          final fades = find.descendant(
            of: area,
            matching: find.byType(FadeTransition),
          );

          Future<void> select(ListeningInterval interval) async {
            final chip = find.widgetWithText(
              ChoiceChip,
              i18n.tr('my_interval_${interval.name}'),
            );
            await tester.ensureVisible(chip);
            await tester.tap(chip);
            await tester.pump();
            expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
          }

          for (final interval in [
            ...ListeningInterval.values.skip(1),
            ListeningInterval.day,
          ]) {
            await select(interval);
            if (!reducedMotion) {
              expect(fades, findsNWidgets(2));
              await tester.pump(kAppFadeDuration ~/ 2);
              for (final fade in tester.widgetList<FadeTransition>(fades)) {
                expect(fade.opacity.value, inExclusiveRange(0.45, 0.55));
              }
              await tester.pumpAndSettle();
            } else {
              await tester.pump();
            }
            expect(tester.widget<FadeTransition>(fades).opacity.value, 1);
            expect(tester.getSize(area).height, height);
          }

          await select(ListeningInterval.year);
          await select(ListeningInterval.day);
          await tester.pumpAndSettle();
          expect(find.byType(ListView), findsOneWidget);
          expect(controller(tester).positions, hasLength(1));
          expect(tester.takeException(), isNull);
        },
        variant: kBothPlatforms,
      );
    }
  }

  for (final width in [280.0, 720.0]) {
    testWidgets(
      'heatmap fills seven rows and anchors latest at bottom right at width $width',
      (tester) async {
        await pumpChart(
          tester,
          style: ListeningChartStyle.heatmap,
          width: width,
        );
        for (final interval in ListeningInterval.values) {
          await tester.ensureVisible(
            find.text(i18n.tr('my_interval_${interval.name}')),
          );
          await tester.tap(find.text(i18n.tr('my_interval_${interval.name}')));
          await tester.pumpAndSettle();
          final latest = aggregateListeningPeriods(
            const [],
            interval,
            now: today,
          ).last;
          final bounds = tester.getRect(
            find.byKey(const ValueKey('listening-chart-heatmap')),
          );
          final last = tester.getRect(find.byKey(ValueKey(latest.start)));
          expect(last.width, greaterThan(18));
          expect(last.width, closeTo(last.height, 0.001));
          expect(last.right, closeTo(bounds.right, 0.1));
          expect(last.bottom, closeTo(bounds.bottom, 0.1));
          final cells = find.descendant(
            of: find.byKey(const ValueKey('listening-chart-heatmap')),
            matching: find.byType(InkWell),
          );
          final rows =
              cells
                  .evaluate()
                  .map((e) => tester.getRect(find.byWidget(e.widget)).top)
                  .toSet()
                  .toList()
                ..sort();
          expect(rows, hasLength(7));
          expect(rows.first, greaterThan(bounds.top));
          expect(
            find.byKey(const ValueKey('listening-heatmap-legend')),
            findsOneWidget,
          );
          expect(find.text(i18n.tr('my_heatmap_less')), findsOneWidget);
          expect(find.text(i18n.tr('my_heatmap_more')), findsOneWidget);
          final starts =
              cells
                  .evaluate()
                  .map((e) => tester.getRect(find.byWidget(e.widget)).left)
                  .toSet()
                  .toList()
                ..sort();
          expect(starts.first - bounds.left, lessThan(last.width));
          for (var i = 2; i < starts.length; i++) {
            expect(
              starts[i] - starts[i - 1],
              closeTo(starts[1] - starts[0], 0.1),
            );
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'heatmap keeps chronological rows and pads older periods on $platform',
      (tester) async {
        final first = DateTime(today.year, today.month, today.day - 30);
        await pumpChart(
          tester,
          platform: platform,
          style: ListeningChartStyle.heatmap,
          days: [
            ListeningDay(date: first, duration: const Duration(minutes: 1)),
          ],
        );
        final firstCell = find.byKey(ValueKey(first));
        expect(tester.getSize(firstCell).width, greaterThan(18));
        final last = find.byKey(ValueKey(today));
        final origin = tester.getTopLeft(last);
        final size = tester.getSize(last).width;
        final extent = tester
            .widget<ListView>(find.byType(ListView))
            .itemExtent!;
        for (var i = 1; i <= 14; i++) {
          final date = DateTime(today.year, today.month, today.day - i);
          expect(
            tester.getTopLeft(find.byKey(ValueKey(date))),
            within<Offset>(
              from: origin + Offset(-extent * (i ~/ 7), -(size + 2) * (i % 7)),
              distance: 0.001,
            ),
          );
        }
        final column = find
            .ancestor(of: last, matching: find.byType(Column))
            .first;
        expect(
          find.descendant(of: column, matching: find.byType(InkWell)),
          findsNWidgets(7),
        );
        final older = DateTime(first.year, first.month, first.day - 1);
        await tester.tap(find.byKey(ValueKey(older)));
        await tester.pumpAndSettle();
        expect(
          find.text(listeningDurationText(i18n, Duration.zero)),
          findsOneWidget,
        );
        await chooseDate(tester, older);
        await tester.tap(last);
        await tester.pumpAndSettle();
        expect(
          find.text(listeningDurationText(i18n, Duration.zero)),
          findsOneWidget,
        );
        final semantics = tester.widget<Semantics>(
          find.ancestor(of: last, matching: find.byType(Semantics)).first,
        );
        expect(
          semantics.properties.label,
          contains(listeningDurationText(i18n, Duration.zero)),
        );
        expect(
          tester.getRect(heatmapSwitch).right,
          closeTo(
            tester
                .getRect(find.byKey(const ValueKey('listening-chart-bars')))
                .right,
            0.1,
          ),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'heatmap date and interval selection survives style changes on $platform',
      (tester) async {
        final days = _CountingDays(
          List.generate(
            3650,
            (i) => ListeningDay(
              date: DateTime(today.year, today.month, today.day - i),
              duration: const Duration(minutes: 1),
            ),
          ),
        );
        await pumpChart(tester, platform: platform, days: days, textScale: 1.6);
        await chooseDate(tester, earlier);
        final height = tester
            .getSize(find.byKey(const ValueKey('listening-chart-bars')))
            .height;
        final date = tester
            .widget<Text>(
              find.descendant(of: selector, matching: find.byType(Text)),
            )
            .data;
        days.reads = 0;
        await tester.tap(heatmapSwitch);
        await tester.pumpAndSettle();
        expect(days.reads, 0);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('listening-chart-bars')))
              .height,
          height,
        );
        expect(
          tester
              .widget<Text>(
                find.descendant(of: selector, matching: find.byType(Text)),
              )
              .data,
          date,
        );
        expect(controller(tester).offset, greaterThan(0));
        expect(find.byKey(ValueKey(earlier)).hitTestable(), findsOneWidget);
        await tester.tap(barSwitch);
        await tester.pumpAndSettle();
        expect(days.reads, 0);
        expect(find.byKey(ValueKey(earlier)).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'heatmap resizing reflows the legend without rescanning history',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final days = _CountingDays([
        ListeningDay(date: today, duration: const Duration(minutes: 2)),
      ]);
      final intervals = find.byKey(const ValueKey('listening-chart-intervals'));
      final legend = find.byKey(const ValueKey('listening-heatmap-legend'));
      final grid = find.byKey(const ValueKey('listening-chart-heatmap'));
      await pumpChart(
        tester,
        style: ListeningChartStyle.heatmap,
        days: days,
        width: 280,
        textScale: 1.6,
      );
      expect(
        tester.getRect(legend).top,
        greaterThan(tester.getRect(intervals).bottom),
      );
      days.reads = 0;
      await pumpChart(
        tester,
        style: ListeningChartStyle.heatmap,
        days: days,
        width: 1120,
        textScale: 1.6,
      );
      expect(days.reads, 0);
      final bounds = tester.getRect(grid);
      final latest = tester.getRect(find.byKey(ValueKey(today)));
      final intervalBounds = tester.getRect(intervals);
      final legendBounds = tester.getRect(legend);
      expect(intervalBounds.left, closeTo(bounds.right - 1120, 0.1));
      expect(legendBounds.left, greaterThan(intervalBounds.right));
      expect(legendBounds.center.dy, closeTo(intervalBounds.center.dy, 0.1));
      expect(legendBounds.right, closeTo(bounds.right, 0.1));
      expect(
        latest.bottomRight,
        within<Offset>(from: bounds.bottomRight, distance: 0.001),
      );
      expect(latest.width, greaterThan(18));
      expect(latest.width, closeTo(latest.height, 0.001));

      // The buttons fit on their own with room left over, but the legend wraps.
      final stackedWidth = intervalBounds.width + legendBounds.width / 2;
      await pumpChart(
        tester,
        style: ListeningChartStyle.heatmap,
        days: days,
        width: stackedWidth,
        textScale: 1.6,
      );
      final stackedGrid = tester.getRect(grid);
      final stackedIntervals = tester.getRect(intervals);
      final stackedLegend = tester.getRect(legend);
      expect(
        stackedIntervals.left,
        closeTo(stackedGrid.right - stackedWidth, 0.1),
      );
      expect(stackedLegend.right, closeTo(stackedGrid.right, 0.1));
      expect(stackedLegend.top, greaterThan(stackedIntervals.bottom));
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'heatmap uses stable zero and four theme color levels in $brightness',
      (tester) async {
        const values = [0, 1, 250, 251, 500, 501, 750, 751, 1000];
        const levels = [0, 1, 1, 2, 2, 3, 3, 4, 4];
        final days = List.generate(
          values.length,
          (i) => ListeningDay(
            date: DateTime(today.year, today.month, today.day - i),
            duration: Duration(milliseconds: values[i]),
          ),
        );
        await pumpChart(
          tester,
          style: ListeningChartStyle.heatmap,
          brightness: brightness,
          days: days,
        );
        final colors = Theme.of(tester.element(selector)).colorScheme;
        for (var i = 0; i < days.length; i++) {
          final cell = find.byKey(ValueKey(days[i].date));
          final decoration =
              tester
                      .widget<Container>(
                        find.descendant(
                          of: cell,
                          matching: find.byType(Container),
                        ),
                      )
                      .decoration
                  as BoxDecoration;
          expect(
            decoration.color,
            listeningHeatmapFillColor(colors, levels[i]),
          );
          expect(decoration.borderRadius, BorderRadius.circular(3));
        }
        await tester.tap(find.byKey(ValueKey(days[3].date)));
        await tester.pumpAndSettle();
        expect(
          find.text(listeningDurationText(i18n, days[3].duration)),
          findsOneWidget,
        );
        final selected =
            tester
                    .widget<Container>(
                      find.descendant(
                        of: find.byKey(ValueKey(days[3].date)),
                        matching: find.byType(Container),
                      ),
                    )
                    .decoration
                as BoxDecoration;
        expect(selected.border, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final brightness in Brightness.values) {
    testWidgets('heatmap outlines hovered cells in $brightness', (
      tester,
    ) async {
      final days = List.generate(
        3,
        (index) => ListeningDay(
          date: DateTime(today.year, today.month, today.day - index),
          duration: Duration(minutes: index + 1),
        ),
      );
      await pumpChart(
        tester,
        platform: TargetPlatform.windows,
        style: ListeningChartStyle.heatmap,
        brightness: brightness,
        days: days,
      );
      Finder cell(int index) => find.byKey(ValueKey(days[index].date));
      BoxBorder? border(int index) =>
          (tester
                      .widget<Container>(
                        find.descendant(
                          of: cell(index),
                          matching: find.byType(Container),
                        ),
                      )
                      .decoration!
                  as BoxDecoration)
              .border;
      final summary = tester
          .widget<Text>(find.byKey(const ValueKey('listening-duration')))
          .textSpan!
          .toPlainText();
      final originalBounds = tester.getRect(cell(1));
      expect(border(0), isNotNull);
      expect(border(1), isNull);
      expect(border(2), isNull);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(cell(1)));
      await tester.pumpAndSettle();
      expect(border(1), isNotNull);
      expect(tester.getRect(cell(1)), originalBounds);
      await mouse.moveTo(tester.getCenter(cell(2)));
      await tester.pumpAndSettle();
      expect(border(1), isNull);
      expect(border(2), isNotNull);
      expect(border(0), isNotNull);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('listening-duration')))
            .textSpan!
            .toPlainText(),
        summary,
      );
      await tester.tap(cell(2));
      await tester.pumpAndSettle();
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(border(0), isNull);
      expect(border(1), isNull);
      expect(border(2), isNotNull);
      expect(
        find.text(listeningDurationText(i18n, days[2].duration)),
        findsOneWidget,
      );
    });
  }

  testWidgets('heatmap follows all five aggregated intervals', (tester) async {
    final days = [
      ListeningDay(date: today, duration: const Duration(minutes: 2)),
      ListeningDay(
        date: DateTime(today.year, today.month, today.day - 1),
        duration: const Duration(minutes: 3),
      ),
    ];
    await pumpChart(tester, days: days, style: ListeningChartStyle.heatmap);
    for (final interval in ListeningInterval.values) {
      await tester.ensureVisible(
        find.text(i18n.tr('my_interval_${interval.name}')),
      );
      await tester.tap(find.text(i18n.tr('my_interval_${interval.name}')));
      await tester.pumpAndSettle();
      final period = aggregateListeningPeriods(days, interval, now: today).last;
      final cell = find.byKey(ValueKey(period.start));
      await tester.tap(cell);
      await tester.pumpAndSettle();
      expect(
        find.text(listeningDurationText(i18n, period.duration)),
        findsOneWidget,
      );
      final message = tester
          .widget<Semantics>(
            find.ancestor(of: cell, matching: find.byType(Semantics)).first,
          )
          .properties
          .label!;
      expect(message, contains(listeningDurationText(i18n, period.duration)));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'Windows heatmap supports mouse drag, wheel, trackpad and hover',
    (tester) async {
      final days = List.generate(
        1000,
        (i) => ListeningDay(
          date: DateTime(today.year, today.month, today.day - i),
          duration: const Duration(minutes: 1),
        ),
      );
      await pumpChart(
        tester,
        platform: TargetPlatform.windows,
        style: ListeningChartStyle.heatmap,
        days: days,
      );
      final list = find.byKey(const ValueKey('listening-chart-heatmap'));
      final scroll = controller(tester);
      expect(find.byType(DragOnlyScrollbar), findsNothing);
      expect(find.byKey(ValueKey(days.last.date)), findsNothing);
      final cell = find.byKey(ValueKey(today));
      final message = tester
          .widget<Semantics>(
            find.ancestor(of: cell, matching: find.byType(Semantics)).first,
          )
          .properties
          .label!;
      expect(
        message,
        contains(listeningDurationText(i18n, const Duration(minutes: 1))),
      );
      await tester.sendEventToBinding(
        const PointerAddedEvent(device: 42, kind: PointerDeviceKind.mouse),
      );
      await tester.sendEventToBinding(
        PointerHoverEvent(
          device: 42,
          kind: PointerDeviceKind.mouse,
          position: tester.getCenter(cell),
        ),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.sendEventToBinding(
        const PointerRemovedEvent(device: 42, kind: PointerDeviceKind.mouse),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        list,
        const Offset(150, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      scroll.jumpTo(0);
      await tester.pump();
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(list),
          scrollDelta: const Offset(0, 120),
        ),
      );
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      scroll.jumpTo(0);
      await tester.pump();
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(list),
          scrollDelta: const Offset(-120, 0),
          kind: PointerDeviceKind.trackpad,
        ),
      );
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'unchanged chart data does not rescan a large listening history',
    (tester) async {
      final days = _CountingDays(
        List.generate(
          3650,
          (index) => ListeningDay(
            date: DateTime(today.year, today.month, today.day - index),
            duration: const Duration(minutes: 1),
          ),
        ),
      );
      await pumpChart(tester, days: days);
      expect(days.reads, days.length);
      days.reads = 0;

      await pumpChart(tester, days: days, textScale: 1.6);
      expect(days.reads, 0);
      await chooseDate(tester, earlier);
      expect(days.reads, 0);

      await tester.ensureVisible(find.text(i18n.tr('my_interval_month')));
      await tester.tap(find.text(i18n.tr('my_interval_month')));
      await tester.pumpAndSettle();
      expect(days.reads, days.length);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a new day snapshot refreshes the selected period and scale', (
    tester,
  ) async {
    final original = _CountingDays([
      ListeningDay(date: today, duration: const Duration(minutes: 1)),
    ]);
    await pumpChart(tester, days: original);
    expect(
      find.text(listeningDurationText(i18n, const Duration(minutes: 1))),
      findsOneWidget,
    );
    final updated = _CountingDays([
      ListeningDay(date: today, duration: const Duration(minutes: 12)),
    ]);
    await pumpChart(tester, days: updated);
    expect(updated.reads, 1);
    expect(
      find.text(listeningDurationText(i18n, const Duration(minutes: 12))),
      findsOneWidget,
    );
    expect(original.reads, 1);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    for (final reducedMotion in [false, true]) {
      testWidgets(
        'date input selects and reveals an older day on $platform, reduced motion $reducedMotion',
        (tester) async {
          await pumpChart(
            tester,
            platform: platform,
            reducedMotion: reducedMotion,
            days: [
              ListeningDay(
                date: earlier,
                duration: const Duration(minutes: 37),
              ),
            ],
          );
          expect(controller(tester).offset, 0);
          await chooseDate(tester, earlier);

          expect(
            find.text(listeningDurationText(i18n, const Duration(minutes: 37))),
            findsOneWidget,
          );
          expect(controller(tester).offset, greaterThan(0));
          final bar = find.byKey(ValueKey(earlier));
          expect(bar, findsOneWidget);
          final chartBounds = tester.getRect(find.byType(ListView));
          expect(chartBounds.overlaps(tester.getRect(bar)), isTrue);

          await tester.ensureVisible(find.text(i18n.tr('my_interval_month')));
          await tester.tap(find.text(i18n.tr('my_interval_month')));
          await tester.pumpAndSettle();
          expect(
            find.text(listeningDurationText(i18n, const Duration(minutes: 37))),
            findsOneWidget,
          );
          await tester.ensureVisible(find.text(i18n.tr('my_interval_day')));
          await tester.tap(find.text(i18n.tr('my_interval_day')));
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: selector,
              matching: find.text(
                MaterialLocalizations.of(
                  tester.element(selector),
                ).formatMediumDate(earlier),
              ),
            ),
            findsOneWidget,
          );
          expect(controller(tester).offset, greaterThan(0));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'invalid dates stay in input and cancellation preserves selection',
    (tester) async {
      final provider = ThemeProvider(loadPersistedState: false);
      addTearDown(provider.dispose);
      final theme = provider.lightTheme;
      await pumpChart(tester, theme: theme);
      final before = tester
          .widget<Text>(
            find.descendant(of: selector, matching: find.byType(Text)),
          )
          .data;
      await tester.tap(selector);
      await tester.pumpAndSettle();
      final scrim = find.byKey(const ValueKey('app_dialog_scrim'));
      final background = find.ancestor(
        of: scrim,
        matching: find.byType(AppModalBackground),
      );
      expect(
        find.descendant(of: background, matching: find.byType(BackdropFilter)),
        findsOneWidget,
      );
      final dialog = tester.widget<Dialog>(find.byType(Dialog));
      expect(dialog.backgroundColor, theme.datePickerTheme.backgroundColor);
      expect(dialog.shape, theme.datePickerTheme.shape);
      final localizations = MaterialLocalizations.of(
        tester.element(find.byType(DatePickerDialog)),
      );
      expect(find.byType(CalendarDatePicker), findsOneWidget);
      await tester.tap(find.byTooltip(localizations.inputDateModeButtonLabel));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.decoration?.fillColor, theme.inputDecorationTheme.fillColor);
      expect(
        field.decoration?.focusedBorder,
        theme.inputDecorationTheme.focusedBorder,
      );
      await tester.enterText(find.byType(TextFormField), 'invalid date');
      await tester.tap(find.text(localizations.okButtonLabel));
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
      await tester.tap(find.text(localizations.cancelButtonLabel));
      await tester.pumpAndSettle();
      expect(find.text(before!), findsOneWidget);
      expect(controller(tester).offset, 0);
      expect(
        find.text(listeningDurationText(i18n, Duration.zero)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets('date input maps to a month and keeps future recorded data', (
    tester,
  ) async {
    final future = DateTime(today.year + 1, 7, 22);
    await pumpChart(
      tester,
      days: [ListeningDay(date: future, duration: const Duration(minutes: 5))],
    );
    await tester.ensureVisible(find.text(i18n.tr('my_interval_month')));
    await tester.tap(find.text(i18n.tr('my_interval_month')));
    await tester.pumpAndSettle();
    await chooseDate(tester, future);
    expect(
      tester
          .widget<ChoiceChip>(
            find.widgetWithText(ChoiceChip, i18n.tr('my_interval_month')),
          )
          .selected,
      isTrue,
    );
    expect(
      find.text(listeningDurationText(i18n, const Duration(minutes: 5))),
      findsOneWidget,
    );
    expect(find.byKey(ValueKey(DateTime(future.year, 7))), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty historical year selection remains selected as a day', (
    tester,
  ) async {
    final oldDate = DateTime(today.year - 3, 2, 12);
    await pumpChart(tester);
    await tester.ensureVisible(find.text(i18n.tr('my_interval_year')));
    await tester.tap(find.text(i18n.tr('my_interval_year')));
    await tester.pumpAndSettle();
    await chooseDate(tester, oldDate);
    await tester.ensureVisible(find.text(i18n.tr('my_interval_day')));
    await tester.tap(find.text(i18n.tr('my_interval_day')));
    await tester.pumpAndSettle();

    final localizations = MaterialLocalizations.of(tester.element(selector));
    expect(
      find.descendant(
        of: selector,
        matching: find.text(localizations.formatMediumDate(oldDate)),
      ),
      findsOneWidget,
    );
    expect(
      find.text(listeningDurationText(i18n, Duration.zero)),
      findsOneWidget,
    );
    final bar = find.byKey(ValueKey(oldDate));
    expect(bar, findsOneWidget);
    expect(
      tester.getRect(find.byType(ListView)).overlaps(tester.getRect(bar)),
      isTrue,
    );
    expect(controller(tester).offset, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('bar resize keeps the fill mounted and reverses without a jump', (
    tester,
  ) async {
    final day = DateTime(today.year, today.month, today.day - 1);
    Future<void> update(int minutes) => pumpChart(
      tester,
      settle: false,
      days: [
        ListeningDay(date: day, duration: const Duration(minutes: 10)),
        ListeningDay(
          date: today,
          duration: Duration(minutes: minutes),
        ),
      ],
    );
    final fill = find.descendant(
      of: find.byKey(ValueKey(day)),
      matching: find.byType(DecoratedBox),
    );
    await update(10);
    await tester.pumpAndSettle();
    final full = tester.getRect(fill);
    await update(40);
    final initial = tester.widget<DecoratedBox>(fill);
    await tester.pump(const Duration(milliseconds: 50));
    final middle = tester.getRect(fill);
    expect(middle.bottom, closeTo(full.bottom, 0.01));
    expect(middle.height, inExclusiveRange(full.height / 4, full.height));
    expect(tester.widget<DecoratedBox>(fill), same(initial));
    await update(10);
    expect(tester.getRect(fill).height, closeTo(middle.height, 0.01));
    await tester.pumpAndSettle();
    expect(tester.getRect(fill), full);
  });

  testWidgets(
    'bar chart refreshes Y-axis max and bar heights on data and viewport updates',
    (tester) async {
      final maxLabel = find.byKey(const ValueKey('listening-chart-window-max'));
      final day10 = DateTime(today.year, today.month, today.day - 10);
      final yesterday = DateTime(today.year, today.month, today.day - 1);

      // Start with a narrow viewport (7 visible days) where today and yesterday
      // are both 10m, and an older off-viewport day (-10) has 2h.
      await pumpChart(
        tester,
        width: 280,
        reducedMotion: true,
        days: [
          ListeningDay(date: today, duration: const Duration(minutes: 10)),
          ListeningDay(date: yesterday, duration: const Duration(minutes: 10)),
          ListeningDay(date: day10, duration: const Duration(hours: 2)),
        ],
      );
      expect(tester.widget<Text>(maxLabel).data, '10m');

      double barHeightFor(DateTime day) {
        final bar = find.descendant(
          of: find.byKey(ValueKey(day)),
          matching: find.byType(DecoratedBox),
        );
        return tester.getSize(bar).height;
      }

      final initialYesterdayHeight = barHeightFor(yesterday);
      expect(initialYesterdayHeight, closeTo(124, 0.1));

      // Data update: today grows to 40m -> Y-axis max and yesterday's scaled
      // bar height must update immediately without scrolling.
      await pumpChart(
        tester,
        width: 280,
        reducedMotion: true,
        days: [
          ListeningDay(date: today, duration: const Duration(minutes: 40)),
          ListeningDay(date: yesterday, duration: const Duration(minutes: 10)),
          ListeningDay(date: day10, duration: const Duration(hours: 2)),
        ],
      );
      expect(tester.widget<Text>(maxLabel).data, '40m');
      expect(barHeightFor(yesterday), closeTo(124 * 10 / 40, 0.1));

      // Viewport update: widen to 720 (15 columns) so day -10 (2h) enters the
      // visible window -> Y-axis max must refresh immediately to 2h.
      await pumpChart(
        tester,
        width: 720,
        reducedMotion: true,
        days: [
          ListeningDay(date: today, duration: const Duration(minutes: 40)),
          ListeningDay(date: yesterday, duration: const Duration(minutes: 10)),
          ListeningDay(date: day10, duration: const Duration(hours: 2)),
        ],
      );
      expect(tester.widget<Text>(maxLabel).data, '2h');
      expect(barHeightFor(today), closeTo(124 * 40 / 120, 0.1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('heatmap cells expose Tooltip with period description', (
    tester,
  ) async {
    await pumpChart(
      tester,
      style: ListeningChartStyle.heatmap,
      days: [ListeningDay(date: today, duration: const Duration(minutes: 15))],
    );
    final cell = find.byKey(ValueKey(today));
    final tooltip = tester.widget<Tooltip>(
      find.ancestor(of: cell, matching: find.byType(Tooltip)).first,
    );
    expect(
      tooltip.message,
      contains(listeningDurationText(i18n, const Duration(minutes: 15))),
    );
  });

  testWidgets(
    'empty bar window shows empty prompt and sub-second duration formats as <1s',
    (tester) async {
      await pumpChart(tester);
      expect(
        find.byKey(const ValueKey('listening-chart-empty')),
        findsOneWidget,
      );
      expect(find.text(i18n.tr('listening_chart_empty')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('listening-chart-window-max')),
        findsNothing,
      );

      await pumpChart(
        tester,
        days: [
          ListeningDay(date: today, duration: const Duration(milliseconds: 500)),
        ],
      );
      expect(
        find.byKey(const ValueKey('listening-chart-empty')),
        findsNothing,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('listening-chart-window-max')),
            )
            .data,
        '<1s',
      );
    },
  );

  testWidgets(
    'heatmap headers stay sparse without colliding across narrow columns',
    (tester) async {
      await pumpChart(
        tester,
        style: ListeningChartStyle.heatmap,
        width: 360,
        days: [
          ListeningDay(date: today, duration: const Duration(minutes: 30)),
        ],
      );
      // Switch to week interval where every column crosses a month boundary.
      final weekChip = find.widgetWithText(
        ChoiceChip,
        i18n.tr('my_interval_week'),
      );
      await tester.ensureVisible(weekChip);
      await tester.tap(weekChip);
      await tester.pumpAndSettle();
      // Opening date picker in heatmap mode never asserts.
      await tester.tap(selector);
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
      await tester.tap(
        find.text(
          MaterialLocalizations.of(
            tester.element(find.byType(DatePickerDialog)),
          ).cancelButtonLabel,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}

class _CountingDays extends ListBase<ListeningDay> {
  _CountingDays(this._days);
  final List<ListeningDay> _days;
  int reads = 0;

  @override
  int get length => _days.length;

  @override
  set length(int value) => throw UnsupportedError('read-only history');

  @override
  ListeningDay operator [](int index) {
    reads++;
    return _days[index];
  }

  @override
  void operator []=(int index, ListeningDay value) =>
      throw UnsupportedError('read-only history');
}
