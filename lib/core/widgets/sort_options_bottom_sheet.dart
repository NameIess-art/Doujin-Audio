import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'app_bottom_sheet.dart';
import 'app_feedback.dart';
import 'windows_smooth_scroll_controller.dart';

class SortOption<T> {
  const SortOption({required this.value, required this.label});

  final T value;
  final String label;
}

class SortSelection<T> {
  const SortSelection({
    required this.criterion,
    required this.ascending,
    required this.groupByLibrary,
  });

  final T criterion;
  final bool ascending;
  final bool groupByLibrary;
}

Future<SortSelection<T>?> showSortOptionsBottomSheet<T>({
  required BuildContext context,
  required List<SortOption<T>> options,
  required T selectedCriterion,
  required bool ascending,
  required bool groupByLibrary,
  required String title,
  required String descriptionLabel,
  required String ascendingLabel,
  required String descendingLabel,
  required String groupByLibraryLabel,
  required String cancelLabel,
  required String confirmLabel,
}) {
  return AppBottomSheet.show<SortSelection<T>>(
    context: context,
    builder: (sheetContext) => _SortOptionsSheet<T>(
      options: options,
      selectedCriterion: selectedCriterion,
      ascending: ascending,
      groupByLibrary: groupByLibrary,
      title: title,
      descriptionLabel: descriptionLabel,
      ascendingLabel: ascendingLabel,
      descendingLabel: descendingLabel,
      groupByLibraryLabel: groupByLibraryLabel,
      cancelLabel: cancelLabel,
      confirmLabel: confirmLabel,
    ),
  );
}

class _SortOptionsSheet<T> extends StatefulWidget {
  const _SortOptionsSheet({
    required this.options,
    required this.selectedCriterion,
    required this.ascending,
    required this.groupByLibrary,
    required this.title,
    required this.descriptionLabel,
    required this.ascendingLabel,
    required this.descendingLabel,
    required this.groupByLibraryLabel,
    required this.cancelLabel,
    required this.confirmLabel,
  });

  final List<SortOption<T>> options;
  final T selectedCriterion;
  final bool ascending;
  final bool groupByLibrary;
  final String title;
  final String descriptionLabel;
  final String ascendingLabel;
  final String descendingLabel;
  final String groupByLibraryLabel;
  final String cancelLabel;
  final String confirmLabel;

  @override
  State<_SortOptionsSheet<T>> createState() => _SortOptionsSheetState<T>();
}

class _SortOptionsSheetState<T> extends State<_SortOptionsSheet<T>> {
  late T _selectedCriterion = widget.selectedCriterion;
  late bool _ascending = widget.ascending;
  late bool _groupByLibrary = widget.groupByLibrary;

  SortSelection<T> get _selection => SortSelection<T>(
    criterion: _selectedCriterion,
    ascending: _ascending,
    groupByLibrary: _groupByLibrary,
  );

  Set<_SortControl> get _selectedControls => <_SortControl>{
    if (_groupByLibrary) _SortControl.groupByLibrary,
    _ascending ? _SortControl.ascending : _SortControl.descending,
  };

  void _updateControls(Set<_SortControl> values) {
    final hasAscending = values.contains(_SortControl.ascending);
    final hasDescending = values.contains(_SortControl.descending);
    var nextAscending = _ascending;
    if (hasAscending && hasDescending) {
      nextAscending = !_ascending;
    } else if (hasAscending) {
      nextAscending = true;
    } else if (hasDescending) {
      nextAscending = false;
    }
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() {
      _ascending = nextAscending;
      _groupByLibrary = values.contains(_SortControl.groupByLibrary);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: AppBottomSheet.bottomPadding,
            child: SizedBox(
              width: constraints.maxWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: AppBottomSheet.headerPadding,
                    child: AppBottomSheetHeader(
                      icon: Icons.sort_rounded,
                      title: widget.title,
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: AppBottomSheet.horizontalPadding.copyWith(
                        bottom: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          RadioGroup<T>(
                            groupValue: _selectedCriterion,
                            onChanged: (value) {
                              if (value == null ||
                                  value == _selectedCriterion) {
                                return;
                              }
                              unawaited(
                                AppInteractionFeedback.trigger(
                                  AppInteractionFeedbackType.selection,
                                ),
                              );
                              setState(() => _selectedCriterion = value);
                            },
                            // ListTile ink must paint inside the scroll viewport.
                            child: Material(
                              type: MaterialType.transparency,
                              child: ListTileTheme.merge(
                                minTileHeight:
                                    AppControlMetrics.modalTileMinHeight(
                                      theme.platform,
                                    ),
                                minVerticalPadding:
                                    AppControlMetrics
                                        .modalTileMinVerticalPadding,
                                child: Column(
                                  children: widget.options
                                      .map((option) {
                                        final isSelected =
                                            option.value == _selectedCriterion;
                                        return RadioListTile<T>(
                                          value: option.value,
                                          title: Text(
                                            option.label,
                                            style: theme.textTheme.bodyLarge
                                                ?.copyWith(
                                                  fontWeight: isSelected
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                ),
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              AppDesignTokens.of(
                                                context,
                                              ).radiusCard,
                                            ),
                                          ),
                                          selected: isSelected,
                                          selectedTileColor: cs.primary
                                              .withValues(alpha: 0.08),
                                          contentPadding:
                                              AppControlMetrics
                                                  .modalTilePadding,
                                          activeColor: cs.primary,
                                        );
                                      })
                                      .toList(growable: false),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            widget.descriptionLabel,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 12),
                          SegmentedButton<_SortControl>(
                            segments: [
                              if (widget.groupByLibraryLabel.isNotEmpty)
                                ButtonSegment<_SortControl>(
                                  value: _SortControl.groupByLibrary,
                                  icon: Icon(
                                    Icons.library_music_rounded,
                                    size: AppDesignTokens.opticalIconSize(
                                      Icons.library_music_rounded,
                                      18,
                                    ),
                                  ),
                                  label: Text(
                                    widget.groupByLibraryLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ButtonSegment<_SortControl>(
                                value: _SortControl.ascending,
                                icon: const Icon(Icons.arrow_upward_rounded),
                                label: Text(
                                  widget.ascendingLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              ButtonSegment<_SortControl>(
                                value: _SortControl.descending,
                                icon: const Icon(Icons.arrow_downward_rounded),
                                label: Text(
                                  widget.descendingLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            selected: _selectedControls,
                            multiSelectionEnabled: true,
                            onSelectionChanged: _updateControls,
                            expandedInsets: EdgeInsets.zero,
                          ),
                        ],
                      ),
                    ).withWindowsSmoothScroll(),
                  ),
                  Padding(
                    padding: AppBottomSheet.horizontalPadding,
                    child: AppBottomSheetActions(
                      key: const ValueKey('sort_options_actions'),
                      cancelKey: const ValueKey('sort_options_cancel'),
                      confirmKey: const ValueKey('sort_options_confirm'),
                      cancelLabel: widget.cancelLabel,
                      confirmLabel: widget.confirmLabel,
                      onCancel: () => Navigator.of(context).pop(),
                      onConfirm: () => Navigator.of(context).pop(_selection),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

enum _SortControl { groupByLibrary, ascending, descending }
