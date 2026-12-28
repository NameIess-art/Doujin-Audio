import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/browse_page_scroll.dart';
import '../../../app/presentation/app_presentation_providers.dart';

import '../../../app/localization/app_language_provider.dart';
import '../application/library_facade.dart';
import '../domain/library_node.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/immutable_collections.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/ui/undoable_removal_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/animated_reorder.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/scroll_to_top_list.dart';
import '../../../core/widgets/sliver_masonry_grid.dart';

import 'library_tab_ui_helpers.dart';
import 'library_card_artwork.dart';
import 'library_providers.dart';
import 'library_tab_tree_widgets.dart';
import 'library_cover_ui_controller.dart';
import '../../settings/presentation/settings_providers.dart';

class _LoadedLibraryFolder {
  const _LoadedLibraryFolder({required this.folder, required this.revision});

  final FolderNode folder;
  final int revision;
}

typedef _ProjectionInput = ({
  List<LibraryNode> tree,
  Map<String, _LoadedLibraryFolder> loaded,
  Set<String> expanded,
  Map<String, bool> motions,
});

typedef _LibraryProjection = ({
  List<String> ids,
  Map<String, int> indices,
});

Iterable<VisibleLibraryItem> _projectLibraryRows(_ProjectionInput input) {
  final hasOpenFolders = input.expanded.isNotEmpty || input.motions.isNotEmpty;
  Iterable<VisibleLibraryItem> project(
    List<LibraryNode> nodes,
    int depth, {
    bool revealed = true,
    bool animate = false,
  }) sync* {
    for (final node in nodes) {
      yield VisibleLibraryItem(
        node: node,
        depth: depth,
        revealed: revealed,
        animateInitialReveal: animate,
      );
      if (!hasOpenFolders || node is! FolderNode) continue;
      final path = PathMatcher.normalize(node.path);
      final expanded = input.expanded.contains(path);
      final motion = input.motions[path];
      if (!expanded && motion != false) continue;
      final showChildren = revealed && expanded;
      final animateChildren = animate || (showChildren && motion == true);
      final loaded = depth == 0 ? input.loaded[path]?.folder : null;
      final children = (loaded ?? node).children;
      if (children.isNotEmpty) {
        yield* project(
          children,
          depth + 1,
          revealed: showChildren,
          animate: animateChildren,
        );
      }
    }
  }

  return project(input.tree, 0);
}

_LibraryProjection _indexLibraryRows(List<String> paths) {
  final ids = <String>[];
  final indicesById = <String, int>{};
  for (final path in paths) {
    final id = PathMatcher.equivalenceKey(path);
    indicesById[id] = ids.length;
    ids.add(id);
  }
  final visibleIds = immutableList(ids);
  return (
    ids: visibleIds,
    indices: Map.unmodifiable(indicesById),
  );
}

class LibraryTreeList extends ConsumerStatefulWidget {
  const LibraryTreeList({
    super.key,
    required this.tree,
    required this.structureRevision,
    required this.selectedPaths,
    required this.isSelectionMode,
    required this.scrollController,
    required this.i18n,
    required this.topPadding,
    required this.bottomPadding,
    required this.cacheExtent,
    required this.physics,
    required this.loadFolder,
    required this.currentStructureRevision,
    required this.onLongPress,
    required this.onToggleSelect,
    this.onProjectionAvailabilityChanged,
  });
  final List<LibraryNode> tree;
  final int structureRevision;
  final Set<String> selectedPaths;
  final bool isSelectionMode;
  final ScrollController scrollController;
  final AppLanguageProvider i18n;
  final double topPadding;
  final double bottomPadding;
  final double cacheExtent;
  final ScrollPhysics? physics;
  final Future<FolderNode?> Function(String path) loadFolder;
  final int Function() currentStructureRevision;
  final ValueChanged<LibraryNode> onLongPress;
  final ValueChanged<LibraryNode> onToggleSelect;
  final ValueChanged<bool>? onProjectionAvailabilityChanged;
  @override
  ConsumerState<LibraryTreeList> createState() => _LibraryTreeListState();
}

class _LibraryTreeListState extends ConsumerState<LibraryTreeList>
    with TickerProviderStateMixin {
  final Set<String> _expandedCardPaths = <String>{};
  final Set<String> _folderTreeErrorPaths = <String>{};
  final Map<String, bool> _cardExpansionMotions = <String, bool>{};
  final Map<String, Timer> _cardExpansionMotionTimers = <String, Timer>{};
  final Map<String, _LoadedLibraryFolder> _loadedFolderTrees =
      <String, _LoadedLibraryFolder>{};
  final Map<String, int> _loadingFolderTreeRevisions = <String, int>{};
  final Map<
    String,
    ({AnimationController controller, Animation<double> opacity})
  >
  _folderLoadAnimations = {};
  final Set<AnimationController> _pendingDisposedFolderControllers = {};
  final Set<String> _pendingFolderReveals = {};
  List<VisibleLibraryItem> _visibleItemsCache = const <VisibleLibraryItem>[];
  Set<String> _presentedPinnedPaths = const {};
  List<String> _visibleItemIds = const [];
  Map<String, int> _itemIndexById = const {};
  final Map<Key, int> _itemKeyIndices = {};
  int _visibleItemsVersion = 0;
  (List<LibraryNode>, int, int)? _projectionRequest;
  bool _projectionRunning = false;
  int _presentedProjectionVersion = -1;
  bool _uniformRoots = true;
  final _rowOffsets = LibraryRowOffsets();
  Object _rowLayout = Object();
  final _masonryGridKey = GlobalKey();
  int _layoutColumns = 1;
  bool _tickerModeEnabled = true;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  ModalRoute<dynamic>? _route;
  Object? _projectionError;
  VoidCallback? _pendingProjectionCommit;
  late final String _projectionCommitKey =
      'library_projection_${identityHashCode(this)}';
  late final String _folderCommitKey =
      'library_folders_${identityHashCode(this)}';
  final Map<String, ({FolderNode? folder, int revision, bool animate})>
  _pendingFolderResults = {};
  int _prunedFolderTreeRevision = -1;
  final Map<String, GlobalKey> _itemKeys = {};
  final Set<String> _removingItemIds = {};
  final Set<UndoableRemovalKey> _removalKeys = {};
  bool _removalMotionActive = false;
  Timer? _removalMotionTimer;
  LibraryCoverUiController? _coverUi;
  @override
  void initState() {
    super.initState();
    final expanded = ref
        .read(browsePageStateStoreProvider)
        .stateFor('library')['expanded'];
    if (expanded is List) {
      _expandedCardPaths.addAll(expanded.whereType<String>());
    }
  }

  @override
  void didUpdateWidget(covariant LibraryTreeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isSelectionMode &&
        !oldWidget.isSelectionMode &&
        (_expandedCardPaths.isNotEmpty || _cardExpansionMotions.isNotEmpty)) {
      _expandedCardPaths.clear();
      _cardExpansionMotions.clear();
      _visibleItemsVersion++;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = TickerMode.getValuesNotifier(context);
    if (!identical(notifier, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_handleActivityChanged);
      _tickerModeNotifier = notifier;
      notifier.addListener(_handleActivityChanged);
    }
    _handleActivityChanged();
  }

  void _handleActivityChanged() {
    _tickerModeEnabled = _tickerModeNotifier?.value.enabled ?? true;
    _coverUi?.refreshBrowsePrefetch(this);
    _scheduleFolderCommit();
    _scheduleProjectionCommit();
    _prepareVisibleItems();
    if (_tickerModeEnabled &&
        _presentedProjectionVersion == _visibleItemsVersion) {
      for (final entry in _cardExpansionMotions.entries) {
        _scheduleExpansionEnd(entry.key, entry.value);
      }
    }
    if (_tickerModeEnabled && _removalMotionActive) {
      _scheduleRemovalMotionEnd();
    }
  }

  @override
  void dispose() {
    _coverUi?.cancelBrowsePrefetch(this);
    _tickerModeNotifier?.removeListener(_handleActivityChanged);
    UiInteractionCoordinator.instance.cancelCommit(_projectionCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_folderCommitKey);
    _pendingProjectionCommit = null;
    _pendingFolderResults.clear();
    _removalMotionTimer?.cancel();
    for (final timer in _cardExpansionMotionTimers.values) {
      timer.cancel();
    }
    for (final animation in _folderLoadAnimations.values) {
      animation.controller.dispose();
    }
    _folderLoadAnimations.clear();
    for (final controller in _pendingDisposedFolderControllers) {
      controller.dispose();
    }
    _pendingDisposedFolderControllers.clear();
    super.dispose();
  }

  void _retireFolderLoadController(AnimationController controller) {
    controller.stop(canceled: false);
    if (!_pendingDisposedFolderControllers.add(controller)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingDisposedFolderControllers.remove(controller)) {
        controller.dispose();
      }
    });
  }

  void _handleRemovalChanged(
    UndoableRemovalState? previous,
    UndoableRemovalState next,
  ) {
    var changed = false;
    for (final key in next.hiddenKeys) {
      if (key.namespace == 'library') {
        _removalKeys.add(key);
        changed =
            _removingItemIds.add(PathMatcher.equivalenceKey(key.id)) || changed;
      }
    }
    for (final key in next.restoredKeys) {
      if (key.namespace == 'library') {
        _removalKeys.add(key);
        changed =
            _removingItemIds.remove(PathMatcher.equivalenceKey(key.id)) ||
            changed;
      }
    }
    if (!changed) return;
    setState(() => _removalMotionActive = true);
    _scheduleRemovalMotionEnd();
  }

  void _scheduleRemovalMotionEnd() {
    _removalMotionTimer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !TickerMode.getValuesNotifier(context).value.enabled) {
        return;
      }
      // Undo runs the existing row's size animation in reverse. Start the quiet
      // window after its first ticker frame, retaining variable extents until
      // the row has completed rather than constraining its unfinished motion.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !TickerMode.getValuesNotifier(context).value.enabled) {
          return;
        }
        _removalMotionTimer?.cancel();
        _removalMotionTimer = Timer(kAppMotionStandard, () {
          _removalMotionTimer = null;
          // A hidden page can receive undo before its ticker has ever started.
          // Resume the quiet window when the page enables tickers again.
          if (mounted && TickerMode.getValuesNotifier(context).value.enabled) {
            setState(() {
              _removalMotionActive = false;
              _removalKeys.removeWhere(
                (key) => !_removingItemIds.contains(
                  PathMatcher.equivalenceKey(key.id),
                ),
              );
            });
          }
        });
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  void _handleCardExpansionChanged(FolderNode folder, bool expanded) {
    final folderPath = folder.path;
    final normalizedPath = PathMatcher.normalize(folderPath);
    _cardExpansionMotionTimers.remove(normalizedPath)?.cancel();
    final changed = expanded
        ? _expandedCardPaths.add(normalizedPath)
        : _expandedCardPaths.remove(normalizedPath);
    if (!changed || !mounted) return;
    ref.read(browsePageStateStoreProvider).update('library', {
      'expanded': _expandedCardPaths.toList(),
    });
    final animate = !MediaQuery.disableAnimationsOf(context);
    setState(() {
      if (animate) {
        _cardExpansionMotions[normalizedPath] = expanded;
      } else {
        _cardExpansionMotions.remove(normalizedPath);
      }
      _visibleItemsVersion++;
    });
    if (expanded && folder.depth == 0) {
      unawaited(_loadExpandedFolderTree(folderPath));
    }
  }

  void _scheduleExpansionEnd(String path, bool expanded) {
    if (_cardExpansionMotionTimers.containsKey(path)) return;
    // Match AnimatedTreeReveal's full duration (kAppFadeDuration = 320ms) so
    // collapsing rows reach height 0 before being removed from the sliver list.
    _cardExpansionMotionTimers[path] = Timer(kAppFadeDuration, () {
      _cardExpansionMotionTimers.remove(path);
      if (!mounted || _cardExpansionMotions[path] != expanded) return;
      if (!_tickerModeEnabled) return;
      setState(() {
        _cardExpansionMotions.remove(path);
        _visibleItemsVersion++;
      });
    });
  }

  Future<void> _loadExpandedFolderTree(String folderPath) async {
    final normalizedPath = PathMatcher.normalize(folderPath);
    final revision = widget.currentStructureRevision();
    if (_loadedFolderTrees[normalizedPath]?.revision == revision ||
        _loadingFolderTreeRevisions[normalizedPath] == revision ||
        _pendingFolderResults[normalizedPath]?.revision == revision) {
      return;
    }
    _loadingFolderTreeRevisions[normalizedPath] = revision;
    try {
      final folder = await widget.loadFolder(folderPath);
      if (!mounted) return;
      if (widget.currentStructureRevision() != revision) return;
      _pendingFolderResults[normalizedPath] = (
        folder: folder,
        revision: revision,
        animate:
            _tickerModeEnabled &&
            _route?.isCurrent != false &&
            !MediaQuery.disableAnimationsOf(context),
      );
      _scheduleFolderCommit();
    } catch (e, st) {
      AppLogService.warning(
        'Failed to load expanded folder tree: $folderPath',
        error: e,
        stackTrace: st,
      );
      if (mounted && widget.currentStructureRevision() == revision) {
        _pendingFolderResults[normalizedPath] = (
          folder: null,
          revision: revision,
          animate: false,
        );
        _scheduleFolderCommit();
      }
    } finally {
      if (_loadingFolderTreeRevisions[normalizedPath] == revision) {
        _loadingFolderTreeRevisions.remove(normalizedPath);
      }
    }
  }

  void _scheduleFolderCommit() {
    if (_pendingFolderResults.isEmpty) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _folderCommitKey,
      structural: true,
      canRun: () => mounted && _tickerModeEnabled,
      commit: () {
        if (!mounted) return;
        final revision = widget.currentStructureRevision();
        final results = Map.of(_pendingFolderResults);
        _pendingFolderResults.clear();
        for (final entry in results.entries) {
          if (entry.value.revision != revision) continue;
          final folder = entry.value.folder;
          if (folder == null) {
            _folderTreeErrorPaths.add(entry.key);
          } else {
            _applyLoadedFolder(
              entry.key,
              folder,
              revision,
              animate: entry.value.animate,
            );
          }
        }
        setState(() => _visibleItemsVersion++);
      },
    );
  }

  void _applyLoadedFolder(
    String normalizedPath,
    FolderNode folder,
    int revision, {
    required bool animate,
  }) {
    _folderTreeErrorPaths.remove(normalizedPath);
    final previousFolder = _loadedFolderTrees[normalizedPath]?.folder;
    if (animate && previousFolder == null && folder.children.isNotEmpty) {
      _pendingFolderReveals.add(normalizedPath);
    }
    _loadedFolderTrees[normalizedPath] = _LoadedLibraryFolder(
      folder: folder,
      revision: revision,
    );
    if (previousFolder != null) {
      _removeMissingExpandedFolderPaths(previousFolder, folder);
    }
  }

  void _startFolderReveal(String normalizedPath) {
    final folder = _loadedFolderTrees[normalizedPath]?.folder;
    if (folder == null) return;
    if (folder.children.isNotEmpty &&
        _expandedCardPaths.contains(normalizedPath) &&
        _route?.isCurrent != false &&
        !MediaQuery.disableAnimationsOf(context) &&
        widget.tree.whereType<FolderNode>().any(
          (root) =>
              PathMatcher.equalsNormalized(root.path, folder.path) &&
              root.children.isEmpty,
        )) {
      final animation = AnimationController(
        vsync: this,
        duration: kAppFadeDuration,
      );
      _folderLoadAnimations[normalizedPath] = (
        controller: animation,
        opacity: animation.drive(CurveTween(curve: kAppFadeCurve)),
      );
      animation.addStatusListener((status) {
        if (status != AnimationStatus.completed || !mounted) return;
        final removed = _folderLoadAnimations.remove(normalizedPath);
        if (removed == null) return;
        setState(() {});
        // Rows detach their FadeTransition listeners in this frame's build.
        _retireFolderLoadController(removed.controller);
      });
      unawaited(animation.forward());
    }
  }

  void _prepareVisibleItems() {
    if (!_tickerModeEnabled) return;
    _pruneFolderTreeCaches(widget.tree, widget.structureRevision);
    if (widget.tree.isEmpty &&
        _visibleItemsCache.isEmpty &&
        _projectionError == null) {
      return;
    }
    final request = (
      widget.tree,
      widget.structureRevision,
      _visibleItemsVersion,
    );
    if (_projectionRequest == request || _projectionRunning) return;
    _projectionRequest = request;
    _projectionRunning = true;
    final input = (
      tree: widget.tree,
      loaded: Map<String, _LoadedLibraryFolder>.of(_loadedFolderTrees),
      expanded: Set<String>.of(_expandedCardPaths),
      motions: Map<String, bool>.of(_cardExpansionMotions),
    );
    unawaited(_prepareProjection(input, request));
  }

  Future<void> _prepareProjection(
    _ProjectionInput input,
    (List<LibraryNode>, int, int) request,
  ) async {
    final pinnedPaths =
        ref.read(settingsStateProvider).value?.pinnedLibraryPaths.toSet() ??
        const <String>{};
    try {
      // Row construction already runs in short slices. Walk the source nodes
      // directly so the worker receives only visible paths, without the
      // parent-linked folder and track graphs.
      final previousItems = _visibleItemsCache;
      final items = <VisibleLibraryItem>[];
      final paths = <String>[];
      var sameRows = true;
      var uniformRoots = true;
      final slice = Stopwatch()..start();
      for (final item in _projectLibraryRows(input)) {
        final index = items.length;
        sameRows =
            sameRows &&
            index < previousItems.length &&
            identical(item.node, previousItems[index].node);
        items.add(item);
        paths.add(item.node.path);
        uniformRoots =
            uniformRoots &&
            item.depth == 0 &&
            isSelectableLibraryNode(item.node);
        if (slice.elapsedMicroseconds >= 1000) {
          await Future<void>.delayed(Duration.zero);
          if (!mounted) return;
          if ((widget.tree, widget.structureRevision, _visibleItemsVersion) !=
              request) {
            _projectionRequest = null;
            return;
          }
          slice.reset();
        }
      }
      // An expansion can finish with all rows still in the same positions.
      // Its settled rows need only new reveal flags, so keep their indexes.
      final reuseIndex =
          sameRows &&
          previousItems.length == items.length &&
          identical(previousItems, _visibleItemsCache);
      final projection = reuseIndex
          ? (
              ids: _visibleItemIds,
              indices: _itemIndexById,
            )
          : paths.length < 1024
          ? _indexLibraryRows(paths)
          : await compute(_indexLibraryRows, paths);
      final rowLayout = reuseIndex ? _rowLayout : Object();
      if (!uniformRoots) {
        await _rowOffsets.prepare(
          rows: rowLayout,
          length: items.length,
          columns: _layoutColumns,
          itemExtent: (index) => libraryTileExtent(items[index].node),
        );
      }
      if (!mounted) return;
      if ((widget.tree, widget.structureRevision, _visibleItemsVersion) !=
          request) {
        _projectionRequest = null;
        return;
      }
      _pendingProjectionCommit = () {
        if ((widget.tree, widget.structureRevision, _visibleItemsVersion) !=
            request) {
          return;
        }
        for (final path in _pendingFolderReveals) {
          _startFolderReveal(path);
        }
        _pendingFolderReveals.clear();
        for (final entry in input.motions.entries) {
          _scheduleExpansionEnd(entry.key, entry.value);
        }
        setState(() {
          _projectionError = null;
          _presentedProjectionVersion = request.$3;
          _visibleItemsCache = UnmodifiableListView(items);
          _rowLayout = rowLayout;
          // Badges follow the same snapshot as the row order so they cannot
          // appear while the replacement projection is still being prepared.
          _presentedPinnedPaths = pinnedPaths;
          _visibleItemIds = projection.ids;
          _itemIndexById = projection.indices;
          _itemKeys.removeWhere((id, _) => !_itemIndexById.containsKey(id));
          _itemKeyIndices
            ..clear()
            ..addEntries(
              _itemKeys.entries.map(
                (entry) => MapEntry(entry.value, _itemIndexById[entry.key]!),
              ),
            );
          _uniformRoots = uniformRoots;
        });
        widget.onProjectionAvailabilityChanged?.call(items.isNotEmpty);
        if (_expandedCardPaths.isEmpty) return;
        for (final node in widget.tree.whereType<FolderNode>()) {
          final path = PathMatcher.normalize(node.path);
          if (_expandedCardPaths.contains(path) &&
              _loadedFolderTrees[path]?.revision != widget.structureRevision &&
              !_folderTreeErrorPaths.contains(path)) {
            unawaited(_loadExpandedFolderTree(node.path));
          }
        }
      };
      _scheduleProjectionCommit();
    } catch (error, stackTrace) {
      AppLogService.warning(
        'Failed to prepare library rows',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _pendingProjectionCommit = () {
          if ((widget.tree, widget.structureRevision, _visibleItemsVersion) ==
              request) {
            setState(() => _projectionError = error);
            widget.onProjectionAvailabilityChanged?.call(true);
          }
        };
        _scheduleProjectionCommit();
      }
    } finally {
      _projectionRunning = false;
      if (mounted &&
          (widget.tree, widget.structureRevision, _visibleItemsVersion) !=
              request) {
        _prepareVisibleItems();
      }
    }
  }

  void _scheduleProjectionCommit() {
    if (_pendingProjectionCommit == null) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _projectionCommitKey,
      structural: true,
      canRun: () => mounted && _tickerModeEnabled,
      commit: () {
        final commit = _pendingProjectionCommit;
        _pendingProjectionCommit = null;
        commit?.call();
      },
    );
  }

  void _releaseItemKey(String id, GlobalKey key) {
    if (_removingItemIds.contains(id)) return;
    if (identical(_itemKeys[id], key)) {
      _itemKeys.remove(id);
      _itemKeyIndices.remove(key);
    }
  }

  void _pruneFolderTreeCaches(List<LibraryNode> tree, int structureRevision) {
    if (_prunedFolderTreeRevision == structureRevision) return;
    _prunedFolderTreeRevision = structureRevision;
    if (_loadedFolderTrees.isEmpty &&
        _loadingFolderTreeRevisions.isEmpty &&
        _folderTreeErrorPaths.isEmpty &&
        _expandedCardPaths.isEmpty) {
      return;
    }
    final rootPaths = tree
        .whereType<FolderNode>()
        .map((folder) => PathMatcher.normalize(folder.path))
        .toSet();
    var changed = false;
    final removedRootPaths = _loadedFolderTrees.keys
        .where((path) => !rootPaths.contains(path))
        .toList(growable: false);
    for (final path in removedRootPaths) {
      _loadedFolderTrees.remove(path);
      final removed = _folderLoadAnimations.remove(path);
      if (removed != null) {
        _retireFolderLoadController(removed.controller);
      }
      changed = true;
    }
    _loadingFolderTreeRevisions.removeWhere((path, _) {
      final remove = !rootPaths.contains(path);
      changed = changed || remove;
      return remove;
    });
    _folderTreeErrorPaths.removeWhere((path) => !rootPaths.contains(path));

    final previousExpandedCount = _expandedCardPaths.length;
    _retainCurrentExpandedFolderPaths(rootPaths: rootPaths);
    changed = changed || _expandedCardPaths.length != previousExpandedCount;
    if (changed) _visibleItemsVersion++;
  }

  void _retainCurrentExpandedFolderPaths({Set<String>? rootPaths}) {
    final validExpandedPaths = <String>{...?rootPaths};
    void collectFolderPaths(FolderNode folder) {
      validExpandedPaths.add(PathMatcher.normalize(folder.path));
      for (final child in folder.children.whereType<FolderNode>()) {
        collectFolderPaths(child);
      }
    }

    for (final loaded in _loadedFolderTrees.values) {
      collectFolderPaths(loaded.folder);
    }
    _expandedCardPaths.retainWhere(
      (path) =>
          validExpandedPaths.contains(path) ||
          (rootPaths?.any(
                (root) =>
                    !_loadedFolderTrees.containsKey(root) &&
                    PathMatcher.isWithinOrEqual(path, root),
              ) ??
              false),
    );
  }

  void _removeMissingExpandedFolderPaths(
    FolderNode previousFolder,
    FolderNode currentFolder,
  ) {
    Set<String> collectPaths(FolderNode root) {
      final paths = <String>{};
      void collect(FolderNode folder) {
        paths.add(PathMatcher.normalize(folder.path));
        for (final child in folder.children.whereType<FolderNode>()) {
          collect(child);
        }
      }

      collect(root);
      return paths;
    }

    final currentPaths = collectPaths(currentFolder);
    final removedPaths = collectPaths(previousFolder)..removeAll(currentPaths);
    _expandedCardPaths.removeAll(removedPaths);
  }

  Future<String?>? _browsePrefetchCoverAt({
    required LibraryFacade library,
    required List<VisibleLibraryItem> visibleItems,
    required bool preparedThumbnails,
    required int index,
  }) {
    final item = visibleItems[index];
    if (item.depth != 0) return null;
    if (preparedThumbnails) {
      if (!library.hasPreparedWorkIndex) return null;
      final target = item.node is FolderNode
          ? AudioDetailTarget.libraryRootFolder(item.node.path)
          : AudioDetailTarget.singleAudioFile(item.node.path);
      return SynchronousFuture<String?>(
        library.resolvedPreparedWork(target)?.thumbnailPath,
      );
    }
    // Offscreen prefetch only consumes already-resolved paths; disk artwork
    // discovery stays restricted to mounted visible cover requests.
    final resolvedPath = switch (item.node) {
      FolderNode(:final path) => library.resolvedCoverPathForFolder(path),
      TrackNode(:final track) when track.isSingle && !track.isVideo =>
        library.resolvedCoverPathForTrack(track),
      _ => null,
    };
    if (resolvedPath == null) return null;
    return SynchronousFuture<String?>(resolvedPath);
  }

  @override
  Widget build(BuildContext context) {
    final libraryFacade = ref.watch(libraryFacadeProvider);
    final librarySupportsPrepared = libraryFacade.supportsPreparedWorkIndex;
    final language =
        ref.watch(appLanguageStateProvider).value?.language ??
        widget.i18n.language;
    final workNameDisplay = ref.watch(workNameDisplayProvider);
    final coverResolution = ref.watch(coverImageResolutionProvider);
    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    _coverUi = ref.read(libraryCoverUiControllerProvider);
    ref.listen(undoableRemovalStateProvider, _handleRemovalChanged);
    _prepareVisibleItems();
    final visibleItems = _visibleItemsCache;
    if (widget.tree.isEmpty || visibleItems.isEmpty) {
      _coverUi!.cancelBrowsePrefetch(this);
    }
    if (widget.tree.isEmpty) return const SizedBox.expand();
    final errorBanner = _projectionError == null
        ? null
        : AppOperationFeedback(
            message: widget.i18n.tr('operation_failed_retry'),
            actionLabel: widget.i18n.tr('retry'),
            onAction: () {
              setState(() {
                _projectionError = null;
                _projectionRequest = null;
              });
              if (visibleItems.isEmpty) {
                widget.onProjectionAvailabilityChanged?.call(false);
              }
            },
          );
    if (visibleItems.isEmpty) {
      return errorBanner ?? const SizedBox.expand();
    }
    final itemIds = _visibleItemIds;
    _removingItemIds.addAll(
      ref
          .read(undoableRemovalStateProvider)
          .hiddenKeys
          .where((key) => key.namespace == 'library')
          .map((key) => PathMatcher.equivalenceKey(key.id)),
    );
    // Committed rows stay collapsed until the source snapshot removes them.
    _removingItemIds.retainWhere(_itemIndexById.containsKey);
    _removalKeys.removeWhere(
      (key) => !_itemIndexById.containsKey(PathMatcher.equivalenceKey(key.id)),
    );
    _itemKeys.removeWhere((id, key) {
      if (_removingItemIds.contains(id) || key.currentContext != null) {
        return false;
      }
      _itemKeyIndices.remove(key);
      return true;
    });
    // Riverpod pauses a hidden row's watch subscriptions with TickerMode. Keep
    // removal streams live through undo so a stale reverse cannot finish first
    // on resume, and retain committed state until the tree removes the row.
    for (final key in _removalKeys) {
      ref.listen(isUndoableRemovalHiddenProvider(key), (_, _) {});
    }
    final fixedTileExtents = libraryTileExtentsAreFixed(context);
    final isGridMode =
        displayMode == WorkLibraryDisplayMode.grid &&
        _expandedCardPaths.isEmpty &&
        _cardExpansionMotions.isEmpty &&
        _uniformRoots;
    final uniformRootRows =
        !isGridMode &&
        !_removalMotionActive &&
        _removingItemIds.isEmpty &&
        _expandedCardPaths.isEmpty &&
        _cardExpansionMotions.isEmpty &&
        _uniformRoots;
    final useFixedExtent = uniformRootRows && fixedTileExtents;
    final useKnownRowExtents =
        !isGridMode &&
        !useFixedExtent &&
        visibleItems.isNotEmpty &&
        _presentedProjectionVersion == _visibleItemsVersion &&
        !_removalMotionActive &&
        _removingItemIds.isEmpty &&
        _cardExpansionMotions.isEmpty &&
        _folderLoadAnimations.isEmpty &&
        _folderTreeErrorPaths.isEmpty &&
        fixedTileExtents;
    Widget buildTopLevelLibraryItem(
      BuildContext context,
      int index, {
      double? gridContentWidth,
    }) {
      final item = visibleItems[index];
      final node = item.node;
      final id = _visibleItemIds[index];
      final needsNormalizedPath =
          _presentedPinnedPaths.isNotEmpty ||
          (node is FolderNode && _expandedCardPaths.isNotEmpty);
      final normalizedPath = needsNormalizedPath
          ? PathMatcher.normalize(node.path)
          : null;
      Widget treeItem = RepaintBoundary(
        child: LibraryTreeItem(
          node: node,
          isPinned:
              normalizedPath != null &&
              _presentedPinnedPaths.contains(normalizedPath),
          isHidden: _removingItemIds.contains(id),
          initiallyExpanded:
              node is FolderNode &&
              normalizedPath != null &&
              _expandedCardPaths.contains(normalizedPath),
          onFolderExpansionChanged: _handleCardExpansionChanged,
          renderChildrenInline: false,
          index: index,
          isSelectionMode: item.depth == 0 && widget.isSelectionMode,
          isSelected:
              widget.selectedPaths.isNotEmpty &&
              widget.selectedPaths.contains(selectionKeyForLibraryNode(node)),
          onLongPress: item.depth == 0
              ? () => widget.onLongPress(node)
              : null,
          onToggleSelect: item.depth == 0
              ? () => widget.onToggleSelect(node)
              : null,
          displayMode: isGridMode
              ? WorkLibraryDisplayMode.grid
              : WorkLibraryDisplayMode.list,
          gridContentWidth: gridContentWidth,
        ),
      );
      if (item.depth > 0) {
        treeItem = Padding(
          padding: EdgeInsets.only(left: math.min(item.depth * 8.0, 64.0)),
          child: treeItem,
        );
      }
      if (item.depth == 0 && librarySupportsPrepared) {
        final target = node is FolderNode
            ? AudioDetailTarget.libraryRootFolder(node.path)
            : AudioDetailTarget.singleAudioFile(node.path);
        treeItem = PreparedLibraryCardScope.forTarget(
          target: target,
          facade: libraryFacade,
          child: treeItem,
        );
      }
      if (item.depth > 0) {
        Animation<double> opacity = const AlwaysStoppedAnimation(1);
        if (!MediaQuery.disableAnimationsOf(context)) {
          for (final entry in _folderLoadAnimations.entries) {
            if (PathMatcher.isWithinOrEqual(node.path, entry.key)) {
              opacity = entry.value.opacity;
              break;
            }
          }
        }
        treeItem = FadeTransition(opacity: opacity, child: treeItem);
      }
      // The sliver changes when expanding/removing rows. Keep every mounted
      // row on a consistent lifecycle-released GlobalKey so settling after a
      // fast scroll never swaps key types and rebuilds row state.
      final itemKey = _itemKeys.putIfAbsent(id, GlobalKey.new);
      _itemKeyIndices[itemKey] = index;
      final rowContent = BrowseAnchor(
        id: id,
        child: item.depth == 0
            ? treeItem
            : AnimatedTreeReveal(
                key: ValueKey<String>('library-tree-reveal:${node.path}'),
                visible: item.revealed,
                animateInitial: item.animateInitialReveal,
                child: treeItem,
              ),
      );
      return AnimatedReorderItem(
        key: itemKey,
        id: id,
        child: _RowGlobalKeyLease(
          onDispose: () => _releaseItemKey(id, itemKey),
          child: rowContent,
        ),
      );
    }

    final list = LayoutBuilder(
      builder: (context, constraints) {
        if (isGridMode) {
          final columnCount = responsiveLibraryGridColumnCount(
            math.max(
              0.0,
              constraints.maxWidth -
                  LibraryLikeCardMetrics.listHorizontalPadding * 2,
            ),
          );
          final gridCardWidth = responsiveLibraryGridCardWidth(
            constraints.maxWidth,
            columnCount: columnCount,
          );
          final coverLogicalWidth = math.max(
            1.0,
            gridCardWidth - LibraryLikeCardMetrics.coverDistance * 2,
          );
          _layoutColumns = columnCount;
          BrowsePageScroll.setAnchorIds(
            context,
            _visibleItemIds,
            topPadding: widget.topPadding,
            masonryGridKey: _masonryGridKey,
          );
          final library = libraryFacade;
          final preparedThumbnails = library.hasPreparedWorkIndex;
          _coverUi!.updateBrowsePrefetch(
            owner: this,
            context: context,
            scrollController: widget.scrollController,
            source: visibleItems,
            preparedThumbnails: preparedThumbnails,
            itemCount: visibleItems.length,
            columnCount: columnCount,
            topPadding: widget.topPadding,
            masonryGridKey: _masonryGridKey,
            cacheWidth: coverThumbnailCacheWidth(
              logicalWidth: coverLogicalWidth,
              devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
              resolution: coverResolution,
            ),
            coverAt: (index) => _browsePrefetchCoverAt(
              library: library,
              visibleItems: visibleItems,
              preparedThumbnails: preparedThumbnails,
              index: index,
            ),
            isActive: () =>
                mounted && _tickerModeEnabled && _route?.isCurrent != false,
          );
          return WorkCardThemeScope.provide(
            context,
            child: AnimatedReorder(
              order: itemIds,
              child: CustomScrollView(
              key: const PageStorageKey<String>('library_grid'),
              controller: widget.scrollController,
              clipBehavior: Clip.none,
              cacheExtent: widget.cacheExtent,
              physics: widget.physics,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    LibraryLikeCardMetrics.listHorizontalPadding,
                    widget.topPadding,
                    LibraryLikeCardMetrics.listHorizontalPadding,
                    widget.bottomPadding,
                  ),
                  sliver: SliverMasonryGrid.builder(
                    key: _masonryGridKey,
                    crossAxisCount: columnCount,
                    layoutKey: _rowLayout,
                    estimatedItemExtent: LibraryLikeCardMetrics
                        .estimatedGridTileExtent(coverLogicalWidth),
                    addAutomaticKeepAlives: false,
                    addRepaintBoundaries: false,
                    itemCount: visibleItems.length,
                    findChildIndexCallback: (key) => _itemKeyIndices[key],
                    itemBuilder: (context, index) => buildTopLevelLibraryItem(
                      context,
                      index,
                      gridContentWidth: coverLogicalWidth,
                    ),
                  ),
                ),
              ],
            ),
            ),
          );
        }
        final canUseMultiColumnList =
            _uniformRoots &&
            _expandedCardPaths.isEmpty &&
            _cardExpansionMotions.isEmpty;
        final innerListWidth = math.max(
          0.0,
          constraints.maxWidth -
              LibraryLikeCardMetrics.listHorizontalPadding * 2,
        );
        final columnCount = canUseMultiColumnList
            ? responsiveLibraryCardColumnCount(innerListWidth)
            : 1;
        _layoutColumns = columnCount;
        BrowsePageScroll.setAnchorIds(
          context,
          _visibleItemIds,
          columnCount: uniformRootRows ? columnCount : null,
          rowExtent: useFixedExtent
              ? LibraryLikeCardMetrics.rootTileHeight
              : null,
          topPadding: widget.topPadding,
        );
        final rowCount = (visibleItems.length / columnCount).ceil();
        final rowLayout = _rowLayout;
        final rowOffsets = useKnownRowExtents
            ? _rowOffsets.read(rowLayout, columnCount)
            : null;
        if (useKnownRowExtents && rowOffsets == null) {
          unawaited(
            _rowOffsets.prepare(
              rows: rowLayout,
              length: visibleItems.length,
              columns: columnCount,
              itemExtent: (index) =>
                  libraryTileExtent(visibleItems[index].node),
              onReady: () {
                if (mounted &&
                    rowLayout == _rowLayout &&
                    columnCount == _layoutColumns) {
                  setState(() {});
                }
              },
            ),
          );
        }
        if (useFixedExtent || rowOffsets != null) {
          final library = libraryFacade;
          final preparedThumbnails = library.hasPreparedWorkIndex;
          _coverUi!.updateBrowsePrefetch(
            owner: this,
            context: context,
            scrollController: widget.scrollController,
            source: visibleItems,
            preparedThumbnails: preparedThumbnails,
            itemCount: visibleItems.length,
            columnCount: columnCount,
            topPadding: widget.topPadding,
            rowExtent: LibraryLikeCardMetrics.rootTileHeight,
            rowOffsets: rowOffsets,
            cacheWidth: coverThumbnailCacheWidth(
              logicalWidth:
                  LibraryLikeCardMetrics.coverHeight *
                  LibraryLikeCardMetrics.coverAspectRatio,
              devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
              resolution: coverResolution,
            ),
            coverAt: (index) => _browsePrefetchCoverAt(
              library: library,
              visibleItems: visibleItems,
              preparedThumbnails: preparedThumbnails,
              index: index,
            ),
            isActive: () =>
                mounted && _tickerModeEnabled && _route?.isCurrent != false,
          );
        } else {
          _coverUi!.cancelBrowsePrefetch(this);
        }
        final listTagLineMaxWidth = LibraryLikeCardMetrics.listTagLineMaxWidth(
          constraints.maxWidth,
          columnCount: columnCount,
        );
        return WorkCardThemeScope.provide(
          context,
          listTagLineMaxWidth: listTagLineMaxWidth,
          child: AnimatedReorder(
            order: itemIds,
            child: ScrollToTopListView.builder(
              key: const PageStorageKey<String>('library_list'),
              controller: widget.scrollController,
              clipBehavior: Clip.none,
              padding: EdgeInsets.fromLTRB(
                LibraryLikeCardMetrics.listHorizontalPadding,
                widget.topPadding,
                LibraryLikeCardMetrics.listHorizontalPadding,
                widget.bottomPadding,
              ),
              cacheExtent: widget.cacheExtent,
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              itemExtent: useFixedExtent
                  ? LibraryLikeCardMetrics.rootTileHeight
                  : null,
              rowOffsets: rowOffsets,
              itemExtentBuilder: rowOffsets == null
                  ? null
                  : (rowIndex, _) =>
                        rowOffsets[rowIndex + 1] - rowOffsets[rowIndex],
              physics: widget.physics,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: rowCount,
              findChildIndexCallback: columnCount == 1
                  ? (key) => _itemKeyIndices[key]
                  : null,
              itemBuilder: (context, rowIndex) {
                if (columnCount == 1) {
                  return buildTopLevelLibraryItem(context, rowIndex);
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var column = 0; column < columnCount; column++) ...[
                      if (column > 0)
                        const SizedBox(width: kResponsiveLibraryCardSpacing),
                      Expanded(
                        child:
                            rowIndex * columnCount + column <
                                visibleItems.length
                            ? buildTopLevelLibraryItem(
                                context,
                                rowIndex * columnCount + column,
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        );
      },
    );
    final scopedList = LibraryCardRenderScope(
      i18n: widget.i18n,
      language: language,
      workNameDisplay: workNameDisplay,
      coverResolution: coverResolution,
      devicePixelRatio: devicePixelRatio,
      child: list,
    );
    final content = Stack(
      fit: StackFit.expand,
      children: [
        scopedList,
        ?errorBanner,
        for (final folderPath in _folderTreeErrorPaths)
          if (_expandedCardPaths.contains(folderPath))
            AppOperationFeedback(
              key: ValueKey<String>('library_folder_error:$folderPath'),
              message: widget.i18n.tr('operation_failed_retry'),
              onAction: () => unawaited(_loadExpandedFolderTree(folderPath)),
              actionLabel: widget.i18n.tr('retry'),
            ),
      ],
    );
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        return content;
      },
    );
  }
}

class _RowGlobalKeyLease extends StatefulWidget {
  const _RowGlobalKeyLease({required this.onDispose, required this.child});

  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_RowGlobalKeyLease> createState() => _RowGlobalKeyLeaseState();
}

class _RowGlobalKeyLeaseState extends State<_RowGlobalKeyLease> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
