import 'package:flutter/material.dart';

import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/playlist_icon.dart';
import '../../core/widgets/swipe_reveal_card.dart';
import '../../core/widgets/top_page_header.dart';
import '../../core/widgets/unified_popup_menu.dart';
import '../localization/app_language_provider.dart';

enum _MenuGroup { primary, personal, manage, removal }

enum ItemAction {
  details('asmr_download_details_title', Icons.info_outline_rounded),
  openFolder('open', Icons.folder_rounded),
  openFile('open', Icons.open_in_new_rounded),
  retry('retry', Icons.refresh_rounded),
  resume('resume', Icons.play_arrow_rounded),
  reviewMetadata('dlsite_review_title', Icons.rate_review_rounded),
  restoreMetadata('batch_metadata_action_restore', Icons.undo_rounded),
  excludeMetadata('batch_metadata_action_exclude', Icons.block_rounded),
  editSegment('segment_edit', Icons.edit_rounded, contextOnly: true),
  loop('segment_menu_loop', Icons.repeat_rounded),
  stopLoop('segment_stop_loop', Icons.repeat_one_rounded),
  insertBelow('subtitle_add_below', Icons.add_rounded),
  insertAbove('subtitle_add_above', Icons.playlist_add_rounded),
  play('play', Icons.play_arrow_rounded),
  pause('pause', Icons.pause_rounded),
  playlist(
    'collection_add_playlist',
    Icons.playlist_add_rounded,
    keyName: 'add',
  ),
  queue('append_playback_queue', Icons.playlist_add_rounded),
  collect('collection_choose', Icons.star_border_rounded),
  collected('collection_choose', Icons.star_rounded, keyName: 'collect'),
  pin('pin_to_top', Icons.push_pin_rounded),
  unpin('unpin_from_top', Icons.push_pin_rounded, keyName: 'pin'),
  review('work_review_action', Icons.rate_review_rounded, single: true),
  download('download', Icons.download_rounded),
  downloadLocal('download_to_local', Icons.download_rounded, single: true),
  folder('open_containing_folder', Icons.folder_open_rounded, single: true),
  copyName('copy_name', Icons.content_copy_rounded, single: true),
  renameFile(
    'rename',
    Icons.drive_file_rename_outline_rounded,
    contextOnly: true,
  ),
  cover(
    'audio_detail_set_cover',
    Icons.photo_size_select_actual_rounded,
    single: true,
  ),
  link('collection_link', Icons.link_rounded, single: true),
  lookup('collection_find', Icons.search_rounded, single: true),
  editInfo('audio_detail_edit_info', Icons.edit_rounded, contextOnly: true),
  metadata(
    'batch_metadata',
    Icons.cloud_download_rounded,
    keyName: 'metadata_action',
  ),
  edit('edit', Icons.edit_rounded, single: true),
  rename('rename', Icons.edit_rounded, single: true),
  select('select_multiple', Icons.checklist_rounded, contextOnly: true),
  remove('remove', Icons.delete_outline_rounded, destructive: true),
  removeLibrary(
    'remove_library',
    Icons.delete_outline_rounded,
    destructive: true,
  ),
  removeDownload(
    'asmr_download_remove_task',
    Icons.delete_outline_rounded,
    destructive: true,
  ),
  deleteCue(
    'subtitle_delete_cue',
    Icons.delete_outline_rounded,
    destructive: true,
  ),
  deleteGroup(
    'collection_delete',
    Icons.delete_outline_rounded,
    destructive: true,
  ),
  removeMember(
    'collection_remove',
    Icons.remove_circle_outline_rounded,
    destructive: true,
  );

  const ItemAction(
    this.label,
    this.icon, {
    this.keyName,
    this.single = false,
    this.contextOnly = false,
    this.destructive = false,
  });
  final String label;
  final IconData icon;
  final String? keyName;
  final bool single, contextOnly, destructive;

  _MenuGroup get _group => switch (this) {
    details ||
    openFolder ||
    openFile ||
    retry ||
    resume ||
    reviewMetadata ||
    restoreMetadata ||
    excludeMetadata ||
    editSegment ||
    loop ||
    stopLoop ||
    insertBelow ||
    insertAbove ||
    play ||
    pause ||
    playlist ||
    queue => _MenuGroup.primary,
    collect || collected || pin || unpin || review => _MenuGroup.personal,
    download ||
    downloadLocal ||
    folder ||
    copyName ||
    renameFile ||
    cover ||
    link ||
    lookup ||
    editInfo ||
    metadata ||
    edit ||
    rename ||
    select => _MenuGroup.manage,
    remove ||
    removeLibrary ||
    removeDownload ||
    deleteCue ||
    deleteGroup ||
    removeMember => _MenuGroup.removal,
  };

  int selectionPriority(int selectedCount, {required bool isWindows}) {
    if (!isWindows) {
      return switch (this) {
        play || pause => 0,
        playlist => 1,
        download || downloadLocal => 2,
        queue => 3,
        collect || collected => 4,
        pin || unpin => 5,
        _ => destructive ? 20 : 6,
      };
    }
    return switch (this) {
      play || pause => selectedCount == 1 ? 0 : 15,
      queue => selectedCount > 1 ? 0 : 15,
      remove ||
      removeLibrary ||
      removeDownload ||
      deleteCue ||
      deleteGroup ||
      removeMember => 1,
      collected || link || edit || rename => 2,
      lookup => 3,
      pin || unpin => 4,
      playlist => 5,
      collect => 7,
      download || downloadLocal => 8,
      resume => 9,
      metadata => 10,
      review => 11,
      openFolder || openFile || folder => 12,
      details || copyName || cover => 13,
      retry ||
      reviewMetadata ||
      restoreMetadata ||
      excludeMetadata ||
      editSegment ||
      loop ||
      stopLoop ||
      insertBelow ||
      insertAbove ||
      renameFile ||
      editInfo ||
      select => 14,
    };
  }

  bool supports({required bool selecting, required int count}) {
    if (count < 1 || (contextOnly && selecting)) return false;
    return count == 1 || (!contextOnly && !single);
  }
}

typedef ItemCommands = Map<ItemAction, VoidCallback?>;

typedef ItemCommand = ResolvedItemAction<VoidCallback>;

class ResolvedItemAction<T> extends UnifiedMenuEntry<T> {
  ResolvedItemAction(this.action, String label, T callback)
    : super.action(
        label: label,
        group: action._group,
        value: callback,
        icon: action.icon,
        destructive: action.destructive,
        iconWidget: switch (action) {
          ItemAction.playlist => const PlaylistIcon.add(),
          ItemAction.unpin => const PushPinOffIcon(),
          _ => null,
        },
      );
  final ItemAction action;
}

List<ItemCommand> resolveItemActions(
  AppLanguageProvider language,
  ItemCommands commands, {
  int count = 1,
  bool selecting = false,
  String? removeLabel,
}) => resolveItemValues<VoidCallback>(
  language,
  commands,
  count: count,
  selecting: selecting,
  removeLabel: removeLabel,
);

List<ResolvedItemAction<T>> resolveItemValues<T>(
  AppLanguageProvider language,
  Map<ItemAction, T?> commands, {
  int count = 1,
  bool selecting = false,
  String? removeLabel,
}) => [
  for (final action in ItemAction.values)
    if (action.supports(selecting: selecting, count: count))
      if (commands[action] case final callback?)
        ResolvedItemAction<T>(
          action,
          action == ItemAction.remove && removeLabel != null
              ? removeLabel
              : language.tr(action.label),
          callback,
        ),
];

class ItemActionBar extends StatelessWidget {
  const ItemActionBar({
    super.key,
    required this.actions,
    required this.prefix,
    required this.selectedCount,
  });
  final List<ItemCommand> actions;
  final String prefix;
  final int selectedCount;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (width < HeaderActionPill.minCompactButtonWidth) {
          return const SizedBox.shrink();
        }
        final isWindows = Theme.of(context).platform == TargetPlatform.windows;
        final capacity = constraints.hasBoundedWidth
            ? (width / HeaderActionPill.buttonConstraints.maxWidth)
                  .floor()
                  .clamp(1, actions.length)
            : actions.length;
        var visible = actions;
        var overflow = const <ItemCommand>[];
        if (capacity < actions.length) {
          final visibleSlots = capacity - 1;
          if (visibleSlots <= 0) {
            visible = const <ItemCommand>[];
            overflow = actions;
          } else {
            // Rank by priority, then restore the original menu order for display.
            final ranked = actions.indexed.toList()
              ..sort((a, b) {
                final priority = a.$2.action
                    .selectionPriority(selectedCount, isWindows: isWindows)
                    .compareTo(
                      b.$2.action.selectionPriority(
                        selectedCount,
                        isWindows: isWindows,
                      ),
                    );
                return priority != 0 ? priority : a.$1.compareTo(b.$1);
              });
            final kept = ranked
                .take(visibleSlots)
                .map((entry) => entry.$2)
                .toSet();
            visible = actions.where(kept.contains).toList(growable: false);
            overflow = actions
                .where((action) => !kept.contains(action))
                .toList(growable: false);
          }
        }
        final dividers = <int>{
          for (var i = 1; i < visible.length; i++)
            if (visible[i - 1].group != visible[i].group) i,
          if (visible.isNotEmpty && overflow.isNotEmpty) visible.length,
        };
        return HeaderActionPill(
          shrinkSpacingToFit: true,
          expandToFill: true,
          dividerBefore: dividers,
          children: [
            for (final item in visible)
              IconButton(
                key: ValueKey('${prefix}batch_${_key(item.action)}_button'),
                onPressed: item.value,
                tooltip: item.label,
                icon: item.iconWidget ?? Icon(item.icon),
                style: item.destructive
                    ? appCompactIconButtonStyle(
                        size: HeaderActionPill.buttonConstraints.maxWidth,
                        foregroundColor: Theme.of(context).colorScheme.error,
                      )
                    : null,
                iconSize: 20,
                padding: EdgeInsets.zero,
                constraints: HeaderActionPill.buttonConstraints,
              ),
            if (overflow.isNotEmpty)
              UnifiedPopupMenuButton<VoidCallback>(
                key: ValueKey('${prefix}batch_more_button'),
                icon: Icons.more_horiz_rounded,
                tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
                triggerBuilder: (context, onPressed) =>
                    HeaderActionPill.buildAdaptiveTrigger(
                      context,
                      icon: const Icon(Icons.more_horiz_rounded),
                      label: MaterialLocalizations.of(
                        context,
                      ).moreButtonTooltip,
                      onPressed: onPressed,
                    ),
                iconSize: 20,
                padding: EdgeInsets.zero,
                constraints: HeaderActionPill.buttonConstraints,
                entries: overflow,
                onSelected: (action) => action(),
              ),
          ],
        );
      },
    );
  }

  String _key(ItemAction action) {
    if (prefix.isEmpty && action == ItemAction.queue) return 'append_queue';
    if (prefix.startsWith('asmr') &&
        (action == ItemAction.collect || action == ItemAction.collected)) {
      return 'favorite';
    }
    return action.keyName ?? action.name;
  }
}
