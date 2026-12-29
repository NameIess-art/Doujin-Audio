import '../../../app/theme/app_styles.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/ui/color_contrast.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/music_track.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/interaction_effects.dart';
import '../../../core/widgets/destination_picker.dart';
import '../../../core/widgets/app_feedback.dart';
import '../domain/playback_queue.dart';
import 'playback_providers.dart';
import 'playlist/playback_queue_edit_page.dart';
import 'playlist/playlist_shared_helpers.dart';

typedef QueueAddition = ({List<PlaybackQueueEntry> entries, int skipped});

Future<void> addAudioToQueue(
  BuildContext context,
  WidgetRef ref,
  Future<MusicTrack?> Function() load,
) => choosePlaybackQueue(context, ref, () async {
  final track = await load();
  return (
    entries: [if (track != null) PlaybackQueueEntry.forTrack(track)],
    skipped: track == null ? 1 : 0,
  );
});

Future<void> choosePlaybackQueue(
  BuildContext context,
  WidgetRef ref,
  Future<QueueAddition?> Function() prepare, {
  Set<String> exclude = const {},
  String? queueName,
  VoidCallback? onCreated,
  VoidCallback? onAdded,
}) async {
  final lang = ref.read(appLanguageProviderInstanceProvider);
  final playback = ref.read(playbackFacadeProvider);
  final removals = ref.read(undoableRemovalServiceProvider);
  bool hidden(String id) =>
      removals.state.isHidden(playbackSessionRemovalKey(id));
  final queues = {
    for (final session in playback.sessions.values)
      if (!exclude.contains(session.id) && !hidden(session.id))
        session.id: ?session.playbackQueue,
  };
  final targets = queues.entries.toList(growable: false);
  String? selected;
  final choice = Completer<String?>();
  String? createdId;
  bool creating = false;
  bool closed = false;
  bool committing = false;
  AppMenuHandle? menuHandle;
  late BuildContext panel;
  late StateSetter updatePanel;

  Widget picker(BuildContext dialog, StateSetter refresh) => DestinationPicker(
    centered: true,
    title: lang.tr('append_playback_queue'),
    icon: Icons.playlist_add_rounded,
    emptyLabel: targets.isEmpty ? lang.tr('no_queue_targets') : null,
    createButton: TextButton.icon(
      style: appCompactTextButtonStyle(
        platform: Theme.of(dialog).platform,
      ),
      key: const ValueKey('queue_target_new'),
      icon: Icon(
        creating ? Icons.hourglass_top_rounded : Icons.playlist_add_rounded,
      ),
      label: Text(lang.tr('new_playback_queue')),
      onPressed: () {
        if (choice.isCompleted) return;
        refresh(() => creating = true);
        choice.complete(null);
      },
    ),
    list: RadioGroup<String>(
      groupValue: selected,
      onChanged: (id) => refresh(() => selected = id),
      child: Theme(
        data: AppEntryInkWell.entryTheme(dialog),
        child: ListView.builder(
          padding: AppBottomSheet.horizontalPadding,
          shrinkWrap: true,
          itemCount: targets.length,
          itemBuilder: (context, index) {
            final target = targets[index];
            final color = target.value.colorValue;
            return RadioListTile<String>(
              key: ValueKey('queue_target_${target.key}'),
              value: target.key,
              contentPadding: AppControlMetrics.modalTilePadding,
              controlAffinity: ListTileControlAffinity.trailing,
              activeColor: color == null
                  ? null
                  : appReadableAccentColor(
                      Color(color),
                      appFloatingSurfaceColor(Theme.of(context).colorScheme),
                    ),
              title: Text(
                target.value.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                lang.tr('audio_count', {'count': target.value.trackCount}),
              ),
            );
          },
        ),
      ),
    ),
    actions: AppBottomSheetActions(
      cancelLabel: lang.tr('cancel'),
      confirmLabel: lang.tr('confirm'),
      onCancel: () => AppMenuHandle.dismissOf(dialog),
      onConfirm: selected == null
          ? null
          : () => AppMenuHandle.dismissOf(dialog, selected),
    ),
  );

  // Keep the picker mounted while the source loads. Creation may outlast
  // a route's entire exit animation, especially for remote tracks.
  final dismissed = showAppOverlayPanel<String>(
    context: context,
    avoidViewInsets: false,
    builder: (_) => StatefulBuilder(
      builder: (dialog, refresh) {
        menuHandle ??= AppMenuHandle.maybeOf(dialog);
        panel = dialog;
        updatePanel = refresh;
        final id = createdId;
        final effects = AppInteractionEffects.of(dialog);
        final duration = MediaQuery.disableAnimationsOf(dialog)
            ? Duration.zero
            : effects.menuSwitchEnterDuration;
        return PopScope(
          canPop: !committing,
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: kAppFadeCurve,
            switchOutCurve: kAppFadeCurve,
            layoutBuilder: (current, previous) => AnimatedSize(
              alignment: Alignment.topCenter,
              clipBehavior: Clip.none,
              duration: duration,
              curve: kAppFadeCurve,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  for (final child in [...previous, ?current])
                    KeyedSubtree(
                      key: child.key,
                      child: child == current
                          ? buildAppPageActivity(
                              child,
                              interactive: !creating || id != null,
                              tickersEnabled: true,
                            )
                          : Align(
                              widthFactor: 0,
                              heightFactor: 0,
                              child: buildAppPageActivity(
                                child,
                                interactive: false,
                                tickersEnabled: true,
                              ),
                            ),
                    ),
                ],
              ),
            ),
            transitionBuilder: (child, animation) =>
                AppFadeTransition(opacity: animation, child: child),
            child: id == null
                ? picker(dialog, refresh)
                : PlaybackQueueEditPage(
                    sessionId: id,
                    mode: QueueEditMode.createdFromSelection,
                    returnContext: context,
                  ),
          ),
        );
      },
    ),
  );
  unawaited(
    dismissed.then((id) {
      closed = true;
      if (!choice.isCompleted) choice.complete(id);
    }),
  );
  final existing = await choice.future;
  if (!creating && existing == null) return;
  String? createdQueueId;
  try {
    if (!context.mounted || (creating && closed)) return;
    final batch = await prepare();
    if (!context.mounted || batch == null || (creating && closed)) return;
    committing = true;
    if (!closed && panel.mounted) updatePanel(() {});
    final queueCount = playback.sessions.values.where((s) => s.isPlaybackQueue);
    final id =
        existing ??
        (batch.entries.isEmpty
            ? null
            : createdQueueId = playback
                  .createPlaybackQueue(
                    queueName ??
                        lang.tr('default_playback_queue_name', {
                          'number': queueCount.length + 1,
                        }),
                  )
                  .id);
    final queue = playback.sessions[id]?.playbackQueue;
    final added =
        id != null &&
        queue != null &&
        !hidden(id) &&
        await playback.addPlaybackQueueEntries(id, batch.entries);
    if (!added && createdQueueId != null) {
      unawaited(playback.removeSession(createdQueueId));
      createdQueueId = null;
    }
    if (!context.mounted) return;
    if (added) {
      createdQueueId = null;
      showAppSnackBar(
        context,
        lang.tr(
          batch.skipped == 0 ? 'queue_append_success' : 'queue_append_partial',
          {
            'name': queue.name,
            'count': batch.entries.length,
            'skipped': batch.skipped,
          },
        ),
        tone: batch.skipped == 0
            ? AppFeedbackTone.success
            : AppFeedbackTone.warning,
      );
      if (existing == null) {
        if (!closed && panel.mounted) updatePanel(() => createdId = id);
        onCreated?.call();
      }
      onAdded?.call();
      return;
    }
  } catch (error, stack) {
    if (createdQueueId != null) {
      unawaited(playback.removeSession(createdQueueId));
      createdQueueId = null;
    }
    AppLogService.warning(
      'queue_append_failed',
      error: error,
      stackTrace: stack,
    );
  } finally {
    committing = false;
    if (!closed && panel.mounted) {
      updatePanel(() {});
    }
    if (creating && createdId == null && !closed && panel.mounted) {
      menuHandle?.dismiss();
    } else if (!creating) {
      menuHandle?.dismiss();
    }
  }
  if (context.mounted) {
    showAppSnackBar(
      context,
      lang.tr('operation_failed_retry'),
      tone: AppFeedbackTone.warning,
    );
  }
}

class QueuePreparation<T> extends StatefulWidget {
  const QueuePreparation({
    super.key,
    required this.language,
    required this.total,
    required this.prepare,
  });
  final AppLanguageProvider language;
  final int total;
  final Future<T> Function(bool Function(), void Function(int)) prepare;

  @override
  State<QueuePreparation<T>> createState() => _QueuePreparationState<T>();
}

class _QueuePreparationState<T> extends State<QueuePreparation<T>> {
  int _done = 0;
  bool _cancelled = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      final handle = AppMenuHandle.readOf(context);
      bool cancelled() =>
          !mounted ||
          _cancelled ||
          !(handle?.isActive ?? route?.isActive ?? false);
      final result = await widget.prepare(cancelled, (value) {
        if (!mounted || cancelled()) return;
        setState(() => _done = value);
      });
      if (!mounted || cancelled()) return;
      if (handle != null) {
        handle.dismiss(result);
      } else if (route?.isCurrent == true) {
        Navigator.pop(context, result);
      }
    });
  }

  @override
  Widget build(BuildContext context) => AppDialog(
    title: widget.language.tr('collection_preparing', {
      'done': _done,
      'total': widget.total,
    }),
    icon: Icons.queue_music_rounded,
    content: LinearProgressIndicator(
      value: widget.total <= 0 ? 0 : (_done / widget.total).clamp(0.0, 1.0),
      borderRadius: BorderRadius.circular(
        AppDesignTokens.of(context).radiusCapsule,
      ),
    ),
    actions: AppDialogActions(
      children: [
        AppSecondaryButton(
          onPressed: () {
            _cancelled = true;
            final handle = AppMenuHandle.readOf(context);
            if (handle != null) {
              handle.dismiss();
            } else if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          },
          label: widget.language.tr('cancel'),
        ),
      ],
    ),
  );
}
