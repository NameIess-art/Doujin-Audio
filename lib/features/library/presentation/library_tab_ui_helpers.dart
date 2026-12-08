import '../../../app/presentation/app_presentation_providers.dart';
import 'library_removal_feedback.dart';
import 'library_providers.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/audio_detail.dart';
import '../domain/library_node.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/playlist_icon.dart';
import '../../../core/widgets/swipe_reveal_card.dart';
import '../../../core/widgets/top_page_header.dart';
import 'dlsite_metadata_batch_page.dart';
import '../application/library_facade.dart';

bool isSelectableLibraryNode(LibraryNode node) =>
    node is FolderNode && node.depth == 0 ||
    node is TrackNode && node.track.isSingle;

String selectionKeyForLibraryNode(LibraryNode node) =>
    PathMatcher.normalize(node.path);

List<LibraryBatchSelection> selectedLibraryNodeSelections(
  List<LibraryNode> nodes,
  Set<String> selectedPaths,
) {
  if (selectedPaths.isEmpty) return const [];
  final remainingPaths = Set<String>.of(selectedPaths);
  final selections = <LibraryBatchSelection>[];
  for (final node in nodes) {
    if (!isSelectableLibraryNode(node) ||
        !remainingPaths.remove(selectionKeyForLibraryNode(node))) {
      continue;
    }
    selections.add(LibraryBatchSelection.fromNode(node));
    if (remainingPaths.isEmpty) break;
  }
  return selections.toList(growable: false);
}

class LibraryBatchSelection {
  const LibraryBatchSelection({
    required this.path,
    required this.firstTrack,
    required this.target,
    required this.removalTarget,
  });

  factory LibraryBatchSelection.fromNode(LibraryNode node) {
    return switch (node) {
      FolderNode() => LibraryBatchSelection(
        path: node.path,
        firstTrack: node.firstTrack,
        target: AudioDetailTarget.libraryRootFolder(node.path),
        removalTarget: LibraryRemovalTarget.folder,
      ),
      TrackNode() => LibraryBatchSelection(
        path: node.path,
        firstTrack: node.track,
        target: AudioDetailTarget.singleAudioFile(node.track.path),
        removalTarget: LibraryRemovalTarget.track,
      ),
      _ => throw StateError('Unexpected library selection.'),
    };
  }

  final String path;
  final MusicTrack? firstTrack;
  final AudioDetailTarget target;
  final LibraryRemovalTarget removalTarget;
}

Future<void> runLibraryCardAction({
  required BuildContext context,
  required WidgetRef ref,
  required LibraryBatchSelection selection,
  required bool temporary,
}) async {
  final playback = ref.read(playbackFacadeProvider);
  final library = ref.read(libraryFacadeProvider);
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  final preparedTracks =
      temporary && library.resolvedPreparedWork(selection.target) != null
      ? await library.loadPreparedWorkTracks(selection.target)
      : null;
  final first = preparedTracks?.firstOrNull ?? selection.firstTrack;
  final track = first == null ? null : library.trackByPath(first.path) ?? first;
  if (track == null) return;
  final succeeded = temporary
      ? await playback.playDirect(
          preparedTracks ??
              (selection.removalTarget == LibraryRemovalTarget.folder
                  ? library
                        .loadLibraryFolderTree(selection.path)
                        .then(
                          (folder) => folder?.allTracks ?? const <MusicTrack>[],
                        )
                  : [track]),
        )
      : await playback.spawnSession(track);
  if (!context.mounted) return;
  if (!succeeded || !temporary) {
    showAppSnackBar(
      context,
      succeeded
          ? i18n.tr('session_created', {'name': track.displayName})
          : i18n.tr('operation_failed_retry'),
      tone: succeeded ? AppFeedbackTone.success : AppFeedbackTone.destructive,
      icon: succeeded ? Icons.queue_music_rounded : Icons.error_outline_rounded,
    );
  }
}

Future<void> addLibraryBatchSelectionsToPlaylist({
  required BuildContext context,
  required WidgetRef ref,
  required List<LibraryBatchSelection> selections,
  required VoidCallback exitSelectionMode,
}) async {
  if (selections.any((selection) => selection.firstTrack != null)) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
  }
  final playback = ref.read(playbackFacadeProvider);
  final library = ref.read(libraryFacadeProvider);
  var addedCount = 0;
  for (final selection in selections) {
    final first = selection.firstTrack;
    final track = first == null
        ? null
        : library.trackByPath(first.path) ?? first;
    if (track != null && await playback.spawnSession(track)) {
      addedCount += 1;
    }
  }
  if (!context.mounted) return;
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  exitSelectionMode();
  showAppSnackBar(
    context,
    addedCount > 0
        ? i18n.tr('batch_added_to_playlist', {'count': addedCount.toString()})
        : i18n.tr('operation_failed_retry'),
    tone: addedCount > 0
        ? AppFeedbackTone.success
        : AppFeedbackTone.destructive,
    icon: addedCount > 0
        ? Icons.playlist_add_check_rounded
        : Icons.error_outline_rounded,
  );
}

Future<void> completeLibraryBatchSelectionsMetadata({
  required BuildContext context,
  required WidgetRef ref,
  required List<LibraryBatchSelection> selections,
  required VoidCallback exitSelectionMode,
}) async {
  final targets = selections.map((selection) => selection.target).toSet();
  if (targets.isEmpty) return;
  exitSelectionMode();
  await Navigator.of(context).push(
    buildAppPageRoute<void>(
      context: context,
      child: DlsiteMetadataBatchPage(
        initialTargets: targets,
        initialScope: DlsiteMetadataBatchScope.all,
      ),
    ),
  );
}

Future<void> toggleLibraryBatchSelectionsPinned({
  required BuildContext context,
  required WidgetRef ref,
  required List<LibraryBatchSelection> selections,
  required VoidCallback exitSelectionMode,
}) async {
  if (selections.isEmpty) return;
  unawaited(
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
  );
  final paths = selections
      .map((selection) => selection.path)
      .toList(growable: false);
  exitSelectionMode();
  await saveSettingsWithFeedback(
    context,
    () => ref.read(settingsRepositoryProvider).toggleLibraryPathsPinned(paths),
  );
}

Future<void> removeLibraryBatchSelections({
  required BuildContext context,
  required WidgetRef ref,
  required List<LibraryBatchSelection> selections,
  required VoidCallback exitSelectionMode,
}) async {
  if (selections.isNotEmpty) {
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.destructive),
    );
  }
  exitSelectionMode();
  for (final selection in selections) {
    if (!context.mounted) break;
    await stageLibraryRemoval(
      context,
      ref,
      targetPath: selection.path,
      target: selection.removalTarget,
    );
  }
}

class VisibleLibraryItem {
  const VisibleLibraryItem({
    required this.node,
    required this.depth,
    this.revealed = true,
    this.animateInitialReveal = false,
    this.isFolderError = false,
    this.errorFolderPath,
  });

  final LibraryNode node;
  final int depth;
  final bool revealed;
  final bool animateInitialReveal;
  final bool isFolderError;
  final String? errorFolderPath;
}

class LibraryBatchSelectionHeader extends StatelessWidget {
  const LibraryBatchSelectionHeader({
    super.key,
    required this.keyPrefix,
    required this.i18n,
    required this.selectedCount,
    required this.onAddToPlaylist,
    required this.onCompleteMetadata,
    this.onEditInfo,
    this.onTogglePin,
    this.isPinned = false,
    required this.onRemove,
    this.allSelected = false,
    this.onSelectAll,
    required this.onExit,
  });

  final String keyPrefix;
  final AppLanguageProvider i18n;
  final int selectedCount;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onCompleteMetadata;
  final VoidCallback? onEditInfo;
  final VoidCallback? onTogglePin;
  final bool isPinned;
  final VoidCallback? onRemove;
  final bool allSelected;
  final VoidCallback? onSelectAll;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final selectAll = onSelectAll;
    final closeButton = HeaderFloatingButton(
      child: IconButton(
        key: ValueKey<String>('${keyPrefix}_exit_selection_button'),
        onPressed: onExit,
        icon: const Icon(Icons.close_rounded),
        tooltip: i18n.tr('cancel'),
      ),
    );
    return TopPageHeader(
      key: ValueKey<String>('${keyPrefix}_batch_selection_header'),
      icon: Icons.library_music_rounded,
      topCapsuleTitle: i18n.tr('multi_select'),
      topCapsuleData: i18n.tr('selected_count'),
      topCapsuleDataCount: selectedCount,
      titleWidget: const SizedBox.shrink(),
      leading: HeaderActionPill(
        shrinkSpacingToFit: true,
        children: [
          IconButton(
            key: ValueKey<String>('${keyPrefix}_batch_add_button'),
            onPressed: onAddToPlaylist,
            icon: const PlaylistIcon.add(),
            tooltip: i18n.tr('batch_add_to_playlist'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
          IconButton(
            key: ValueKey<String>('${keyPrefix}_batch_metadata_action_button'),
            onPressed: onCompleteMetadata,
            icon: const Icon(Icons.cloud_download_rounded),
            tooltip: i18n.tr('batch_metadata'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
          if (onEditInfo != null)
            IconButton(
              key: ValueKey<String>('${keyPrefix}_batch_edit_info_button'),
              onPressed: onEditInfo,
              icon: const Icon(Icons.edit_rounded),
              tooltip: i18n.tr('audio_detail_edit_info'),
              iconSize: 20,
              padding: EdgeInsets.zero,
              constraints: HeaderActionPill.buttonConstraints,
            ),
          IconButton(
            key: ValueKey<String>('${keyPrefix}_batch_pin_button'),
            onPressed: onTogglePin,
            icon: isPinned
                ? const PushPinOffIcon()
                : const Icon(Icons.push_pin_rounded),
            tooltip: i18n.tr(isPinned ? 'unpin_from_top' : 'pin_to_top'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
          IconButton(
            key: ValueKey<String>('${keyPrefix}_batch_remove_button'),
            onPressed: onRemove,
            icon: const Icon(Icons.delete_outline_rounded),
            style: appIconButtonStyle(
              IconButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
            ),
            tooltip: i18n.tr('remove'),
            iconSize: 20,
            padding: EdgeInsets.zero,
            constraints: HeaderActionPill.buttonConstraints,
          ),
        ],
      ),
      trailing: selectAll == null
          ? closeButton
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                HeaderFloatingButton(
                  child: IconButton(
                    key: ValueKey<String>(
                      '${keyPrefix}_batch_select_all_button',
                    ),
                    onPressed: () {
                      unawaited(
                        AppInteractionFeedback.trigger(
                          AppInteractionFeedbackType.selection,
                        ),
                      );
                      (allSelected ? onExit : selectAll)();
                    },
                    icon: Icon(
                      allSelected
                          ? Icons.deselect_rounded
                          : Icons.select_all_rounded,
                    ),
                    tooltip: i18n.tr(
                      allSelected ? 'deselect_all' : 'select_all',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                closeButton,
              ],
            ),
    );
  }
}
