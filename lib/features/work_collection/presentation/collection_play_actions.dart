import '../../player/presentation/queue_picker.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_edit_panel.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../asmr/presentation/asmr_providers.dart';
import '../../asmr/presentation/asmr_work_detail_sheet.dart';
import '../../library/presentation/audio_detail_sheet.dart';
import '../../library/presentation/remote_library_work_detail.dart';
import '../../library/presentation/library_providers.dart';
import '../../player/domain/playback_queue.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/collection_playback.dart';
import '../domain/collection_work.dart';

Future<void> openCollectionWork(
  BuildContext context,
  WidgetRef ref,
  CollectionWork work,
) async {
  if (work.lan case final peer?) {
    await openRemoteLibraryWorkDetail(context, peer);
  } else if (work.target case final target?) {
    await showAudioDetailSheet(context, target, initialCoverPath: work.cover);
  } else if (work.online case final online?) {
    await showAsmrWorkDetailSheet(context, online);
  }
}

Future<void> addCollectionWorksToPlaylist(
  BuildContext context,
  WidgetRef ref,
  List<CollectionWork> works, {
  VoidCallback? onAdded,
}) async {
  if (works.isEmpty || !ref.read(coreRuntimeReadyProvider)) return;
  const scope = UiOperationScope('collection:add-playlist');
  final operations = ref.read(uiOperationServiceProvider);
  if (operations.isBusy(scope)) return;
  final language = ref.read(appLanguageProviderInstanceProvider);
  final library = ref.read(libraryFacadeProvider);
  final removals = ref.read(undoableRemovalServiceProvider);
  final playback = ref.read(playbackFacadeProvider);
  final remote = ref.read(remoteLibraryControllerProvider);
  final online = ref.read(asmrPlaybackCoordinatorProvider);
  final (:added, :label) = await operations.run(
    scope: scope,
    labelKey: 'loading_dot',
    cancelPrevious: false,
    task: (_) => addCollectionSessions(
      works,
      library: library,
      removals: removals,
      playback: playback,
      remote: remote,
      online: online,
    ),
  );
  if (!context.mounted) return;
  final failed = works.length - added;
  if (added > 0) onAdded?.call();
  final String message;
  if (added == 0) {
    message = language.tr('operation_failed_retry');
  } else if (failed > 0) {
    message = language.tr('playlist_partial_add', {
      'success': added,
      'failed': failed,
    });
  } else if (works.length == 1) {
    message = language.tr('session_created', {'name': label});
  } else {
    message = language.tr('batch_added_to_playlist', {'count': added});
  }
  showAppSnackBar(
    context,
    message,
    tone: failed == 0 ? AppFeedbackTone.success : AppFeedbackTone.warning,
    icon: failed == 0 ? Icons.queue_music_rounded : Icons.error_outline_rounded,
  );
}

Future<CollectionWork?> lookupCollectionWork(
  BuildContext context,
  WidgetRef ref,
  String code,
) async {
  final language = ref.read(appLanguageProviderInstanceProvider);
  final digits = AudioDetail.rjCodeDigits(code);
  if (digits == null || AudioDetail.findRjCodeInText('RJ$digits') == null) {
    showAppSnackBar(
      context,
      language.tr('collection_invalid_code'),
      tone: AppFeedbackTone.warning,
    );
    return null;
  }
  final rj = 'RJ$digits';
  final online = ref.read(asmrLibraryControllerProvider);
  try {
    if (online == null) throw StateError('Online catalog unavailable');
    await online.initializeForVisiblePage();
    final result = await online.findWorkByRjCode(rj);
    if (result != null) return CollectionWork.online(result);
    if (context.mounted) {
      showAppSnackBar(
        context,
        language.tr('audio_detail_asmr_work_not_found', {'rj': rj}),
        tone: AppFeedbackTone.warning,
      );
    }
  } catch (error, stack) {
    AppLogService.warning(
      'collection_lookup_failed',
      error: error,
      stackTrace: stack,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        language.tr('operation_failed_retry'),
        tone: AppFeedbackTone.warning,
      );
    }
  }
  return null;
}

Future<void> playCollection(
  BuildContext context,
  WidgetRef ref,
  List<CollectionWork> works, {
  required String name,
  bool createQueue = false,
}) async {
  final language = ref.read(appLanguageProviderInstanceProvider);
  if (works.isEmpty) {
    showAppSnackBar(
      context,
      language.tr('collection_no_tracks'),
      tone: AppFeedbackTone.warning,
    );
    return;
  }
  CollectionQueueOptions? queue;
  if (createQueue) {
    queue = await _chooseQueue(context, language, name);
    if (!context.mounted || queue == null) return;
  }
  final playback = ref.read(playbackFacadeProvider);
  final pending = _prepareWorks(context, ref, works);
  try {
    final started = await launchCollection(playback, pending, queue: queue);
    final entries = await pending;
    if (!context.mounted || entries == null) return;
    final skipped = works.length - entries.length;
    if (entries.isEmpty || !started || skipped > 0) {
      final message = entries.isEmpty
          ? language.tr('collection_no_tracks')
          : !started
          ? language.tr(
              createQueue
                  ? 'collection_queue_paused'
                  : 'operation_failed_retry',
            )
          : language.tr('collection_skip_count', {'count': skipped});
      showAppSnackBar(context, message, tone: AppFeedbackTone.warning);
    } else if (queue != null) {
      showAppSnackBar(
        context,
        language.tr('collection_queue_created', {'name': queue.name}),
        tone: AppFeedbackTone.success,
      );
    }
  } catch (error, stack) {
    AppLogService.warning(
      'collection_playback_failed',
      error: error,
      stackTrace: stack,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        language.tr('operation_failed_retry'),
        tone: AppFeedbackTone.warning,
      );
    }
  }
}

Future<CollectionQueueOptions?> _chooseQueue(
  BuildContext context,
  AppLanguageProvider language,
  String initialName,
) {
  final header = AppEditPanelHeader(
    icon: Icons.queue_music_rounded,
    title: language.tr('add_playback_queue'),
  );
  var name = initialName;
  var autoPlay = true;
  return showAppInputPanel<CollectionQueueOptions>(
    context: context,
    header: header,
    preferredHeight: null,
    builder: (dialog, _) => StatefulBuilder(
      builder: (context, refresh) {
        void submit() {
          if (name.trim().isNotEmpty) {
            Navigator.pop(dialog, (name: name.trim(), autoPlay: autoPlay));
          }
        }

        return AppEditPanelForm(
          scrollable: false,
          header: header,
          fields: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                contextMenuBuilder: buildAppEditableTextMenu,
                initialValue: initialName,
                decoration: InputDecoration(
                  labelText: language.tr('edit_queue_name'),
                ),
                autofocus: true,
                onChanged: (value) => refresh(() => name = value),
                onFieldSubmitted: (_) => submit(),
              ),
              const SizedBox(height: 8),
              Theme(
                data: AppEntryInkWell.entryTheme(context),
                child: ListTileTheme.merge(
                  minTileHeight: AppControlMetrics.modalTileMinHeight(
                    Theme.of(context).platform,
                  ),
                  minVerticalPadding:
                      AppControlMetrics.modalTileMinVerticalPadding,
                  child: CheckboxListTile(
                    contentPadding: AppControlMetrics.modalTilePadding,
                    title: Text(language.tr('collection_autoplay')),
                    value: autoPlay,
                    onChanged: (value) =>
                        refresh(() => autoPlay = value == true),
                  ),
                ),
              ),
            ],
          ),
          cancelLabel: language.tr('cancel'),
          submitLabel: language.tr('confirm'),
          onCancel: () => Navigator.pop(dialog),
          onSubmit: name.trim().isEmpty ? null : submit,
        );
      },
    ),
  );
}

Future<List<PlaybackQueueEntry>?> _prepareWorks(
  BuildContext context,
  WidgetRef ref,
  List<CollectionWork> works,
) {
  final language = ref.read(appLanguageProviderInstanceProvider);
  final selected = List.of(works);
  final display = ref.read(workNameDisplayProvider);
  final remote = ref.read(remoteLibraryControllerProvider);
  final library = ref.read(libraryFacadeProvider);
  final online = ref.read(asmrLibraryControllerProvider);
  final removals = ref.read(undoableRemovalServiceProvider);
  return showAppDialog<List<PlaybackQueueEntry>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => QueuePreparation<List<PlaybackQueueEntry>>(
      language: language,
      total: selected.length,
      prepare: (cancelled, report) => resolveCollectionEntries(
        selected,
        display: display,
        cancelled: cancelled,
        report: report,
        load: (work) => work.lan != null
            ? remote.loadPlayableTracks(work.lan!)
            : collectionTracks(work, library, online, removals.state),
      ),
    ),
  );
}

Future<void> addWorksToQueue(
  BuildContext context,
  WidgetRef ref,
  List<CollectionWork> works, {
  String? queueName,
  VoidCallback? onAdded,
}) => choosePlaybackQueue(
  context,
  ref,
  () async {
    if (works.isEmpty) return (entries: <PlaybackQueueEntry>[], skipped: 0);
    final entries = await _prepareWorks(context, ref, works);
    if (entries == null) return null;
    return (entries: entries, skipped: works.length - entries.length);
  },
  queueName: queueName,
  onAdded: onAdded,
);
