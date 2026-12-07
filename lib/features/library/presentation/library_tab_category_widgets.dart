import 'work_detail_actions.dart';
import 'library_download_actions.dart';
import 'library_providers.dart';
import 'library_removal_feedback.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter/services.dart';

import '../../../core/widgets/app_buttons.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/search_query_utils.dart';
import '../../../core/persistence/app_preferences.dart';
import '../application/library_facade.dart';
import '../domain/audio_library_category.dart';
import '../domain/library_node.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/swipe_reveal_card.dart';
import '../../../app/theme/app_styles.dart';

import 'audio_detail_sheet.dart';
import 'work_detail_review_actions.dart';
import 'library_tab_tree_widgets.dart';
import 'library_card_artwork.dart';
import 'library_tab_ui_helpers.dart';
import '../../../core/widgets/unified_popup_menu.dart';

@visibleForTesting
class LibraryCategoryTermBox extends StatefulWidget {
  static const double capsuleRadius = 20.0;

  const LibraryCategoryTermBox({
    super.key,
    required this.categoryType,
    required this.collapseOnMount,
    required this.terms,
    required this.selectedTerms,
    required this.emptyText,
    required this.clearLabel,
    this.collapseLabel = '收起',
    this.expandLabel = '展开',
    required this.onToggle,
    required this.onClear,
    required this.searchHintText,
    required this.searchQuery,
    required this.onSearchQueryChanged,
  });

  final AudioLibraryCategoryType categoryType;
  final bool collapseOnMount;
  final List<String> terms;
  final Set<String> selectedTerms;
  final String emptyText;
  final String clearLabel;
  final String collapseLabel;
  final String expandLabel;
  final ValueChanged<String> onToggle;
  final VoidCallback onClear;
  final String searchHintText;
  final String searchQuery;
  final ValueChanged<String> onSearchQueryChanged;

  @override
  State<LibraryCategoryTermBox> createState() => _LibraryCategoryTermBoxState();
}

class _LibraryCategoryTermBoxState extends State<LibraryCategoryTermBox> {
  static const _searchDebounce = Duration(milliseconds: 180);
  static const _termBatchSize = 40;
  int _visibleTermCount = _termBatchSize;
  bool _expanded = false;
  bool _wasExpandedBeforeSearch = false;
  late final TextEditingController _searchController;
  late String _prefKey;
  late String _localSearchQuery;
  Timer? _searchDebounceTimer;

  @override
  void initState() {
    super.initState();
    _prefKey = 'library_category_terms_expanded_${widget.categoryType.name}';
    _expanded = widget.collapseOnMount
        ? false
        : AppPreferences.getBoolSync(_prefKey) ?? false;
    if (widget.collapseOnMount) {
      unawaited(AppPreferences.setBool(_prefKey, false));
    }
    _searchController = TextEditingController(text: widget.searchQuery);
    _localSearchQuery = widget.searchQuery;
  }

  void _onSearchQueryChangedLocally(String val) {
    final previous = _localSearchQuery;
    _localSearchQuery = val;
    if (previous.isEmpty && val.isNotEmpty) {
      _wasExpandedBeforeSearch = _expanded;
      if (!_expanded) {
        setState(() {
          _expanded = true;
          AppPreferences.setBool(_prefKey, _expanded);
        });
      }
    } else if (previous.isNotEmpty && val.isEmpty) {
      if (!_wasExpandedBeforeSearch && _expanded) {
        setState(() {
          _expanded = false;
          AppPreferences.setBool(_prefKey, _expanded);
        });
      }
    }
    _searchDebounceTimer?.cancel();
    if (val.isEmpty) {
      widget.onSearchQueryChanged(val);
    } else {
      _searchDebounceTimer = Timer(
        _searchDebounce,
        () => widget.onSearchQueryChanged(_localSearchQuery),
      );
    }
  }

  void _onClearSearchLocally() {
    _searchController.clear();
    _onSearchQueryChangedLocally('');
  }

  @override
  void didUpdateWidget(covariant LibraryCategoryTermBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    final categoryChanged = oldWidget.categoryType != widget.categoryType;
    if (categoryChanged) {
      _prefKey = 'library_category_terms_expanded_${widget.categoryType.name}';
    }
    if (categoryChanged ||
        (!oldWidget.collapseOnMount && widget.collapseOnMount)) {
      _expanded = false;
      _visibleTermCount = _termBatchSize;
      _wasExpandedBeforeSearch = false;
      unawaited(AppPreferences.setBool(_prefKey, false));
    }
    if (oldWidget.collapseOnMount && !widget.collapseOnMount) {
      // Hidden selectors retain their State, so cancel the old pending input.
      _searchDebounceTimer?.cancel();
      _searchController.text = widget.searchQuery;
      _localSearchQuery = widget.searchQuery;
    }
    if (oldWidget.searchQuery != widget.searchQuery &&
        _searchController.text != widget.searchQuery) {
      _searchController.text = widget.searchQuery;
      _localSearchQuery = widget.searchQuery;
    }
    if (categoryChanged || oldWidget.searchQuery != widget.searchQuery) {
      _visibleTermCount = _termBatchSize;
    }
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    setState(() {
      _expanded = !_expanded;
      if (!_expanded) _visibleTermCount = _termBatchSize;
      AppPreferences.setBool(_prefKey, _expanded);
      if (_localSearchQuery.isNotEmpty) {
        _wasExpandedBeforeSearch = _expanded;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final motionStandard = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kAppMotionStandard;
    // A Wrap is one outer list item, so only create the requested batch.
    // Keep selected terms available even when they are outside that batch.
    final visibleTerms = _expanded
        ? <String>[
            ...widget.terms.take(_visibleTermCount),
            if (widget.selectedTerms.isNotEmpty)
              ...widget.terms
                  .skip(_visibleTermCount)
                  .where(widget.selectedTerms.contains),
          ]
        : const <String>[];
    final remainingTerms = widget.terms.length - visibleTerms.length;
    final highlightTerms = extractSearchTerms(_localSearchQuery);
    return AnimatedContainer(
      duration: motionStandard,
      curve: Curves.easeOutCubic,
      margin: const EdgeInsets.only(
        left: AppSpacing.xs,
        right: AppSpacing.xs,
        bottom: 4,
      ),
      padding: EdgeInsets.fromLTRB(
        _expanded ? 10 : 12,
        5,
        _expanded ? 10 : 12,
        5,
      ),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(
          LibraryCategoryTermBox.capsuleRadius,
        ),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: widget.terms.isEmpty && _localSearchQuery.isEmpty
          ? Text(
              widget.emptyText,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            )
          : Builder(
              builder: (context) {
                final content = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 28,
                          child: TextField(
                            contextMenuBuilder: buildAppEditableTextMenu,
                            key: ValueKey<String>(
                              'library_category_term_search_field_'
                              '${widget.categoryType.name}',
                            ),
                            controller: _searchController,
                            onChanged: _onSearchQueryChangedLocally,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: cs.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                            decoration: InputDecoration(
                              hintText: widget.searchHintText,
                              hintStyle: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: cs.onSurfaceVariant.withValues(
                                      alpha: 0.6,
                                    ),
                                    fontWeight: FontWeight.w600,
                                  ),
                              contentPadding: const EdgeInsets.only(
                                left: 12,
                                bottom: 14,
                              ),
                              filled: true,
                              fillColor: cs.surface,
                              isDense: true,
                              suffixIcon: _localSearchQuery.isNotEmpty
                                  ? IconButton(
                                      onPressed: _onClearSearchLocally,
                                      padding: EdgeInsets.zero,
                                      visualDensity: VisualDensity.compact,
                                      style: appIconButtonStyle(
                                        IconButton.styleFrom(
                                          fixedSize: const Size.square(24),
                                          minimumSize: const Size.square(24),
                                          padding: EdgeInsets.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          foregroundColor: cs.onSurfaceVariant,
                                          iconSize: 14,
                                          shape: const CircleBorder(),
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.cancel_rounded,
                                        size: 14,
                                      ),
                                    )
                                  : null,
                              suffixIconConstraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(999),
                                borderSide: BorderSide(
                                  color: cs.outlineVariant,
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(999),
                                borderSide: BorderSide(color: cs.primary),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (widget.selectedTerms.isNotEmpty) ...[
                        SizedBox(
                          height: 28,
                          child: appNoPointerInkTheme(
                            context: context,
                            androidPressHighlight: true,
                            child: ActionChip(
                              mouseCursor: WidgetStateMouseCursor.clickable,
                              shape: const StadiumBorder(),
                              label: Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.close_rounded, size: 14),
                                    const SizedBox(width: 2),
                                    Text(widget.clearLabel),
                                  ],
                                ),
                              ),
                              onPressed: widget.onClear,
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              padding: EdgeInsets.zero,
                              labelPadding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              color: appChipColor(
                                colorScheme: cs,
                                platform: Theme.of(context).platform,
                                background: cs.surface,
                              ),
                              side: BorderSide(color: cs.outlineVariant),
                              labelStyle: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: cs.primary,
                                    fontWeight: FontWeight.w800,
                                  ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      SizedBox(
                        height: 28,
                        child: appNoPointerInkTheme(
                          context: context,
                          androidPressHighlight: true,
                          child: ActionChip(
                            mouseCursor: WidgetStateMouseCursor.clickable,
                            shape: const StadiumBorder(),
                            label: Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _expanded
                                        ? Icons.expand_less_rounded
                                        : Icons.expand_more_rounded,
                                    size: 16,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    _expanded
                                        ? widget.collapseLabel
                                        : widget.expandLabel,
                                  ),
                                ],
                              ),
                            ),
                            onPressed: _toggleExpanded,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                            labelPadding: const EdgeInsets.symmetric(
                              horizontal: 6,
                            ),
                            color: appChipColor(
                              colorScheme: cs,
                              platform: Theme.of(context).platform,
                              background: cs.surface,
                            ),
                            side: BorderSide(color: cs.outlineVariant),
                            labelStyle: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  color: cs.primary,
                                  fontWeight: FontWeight.w800,
                                ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_expanded) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: visibleTerms
                          .map<Widget>((term) {
                            final selected = widget.selectedTerms.contains(
                              term,
                            );
                            return ElementActionMenu(
                              value: term,
                              onCopy: () => _copyCategoryTerm(context, term),
                              shape: const StadiumBorder(),
                              child: SizedBox(
                                height: 28,
                                child: appNoPointerInkTheme(
                                  context: context,
                                  androidPressHighlight: true,
                                  child: FilterChip(
                                    mouseCursor: WidgetStateMouseCursor.clickable,
                                    shape: const StadiumBorder(),
                                    selected: selected,
                                    label: Padding(
                                      padding: const EdgeInsets.only(bottom: 2),
                                      child: _localSearchQuery.isNotEmpty
                                          ? SearchHighlightedText(
                                              text: term,
                                              terms: highlightTerms,
                                              style:
                                                  Theme.of(
                                                    context,
                                                  ).textTheme.labelSmall?.copyWith(
                                                    color: selected
                                                        ? cs.onSecondaryContainer
                                                        : cs.onSurfaceVariant,
                                                    fontWeight: selected
                                                        ? FontWeight.w800
                                                        : FontWeight.w600,
                                                  ) ??
                                                  const TextStyle(),
                                            )
                                          : Text(term),
                                    ),
                                    onSelected: (_) => widget.onToggle(term),
                                    showCheckmark: false,
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    padding: EdgeInsets.zero,
                                    labelPadding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    color: appChipColor(
                                      colorScheme: cs,
                                      platform: Theme.of(context).platform,
                                      background: cs.surface,
                                      selectedBackground: cs.secondaryContainer,
                                    ),
                                    side: BorderSide(
                                      color: selected
                                          ? cs.secondary.withValues(alpha: 0.45)
                                          : cs.outlineVariant,
                                    ),
                                    labelStyle: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: selected
                                              ? cs.onSecondaryContainer
                                              : cs.onSurfaceVariant,
                                          fontWeight: selected
                                              ? FontWeight.w800
                                              : FontWeight.w600,
                                        ),
                                  ),
                                ),
                              ),
                            );
                          })
                          .toList(growable: false),
                    ),
                    if (remainingTerms > 0)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: AppLabelledButton(
                          TextButton.icon,
                          key: ValueKey<String>(
                            'library_category_terms_more_${widget.categoryType.name}',
                          ),
                          onPressed: () => setState(() {
                            _visibleTermCount += _termBatchSize;
                          }),
                          icon: const Icon(Icons.expand_more_rounded, size: 18),
                          label: Text(widget.expandLabel),
                        ),
                      ),
                  ],
                ],
                );
                if (widget.terms.length > 48 ||
                    motionStandard == Duration.zero) {
                  return content;
                }
                return AnimatedSize(
                  duration: motionStandard,
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: content,
                );
              },
            ),
    );
  }

  void _copyCategoryTerm(BuildContext context, String term) {
    Clipboard.setData(ClipboardData(text: term));
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    showAppSnackBar(
      context,
      ProviderScope.containerOf(context, listen: false)
          .read(appLanguageProviderInstanceProvider)
          .tr('copied_to_clipboard', {'value': term}),
      icon: Icons.content_copy_rounded,
    );
  }
}

class AudioLibraryCategoryEntryCard extends ConsumerWidget {
  const AudioLibraryCategoryEntryCard({
    super.key,
    required this.entry,
    required this.folder,
    required this.secondaryIcon,
    required this.secondaryText,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onLongPress,
    this.onToggleSelect,
  });

  final AudioLibraryCategoryEntry entry;
  final FolderNode? folder;
  final IconData secondaryIcon;
  final String secondaryText;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback? onLongPress;
  final VoidCallback? onToggleSelect;

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    await stageLibraryRemoval(
      context,
      ref,
      targetPath: entry.path,
      target: entry.isFolder
          ? LibraryRemovalTarget.folder
          : LibraryRemovalTarget.track,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final isHidden = ref.watch(
      isUndoableRemovalHiddenProvider(libraryRemovalKey(entry.path)),
    );
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final library = ref.read(libraryFacadeProvider);
    final cs = Theme.of(context).colorScheme;
    final firstTrack = entry.firstTrack;
    final isPinned = ref.watch(
      settingsStateProvider.select(
        (s) =>
            s.value?.pinnedLibraryPaths.contains(
              PathMatcher.normalize(entry.path),
            ) ??
            false,
      ),
    );
    final isAlreadyPlaying = firstTrack == null
        ? false
        : ref.watch(isTrackActiveProvider(firstTrack.path));
    const cardShape = LibraryLikeCardMetrics.cardShape;
    const cardHeight = LibraryLikeCardMetrics.rootTileHeight;
    final folderNode = folder;
    if (entry.isFolder && folderNode != null) {
      return LibraryFolderNodeWidget(
        folder: folderNode,
        initiallyExpanded: false,
        searchQuery: '',
        isSelectionMode: isSelectionMode,
        isSelected: isSelected,
        onLongPress: onLongPress,
        onToggleSelect: onToggleSelect,
      );
    }

    final selection = LibraryBatchSelection.fromCategoryEntry(entry);
    final canPlay = !isSelectionMode && firstTrack != null;
    final actions = LibraryLikeCardActions(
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

    Widget buildEntryCard(bool useFeaturedCard) {
      return SwipeRevealCard(
        onSelectMultiple: onLongPress,
        selectMultipleLabel: i18n.tr('select_multiple'),
        onTertiaryAction: defaultTargetPlatform == TargetPlatform.windows
            ? () =>
                  unawaited(openLocalContainingFolder(context, ref, entry.path))
            : null,
        tertiaryActionLabel: i18n.tr('open_containing_folder'),
        tertiaryActionTooltip: i18n.tr('open_containing_folder'),
        tertiaryActionIcon: Icons.folder_open_rounded,
        shape: cardShape,
        swipeEnabled: false,
        enabled: !isSelectionMode,
        closedColor: cs.surface,
        actionLabel: i18n.tr(
          !entry.isFolder && library.isLibraryTrack(entry.path)
              ? 'exclude'
              : 'remove',
        ),
        removeTooltip: entry.isFolder
            ? i18n.tr('remove_audio_folder')
            : i18n.tr(
                library.isLibraryTrack(entry.path) ? 'exclude' : 'remove',
              ),
        secondaryActionLabel: i18n.tr('download'),
        secondaryActionIcon: Icons.download_rounded,
        onSecondaryAction: defaultTargetPlatform == TargetPlatform.windows
            ? () => unawaited(
                downloadAudioTargetFromAsmr(
                  context: context,
                  ref: ref,
                  target: entry.target,
                ),
              )
            : null,
        onLeadingAction: () => unawaited(
          saveSettingsWithFeedback(
            context,
            () => ref
                .read(settingsRepositoryProvider)
                .toggleLibraryPathPinned(entry.path),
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
            entry.target,
            fallbackTitle: entry.title,
            initialDetail: entry.detail,
          ),
        ),
        secondaryLeadingActionLabel: i18n.tr('work_review_action'),
        secondaryLeadingActionTooltip: i18n.tr('work_review_action'),
        secondaryLeadingActionIcon: Icons.rate_review_rounded,
        onRemove: () => _remove(context, ref),
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          shape: cardShape,
          color: isAlreadyPlaying && useFeaturedCard
              ? Color.alphaBlend(
                  cs.primaryContainer.withValues(alpha: 0.40),
                  cs.surface,
                )
              : Colors.transparent,
          elevation: 0,
          shadowColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          child: AppEntryInkWell(
            customBorder: cardShape,
            excludeMarkedRegions: true,
            canRequestFocus: isSelectionMode,
            onLongPress: onLongPress,
            onTap: isSelectionMode
                ? onToggleSelect
                : () {
                    if (entry.isFolder) {
                      unawaited(
                        showAudioDetailSheet(
                          context,
                          entry.target,
                          initialDetail: entry.detail,
                          initialCoverPath: library.resolvedCoverPathForFolder(
                            entry.path,
                          ),
                        ),
                      );
                    } else if (firstTrack != null) {
                      unawaited(
                        runLibraryCardAction(
                          context: context,
                          ref: ref,
                          selection: selection,
                          temporary: true,
                        ),
                      );
                    }
                  },
            child: _buildEntryContent(
              context,
              library,
              firstTrack,
              cardHeight,
              isPinned: isPinned,
              trailingActions: actions,
              useFeaturedCardOverride: useFeaturedCard,
            ),
          ),
        ),
      );
    }

    final Widget cardWidget;
    if (!entry.isFolder && firstTrack != null) {
      final resolvedCoverPath = library.resolvedCoverPathForTrack(firstTrack);
      final useFeaturedCard =
          firstTrack.isVideo ||
          hasDisplayableCoverArtwork(firstTrack, resolvedCoverPath);
      cardWidget = buildEntryCard(useFeaturedCard);
    } else {
      cardWidget = buildEntryCard(entry.isFolder);
    }

    return UndoableRemovalTransition(hidden: isHidden, child: cardWidget);
  }

  Widget _buildEntryContent(
    BuildContext context,
    LibraryFacade library,
    MusicTrack? firstTrack,
    double cardHeight, {
    required bool isPinned,
    required Widget trailingActions,
    bool? useFeaturedCardOverride,
  }) {
    if (entry.isFolder) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.xs),
        child: RootFolderCardContent(
          folderPath: entry.path,
          folderName: entry.title,
          folderDuration: folder?.totalDuration ?? Duration.zero,
          detail: entry.detail,
          trailingActions: trailingActions,
          isSelected: isSelected,
          isPinned: isPinned,
        ),
      );
    }

    Widget buildSingleFileContent(bool useFeaturedCard) {
      if (firstTrack != null && useFeaturedCard) {
        return ListTile(
          contentPadding: LibraryLikeCardMetrics.rootTilePadding,
          minTileHeight: cardHeight,
          title: SingleMediaFileCardContent(
            track: firstTrack,
            title: entry.title,
            detail: entry.detail,
            trailingActions: trailingActions,
            isSelected: isSelected,
            isPinned: isPinned,
          ),
        );
      }

      return Padding(
        padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
        child: SingleAudioFileCardContent(
          path: entry.path,
          isSelected: isSelected,
          isPinned: isPinned,
          title: entry.title,
          detail: entry.detail,
          trailingActions: trailingActions,
        ),
      );
    }

    if (firstTrack == null) return buildSingleFileContent(false);
    final resolvedCoverPath = library.resolvedCoverPathForTrack(firstTrack);
    final useFeaturedCard =
        useFeaturedCardOverride ??
        (firstTrack.isVideo ||
            hasDisplayableCoverArtwork(firstTrack, resolvedCoverPath));
    return buildSingleFileContent(useFeaturedCard);
  }
}
