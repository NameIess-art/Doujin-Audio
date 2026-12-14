import 'dart:math' as math;

import '../../../app/presentation/item_actions.dart';
import 'library_tab_edit.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/media/path_display.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/library_edit_icon.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import 'library_removal_feedback.dart';
import '../../../core/widgets/unified_popup_menu.dart';

class LibraryManagementPage extends ConsumerStatefulWidget {
  const LibraryManagementPage({super.key});

  @override
  ConsumerState<LibraryManagementPage> createState() =>
      _LibraryManagementPageState();
}

class _LibraryManagementPageState extends ConsumerState<LibraryManagementPage> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final libraries = ref.watch(
      libraryListUiProvider.select((state) => state.watchedLibraries),
    );
    final removalState = ref.watch(undoableRemovalStateProvider);
    final query = _searchController.text.trim().toLowerCase();
    final visibleLibraries = libraries
        .where(
          (libraryPath) =>
              !removalState.isHidden(libraryRemovalKey(libraryPath)) &&
              PathDisplay.displayPathFor(
                libraryPath,
              ).toLowerCase().contains(query),
        )
        .toList(growable: false);
    final headerTopInset = AppPageHeaderMetrics.contentTopInset(
      context,
      additionalHeight: 6 + AppPageHeaderMetrics.buttonSize,
    );
    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final maxWidth = AppDesignTokens.of(context).readableContentMaxWidth;
    return Scaffold(
      backgroundColor: cs.surface,
      body: SearchHighlightScope(
        query: _searchController.text,
        child: PageHeaderInset(
          topInset: headerTopInset,
          child: Stack(
            children: [
              AppPageContentTransition(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final centeredPadding =
                        (constraints.maxWidth - maxWidth) / 2;
                    final leftPadding = math.max(
                      mediaPadding.left + 16.0,
                      centeredPadding,
                    );
                    final rightPadding = math.max(
                      mediaPadding.right + 16.0,
                      centeredPadding,
                    );
                    if (visibleLibraries.isEmpty) {
                      return SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          leftPadding,
                          headerTopInset,
                          rightPadding,
                          bottomInset + 24,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: math.max(
                              0.0,
                              constraints.maxHeight -
                                  headerTopInset -
                                  bottomInset -
                                  24,
                            ),
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AppEmptyState(
                                  icon: query.isEmpty
                                      ? Icons.folder_open_rounded
                                      : Icons.search_off_rounded,
                                  title: i18n.tr(
                                    query.isEmpty
                                        ? 'library_manage_empty'
                                        : 'no_search_results',
                                  ),
                                  message: query.isEmpty
                                      ? null
                                      : i18n.tr('search_no_match'),
                                ),
                                if (query.isNotEmpty) ...[
                                  const SizedBox(height: 16),
                                  AppPillButton(
                                    key: const ValueKey<String>(
                                      'library_management_clear_search',
                                    ),
                                    onPressed: () =>
                                        setState(_searchController.clear),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: cs.secondaryContainer,
                                      foregroundColor: cs.onSecondaryContainer,
                                    ),
                                    child: Text(i18n.tr('clear_search')),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ).withWindowsSmoothScroll();
                    }
                    return ListView.builder(
                      padding: EdgeInsets.fromLTRB(
                        leftPadding,
                        headerTopInset,
                        rightPadding,
                        bottomInset + 24,
                      ),
                      itemCount: visibleLibraries.length,
                      itemBuilder: (context, index) {
                        final libraryPath = visibleLibraries[index];
                        void openLibraryEditor() {
                          Navigator.of(context).push(
                            buildAppPageRoute<void>(
                              context: context,
                              child: LibraryEditPage(
                                libraryPath: libraryPath,
                              ),
                            ),
                          );
                        }

                        void removeLibrary() {
                          stageLibraryRemoval(
                            context,
                            ref,
                            targetPath: libraryPath,
                            target: LibraryRemovalTarget.library,
                          );
                        }

                        return UnifiedContextMenuRegion(
                          shape: const RoundedRectangleBorder(
                            borderRadius: FileTreeRow.borderRadius,
                          ),
                          buildEntries: () => resolveItemActions(i18n, {
                            ItemAction.edit: openLibraryEditor,
                            ItemAction.removeLibrary: removeLibrary,
                          }),
                          child: FileTreeRow(
                            surfaceKey: ValueKey(
                              'library-management-surface:$libraryPath',
                            ),
                            title: PathDisplay.folderName(libraryPath),
                            subtitle: PathDisplay.displayPathFor(libraryPath),
                            subtitleMaxLines: 2,
                            minHeight: 64,
                            verticalPadding: 2,
                            isFolder: true,
                            leading: Icon(
                              AppDesignTokens.folderIcon,
                              size: AppDesignTokens.fileEntryIconSize,
                              color: AppDesignTokens.of(context).folderColor,
                            ),
                            onTap: openLibraryEditor,
                            trailing: IconButton(
                              tooltip: i18n.tr('remove_library'),
                              onPressed: removeLibrary,
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                color: cs.error.withValues(alpha: 0.8),
                              ),
                            ),
                          ),
                        );
                      },
                    ).withWindowsSmoothScroll();
                  },
                ),
              ),
              Positioned(
                top: 0,
                left: mediaPadding.left,
                right: mediaPadding.right,
                child: TopPageHeader(
                  iconWidget: const LibraryEditIcon(),
                  title: i18n.tr('edit_library'),
                  leading: const AppHeaderBackButton(),
                  additionalChild: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: HeaderFloatingSurface(
                      key: const ValueKey('library-management-search'),
                      child: TextSelectionTheme(
                        data: TextSelectionThemeData(
                          cursorColor: cs.primary,
                          selectionColor: cs.primary.withValues(alpha: 0.24),
                          selectionHandleColor: cs.primary,
                        ),
                        child: TextField(
                          contextMenuBuilder: buildAppEditableTextMenu,
                          controller: _searchController,
                          cursorColor: cs.primary,
                          textInputAction: TextInputAction.search,
                          textAlignVertical: TextAlignVertical.center,
                          style: Theme.of(
                            context,
                          ).textTheme.bodyMedium?.copyWith(fontSize: 14),
                          decoration: InputDecoration(
                            filled: false,
                            fillColor: Colors.transparent,
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              color: cs.onSurfaceVariant,
                              size: 20,
                            ),
                            prefixIconConstraints:
                                const BoxConstraints.tightFor(
                                  width: 38,
                                  height: 38,
                                ),
                            suffixIcon: _searchController.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: i18n.tr('clear'),
                                    icon: const Icon(
                                      Icons.clear_rounded,
                                      size: 18,
                                    ),
                                    color: cs.onSurfaceVariant,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints.tightFor(
                                      width: 38,
                                      height: 38,
                                    ),
                                    onPressed: () =>
                                        setState(_searchController.clear),
                                  ),
                            suffixIconConstraints:
                                const BoxConstraints.tightFor(
                                  width: 38,
                                  height: 38,
                                ),
                            hintText: i18n.tr('search_library_placeholder'),
                            hintStyle: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  fontSize: 14,
                                ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.only(right: 10),
                            isDense: true,
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
