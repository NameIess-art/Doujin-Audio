import 'dart:async';

import '../../../app/presentation/app_presentation_providers.dart';
import 'settings_providers.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../asmr/domain/asmr_download.dart';

class AsmrDownloadFolderNameSettingsSheet extends ConsumerStatefulWidget {
  const AsmrDownloadFolderNameSettingsSheet({super.key});

  @override
  ConsumerState<AsmrDownloadFolderNameSettingsSheet> createState() =>
      _AsmrDownloadFolderNameSettingsSheetState();
}

class _AsmrDownloadFolderNameSettingsSheetState
    extends ConsumerState<AsmrDownloadFolderNameSettingsSheet> {
  late final List<AsmrDownloadFolderNameField> _selected;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _selected = ref
        .read(settingsRepositoryProvider)
        .asmrDownloadFolderNameFields
        .toList(growable: true);
  }

  Future<void> _confirm() async {
    if (_saving) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent != true) return;
    setState(() => _saving = true);
    final saved = await _persistSelection();
    if (!mounted) return;
    setState(() => _saving = false);
    if (saved && route?.isCurrent == true) Navigator.of(context).pop();
  }

  Future<bool> _persistSelection() async {
    final snapshot = List<AsmrDownloadFolderNameField>.unmodifiable(_selected);
    final saved = await saveSettingsWithFeedback(
      context,
      () => ref
          .read(settingsRepositoryProvider)
          .setAsmrDownloadFolderNameFields(snapshot),
    );
    if (!saved && mounted) {
      setState(() {
        _selected
          ..clear()
          ..addAll(
            ref.read(settingsRepositoryProvider).asmrDownloadFolderNameFields,
          );
      });
      return false;
    }
    return saved;
  }

  void _remove(AsmrDownloadFolderNameField field) {
    if (_saving || _selected.length == 1) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() => _selected.remove(field));
  }

  void _add(AsmrDownloadFolderNameField field) {
    if (_saving || _selected.contains(field)) return;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    setState(() => _selected.add(field));
  }

  void _reorder(int oldIndex, int newIndex) {
    if (_saving) return;
    setState(() {
      if (newIndex > oldIndex) newIndex--;
      final field = _selected.removeAt(oldIndex);
      _selected.insert(newIndex, field);
    });
  }

  String _previewFolderName(AppLanguageProvider i18n) {
    return _selected
        .map((field) {
          return switch (field) {
            AsmrDownloadFolderNameField.rjCode => 'RJ01234567',
            AsmrDownloadFolderNameField.voiceActors =>
              asmrDownloadFolderNameFieldLabel(i18n, field),
            AsmrDownloadFolderNameField.circleName =>
              asmrDownloadFolderNameFieldLabel(i18n, field),
            AsmrDownloadFolderNameField.workTitle =>
              asmrDownloadFolderNameFieldLabel(i18n, field),
          };
        })
        .join(' - ');
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final optionShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tokens.radiusCard),
    );
    final unselected = AsmrDownloadFolderNameField.values
        .where((field) => !_selected.contains(field))
        .toList(growable: false);
    final preview = _previewFolderName(i18n);

    return PopScope(
      canPop: !_saving,
      child: SafeArea(
        top: false,
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: AppBottomSheet.headerPadding,
                child: AppBottomSheetHeader(
                  icon: Icons.drive_file_rename_outline_rounded,
                  iconKey: const ValueKey(
                    'asmr_download_folder_name_header_icon',
                  ),
                  title: i18n.tr('asmr_download_folder_name_setting'),
                ),
              ),
              Flexible(
                child: Theme(
                  data: AppEntryInkWell.entryTheme(context),
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.fromLTRB(
                      AppBottomSheet.contentPadding.left,
                      0,
                      AppBottomSheet.contentPadding.right,
                      8,
                    ),
                    children: [
                    Text(
                      i18n.tr('asmr_download_folder_name_hint'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
              const SizedBox(height: 10),
              DecoratedBox(
                key: const ValueKey('asmr_download_folder_name_preview'),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(tokens.radiusCard),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(
                      alpha: tokens.standardBorderAlpha,
                    ),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: 18,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          i18n.tr('asmr_download_folder_preview', {
                            'preview': preview,
                          }),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                proxyDecorator: (child, _, _) => Material(
                  color: cs.surfaceContainerHighest,
                  shape: tokens.highContrast || tokens.pureBlack
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            tokens.radiusCard,
                          ),
                          side: BorderSide(
                            color: appOverlayBorderColor(
                              cs,
                              tokens,
                              elevated: true,
                            ),
                          ),
                        )
                      : optionShape,
                  clipBehavior: Clip.antiAlias,
                  elevation: 4,
                  child: child,
                ),
                itemCount: _selected.length,
                onReorderStart: (_) => unawaited(
                  AppInteractionFeedback.trigger(
                    AppInteractionFeedbackType.confirmation,
                  ),
                ),
                onReorder: _reorder,
                itemBuilder: (context, index) {
                  final field = _selected[index];
                  return CheckboxListTile(
                    key: ValueKey(('selected', field)),
                    shape: optionShape,
                    value: true,
                    onChanged: !_saving && _selected.length > 1
                        ? (_) => _remove(field)
                        : null,
                    title: Text(
                      softWrap: true,
                      overflow: TextOverflow.visible,
                      asmrDownloadFolderNameFieldLabel(i18n, field),
                    ),
                    secondary: ReorderableDragStartListener(
                      index: index,
                      enabled: !_saving,
                      child: Semantics(
                        button: true,
                        label: asmrDownloadFolderNameFieldLabel(i18n, field),
                        hint: i18n.tr('asmr_download_folder_name_hint'),
                        child: MouseRegion(
                          cursor: _saving
                              ? SystemMouseCursors.basic
                              : SystemMouseCursors.grab,
                          child: SizedBox.square(
                            dimension: kMinInteractiveDimension,
                            child: Center(
                              child: Icon(
                                Icons.drag_handle_rounded,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                    checkboxShape: const CircleBorder(),
                    visualDensity: const VisualDensity(vertical: -1),
                    activeColor: cs.primary,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                  );
                },
              ),
              for (final field in unselected)
                CheckboxListTile(
                  key: ValueKey(('unselected', field)),
                  shape: optionShape,
                  value: false,
                  onChanged: _saving ? null : (_) => _add(field),
                  title: Text(
                    softWrap: true,
                    overflow: TextOverflow.visible,
                    asmrDownloadFolderNameFieldLabel(i18n, field),
                  ),
                  controlAffinity: ListTileControlAffinity.leading,
                  checkboxShape: const CircleBorder(),
                  visualDensity: const VisualDensity(vertical: -1),
                  activeColor: cs.primary,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                  ),
                ),
                  ],
                  ),
                ),
              ),
              Padding(
                padding: AppBottomSheet.contentPadding,
                child: AppBottomSheetActions(
                  key: const ValueKey('asmr_download_folder_name_actions'),
                  cancelKey: const ValueKey(
                    'asmr_download_folder_name_cancel',
                  ),
                  confirmKey: const ValueKey(
                    'asmr_download_folder_name_confirm',
                  ),
                  cancelLabel: i18n.tr('cancel'),
                  confirmLabel: i18n.tr('confirm'),
                  onCancel: _saving ? null : () => Navigator.of(context).pop(),
                  onConfirm: _saving ? null : _confirm,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String asmrDownloadFolderNameFieldLabel(
  AppLanguageProvider i18n,
  AsmrDownloadFolderNameField field,
) {
  return switch (field) {
    AsmrDownloadFolderNameField.rjCode => i18n.tr(
      'asmr_download_folder_field_rj_code',
    ),
    AsmrDownloadFolderNameField.voiceActors => i18n.tr(
      'asmr_download_folder_field_voice_actors',
    ),
    AsmrDownloadFolderNameField.circleName => i18n.tr(
      'asmr_download_folder_field_circle_name',
    ),
    AsmrDownloadFolderNameField.workTitle => i18n.tr(
      'asmr_download_folder_field_work_title',
    ),
  };
}
