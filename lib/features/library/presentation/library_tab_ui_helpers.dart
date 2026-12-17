import '../../../app/presentation/item_actions.dart';
import 'package:flutter/foundation.dart';
import '../../work_collection/presentation/collection_play_actions.dart';
import 'work_detail_review_actions.dart';
import 'audio_detail_sheet.dart';
import 'work_detail_actions.dart';
import 'library_download_actions.dart';
import '../../work_collection/presentation/collection_actions.dart';
import '../../../core/media/path_display.dart';
import '../../work_collection/application/collection_playback.dart';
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
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/top_page_header.dart';
import 'dlsite_metadata_batch_page.dart';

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
    this.playable = true,
  });

  factory LibraryBatchSelection.fromNode(LibraryNode node) {
    return switch (node) {
      FolderNode() => LibraryBatchSelection(
        path: node.path,
        firstTrack: node.firstTrack,
        playable: node.firstTrack != null || node.totalTrackCount > 0,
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
  final bool playable;

  CollectionWork collectionWork(WidgetRef ref) {
    final library = ref.read(libraryFacadeProvider);
    final prepared = library.resolvedPreparedWork(target);
    return localCollectionWork(
      target,
      prepared?.title ?? PathDisplay.folderName(path),
      prepared?.thumbnailPath ?? prepared?.coverPath,
      library.resolvedAudioDetail(target),
    );
  }
}

Future<void> collectLibrarySelections(
  BuildContext context,
  WidgetRef ref,
  List<LibraryBatchSelection> selections,
  VoidCallback onSaved,
) async {
  final works = [
    for (final selection in selections) selection.collectionWork(ref),
  ];
  if (await chooseWorkGroups(context, ref, works) && context.mounted) onSaved();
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
  });

  final LibraryNode node;
  final int depth;
  final bool revealed;
  final bool animateInitialReveal;
}

List<ItemCommand> libraryItemActions(
  BuildContext context,
  WidgetRef ref,
  List<LibraryBatchSelection> items, {
  required bool Function(LibraryBatchSelection) pinned,
  VoidCallback? exit,
  VoidCallback? select,
  String? removeLabel,
}) {
  if (items.isEmpty) return const [];
  final selecting = exit != null;
  final done = exit ?? () {};
  final first = items.first;
  final language = ref.read(appLanguageProviderInstanceProvider);
  final ready = selecting
      ? ref.watch(coreRuntimeReadyProvider)
      : ref.read(coreRuntimeReadyProvider);
  final playable = ready && items.every((item) => item.playable);
  final isPinned = pinned(first);
  late final work = first.collectionWork(ref);
  final collected =
      items.length == 1 && isWorkCollected(ref, work, watch: selecting);
  final folder =
      first.target.targetType == AudioDetailTargetType.libraryRootFolder;
  final windows = defaultTargetPlatform == TargetPlatform.windows;
  return resolveItemActions(
    language,
    {
      if (playable) ...{
        if (items.length == 1)
          ItemAction.play: () => runLibraryCardAction(
            context: context,
            ref: ref,
            selection: first,
            temporary: true,
          ),
        if (items.every((item) => item.firstTrack != null))
          ItemAction.playlist: () async {
            if (items.length > 1) {
              return addLibraryBatchSelectionsToPlaylist(
                context: context,
                ref: ref,
                selections: items,
                exitSelectionMode: done,
              );
            }
            await runLibraryCardAction(
              context: context,
              ref: ref,
              selection: first,
              temporary: false,
            );
            if (context.mounted) done();
          },
        ItemAction.queue: () => addWorksToQueue(context, ref, [
          for (final item in items) item.collectionWork(ref),
        ], onAdded: exit),
      },
      if (canCollectWorks(ref, watch: selecting))
        (collected ? ItemAction.collected : ItemAction.collect): () =>
            collectLibrarySelections(context, ref, items, done),
      ItemAction.review: () => openLocalWorkReviewEditor(
        context,
        ref,
        first.target,
        fallbackTitle: work.title,
      ),
      if (folder && items.length == 1 && work.code.isNotEmpty)
        ItemAction.download: () => downloadAudioTargetFromAsmr(
          context: context,
          ref: ref,
          target: first.target,
        ),
      ItemAction.metadata: () => completeLibraryBatchSelectionsMetadata(
        context: context,
        ref: ref,
        selections: items,
        exitSelectionMode: done,
      ),
      if (items.every((item) => pinned(item) == isPinned))
        (isPinned ? ItemAction.unpin : ItemAction.pin): () =>
            toggleLibraryBatchSelectionsPinned(
              context: context,
              ref: ref,
              selections: items,
              exitSelectionMode: done,
            ),
      if (windows)
        ItemAction.folder: () =>
            openLocalContainingFolder(context, ref, first.path),
      ItemAction.editInfo: () => showAudioDetailEditor(
        context,
        ref,
        first.target,
        openInRightPane: true,
      ),
      ItemAction.select: select,
      ItemAction.remove: () => removeLibraryBatchSelections(
        context: context,
        ref: ref,
        selections: items,
        exitSelectionMode: done,
      ),
    },
    count: items.length,
    selecting: selecting,
    removeLabel: removeLabel,
  );
}

class LibraryBatchSelectionHeader extends StatelessWidget {
  const LibraryBatchSelectionHeader({
    super.key,
    required this.keyPrefix,
    required this.i18n,
    required this.selectedCount,
    required this.actions,
    this.allSelected = false,
    this.onSelectAll,
    required this.onExit,
  });

  final String keyPrefix;
  final AppLanguageProvider i18n;
  final int selectedCount;
  final List<ItemCommand> actions;
  final bool allSelected;
  final VoidCallback? onSelectAll;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) => LibrarySelectionHeader(
    keyPrefix: keyPrefix,
    i18n: i18n,
    selectedCount: selectedCount,
    onExit: onExit,
    allSelected: allSelected,
    onSelectAll: onSelectAll,
    leading: ItemActionBar(
      actions: actions,
      prefix: '${keyPrefix}_',
      selectedCount: selectedCount,
    ),
  );
}

class LibrarySelectionHeader extends StatelessWidget {
  const LibrarySelectionHeader({
    super.key,
    required this.keyPrefix,
    required this.i18n,
    required this.selectedCount,
    required this.onExit,
    required this.leading,
    this.onSelectAll,
    this.allSelected = false,
  });
  final String keyPrefix;
  final AppLanguageProvider i18n;
  final int selectedCount;
  final VoidCallback onExit;
  final Widget leading;
  final bool allSelected;
  final VoidCallback? onSelectAll;

  @override
  Widget build(BuildContext context) {
    final selectAll = onSelectAll;
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final closeIcon = IconButton(
      key: ValueKey<String>('${keyPrefix}_exit_selection_button'),
      onPressed: onExit,
      icon: const Icon(Icons.close_rounded),
      tooltip: i18n.tr('cancel'),
    );
    final selectAllIcon = selectAll == null
        ? null
        : IconButton(
            key: ValueKey<String>('${keyPrefix}_batch_select_all_button'),
            onPressed: () {
              unawaited(
                AppInteractionFeedback.trigger(
                  AppInteractionFeedbackType.selection,
                ),
              );
              (allSelected ? onExit : selectAll)();
            },
            icon: Icon(
              allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
            ),
            tooltip: i18n.tr(allSelected ? 'deselect_all' : 'select_all'),
          );
    return TopPageHeader(
      key: ValueKey<String>('${keyPrefix}_batch_selection_header'),
      icon: Icons.library_music_rounded,
      topCapsuleTitle: i18n.tr('multi_select'),
      topCapsuleData: i18n.tr('selected_count'),
      topCapsuleDataCount: selectedCount,
      titleWidget: const SizedBox.shrink(),
      leading: leading,
      trailing: selectAllIcon == null
          ? HeaderFloatingButton(child: closeIcon)
          : isWindows
          ? HeaderActionPill(
              shrinkSpacingToFit: true,
              dividerBefore: const {1},
              children: [selectAllIcon, closeIcon],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                HeaderFloatingButton(child: selectAllIcon),
                TopPageHeader.buttonGap,
                HeaderFloatingButton(child: closeIcon),
              ],
            ),
    );
  }
}
