import 'dart:math' as math;

import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_date_picker_dialog.dart';
import '../../core/widgets/app_feedback.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../features/player/domain/listening_activity.dart';
import '../../features/settings/application/settings_state.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/windows_horizontal_wheel_scroll.dart';
import '../../core/widgets/horizontal_edge_fade_scroll.dart';
import '../../core/widgets/shimmer_loading.dart';
import '../localization/app_language_provider.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';
import '../theme/theme_provider.dart';

/// Computes clean, non-muddy heatmap step fills for levels `0..4`.
Color listeningHeatmapFillColor(ColorScheme colors, int level) {
  final emptyColor = colors.brightness == Brightness.dark
      ? colors.surfaceContainerHigh
      : colors.surfaceContainer;
  final clamped = level.clamp(0, 4);
  if (clamped == 0) return emptyColor;
  const alphas = <double>[0.0, 0.24, 0.48, 0.74, 1.0];
  return Color.alphaBlend(
    colors.primary.withValues(alpha: alphas[clamped]),
    emptyColor,
  );
}

enum ListeningInterval { day, week, month, year }

const _minimumBarColumns = 7;

class ListeningPeriod {
  const ListeningPeriod(this.start, this.end, this.duration);
  final DateTime start;
  final DateTime end;
  final Duration duration;
}

DateTime _moveListeningPeriod(
  DateTime date,
  ListeningInterval interval,
  int amount,
) => switch (interval) {
  ListeningInterval.day => DateTime(date.year, date.month, date.day + amount),
  ListeningInterval.week => DateTime(
    date.year,
    date.month,
    date.day + amount * 7,
  ),
  ListeningInterval.month => DateTime(date.year, date.month + amount),
  ListeningInterval.year => DateTime(date.year + amount),
};

/// Calendar arithmetic preserves local midnight through daylight-saving changes.
List<ListeningPeriod> aggregateListeningPeriods(
  List<ListeningDay> days,
  ListeningInterval interval, {
  required DateTime now,
  DateTime? includeDate,
}) {
  DateTime startOf(DateTime date) => switch (interval) {
    ListeningInterval.day => DateTime(date.year, date.month, date.day),
    ListeningInterval.week => DateTime(
      date.year,
      date.month,
      date.day - date.weekday + DateTime.monday,
    ),
    ListeningInterval.month => DateTime(date.year, date.month),
    ListeningInterval.year => DateTime(date.year),
  };
  DateTime move(DateTime date, int amount) =>
      _moveListeningPeriod(date, interval, amount);
  final totals = <DateTime, Duration>{};
  for (final day in days) {
    final key = startOf(day.date);
    totals[key] = (totals[key] ?? Duration.zero) + day.duration;
  }
  final includedStart = includeDate == null ? null : startOf(includeDate);
  var latest = startOf(now);
  if (includedStart != null && includedStart.isAfter(latest)) {
    latest = includedStart;
  }
  for (final date in totals.keys) {
    if (date.isAfter(latest)) latest = date;
  }
  final minimum = switch (interval) {
    ListeningInterval.day => 30,
    ListeningInterval.week || ListeningInterval.month => 12,
    ListeningInterval.year => _minimumBarColumns,
  };
  var first = move(latest, 1 - minimum);
  if (includedStart != null && includedStart.isBefore(first)) {
    first = includedStart;
  }
  for (final key in totals.keys) {
    if (key.isBefore(first)) first = key;
  }
  final periods = <ListeningPeriod>[];
  for (var date = first; !date.isAfter(latest); date = move(date, 1)) {
    periods.add(
      ListeningPeriod(date, move(date, 1), totals[date] ?? Duration.zero),
    );
  }
  return periods;
}

String listeningDurationText(AppLanguageProvider i18n, Duration duration) =>
    i18n.tr('my_duration', {
      'hours': duration.inHours,
      'minutes': duration.inMinutes.remainder(60),
      'seconds': duration.inSeconds.remainder(60),
    });

String _compactAxisDuration(AppLanguageProvider i18n, Duration duration) {
  if (duration > Duration.zero && duration < const Duration(seconds: 1)) {
    return '<${i18n.tr('my_axis_seconds', {'count': 1})}';
  }
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60);
  if (hours == 0 && minutes == 0) {
    return i18n.tr('my_axis_seconds', {'count': seconds});
  }
  return [
    if (hours > 0) i18n.tr('my_axis_hours', {'count': hours}),
    if (minutes > 0) i18n.tr('my_axis_minutes', {'count': minutes}),
  ].join(' ');
}

String compactListeningTime(AppLanguageProvider i18n, double minutes) {
  if (minutes >= 60) {
    return i18n.tr('my_axis_hours', {
      'count': (minutes / 60).toStringAsFixed(1),
    });
  }
  if (minutes >= 1) {
    return i18n.tr('my_axis_minutes', {'count': minutes.floor()});
  }
  if (minutes > 0 && minutes < 1 / 60) {
    return '<${i18n.tr('my_axis_seconds', {'count': 1})}';
  }
  return i18n.tr('my_axis_seconds', {'count': (minutes * 60).floor()});
}

class ListeningTimeChart extends StatefulWidget {
  const ListeningTimeChart({
    super.key,
    required this.days,
    required this.i18n,
    required this.builder,
    this.leading,
    this.style = ListeningChartStyle.bar,
    this.onStyleChanged,
  }) : _skeleton = false;

  const ListeningTimeChart.skeleton({
    super.key,
    required this.i18n,
    required this.builder,
    this.leading,
    this.style = ListeningChartStyle.bar,
  }) : days = const [],
       onStyleChanged = null,
       _skeleton = true;

  final bool _skeleton;
  final ListeningChartStyle style;
  final ValueChanged<ListeningChartStyle>? onStyleChanged;
  final List<ListeningDay> days;
  final AppLanguageProvider i18n;
  final Widget? leading;
  final Widget Function(Widget styles, Widget chart) builder;

  @override
  State<ListeningTimeChart> createState() => _ListeningTimeChartState();
}

class _ListeningTimeChartState extends State<ListeningTimeChart>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  static const double _preferredBarExtent = 48;
  double _heatmapExtent = 0;
  int _heatmapColumnCount = 0;
  static const int _heatmapRows = 7;
  static const double _heatmapGap = AppSpacing.micro;
  ScrollController? _scrollController;
  ListeningInterval _interval = ListeningInterval.day;
  DateTime? _selected;
  List<ListeningDay>? _aggregatedDays;
  ListeningInterval? _aggregatedInterval;
  DateTime? _aggregatedDay;
  List<ListeningPeriod> _periods = const [];
  (DateTime, List<ListeningPeriod>)? _extendedPeriods;
  int _maximum = 1;
  MaterialLocalizations? _formattedLocalizations;
  ListeningInterval? _formattedInterval;
  Locale? _formattedLocale;
  List<ListeningDay>? _formattedDays;
  final Map<(DateTime, DateTime), String> _periodRangeCache =
      <(DateTime, DateTime), String>{};
  final Map<(DateTime, DateTime, int), String> _periodDescriptionCache =
      <(DateTime, DateTime, int), String>{};

  void _syncFormatCaches(
    MaterialLocalizations localizations,
    ListeningInterval interval,
    Locale locale,
  ) {
    final rangeInvalidated =
        _formattedLocalizations != localizations ||
        _formattedInterval != interval;
    if (rangeInvalidated) {
      _periodRangeCache.clear();
      _periodDescriptionCache.clear();
      _formattedLocalizations = localizations;
      _formattedInterval = interval;
      _formattedLocale = locale;
      _formattedDays = widget.days;
      return;
    }
    if (_formattedLocale != locale || !identical(_formattedDays, widget.days)) {
      _periodDescriptionCache.clear();
      _formattedLocale = locale;
      _formattedDays = widget.days;
    }
  }

  List<ListeningPeriod> _currentPeriods() {
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    if (!identical(_aggregatedDays, widget.days) ||
        _aggregatedInterval != _interval ||
        _aggregatedDay != day) {
      _periods = aggregateListeningPeriods(widget.days, _interval, now: now);
      _extendedPeriods = null;
      _maximum = _periods.fold<int>(
        1,
        (value, period) => math.max(value, period.duration.inMilliseconds),
      );
      _aggregatedDays = widget.days;
      _aggregatedInterval = _interval;
      _aggregatedDay = day;
    }
    final selected = _selected;
    if (selected != null &&
        (selected.isBefore(_periods.first.start) ||
            !selected.isBefore(_periods.last.end))) {
      if (_extendedPeriods?.$1 != selected) {
        _extendedPeriods = (
          selected,
          aggregateListeningPeriods(
            widget.days,
            _interval,
            now: now,
            includeDate: selected,
          ),
        );
      }
      return _extendedPeriods!.$2;
    }
    _extendedPeriods = null;
    return _periods;
  }

  @override
  void didUpdateWidget(ListeningTimeChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style != widget.style) _revealSelection();
  }

  double _barExtent(double width) {
    final columns = math.max(
      _minimumBarColumns,
      (width / _preferredBarExtent).floor(),
    );
    return width / columns;
  }

  void _revealSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = _scrollController;
      if (!mounted || controller == null || !controller.hasClients) return;
      final periods = _currentPeriods();
      final selectedIndex = _selectedPeriodIndex(periods);
      final heatmap = widget.style == ListeningChartStyle.heatmap;
      final position = controller.position;
      final extent = heatmap
          ? _heatmapExtent
          : _barExtent(position.viewportDimension);
      final periodsAfterSelection = periods.length - 1 - selectedIndex;
      final reversedIndex = heatmap
          ? periodsAfterSelection ~/ _heatmapRows
          : periodsAfterSelection;
      final offset =
          (reversedIndex * extent - (position.viewportDimension - extent) / 2)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (MediaQuery.disableAnimationsOf(context)) {
        controller.jumpTo(offset);
      } else {
        controller.animateTo(
          offset,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
      }
    });
  }

  bool _containsSelection(ListeningPeriod period) =>
      _selected != null &&
      !_selected!.isBefore(period.start) &&
      _selected!.isBefore(period.end);

  int _selectedPeriodIndex(List<ListeningPeriod> periods) {
    final selected = _selected;
    if (selected == null) return periods.length - 1;
    var low = 0;
    var high = periods.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (selected.isBefore(periods[middle].end)) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return low < periods.length && !selected.isBefore(periods[low].start)
        ? low
        : periods.length - 1;
  }

  Future<void> _selectDate(
    List<ListeningPeriod> periods,
    ListeningPeriod selected,
  ) async {
    final latest = periods.last;
    final lastDate = DateTime(
      latest.end.year,
      latest.end.month,
      latest.end.day - 1,
    );
    var firstDate = periods.first.start;
    if (widget.style == ListeningChartStyle.heatmap &&
        _heatmapColumnCount > 0) {
      final heatmapFirst = _moveListeningPeriod(
        latest.start,
        _interval,
        1 - _heatmapColumnCount * _heatmapRows,
      );
      if (heatmapFirst.isBefore(firstDate)) {
        firstDate = heatmapFirst;
      }
    }
    if (firstDate.isAfter(lastDate)) {
      firstDate = lastDate;
    }
    final rawInitial =
        (_containsSelection(selected) ? _selected : null) ?? selected.start;
    final initialDate = rawInitial.isBefore(firstDate)
        ? firstDate
        : rawInitial.isAfter(lastDate)
        ? lastDate
        : rawInitial;
    final i18n = widget.i18n;
    final date = await showAppDatePickerDialog(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('confirm'),
    );
    if (!mounted || date == null) return;
    _selectPeriod(date);
    _revealSelection();
  }

  void _selectPeriod(DateTime start) {
    setState(() => _selected = start);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final i18n = widget.i18n;
    final chartStyle = widget.style;
    // The outgoing list can still lay out cells while it fades.
    final interval = _interval;
    final skeleton = widget._skeleton;
    final heatmap = chartStyle == ListeningChartStyle.heatmap;
    final periods = _currentPeriods();
    final maximum = _maximum;
    final selected = periods[_selectedPeriodIndex(periods)];
    final localizations = MaterialLocalizations.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    _syncFormatCaches(localizations, interval, i18n.locale);
    final theme = Theme.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    final labelStyle = theme.textTheme.labelSmall!;
    final labelHeight =
        MediaQuery.textScalerOf(context).scale(labelStyle.fontSize!) *
        (labelStyle.height ?? 1.2);
    // Keep the real controls' theme and text metrics in the loading layout.
    Widget placeholderFor(
      Widget child, {
      double? width,
      double height = 16,
      double? radius,
      Alignment alignment = Alignment.centerLeft,
    }) => skeleton
        ? Stack(
            children: [
              Opacity(opacity: 0, child: child),
              Positioned.fill(
                child: Align(
                  alignment: alignment,
                  child: ShimmerContainer(
                    width: width,
                    height: height,
                    borderRadius:
                        radius ?? AppDesignTokens.of(context).radiusMicro,
                  ),
                ),
              ),
            ],
          )
        : child;
    String range(
      ListeningPeriod period,
    ) => _periodRangeCache.putIfAbsent((period.start, period.end), () {
      final start = localizations.formatMediumDate(period.start);
      if (interval == ListeningInterval.day) return start;
      return '$start – ${localizations.formatMediumDate(DateTime(period.end.year, period.end.month, period.end.day - 1))}';
    });

    String descriptionFor(
      ListeningPeriod period,
    ) => _periodDescriptionCache.putIfAbsent(
      (period.start, period.end, period.duration.inSeconds),
      () => '${range(period)}\n${listeningDurationText(i18n, period.duration)}',
    );

    String shortYear(DateTime date) =>
        (date.year % 100).toString().padLeft(2, '0');

    String label(ListeningPeriod period) {
      final date = period.start;
      final year = shortYear(date);
      return switch (interval) {
        ListeningInterval.day ||
        ListeningInterval.week => '${date.month}/${date.day}',
        ListeningInterval.month => '$year/${date.month}',
        ListeningInterval.year => year,
      };
    }

    Widget selectablePeriod(
      ListeningPeriod period,
      Widget child, {
      double? radius,
    }) {
      final periodRadius = BorderRadius.circular(
        radius ?? AppDesignTokens.of(context).radiusSmall,
      );
      final description = descriptionFor(period);
      return Tooltip(
        message: description,
        child: Semantics(
          label: description,
          selected: selected.start == period.start,
          button: true,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey(period.start),
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            onTap: () => _selectPeriod(period.start),
            borderRadius: periodRadius,
            child: ExcludeSemantics(
              child: isWindows
                  ? Builder(
                      builder: (context) => DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: BoxDecoration(
                          borderRadius: periodRadius,
                          border: Focus.of(context).hasFocus
                              ? Border.all(
                                  color: theme.colorScheme.primary,
                                  width: 2,
                                )
                              : null,
                        ),
                        child: child,
                      ),
                    )
                  : child,
            ),
          ),
        ),
      );
    }

    final colors = theme.colorScheme;
    final axisStyle = labelStyle.copyWith(color: colors.onSurfaceVariant);
    final heatmapFillColors = heatmap && !skeleton
        ? List<Color>.generate(
            5,
            (level) => listeningHeatmapFillColor(colors, level),
            growable: false,
          )
        : null;
    final heatmapBorderColors = heatmapFillColors == null
        ? null
        : List<Color>.generate(5, (level) {
            final fillColor = heatmapFillColors[level];
            return appColorContrastRatio(colors.onSurface, fillColor) >= 3.0
                ? colors.onSurface
                : appReadableOnColor(fillColor);
          }, growable: false);
    Widget heatmapCell(int index) {
      if (skeleton) {
        return ShimmerContainer(
          borderRadius: AppDesignTokens.of(context).radiusMicro,
        );
      }
      final period = index >= 0
          ? periods[index]
          : ListeningPeriod(
              _moveListeningPeriod(periods.first.start, interval, index),
              _moveListeningPeriod(periods.first.start, interval, index + 1),
              Duration.zero,
            );
      final milliseconds = period.duration.inMilliseconds;
      final level = milliseconds <= 0
          ? 0
          : ((milliseconds * 4 + maximum - 1) ~/ maximum).clamp(1, 4);
      return _HeatmapPeriodCell(
        periodKey: ValueKey(period.start),
        description: descriptionFor(period),
        selected: selected.start == period.start,
        fillColor: heatmapFillColors![level],
        borderColor: heatmapBorderColors![level],
        onTap: () => _selectPeriod(period.start),
      );
    }

    int firstRowIndex(int reversedColumn) =>
        periods.length - (reversedColumn + 1) * _heatmapRows;

    DateTime periodStartAt(int index) => index >= 0
        ? periods[index].start
        : _moveListeningPeriod(periods.first.start, interval, index);

    String heatmapColumnLabel(int reversedColumn) {
      final first = firstRowIndex(reversedColumn);
      final newest = periodStartAt(first + _heatmapRows - 1);
      final prevNewest = periodStartAt(first - 1);
      if (interval == ListeningInterval.year ||
          interval == ListeningInterval.month) {
        return newest.year != prevNewest.year ? shortYear(newest) : '';
      }
      final oldest = periodStartAt(first);
      if (newest.month != prevNewest.month || oldest.month != newest.month) {
        if (newest.month == 1 || newest.year != prevNewest.year) {
          return '${shortYear(newest)}/${newest.month}';
        }
        return '${newest.month}';
      }
      return '';
    }

    Widget axisLabel(String text) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(text, maxLines: 1, style: axisStyle),
    );

    Widget heatmapRows(
      double width,
      double cellSize,
      double headerHeight,
      Widget? header,
      Widget Function(int) cell,
    ) => SizedBox(
      width: width,
      child: Column(
        children: [
          SizedBox(height: headerHeight, child: header),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (var row = 0; row < _heatmapRows; row++)
                  SizedBox(width: width, height: cellSize, child: cell(row)),
              ],
            ),
          ),
        ],
      ),
    );

    Map<int, String> buildHeatmapHeaders(int itemCount) {
      if (skeleton) return const {};
      final headers = <int, String>{};
      int? lastLabeled;
      for (var col = 0; col < itemCount; col++) {
        final candidate = heatmapColumnLabel(col);
        if (candidate.isEmpty) continue;
        if (lastLabeled != null) {
          final minGap = lastLabeled == 0 ? 4 : 3;
          if (col - lastLabeled < minGap) continue;
        }
        headers[col] = candidate;
        lastLabeled = col;
      }
      return headers;
    }

    Widget heatmapColumn(
      int reversedColumn,
      double cellSize,
      double itemExtent,
      double monthHeaderHeight,
      int itemCount,
      Map<int, String> headers,
    ) {
      final header = headers[reversedColumn] ?? '';
      final first = firstRowIndex(reversedColumn);
      final alignRight = reversedColumn == 0;
      final availableSpan = alignRight
          ? math.min(2.0 * itemExtent, itemCount * itemExtent)
          : math.min(3.0 * itemExtent - 4.0, (reversedColumn + 1) * itemExtent);
      final maxHeaderWidth = math.max(
        cellSize,
        math.min(cellSize * 3.5, availableSpan),
      );
      return Align(
        alignment: Alignment.centerRight,
        child: heatmapRows(
          cellSize,
          cellSize,
          monthHeaderHeight,
          header.isEmpty
              ? null
              : OverflowBox(
                  alignment: alignRight
                      ? Alignment.bottomRight
                      : Alignment.bottomLeft,
                  minWidth: 0,
                  maxWidth: maxHeaderWidth,
                  minHeight: 0,
                  maxHeight: monthHeaderHeight,
                  child: Align(
                    alignment: alignRight
                        ? Alignment.bottomRight
                        : Alignment.bottomLeft,
                    widthFactor: 1,
                    child: axisLabel(header),
                  ),
                ),
          (row) => heatmapCell(first + row),
        ),
      );
    }

    Widget heatmapWeekdayAxis(double cellSize, double monthHeaderHeight) {
      final latestDay = periods.last.start;
      final narrowWeekdays = localizations.narrowWeekdays;
      return Padding(
        padding: const EdgeInsets.only(right: AppSpacing.xxs),
        child: heatmapRows(16, cellSize, monthHeaderHeight, null, (row) {
          if (row.isOdd) return const SizedBox.shrink();
          final day = DateTime(
            latestDay.year,
            latestDay.month,
            latestDay.day - (_heatmapRows - 1 - row),
          );
          return Center(child: axisLabel(narrowWeekdays[day.weekday % 7]));
        }),
      );
    }

    Widget heatmapLegend() => Padding(
      key: const ValueKey('listening-heatmap-legend'),
      padding: const EdgeInsetsDirectional.only(start: AppSpacing.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(i18n.tr('my_heatmap_less'), style: axisStyle),
          const SizedBox(width: AppSpacing.tight),
          for (var level = 0; level <= 4; level++)
            Container(
              width: 10,
              height: 10,
              margin: EdgeInsets.only(left: level == 0 ? 0 : AppSpacing.micro),
              decoration: BoxDecoration(
                color: listeningHeatmapFillColor(colors, level),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          const SizedBox(width: AppSpacing.tight),
          Text(i18n.tr('my_heatmap_more'), style: axisStyle),
        ],
      ),
    );

    const dateVisualHeight = AppControlMetrics.chipMinHeight;
    final summary = listeningDurationText(i18n, selected.duration);
    final styles = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: isWindows ? AppSpacing.xxs : 0,
      children: [
        for (final style in ListeningChartStyle.values)
          placeholderFor(
            Semantics(
              selected: widget.style == style,
              child: IconButton(
                key: ValueKey('listening-style-${style.name}'),
                tooltip: i18n.tr('my_chart_style_${style.name}'),
                onPressed: widget.onStyleChanged == null
                    ? null
                    : () => widget.onStyleChanged!(style),
                style: appCompactIconButtonStyle(
                  size: 36,
                  tapTargetSize: isWindows
                      ? MaterialTapTargetSize.shrinkWrap
                      : MaterialTapTargetSize.padded,
                  backgroundColor: widget.style == style
                      ? colors.secondaryContainer
                      : Colors.transparent,
                  foregroundColor: widget.style == style
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                ),
                icon: Icon(
                  style == ListeningChartStyle.bar
                      ? Icons.bar_chart_rounded
                      : Icons.grid_view_rounded,
                ),
              ),
            ),
            width: 36,
            height: 36,
            alignment: Alignment.center,
          ),
      ],
    );
    final plotHeight =
        _BarListeningChartState.barPlotHeightFor(context, labelStyle) +
        8 +
        labelHeight.ceilToDouble();
    final plot = SizedBox(
      key: const ValueKey('listening-chart-bars'),
      height: plotHeight,
      child: AnimatedSwitcher(
        duration: disableAnimations ? Duration.zero : kAppFadeDuration,
        switchInCurve: kAppFadeCurve,
        switchOutCurve: kAppFadeCurve,
        layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: [
            for (final child in previous)
              ExcludeFocus(
                child: ExcludeSemantics(child: IgnorePointer(child: child)),
              ),
            ?current,
          ],
        ),
        child: WindowsHorizontalWheelScroll(
          key: ValueKey((chartStyle, interval)),
          // Each fading chart owns its scroll position, including rapid
          // reversals while an older instance is still fading out.
          builder: (controller) {
            if (_interval == interval && widget.style == chartStyle) {
              _scrollController = controller;
            }
            return ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: PointerDeviceKind.values.toSet(),
                scrollbars: false,
              ),
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final monthHeaderHeight =
                      labelHeight.ceilToDouble() + AppSpacing.micro;
                  final showWeekdayAxis =
                      heatmap && !skeleton && interval == ListeningInterval.day;
                  final listWidth = showWeekdayAxis
                      ? math.max(1.0, constraints.maxWidth - 20)
                      : constraints.maxWidth;
                  final cellSize = math.max(
                    4.0,
                    math.min(
                      listWidth,
                      (constraints.maxHeight -
                              monthHeaderHeight -
                              _heatmapGap * (_heatmapRows - 1)) /
                          _heatmapRows,
                    ),
                  );
                  var itemExtent = _barExtent(constraints.maxWidth);
                  var itemCount = periods.length;
                  if (heatmap) {
                    final visibleColumns = math.max(
                      1,
                      ((listWidth + _heatmapGap) / (cellSize + _heatmapGap))
                          .floor(),
                    );
                    itemExtent = listWidth / visibleColumns;
                    itemCount = math.max(
                      visibleColumns,
                      (periods.length + _heatmapRows - 1) ~/ _heatmapRows,
                    );
                    if (identical(_scrollController, controller)) {
                      _heatmapExtent = itemExtent;
                      _heatmapColumnCount = itemCount;
                    }
                    final heatmapHeaders = buildHeatmapHeaders(itemCount);
                    final heatmapList = ListView.builder(
                      key: ValueKey('listening-chart-${chartStyle.name}'),
                      controller: controller,
                      reverse: true,
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.zero,
                      itemExtent: itemExtent,
                      itemCount: itemCount,
                      itemBuilder: (context, index) => heatmapColumn(
                        index,
                        cellSize,
                        itemExtent,
                        monthHeaderHeight,
                        itemCount,
                        heatmapHeaders,
                      ),
                    );
                    if (!showWeekdayAxis) return heatmapList;
                    return Row(
                      children: [
                        heatmapWeekdayAxis(cellSize, monthHeaderHeight),
                        Expanded(child: heatmapList),
                      ],
                    );
                  }

                  return _BarListeningChart(
                    listKey: ValueKey('listening-chart-${chartStyle.name}'),
                    controller: controller,
                    periods: periods,
                    itemExtent: itemExtent,
                    viewportWidth: constraints.maxWidth,
                    skeleton: skeleton,
                    fallbackMaximum: maximum,
                    selectedStart: selected.start,
                    disableAnimations: disableAnimations,
                    labelHeight: labelHeight,
                    labelStyle: labelStyle,
                    colors: colors,
                    labelFor: label,
                    i18n: i18n,
                    wrapPeriod: selectablePeriod,
                    wrapPlaceholder: (child) => placeholderFor(
                      child,
                      width: 30,
                      height: 12,
                      alignment: Alignment.center,
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
    final leading = widget.leading;
    final chart = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, headerBox) => Row(
            children: [
              Expanded(
                child: placeholderFor(
                  FittedBox(
                    alignment: AlignmentDirectional.centerStart,
                    fit: BoxFit.scaleDown,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          for (final token in RegExp(
                            r'\d+|[^\d]+',
                          ).allMatches(summary))
                            TextSpan(
                              text: token[0],
                              style: int.tryParse(token[0]!) == null
                                  ? theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    )
                                  : theme.textTheme.headlineSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                            ),
                        ],
                      ),
                      key: const ValueKey('listening-duration'),
                      maxLines: 1,
                    ),
                  ),
                  height: 26,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.max(120.0, headerBox.maxWidth * 0.65),
                ),
                child: placeholderFor(
                  AppLabelledButton(
                    TextButton.icon,
                    key: const ValueKey('listening-date-selector'),
                    onPressed: () => _selectDate(periods, selected),
                    style:
                        appCompactTextButtonStyle(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                            vertical: AppSpacing.tight,
                          ),
                          minHeight: dateVisualHeight,
                          tapTargetSize: isWindows
                              ? MaterialTapTargetSize.shrinkWrap
                              : MaterialTapTargetSize.padded,
                          foregroundColor: colors.onSurfaceVariant,
                          textStyle: theme.textTheme.bodySmall,
                        ).copyWith(
                          visualDensity: VisualDensity.standard,
                          alignment: AlignmentDirectional.centerEnd,
                        ),
                    icon: const Icon(Icons.calendar_month_rounded, size: 16),
                    label: Text(
                      interval == ListeningInterval.day
                          ? range(selected)
                          : '${localizations.formatShortDate(selected.start)} – ${localizations.formatShortDate(DateUtils.addDaysToDate(selected.end, -1))}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                    ),
                  ),
                  width: 132,
                  height: dateVisualHeight,
                  alignment: Alignment.centerRight,
                ),
              ),
            ],
          ),
        ),
        if (isWindows) const SizedBox(height: AppSpacing.micro),
        if (leading == null)
          plot
        else
          LayoutBuilder(
            builder: (context, plotBox) {
              final compact = plotBox.maxWidth < 360;
              final leadingWidth = compact
                  ? (plotBox.maxWidth * 0.28).clamp(72.0, 96.0)
                  : (plotBox.maxWidth * 0.24).clamp(88.0, 112.0);
              final gap = compact ? AppSpacing.xs : AppSpacing.sm;
              return Row(
                children: [
                  SizedBox(width: leadingWidth, child: leading),
                  Container(
                    width: 1,
                    height: math.max(0.0, plotHeight - 12),
                    margin: EdgeInsets.symmetric(horizontal: gap),
                    color: colors.outlineVariant.withValues(alpha: 0.4),
                  ),
                  Expanded(child: plot),
                ],
              );
            },
          ),
        const SizedBox(height: AppSpacing.micro),
        SizedBox(
          width: double.infinity,
          child: _ListeningChartFooter(
            intervals: HorizontalEdgeFadeScroll(
              builder: (controller) => SingleChildScrollView(
                key: const ValueKey('listening-chart-intervals'),
                controller: controller,
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 8,
                  children: [
                    for (final interval in ListeningInterval.values)
                      placeholderFor(
                        appNoPointerInkTheme(
                          context: context,
                          androidPressHighlight: true,
                          child: ChoiceChip(
                            mouseCursor: WidgetStateMouseCursor.clickable,
                            showCheckmark: false,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            padding: AppControlMetrics.chipPadding,
                            labelPadding: EdgeInsets.zero,
                            label: Text(
                              i18n.tr('my_interval_${interval.name}'),
                            ),
                            selected: _interval == interval,
                            onSelected: (_) {
                              if (_interval != interval) {
                                AppInteractionFeedback.trigger(
                                  AppInteractionFeedbackType.selection,
                                );
                              }
                              setState(() => _interval = interval);
                              _revealSelection();
                            },
                          ),
                        ),
                        radius: AppDesignTokens.of(context).radiusSmall,
                        height: 32,
                        alignment: Alignment.center,
                      ),
                  ],
                ),
              ),
            ),
            legend: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: heatmap ? 1.0 : 0.0),
              duration: disableAnimations ? Duration.zero : kAppFadeDuration,
              curve: kAppFadeCurve,
              builder: (context, factor, child) {
                if (factor == 0 && !heatmap) {
                  return const SizedBox.shrink();
                }
                return ClipRect(
                  child: Align(
                    alignment: Alignment.centerRight,
                    widthFactor: factor,
                    heightFactor: factor,
                    child: factor >= 1.0
                        ? child
                        : Opacity(opacity: factor, child: child),
                  ),
                );
              },
              child: placeholderFor(
                heatmapLegend(),
                width: 120,
                height: 12,
                alignment: Alignment.centerRight,
              ),
            ),
          ),
        ),
      ],
    );
    return widget.builder(styles, chart);
  }
}

class _ListeningChartFooter extends MultiChildRenderObjectWidget {
  _ListeningChartFooter({required Widget intervals, required Widget legend})
    : super(children: [intervals, legend]);

  @override
  RenderWrap createRenderObject(BuildContext context) =>
      _RenderListeningChartFooter(Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, RenderWrap renderObject) {
    renderObject.textDirection = Directionality.of(context);
  }
}

class _RenderListeningChartFooter extends RenderWrap {
  _RenderListeningChartFooter(TextDirection direction)
    : super(
        textDirection: direction,
        runSpacing: AppSpacing.tight,
        crossAxisAlignment: WrapCrossAlignment.center,
      );

  @override
  void performLayout() {
    super.performLayout();
    // The interval buttons start each run at the leading edge; only the legend moves.
    final legend = lastChild!;
    final data = legend.parentData! as WrapParentData;
    data.offset = Offset(
      textDirection == TextDirection.rtl ? 0 : size.width - legend.size.width,
      data.offset.dy,
    );
  }
}

class _BarListeningChart extends StatefulWidget {
  const _BarListeningChart({
    required this.listKey,
    required this.controller,
    required this.periods,
    required this.itemExtent,
    required this.viewportWidth,
    required this.skeleton,
    required this.fallbackMaximum,
    required this.selectedStart,
    required this.disableAnimations,
    required this.labelHeight,
    required this.labelStyle,
    required this.colors,
    required this.labelFor,
    required this.i18n,
    required this.wrapPeriod,
    required this.wrapPlaceholder,
  });

  final AppLanguageProvider i18n;
  final Key listKey;
  final ScrollController controller;
  final List<ListeningPeriod> periods;
  final double itemExtent;
  final double viewportWidth;
  final bool skeleton;
  final int fallbackMaximum;
  final DateTime selectedStart;
  final bool disableAnimations;
  final double labelHeight;
  final TextStyle labelStyle;
  final ColorScheme colors;
  final String Function(ListeningPeriod period) labelFor;
  final Widget Function(ListeningPeriod period, Widget child) wrapPeriod;
  final Widget Function(Widget child) wrapPlaceholder;

  @override
  State<_BarListeningChart> createState() => _BarListeningChartState();
}

class _BarListeningChartState extends State<_BarListeningChart>
    with SingleTickerProviderStateMixin {
  static const double _barMaxHeight = 124.0;
  static const Duration _barHeightTransitionDuration = Duration(
    milliseconds: 140,
  );

  static double axisHeaderHeightFor(
    BuildContext context,
    TextStyle labelStyle,
  ) {
    final fontSize = labelStyle.fontSize ?? 12.0;
    final lineHeight = labelStyle.height ?? 1.2;
    final scaled =
        MediaQuery.textScalerOf(context).scale(fontSize) * lineHeight;
    return (scaled + 4.0).clamp(20.0, 56.0);
  }

  static double barPlotHeightFor(BuildContext context, TextStyle labelStyle) =>
      _barMaxHeight + axisHeaderHeightFor(context, labelStyle);

  final _axisMaximum = ValueNotifier<int>(0);
  final _bars = <_ChartBarState>{};
  late final AnimationController _resize;
  late final _progress = _resize.drive(CurveTween(curve: Curves.easeOutCubic));
  ValueNotifier<bool>? _scrollingNotifier;

  @override
  void initState() {
    super.initState();
    _resize = AnimationController(
      vsync: this,
      duration: _barHeightTransitionDuration,
      value: 1,
    );
    _axisMaximum.value = _computeWindowMax();
    widget.controller.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(covariant _BarListeningChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleScroll);
      _detachScrollingListener();
      widget.controller.addListener(_handleScroll);
    }
    _refreshBars();
  }

  double _axisHeaderHeight = 20.0;

  double get _barPlotHeight => _barMaxHeight + _axisHeaderHeight;

  double _heightFor(int index) {
    final periods = widget.periods;
    if (index >= periods.length) return 2;
    final ms = periods[periods.length - index - 1].duration.inMilliseconds;
    return math.max(2, _barMaxHeight * ms / math.max(1, _axisMaximum.value));
  }

  void _refreshBars() {
    _axisMaximum.value = _computeWindowMax();
    if (widget.skeleton || widget.disableAnimations) {
      for (final bar in _bars) {
        bar.snap();
      }
      _resize.value = 1;
      return;
    }
    if (!_bars.any((bar) => bar.target != _heightFor(bar.widget.index))) {
      return;
    }
    // Sample all mounted columns before resetting the shared clock. A second
    // scroll or data update can arrive partway through the previous resize.
    final progress = _progress.value;
    for (final bar in _bars) {
      bar.retarget(progress);
    }
    _resize.forward(from: 0);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleScroll);
    _detachScrollingListener();
    _resize.dispose();
    _axisMaximum.dispose();
    super.dispose();
  }

  void _detachScrollingListener() {
    _scrollingNotifier?.removeListener(_handleScrollingChanged);
    _scrollingNotifier = null;
  }

  void _ensureScrollingListener() {
    if (!widget.controller.hasClients) return;
    final notifier = widget.controller.position.isScrollingNotifier;
    if (identical(_scrollingNotifier, notifier)) return;
    _detachScrollingListener();
    _scrollingNotifier = notifier;
    notifier.addListener(_handleScrollingChanged);
  }

  void _handleScrollingChanged() {
    if (_scrollingNotifier?.value == true || !mounted || widget.skeleton) {
      return;
    }
    _refreshBars();
  }

  void _handleScroll() {
    if (widget.skeleton) return;
    _ensureScrollingListener();
    if (_scrollingNotifier?.value == true) return;
    _refreshBars();
  }

  int _computeWindowMax() {
    if (widget.skeleton) return widget.fallbackMaximum;
    final periods = widget.periods;
    if (periods.isEmpty) return 0;
    final offset = widget.controller.hasClients
        ? widget.controller.offset
        : 0.0;
    final firstReversed = (offset / widget.itemExtent).floor().clamp(
      0,
      periods.length - 1,
    );
    final lastReversed = ((offset + widget.viewportWidth) / widget.itemExtent)
        .ceil()
        .clamp(0, periods.length - 1);
    final startIdx = (periods.length - 1 - lastReversed).clamp(
      0,
      periods.length - 1,
    );
    final endIdx = (periods.length - 1 - firstReversed).clamp(
      0,
      periods.length - 1,
    );
    var windowMax = 0;
    for (var i = startIdx; i <= endIdx; i++) {
      final ms = periods[i].duration.inMilliseconds;
      if (ms > windowMax) windowMax = ms;
    }
    return windowMax;
  }

  @override
  Widget build(BuildContext context) {
    final nextAxisHeaderHeight = axisHeaderHeightFor(
      context,
      widget.labelStyle,
    );
    if (_axisHeaderHeight != nextAxisHeaderHeight) {
      _axisHeaderHeight = nextAxisHeaderHeight;
      for (final bar in _bars) {
        bar.snap();
      }
    }
    final periods = widget.periods;
    final colors = widget.colors;
    // Darkening a fully saturated pastel can turn it into a vivid warning red.
    final accent = HSLColor.fromColor(colors.primary);
    final activeColor = appReadableAccentColor(
      accent.withSaturation(math.min(accent.saturation, 0.38)).toColor(),
      colors.primaryContainer,
      minContrast: 2.5,
    );
    return Stack(
      children: [
        if (!widget.skeleton)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: _barPlotHeight,
            child: IgnorePointer(
              child: ValueListenableBuilder<int>(
                valueListenable: _axisMaximum,
                builder: (context, windowMaxMs, _) {
                  final lineColor = colors.outlineVariant.withValues(
                    alpha: 0.35,
                  );
                  if (windowMaxMs <= 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: _axisHeaderHeight,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: Container(height: 1, color: lineColor),
                          ),
                        ),
                        Expanded(
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                              ),
                              child: Text(
                                widget.i18n.tr('listening_chart_empty'),
                                key: const ValueKey('listening-chart-empty'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: widget.labelStyle.copyWith(
                                  color: colors.onSurfaceVariant.withValues(
                                    alpha: 0.72,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }
                  final midLineColor = colors.outlineVariant.withValues(
                    alpha: 0.20,
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: _axisHeaderHeight,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Text(
                                key: const ValueKey(
                                  'listening-chart-window-max',
                                ),
                                _compactAxisDuration(
                                  widget.i18n,
                                  Duration(milliseconds: windowMaxMs),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: widget.labelStyle.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(height: AppSpacing.micro),
                            Container(height: 1, color: lineColor),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Center(
                          child: Container(height: 1, color: midLineColor),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ListView.builder(
          key: widget.listKey,
          controller: widget.controller,
          reverse: true,
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.zero,
          itemExtent: widget.itemExtent,
          itemCount: periods.length,
          itemBuilder: (context, index) {
            final period = periods[periods.length - index - 1];
            final active = widget.selectedStart == period.start;
            return widget.wrapPeriod(
              period,
              AppButtonPointerRegion(
                builder: (context, states) => Column(
                  children: [
                    SizedBox(
                      height: _barPlotHeight,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: widget.skeleton
                            ? ShimmerContainer(
                                width: 18,
                                height: 28.0 + (index % 4) * 30,
                                borderRadius: AppDesignTokens.of(
                                  context,
                                ).radiusMicro,
                              )
                            : _ChartBar(
                                chart: this,
                                index: index,
                                child: _BarFill(
                                  selected: active,
                                  pointerStates: states,
                                  color: colors.primaryContainer,
                                  activeColor: activeColor,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.tight),
                    SizedBox(
                      height:
                          widget.labelHeight.ceilToDouble() + AppSpacing.micro,
                      child: widget.wrapPlaceholder(
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            widget.labelFor(period),
                            maxLines: 1,
                            style: active
                                ? widget.labelStyle.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w600,
                                  )
                                : widget.labelStyle,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Only mounted bars participate. The outer slot stays fixed, while the
/// pointer region remains exactly the size of the visible column.
class _ChartBar extends StatefulWidget {
  const _ChartBar({
    required this.chart,
    required this.index,
    required this.child,
  });
  final _BarListeningChartState chart;
  final int index;
  final Widget child;

  @override
  State<_ChartBar> createState() => _ChartBarState();
}

class _ChartBarState extends State<_ChartBar> {
  late double _from;
  late double target;

  @override
  void initState() {
    super.initState();
    widget.chart._bars.add(this);
    snap();
  }

  @override
  void didUpdateWidget(_ChartBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chart != widget.chart) {
      oldWidget.chart._bars.remove(this);
      widget.chart._bars.add(this);
    }
    if (oldWidget.index != widget.index || oldWidget.chart != widget.chart) {
      snap();
    }
  }

  void snap() => _from = target = widget.chart._heightFor(widget.index);

  double heightAt(double t) => _from + (target - _from) * t;

  void retarget(double progress) {
    _from = heightAt(progress);
    target = widget.chart._heightFor(widget.index);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 18,
    height: widget.chart._barPlotHeight,
    child: CustomSingleChildLayout(
      delegate: _BarHeightLayout(this, widget.chart._progress),
      child: widget.child,
    ),
  );

  @override
  void dispose() {
    widget.chart._bars.remove(this);
    super.dispose();
  }
}

class _BarHeightLayout extends SingleChildLayoutDelegate {
  _BarHeightLayout(this.bar, this.progress) : super(relayout: progress);

  final _ChartBarState bar;
  final Animation<double> progress;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxBarHeight = math.min(
      constraints.maxHeight,
      _BarListeningChartState._barMaxHeight,
    );
    return BoxConstraints.tightFor(
      width: constraints.maxWidth,
      height: math.min(maxBarHeight, bar.heightAt(progress.value)),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset(0, size.height - childSize.height);

  @override
  bool shouldRelayout(_BarHeightLayout oldDelegate) =>
      oldDelegate.bar != bar || oldDelegate.progress != progress;
}

class _BarFill extends StatelessWidget {
  const _BarFill({
    required this.selected,
    required this.pointerStates,
    required this.color,
    required this.activeColor,
  });

  final bool selected;
  final ValueListenable<Set<WidgetState>> pointerStates;
  final Color color;
  final Color activeColor;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<Set<WidgetState>>(
        valueListenable: pointerStates,
        builder: (context, value, _) {
          final active =
              selected ||
              value.contains(WidgetState.pressed) ||
              value.contains(WidgetState.hovered);
          return DecoratedBox(
            decoration: BoxDecoration(
              color: active ? activeColor : color,
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(AppDesignTokens.of(context).radiusMicro),
              ),
            ),
          );
        },
      );
}

class _HeatmapPeriodCell extends StatefulWidget {
  const _HeatmapPeriodCell({
    required this.periodKey,
    required this.description,
    required this.selected,
    required this.fillColor,
    required this.borderColor,
    required this.onTap,
  });

  final Key periodKey;
  final String description;
  final bool selected;
  final Color fillColor;
  final Color borderColor;
  final VoidCallback onTap;

  @override
  State<_HeatmapPeriodCell> createState() => _HeatmapPeriodCellState();
}

class _HeatmapPeriodCellState extends State<_HeatmapPeriodCell> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    return Tooltip(
      message: widget.description,
      child: Semantics(
        label: widget.description,
        selected: widget.selected,
        button: true,
        child: InkWell(
          key: widget.periodKey,
          mouseCursor: WidgetStateMouseCursor.clickable,
          onTap: widget.onTap,
          onFocusChange: isWindows
              ? (value) => setState(() => _focused = value)
              : null,
          onHover: (hovering) {
            if (_hovered != hovering) setState(() => _hovered = hovering);
          },
          borderRadius: BorderRadius.circular(
            AppDesignTokens.of(context).radiusMicro,
          ),
          child: ExcludeSemantics(
            child: Container(
              decoration: BoxDecoration(
                color: widget.fillColor,
                borderRadius: BorderRadius.circular(
                  AppDesignTokens.of(context).radiusMicro,
                ),
                border: isWindows && _focused
                    ? Border.all(color: theme.colorScheme.primary, width: 2)
                    : widget.selected || _hovered
                    ? Border.all(color: widget.borderColor, width: 1.5)
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
