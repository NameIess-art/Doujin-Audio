import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/time_text_formatters.dart';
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
    this.allowRename = true,
    required this.metadata,
    required this.folderNameController,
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
  final bool allowRename;
  final DlsiteMetadata? metadata;
  final TextEditingController folderNameController;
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
    final fields = Column(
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
              errorText: validate && folderNameController.text.trim().isEmpty
                  ? i18n.tr('metadata_invalid_name')
                  : null,
            ),
          ),
        _ReviewTextField(
          key: editing
              ? const ValueKey<String>('metadata_edit_audio_detail_work_title')
              : null,
          controller: titleController,
          label: i18n.tr('audio_detail_work_title'),
        ),
        if (editing)
          _ReviewTextField(
            key: const ValueKey<String>('metadata_edit_audio_detail_rj_code'),
            controller: rjDigitsController,
            label: i18n.tr('audio_detail_rj_code'),
            rjDigitsOnly: true,
          )
        else ...[
          _ReviewRjCodeLine(
            digits: AudioDetail.rjCodeDigits(metadata?.rjCode ?? '') ?? '',
          ),
          const SizedBox(height: 12),
        ],
        _ReviewTextField(
          key: editing
              ? const ValueKey<String>('metadata_edit_audio_detail_circle_name')
              : null,
          controller: circleController,
          label: i18n.tr('audio_detail_circle_name'),
        ),
        _ReviewTextField(
          key: editing
              ? const ValueKey<String>(
                  'metadata_edit_audio_detail_voice_actors',
                )
              : null,
          controller: voiceActorsController,
          label: i18n.tr('audio_detail_voice_actors'),
          hint: i18n.tr('audio_detail_multi_hint'),
        ),
        _ReviewTextField(
          key: editing
              ? const ValueKey<String>('metadata_edit_audio_detail_tags')
              : null,
          controller: tagsController,
          label: i18n.tr('audio_detail_tags'),
          hint: i18n.tr('audio_detail_multi_hint'),
        ),
        KeyedSubtree(
          key: releaseDateFieldKey,
          child: _ReviewTextField(
            key: editing
                ? const ValueKey<String>(
                    'metadata_edit_audio_detail_release_date',
                  )
                : null,
            controller: releaseDateController,
            label: i18n.tr('audio_detail_release_date'),
            hint: 'YYYY-MM-DD',
            errorText:
                validate &&
                    metadataDateErrorKey(releaseDateController.text) != null
                ? i18n.tr('metadata_invalid_date')
                : null,
          ),
        ),
        KeyedSubtree(
          key: durationFieldKey,
          child: _ReviewTextField(
            key: editing
                ? const ValueKey<String>('metadata_edit_card_info_duration')
                : null,
            controller: durationController,
            label: i18n.tr('card_info_duration'),
            hint: 'HH:MM:SS',
            errorText:
                validate &&
                    metadataDurationErrorKey(durationController.text) != null
                ? i18n.tr('metadata_invalid_duration')
                : null,
          ),
        ),
        KeyedSubtree(
          key: ratingFieldKey,
          child: _ReviewTextField(
            key: editing
                ? const ValueKey<String>('metadata_edit_audio_detail_rating')
                : null,
            controller: ratingController,
            label: i18n.tr('audio_detail_rating'),
            errorText:
                validate &&
                    metadataRatingErrorKey(ratingController.text) != null
                ? i18n.tr('metadata_invalid_rating')
                : null,
          ),
        ),
      ],
    );
    return ExcludeFocus(
      excluding: !enabled,
      child: AbsorbPointer(absorbing: !enabled, child: fields),
    );
  }
}

class _ReviewRjCodeLine extends StatelessWidget {
  const _ReviewRjCodeLine({required this.digits});

  final String digits;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        border: Border.all(color: appOverlayBorderColor(cs, tokens)),
      ),
      child: Text.rich(
        rjCodeSpan(digits, markColor: cs.primary),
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
    this.rjDigitsOnly = false,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? errorText;
  final bool rjDigitsOnly;

  static final _rjInputFormatter = TextInputFormatter.withFunction((
    oldValue,
    newValue,
  ) {
    if (newValue.text.isEmpty) return newValue;
    if (AudioDetail.rjCodeDigits(newValue.text) == null) return oldValue;
    return FilteringTextInputFormatter.digitsOnly.formatEditUpdate(
      oldValue,
      newValue,
    );
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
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
          prefixIcon: rjDigitsOnly
              ? ExcludeSemantics(
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: Text.rich(
                      rjCodeSpan(
                        '',
                        markColor: Theme.of(context).colorScheme.primary,
                      ),
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}
