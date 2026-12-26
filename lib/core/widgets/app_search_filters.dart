import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../media/audio_detail.dart';
import '../media/search_query_utils.dart';
import 'app_buttons.dart';
import 'app_dialog.dart';
import 'app_edit_panel.dart';
import 'app_entry_ink_well.dart';
import 'app_fixed_extent_wheel.dart';
import 'unified_popup_menu.dart';
import 'work_listen_status_badge.dart';

class AppSearchFiltersPanel extends StatelessWidget {
  const AppSearchFiltersPanel({
    super.key,
    required this.filters,
    required this.onChanged,
    required this.translate,
    required this.titleStyle,
    this.showListenStatus = true,
  });

  final SearchFilters filters;
  final ValueChanged<SearchFilters> onChanged;
  final String Function(String) translate;
  final TextStyle? titleStyle;
  final bool showListenStatus;

  void _update({
    (bool?,)? subtitle,
    (double?,)? rating,
    (int?,)? userRating,
    (WorkListenStatus?,)? listenStatus,
    (Duration?,)? minimumDuration,
    (Duration?,)? maximumDuration,
    (DateTime?,)? firstReleaseDate,
    (DateTime?,)? lastReleaseDate,
  }) {
    onChanged((
      hasSubtitle: subtitle == null ? filters.hasSubtitle : subtitle.$1,
      minimumRating: rating == null ? filters.minimumRating : rating.$1,
      minimumUserRating: userRating == null
          ? filters.minimumUserRating
          : userRating.$1,
      listenStatus: listenStatus == null
          ? filters.listenStatus
          : listenStatus.$1,
      minimumDuration: minimumDuration == null
          ? filters.minimumDuration
          : minimumDuration.$1,
      maximumDuration: maximumDuration == null
          ? filters.maximumDuration
          : maximumDuration.$1,
      firstReleaseDate: firstReleaseDate == null
          ? filters.firstReleaseDate
          : firstReleaseDate.$1,
      lastReleaseDate: lastReleaseDate == null
          ? filters.lastReleaseDate
          : lastReleaseDate.$1,
    ));
  }

  String _ratingLabel(int index) => index == 0
      ? translate('search_filter_any')
      : (index / 10).toStringAsFixed(1);

  String _userRatingLabel(int index) => index == 0
      ? translate('search_filter_any')
      : translate('work_user_rating_stars').replaceAll('{count}', '$index');

  Future<void> _pickDuration(
    BuildContext context, {
    required bool minimum,
  }) async {
    final current = minimum ? filters.minimumDuration : filters.maximumDuration;
    final opposite = minimum
        ? filters.maximumDuration
        : filters.minimumDuration;
    final form = GlobalKey<FormState>();
    Duration? value;
    void confirm(BuildContext context) {
      if (form.currentState?.validate() != true) return;
      form.currentState?.save();
      Navigator.pop(context, value);
    }

    final header = AppEditPanelHeader(
      icon: Icons.schedule_rounded,
      title: translate(
        minimum ? 'search_minimum_duration' : 'search_maximum_duration',
      ),
    );
    final selected = await showAppInputPanel<Duration>(
      context: context,
      header: header,
      preferredHeight: null,
      builder: (context, _) => AppEditPanelForm(
        header: header,
        fields: Form(
          key: form,
          child: TextFormField(
            contextMenuBuilder: buildAppEditableTextMenu,
            autofocus: true,
            initialValue: current?.inMinutes.toString(),
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(7),
            ],
            decoration: InputDecoration(
              labelText: translate('search_duration_minutes'),
            ),
            validator: (input) {
              final minutes = int.tryParse(input ?? '');
              if (minutes == null) return translate('search_duration_minutes');
              final duration = Duration(minutes: minutes);
              if (opposite != null &&
                  (minimum ? duration > opposite : duration < opposite)) {
                return translate('search_invalid_duration_range');
              }
              return null;
            },
            onSaved: (input) => value = Duration(minutes: int.parse(input!)),
            onFieldSubmitted: (_) => confirm(context),
          ),
        ),
        cancelLabel: translate('cancel'),
        submitLabel: translate('confirm'),
        onCancel: () => Navigator.pop(context),
        onSubmit: () => confirm(context),
      ),
    );
    if (!context.mounted || selected == null) return;
    if (minimum) {
      _update(minimumDuration: (selected,));
    } else {
      _update(maximumDuration: (selected,));
    }
  }

  Future<void> _pickDate(BuildContext context, {required bool first}) async {
    final lower = first
        ? DateTime(1900)
        : filters.firstReleaseDate ?? DateTime(1900);
    final upper = first
        ? filters.lastReleaseDate ?? DateTime(2100, 12, 31)
        : DateTime(2100, 12, 31);
    final current = first ? filters.firstReleaseDate : filters.lastReleaseDate;
    final reference = current ?? DateUtils.dateOnly(DateTime.now());
    final selected = await showAppDialog<DateTime>(
      context: context,
      maxWidth: double.infinity,
      outerPadding: EdgeInsets.zero,
      builder: (_) => DatePickerDialog(
        initialDate: reference.isBefore(lower)
            ? lower
            : reference.isAfter(upper)
            ? upper
            : reference,
        firstDate: lower,
        lastDate: upper,
        cancelText: translate('cancel'),
        confirmText: translate('confirm'),
        helpText: translate(
          first ? 'search_first_release' : 'search_last_release',
        ),
      ),
    );
    if (!context.mounted || selected == null) return;
    if (first) {
      _update(firstReleaseDate: (selected,));
    } else {
      _update(lastReleaseDate: (selected,));
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = MaterialLocalizations.of(context);
    const subtitleValues = [null, false, true];
    final subtitleLabels = [
      translate('search_filter_any'),
      translate('search_has_no_subtitle'),
      translate('search_has_subtitle'),
    ];
    const listenStatusValues = <WorkListenStatus?>[
      null,
      ...WorkListenStatus.values,
    ];
    final listenStatusLabels = <String>[
      translate('search_filter_any'),
      for (final status in WorkListenStatus.values)
        translate(workListenStatusTranslationKey(status)),
    ];
    final theme = Theme.of(context);

    Widget title(String key) => Text(translate(key), style: titleStyle);

    double titleWidth(String key) => TextPainter.computeMaxIntrinsicWidth(
      text: TextSpan(
        text: translate(key),
        style: DefaultTextStyle.of(context).style.merge(titleStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    ).ceilToDouble();
    final rightTitleWidth = math.max(
      showListenStatus ? titleWidth('search_listen_status') : 0.0,
      titleWidth('search_minimum_user_rating'),
    );

    final textScaler = MediaQuery.textScalerOf(context);
    final wheelScale = (textScaler.scale(16) / 16).clamp(1.0, 1.5);
    final wheelItemExtent = (30.0 * wheelScale).roundToDouble();
    final wheelHeight = (84.0 * wheelScale).roundToDouble();

    Widget wheel({
      required String key,
      required int selected,
      required int itemCount,
      required String Function(int) labelAt,
      required ValueChanged<int> onSelected,
      bool alignTitle = false,
    }) {
      final wheelBox = Semantics(
        label: translate(key),
        child: SizedBox(
          key: ValueKey(key),
          height: wheelHeight,
          child: AppFixedExtentWheel(
            value: selected,
            itemCount: itemCount,
            labelAt: labelAt,
            onChanged: onSelected,
            itemExtent: wheelItemExtent,
            fontSize: 16,
          ),
        ),
      );
      const labelGap = 8.0;
      const minimumWheelWidth = 36.0;
      Widget row(Widget label) => Row(
        children: [
          label,
          const SizedBox(width: labelGap),
          Expanded(child: wheelBox),
        ],
      );
      return Expanded(
        child: alignTitle
            ? LayoutBuilder(
                builder: (context, constraints) => row(
                  SizedBox(
                    width: rightTitleWidth.clamp(
                      0.0,
                      math.max(
                        0.0,
                        constraints.maxWidth - labelGap - minimumWheelWidth,
                      ),
                    ),
                    child: title(key),
                  ),
                ),
              )
            : row(Flexible(child: title(key))),
      );
    }

    Widget endpoint({
      required String key,
      required String label,
      required String? value,
      required VoidCallback pick,
      required VoidCallback clear,
    }) {
      final radius = BorderRadius.circular(
        AppDesignTokens.of(context).radiusControl,
      );
      return Row(
        children: [
          Expanded(
            child: Tooltip(
              message: value == null ? label : '$label · $value',
              child: AppEntryInkWell(
                key: ValueKey(key),
                borderRadius: radius,
                onTap: pick,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Text(
                    value ?? label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ),
            ),
          ),
          if (value != null)
            IconButton(
              onPressed: clear,
              tooltip: translate('clear'),
              icon: const Icon(Icons.close_rounded),
              style: appCompactIconButtonStyle(
                size: 32,
                iconSize: AppControlMetrics.buttonIconSize,
                platform: theme.platform,
              ),
            ),
        ],
      );
    }

    Widget range(String key, Widget start, Widget end) => Row(
      children: [
        Expanded(flex: 3, child: title(key)),
        const SizedBox(width: 8),
        Expanded(flex: 4, child: start),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8),
          child: ExcludeSemantics(child: Text('–')),
        ),
        Expanded(flex: 4, child: end),
      ],
    );

    final tokens = AppDesignTokens.of(context);
    const gap = SizedBox(height: 8);
    Widget card(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        border: tokens.highContrast || tokens.pureBlack
            ? Border.all(
                color: theme.colorScheme.outlineVariant.withValues(
                  alpha: tokens.highContrast
                      ? tokens.standardBorderAlpha
                      : tokens.subtleBorderAlpha,
                ),
              )
            : null,
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: child,
      ),
    );

    String? durationLabel(Duration? value) => value == null
        ? null
        : translate(
            'minutes_duration',
          ).replaceAll('{count}', locale.formatDecimal(value.inMinutes));

    final subtitleCard = card(
      Row(
        children: [
          wheel(
            key: 'search_subtitle_filter',
            selected: subtitleValues.indexOf(filters.hasSubtitle),
            itemCount: subtitleValues.length,
            labelAt: (index) => subtitleLabels[index],
            onSelected: (index) => _update(subtitle: (subtitleValues[index],)),
          ),
          if (showListenStatus) ...[
            const SizedBox(width: 16),
            wheel(
              key: 'search_listen_status',
              selected: listenStatusValues
                  .indexOf(filters.listenStatus)
                  .clamp(0, listenStatusValues.length - 1),
              itemCount: listenStatusValues.length,
              labelAt: (index) => listenStatusLabels[index],
              onSelected: (index) =>
                  _update(listenStatus: (listenStatusValues[index],)),
              alignTitle: true,
            ),
          ],
        ],
      ),
    );
    final ratingCard = card(
      Row(
        children: [
          wheel(
            key: 'search_minimum_rating',
            selected: ((filters.minimumRating ?? 0) * 10).round(),
            itemCount: 51,
            labelAt: _ratingLabel,
            onSelected: (index) =>
                _update(rating: (index == 0 ? null : index / 10,)),
          ),
          const SizedBox(width: 16),
          wheel(
            key: 'search_minimum_user_rating',
            selected: (filters.minimumUserRating ?? 0).clamp(0, 5),
            itemCount: 6,
            labelAt: _userRatingLabel,
            onSelected: (index) =>
                _update(userRating: (index == 0 ? null : index,)),
            alignTitle: true,
          ),
        ],
      ),
    );
    final durationCard = card(
      range(
        'search_duration_range',
        endpoint(
          key: 'search_minimum_duration',
          label: translate('search_filter_minimum'),
          value: durationLabel(filters.minimumDuration),
          pick: () => _pickDuration(context, minimum: true),
          clear: () => _update(minimumDuration: (null,)),
        ),
        endpoint(
          key: 'search_maximum_duration',
          label: translate('search_filter_maximum'),
          value: durationLabel(filters.maximumDuration),
          pick: () => _pickDuration(context, minimum: false),
          clear: () => _update(maximumDuration: (null,)),
        ),
      ),
    );
    final releaseCard = card(
      range(
        'search_release_range',
        endpoint(
          key: 'search_first_release',
          label: translate('search_filter_earliest'),
          value: filters.firstReleaseDate == null
              ? null
              : locale.formatCompactDate(filters.firstReleaseDate!),
          pick: () => _pickDate(context, first: true),
          clear: () => _update(firstReleaseDate: (null,)),
        ),
        endpoint(
          key: 'search_last_release',
          label: translate('search_filter_latest'),
          value: filters.lastReleaseDate == null
              ? null
              : locale.formatCompactDate(filters.lastReleaseDate!),
          pick: () => _pickDate(context, first: false),
          clear: () => _update(lastReleaseDate: (null,)),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 840) {
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: tokens.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: subtitleCard),
                    const SizedBox(width: 8),
                    Expanded(child: ratingCard),
                  ],
                ),
                gap,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: durationCard),
                    const SizedBox(width: 8),
                    Expanded(child: releaseCard),
                  ],
                ),
                gap,
              ],
            ),
          );
        }
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              subtitleCard,
              gap,
              ratingCard,
              gap,
              durationCard,
              gap,
              releaseCard,
              gap,
            ],
          ),
        );
      },
    );
  }
}
