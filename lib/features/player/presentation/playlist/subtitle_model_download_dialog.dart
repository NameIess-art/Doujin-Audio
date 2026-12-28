import '../../../../app/theme/app_design_tokens.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/widgets/app_buttons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/unified_popup_menu.dart';
import '../../application/subtitle_model_store.dart';

class SubtitleModelDownloadDialog extends ConsumerStatefulWidget {
  SubtitleModelDownloadDialog({
    super.key,
    required this.store,
    SubtitleModelSpec? spec,
    List<SubtitleModelSpec>? specs,
    required this.status,
    this.titleKey = 'subtitle_model_download_title',
    this.messageKey = 'subtitle_model_download_message',
  }) : assert(spec != null || (specs != null && specs.isNotEmpty)),
       specs = List<SubtitleModelSpec>.unmodifiable(
         specs ?? <SubtitleModelSpec>[spec!],
       );

  final SubtitleModelStore store;
  final List<SubtitleModelSpec> specs;
  final SubtitleModelStatus status;
  final String titleKey;
  final String messageKey;

  @override
  ConsumerState<SubtitleModelDownloadDialog> createState() =>
      _SubtitleModelDownloadDialogState();
}

class _SubtitleModelDownloadDialogState
    extends ConsumerState<SubtitleModelDownloadDialog> {
  bool _waiting = false;
  bool _failed = false;
  bool _cancelled = false;
  bool _runInBackground = false;
  Object? _lastError;
  bool _popped = false;

  void _dismiss(bool result) {
    if (_popped) return;
    final handle = AppMenuHandle.readOf(context);
    if (handle != null) {
      _popped = true;
      handle.dismiss(result);
      return;
    }
    final route = ModalRoute.of(context);
    if (route?.isCurrent == true) {
      _popped = true;
      Navigator.of(context).pop<bool>(result);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.store.bundleSnapshot(widget.specs).active) {
      _runInBackground = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_observeDownload(runInBackground: true));
      });
    }
  }

  @override
  void dispose() {
    if (_waiting && !_runInBackground && !_cancelled) {
      _cancelled = true;
      widget.store.cancelBundleDownload(widget.specs);
    }
    super.dispose();
  }

  Future<void> _observeDownload({bool runInBackground = false}) async {
    if (_waiting) return;
    setState(() {
      _waiting = true;
      _failed = false;
      _cancelled = false;
      _runInBackground = runInBackground;
      _lastError = null;
    });
    try {
      await widget.store.ensureBundle(
        widget.specs,
        isCancelled: () => _cancelled,
      );
      _waiting = false;
      if (mounted) _dismiss(true);
    } on SubtitleModelDownloadCancelled {
      if (mounted) {
        setState(() {
          _failed = false;
          _lastError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _failed = true;
          _lastError = error;
        });
      }
    } finally {
      if (mounted) setState(() => _waiting = false);
    }
  }

  void _continueInBackground() {
    _runInBackground = true;
    _dismiss(true);
  }

  void _cancelDownload() {
    _cancelled = true;
    widget.store.cancelBundleDownload(widget.specs);
    _dismiss(false);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final free = widget.status.availableBytes == null
        ? i18n.tr('subtitle_model_space_unknown')
        : '${(widget.status.availableBytes! / 1048576).ceil()} MiB';
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final progress = widget.store.bundleSnapshot(widget.specs);
        final downloading = progress.active || _waiting;
        final errorObject = progress.error ?? _lastError;
        final showError =
            !downloading &&
            (_failed ||
                (errorObject != null &&
                    errorObject is! SubtitleModelDownloadCancelled));
        final errorDetail =
            errorObject != null &&
                errorObject is! SubtitleModelDownloadCancelled
            ? errorObject.toString().trim()
            : '';
        return AppDialog(
          title: i18n.tr(widget.titleKey),
          icon: Icons.download_rounded,
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                i18n.tr(widget.messageKey, {
                  'size': '${(widget.status.bytes / 1048576).ceil()} MiB',
                  'free': free,
                }),
              ),
              if (downloading) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCapsule,
                  ),
                  minHeight: 6,
                  value: progress.fraction,
                ),
                const SizedBox(height: 8),
                Text(
                  i18n.tr('subtitle_model_download_progress', {
                    'received': (progress.received / 1048576).toStringAsFixed(
                      1,
                    ),
                    'total': (progress.total / 1048576).toStringAsFixed(1),
                  }),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (showError) ...[
                const SizedBox(height: 12),
                SelectableText(
                  i18n.tr('subtitle_model_download_failed'),
                  contextMenuBuilder: buildAppEditableTextMenu,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                if (errorDetail.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  SelectableText(
                    errorDetail,
                    key: const ValueKey('subtitle_model_download_error_detail'),
                    contextMenuBuilder: buildAppEditableTextMenu,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ],
          ),
          actions: AppDialogActions(
            children: [
              if (downloading) ...[
                AppSecondaryButton(
                  key: const ValueKey('subtitle_model_cancel_download'),
                  isDestructive: true,
                  onPressed: _cancelDownload,
                  label: i18n.tr('cancel'),
                ),
                AppPrimaryButton(
                  onPressed: _continueInBackground,
                  label: i18n.tr('subtitle_download_in_background'),
                ),
              ] else ...[
                AppSecondaryButton(
                  onPressed: () => _dismiss(false),
                  label: i18n.tr('cancel'),
                ),
                AppPrimaryButton(
                  onPressed: _observeDownload,
                  label: i18n.tr(showError ? 'retry' : 'confirm'),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
