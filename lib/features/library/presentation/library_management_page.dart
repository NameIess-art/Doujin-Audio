import '../../../core/widgets/unified_popup_menu.dart';
import 'dart:math' as math;

import '../../../app/presentation/item_actions.dart';
import 'library_tab_edit.dart';

import 'package:flutter/foundation.dart';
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
import 'work_detail_actions.dart';
import '../../../core/widgets/header_search_field.dart';

class LibraryManagementPage extends ConsumerStatefulWidget {
  const LibraryManagementPage({super.key});

  @override
  ConsumerState<LibraryManagementPage> createState() =>
      _LibraryManagementPageState();
}

class _LibraryManagementPageState extends ConsumerState<LibraryManagementPage> {
  String _query = "";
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
    final query = _query.toLowerCase();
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
        query: _query,
        child: PageHeaderInset(
          topInset: headerTopInset,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final gutter = (constraints.maxWidth - maxWidth) / 2;
              final leftPadding = math.max(mediaPadding.left + 16.0, gutter);
              final rightPadding = math.max(mediaPadding.right + 16.0, gutter);
              return Stack(
                children: [
                  AppPageContentTransition(
                    child: visibleLibraries.isEmpty
                        ? SingleChildScrollView(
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
                                      AppSecondaryButton(
                                        key: const ValueKey<String>(
                                          'library_management_clear_search',
                                        ),
                                        expanded: false,
                                        onPressed: () =>
                                            _searchController.clear(),
                                        label: i18n.tr('clear_search'),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ).withWindowsSmoothScroll()
                        : ListView.builder(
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
                                  if (defaultTargetPlatform ==
                                      TargetPlatform.windows)
                                    ItemAction.folder: () =>
                                        openLocalContainingFolder(
                                          context,
                                          ref,
                                          libraryPath,
                                        ),
                                  ItemAction.removeLibrary: removeLibrary,
                                }),
                                child: FileTreeRow(
                                  surfaceKey: ValueKey(
                                    'library-management-surface:$libraryPath',
                                  ),
                                  title: PathDisplay.folderName(libraryPath),
                                  subtitle: PathDisplay.displayPathFor(
                                    libraryPath,
                                  ),
                                  subtitleMaxLines: 2,
                                  minHeight: 64,
                                  verticalPadding: 2,
                                  isFolder: true,
                                  leading: Icon(
                                    AppDesignTokens.folderIcon,
                                    size: AppDesignTokens.fileEntryIconSize,
                                    color: AppDesignTokens.of(
                                      context,
                                    ).folderColor,
                                  ),
                                  onTap: openLibraryEditor,
                                  trailing: IconButton(
                                    tooltip: i18n.tr('remove_library'),
                                    onPressed: removeLibrary,
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      color: cs.error,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ).withWindowsSmoothScroll(),
                  ),
                  Positioned(
                    top: 0,
                    left: math.max(mediaPadding.left, gutter - 16),
                    right: math.max(mediaPadding.right, gutter - 16),
                    child: TopPageHeader(
                      iconWidget: const LibraryEditIcon(),
                      title: i18n.tr('edit_library'),
                      leading: const AppHeaderBackButton(),
                      additionalChild: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                        child: HeaderSearchField(
                          key: const ValueKey<String>(
                            'library-management-search',
                          ),
                          controller: _searchController,
                          hint: i18n.tr('search_library_placeholder'),
                          clearLabel: i18n.tr('clear'),
                          onChanged: (value) => setState(() {
                            _query = value;
                          }),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
