import 'package:flutter/material.dart';

import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/media/media_file_support.dart' show formatMediaFileSize;
import '../../../core/media/path_matcher.dart';
import '../../../core/media/time_text_formatters.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import 'work_detail_entries.dart';
import 'work_image_entry_thumbnail.dart';

class WorkDetailEntryTile extends StatefulWidget {
  const WorkDetailEntryTile({
    super.key,
    required this.item,
    required this.accentColor,
    required this.menuEntries,
    required this.moreLabel,
    required this.unknownSizeLabel,
    required this.onAction,
    this.isActiveTrack = false,
    this.enabled = true,
  });

  final WorkEntryItem item;
  final Color accentColor;
  final List<UnifiedMenuEntry<WorkEntryAction>> menuEntries;
  final String moreLabel;
  final String unknownSizeLabel;
  final ValueChanged<WorkEntryAction> onAction;
  final bool isActiveTrack;
  final bool enabled;

  @override
  State<WorkDetailEntryTile> createState() => _WorkDetailEntryTileState();
}

class _WorkDetailEntryTileState extends State<WorkDetailEntryTile> {
  RoundedRectangleBorder get _shape => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(
      AppDesignTokens.of(context).radiusSmall,
    ),
  );
  bool _isMenuOpen = false;
  ValueNotifier<bool>? _menuDismissal;
  final _highlightOpacity = ValueNotifier(0.0);

  MenuHighlightedItem get _highlightedItem => (
    context: context,
    shape: _shape,
    initialOpacity: 0,
    secondaryTap: false,
    onFade: (opacity) {
      if (mounted) _highlightOpacity.value = opacity;
    },
  );

  @override
  void dispose() {
    _menuDismissal?.value = true;
    _menuDismissal?.dispose();
    _highlightOpacity.dispose();
    super.dispose();
  }

  Future<void> _showMenu(BuildContext context) async {
    if (!mounted || _isMenuOpen) return;
    _isMenuOpen = true;
    try {
      final dismissal = _menuDismissal ??= ValueNotifier(false);
      final result = await _showAnchoredMenu(context, dismissal);
      if (context.mounted) result?.call();
    } finally {
      if (mounted) {
        _highlightOpacity.value = 0;
        _isMenuOpen = false;
      }
    }
  }

  Future<VoidCallback?> _showAnchoredMenu(
    BuildContext context,
    ValueNotifier<bool> dismissal,
  ) async {
    final anchor = context.findRenderObject() as RenderBox?;
    final overlay =
        MobileOverlayInset.menuOverlayOf(context) ?? Overlay.maybeOf(context);
    final box = overlay?.context.findRenderObject() as RenderBox?;
    if (anchor == null || !anchor.hasSize || box == null || !box.hasSize) {
      return null;
    }
    final rect = anchor.localToGlobal(Offset.zero, ancestor: box) & anchor.size;
    return showDockAwareMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(rect, Offset.zero & box.size),
      entries: availableMenuEntries(_buildMenuEntries()),
      contextMenu: true,
      dismissOn: dismissal,
      highlightedItem: _highlightedItem,
    );
  }

  List<UnifiedMenuEntry<VoidCallback>> _buildMenuEntries() => [
    for (final entry in widget.menuEntries)
      if (entry.divider)
        const UnifiedMenuEntry<VoidCallback>.divider()
      else if (entry.enabled && entry.value != null)
        UnifiedMenuEntry<VoidCallback>.action(
          group: entry.group,
          value: () => widget.onAction(entry.value!),
          icon: entry.icon,
          iconWidget: entry.iconWidget,
          label: entry.label,
          trailing: entry.trailing,
          trailingValue: entry.trailingValue == null
              ? null
              : () => widget.onAction(entry.trailingValue!),
          trailingTooltip: entry.trailingTooltip,
          selected: entry.selected,
          destructive: entry.destructive,
        ),
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final item = widget.item;
    final isFolder = item.type == WorkEntryType.folder;
    final isActiveTrack =
        item.type == WorkEntryType.audio && widget.isActiveTrack;
    final nameStyle = Theme.of(context).textTheme.bodyMedium!.copyWith(
      height: 1.2,
      fontWeight: isActiveTrack
          ? FontWeight.w700
          : (isFolder ? FontWeight.w600 : FontWeight.w500),
      color: isActiveTrack ? widget.accentColor : cs.onSurface,
    );
    final tokens = AppDesignTokens.of(context);
    final infoStyle = Theme.of(context).textTheme.labelSmall!.copyWith(
      height: 1.2,
      color: tokens.highContrast
          ? cs.onSurfaceVariant
          : cs.onSurfaceVariant.withValues(alpha: 0.78),
    );
    final fileSize = item.fileSizeBytes;
    final info = <String>[
      fileSize != null && fileSize > 0
          ? formatMediaFileSize(fileSize)
          : widget.unknownSizeLabel,
      if (item.type == WorkEntryType.audio &&
          item.duration != null &&
          item.duration! > Duration.zero)
        formatDurationWithUnits(item.duration!),
      if (item.extension.isNotEmpty) item.extension.substring(1),
    ].join(' · ');
    final icon = switch (item.type) {
      WorkEntryType.folder => AppDesignTokens.folderIcon,
      WorkEntryType.audio =>
        isActiveTrack
            ? Icons.graphic_eq_rounded
            : (item.track?.isVideo ?? item.isRemoteVideo)
            ? Icons.videocam_rounded
            : AppDesignTokens.audioFileIcon,
      WorkEntryType.text => AppDesignTokens.textFileIcon,
      WorkEntryType.subtitle => AppDesignTokens.subtitleFileIcon,
      WorkEntryType.image => AppDesignTokens.imageFileIcon,
    };
    final color = switch (item.type) {
      WorkEntryType.folder => tokens.folderColor,
      WorkEntryType.audio => widget.accentColor,
      WorkEntryType.text || WorkEntryType.subtitle => tokens.textFileColor,
      WorkEntryType.image => tokens.imageFileColor,
    };

    void onTap() {
      widget.onAction(
        item.type == WorkEntryType.audio
            ? WorkEntryAction.play
            : WorkEntryAction.open,
      );
    }

    final fallbackIcon = Icon(
      icon,
      color: color,
      size: AppDesignTokens.fileEntryIconSize,
    );
    final imagePath = item.type == WorkEntryType.image
        ? (item.thumbnailPath ?? item.imageItem?.path ?? item.fullPathOrUrl)
              .trim()
        : '';
    const minTileHeight = 44.0;
    const thumbnailInset = (minTileHeight - WorkImageEntryThumbnail.size) / 2;
    const thumbnailOutset =
        (WorkImageEntryThumbnail.size - AppDesignTokens.fileEntryIconSize) / 2;
    final leading = imagePath.isNotEmpty && !PathMatcher.isContentUri(imagePath)
        ? WorkImageEntryThumbnail(path: imagePath, fallbackIcon: fallbackIcon)
        : Padding(
            padding: const EdgeInsetsDirectional.only(start: thumbnailOutset),
            child: fallbackIcon,
          );

    final hasMenu = widget.menuEntries.any(
      (item) => item.enabled && item.value != null,
    );
    final tile = ValueListenableBuilder<double>(
      valueListenable: _highlightOpacity,
      builder: (context, opacity, title) => ListTile(
        dense: true,
        enableFeedback: false,
        minTileHeight: minTileHeight,
        minVerticalPadding: 4,
        titleAlignment: ListTileTitleAlignment.center,
        horizontalTitleGap: 0,
        // Match the image thumbnail's left inset to its top/bottom inset inside
        // the tile while keeping icons centered on the same vertical axis.
        minLeadingWidth: 36 + thumbnailOutset,
        contentPadding: EdgeInsetsDirectional.only(
          start: thumbnailInset,
          end: hasMenu ? 0 : AppSpacing.sm,
        ),
        shape: _shape,
        selected: isActiveTrack || opacity > 0,
        selectedTileColor: widget.accentColor.withValues(
          alpha: isActiveTrack && opacity < 0.625 ? 0.10 : 0.16 * opacity,
        ),
        selectedColor: widget.accentColor,
        leading: leading,
        title: title,
        trailing: !hasMenu
            ? null
            : Builder(
                builder: (buttonContext) => IconButton(
                  key: ValueKey<String>(
                    'work_entry_more_${item.relativePath}',
                  ),
                  style: appCompactIconButtonStyle(
                    shape: tokens.iconButtonShape,
                    foregroundColor: cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                  icon: const Icon(Icons.more_vert_rounded),
                  tooltip: widget.moreLabel,
                  onPressed: () => _showMenu(buttonContext),
                ),
              ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          WorkPageTranslationText(
            item.displayName,
            fileName: !isFolder,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          ),
          if (!isFolder) ...[
            const SizedBox(height: AppSpacing.micro),
            Text(
              info,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: infoStyle,
            ),
          ],
        ],
      ),
    );

    final entryTheme = AppEntryInkWell.entryTheme(context);
    final tileContent = Material(
      color: Colors.transparent,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: _shape,
      child: AppEntryInkWell(
        borderRadius: BorderRadius.circular(
          AppDesignTokens.of(context).radiusSmall,
        ),
        onTap: widget.enabled ? onTap : null,
        child: widget.enabled ? tile : Opacity(opacity: 0.55, child: tile),
      ),
    );
    return UnifiedContextMenuRegion(
      enabled: hasMenu,
      shape: _shape,
      skipTraversal: true,
      openOnAndroidLongPress: true,
      buildEntries: _buildMenuEntries,
      child: identical(Theme.of(context), entryTheme)
          ? tileContent
          : Theme(data: entryTheme, child: tileContent),
    );
  }
}
