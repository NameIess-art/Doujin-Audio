import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/app_presentation_providers.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../core/media/audio_detail.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/media/time_text_formatters.dart';
import '../../../../core/widgets/app_bottom_sheet.dart';
import '../../../../core/widgets/file_tree_expansion_motion.dart';
import '../../../../core/widgets/file_tree_row.dart';
import '../../../../core/widgets/playing_sound_wave_indicator.dart';
import '../../../../core/widgets/scroll_activity_gate.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../library/domain/library_node.dart';
import '../../../settings/presentation/settings_providers.dart';
import '../../application/playback_session_snapshot.dart';
import '../../application/session_switcher_tree.dart';

class SessionTrackSelection {
  const SessionTrackSelection({required this.track, required this.queueIndex});
  final MusicTrack track;
  final int queueIndex;
}

class SessionTrackSwitcherSheet extends ConsumerStatefulWidget {
  const SessionTrackSwitcherSheet({
    super.key,
    required this.session,
    required this.trackCount,
    required this.tree,
    required this.onSelected,
  });
  final PlaybackSessionSnapshot session;
  final int trackCount;
  final SessionSwitcherTree tree;
  final ValueChanged<SessionTrackSelection> onSelected;

  static Widget placeholder({String? messageKey}) =>
      _QueueSheetPlaceholder(messageKey: messageKey);

  @override
  ConsumerState<SessionTrackSwitcherSheet> createState() =>
      _SessionTrackSwitcherSheetState();
}

class _SessionTrackSwitcherSheetState
    extends ConsumerState<SessionTrackSwitcherSheet>
    with TickerProviderStateMixin {
  static const double _estimatedRowHeight = 52.0;

  late final ScrollController _scrollController =
      WindowsSmoothScrollController();
  late final Set<String> _expandedFolders = Set.of(widget.tree.expanded);
  late List<SessionSwitcherRow> _rows = widget.tree.rows;
  late Map<String, int> _rowIndices = widget.tree.indices;
  static const _minMotionRowHeight = 44.0;
  late final FileTreeExpansionMotion<String, SessionSwitcherRow> _motion;

  @override
  void initState() {
    super.initState();
    _motion = FileTreeExpansionMotion(this, () {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToSelectedTrack();
    });
  }

  void _scrollToSelectedTrack() {
    if (!mounted || !_scrollController.hasClients) return;
    final selectedIndex = _rows.indexWhere((row) => row.node.selected);
    if (selectedIndex <= 0) return;
    final position = _scrollController.position;
    final viewportExtent = position.viewportDimension;
    final targetOffset =
        (selectedIndex * _estimatedRowHeight - viewportExtent * 0.35)
            .clamp(0.0, position.maxScrollExtent);
    if (targetOffset > 0) {
      _scrollController.jumpTo(targetOffset);
    }
  }

  Iterable<SessionSwitcherRow> _projectNode(
    SessionSwitcherNode node,
    int depth,
  ) sync* {
    yield (node: node, depth: depth, key: node.key);
    if (_expandedFolders.contains(node.key)) {
      for (final child in node.children) {
        yield* _projectNode(child, depth + 1);
      }
    }
  }

  void _toggleFolder(String key) {
    setState(() {
      final index = _rowIndices[key];
      if (index == null) return;
      // A prepared tree can be reused on the next open. Only the current
      // sheet's projection changes when its folders are toggled.
      if (identical(_rows, widget.tree.rows)) {
        _rows = List.of(_rows);
        _rowIndices = Map.of(_rowIndices);
      }
      final expanding = !_expandedFolders.remove(key);
      if (expanding) _expandedFolders.add(key);
      final row = _rows[index];
      final outgoing = replaceFileTreeDescendants(
        _rows,
        _rowIndices,
        parent: index,
        keyOf: (row) => row.key,
        depthOf: (row) => row.depth,
        children: [
          if (expanding)
            for (final child in row.node.children)
              ..._projectNode(child, row.depth + 1),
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
    _scrollController.dispose();
    _motion.dispose();
    super.dispose();
  }

  Widget _buildRow(SessionSwitcherRow row, int index) {
    return _motion.wrap(
      index,
      KeyedSubtree(
        key: ValueKey<String>('queue_switcher_row_${row.key}'),
        child: _QueueTreeNodeTile(
          node: row.node,
          depth: row.depth,
          expanded: _expandedFolders.contains(row.key),
          isPlaying: widget.session.playbackRequested,
          onToggleExpansion: () => _toggleFolder(row.key),
          onTrackTap: (selected) => widget.onSelected(
            SessionTrackSelection(
              track: selected.track!,
              queueIndex: selected.queueIndex,
            ),
          ),
        ),
      ),
      key: ValueKey<String>(row.key),
    );
  }

  Widget _buildContent(BuildContext context) {
    final rows = _motion.project(
      context,
      _rows,
      parentIndex: (rows, key) {
        if (identical(rows, _rows)) return _rowIndices[key];
        final index = rows.indexWhere((row) => row.key == key);
        return index < 0 ? null : index;
      },
      depth: (row) => row.depth,
      minRowHeight: _minMotionRowHeight,
    );
    final indices = identical(rows, _rows)
        ? _rowIndices
        : {for (var i = 0; i < rows.length; i++) rows[i].key: i};
    return ScrollActivityGate(
      child: ListView.builder(
        controller: _scrollController,
        padding: AppBottomSheet.contentPadding.copyWith(top: 0),
        itemCount: rows.length,
        findChildIndexCallback: (key) =>
            indices[(key as ValueKey<String>).value],
        itemBuilder: (context, index) => _buildRow(rows[index], index),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _QueueSheetLayout(
    count: widget.trackCount,
    child: _buildContent(context),
  );
}

class _QueueSheetPlaceholder extends ConsumerWidget {
  const _QueueSheetPlaceholder({required this.messageKey});

  final String? messageKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final messageKey = this.messageKey;
    return _QueueSheetLayout(
      child: Center(
        child: messageKey == null
            ? CircularProgressIndicator(semanticsLabel: i18n.tr('loading'))
            : Text(i18n.tr(messageKey)),
      ),
    );
  }
}

class _QueueSheetLayout extends ConsumerWidget {
  const _QueueSheetLayout({this.count, required this.child});

  final int? count;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height * 0.75;
        return SizedBox(
          width: double.infinity,
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: const ValueKey<String>('queue_switcher_header'),
                padding: AppBottomSheet.contentPadding.copyWith(bottom: 6),
                child: _QueueSheetHeader(count: count),
              ),
              Expanded(child: child),
            ],
          ),
        );
      },
    );
  }
}

class _QueueSheetHeader extends StatelessWidget {
  const _QueueSheetHeader({required this.count});

  final int? count;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    return AppBottomSheetHeader(
      icon: Icons.queue_music_rounded,
      title: i18n.tr('switch_audio'),
      trailing: count == null
          ? null
          : Text(
              count.toString(),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w800,
              ),
            ),
    );
  }
}

class _QueueTreeNodeTile extends ConsumerWidget {
  const _QueueTreeNodeTile({
    required this.node,
    required this.depth,
    required this.expanded,
    required this.isPlaying,
    required this.onToggleExpansion,
    required this.onTrackTap,
  });

  final SessionSwitcherNode node;
  final int depth;
  final bool expanded;
  final bool isPlaying;
  final VoidCallback onToggleExpansion;
  final ValueChanged<SessionSwitcherNode> onTrackTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!node.isFolder) {
      return _QueueTrackLeaf(
        track: node.track!,
        depth: depth,
        selected: node.selected,
        isPlaying: isPlaying,
        onTap: node.selected ? null : () => onTrackTap(node),
      );
    }
    final track = node.workTrack;
    var title = node.title;
    if (track != null) {
      final display = ref.watch(workNameDisplayProvider);
      final paths = ref.read(audioPathCoordinatorProvider);
      if (track.isRemoteMedia) {
        title = paths.workTitleForTrack(track, display: display);
      } else if (display == WorkNameDisplay.workTitle) {
        final workRoot = node.workRoot;
        final target = workRoot == null
            ? paths.library.audioDetailTargetForTrack(track)
            : AudioDetailTarget.libraryRootFolder(workRoot);
        final workTitle = ref.watch(
          libraryDetailForTargetProvider(
            target,
          ).select((detail) => detail.value?.workTitle),
        );
        title = display.resolve(workTitle: workTitle, folderName: title);
      }
    }
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      expanded: expanded,
      child: FileTreeRow(
        title: title,
        titleMaxLines: 2,
        depth: depth,
        isFolder: true,
        titleColor: cs.onSurface.withValues(alpha: 0.9),
        onTap: onToggleExpansion,
        leading: Icon(
          expanded
              ? AppDesignTokens.openFolderIcon
              : AppDesignTokens.folderIcon,
          size: AppDesignTokens.fileEntryIconSize,
          color: AppDesignTokens.of(context).folderColor,
        ),
        trailing: FileTreeExpansionArrow(expanded: expanded),
      ),
    );
  }
}

class _QueueTrackLeaf extends StatelessWidget {
  const _QueueTrackLeaf({
    required this.track,
    required this.depth,
    required this.selected,
    this.isPlaying = false,
    required this.onTap,
  });

  final MusicTrack track;
  final int depth;
  final bool selected;
  final bool isPlaying;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accentColor = cs.primary;
    return FileTreeRow(
      surfaceKey: ValueKey<String>('queue_switcher_track_${track.path}'),
      title: track.displayName,
      titleMaxLines: 2,
      depth: depth,
      emphasized: selected,
      backgroundColor: selected
          ? cs.primaryContainer.withValues(alpha: 0.24)
          : null,
      onTap: onTap,
      leading: track.isVideo
          ? Icon(
              Icons.videocam_outlined,
              size: AppDesignTokens.fileEntryIconSize,
              color: accentColor,
            )
          : selected && isPlaying
          ? SizedBox(
              width: AppDesignTokens.fileEntryIconSize,
              height: AppDesignTokens.fileEntryIconSize,
              child: Center(
                child: PlayingSoundWaveIndicator(color: accentColor),
              ),
            )
          : Icon(
              selected
                  ? Icons.volume_up_rounded
                  : AppDesignTokens.audioFileIcon,
              size: AppDesignTokens.fileEntryIconSize,
              color: accentColor,
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              track.duration <= Duration.zero
                  ? '--:--'
                  : formatDurationCompact(track.duration),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            selected ? Icons.check_circle_rounded : Icons.chevron_right_rounded,
            size: 20,
            color: selected
                ? cs.primary
                : cs.onSurfaceVariant.withValues(alpha: 0.55),
          ),
        ],
      ),
    );
  }
}
