import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:lottie/lottie.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../application/library_scanner_service.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../app/presentation/screen_view_models.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';

import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';

class LibraryEmptyState extends StatelessWidget {
  const LibraryEmptyState({
    super.key,
    required this.onImportLibrary,
    required this.onImportFolder,
    required this.onImportFile,
    required this.isBusy,
    this.activeImportScope,
    required this.bottomInset,
    this.topInset = AppSpacing.md,
    this.scrollController,
    this.physics,
  });

  final VoidCallback onImportLibrary;
  final VoidCallback onImportFolder;
  final VoidCallback onImportFile;
  final bool isBusy;
  final UiOperationScope? activeImportScope;
  final double bottomInset;
  final double topInset;
  final ScrollController? scrollController;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.maxHeight - topInset - bottomInset;
        final isCompactHeight = availableHeight > 0 && availableHeight < 520;
        final isWideCompact = isCompactHeight && constraints.maxWidth >= 560;
        final lottieSize = isCompactHeight ? 96.0 : 140.0;
        final fallbackSize = isCompactHeight ? 56.0 : 72.0;
        final verticalPadding = isCompactHeight ? 24.0 : 42.0;
        final importFolderButton = AppPrimaryButton(
          expanded: false,
          onPressed: isBusy ? null : onImportFolder,
          isLoading:
              isBusy &&
              activeImportScope == UiOperationScope.libraryImportFolder,
          icon: Icons.create_new_folder_rounded,
          label: i18n.tr('import_folder'),
        );
        final importFileButton = AppSecondaryButton(
          expanded: false,
          onPressed: isBusy ? null : onImportFile,
          isLoading:
              isBusy &&
              activeImportScope == UiOperationScope.libraryImportFiles,
          icon: Icons.upload_file_rounded,
          label: i18n.tr('import_file'),
        );
        final importLibraryButton = AppSecondaryButton(
          expanded: false,
          onPressed: isBusy ? null : onImportLibrary,
          isLoading:
              isBusy &&
              activeImportScope == UiOperationScope.libraryImportLibrary,
          icon: Icons.library_add_rounded,
          label: i18n.tr('import_library'),
        );
        final compactGap = isAndroid ? AppSpacing.xs : AppSpacing.sm;
        final regularGap = isAndroid ? AppSpacing.sm : AppSpacing.md;
        final buttonGap = isCompactHeight ? compactGap : regularGap;
        final actionsWidget = isWideCompact
            ? Wrap(
                spacing: AppSpacing.sm,
                runSpacing: compactGap,
                alignment: WrapAlignment.center,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 164),
                    child: importFolderButton,
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 164),
                    child: importFileButton,
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 164),
                    child: importLibraryButton,
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(width: double.infinity, child: importFolderButton),
                  SizedBox(height: buttonGap),
                  SizedBox(width: double.infinity, child: importFileButton),
                  SizedBox(height: buttonGap),
                  SizedBox(width: double.infinity, child: importLibraryButton),
                ],
              );
        final listView = ListView(
          controller: scrollController,
          primary:
              scrollController == null &&
              defaultTargetPlatform == TargetPlatform.windows,
          padding: EdgeInsets.fromLTRB(
            AppSpacing.xl,
            topInset,
            AppSpacing.xl,
            bottomInset,
          ),
          physics: physics ?? const ClampingScrollPhysics(),
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: availableHeight > 0 ? availableHeight : 0,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isWideCompact ? 620 : 520,
                  ),
                  child: Container(
                    key: const ValueKey('library_empty_state_card'),
                    width: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        AppDesignTokens.of(context).radiusOverlay,
                      ),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          cs.surfaceContainerHigh.withValues(alpha: 0.6),
                          cs.surfaceContainerLow.withValues(alpha: 0.4),
                        ],
                      ),
                      border: Border.all(
                        color: appOverlayBorderColor(cs, tokens),
                      ),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: AppSpacing.xl,
                        vertical: verticalPadding,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Lottie.asset(
                            'assets/lottie/empty_library.json',
                            animate: !MediaQuery.disableAnimationsOf(context),
                            width: lottieSize,
                            height: lottieSize,
                            fit: BoxFit.contain,
                            errorBuilder: (context, error, stackTrace) {
                              return Container(
                                width: fallbackSize,
                                height: fallbackSize,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      cs.primaryContainer,
                                      cs.primaryContainer.withValues(
                                        alpha: 0.8,
                                      ),
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppDesignTokens.of(context).radiusControl,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: cs.primary.withValues(alpha: 0.12),
                                      blurRadius: 20,
                                      offset: const Offset(0, 8),
                                    ),
                                  ],
                                ),
                                child: Icon(
                                  Icons.audio_file_rounded,
                                  size: isCompactHeight ? 28 : 36,
                                  color: cs.onPrimaryContainer,
                                ),
                              );
                            },
                          ),
                          SizedBox(
                            height: isCompactHeight
                                ? AppSpacing.md
                                : AppSpacing.xl,
                          ),
                          Text(
                            i18n.tr('no_audio_files'),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.5,
                                ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            i18n.tr('import_audio_hint'),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  height: 1.4,
                                ),
                          ),
                          SizedBox(height: isCompactHeight ? 18 : 28),
                          actionsWidget,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
        return scrollController == null
            ? listView.withWindowsSmoothScroll()
            : listView;
      },
    );
  }
}

class LibraryLoadingSkeleton extends ConsumerWidget {
  const LibraryLoadingSkeleton({
    super.key,
    required this.bottomInset,
    required this.topInset,
  });

  final double bottomInset;
  final double topInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LibrarySkeletonListView(
      topInset: topInset,
      bottomInset: bottomInset,
      displayMode: ref.watch(workLibraryDisplayModeProvider),
    );
  }
}

class LibraryScanProgressFeedback extends StatefulWidget {
  const LibraryScanProgressFeedback({
    super.key,
    required this.i18n,
    required this.scanState,
    required this.onCancel,
  });
  final AppLanguageProvider i18n;
  final LibraryScanUiState scanState;
  final VoidCallback onCancel;

  @override
  State<LibraryScanProgressFeedback> createState() =>
      _LibraryScanProgressFeedbackState();
}

class _LibraryScanProgressFeedbackState
    extends State<LibraryScanProgressFeedback> {
  bool _cancelling = false;

  @override
  void didUpdateWidget(covariant LibraryScanProgressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_cancelling &&
        (widget.scanState.stage == FolderScanStage.idle ||
            (oldWidget.scanState.stage == FolderScanStage.idle &&
                widget.scanState.stage != FolderScanStage.idle) ||
            widget.scanState.source != oldWidget.scanState.source)) {
      _cancelling = false;
    }
  }

  void _handleCancel() {
    if (_cancelling) return;
    setState(() => _cancelling = true);
    widget.onCancel();
  }

  @override
  Widget build(BuildContext context) {
    final i18n = widget.i18n;
    final scanState = widget.scanState;
    final total = scanState.total;
    final stageLabel = i18n.tr(switch (scanState.stage) {
      FolderScanStage.preparing => 'scan_stage_preparing',
      FolderScanStage.enumerating => 'scan_stage_enumerating',
      FolderScanStage.merging => 'scan_stage_merging',
      FolderScanStage.saving => 'scan_stage_saving',
      FolderScanStage.preparingWorks => 'scan_stage_preparing_works',
      FolderScanStage.loadingCovers => 'scan_stage_covers',
      FolderScanStage.idle => 'scanning_title',
    });
    final processedLabel = total == null
        ? i18n.tr('scan_processed', {'processed': scanState.processed})
        : i18n.tr('scan_processed_total', {
            'processed': scanState.processed,
            'total': total,
          });
    return AppOperationFeedback(
      key: const ValueKey('library_scan_progress_feedback'),
      active: scanState.isScanning && !scanState.isBackgroundScanning,
      persistent: true,
      message: '$stageLabel\n$processedLabel',
      tone: AppFeedbackTone.info,
      icon: Icons.folder_open_rounded,
      actionLabel: i18n.tr('scan_cancel'),
      onAction: _cancelling ? null : _handleCancel,
    );
  }
}
