import '../../../app/presentation/item_actions.dart';
import '../../player/presentation/queue_picker.dart';
import 'work_detail_actions.dart';
import 'library_providers.dart';
import 'library_removal_feedback.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/search_query_utils.dart';
import '../domain/library_node.dart';
import '../../../core/media/path_matcher.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/translation/text_translation_service.dart';
import '../../../core/ui/visual_settings_providers.dart'
    show WorkLibraryDisplayMode;
import '../../../core/widgets/swipe_reveal_card.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import 'audio_detail_sheet.dart';
import '../../../app/theme/app_styles.dart';

import 'library_card_artwork.dart';
import 'library_tab_ui_helpers.dart';

export 'library_card_artwork.dart'
    show LibrarySelectionIndicator, LibraryPinnedIndicator;

const double kLibraryChildFolderTileHeight = 44;
const double kLibraryTrackTileHeight = 38;

bool libraryTileExtentsAreFixed(BuildContext context) {
  if (MediaQuery.textScalerOf(context).scale(14) > 14.5) {
    return false;
  }
  final theme = Theme.of(context);
  final padding =
      ListTileTheme.of(context).minVerticalPadding ??
      theme.listTileTheme.minVerticalPadding ??
      (theme.useMaterial3 ? 8.0 : 4.0);
  return padding <= AppSpacing.xs;
}

double libraryTileExtent(LibraryNode node) => switch (node) {
  FolderNode(:final depth) =>
    depth == 0
        ? LibraryLikeCardMetrics.rootTileHeight
        : kLibraryChildFolderTileHeight,
  TrackNode(:final track) =>
    track.isSingle
        ? LibraryLikeCardMetrics.rootTileHeight
        : kLibraryTrackTileHeight,
  _ => 0,
};

/// Keeps row offsets across temporary variable-height animation layouts.
class LibraryRowOffsets {
  final _ready = <(Object, int), List<double>>{};
  final _pending = <(Object, int), Future<List<double>>>{};

  List<double>? read(Object rows, int columns) => _ready[(rows, columns)];

  Future<List<double>> prepare({
    required Object rows,
    required int length,
    required int columns,
    required double Function(int) itemExtent,
    VoidCallback? onReady,
  }) {
    final key = (rows, columns);
    if (_ready[key] case final offsets?) return Future.value(offsets);
    return _pending.putIfAbsent(key, () async {
      final offsets = <double>[0];
      final slice = Stopwatch()..start();
      if (length >= 128) await Future<void>.delayed(Duration.zero);
      for (var start = 0; start < length; start += columns) {
        var extent = 0.0;
        for (
          var index = start;
          index < start + columns && index < length;
          index++
        ) {
          final height = itemExtent(index);
          if (height > extent) extent = height;
        }
        offsets.add(offsets.last + extent);
        if (slice.elapsedMicroseconds >= 1000) {
          await Future<void>.delayed(Duration.zero);
          slice.reset();
        }
      }
      // Completion runs after putIfAbsent has installed the pending entry.
      await Future<void>.value();
      unawaited(_pending.remove(key));
      _ready[key] = offsets;
      if (_ready.length > 4) _ready.remove(_ready.keys.first);
      onReady?.call();
      return offsets;
    });
  }
}

@visibleForTesting
class LibraryTreeItem extends StatelessWidget {
  const LibraryTreeItem({
    super.key,
    required this.node,
    this.isPinned,
    this.isHidden,
    this.initiallyExpanded = false,
    this.searchQuery = '',
    this.index,
    this.onFolderExpansionChanged,
    this.renderChildrenInline = true,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onLongPress,
    this.onToggleSelect,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
  });

  final LibraryNode node;
  final bool? isPinned;
  final bool? isHidden;
  final bool initiallyExpanded;
  final String searchQuery;
  final int? index;
  final void Function(FolderNode folder, bool expanded)?
  onFolderExpansionChanged;
  final bool renderChildrenInline;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;

  @override
  Widget build(BuildContext context) {
    if (node is FolderNode) {
      return LibraryFolderNodeWidget(
        folder: node as FolderNode,
        isPinned: isPinned,
        isHidden: isHidden,
        initiallyExpanded: initiallyExpanded,
        onFolderExpansionChanged: onFolderExpansionChanged,
        renderChildrenInline: renderChildrenInline,
        searchQuery: searchQuery,
        index: index,
        isSelectionMode: isSelectionMode,
        isSelected: isSelected,
        onLongPress: onLongPress,
        onToggleSelect: onToggleSelect,
        displayMode: displayMode,
        gridContentWidth: gridContentWidth,
      );
    } else if (node is TrackNode) {
      return _TrackNodeWidget(
        trackNode: node as TrackNode,
        isPinned: isPinned,
        isHidden: isHidden,
        searchQuery: searchQuery,
        index: index,
        isSelectionMode: isSelectionMode,
        isSelected: isSelected,
        onLongPress: onLongPress,
        onToggleSelect: onToggleSelect,
        displayMode: displayMode,
        gridContentWidth: gridContentWidth,
      );
    }
    return const SizedBox.shrink();
  }
}

class LibraryFolderNodeWidget extends ConsumerStatefulWidget {
  const LibraryFolderNodeWidget({
    super.key,
    required this.folder,
    this.isPinned,
    this.isHidden,
    required this.initiallyExpanded,
    required this.searchQuery,
    this.index,
    this.onFolderExpansionChanged,
    this.renderChildrenInline = true,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onLongPress,
    this.onToggleSelect,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
  });

  final FolderNode folder;
  final bool? isPinned;
  final bool? isHidden;
  final bool initiallyExpanded;
  final String searchQuery;
  final int? index;
  final void Function(FolderNode folder, bool expanded)?
  onFolderExpansionChanged;
  final bool renderChildrenInline;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;

  @override
  ConsumerState<LibraryFolderNodeWidget> createState() =>
      _FolderNodeWidgetState();
}

class _FolderNodeWidgetState extends ConsumerState<LibraryFolderNodeWidget> {
  static const double _childFolderTileHeight = kLibraryChildFolderTileHeight;
  static const double _childFolderTitleBlockHeight = 36;

  ExpansibleController? _expansionController;
  ExpansibleController _ensureExpansionController() =>
      _expansionController ??= ExpansibleController();
  late bool _expanded = widget.initiallyExpanded;
  FolderNode? _loadedFolder;
  bool _isLoadingChildren = false;
  bool _hasLoadError = false;

  @override
  void dispose() {
    _expansionController?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.renderChildrenInline &&
        widget.initiallyExpanded &&
        widget.folder.children.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadChildren());
      });
    }
  }

  @override
  void didUpdateWidget(covariant LibraryFolderNodeWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.folder, widget.folder)) {
      final retainLoadedChildren =
          _loadedFolder != null &&
          widget.folder.children.isEmpty &&
          PathMatcher.equalsNormalized(
            oldWidget.folder.path,
            widget.folder.path,
          );
      if (!retainLoadedChildren) {
        _loadedFolder = null;
      }
      _isLoadingChildren = false;
      _hasLoadError = false;
      if (widget.renderChildrenInline &&
          _expanded &&
          widget.folder.children.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(_loadChildren(refresh: retainLoadedChildren));
          }
        });
      }
    }
    if (widget.initiallyExpanded && !_expanded) {
      _expanded = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _expansionController?.expand();
        if (widget.renderChildrenInline) unawaited(_loadChildren());
      });
      return;
    }
    if (!widget.initiallyExpanded && oldWidget.initiallyExpanded && _expanded) {
      _expanded = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _expansionController?.collapse();
      });
    }
  }

  Future<void> _loadChildren({bool refresh = false}) async {
    if ((!refresh && _loadedFolder != null) ||
        _isLoadingChildren ||
        widget.folder.children.isNotEmpty) {
      return;
    }
    final requestedCard = widget.folder;
    final requestedPath = widget.folder.path;
    final keepCurrentChildrenVisible = _loadedFolder != null;
    if (keepCurrentChildrenVisible) {
      _isLoadingChildren = true;
    } else {
      setState(() {
        _isLoadingChildren = true;
        _hasLoadError = false;
      });
    }
    try {
      final folder = await ref
          .read(libraryFacadeProvider)
          .loadLibraryFolderTree(requestedPath);
      if (!mounted ||
          !identical(widget.folder, requestedCard) ||
          !PathMatcher.equalsNormalized(widget.folder.path, requestedPath)) {
        return;
      }
      setState(() {
        _loadedFolder = folder;
        _hasLoadError = folder == null;
        _isLoadingChildren = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _hasLoadError = true;
          _isLoadingChildren = false;
        });
      }
    } finally {
      if (mounted && _isLoadingChildren) {
        setState(() => _isLoadingChildren = false);
      } else {
        _isLoadingChildren = false;
      }
    }
  }

  Future<void> _removeFolder(BuildContext context) async {
    await stageLibraryRemoval(
      context,
      ref,
      targetPath: widget.folder.path,
      target: LibraryRemovalTarget.folder,
    );
  }

  @override
  Widget build(BuildContext context) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    if (renderScope == null) ref.watch(appLanguageStateProvider);
    final bool isHidden =
        widget.isHidden ??
        ref.watch(
          isUndoableRemovalHiddenProvider(
            libraryRemovalKey(widget.folder.path),
          ),
        );
    final AppLanguageProvider i18n =
        renderScope?.i18n ??
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
    final themeScope = WorkCardThemeScope.readOf(context);
    final cs = themeScope?.colorScheme ?? Theme.of(context).colorScheme;
    final platform = themeScope?.platform ?? Theme.of(context).platform;
    final labels = renderScope?.labels;
    final folder = _loadedFolder ?? widget.folder;
    final isRootFolder = folder.depth == 0;
    final isPinned =
        isRootFolder &&
        (widget.isPinned ??
            ref.watch(
              settingsStateProvider.select(
                (s) =>
                    s.value?.pinnedLibraryPaths.contains(
                      PathMatcher.normalize(folder.path),
                    ) ??
                    false,
              ),
            ));
    final hasChildren =
        folder.children.isNotEmpty || folder.totalTrackCount > 0;
    final cardShape = LibraryLikeCardMetrics.cardShapeOf(context);
    final folderRadius = isRootFolder
        ? BorderRadius.zero
        : BorderRadius.circular(AppDesignTokens.of(context).radiusSmall);

    final Widget content;
    if (isRootFolder) {
      final canPlay =
          !widget.isSelectionMode &&
          (folder.firstTrack != null || folder.totalTrackCount > 0);
      final actions = LibraryLikeCardActions(
        compact: widget.displayMode == WorkLibraryDisplayMode.grid,
        onAdd: canPlay
            ? () => unawaited(
                runLibraryCardAction(
                  context: context,
                  ref: ref,
                  selection: LibraryBatchSelection.fromNode(folder),
                  temporary: false,
                ),
              )
            : null,
        onPlay: canPlay
            ? () => unawaited(
                runLibraryCardAction(
                  context: context,
                  ref: ref,
                  selection: LibraryBatchSelection.fromNode(folder),
                  temporary: true,
                ),
              )
            : null,
        addLabel: labels?.add ?? i18n.tr('add'),
        playLabel: labels?.play ?? i18n.tr('play'),
      );
      final showSearchExpandToggle =
          widget.onFolderExpansionChanged != null &&
          !widget.isSelectionMode &&
          widget.displayMode != WorkLibraryDisplayMode.grid &&
          folder.children.isNotEmpty;
      final Widget trailingActions = showSearchExpandToggle
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                actions,
                IconButton(
                  key: ValueKey<String>(
                    'search_folder_expand_toggle_${PathMatcher.normalize(folder.path)}',
                  ),
                  style: appCompactIconButtonStyle(
                    size: 32,
                    platform: Theme.of(context).platform,
                  ),
                  tooltip: i18n.tr(_expanded ? 'collapse' : 'expand'),
                  onPressed: () {
                    final nextExpanded = !_expanded;
                    setState(() => _expanded = nextExpanded);
                    widget.onFolderExpansionChanged?.call(
                      widget.folder,
                      nextExpanded,
                    );
                  },
                  icon: AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    child: Icon(
                      Icons.expand_more_rounded,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            )
          : actions;
      content = Padding(
        padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
        child: RootFolderCardContent(
          folderPath: folder.path,
          folderName: folder.name,
          folderDuration: folder.totalDuration,
          detailTarget: AudioDetailTarget.libraryRootFolder(folder.path),
          index: widget.index,
          isSelected: widget.isSelected,
          isPinned: isPinned,
          displayMode: widget.displayMode,
          gridContentWidth: widget.gridContentWidth,
          trailingActions: trailingActions,
        ),
      );
    } else {
      final canExpand =
          widget.renderChildrenInline ||
          widget.onFolderExpansionChanged != null;
      content = Theme(
        data: AppEntryInkWell.entryTheme(context).copyWith(
          dividerColor: Colors.transparent,
          listTileTheme: const ListTileThemeData(
            minVerticalPadding: 0,
            visualDensity: VisualDensity(vertical: -4),
          ),
        ),
        child: ExpansionTile(
          expansionAnimationStyle: appExpansionAnimationStyle(context),
          key: PageStorageKey<String>('library-folder:${folder.path}'),
          controller: _ensureExpansionController(),
          initiallyExpanded: widget.initiallyExpanded,
          minTileHeight: _childFolderTileHeight,
          visualDensity: const VisualDensity(vertical: -4),
          enabled: canExpand && !widget.isSelectionMode,
          showTrailingIcon: canExpand,
          onExpansionChanged: (expanded) {
            if (_expanded == expanded) return;
            setState(() {
              _expanded = expanded;
            });
            widget.onFolderExpansionChanged?.call(widget.folder, expanded);
            if (expanded && widget.renderChildrenInline) {
              unawaited(_loadChildren());
            }
          },
          shape: RoundedRectangleBorder(borderRadius: folderRadius),
          collapsedShape: RoundedRectangleBorder(borderRadius: folderRadius),
          tilePadding: const EdgeInsets.fromLTRB(
            AppSpacing.tight,
            0,
            AppSpacing.xxs,
            0,
          ),
          childrenPadding: const EdgeInsets.only(left: AppSpacing.xxs),
          title: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: _childFolderTileHeight,
            ),
            child: Row(
              children: [
                Icon(
                  _expanded ? Icons.folder_open_rounded : Icons.folder_rounded,
                  size: AppDesignTokens.fileEntryIconSize,
                  color: AppDesignTokens.of(context).folderColor,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: _childFolderTitleBlockHeight,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        WorkPageTranslationBuilder(
                          texts: [folder.name],
                          builder: (context, translate, _) =>
                              SearchHighlightedText(
                                text: translate(folder.name),
                                terms: widget.searchQuery.trim().isEmpty
                                    ? null
                                    : extractSearchTerms(widget.searchQuery),
                                maxLines: 1,
                                style:
                                    Theme.of(
                                      context,
                                    ).textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                      height: 1.06,
                                      color: cs.onSurface.withValues(
                                        alpha: 0.9,
                                      ),
                                    ) ??
                                    const TextStyle(),
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: 30,
              minHeight: _childFolderTileHeight,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_isLoadingChildren && _loadedFolder == null)
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                else if (hasChildren)
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.tight),
                    child: IgnorePointer(
                      child: AnimatedRotation(
                        turns: _expanded ? 0.5 : 0,
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 240),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.expand_more_rounded,
                          color: cs.onSurfaceVariant,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          children: !_expanded || !widget.renderChildrenInline
              ? const <Widget>[]
              : <Widget>[
                  PlaceholderContentTransition(
                    fit: StackFit.loose,
                    showPlaceholder:
                        _isLoadingChildren && _loadedFolder == null,
                    placeholder: const SizedBox.shrink(),
                    content: _hasLoadError
                        ? const SizedBox.shrink()
                        : Column(
                            children: folder.children
                                .map(
                                  (childNode) => Padding(
                                    padding: EdgeInsets.zero,
                                    child: RepaintBoundary(
                                      child: LibraryTreeItem(
                                        key: ValueKey(childNode.path),
                                        node: childNode,
                                        initiallyExpanded:
                                            widget.onFolderExpansionChanged ==
                                                null
                                            ? widget.initiallyExpanded
                                            : false,
                                        onFolderExpansionChanged:
                                            widget.onFolderExpansionChanged,
                                        searchQuery: widget.searchQuery,
                                        isSelectionMode: widget.isSelectionMode,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                  ),
                ],
        ),
      );
    }

    final isWindows = platform == TargetPlatform.windows;
    final folderShape = isRootFolder
        ? cardShape
        : RoundedRectangleBorder(borderRadius: folderRadius);
    final cardContent = Material(
      type: MaterialType.transparency,
      child: AppEntryInkWell(
        customBorder: folderShape,
        excludeMarkedRegions: isRootFolder,
        lightweight: true,
        canRequestFocus: widget.isSelectionMode || (isWindows && isRootFolder),
        onLongPress: widget.onLongPress,
        onTap: widget.isSelectionMode
            ? widget.onToggleSelect
            : isRootFolder
            ? () => unawaited(
                showAudioDetailSheet(
                  context,
                  AudioDetailTarget.libraryRootFolder(folder.path),
                  initialDetail: ref
                      .read(libraryFacadeProvider)
                      .resolvedAudioDetail(
                        AudioDetailTarget.libraryRootFolder(folder.path),
                      ),
                  initialCoverPath: ref
                      .read(libraryFacadeProvider)
                      .resolvedCoverPathForFolder(folder.path),
                ),
              )
            : null,
        child: content,
      ),
    );

    List<ItemCommand> folderActions() => isRootFolder
        ? libraryItemActions(
            context,
            ref,
            [LibraryBatchSelection.fromNode(folder)],
            pinned: (_) => isPinned,
            select: widget.onLongPress,
          )
        : resolveItemActions(i18n, {
            if (defaultTargetPlatform == TargetPlatform.windows)
              ItemAction.folder: () =>
                  openLocalContainingFolder(context, ref, folder.path),
            ItemAction.remove: () => _removeFolder(context),
          });

    final swipeCard = SwipeRevealCard(
      buildMenu: folderActions,
      shape: folderShape,
      swipeEnabled: false,
      enabled: !widget.isSelectionMode,
      closedColor: cs.surface,
      actionLabel: labels?.remove ?? i18n.tr('remove'),
      removeTooltip: labels?.removeAudioFolder ?? i18n.tr('remove_audio_folder'),
      onRemove: () => _removeFolder(context),
      onWillReveal: isRootFolder
          ? null
          : () => _expansionController?.collapse(),
      child: cardContent,
    );

    final Widget card =
        !isRootFolder &&
            defaultTargetPlatform != TargetPlatform.windows &&
            !widget.isSelectionMode
        ? UnifiedContextMenuRegion(
            openOnAndroidLongPress: true,
            shape: folderShape,
            buildEntries: folderActions,
            child: swipeCard,
          )
        : swipeCard;

    final transition = UndoableRemovalTransition(hidden: isHidden, child: card);
    if (!_expanded || !widget.renderChildrenInline || !_hasLoadError) {
      return transition;
    }
    return Stack(
      children: [
        transition,
        AppOperationFeedback(
          key: ValueKey<String>('folder_children_error:${folder.path}'),
          message: i18n.tr('operation_failed_retry'),
          onAction: () => unawaited(_loadChildren(refresh: true)),
          actionLabel: i18n.tr('retry'),
        ),
      ],
    );
  }
}

class _TrackNodeWidget extends ConsumerWidget {
  const _TrackNodeWidget({
    required this.trackNode,
    this.isPinned,
    this.isHidden,
    this.searchQuery = '',
    this.index,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onLongPress,
    this.onToggleSelect,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
  });

  final TrackNode trackNode;
  final bool? isPinned;
  final bool? isHidden;
  final String searchQuery;
  final int? index;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;

  Future<void> _removeTrack(
    BuildContext context,
    WidgetRef ref,
    MusicTrack track,
  ) async {
    await stageLibraryRemoval(
      context,
      ref,
      targetPath: track.path,
      target: LibraryRemovalTarget.track,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final renderScope = LibraryCardRenderScope.maybeOf(context);
    if (renderScope == null) ref.watch(appLanguageStateProvider);
    final bool isHidden =
        this.isHidden ??
        ref.watch(
          isUndoableRemovalHiddenProvider(
            libraryRemovalKey(trackNode.track.path),
          ),
        );
    final AppLanguageProvider i18n =
        renderScope?.i18n ??
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
    final library = ref.read(libraryFacadeProvider);
    final playback = ref.read(playbackFacadeProvider);
    final themeScope = WorkCardThemeScope.readOf(context);
    final cs = themeScope?.colorScheme ?? Theme.of(context).colorScheme;
    final platform = themeScope?.platform ?? Theme.of(context).platform;
    final labels = renderScope?.labels;
    final track = trackNode.track;
    final removalLabel = i18n.tr(
      library.isLibraryTrack(track.path) ? 'exclude' : 'remove',
    );
    final isPinned =
        track.isSingle &&
        (this.isPinned ??
            ref.watch(
              settingsStateProvider.select(
                (s) =>
                    s.value?.pinnedLibraryPaths.contains(
                      PathMatcher.normalize(track.path),
                    ) ??
                    false,
              ),
            ));
    // A changed cover path only updates the thumbnail. The shell participates
    // when artwork availability changes the covered/uncovered card layout.
    final prepared =
        PreparedLibraryCardScope.forPath(context, track.path) ??
        library.resolvedPreparedWork(
          AudioDetailTarget.singleAudioFile(track.path),
        );
    final useFeaturedSingleCard =
        track.isVideo ||
        (track.isSingle &&
            (prepared != null
                ? prepared.thumbnailPath != null
                : ref.watch(
                    libraryCoverForTrackProvider(track.path).select(
                      (state) => hasDisplayableCoverArtwork(
                        track,
                        state.value ?? library.resolvedCoverPathForTrack(track),
                      ),
                    ),
                  )));
    final isAlreadyPlaying = ref.watch(
      activeTrackPathsProvider.select((paths) => paths.contains(track.path)),
    );
    final cardShape = LibraryLikeCardMetrics.cardShapeOf(context);

    Future<void> playSingleTrack() async {
      final tracks = library.hasPreparedWorkIndex
          ? await library.loadPreparedWorkTracks(
              AudioDetailTarget.singleAudioFile(track.path),
            )
          : [track];
      final succeeded = await playback.playDirect(tracks);
      if (!context.mounted) return;
      if (!succeeded) {
        showAppSnackBar(
          context,
          i18n.tr('operation_failed_retry'),
          tone: AppFeedbackTone.destructive,
          icon: Icons.error_outline_rounded,
        );
      }
    }

    Future<void> addTrackToPlaylist() => runLibraryCardAction(
      context: context,
      ref: ref,
      selection: LibraryBatchSelection.fromNode(trackNode),
      temporary: false,
    );

    final actions = LibraryLikeCardActions(
      compact: displayMode == WorkLibraryDisplayMode.grid,
      onAdd: isSelectionMode ? null : () => unawaited(addTrackToPlaylist()),
      onPlay: isSelectionMode ? null : () => unawaited(playSingleTrack()),
      addLabel: labels?.add ?? i18n.tr('add'),
      playLabel: labels?.play ?? i18n.tr('play'),
    );

    Widget buildSingleTrackCard(bool useFeaturedCard) {
      return SwipeRevealCard(
        buildMenu: () => libraryItemActions(
          context,
          ref,
          [LibraryBatchSelection.fromNode(trackNode)],
          pinned: (_) => isPinned,
          select: onLongPress,
          removeLabel: removalLabel,
        ),
        shape: cardShape,
        swipeEnabled: false,
        enabled: !isSelectionMode,
        closedColor: isAlreadyPlaying
            ? Color.alphaBlend(
                cs.primaryContainer.withValues(alpha: 0.40),
                cs.surface,
              )
            : cs.surface,
        actionLabel: removalLabel,
        removeTooltip: removalLabel,
        onRemove: () => _removeTrack(context, ref, track),
        child: Material(
          color: Colors.transparent,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          child: AppEntryInkWell(
            customBorder: cardShape,
            canRequestFocus:
                isSelectionMode || platform == TargetPlatform.windows,
            onLongPress: onLongPress,
            onTap: isSelectionMode
                ? onToggleSelect
                : () => unawaited(playSingleTrack()),
            excludeMarkedRegions: true,
            lightweight: true,
            child: useFeaturedCard
                ? Padding(
                    padding: const EdgeInsets.all(
                      LibraryLikeCardMetrics.coverDistance,
                    ),
                    child: SingleMediaFileCardContent(
                      track: track,
                      title: track.displayName,
                      detailTarget: AudioDetailTarget.singleAudioFile(
                        track.path,
                      ),
                      index: index,
                      isSelected: isSelected,
                      isPinned: isPinned,
                      displayMode: displayMode,
                      gridContentWidth: gridContentWidth,
                      trailingActions: actions,
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.all(
                      LibraryLikeCardMetrics.coverDistance,
                    ),
                    child: SingleAudioFileCardContent(
                      path: track.path,
                      duration: track.duration,
                      isSelected: isSelected,
                      isPinned: isPinned,
                      title: track.displayName,
                      detailTarget: AudioDetailTarget.singleAudioFile(
                        track.path,
                      ),
                      trailingActions: actions,
                      displayMode: displayMode,
                      gridContentWidth: gridContentWidth,
                    ),
                  ),
          ),
        ),
      );
    }

    Widget buildNestedTrackRow() {
      List<ItemCommand> trackActions() => resolveItemActions(i18n, {
        ItemAction.play: playSingleTrack,
        ItemAction.playlist: addTrackToPlaylist,
        ItemAction.queue: () =>
            addAudioToQueue(context, ref, () async => track),
        if (defaultTargetPlatform == TargetPlatform.windows)
          ItemAction.folder: () =>
              openLocalContainingFolder(context, ref, track.path),
        ItemAction.editInfo: () => showAudioDetailEditor(
          context,
          ref,
          AudioDetailTarget.singleAudioFile(track.path),
        ),
        ItemAction.remove: () => _removeTrack(context, ref, track),
      }, removeLabel: removalLabel);
      final row = SwipeRevealCard(
        buildMenu: trackActions,
        shape: cardShape,
        swipeEnabled: false,
        enabled: !isSelectionMode,
        closedColor: cs.surface,
        actionLabel: removalLabel,
        removeTooltip: removalLabel,
        onRemove: () => _removeTrack(context, ref, track),
        child: Material(
          color: Colors.transparent,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          child: AppEntryInkWell(
            customBorder: cardShape,
            canRequestFocus:
                isSelectionMode || platform == TargetPlatform.windows,
            lightweight: true,
            onLongPress: onLongPress,
            onTap: isSelectionMode
                ? onToggleSelect
                : () => unawaited(playSingleTrack()),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kLibraryTrackTileHeight,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: Row(
                  children: [
                    Icon(
                      isAlreadyPlaying
                          ? Icons.graphic_eq_rounded
                          : Icons.audio_file_rounded,
                      size: AppDesignTokens.fileEntryIconSize,
                      color: isAlreadyPlaying
                          ? cs.primary
                          : cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Builder(
                        builder: (context) {
                          final trackTextStyle =
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: isAlreadyPlaying
                                    ? cs.primary
                                    : cs.onSurface,
                              ) ??
                              const TextStyle();
                          final searchTerms = searchQuery.trim().isEmpty
                              ? null
                              : extractSearchTerms(searchQuery);
                          if (!WorkPageTranslationBuilder.isEnabledOf(
                            context,
                          )) {
                            return SearchHighlightedText(
                              text: track.displayName,
                              terms: searchTerms,
                              maxLines: 1,
                              style: trackTextStyle,
                            );
                          }
                          final nameParts = textTranslationText(
                            track.displayName,
                            fileName: true,
                          );
                          return WorkPageTranslationBuilder(
                            texts: [nameParts.source],
                            builder: (context, translate, _) =>
                                SearchHighlightedText(
                                  text:
                                      '${translate(nameParts.source)}${nameParts.suffix}',
                                  terms: searchTerms,
                                  maxLines: 1,
                                  style: trackTextStyle,
                                ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      if (defaultTargetPlatform == TargetPlatform.windows ||
          isSelectionMode ||
          onLongPress != null) {
        return row;
      }
      return UnifiedContextMenuRegion(
        openOnAndroidLongPress: true,
        shape: cardShape,
        buildEntries: trackActions,
        child: row,
      );
    }

    final result = track.isSingle
        ? buildSingleTrackCard(useFeaturedSingleCard)
        : buildNestedTrackRow();

    return UndoableRemovalTransition(hidden: isHidden, child: result);
  }
}
