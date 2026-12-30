import 'dart:async';

import 'package:flutter/material.dart';

import '../media/time_text_formatters.dart';
import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_buttons.dart';
import 'app_dialog.dart';
import 'app_entry_ink_well.dart';
import 'app_feedback.dart';
import 'app_transitions.dart';
import 'interaction_effects.dart';
import 'unified_popup_menu.dart';
import 'windows_smooth_scroll_controller.dart';

/// Opens a compact, themed single-date picker dialog matching [AppDialog].
Future<DateTime?> showAppDatePickerDialog({
  required BuildContext context,
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  String? title,
  String? cancelLabel,
  String? confirmLabel,
}) {
  return showAppDialog<DateTime>(
    context: context,
    builder: (_) => AppDatePickerDialog.single(
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
      title: title,
      cancelLabel: cancelLabel,
      confirmLabel: confirmLabel,
    ),
  );
}

/// Opens a compact, themed date-range picker dialog matching [AppDialog].
Future<DateTimeRange?> showAppDateRangePickerDialog({
  required BuildContext context,
  required DateTime firstDate,
  required DateTime lastDate,
  DateTimeRange? initialRange,
  String? title,
  String? cancelLabel,
  String? confirmLabel,
}) {
  return showAppDialog<DateTimeRange>(
    context: context,
    builder: (_) => AppDatePickerDialog.range(
      firstDate: firstDate,
      lastDate: lastDate,
      initialRange: initialRange,
      title: title,
      cancelLabel: cancelLabel,
      confirmLabel: confirmLabel,
    ),
  );
}

class AppDatePickerDialog extends StatefulWidget {
  const AppDatePickerDialog.single({
    super.key,
    required DateTime this.initialDate,
    required this.firstDate,
    required this.lastDate,
    this.title,
    this.cancelLabel,
    this.confirmLabel,
  }) : _isRange = false,
       initialRange = null;

  const AppDatePickerDialog.range({
    super.key,
    required this.firstDate,
    required this.lastDate,
    this.initialRange,
    this.title,
    this.cancelLabel,
    this.confirmLabel,
  }) : _isRange = true,
       initialDate = null;

  final bool _isRange;
  final DateTime? initialDate;
  final DateTimeRange? initialRange;
  final DateTime firstDate;
  final DateTime lastDate;
  final String? title;
  final String? cancelLabel;
  final String? confirmLabel;

  @override
  State<AppDatePickerDialog> createState() => _AppDatePickerDialogState();
}

class _AppDatePickerDialogState extends State<AppDatePickerDialog> {
  static final RegExp _isoDatePattern = RegExp(
    r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$',
  );

  late final DateTime _firstDate = DateUtils.dateOnly(widget.firstDate);
  late final DateTime _lastDate = DateUtils.dateOnly(widget.lastDate);
  late DateTime _displayedMonth;
  DateTime? _start;
  DateTime? _end;
  bool _pickingYear = false;
  bool _inputMode = false;
  TextEditingController? _inputController;
  String? _inputError;

  @override
  void initState() {
    super.initState();
    if (_lastDate.isBefore(_firstDate)) {
      throw ArgumentError(
        'lastDate ($_lastDate) must not precede firstDate ($_firstDate).',
      );
    }
    if (widget._isRange) {
      final initial = widget.initialRange;
      if (initial != null) {
        _start = _clampDate(DateUtils.dateOnly(initial.start));
        _end = _clampDate(DateUtils.dateOnly(initial.end));
        if (_end!.isBefore(_start!)) {
          final swap = _start;
          _start = _end;
          _end = swap;
        }
      }
      final anchor = _end ?? _start ?? _lastDate;
      _displayedMonth = DateTime(anchor.year, anchor.month);
    } else {
      final selected = _clampDate(DateUtils.dateOnly(widget.initialDate!));
      _start = selected;
      _end = selected;
      _displayedMonth = DateTime(selected.year, selected.month);
    }
  }

  @override
  void dispose() {
    _inputController?.dispose();
    super.dispose();
  }

  DateTime _clampDate(DateTime date) {
    if (date.isBefore(_firstDate)) return _firstDate;
    if (date.isAfter(_lastDate)) return _lastDate;
    return date;
  }

  bool get _canGoPreviousMonth =>
      _displayedMonth.year > _firstDate.year ||
      (_displayedMonth.year == _firstDate.year &&
          _displayedMonth.month > _firstDate.month);

  bool get _canGoNextMonth =>
      _displayedMonth.year < _lastDate.year ||
      (_displayedMonth.year == _lastDate.year &&
          _displayedMonth.month < _lastDate.month);

  void _stepMonth(int delta) {
    final next = DateTime(_displayedMonth.year, _displayedMonth.month + delta);
    final minMonth = DateTime(_firstDate.year, _firstDate.month);
    final maxMonth = DateTime(_lastDate.year, _lastDate.month);
    if (next.isBefore(minMonth) || next.isAfter(maxMonth)) return;
    setState(() => _displayedMonth = next);
  }

  void _selectDay(DateTime day) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      if (!widget._isRange) {
        _start = day;
        _end = day;
        return;
      }
      if (_start == null || _end != null) {
        _start = day;
        _end = null;
      } else if (day.isBefore(_start!)) {
        _start = day;
      } else {
        _end = day;
      }
    });
  }

  void _selectYear(int year) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    var month = _displayedMonth.month;
    if (year == _firstDate.year && month < _firstDate.month) {
      month = _firstDate.month;
    } else if (year == _lastDate.year && month > _lastDate.month) {
      month = _lastDate.month;
    }
    setState(() {
      _displayedMonth = DateTime(year, month);
      _pickingYear = false;
    });
  }

  DateTime? _parseInputDate(String raw, MaterialLocalizations l10n) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final compact = l10n.parseCompactDate(trimmed);
    if (compact != null) return DateUtils.dateOnly(compact);
    final isoMatch = _isoDatePattern.firstMatch(trimmed);
    if (isoMatch == null) return null;
    final y = int.tryParse(isoMatch.group(1)!);
    final m = int.tryParse(isoMatch.group(2)!);
    final d = int.tryParse(isoMatch.group(3)!);
    if (y == null || m == null || d == null || m < 1 || m > 12 || d < 1) {
      return null;
    }
    if (d > DateUtils.getDaysInMonth(y, m)) return null;
    return DateTime(y, m, d);
  }

  void _toggleInputMode(MaterialLocalizations l10n) {
    setState(() {
      _inputMode = !_inputMode;
      _pickingYear = false;
      _inputError = null;
      if (_inputMode) {
        final seed = _start ?? _lastDate;
        final text = l10n.formatCompactDate(seed);
        _inputController ??= TextEditingController();
        _inputController!.text = text;
      } else if (_inputController != null) {
        final parsed = _parseInputDate(_inputController!.text, l10n);
        if (parsed != null &&
            !parsed.isBefore(_firstDate) &&
            !parsed.isAfter(_lastDate)) {
          _start = parsed;
          _end = parsed;
          _displayedMonth = DateTime(parsed.year, parsed.month);
        }
      }
    });
  }

  void _confirm(MaterialLocalizations l10n) {
    if (!widget._isRange && _inputMode) {
      final text = _inputController?.text ?? '';
      final parsed = _parseInputDate(text, l10n);
      if (parsed == null) {
        setState(() => _inputError = l10n.invalidDateFormatLabel);
        return;
      }
      if (parsed.isBefore(_firstDate) || parsed.isAfter(_lastDate)) {
        setState(() => _inputError = l10n.dateOutOfRangeLabel);
        return;
      }
      AppMenuHandle.dismissOf(context, parsed);
      return;
    }
    final start = _start;
    if (start == null) return;
    if (!widget._isRange) {
      AppMenuHandle.dismissOf(context, start);
      return;
    }
    final end = _end ?? start;
    AppMenuHandle.dismissOf(context, DateTimeRange(start: start, end: end));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final l10n = MaterialLocalizations.of(context);
    final today = DateUtils.dateOnly(DateTime.now());
    final switchDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppInteractionEffects.of(context).menuSwitchEnterDuration;

    final resolvedTitle =
        widget.title ??
        (widget._isRange
            ? l10n.dateRangePickerHelpText
            : l10n.datePickerHelpText);
    final resolvedCancel = widget.cancelLabel ?? l10n.cancelButtonLabel;
    final resolvedConfirm = widget.confirmLabel ?? l10n.okButtonLabel;

    final body = _inputMode
        ? KeyedSubtree(
            key: const ValueKey('app_date_picker_input'),
            child: TextFormField(
              contextMenuBuilder: buildAppEditableTextMenu,
              controller: _inputController,
              autofocus: true,
              keyboardType: TextInputType.datetime,
              textInputAction: TextInputAction.done,
              onChanged: (_) {
                if (_inputError != null) setState(() => _inputError = null);
              },
              onFieldSubmitted: (_) => _confirm(l10n),
              decoration: InputDecoration(
                labelText: l10n.dateInputLabel,
                hintText: l10n.dateHelpText,
                errorText: _inputError,
              ),
            ),
          )
        : Column(
            key: const ValueKey('app_date_picker_calendar'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget._isRange) ...[
                _buildRangeSummary(context, theme, cs, tokens, l10n),
                SizedBox(
                  height: theme.platform == TargetPlatform.android
                      ? AppSpacing.xxs
                      : AppSpacing.sm,
                ),
              ],
              _buildMonthHeader(context, theme, cs, tokens, l10n),
              if (theme.platform != TargetPlatform.android)
                const SizedBox(height: AppSpacing.xs),
              AnimatedSize(
                clipBehavior: Clip.none,
                duration: switchDuration,
                curve: kAppFadeCurve,
                child: AnimatedSwitcher(
                  duration: switchDuration,
                  switchInCurve: kAppFadeCurve,
                  switchOutCurve: kAppFadeCurve,
                  layoutBuilder: _switcherLayoutBuilder,
                  transitionBuilder: (child, animation) =>
                      AppFadeTransition(opacity: animation, child: child),
                  child: _pickingYear
                      ? _buildYearGrid(context, cs)
                      : _buildMonthGrid(context, cs, l10n, today),
                ),
              ),
            ],
          );

    return AppDialog(
      title: resolvedTitle,
      icon: widget._isRange
          ? Icons.date_range_rounded
          : Icons.calendar_today_rounded,
      trailing: widget._isRange
          ? null
          : IconButton(
              style: appCompactIconButtonStyle(
                size: 36,
                platform: theme.platform,
              ),
              tooltip: _inputMode
                  ? l10n.calendarModeButtonLabel
                  : l10n.inputDateModeButtonLabel,
              onPressed: () => _toggleInputMode(l10n),
              icon: Icon(
                _inputMode ? Icons.calendar_today_rounded : Icons.edit_outlined,
              ),
            ),
      scrollable: true,
      content: AnimatedSize(
        clipBehavior: Clip.none,
        duration: switchDuration,
        curve: kAppFadeCurve,
        child: AnimatedSwitcher(
          duration: switchDuration,
          switchInCurve: kAppFadeCurve,
          switchOutCurve: kAppFadeCurve,
          layoutBuilder: _switcherLayoutBuilder,
          transitionBuilder: (child, animation) =>
              AppFadeTransition(opacity: animation, child: child),
          child: body,
        ),
      ),
      actions: AppDialogActions(
        children: [
          AppSecondaryButton(
            onPressed: () => AppMenuHandle.dismissOf(context),
            label: resolvedCancel,
          ),
          AppPrimaryButton(
            onPressed: (_inputMode || _start != null)
                ? () => _confirm(l10n)
                : null,
            label: resolvedConfirm,
          ),
        ],
      ),
    );
  }

  Widget _switcherLayoutBuilder(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) {
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        for (final child in previousChildren)
          Align(
            key: child.key,
            alignment: Alignment.topCenter,
            widthFactor: 0,
            heightFactor: 0,
            child: buildAppPageActivity(
              child,
              interactive: false,
              tickersEnabled: true,
            ),
          ),
        ?currentChild,
      ],
    );
  }

  Widget _buildRangeSummary(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    AppDesignTokens tokens,
    MaterialLocalizations l10n,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(tokens.radiusCard),
        border: Border.all(color: appOverlayBorderColor(cs, tokens)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _start == null
                  ? l10n.dateRangeStartLabel
                  : formatDateYmd(_start!),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontWeight: _start != null ? FontWeight.w600 : FontWeight.w400,
                color: _start != null ? cs.onSurface : cs.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            child: Icon(
              Icons.arrow_forward_rounded,
              size: 16,
              color: cs.onSurfaceVariant,
            ),
          ),
          Expanded(
            child: Text(
              _end == null ? l10n.dateRangeEndLabel : formatDateYmd(_end!),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontWeight: _end != null ? FontWeight.w600 : FontWeight.w400,
                color: _end != null ? cs.onSurface : cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonthHeader(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    AppDesignTokens tokens,
    MaterialLocalizations l10n,
  ) {
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: AppEntryInkWell(
              borderRadius: BorderRadius.circular(tokens.radiusSmall),
              onTap: () => setState(() => _pickingYear = !_pickingYear),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                  vertical: AppSpacing.tight,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        l10n.formatMonthYear(_displayedMonth),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    Icon(
                      _pickingYear
                          ? Icons.arrow_drop_up_rounded
                          : Icons.arrow_drop_down_rounded,
                      size: 20,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!_pickingYear) ...[
          const SizedBox(width: AppSpacing.xs),
          IconButton(
            style: appCompactIconButtonStyle(
              size: 36,
              platform: theme.platform,
            ),
            tooltip: l10n.previousMonthTooltip,
            onPressed: _canGoPreviousMonth ? () => _stepMonth(-1) : null,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          if (theme.platform != TargetPlatform.android)
            const SizedBox(width: AppSpacing.micro),
          IconButton(
            style: appCompactIconButtonStyle(
              size: 36,
              platform: theme.platform,
            ),
            tooltip: l10n.nextMonthTooltip,
            onPressed: _canGoNextMonth ? () => _stepMonth(1) : null,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ],
    );
  }

  Widget _buildYearGrid(BuildContext context, ColorScheme cs) {
    return _DatePickerYearGrid(
      key: const ValueKey('app_date_picker_years'),
      firstYear: _firstDate.year,
      lastYear: _lastDate.year,
      selectedYear: _displayedMonth.year,
      colorScheme: cs,
      onSelectYear: _selectYear,
    );
  }

  Widget _buildMonthGrid(
    BuildContext context,
    ColorScheme cs,
    MaterialLocalizations l10n,
    DateTime today,
  ) {
    final year = _displayedMonth.year;
    final month = _displayedMonth.month;
    final daysInMonth = DateUtils.getDaysInMonth(year, month);
    final leadingEmpty = DateUtils.firstDayOffset(year, month, l10n);
    final totalCells = ((leadingEmpty + daysInMonth + 6) ~/ 7) * 7;
    final rowCount = totalCells ~/ 7;
    final firstDayOfWeek = l10n.firstDayOfWeekIndex;
    final weekdayLabels = [
      for (var i = 0; i < 7; i++) l10n.narrowWeekdays[(firstDayOfWeek + i) % 7],
    ];
    final rangeBandColor = cs.primary.withValues(
      alpha: cs.brightness == Brightness.dark ? 0.22 : 0.14,
    );
    final hasRangeSpan =
        widget._isRange &&
        _start != null &&
        _end != null &&
        !DateUtils.isSameDay(_start, _end);

    return Column(
      key: ValueKey('app_date_picker_month_${year}_$month'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (final label in weekdayLabels)
              Expanded(
                child: SizedBox(
                  height: 28,
                  child: Center(
                    child: Text(
                      label,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var row = 0; row < rowCount; row++)
          SizedBox(
            height: 40,
            child: Row(
              children: [
                for (var col = 0; col < 7; col++)
                  Expanded(
                    child: _buildDayCell(
                      context: context,
                      cs: cs,
                      dayNumber: row * 7 + col - leadingEmpty + 1,
                      daysInMonth: daysInMonth,
                      year: year,
                      month: month,
                      today: today,
                      rangeBandColor: rangeBandColor,
                      hasRangeSpan: hasRangeSpan,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDayCell({
    required BuildContext context,
    required ColorScheme cs,
    required int dayNumber,
    required int daysInMonth,
    required int year,
    required int month,
    required DateTime today,
    required Color rangeBandColor,
    required bool hasRangeSpan,
  }) {
    if (dayNumber < 1 || dayNumber > daysInMonth) {
      return const SizedBox.shrink();
    }
    final date = DateTime(year, month, dayNumber);
    final disabled = date.isBefore(_firstDate) || date.isAfter(_lastDate);
    final isStart = _start != null && DateUtils.isSameDay(date, _start);
    final isEnd = _end != null && DateUtils.isSameDay(date, _end);
    final isEndpoint = isStart || isEnd;
    final inRange =
        hasRangeSpan && date.isAfter(_start!) && date.isBefore(_end!);
    final isToday = DateUtils.isSameDay(date, today);

    Widget? band;
    if (inRange) {
      band = ColoredBox(color: rangeBandColor);
    } else if (hasRangeSpan && isStart) {
      band = Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FractionallySizedBox(
          widthFactor: 0.5,
          heightFactor: 1,
          child: ColoredBox(color: rangeBandColor),
        ),
      );
    } else if (hasRangeSpan && isEnd) {
      band = Align(
        alignment: AlignmentDirectional.centerStart,
        child: FractionallySizedBox(
          widthFactor: 0.5,
          heightFactor: 1,
          child: ColoredBox(color: rangeBandColor),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.micro),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ?band,
          Center(
            child: SizedBox.square(
              dimension: 36,
              child: Material(
                color: isEndpoint ? cs.primary : Colors.transparent,
                shape: CircleBorder(
                  side: isToday && !isEndpoint
                      ? BorderSide(color: cs.primary, width: 1.2)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: AppEntryInkWell(
                  customBorder: const CircleBorder(),
                  onTap: disabled ? null : () => _selectDay(date),
                  child: Center(
                    child: Text(
                      '$dayNumber',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        fontWeight: isEndpoint || isToday
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: disabled
                            ? cs.onSurface.withValues(alpha: 0.34)
                            : isEndpoint
                            ? cs.onPrimary
                            : isToday
                            ? cs.primary
                            : cs.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DatePickerYearGrid extends StatefulWidget {
  const _DatePickerYearGrid({
    super.key,
    required this.firstYear,
    required this.lastYear,
    required this.selectedYear,
    required this.colorScheme,
    required this.onSelectYear,
  });

  final int firstYear;
  final int lastYear;
  final int selectedYear;
  final ColorScheme colorScheme;
  final ValueChanged<int> onSelectYear;

  @override
  State<_DatePickerYearGrid> createState() => _DatePickerYearGridState();
}

class _DatePickerYearGridState extends State<_DatePickerYearGrid> {
  static const double _itemExtent = 40.0;
  static const double _rowSpacing = 6.0;
  static const double _viewportHeight = 240.0;

  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    final span = widget.lastYear - widget.firstYear;
    final yearIndex = (widget.lastYear - widget.selectedYear).clamp(0, span);
    final totalRows = ((span + 1) + 2) ~/ 3;
    final totalContentHeight =
        totalRows * _itemExtent +
        (totalRows > 0 ? (totalRows - 1) * _rowSpacing : 0.0);
    final maxOffset = (totalContentHeight - _viewportHeight).clamp(
      0.0,
      double.infinity,
    );
    final row = yearIndex ~/ 3;
    final rowTop = row * (_itemExtent + _rowSpacing);
    final centeredOffset =
        (rowTop - (_viewportHeight - _itemExtent) / 2).clamp(0.0, maxOffset);
    _scrollController = ScrollController(initialScrollOffset: centeredOffset);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = widget.colorScheme;
    final years = [
      for (var y = widget.lastYear; y >= widget.firstYear; y--) y,
    ];
    return SizedBox(
      height: _viewportHeight,
      child: GridView.builder(
        controller: _scrollController,
        padding: EdgeInsets.zero,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisExtent: _itemExtent,
          crossAxisSpacing: 8,
          mainAxisSpacing: _rowSpacing,
        ),
        itemCount: years.length,
        itemBuilder: (context, index) {
          final year = years[index];
          final selected = year == widget.selectedYear;
          final yearShape = AppDesignTokens.of(context).buttonShape;
          return Material(
            color: selected ? cs.primary : Colors.transparent,
            shape: yearShape,
            clipBehavior: Clip.antiAlias,
            child: AppEntryInkWell(
              customBorder: yearShape,
              onTap: () => widget.onSelectYear(year),
              child: Center(
                child: Text(
                  '$year',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? cs.onPrimary : cs.onSurface,
                  ),
                ),
              ),
            ),
          );
        },
      ).withWindowsSmoothScroll(),
    );
  }
}
