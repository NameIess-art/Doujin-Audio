import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/item_actions.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/widgets/file_tree_expansion_motion.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/shimmer_loading.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import 'library_providers.dart';
import 'work_detail_actions.dart';

import 'library_edit_tree_projection.dart';

const double _libraryEditRowMinHeight = 64;

typedef _LibraryEditTrackKey = ({String libraryPath, String trackPath});
typedef _LibraryEditTrackViewState = ({
  String title,
  bool explicitExcluded,
  bool muted,
  bool inheritedExcluded,
});

final _libraryEditTrackViewStateProvider = Provider.autoDispose
    .family<_LibraryEditTrackViewState, _LibraryEditTrackKey>((ref, key) {
      ref.watch(
        libraryStateProvider.select(
          (value) => value.value?.contentRevision ?? 0,
        ),
      );
      final libraryService = ref.read(libraryFacadeProvider);
      final track = libraryService.trackByPath(key.trackPath);
      final persistedDisplayName = libraryService
          .libraryEntryDisplayNameForPath(key.libraryPath, key.trackPath);
      final title = track?.displayName.trim().isNotEmpty == true
          ? track!.displayName
          : persistedDisplayName ??
                PathDisplay.fileName(key.trackPath, withoutExtension: true);
      return (
        title: title,
        explicitExcluded: libraryService.isLibraryTrackExplicitlyExcluded(
          key.libraryPath,
          key.trackPath,
        ),
        muted: libraryService.isLibraryPathExcluded(
          key.libraryPath,
          key.trackPath,
        ),
        inheritedExcluded: libraryService.isLibraryPathInheritedExcluded(
          key.libraryPath,
          key.trackPath,
        ),
      );
    });

class LibraryEditTreeList extends ConsumerStatefulWidget {
  const LibraryEditTreeList({
    super.key,
    required this.libraryPath,
    required this.nodes,
    this.includedCounts,
    required this.initiallyExpanded,
    required this.onRememberFolder,
    this.padding,
    this.leading,
    this.empty,
  });

  final String libraryPath;
  final List<LibraryEditTreeNode> nodes;
  final Map<String, int>? includedCounts;
  final bool initiallyExpanded;
  final void Function(String, LibraryEditFolderTreeNode) onRememberFolder;
  final EdgeInsetsGeometry? padding;
  final Widget? leading;
  final Widget? empty;

  @override
  ConsumerState<LibraryEditTreeList> createState() =>
      _LibraryEditTreeListState();
}

typedef _LibraryEditTreeRow = ({LibraryEditTreeNode node, int depth});

class _LibraryEditTreeListState extends ConsumerState<LibraryEditTreeList>
    with TickerProviderStateMixin {
  final _expandedPaths = <String>{};
  final _searchExpandedPaths = <String>{};
  final _searchCollapsedPaths = <String>{};
  final _rowIndices = <String, int>{};
  List<_LibraryEditTreeRow> _rows = [];
  List<_LibraryEditTreeRow>? _cachedProjectedRows;
  Map<String, int> _cachedProjectedIndices = const {};
  static const _minMotionRowHeight = 48.0;
  late final FileTreeExpansionMotion<String, _LibraryEditTreeRow> _motion;
  List<LibraryEditTreeNode>? _countedNodes;
  int? _countedContentRevision;
  Map<String, int> _includedTrackCounts = const {};

  bool _isFolderExpanded(String pathValue) => widget.initiallyExpanded
      ? _searchExpandedPaths.contains(pathValue) &&
            !_searchCollapsedPaths.contains(pathValue)
      : _expandedPaths.contains(pathValue);

  @override
  void initState() {
    super.initState();
    _motion = FileTreeExpansionMotion(this, () {
      if (mounted) setState(() {});
    });
    _restoreExpansion();
    _updateNodes();
  }

  @override
  void didUpdateWidget(covariant LibraryEditTreeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryPath != widget.libraryPath) {
      _restoreExpansion();
      _searchExpandedPaths.clear();
      _searchCollapsedPaths.clear();
      _countedNodes = null;
    }
    if (oldWidget.libraryPath != widget.libraryPath ||
        !identical(oldWidget.nodes, widget.nodes) ||
        oldWidget.initiallyExpanded != widget.initiallyExpanded) {
      if (widget.initiallyExpanded && !oldWidget.initiallyExpanded) {
        _searchCollapsedPaths.clear();
      }
      _updateNodes();
    }
  }

  String get _storageKey => 'library-edit-expanded:${widget.libraryPath}';

  void _restoreExpansion() {
    final stored =
        PageStorage.maybeOf(
              context,
            )?.readState(context, identifier: _storageKey)
            as Set<String>?;
    _expandedPaths
      ..clear()
      ..addAll(stored ?? const <String>{});
  }

  void _storeExpansion() {
    PageStorage.maybeOf(context)?.writeState(
      context,
      Set<String>.of(_expandedPaths),
      identifier: _storageKey,
    );
  }

  void _updateNodes() {
    _motion.finish();
    if (widget.initiallyExpanded) {
      _searchExpandedPaths.clear();
      void expand(Iterable<LibraryEditTreeNode> nodes) {
        for (final folder in nodes.whereType<LibraryEditFolderTreeNode>()) {
          _searchExpandedPaths.add(folder.pathValue);
          expand(folder.children);
        }
      }

      expand(widget.nodes);
      _searchCollapsedPaths.retainWhere(_searchExpandedPaths.contains);
    } else {
      _searchExpandedPaths.clear();
      _searchCollapsedPaths.clear();
    }
    _projectRows();
  }

  Iterable<_LibraryEditTreeRow> _projectNode(
    LibraryEditTreeNode node,
    int depth,
  ) sync* {
    yield (node: node, depth: depth);
    if (node is LibraryEditFolderTreeNode &&
        _isFolderExpanded(node.pathValue)) {
      for (final child in node.children) {
        yield* _projectNode(child, node.depth + 1);
      }
    }
  }

  void _projectRows() {
    _rows = [
      for (final node in widget.nodes)
        ..._projectNode(
          node,
          node is LibraryEditFolderTreeNode ? node.depth : 0,
        ),
    ];
    _rowIndices
      ..clear()
      ..addEntries(
        _rows.indexed.map(
          (entry) => MapEntry(entry.$2.node.pathValue, entry.$1),
        ),
      );
  }

  void _toggleFolder(LibraryEditFolderTreeNode folder) {
    setState(() {
      final key = folder.pathValue;
      final index = _rowIndices[key];
      if (index == null) return;
      final bool expanding;
      if (widget.initiallyExpanded) {
        expanding = _searchCollapsedPaths.remove(key);
        if (!expanding) {
          _searchCollapsedPaths.add(key);
        } else {
          _searchExpandedPaths.add(key);
        }
      } else {
        expanding = !_expandedPaths.remove(key);
        if (expanding) _expandedPaths.add(key);
        _storeExpansion();
      }
      final outgoing = replaceFileTreeDescendants(
        _rows,
        _rowIndices,
        parent: index,
        keyOf: (row) => row.node.pathValue,
        depthOf: (row) => row.depth,
        children: [
          if (expanding)
            for (final child in folder.children)
              ..._projectNode(child, folder.depth + 1),
        ],
        outgoingRowLimit: expanding
            ? 0
            : FileTreeExpansionMotion.outgoingRowLimit(
                context,
                _minMotionRowHeight,
              ),
      );
      if (!MediaQuery.disableAnimationsOf(context)) {
        _motion.start(key, outgoing: outgoing);
      } else {
        _motion.finish();
      }
    });
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  Map<String, int> _countsForUnprojectedNodes() {
    final library = ref.read(libraryFacadeProvider);
    final contentRevision = ref.watch(
      libraryStateProvider.select(
        (value) =>
            value.value?.contentRevision ?? library.state.contentRevision,
      ),
    );
    // Folder expansion only changes visible rows. Count each track once per
    // projection or exclusion change, including the filtered search projection.
    if (!identical(_countedNodes, widget.nodes) ||
        _countedContentRevision != contentRevision) {
      final exclusions = library.libraryExclusionMatcherForLibrary(
        widget.libraryPath,
      );
      final checkEntry = PathMatcher.isContentUri(widget.libraryPath);
      _includedTrackCounts = LibraryEditTreeProjection(widget.libraryPath)
          .includedTrackCounts(
            widget.nodes,
            exclusions.hasExclusions
                ? (trackPath) => !exclusions.isEntryExcluded(
                    checkEntry
                        ? library.libraryEntryForPath(
                            widget.libraryPath,
                            trackPath,
                          )
                        : null,
                    trackPath,
                  )
                : (_) => true,
          );
      _countedNodes = widget.nodes;
      _countedContentRevision = contentRevision;
    }
    return _includedTrackCounts;
  }

  Map<String, int> _indicesForRows(List<_LibraryEditTreeRow> rows) {
    if (identical(rows, _rows)) return _rowIndices;
    final cached = _cachedProjectedRows;
    if (cached != null &&
        cached.length == rows.length &&
        (rows.isEmpty ||
            (identical(cached.first, rows.first) &&
                identical(cached.last, rows.last)))) {
      var same = true;
      for (var i = 0; i < rows.length; i++) {
        if (!identical(cached[i], rows[i])) {
          same = false;
          break;
        }
      }
      if (same) return _cachedProjectedIndices;
    }
    final next = <String, int>{
      for (var i = 0; i < rows.length; i++) rows[i].node.pathValue: i,
    };
    _cachedProjectedRows = rows;
    _cachedProjectedIndices = next;
    return next;
  }

  @override
  Widget build(BuildContext context) {
    final counts = widget.includedCounts ?? _countsForUnprojectedNodes();
    final rows = _motion.project(
      context,
      _rows,
      parentIndex: (rows, key) => _indicesForRows(rows)[key],
      depth: (row) => row.depth,
      minRowHeight: _minMotionRowHeight,
    );
    final indices = _indicesForRows(rows);
    final offset = widget.leading == null ? 0 : 1;
    return ListView.builder(
      padding: widget.padding,
      addAutomaticKeepAlives: false,
      itemCount: offset + (rows.isEmpty ? 1 : rows.length),
      findChildIndexCallback: (key) {
        if (key is! ValueKey<String>) return null;
        final index = indices[key.value];
        return index == null ? null : index + offset;
      },
      itemBuilder: (context, index) {
        if (index < offset) return widget.leading!;
        if (rows.isEmpty) return widget.empty ?? const SizedBox.shrink();
        final rowIndex = index - offset;
        final row = rows[rowIndex];
        final node = row.node;
        return _motion.wrap(
          rowIndex,
          node is LibraryEditFolderTreeNode
              ? _LibraryEditFolderTreeTile(
                  libraryPath: widget.libraryPath,
                  folder: node,
                  includedCount: counts[node.folderPath] ?? 0,
                  expanded: _isFolderExpanded(node.pathValue),
                  onToggle: () => _toggleFolder(node),
                  onRememberFolder: widget.onRememberFolder,
                )
              : _LibraryEditTrackTile(
                  libraryPath: widget.libraryPath,
                  trackPath: node.pathValue,
                  depth: row.depth,
                ),
          key: ValueKey(node.pathValue),
        );
      },
    ).withWindowsSmoothScroll();
  }
}

class _LibraryEditFolderTreeTile extends ConsumerWidget {
  const _LibraryEditFolderTreeTile({
    required this.libraryPath,
    required this.folder,
    required this.includedCount,
    required this.expanded,
    required this.onToggle,
    required this.onRememberFolder,
  });

  final String libraryPath;
  final LibraryEditFolderTreeNode folder;
  final int includedCount;
  final bool expanded;
  final VoidCallback onToggle;
  final void Function(String, LibraryEditFolderTreeNode) onRememberFolder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    ref.watch(
      libraryStateProvider.select((value) => value.value?.contentRevision ?? 0),
    );
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final libraryService = ref.read(libraryFacadeProvider);
    final cs = Theme.of(context).colorScheme;
    final folderPath = folder.folderPath;
    final isRoot = folder.depth == 0;
    final explicitExcluded = libraryService.isLibraryFolderExplicitlyExcluded(
      libraryPath,
      folderPath,
    );
    final inheritedExcluded = libraryService.isLibraryPathInheritedExcluded(
      libraryPath,
      folderPath,
    );
    final muted = libraryService.isLibraryPathExcluded(libraryPath, folderPath);
    void toggleExclude() {
      if (inheritedExcluded) return;
      if (folder.children.isNotEmpty) {
        onRememberFolder(folderPath, folder);
      }
      libraryService.setLibraryFolderExcluded(
        libraryPath,
        folderPath,
        !explicitExcluded,
      );
    }

    return Semantics(
      expanded: expanded,
      child: UnifiedContextMenuRegion(
        enabled: defaultTargetPlatform == TargetPlatform.windows,
        shape: RoundedRectangleBorder(
          borderRadius: FileTreeRow.borderRadiusOf(context),
        ),
        buildEntries: () => [
          if (defaultTargetPlatform == TargetPlatform.windows)
            ...resolveItemActions(i18n, {
              ItemAction.folder: () =>
                  openLocalContainingFolder(context, ref, folderPath),
            }),
          if (!inheritedExcluded)
            UnifiedMenuEntry<VoidCallback>.action(
              value: toggleExclude,
              icon: explicitExcluded
                  ? Icons.restore_rounded
                  : Icons.block_rounded,
              label: i18n.tr(explicitExcluded ? 'restore' : 'exclude'),
              destructive: !explicitExcluded,
            ),
        ],
        child: FileTreeRow(
          title: folder.name,
          subtitle: i18n.tr('audio_count', {'count': includedCount}),
          depth: folder.depth,
          minHeight: isRoot ? _libraryEditRowMinHeight : 48,
          titleMaxLines: isRoot ? 2 : 1,
          reserveSubtitleSpace: true,
          verticalPadding: isRoot ? 4 : 2,
          isFolder: true,
          titleColor: muted
              ? cs.onSurfaceVariant
              : (expanded ? cs.primary : cs.onSurface),
          surfaceKey: ValueKey('library-edit-folder-surface:$folderPath'),
          onTap: onToggle,
          leading: Icon(
            muted
                ? Icons.folder_off_rounded
                : (expanded
                      ? AppDesignTokens.openFolderIcon
                      : AppDesignTokens.folderIcon),
            size: AppDesignTokens.fileEntryIconSize,
            color: muted
                ? cs.onSurfaceVariant
                : AppDesignTokens.of(context).folderColor,
          ),
          trailingSpacing: AppSpacing.xxs,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: _LibraryEditExclusionButton(
                  excluded: explicitExcluded,
                  inheritedExcluded: inheritedExcluded,
                  onPressed: inheritedExcluded ? null : toggleExclude,
                ),
              ),
              const SizedBox(width: 2),
              FileTreeExpansionArrow(
                expanded: expanded,
                color: muted
                    ? cs.onSurfaceVariant
                    : (expanded ? cs.primary : cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LibraryEditTrackTile extends ConsumerWidget {
  const _LibraryEditTrackTile({
    required this.libraryPath,
    required this.trackPath,
    required this.depth,
  });

  final int depth;
  final String libraryPath;
  final String trackPath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewState = ref.watch(
      _libraryEditTrackViewStateProvider((
        libraryPath: libraryPath,
        trackPath: trackPath,
      )),
    );
    final libraryFacade = ref.read(libraryFacadeProvider);
    final cs = Theme.of(context).colorScheme;

    void toggleExclude() {
      if (viewState.inheritedExcluded) return;
      libraryFacade.setLibraryTrackExcluded(
        libraryPath,
        trackPath,
        !viewState.explicitExcluded,
      );
    }

    return UnifiedContextMenuRegion(
      enabled: defaultTargetPlatform == TargetPlatform.windows,
      shape: RoundedRectangleBorder(
        borderRadius: FileTreeRow.borderRadiusOf(context),
      ),
      buildEntries: () {
        final i18n = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(appLanguageProviderInstanceProvider);
        return [
          if (defaultTargetPlatform == TargetPlatform.windows)
            ...resolveItemActions(i18n, {
              ItemAction.folder: () =>
                  openLocalContainingFolder(context, ref, trackPath),
            }),
          if (!viewState.inheritedExcluded)
            UnifiedMenuEntry<VoidCallback>.action(
              value: toggleExclude,
              icon: viewState.explicitExcluded
                  ? Icons.restore_rounded
                  : Icons.block_rounded,
              label: i18n.tr(
                viewState.explicitExcluded ? 'restore' : 'exclude',
              ),
              destructive: !viewState.explicitExcluded,
            ),
        ];
      },
      child: FileTreeRow(
        title: viewState.title,
        depth: depth,
        minHeight: 48,
        titleMaxLines: 2,
        verticalPadding: 2,
        titleColor: viewState.muted ? cs.onSurfaceVariant : cs.onSurface,
        surfaceKey: ValueKey('library-edit-track-surface:$trackPath'),
        leading: Icon(
          viewState.muted
              ? Icons.music_off_rounded
              : AppDesignTokens.audioFileIcon,
          color: viewState.muted ? cs.onSurfaceVariant : cs.primary,
          size: AppDesignTokens.fileEntryIconSize,
        ),
        trailingSpacing: AppSpacing.xxs,
        trailing: _LibraryEditExclusionButton(
          excluded: viewState.explicitExcluded,
          inheritedExcluded: viewState.inheritedExcluded,
          onPressed: viewState.inheritedExcluded ? null : toggleExclude,
        ),
      ),
    );
  }
}

class _LibraryEditExclusionButton extends ConsumerWidget {
  const _LibraryEditExclusionButton({
    required this.excluded,
    required this.onPressed,
    this.inheritedExcluded = false,
  });

  final bool excluded;
  final VoidCallback? onPressed;
  final bool inheritedExcluded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    return IconButton(
      tooltip: i18n.tr(
        inheritedExcluded
            ? 'excluded_by_parent'
            : (excluded ? 'restore' : 'exclude'),
      ),
      onPressed: onPressed,
      style: appCompactIconButtonStyle(
        size: AppControlMetrics.rowIconButtonTouchSize,
        iconSize: 22,
        foregroundColor: excluded
            ? null
            : Theme.of(context).colorScheme.error,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(
        excluded ? Icons.restore_rounded : Icons.block_rounded,
        size: 22,
      ),
    );
  }
}

class LibraryEditTreeSkeleton extends StatelessWidget {
  const LibraryEditTreeSkeleton({super.key, required this.viewportHeight});

  final double viewportHeight;

  static const List<double> _titleFractions = [
    0.48,
    0.62,
    0.40,
    0.55,
    0.36,
    0.50,
  ];

  @override
  Widget build(BuildContext context) {
    final iconRadius = AppDesignTokens.of(context).radiusCapsule;
    final rowHeight = FileTreeRow.layoutHeight(
      context,
      minHeight: _libraryEditRowMinHeight,
      titleMaxLines: 2,
      reserveSubtitleSpace: true,
    );
    final itemCount = (viewportHeight / rowHeight).ceil();
    return ShimmerLoader(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < itemCount; i++)
            SizedBox(
              height: rowHeight,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.tight,
                  vertical: AppSpacing.xxs,
                ),
                child: Row(
                  children: [
                    const ShimmerContainer(
                      width: AppDesignTokens.fileEntryIconSize,
                      height: AppDesignTokens.fileEntryIconSize,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FractionallySizedBox(
                            widthFactor:
                                _titleFractions[i % _titleFractions.length],
                            child: ShimmerContainer(
                              height: 14,
                              borderRadius: AppDesignTokens.of(
                                context,
                              ).radiusSmall,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ShimmerContainer(
                            height: 11,
                            width: 60,
                            borderRadius: iconRadius,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    SizedBox(
                      width: 44,
                      child: Center(
                        child: ShimmerContainer(
                          width: 22,
                          height: 22,
                          borderRadius: iconRadius,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    ShimmerContainer(
                      width: 18,
                      height: 18,
                      borderRadius: iconRadius,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
