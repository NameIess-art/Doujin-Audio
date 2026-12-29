import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/widgets/top_page_header.dart' show AppLoadingTitle;
import '../../../../core/widgets/app_dialog.dart';
import '../../application/playback_subtitle_service.dart';
import '../../application/subtitle_generation.dart';
import '../../application/subtitle_model_store.dart';
import '../../../../core/widgets/unified_popup_menu.dart';

class SubtitleGenerationDialog extends ConsumerWidget {
  const SubtitleGenerationDialog({
    super.key,
    required PlaybackSubtitleService service,
  }) : _service = service;

  final PlaybackSubtitleService _service;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    return ListenableBuilder(
      listenable: Listenable.merge([_service, _service.modelStore]),
      builder: (context, _) {
        final job = _service.generationJob;
        if (job == null) {
          final handle = AppMenuHandle.readOf(context);
          if (handle?.isActive == true) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) handle?.dismiss();
            });
          }
          return const SizedBox.shrink();
        }
        final running = job.status == SubtitleGenerationStatus.running;
        final progress = job.progress;
        final model = switch (job.kind) {
          SubtitleDraftKind.script => _service.modelStore.snapshot(
            SubtitleModelStore.japaneseCtc,
          ),
          SubtitleDraftKind.transcription => _service.modelStore.bundleSnapshot(
            _service.activeAsrModel.bundleSpecs,
          ),
          SubtitleDraftKind.translation => null,
        };
        final downloading =
            running && progress?.stage == 'download' && model?.active == true;
        final fraction = downloading
            ? model!.fraction
            : switch (progress?.stage) {
                null || 'decoding' || 'loading' || 'saving' => null,
                _ => progress?.fraction,
              };
        const progressKey = ValueKey('subtitle_generation_progress');
        final stageKey = switch (progress?.stage) {
          'download' => 'subtitle_stage_download',
          'decoding' => 'subtitle_stage_decoding',
          'loading' => 'subtitle_stage_loading',
          'matching' => 'subtitle_stage_matching',
          'transcribing' => 'subtitle_stage_transcribing',
          'translating' => 'subtitle_stage_translating',
          'saving' => 'subtitle_stage_saving',
          _ => 'subtitle_generating',
        };
        final resultKey = switch (job.status) {
          SubtitleGenerationStatus.noMatch =>
            job.kind == SubtitleDraftKind.transcription
                ? 'subtitle_no_speech_detected'
                : 'subtitle_no_reliable_match',
          SubtitleGenerationStatus.cancelled => 'subtitle_task_cancelled',
          SubtitleGenerationStatus.failed => 'subtitle_task_failed',
          _ => 'subtitle_generation_ready',
        };
        return AppDialog(
          title: i18n.tr(switch (job.kind) {
            SubtitleDraftKind.script => 'subtitle_script_generate',
            SubtitleDraftKind.transcription => 'subtitle_transcribe_generate',
            SubtitleDraftKind.translation => 'subtitle_translate',
          }),
          icon: switch (job.kind) {
            SubtitleDraftKind.script => Icons.auto_awesome_rounded,
            SubtitleDraftKind.transcription => Icons.graphic_eq_rounded,
            SubtitleDraftKind.translation => Icons.translate_rounded,
          },
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                path.basename(job.trackPath),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: AppSpacing.sm),
              AppLoadingTitle(
                key: running && fraction == null ? progressKey : null,
                loading: running && fraction == null,
                child: Text(i18n.tr(running ? stageKey : resultKey)),
              ),
              if (job.status == SubtitleGenerationStatus.failed &&
                  (job.errorMessageKey != null ||
                      job.errorMessage != null)) ...[
                const SizedBox(height: 8),
                SelectableText(
                  contextMenuBuilder: buildAppEditableTextMenu,
                  job.errorMessageKey != null
                      ? i18n.tr(job.errorMessageKey!)
                      : job.errorMessage!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              if (running) ...[
                if (fraction != null) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    key: progressKey,
                    borderRadius: BorderRadius.circular(
                      AppDesignTokens.of(context).radiusCapsule,
                    ),
                    minHeight: 6,
                    value: fraction,
                  ),
                ],
                if (downloading ||
                    progress?.message.trim().isNotEmpty == true) ...[
                  const SizedBox(height: 8),
                  Text(
                    downloading
                        ? i18n.tr('subtitle_model_download_progress', {
                            'received': (model!.received / 1048576)
                                .toStringAsFixed(1),
                            'total': (model.total / 1048576).toStringAsFixed(1),
                          })
                        : progress!.message,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ],
          ),
          actions: AppDialogActions(
            children: [
              if (running) ...[
                AppSecondaryButton(
                  isDestructive: true,
                  onPressed:
                      job.cancellationRequested ||
                          (progress?.stage == 'saving' &&
                              job.kind != SubtitleDraftKind.translation)
                      ? null
                      : _service.cancelGeneration,
                  label: i18n.tr('subtitle_cancel_task'),
                ),
                AppPrimaryButton(
                  onPressed: () => Navigator.pop(context),
                  label: i18n.tr('subtitle_run_in_background'),
                ),
              ] else if (_service.canRetryGeneration) ...[
                AppSecondaryButton(
                  onPressed: () {
                    _service.clearGenerationJob();
                    Navigator.pop(context);
                  },
                  label: i18n.tr('close'),
                ),
                AppPrimaryButton(
                  key: const ValueKey('subtitle_generation_retry'),
                  onPressed: _service.retryGeneration,
                  label: i18n.tr('retry'),
                ),
              ] else
                AppPrimaryButton(
                  onPressed: () {
                    _service.clearGenerationJob();
                    Navigator.pop(context);
                  },
                  label: i18n.tr('close'),
                ),
            ],
          ),
        );
      },
    );
  }
}
