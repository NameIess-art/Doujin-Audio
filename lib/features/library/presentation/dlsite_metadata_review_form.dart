import '../../../core/widgets/library_like_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/time_text_formatters.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/rj_code_text.dart';
import '../../../core/widgets/unified_popup_menu.dart';

String? metadataDateErrorKey(String value) =>
    value.trim().isNotEmpty && parseDateYmd(value) == null
    ? 'metadata_invalid_date'
    : null;

String? metadataDurationErrorKey(String value) =>
    value.trim().isNotEmpty && parseDurationCompact(value) == null
    ? 'metadata_invalid_duration'
    : null;

String? metadataRatingErrorKey(String value) {
  if (value.trim().isEmpty) return null;
  final rating = double.tryParse(value.trim());
  return rating == null || !rating.isFinite || rating < 0 || rating > 5
      ? 'metadata_invalid_rating'
      : null;
}

class DlsiteMetadataReviewForm extends StatelessWidget {
  const DlsiteMetadataReviewForm({
    super.key,
    required this.editing,
    required this.existing,
    required this.missingOnly,
    this.allowRename = true,
    required this.metadata,
    required this.folderNameController,
    required this.prefixController,
    required this.rjDigitsController,
    required this.titleController,
    required this.circleController,
    required this.voiceActorsController,
    required this.tagsController,
    required this.releaseDateController,
    required this.durationController,
    required this.ratingController,
    this.validate = false,
    this.enabled = true,
    this.isLibraryRootFolder = true,
    this.folderNameFieldKey,
    this.releaseDateFieldKey,
    this.durationFieldKey,
    this.ratingFieldKey,
  });
  final bool editing;
  final AudioDetail existing;
  final bool missingOnly;
  final bool allowRename;
  final DlsiteMetadata? metadata;
  final TextEditingController folderNameController;
  final TextEditingController prefixController;
  final TextEditingController rjDigitsController;
  final TextEditingController titleController;
  final TextEditingController circleController;
  final TextEditingController voiceActorsController;
  final TextEditingController tagsController;
  final TextEditingController releaseDateController;
  final TextEditingController durationController;
  final TextEditingController ratingController;
  final bool validate;
  final bool enabled;
  final bool isLibraryRootFolder;
  final GlobalKey? folderNameFieldKey;
  final GlobalKey? releaseDateFieldKey;
  final GlobalKey? durationFieldKey;
  final GlobalKey? ratingFieldKey;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final rj = missingOnly && existing.hasRjCode
        ? existing.rjCode
        : metadata?.rjCode ?? '';
    final rjField = editing
        ? KeyedSubtree(
            key: GlobalObjectKey(rjDigitsController),
            child: _ReviewTextField(
              key: const ValueKey<String>('metadata_edit_audio_detail_rj_code'),
              controller: rjDigitsController,
              label: i18n.tr('audio_detail_rj_code'),
              prefixController: prefixController,
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ReviewRjCodeLine(code: rj),
              _FieldStatus(
                previous: existing.rjCode,
                current: rj,
                keep: missingOnly && existing.hasRjCode,
              ),
              const SizedBox(height: 12),
            ],
          );
    final circleField = KeyedSubtree(
      key: GlobalObjectKey(circleController),
      child: _ReviewTextField(
        key: editing
            ? const ValueKey<String>('metadata_edit_audio_detail_circle_name')
            : null,
        controller: circleController,
        previous: editing ? null : existing.circleName,
        missingOnly: missingOnly,
        label: i18n.tr('audio_detail_circle_name'),
      ),
    );
    final releaseDateField = KeyedSubtree(
      key: releaseDateFieldKey ?? GlobalObjectKey(releaseDateController),
      child: _ReviewTextField(
        key: editing
            ? const ValueKey<String>(
                'metadata_edit_audio_detail_release_date',
              )
            : null,
        controller: releaseDateController,
        previous: editing
            ? null
            : existing.releaseDate == null
            ? ''
            : formatDateYmd(existing.releaseDate!),
        missingOnly: missingOnly,
        label: i18n.tr('audio_detail_release_date'),
        hint: 'YYYY-MM-DD',
        errorText:
            validate && metadataDateErrorKey(releaseDateController.text) != null
            ? i18n.tr('metadata_invalid_date')
            : null,
      ),
    );
    final durationField = KeyedSubtree(
      key: durationFieldKey ?? GlobalObjectKey(durationController),
      child: _ReviewTextField(
        key: editing
            ? const ValueKey<String>('metadata_edit_card_info_duration')
            : null,
        controller: durationController,
        previous: editing
            ? null
            : existing.duration == null
            ? ''
            : formatDurationHms(existing.duration!),
        missingOnly: missingOnly,
        preserveEmpty: true,
        label: i18n.tr('card_info_duration'),
        hint: 'HH:MM:SS',
        errorText:
            validate &&
                metadataDurationErrorKey(durationController.text) != null
            ? i18n.tr('metadata_invalid_duration')
            : null,
      ),
    );
    final ratingField = KeyedSubtree(
      key: ratingFieldKey ?? GlobalObjectKey(ratingController),
      child: _ReviewTextField(
        key: editing
            ? const ValueKey<String>('metadata_edit_audio_detail_rating')
            : null,
        controller: ratingController,
        previous: editing ? null : formatLibraryLikeRating(existing.rating),
        missingOnly: missingOnly,
        label: i18n.tr('audio_detail_rating'),
        errorText:
            validate && metadataRatingErrorKey(ratingController.text) != null
            ? i18n.tr('metadata_invalid_rating')
            : null,
      ),
    );
    final fields = LayoutBuilder(
      builder: (context, constraints) {
        final wideRow = constraints.maxWidth >= 600;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (editing && allowRename)
              KeyedSubtree(
                key: folderNameFieldKey,
                child: _ReviewTextField(
                  key: const ValueKey<String>(
                    'metadata_edit_audio_detail_folder_name',
                  ),
                  controller: folderNameController,
                  label: i18n.tr(
                    isLibraryRootFolder
                        ? 'audio_detail_folder_name'
                        : 'audio_detail_file_name',
                  ),
                  errorText:
                      validate && folderNameController.text.trim().isEmpty
                      ? i18n.tr('metadata_invalid_name')
                      : null,
                ),
              ),
            _ReviewTextField(
              key: editing
                  ? const ValueKey<String>(
                      'metadata_edit_audio_detail_work_title',
                    )
                  : null,
              controller: titleController,
              previous: editing ? null : existing.workTitle,
              missingOnly: missingOnly,
              label: i18n.tr('audio_detail_work_title'),
            ),
            if (wideRow)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: rjField),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(flex: 2, child: circleField),
                ],
              )
            else ...[
              rjField,
              circleField,
            ],
            _ReviewTextField(
              key: editing
                  ? const ValueKey<String>(
                      'metadata_edit_audio_detail_voice_actors',
                    )
                  : null,
              controller: voiceActorsController,
              previous: editing
                  ? null
                  : existing.voiceActors.join(
                      switch (i18n.language) {
                        AppLanguage.en => ', ',
                        AppLanguage.ja => '、',
                        AppLanguage.zh => '，',
                      },
                    ),
              missingOnly: missingOnly,
              label: i18n.tr('audio_detail_voice_actors'),
              hint: i18n.tr('audio_detail_multi_hint'),
            ),
            _ReviewTextField(
              key: editing
                  ? const ValueKey<String>('metadata_edit_audio_detail_tags')
                  : null,
              controller: tagsController,
              previous: editing
                  ? null
                  : existing.tags.join(
                      switch (i18n.language) {
                        AppLanguage.en => ', ',
                        AppLanguage.ja => '、',
                        AppLanguage.zh => '，',
                      },
                    ),
              missingOnly: missingOnly,
              label: i18n.tr('audio_detail_tags'),
              hint: i18n.tr('audio_detail_multi_hint'),
            ),
            if (wideRow)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: releaseDateField),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: durationField),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: ratingField),
                ],
              )
            else ...[
              releaseDateField,
              durationField,
              ratingField,
            ],
          ],
        );
      },
    );
    return ExcludeFocus(
      excluding: !enabled,
      child: AbsorbPointer(absorbing: !enabled, child: fields),
    );
  }
}

class _ReviewRjCodeLine extends StatelessWidget {
  const _ReviewRjCodeLine({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        border: Border.all(color: appOverlayBorderColor(cs, tokens)),
      ),
      child: Text.rich(
        rjCodeSpan(
          AudioDetail.rjCodeDigits(code) ?? '',
          prefix: AudioDetail.workCodePrefix(code),
          markColor: cs.primary,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    );
  }
}

class _ReviewTextField extends StatelessWidget {
  const _ReviewTextField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.errorText,
    this.prefixController,
    this.previous,
    this.missingOnly = false,
    this.preserveEmpty = false,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? errorText;
  final TextEditingController? prefixController;
  bool get rjDigitsOnly => prefixController != null;
  final String? previous;
  final bool missingOnly;
  final bool preserveEmpty;

  TextInputFormatter get _rjInputFormatter =>
      TextInputFormatter.withFunction((oldValue, newValue) {
        if (newValue.text.isEmpty) return newValue;
        final digits = AudioDetail.rjCodeDigits(newValue.text);
        if (digits == null) return oldValue;
        if (newValue.text.trim() != digits) {
          prefixController!.text = AudioDetail.workCodePrefix(newValue.text);
        }
        return FilteringTextInputFormatter.digitsOnly.formatEditUpdate(
          oldValue,
          newValue,
        );
      });

  @override
  Widget build(BuildContext context) {
    final keep = missingOnly && (previous?.trim().isNotEmpty ?? false);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final decoration = InputDecorationTheme.of(context);
    final border = decoration.border;
    // Material 3 includes the outline gap in text insets but not in prefix icons.
    final textInset =
        (decoration.contentPadding?.resolve(TextDirection.ltr).left ?? 12) +
        (border is OutlineInputBorder ? border.gapPadding : 0);
    const prefixButtonHorizontalPadding = 10.0;
    final prefixButtonStart = (textInset - prefixButtonHorizontalPadding)
        .clamp(0.0, double.infinity);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            readOnly: keep,
            style: keep
                ? theme.textTheme.bodyLarge?.copyWith(
                    color: cs.onSurfaceVariant,
                  )
                : null,
            contextMenuBuilder: buildAppEditableTextMenu,
            controller: controller,
            minLines: 1,
            maxLines: rjDigitsOnly ? 1 : 3,
            keyboardType: rjDigitsOnly ? TextInputType.number : null,
            inputFormatters: rjDigitsOnly ? [_rjInputFormatter] : null,
            autocorrect: !rjDigitsOnly,
            enableSuggestions: !rjDigitsOnly,
            decoration: InputDecoration(
              labelText: label,
              hintText: hint,
              errorText: errorText,
              filled: keep ? true : null,
              fillColor: keep
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
                  : null,
              prefixIconConstraints: rjDigitsOnly
                  ? const BoxConstraints()
                  : null,
              prefixIcon: rjDigitsOnly
                  ? ListenableBuilder(
                      listenable: prefixController!,
                      builder: (context, _) => Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: prefixButtonStart,
                          end: 4,
                        ),
                        child: UnifiedPopupMenuButton<String>(
                          tooltip: prefixController!.text,
                          onSelected: (prefix) =>
                              prefixController!.text = prefix,
                          entries: [
                            for (final prefix in AudioDetail.workCodePrefixes)
                              UnifiedMenuEntry.action(
                                value: prefix,
                                label: prefix,
                                selected: prefix == prefixController!.text,
                              ),
                          ],
                          triggerBuilder: (context, open) => TextButton(
                            style: appCompactTextButtonStyle(
                              padding: const EdgeInsets.symmetric(
                                horizontal: prefixButtonHorizontalPadding,
                                vertical: 6,
                              ),
                              foregroundColor: cs.primary,
                              platform: theme.platform,
                            ),
                            onPressed: open,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text.rich(
                                  rjCodeSpan(
                                    '',
                                    prefix: prefixController!.text,
                                    markColor: cs.primary,
                                  ),
                                  style: theme.textTheme.labelLarge,
                                ),
                                Icon(
                                  Icons.arrow_drop_down_rounded,
                                  size: AppControlMetrics.standardIconSize,
                                  color: cs.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  : null,
            ),
          ),
          if (previous != null)
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) => _FieldStatus(
                previous: previous!,
                current: controller.text,
                keep:
                    keep ||
                    preserveEmpty &&
                        controller.text.trim().isEmpty &&
                        previous!.isNotEmpty,
              ),
            ),
        ],
      ),
    );
  }
}

class _FieldStatus extends StatefulWidget {
  const _FieldStatus({
    required this.previous,
    required this.current,
    required this.keep,
  });
  final String previous;
  final String current;
  final bool keep;

  @override
  State<_FieldStatus> createState() => _FieldStatusState();
}

class _FieldStatusState extends State<_FieldStatus> {
  static const int _collapsedMaxLines = 2;
  bool _expanded = false;

  static int _statusKind({
    required bool keep,
    required String previous,
    required String current,
  }) {
    final old = previous.trim();
    if (keep) return 0;
    if (old == current.trim()) return 1;
    if (old.isEmpty) return 2;
    return 3;
  }

  @override
  void didUpdateWidget(covariant _FieldStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldKind = _statusKind(
      keep: oldWidget.keep,
      previous: oldWidget.previous,
      current: oldWidget.current,
    );
    final newKind = _statusKind(
      keep: widget.keep,
      previous: widget.previous,
      current: widget.current,
    );
    if (oldKind != newKind ||
        oldWidget.keep != widget.keep ||
        oldWidget.previous.trim() != widget.previous.trim()) {
      _expanded = false;
    }
  }

  bool _isTruncated({
    required BuildContext context,
    required String text,
    required TextStyle? style,
    required double maxWidth,
  }) {
    if (maxWidth <= 0 || text.isEmpty) return false;
    var effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle = effectiveStyle.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: effectiveStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: _collapsedMaxLines,
      ellipsis: '\u2026',
    )..layout(maxWidth: maxWidth);
    final exceeded = painter.didExceedMaxLines;
    painter.dispose();
    return exceeded;
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final tokens = AppDesignTokens.of(context);
    final old = widget.previous.trim();
    final (label, color) = switch ((
      widget.keep,
      old == widget.current.trim(),
      old.isEmpty,
    )) {
      (true, _, _) => (
        i18n.tr('metadata_field_kept'),
        theme.colorScheme.onSurfaceVariant,
      ),
      (_, true, _) => (
        i18n.tr('metadata_field_same'),
        theme.colorScheme.onSurfaceVariant,
      ),
      (_, _, true) => (i18n.tr('metadata_field_new'), tokens.success),
      _ => (i18n.tr('metadata_field_previous', {'value': old}), tokens.warning),
    };
    final textStyle = theme.textTheme.labelMedium?.copyWith(color: color);

    return LayoutBuilder(
      builder: (context, constraints) {
        final plainMaxWidth = constraints.hasBoundedWidth
            ? (constraints.maxWidth -
                      AppControlMetrics.modalTilePadding.horizontal)
                  .clamp(0.0, double.infinity)
            : double.infinity;
        final expandable =
            _expanded ||
            (plainMaxWidth.isFinite &&
                _isTruncated(
                  context: context,
                  text: label,
                  style: textStyle,
                  maxWidth: plainMaxWidth,
                ));
        if (!expandable) {
          return Padding(
            padding: AppControlMetrics.modalTilePadding.copyWith(
              top: AppSpacing.xxs,
            ),
            child: Text(
              label,
              maxLines: _collapsedMaxLines,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: AppSpacing.xxs),
            Semantics(
              button: true,
              expanded: _expanded,
              child: Material(
                type: MaterialType.transparency,
                child: AppEntryInkWell(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCard,
                  ),
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: AppControlMetrics.modalTileMinHeight(
                        theme.platform,
                      ),
                    ),
                    child: Padding(
                      padding: AppControlMetrics.modalTilePadding.add(
                        const EdgeInsets.symmetric(
                          vertical: AppControlMetrics.modalTileMinVerticalPadding,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              label,
                              maxLines: _expanded ? null : _collapsedMaxLines,
                              overflow: _expanded ? null : TextOverflow.ellipsis,
                              style: textStyle,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Icon(
                            _expanded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: AppControlMetrics.chipIconSize,
                            color: color,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
