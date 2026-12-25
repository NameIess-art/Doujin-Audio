import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../media/audio_detail.dart';
import 'app_buttons.dart';
import 'app_dialog.dart';
import 'app_edit_panel.dart';
import 'app_entry_ink_well.dart';
import 'app_feedback.dart';
import 'horizontal_edge_fade_scroll.dart';
import 'unified_popup_menu.dart';
import 'windows_smooth_scroll_controller.dart';
import 'work_listen_status_badge.dart';

typedef WorkReviewDraft = ({
  WorkListenStatus? listenStatus,
  int? userRating,
  String reviewText,
});

class WorkUserReviewSection extends StatelessWidget {
  const WorkUserReviewSection({
    super.key,
    required this.listenStatus,
    required this.userRating,
    required this.reviewText,
    required this.translate,
    required this.onStatusChanged,
    required this.onRatingChanged,
    required this.onOpenNoteEditor,
    this.wrapCopyableNote,
  });

  final WorkListenStatus? listenStatus;
  final int? userRating;
  final String reviewText;
  final String Function(String) translate;
  final ValueChanged<WorkListenStatus?> onStatusChanged;
  final ValueChanged<int?> onRatingChanged;
  final VoidCallback onOpenNoteEditor;
  final Widget Function(BuildContext context, String note, Widget child)?
  wrapCopyableNote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final tokens = AppDesignTokens.of(context);
    final normalizedNote = AudioDetail.normalizeReviewText(reviewText);
    final hasNote = normalizedNote.isNotEmpty;

    final statusHeight =
        MediaQuery.textScalerOf(context).scale(12) *
            (theme.textTheme.bodyMedium?.height ?? 1.4) +
        14;

    final ratingStars = _InteractiveStarBar(
      starLabel: translate('work_user_rating_stars'),
      rating: userRating,
      starSize: 20,
      flushStart: true,
      keyPrefix: 'work_review_star',
      onChanged: (next) {
        unawaited(
          AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
        );
        onRatingChanged(next);
      },
    );
    final ratingLabel = Text(
      userRating == null
          ? translate('work_unrated')
          : translate(
              'work_user_rating_stars',
            ).replaceAll('{count}', '$userRating'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: userRating == null ? FontWeight.w500 : FontWeight.w700,
        color: userRating == null ? cs.onSurfaceVariant : cs.primary,
      ),
    );
    final noteButton = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 156),
      child: AppEntryInkWell(
        key: const ValueKey<String>('work_review_note_button'),
        onTap: onOpenNoteEditor,
        borderRadius: BorderRadius.circular(tokens.radiusSmall),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hasNote ? Icons.edit_note_rounded : Icons.note_add_rounded,
                size: 16,
                color: cs.primary,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  translate(
                    hasNote ? 'work_review_note' : 'work_write_review_note',
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final ratingControls = OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      overflowAlignment: OverflowBarAlignment.end,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ratingStars,
            const SizedBox(width: 6),
            Flexible(child: ratingLabel),
          ],
        ),
        noteButton,
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        HorizontalEdgeFadeScroll(
          key: const ValueKey<String>('work_review_status_edge_fade'),
          builder: (scrollController) => SizedBox(
            height: statusHeight,
            child: SingleChildScrollView(
              key: const ValueKey<String>('work_review_status_scroller'),
              controller: scrollController,
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (
                    var index = 0;
                    index < WorkListenStatus.values.length;
                    index++
                  ) ...[
                    if (index > 0) const SizedBox(width: 6),
                    Builder(
                      builder: (context) {
                        final status = WorkListenStatus.values[index];
                        final selected = listenStatus == status;
                        final label = translate(
                          workListenStatusTranslationKey(status),
                        );
                        return _StatusCapsule(
                          capsuleKey: ValueKey<String>(
                            'work_review_status_${status.wireValue}',
                          ),
                          status: status,
                          label: label,
                          selected: selected,
                          onTap: () {
                            unawaited(
                              AppInteractionFeedback.trigger(
                                AppInteractionFeedbackType.selection,
                              ),
                            );
                            onStatusChanged(selected ? null : status);
                          },
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        ratingControls,
        if (hasNote) ...[
          const SizedBox(height: 6),
          Builder(
            builder: (context) {
              final cardRadius = BorderRadius.circular(tokens.radiusSmall);
              final noteCard = Material(
                color: Colors.transparent,
                child: AppEntryInkWell(
                  key: const ValueKey<String>('work_review_note_card'),
                  onTap: onOpenNoteEditor,
                  borderRadius: cardRadius,
                  child: Ink(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? cs.surfaceContainerHighest.withValues(
                              alpha: tokens.highContrast ? 1 : 0.42,
                            )
                          : cs.surfaceContainerHigh.withValues(
                              alpha: tokens.highContrast ? 1 : 0.56,
                            ),
                      borderRadius: cardRadius,
                      border: Border.all(
                        color: cs.outlineVariant.withValues(
                          alpha: tokens.highContrast
                              ? 1
                              : isDark
                              ? 0.28
                              : 0.36,
                        ),
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      normalizedNote,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 13,
                        height: 1.45,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                ),
              );
              return wrapCopyableNote?.call(
                    context,
                    normalizedNote,
                    noteCard,
                  ) ??
                  noteCard;
            },
          ),
        ],
      ],
    );
  }
}

Future<WorkReviewDraft?> showWorkReviewEditPanel({
  required BuildContext context,
  required String workTitle,
  String rjCode = '',
  required WorkListenStatus? initialStatus,
  required int? initialUserRating,
  required String initialReviewText,
  required bool syncsWithCloud,
  required String Function(String) translate,
}) {
  final headerTitle = rjCode.trim().isNotEmpty && !workTitle.contains(rjCode)
      ? '$workTitle · ${rjCode.trim()}'
      : (workTitle.trim().isNotEmpty
            ? workTitle.trim()
            : translate('work_review_edit_title'));
  final header = AppEditPanelHeader(
    icon: Icons.rate_review_rounded,
    title: headerTitle,
  );
  return showAppInputPanel<WorkReviewDraft>(
    context: context,
    header: header,
    preferredHeight: null,
    maxWidth: 520,
    surfaceKey: const ValueKey<String>('work_review_edit_panel'),
    builder: (panelContext, _) => _WorkReviewEditForm(
      header: header,
      initialStatus: initialStatus,
      initialUserRating: initialUserRating,
      initialReviewText: initialReviewText,
      syncHint: translate(
        syncsWithCloud
            ? 'work_review_sync_hint_cloud'
            : 'work_review_sync_hint_local',
      ),
      translate: translate,
    ),
  );
}

class _WorkReviewEditForm extends StatefulWidget {
  const _WorkReviewEditForm({
    required this.header,
    required this.initialStatus,
    required this.initialUserRating,
    required this.initialReviewText,
    required this.syncHint,
    required this.translate,
  });

  final AppEditPanelHeader header;
  final WorkListenStatus? initialStatus;
  final int? initialUserRating;
  final String initialReviewText;
  final String syncHint;
  final String Function(String) translate;

  @override
  State<_WorkReviewEditForm> createState() => _WorkReviewEditFormState();
}

class _WorkReviewEditFormState extends State<_WorkReviewEditForm> {
  late WorkListenStatus? _status = widget.initialStatus;
  late int? _rating = widget.initialUserRating;
  late final TextEditingController _noteController = TextEditingController(
    text: widget.initialReviewText,
  );

  bool get _hasAnyValue =>
      _status != null ||
      _rating != null ||
      AudioDetail.normalizeReviewText(_noteController.text).isNotEmpty;

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  void _submit(WorkReviewDraft draft) {
    Navigator.of(context).pop(draft);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final showClear =
        _hasAnyValue ||
        widget.initialStatus != null ||
        widget.initialUserRating != null ||
        widget.initialReviewText.trim().isNotEmpty;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          widget.header,
          const SizedBox(height: AppSpacing.xs),
          Text(
            widget.syncHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final status in WorkListenStatus.values)
                _StatusCapsule(
                  capsuleKey: ValueKey<String>(
                    'work_review_panel_status_${status.wireValue}',
                  ),
                  status: status,
                  label: widget.translate(
                    workListenStatusTranslationKey(status),
                  ),
                  selected: _status == status,
                  onTap: () => setState(() {
                    _status = _status == status ? null : status;
                  }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xxs,
            children: [
              _InteractiveStarBar(
                starLabel: widget.translate('work_user_rating_stars'),
                rating: _rating,
                starSize: 24,
                minTargetSize:
                    theme.platform == TargetPlatform.android ? 40 : 32,
                keyPrefix: 'work_review_panel_star',
                onChanged: (next) => setState(() => _rating = next),
              ),
              Text(
                _rating == null
                    ? widget.translate('work_unrated')
                    : widget
                          .translate('work_user_rating_stars')
                          .replaceAll('{count}', '$_rating'),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: _rating == null ? cs.onSurfaceVariant : cs.primary,
                  fontWeight: _rating == null
                      ? FontWeight.w500
                      : FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey<String>('work_review_panel_note_input'),
            controller: _noteController,
            contextMenuBuilder: buildAppEditableTextMenu,
            minLines: 3,
            maxLines: 6,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: widget.translate('work_review_note'),
              hintText: widget.translate('work_review_note_hint'),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppDialogActions(
            leading: showClear
                ? AppSecondaryButton(
                    key: const ValueKey<String>('work_review_panel_clear'),
                    isDestructive: true,
                    onPressed: () => _submit((
                      listenStatus: null,
                      userRating: null,
                      reviewText: '',
                    )),
                    label: widget.translate('work_review_clear'),
                  )
                : null,
            children: [
              AppSecondaryButton(
                onPressed: () => Navigator.of(context).pop(),
                label: widget.translate('cancel'),
              ),
              AppPrimaryButton(
                key: const ValueKey<String>('work_review_panel_save'),
                onPressed: () => _submit((
                  listenStatus: _status,
                  userRating: _rating,
                  reviewText: AudioDetail.normalizeReviewText(
                    _noteController.text,
                  ),
                )),
                label: widget.translate('save'),
              ),
            ],
          ),
        ],
      ),
    ).withWindowsSmoothScroll();
  }
}

class _StatusCapsule extends StatelessWidget {
  const _StatusCapsule({
    required this.capsuleKey,
    required this.status,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Key capsuleKey;
  final WorkListenStatus status;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final highContrast = AppDesignTokens.of(context).highContrast;
    final bg = highContrast
        ? (selected ? cs.primaryContainer : cs.surfaceContainerHighest)
        : selected
        ? cs.primary.withValues(alpha: isDark ? 0.24 : 0.14)
        : (isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
              : cs.surfaceContainerHigh.withValues(alpha: 0.60));
    final fg = selected
        ? (highContrast ? cs.onPrimaryContainer : cs.primary)
        : cs.onSurfaceVariant;
    final border = highContrast
        ? (selected ? cs.primary : cs.outline)
        : selected
        ? cs.primary.withValues(alpha: 0.55)
        : cs.outlineVariant.withValues(alpha: isDark ? 0.28 : 0.38);

    return Material(
      color: Colors.transparent,
      child: AppEntryInkWell(
        key: capsuleKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          padding: AppControlMetrics.chipPadding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(workListenStatusIcon(status), size: 15, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                // Keep fontWeight constant across selection states so toggling
                // status pills never shifts sibling capsules horizontally.
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InteractiveStarBar extends StatelessWidget {
  const _InteractiveStarBar({
    required this.rating,
    required this.starSize,
    required this.starLabel,
    required this.keyPrefix,
    required this.onChanged,
    this.flushStart = false,
    this.minTargetSize,
  });

  final int? rating;
  final double starSize;
  final String starLabel;
  final String keyPrefix;
  final ValueChanged<int?> onChanged;
  final bool flushStart;
  final double? minTargetSize;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final current = rating ?? 0;
    final highContrast = AppDesignTokens.of(context).highContrast;
    final targetSize =
        (minTargetSize != null && minTargetSize! > starSize + 8)
            ? minTargetSize!
            : starSize + 8;
    final pad = (targetSize - starSize) / 2;
    // Keep every star's interactive box identical while aligning the first
    // glyph flush to the start edge when flushStart is enabled.
    final starPadding = flushStart
        ? EdgeInsetsDirectional.fromSTEB(0, pad, pad * 2, pad)
        : EdgeInsets.all(pad);
    String label(int star) => starLabel.replaceAll('{count}', '$star');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var star = 1; star <= 5; star++)
          Semantics(
            button: true,
            selected: current == star,
            label: label(star),
            child: Tooltip(
              message: label(star),
              excludeFromSemantics: true,
              child: AppEntryInkWell(
                key: ValueKey<String>('${keyPrefix}_$star'),
                onTap: () => onChanged(current == star ? null : star),
                borderRadius: BorderRadius.circular(999),
                child: Padding(
                  padding: starPadding,
                  child: Icon(
                    star <= current
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    size: starSize,
                    color: star <= current
                        ? cs.primary
                        : cs.onSurfaceVariant.withValues(
                            alpha: highContrast ? 1 : 0.65,
                          ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
