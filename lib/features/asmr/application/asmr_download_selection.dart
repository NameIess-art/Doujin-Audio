import 'dart:collection';

import 'package:flutter/foundation.dart' show compute;

import '../../../core/immutable_collections.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../library/application/dlsite_metadata_service.dart'
    show DlsiteRequestCancellation;
import '../../settings/application/settings_state.dart';
import '../domain/asmr_download.dart';
import '../domain/asmr_models.dart';
import 'asmr_download_internal_models.dart';
import 'asmr_download_planner.dart';

export '../domain/asmr_download.dart' show AsmrDownloadFileGroup;

typedef AsmrDownloadFileGroupStats = ({int selectedCount, int totalCount});

class AsmrDownloadSelectionModel {
  AsmrDownloadSelectionModel(List<AsmrTrackFile> roots)
    : rootNodes = immutableList(
        roots.map(AsmrDownloadSelectionNode.fromTrack),
      ) {
    for (final root in rootNodes) {
      _index(root);
    }
  }

  static Future<AsmrDownloadSelectionModel> prepareForWork(
    AsmrWork work,
    List<AsmrTrackFile> tree,
  ) async {
    // Keep small works cheap and bound the main-isolate traversal of large ones.
    var remaining = 128;
    bool needsWorker(List<AsmrTrackFile> nodes) {
      for (final node in nodes) {
        if (--remaining == 0 || needsWorker(node.children)) return true;
      }
      return false;
    }

    final input = (work: work, tree: tree);
    return needsWorker(tree)
        ? compute(_prepareForWork, input, debugLabel: 'asmr_download_selection')
        : _prepareForWork(input);
  }

  static AsmrDownloadSelectionModel _prepareForWork(
    ({AsmrWork work, List<AsmrTrackFile> tree}) input,
  ) {
    final work = input.work;
    final title = work.title.trim();
    final sourceId = work.sourceId.trim();
    return AsmrDownloadSelectionModel([
      AsmrTrackFile(
        hash: 'work_root_${work.workKey}',
        title: title.isNotEmpty
            ? title
            : (sourceId.isNotEmpty ? sourceId : work.workKey),
        type: 'folder',
        streamUrl: null,
        downloadUrl: null,
        lowQualityUrl: null,
        duration: Duration.zero,
        size: 0,
        children: const AsmrDownloadPlanner().prepareDownloadTree(input.tree),
        workId: work.id,
        workKey: work.workKey,
        workTitle: work.title,
        sourceId: work.sourceId,
        relativePath: '__work_root_${work.workKey}__',
      ),
    ]);
  }

  static bool isVirtualWorkRoot(AsmrDownloadSelectionNode node) =>
      node.track.relativePath.startsWith('__work_root_');

  final List<AsmrDownloadSelectionNode> rootNodes;
  final Map<String, AsmrDownloadSelectionNode> _nodesByPath =
      <String, AsmrDownloadSelectionNode>{};
  final _filesByGroup =
      <AsmrDownloadFileGroup, Set<AsmrDownloadSelectionNode>>{};
  ({int leafCount, int totalSizeBytes, bool hasUnknownSize})? _cachedSummary;

  int get totalLeafCount =>
      rootNodes.fold<int>(0, (sum, node) => sum + node.totalLeafCount);

  bool? get allSelectionState => _selectionState(rootNodes);

  bool? _selectionState(List<AsmrDownloadSelectionNode> nodes) {
    bool? selected;
    for (final node in nodes) {
      if (node.totalLeafCount == 0) continue;
      if (node.indeterminate) return null;
      selected ??= node.selected;
      if (selected != node.selected) return null;
    }
    return selected ?? false;
  }

  void applyDefaults(String groups) {
    toggleAll(groups == 'all');
    if (groups == 'all') return;
    final names = groups.split(',').toSet();
    for (final group in _filesByGroup.keys) {
      if (names.contains(group.name)) toggleGroup(group);
    }
  }

  void toggleAll(bool? nextValue) {
    if (rootNodes.isEmpty) return;
    final shouldSelect = nextValue ?? (allSelectionState != true);
    _cachedSummary = null;
    for (final root in rootNodes) {
      _setSubtree(root, shouldSelect);
    }
  }

  bool? stateForPath(String path) => _nodesByPath[path]?.checkboxValue;

  void togglePath(String path, bool? nextValue) {
    final node = _nodesByPath[path];
    if (node == null || node.totalLeafCount == 0) return;
    final shouldSelect = nextValue ?? !node.selected;
    _cachedSummary = null;
    _setSubtree(node, shouldSelect);
    _rebuildAncestorState(node.parent);
  }

  /// Returns null when the group has no files to select.
  bool? groupSelection(AsmrDownloadFileGroup group) =>
      _filesByGroup[group]?.every((node) => node.selected);

  /// Returns null when the group has no files to select.
  AsmrDownloadFileGroupStats? groupStats(AsmrDownloadFileGroup group) {
    final files = _filesByGroup[group];
    if (files == null || files.isEmpty) return null;
    var selectedCount = 0;
    for (final node in files) {
      if (node.selected) selectedCount++;
    }
    return (selectedCount: selectedCount, totalCount: files.length);
  }

  void toggleGroup(AsmrDownloadFileGroup group) {
    final files = _filesByGroup[group];
    if (files == null) return;
    final shouldSelect = files.any((node) => !node.selected);
    _cachedSummary = null;
    for (final root in rootNodes) {
      _setGroupSelection(root, files, shouldSelect);
    }
  }

  List<AsmrTrackFile> selectedDownloadRoots() {
    final result = <AsmrTrackFile>[];
    for (final node in rootNodes) {
      _collectSelectedRoots(node, result);
    }
    return List<AsmrTrackFile>.unmodifiable(result);
  }

  ({int leafCount, int totalSizeBytes, bool hasUnknownSize}) selectedSummary() {
    final cached = _cachedSummary;
    if (cached != null) return cached;
    var leafCount = 0;
    var totalSizeBytes = 0;
    var hasUnknownSize = false;
    void visit(AsmrDownloadSelectionNode node) {
      if (node.selected) {
        leafCount += node.totalLeafCount;
        totalSizeBytes += node.totalSizeBytes;
        if (node.hasUnknownSize) hasUnknownSize = true;
        return;
      }
      if (!node.indeterminate) return;
      for (final child in node.children) {
        visit(child);
      }
    }

    for (final node in rootNodes) {
      visit(node);
    }
    return _cachedSummary = (
      leafCount: leafCount,
      totalSizeBytes: totalSizeBytes,
      hasUnknownSize: hasUnknownSize,
    );
  }

  int selectedLeafCount() => selectedSummary().leafCount;

  int selectedTotalSizeBytes() => selectedSummary().totalSizeBytes;

  bool selectedHasUnknownSize() => selectedSummary().hasUnknownSize;

  void _index(AsmrDownloadSelectionNode node) {
    _nodesByPath[node.track.relativePath] = node;
    if (!node.track.isFolder) {
      if (node.track.isImage) {
        (_filesByGroup[AsmrDownloadFileGroup.image] ??= {}).add(node);
      } else if (node.track.isSubtitle) {
        (_filesByGroup[AsmrDownloadFileGroup.subtitle] ??= {}).add(node);
      } else {
        final group = switch (node.track.resolvedExtension) {
          '.mp3' => AsmrDownloadFileGroup.mp3,
          '.wav' => AsmrDownloadFileGroup.wav,
          '.flac' => AsmrDownloadFileGroup.flac,
          '.m4a' => AsmrDownloadFileGroup.m4a,
          '.txt' => AsmrDownloadFileGroup.txt,
          '.pdf' => AsmrDownloadFileGroup.pdf,
          _ => null,
        };
        if (group != null) (_filesByGroup[group] ??= {}).add(node);
      }
    }
    for (final child in node.children) {
      _index(child);
    }
  }

  void _setSubtree(AsmrDownloadSelectionNode node, bool selected) {
    if (node.totalLeafCount == 0) return;
    node.selected = selected;
    node.indeterminate = false;
    for (final child in node.children) {
      _setSubtree(child, selected);
    }
  }

  void _rebuildAncestorState(AsmrDownloadSelectionNode? node) {
    while (node != null) {
      _rebuildNodeState(node);
      node = node.parent;
    }
  }

  bool _setGroupSelection(
    AsmrDownloadSelectionNode node,
    Set<AsmrDownloadSelectionNode> files,
    bool selected,
  ) {
    if (node.totalLeafCount == 0) return false;
    if (node.children.isEmpty) {
      if (!files.contains(node) || node.selected == selected) return false;
      node.selected = selected;
      return true;
    }
    var changed = false;
    for (final child in node.children) {
      if (_setGroupSelection(child, files, selected)) changed = true;
    }
    // Update each affected folder once, after all its children have been updated.
    if (changed) _rebuildNodeState(node);
    return changed;
  }

  void _rebuildNodeState(AsmrDownloadSelectionNode node) {
    final state = _selectionState(node.children);
    node.selected = state == true;
    node.indeterminate = state == null;
  }

  void _collectSelectedRoots(
    AsmrDownloadSelectionNode node,
    List<AsmrTrackFile> result,
  ) {
    if (node.selected) {
      result.add(node.track);
      return;
    }
    if (!node.indeterminate) {
      return;
    }
    for (final child in node.children) {
      _collectSelectedRoots(child, result);
    }
  }

}

class AsmrDownloadSelectionNode {
  AsmrDownloadSelectionNode._({
    required this.track,
    required List<AsmrDownloadSelectionNode> children,
    this.parent,
  }) : _children = children {
    this.children = UnmodifiableListView<AsmrDownloadSelectionNode>(_children);
  }

  factory AsmrDownloadSelectionNode.fromTrack(
    AsmrTrackFile track, {
    AsmrDownloadSelectionNode? parent,
  }) {
    final node = AsmrDownloadSelectionNode._(
      track: track,
      parent: parent,
      children: <AsmrDownloadSelectionNode>[],
    );
    var leafCount = track.isFolder ? 0 : 1;
    var sizeBytes = track.isFolder ? 0 : track.size;
    var unknownSize = !track.isFolder && track.size <= 0;
    for (final child in track.children) {
      final selection = AsmrDownloadSelectionNode.fromTrack(
        child,
        parent: node,
      );
      node._children.add(selection);
      if (track.isFolder) {
        leafCount += selection.totalLeafCount;
        sizeBytes += selection.totalSizeBytes;
        unknownSize = unknownSize || selection.hasUnknownSize;
      }
    }
    node.totalLeafCount = leafCount;
    node.totalSizeBytes = sizeBytes;
    node.hasUnknownSize = unknownSize;
    return node;
  }

  final AsmrTrackFile track;
  final List<AsmrDownloadSelectionNode> _children;
  late final List<AsmrDownloadSelectionNode> children;
  late final int totalLeafCount;
  late final int totalSizeBytes;
  late final bool hasUnknownSize;
  AsmrDownloadSelectionNode? parent;
  bool selected = false;
  bool indeterminate = false;

  bool? get checkboxValue => indeterminate ? null : selected;
}

Future<int> enqueueDefaultAsmrDownloads(
  List<AsmrWork> works, {
  required SettingsState settings,
  required String destination,
  required Future<List<AsmrTrackFile>> Function(AsmrWork) loadTree,
  required bool Function() isClosed,
  required bool Function(String workId) isUnavailable,
  required bool Function(String workId) hasTask,
  required Future<void> Function({
    required AsmrWork work,
    required List<AsmrTrackFile> selectedRoots,
    required String destinationRoot,
    required AsmrDownloadConflictPolicy conflictPolicy,
    required bool saveMetadata,
    required bool saveCover,
    required int automaticFileRetryCount,
    required List<AsmrDownloadFolderNameField> folderNameFields,
  })
  startDownload,
}) async {
  var added = 0;
  for (final work in works) {
    if (isClosed()) break;
    final id = work.workKey;
    if (isUnavailable(id)) continue;
    try {
      final selection = await AsmrDownloadSelectionModel.prepareForWork(
        work,
        await loadTree(work),
      );
      selection.applyDefaults(settings.asmrDownloadGroups);
      final roots = selection.selectedDownloadRoots();
      if (roots.isEmpty || isUnavailable(id)) continue;
      await startDownload(
        work: work,
        selectedRoots: roots,
        destinationRoot: destination,
        conflictPolicy: settings.asmrDownloadConflictPolicy,
        saveMetadata: settings.asmrDownloadSaveMetadata,
        saveCover: settings.asmrDownloadSaveCover,
        automaticFileRetryCount: settings.asmrDownloadRetryCount,
        folderNameFields: settings.asmrDownloadFolderNameFields,
      );
      if (hasTask(id)) added++;
    } catch (error, stack) {
      AppLogService.warning(
        'asmr_batch_enqueue_failed',
        error: error,
        stackTrace: stack,
      );
    }
  }
  return added;
}

Future<DlsiteMetadata?> lookupAsmrTaskMetadata({
  required String workId,
  required String rjCode,
  required Future<DlsiteMetadata?> Function(String rjCode)? lookup,
  required Future<T> Function<T>(
    String workId,
    Future<T> Function() action, {
    void Function()? onCancel,
  })
  waitForExternal,
}) async {
  if (lookup == null || rjCode.isEmpty) return null;
  final dlsiteCancellation = DlsiteRequestCancellation();
  try {
    return await waitForExternal(
      workId,
      () => DlsiteRequestCancellation.runScoped(
        dlsiteCancellation,
        () => lookup(rjCode),
      ),
      onCancel: dlsiteCancellation.cancel,
    );
  } on DownloadCancelled {
    rethrow;
  } catch (error, stackTrace) {
    AppLogService.warning(
      'asmr_download_metadata_lookup_failed rj=$rjCode',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  } finally {
    dlsiteCancellation.cancel();
  }
}
