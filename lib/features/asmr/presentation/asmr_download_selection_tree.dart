import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/file_tree_expansion_motion.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../library/presentation/work_image_entry_thumbnail.dart';
import '../application/asmr_download_selection.dart';
import 'asmr_download_format.dart';

class AsmrDownloadSelectionList extends StatefulWidget {
  const AsmrDownloadSelectionList({
    super.key,
    required this.selection,
    this.enabled = true,
    required this.onSelectionChanged,
    this.padding = EdgeInsets.zero,
    this.availableWidth,
    this.header,
    this.headerSpacing = 12,
  });

  final AsmrDownloadSelectionModel selection;
  final bool enabled;
  final VoidCallback onSelectionChanged;
  final EdgeInsetsGeometry padding;
  final double? availableWidth;
  final Widget? header;
  final double headerSpacing;

  @override
  State<AsmrDownloadSelectionList> createState() =>
      _AsmrDownloadSelectionListState();
}

typedef _DownloadSelectionRow = ({
  AsmrDownloadSelectionNode node,
  int depth,
  bool emptyFolder,
});

class _AsmrDownloadSelectionListState extends State<AsmrDownloadSelectionList>
    with TickerProviderStateMixin {
  final Set<String> _expandedPaths = <String>{};
  Key _listKey = const ValueKey<String>('asmr_download_selection_list');
  List<_DownloadSelectionRow> _rows = [];
  Map<Key, int> _rowIndices = {};
  static const _minMotionRowHeight = 28.0;
  late final FileTreeExpansionMotion<String, _DownloadSelectionRow> _motion;

  @override
  void initState() {
    super.initState();
    _motion = FileTreeExpansionMotion(this, () {
      if (mounted) setState(() {});
    });
    _resetExpansion();
  }

  @override
  void didUpdateWidget(covariant AsmrDownloadSelectionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.selection, widget.selection)) _resetExpansion();
  }

  bool get _hasVirtualWorkRoot =>
      widget.selection.rootNodes.length == 1 &&
      AsmrDownloadSelectionModel.isVirtualWorkRoot(
        widget.selection.rootNodes.single,
      );

  List<AsmrDownloadSelectionNode> get _displayRoots => _hasVirtualWorkRoot
      ? widget.selection.rootNodes.single.children
      : widget.selection.rootNodes;

  void _resetExpansion() {
    _motion.finish();
    _listKey = ValueKey<int>(identityHashCode(widget.selection));
    _expandedPaths.clear();
    if (!_hasVirtualWorkRoot) {
      _expandedPaths.addAll(
        widget.selection.rootNodes.map((node) => node.track.relativePath),
      );
    }
    _projectRows();
  }

  void _handleNodeSelectionChanged() {
    widget.onSelectionChanged();
  }

  Key _rowKey(_DownloadSelectionRow row) {
    final path = row.node.track.relativePath;
    return row.emptyFolder ? ValueKey((path, 'empty')) : ValueKey(path);
  }

  Map<Key, int> _indicesFor(List<_DownloadSelectionRow> rows) => {
    for (var index = 0; index < rows.length; index++)
      _rowKey(rows[index]): index,
  };

  int _rowDepth(_DownloadSelectionRow row) =>
      row.depth + (row.emptyFolder ? 1 : 0);

  List<_DownloadSelectionRow> _expandedChildren(
    AsmrDownloadSelectionNode node,
    int depth,
  ) => [
    for (final child in node.children) ..._projectNode(child, depth + 1),
    if (node.track.isFolder && node.children.isEmpty)
      (node: node, depth: depth, emptyFolder: true),
  ];

  Iterable<_DownloadSelectionRow> _projectNode(
    AsmrDownloadSelectionNode node,
    int depth,
  ) sync* {
    yield (node: node, depth: depth, emptyFolder: false);
    if (_expandedPaths.contains(node.track.relativePath)) {
      yield* _expandedChildren(node, depth);
    }
  }

  void _projectRows() {
    _rows = [
      for (final root in _displayRoots) ..._projectNode(root, 0),
    ];
    _rowIndices = _indicesFor(_rows);
  }

  void _toggleExpansion(String path) {
    setState(() {
      final index = _rowIndices[ValueKey(path)];
      if (index == null) return;
      final opening = !_expandedPaths.remove(path);
      if (opening) _expandedPaths.add(path);
      final row = _rows[index];
      final outgoing = replaceFileTreeDescendants<_DownloadSelectionRow, Key>(
        _rows,
        _rowIndices,
        parent: index,
        keyOf: _rowKey,
        depthOf: _rowDepth,
        children: opening
            ? _expandedChildren(row.node, row.depth)
            : const <_DownloadSelectionRow>[],
        outgoingRowLimit: opening
            ? 0
            : FileTreeExpansionMotion.outgoingRowLimit(
                context,
                _minMotionRowHeight,
              ),
      );
      if (!MediaQuery.disableAnimationsOf(context)) {
        _motion.start(path, outgoing: outgoing);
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

  @override
  Widget build(BuildContext context) {
    final rows = _motion.project(
      context,
      _rows,
      parentIndex: (rows, path) {
        if (identical(rows, _rows)) return _rowIndices[ValueKey(path)];
        final index = rows.indexWhere(
          (row) => !row.emptyFolder && row.node.track.relativePath == path,
        );
        return index < 0 ? null : index;
      },
      // The empty notice is visually aligned with the folder title.
      depth: _rowDepth,
      minRowHeight: _minMotionRowHeight,
    );
    final indices = identical(rows, _rows) ? _rowIndices : _indicesFor(rows);
    final hasImageThumbnails = rows.any(
      (candidate) =>
          !candidate.emptyFolder &&
          candidate.node.track.remoteImageUrl != null,
    );
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final emptyFolderLeadingWidth =
        (isAndroid ? 48.0 : 36.0) +
        (isWindows ? 4.0 : 0.0) +
        (hasImageThumbnails
            ? WorkImageEntryThumbnail.size
            : AppDesignTokens.fileEntryIconSize);
    Widget buildRow(BuildContext context, int index) {
      final row = rows[index];
      final path = row.node.track.relativePath;
      final tile = row.emptyFolder
          ? Consumer(
              builder: (context, ref, _) {
                ref.watch(appLanguageStateProvider);
                final i18n = ref.read(appLanguageProviderInstanceProvider);
                return FileTreeRow(
                  title: i18n.tr('asmr_download_empty_folder'),
                  depth: row.depth,
                  availableWidth: widget.availableWidth,
                  horizontalPadding: 4,
                  minHeight: 28,
                  leading: SizedBox(width: emptyFolderLeadingWidth),
                  titleColor: Theme.of(context).colorScheme.onSurfaceVariant,
                );
              },
            )
          : AsmrDownloadNodeTile(
              key: ValueKey<String>('asmr_download_node_$path'),
              node: row.node,
              depth: row.depth,
              availableWidth: widget.availableWidth,
              leadingSlotWidth: hasImageThumbnails
                  ? WorkImageEntryThumbnail.size
                  : null,
              selection: widget.selection,
              enabled: widget.enabled,
              expanded: _expandedPaths.contains(path),
              onToggleExpansion: () => _toggleExpansion(path),
              onSelectionChanged: _handleNodeSelectionChanged,
            );
      return _motion.wrap(index, tile, key: _rowKey(row));
    }

    if (widget.header != null) {
      return CustomScrollView(
        key: _listKey,
        slivers: [
          SliverPadding(
            padding: widget.padding,
            sliver: SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: widget.headerSpacing),
                    child: widget.header,
                  ),
                ),
                SliverList.builder(
                  itemCount: rows.length,
                  findChildIndexCallback: (key) => indices[key],
                  itemBuilder: buildRow,
                ),
              ],
            ),
          ),
        ],
      ).withWindowsSmoothScroll();
    }
    return ListView.builder(
      key: _listKey,
      padding: widget.padding,
      itemCount: rows.length,
      findChildIndexCallback: (key) => indices[key],
      itemBuilder: buildRow,
    ).withWindowsSmoothScroll();
  }
}

class AsmrDownloadNodeTile extends ConsumerWidget {
  const AsmrDownloadNodeTile({
    super.key,
    required this.node,
    required this.depth,
    this.availableWidth,
    this.leadingSlotWidth,
    required this.selection,
    this.enabled = true,
    required this.expanded,
    required this.onToggleExpansion,
    required this.onSelectionChanged,
  });

  final AsmrDownloadSelectionNode node;
  final int depth;
  final double? availableWidth;
  final double? leadingSlotWidth;
  final AsmrDownloadSelectionModel selection;
  final bool enabled;
  final bool expanded;
  final VoidCallback onToggleExpansion;
  final VoidCallback onSelectionChanged;

  void _toggleSelection(bool? next) {
    selection.togglePath(node.track.relativePath, next);
    onSelectionChanged();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final value = selection.stateForPath(node.track.relativePath);
    final isFolder = node.track.isFolder;
    final canSelect = enabled && node.totalLeafCount > 0;
    final isAndroid = Theme.of(context).platform == TargetPlatform.android;
    final row = FileTreeRow(
      title: node.track.title,
      titleMaxLines: 2,
      depth: depth,
      availableWidth: availableWidth,
      horizontalPadding: 4,
      verticalPadding: isAndroid ? 0 : 4,
      minHeight: isAndroid ? 48 : 44,
      trailingSpacing: 4,
      isFolder: isFolder,
      selectionControl: _CompactNodeCheckbox(
        value: isFolder ? value : value == true,
        tristate: isFolder,
        onChanged: canSelect ? _toggleSelection : null,
      ),
      leading: asmrDownloadFileLeading(
        context,
        node.track,
        expanded: expanded,
        slotWidth: leadingSlotWidth,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              formatAsmrSelectionSize(
                i18n,
                totalSizeBytes: node.totalSizeBytes,
                hasUnknownSize: node.hasUnknownSize,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (isFolder) ...[
            const SizedBox(width: 4),
            FileTreeExpansionArrow(expanded: expanded),
          ],
        ],
      ),
      onTap: !enabled
          ? null
          : isFolder
          ? onToggleExpansion
          : canSelect
          ? () => _toggleSelection(value != true)
          : null,
    );
    if (!isFolder) return row;
    return Semantics(expanded: expanded, child: row);
  }
}

class _CompactNodeCheckbox extends StatelessWidget {
  const _CompactNodeCheckbox({
    required this.value,
    required this.onChanged,
    this.tristate = false,
  });

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final bool tristate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isAndroid = theme.platform == TargetPlatform.android;
    final primaryColor = theme.colorScheme.primary;
    return SizedBox.square(
      dimension: isAndroid ? 48 : 36,
      child: Checkbox(
        tristate: tristate,
        value: value,
        onChanged: onChanged,
        activeColor: primaryColor,
        materialTapTargetSize: isAndroid
            ? MaterialTapTargetSize.padded
            : MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
