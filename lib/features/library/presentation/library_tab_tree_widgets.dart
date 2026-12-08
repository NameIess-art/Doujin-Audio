import 'work_detail_actions.dart';
import 'library_download_actions.dart';
import 'library_providers.dart';
import 'library_removal_feedback.dart';
import '../../player/presentation/playback_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/search_query_utils.dart';
import '../domain/library_node.dart';
import '../application/library_facade.dart';
import '../../../core/media/path_matcher.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/animated_reorder.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/selection_checkmark.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/playlist_icon.dart';
import '../../../core/translation/text_translation_service.dart';
import '../../../core/ui/visual_settings_providers.dart'
    show WorkLibraryDisplayMode;
import '../../../core/widgets/swipe_reveal_card.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import 'audio_detail_sheet.dart';
import 'work_detail_review_actions.dart';
import '../../../app/theme/app_styles.dart';

import 'library_card_artwork.dart';
import 'library_tab_ui_helpers.dart';

const double kLibraryChildFolderTileHeight = 44;
const double kLibraryTrackTileHeight = 38;

bool libraryTileExtentsAreFixed(BuildContext context) {
  final theme = Theme.of(context);
  final padding =
      ListTileTheme.of(context).minVerticalPadding ??
      theme.listTileTheme.minVerticalPadding ??
      (theme.useMaterial3 ? 8.0 : 4.0);
  return padding <= LibraryLikeCardMetrics.coverDistance;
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

class LibrarySelectionIndicator extends StatelessWidget {
  const LibrarySelectionIndicator({
    super.key,
    this.path,
    this.isSelected = true,
  });

  final String? path;
  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final path = this.path;
    return SelectionCheckmark(
      indicatorKey: path == null
          ? const ValueKey<String>('library_selection_indicator')
          : ValueKey<String>(
              'library_selection_indicator_${PathMatcher.normalize(path)}',
            ),
      isSelected: isSelected,
    );
  }
}

class LibraryPinnedIndicator extends StatefulWidget {
  const LibraryPinnedIndicator({super.key, this.path, this.isPinned = true});

  final String? path;
  final bool isPinned;

  @override
  State<LibraryPinnedIndicator> createState() => _LibraryPinnedIndicatorState();
}

class _LibraryPinnedIndicatorState extends State<LibraryPinnedIndicator> {
  late bool _wasEverPinned = widget.isPinned;
  bool _animateInitialMount = false;

  @override
  void didUpdateWidget(covariant LibraryPinnedIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPinned && !_wasEverPinned) {
      _wasEverPinned = true;
      _animateInitialMount = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isPinned && !_wasEverPinned) {
      return const SizedBox.shrink();
    }
    final cs = Theme.of(context).colorScheme;
    final path = widget.path;
    final normalizedPath = path == null ? null : PathMatcher.normalize(path);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: AppDeferredFade(
          visible: widget.isPinned,
          animateInitial: _animateInitialMount,
          fadeInDuration: kAppMotionFast,
          waitFor: AnimatedReorder.animationOf(context),
          child: Container(
            key: normalizedPath == null
                ? const ValueKey<String>('library_pinned')
                : ValueKey<String>('library_pinned_$normalizedPath'),
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.primary,
              border: Border.all(color: cs.surface, width: 2),
            ),
            child: Icon(Icons.push_pin_rounded, size: 13, color: cs.onPrimary),
          ),
        ),
      ),
    );
  }
}

@visibleForTesting
class LibraryTreeItem extends StatelessWidget {
  const LibraryTreeItem({
    super.key,
    required this.node,
    this.isPinned,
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
  static const double _rootFolderTileHeight =
      LibraryLikeCardMetrics.rootTileHeight;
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
    ref.watch(appLanguageStateProvider);
    final isHidden = ref.watch(
      isUndoableRemovalHiddenProvider(libraryRemovalKey(widget.folder.path)),
    );
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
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
    const cardShape = LibraryLikeCardMetrics.cardShape;
    final tokens = AppDesignTokens.of(context);
    final folderRadius = BorderRadius.circular(tokens.radiusSmall);

    final Widget content;
    if (isRootFolder) {
      final selection = LibraryBatchSelection.fromNode(folder);
      final canPlay =
          !widget.isSelectionMode &&
          (selection.firstTrack != null || folder.totalTrackCount > 0);
      final actions = LibraryLikeCardActions(
        compact: widget.displayMode == WorkLibraryDisplayMode.grid,
        onAdd: canPlay
            ? () => unawaited(
                runLibraryCardAction(
                  context: context,
                  ref: ref,
                  selection: selection,
                  temporary: false,
                ),
              )
            : null,
        onPlay: canPlay
            ? () => unawaited(
                runLibraryCardAction(
                  context: context,
                  ref: ref,
                  selection: selection,
                  temporary: true,
                ),
              )
            : null,
        addLabel: i18n.tr('add'),
        playLabel: i18n.tr('play'),
      );
      final showSearchExpandToggle =
          widget.onFolderExpansionChanged != null &&
          !widget.isSelectionMode &&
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
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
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
                      size: 20,
                    ),
                  ),
                ),
              ],
            )
          : actions;
      final isGrid = widget.displayMode == WorkLibraryDisplayMode.grid;
      content = isGrid
          ? Padding(
              padding: const EdgeInsets.all(
                LibraryLikeCardMetrics.coverDistance,
              ),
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
            )
          : ListTile(
              contentPadding: LibraryLikeCardMetrics.rootTilePadding,
              minTileHeight: _rootFolderTileHeight,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  LibraryLikeCardMetrics.cardRadius,
                ),
              ),
              title: RootFolderCardContent(
                folderPath: folder.path,
                folderName: folder.name,
                folderDuration: folder.totalDuration,
                detailTarget: AudioDetailTarget.libraryRootFolder(folder.path),
                trailingActions: trailingActions,
                index: widget.index,
                isSelected: widget.isSelected,
                isPinned: isPinned,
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
          tilePadding: const EdgeInsets.fromLTRB(6, 0, 4, 0),
          childrenPadding: const EdgeInsets.fromLTRB(4, 0, 0, 0),
          title: SizedBox(
            height: _childFolderTileHeight,
            child: Row(
              children: [
                Icon(
                  _expanded ? Icons.folder_open_rounded : Icons.folder_rounded,
                  size: 20,
                  color: cs.primary.withValues(alpha: 0.8),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: SizedBox(
                    height: _childFolderTitleBlockHeight,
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
          trailing: SizedBox(
            width: 30,
            height: _childFolderTileHeight,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (hasChildren)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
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
                    placeholder: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    content: _hasLoadError
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: OperationStatusBanner(
                              key: ValueKey<String>(
                                'folder_children_error:${folder.path}',
                              ),
                              label: i18n.tr('operation_failed_retry'),
                              onRetry: () =>
                                  unawaited(_loadChildren(refresh: true)),
                              retryTooltip: i18n.tr('retry'),
                            ),
                          )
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

    final folderShape = isRootFolder
        ? cardShape
        : RoundedRectangleBorder(borderRadius: folderRadius);
    final cardContent = Material(
      color: Colors.transparent,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      child: AppEntryInkWell(
        customBorder: folderShape,
        excludeMarkedRegions: isRootFolder,
        canRequestFocus: widget.isSelectionMode,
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

    final card = SwipeRevealCard(
      onSelectMultiple: isRootFolder ? widget.onLongPress : null,
      selectMultipleLabel: i18n.tr('select_multiple'),
      onTertiaryAction: defaultTargetPlatform == TargetPlatform.windows
          ? () => unawaited(
              openLocalContainingFolder(context, ref, widget.folder.path),
            )
          : null,
      tertiaryActionLabel: i18n.tr('open_containing_folder'),
      tertiaryActionTooltip: i18n.tr('open_containing_folder'),
      tertiaryActionIcon: Icons.folder_open_rounded,
      shape: folderShape,
      swipeEnabled: false,
      enabled: !widget.isSelectionMode,
      closedColor: cs.surface,
      actionLabel: i18n.tr('remove'),
      removeTooltip: i18n.tr('remove_audio_folder'),
      secondaryActionLabel: isRootFolder ? i18n.tr('download') : null,
      secondaryActionIcon: Icons.download_rounded,
      onSecondaryAction:
          isRootFolder && defaultTargetPlatform == TargetPlatform.windows
          ? () => unawaited(
              downloadAudioTargetFromAsmr(
                context: context,
                ref: ref,
                target: AudioDetailTarget.libraryRootFolder(widget.folder.path),
              ),
            )
          : null,
      onLeadingAction: isRootFolder
          ? () => unawaited(
              saveSettingsWithFeedback(
                context,
                () => ref
                    .read(settingsRepositoryProvider)
                    .toggleLibraryPathPinned(widget.folder.path),
              ),
            )
          : null,
      leadingActionLabel: isRootFolder
          ? i18n.tr(isPinned ? 'unpin_from_top' : 'pin_to_top')
          : null,
      leadingActionTooltip: isRootFolder
          ? i18n.tr(isPinned ? 'unpin_from_top' : 'pin_to_top')
          : null,
      leadingActionIcon: Icons.push_pin_rounded,
      leadingActionIconWidget: isPinned ? const PushPinOffIcon() : null,
      onSecondaryLeadingAction: isRootFolder
          ? () => unawaited(
              openLocalWorkReviewEditor(
                context,
                ref,
                AudioDetailTarget.libraryRootFolder(widget.folder.path),
                fallbackTitle: folder.name,
              ),
            )
          : null,
      secondaryLeadingActionLabel: isRootFolder
          ? i18n.tr('work_review_action')
          : null,
      secondaryLeadingActionTooltip: isRootFolder
          ? i18n.tr('work_review_action')
          : null,
      secondaryLeadingActionIcon: Icons.rate_review_rounded,
      onRemove: () => _removeFolder(context),
      onWillReveal: isRootFolder
          ? null
          : () => _expansionController?.collapse(),
      child: cardContent,
    );

    return UndoableRemovalTransition(hidden: isHidden, child: card);
  }
}

class _TrackNodeWidget extends ConsumerWidget {
  const _TrackNodeWidget({
    required this.trackNode,
    this.isPinned,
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
    ref.watch(appLanguageStateProvider);
    final isHidden = ref.watch(
      isUndoableRemovalHiddenProvider(libraryRemovalKey(trackNode.track.path)),
    );
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final library = ref.read(libraryFacadeProvider);
    final playback = ref.read(playbackFacadeProvider);
    final cs = Theme.of(context).colorScheme;
    final track = trackNode.track;
    final removalLabel = i18n.tr(
      library.isLibraryTrack(track.path) ? 'exclude' : 'remove',
    );
    final nameParts = textTranslationText(track.displayName, fileName: true);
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
    final isAlreadyPlaying = ref.watch(isTrackActiveProvider(track.path));
    const cardShape = LibraryLikeCardMetrics.cardShape;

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
      addLabel: i18n.tr('add'),
      playLabel: i18n.tr('play'),
    );

    Widget buildSingleTrackCard(bool useFeaturedCard) {
      return SwipeRevealCard(
        onSelectMultiple: onLongPress,
        selectMultipleLabel: i18n.tr('select_multiple'),
        onTertiaryAction: defaultTargetPlatform == TargetPlatform.windows
            ? () =>
                  unawaited(openLocalContainingFolder(context, ref, track.path))
            : null,
        tertiaryActionLabel: i18n.tr('open_containing_folder'),
        tertiaryActionTooltip: i18n.tr('open_containing_folder'),
        tertiaryActionIcon: Icons.folder_open_rounded,
        shape: cardShape,
        swipeEnabled: false,
        enabled: !isSelectionMode,
        closedColor: isAlreadyPlaying && !track.isVideo && useFeaturedCard
            ? Color.alphaBlend(
                cs.primaryContainer.withValues(alpha: 0.40),
                cs.surface,
              )
            : cs.surface,
        actionLabel: removalLabel,
        removeTooltip: removalLabel,
        secondaryActionLabel: i18n.tr('audio_detail_edit_info'),
        secondaryActionIcon: Icons.edit_rounded,
        onSecondaryAction: defaultTargetPlatform == TargetPlatform.windows
            ? () => unawaited(
                showAudioDetailEditor(
                  context,
                  ref,
                  AudioDetailTarget.singleAudioFile(track.path),
                ),
              )
            : null,
        onLeadingAction: () => unawaited(
          saveSettingsWithFeedback(
            context,
            () => ref
                .read(settingsRepositoryProvider)
                .toggleLibraryPathPinned(track.path),
          ),
        ),
        leadingActionLabel: i18n.tr(isPinned ? 'unpin_from_top' : 'pin_to_top'),
        leadingActionTooltip: i18n.tr(
          isPinned ? 'unpin_from_top' : 'pin_to_top',
        ),
        leadingActionIcon: Icons.push_pin_rounded,
        leadingActionIconWidget: isPinned ? const PushPinOffIcon() : null,
        onSecondaryLeadingAction: () => unawaited(
          openLocalWorkReviewEditor(
            context,
            ref,
            AudioDetailTarget.singleAudioFile(track.path),
            fallbackTitle: track.displayName,
          ),
        ),
        secondaryLeadingActionLabel: i18n.tr('work_review_action'),
        secondaryLeadingActionTooltip: i18n.tr('work_review_action'),
        secondaryLeadingActionIcon: Icons.rate_review_rounded,
        onRemove: () => _removeTrack(context, ref, track),
        child: Material(
          color: Colors.transparent,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          child: AppEntryInkWell(
            customBorder: cardShape,
            canRequestFocus: isSelectionMode,
            onLongPress: onLongPress,
            onTap: isSelectionMode
                ? onToggleSelect
                : () => unawaited(playSingleTrack()),
            excludeMarkedRegions: true,
            child: useFeaturedCard
                ? (displayMode == WorkLibraryDisplayMode.grid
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
                      : ListTile(
                          contentPadding:
                              LibraryLikeCardMetrics.rootTilePadding,
                          minTileHeight:
                              _FolderNodeWidgetState._rootFolderTileHeight,
                          title: SingleMediaFileCardContent(
                            track: track,
                            title: track.displayName,
                            detailTarget: AudioDetailTarget.singleAudioFile(
                              track.path,
                            ),
                            trailingActions: actions,
                            index: index,
                            isSelected: isSelected,
                            isPinned: isPinned,
                          ),
                        ))
                : Padding(
                    padding: const EdgeInsets.all(
                      LibraryLikeCardMetrics.coverDistance,
                    ),
                    child: SingleAudioFileCardContent(
                      path: track.path,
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
      final row = SwipeRevealCard(
        onTertiaryAction: defaultTargetPlatform == TargetPlatform.windows
            ? () =>
                  unawaited(openLocalContainingFolder(context, ref, track.path))
            : null,
        tertiaryActionLabel: i18n.tr('open_containing_folder'),
        tertiaryActionTooltip: i18n.tr('open_containing_folder'),
        tertiaryActionIcon: Icons.folder_open_rounded,
        onLeadingAction: () => unawaited(playSingleTrack()),
        leadingActionLabel: i18n.tr('play'),
        leadingActionTooltip: i18n.tr('play'),
        leadingActionIcon: Icons.play_arrow_rounded,
        onSecondaryLeadingAction: () => unawaited(addTrackToPlaylist()),
        secondaryLeadingActionLabel: i18n.tr('add_to_playlist'),
        secondaryLeadingActionTooltip: i18n.tr('add_to_playlist'),
        secondaryLeadingActionIconWidget: const PlaylistIcon.add(),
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
            canRequestFocus: isSelectionMode,
            onLongPress: onLongPress,
            onTap: isSelectionMode
                ? onToggleSelect
                : () => unawaited(playSingleTrack()),
            child: SizedBox(
              height: kLibraryTrackTileHeight,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: Row(
                  children: [
                    Icon(
                      Icons.audio_file_rounded,
                      size: 16,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: WorkPageTranslationBuilder(
                        texts: [nameParts.source],
                        builder: (context, translate, _) => SearchHighlightedText(
                          text:
                              '${translate(nameParts.source)}${nameParts.suffix}',
                          terms: searchQuery.trim().isEmpty
                              ? null
                              : extractSearchTerms(searchQuery),
                          maxLines: 1,
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: isAlreadyPlaying
                                    ? cs.primary
                                    : cs.onSurface,
                              ) ??
                              const TextStyle(),
                        ),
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
        buildEntries: () => [
          UnifiedMenuEntry<VoidCallback>.action(
            value: () => unawaited(playSingleTrack()),
            icon: Icons.play_arrow_rounded,
            label: i18n.tr('play'),
          ),
          UnifiedMenuEntry<VoidCallback>.action(
            value: () => unawaited(addTrackToPlaylist()),
            iconWidget: const PlaylistIcon.add(),
            label: i18n.tr('add_to_playlist'),
          ),
          UnifiedMenuEntry<VoidCallback>.action(
            value: () => unawaited(
              showAudioDetailEditor(
                context,
                ref,
                AudioDetailTarget.singleAudioFile(track.path),
              ),
            ),
            icon: Icons.edit_rounded,
            label: i18n.tr('audio_detail_edit_info'),
          ),
          UnifiedMenuEntry<VoidCallback>.action(
            value: () => unawaited(_removeTrack(context, ref, track)),
            icon: Icons.delete_outline_rounded,
            label: removalLabel,
            destructive: true,
          ),
        ],
        child: row,
      );
    }

    final result = track.isSingle
        ? buildSingleTrackCard(useFeaturedSingleCard)
        : buildNestedTrackRow();

    return UndoableRemovalTransition(hidden: isHidden, child: result);
  }
}
