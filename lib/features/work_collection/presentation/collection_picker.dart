import '../../../core/ui/visual_settings_providers.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_search_page.dart';
import '../../../core/widgets/search_highlight.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/sliver_masonry_grid.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../asmr/application/asmr_library_controller.dart';
import '../../asmr/domain/asmr_models.dart';
import '../../asmr/presentation/asmr_providers.dart';
import '../../library/presentation/library_card_artwork.dart';
import '../../library/presentation/library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/collection_playback.dart';
import '../domain/collection_work.dart';
import 'collection_tile.dart';

Future<List<CollectionWork>> pickCollectionWorks(
  BuildContext context,
  WidgetRef ref, {
  required bool local,
  bool single = false,
}) async {
  final chosen = await Navigator.of(context).push(
    buildAppPageRoute<List<CollectionWork>>(
      context: context,
      child: _CollectionPicker(local: local, single: single),
    ),
  );
  return chosen ?? const [];
}

class _CollectionPicker extends ConsumerStatefulWidget {
  const _CollectionPicker({required this.local, required this.single});
  final bool local, single;
  @override
  ConsumerState<_CollectionPicker> createState() => _CollectionPickerState();
}

class _CollectionPickerState extends ConsumerState<_CollectionPicker> {
  final _field = TextEditingController();
  final _focus = FocusNode();
  final _selected = <String, CollectionWork>{};
  final _scroll = WindowsSmoothScrollController();
  static const _category = AsmrCategoryType.collected;
  AsmrLibraryController? _online;
  List<CollectionWork> _allLocal = const [];
  List<String> _allLocalSearchKeys = const [];
  List<CollectionWork> _visible = const [];
  Timer? _searchDebounce;
  bool _busy = true, _failed = false, _more = false;
  int _request = 0;
  int _layoutGeneration = 0;
  String _query = '';
  @override
  void initState() {
    super.initState();
    if (!widget.local) {
      _online = ref.read(asmrLibraryControllerProvider);
      _online?.beginSearchSession();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _online?.endSearchSession();
    _scroll.dispose();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false, bool retry = false}) async {
    final request = ++_request;
    setState(() {
      _busy = true;
      _failed = false;
      if (!more && !retry) {
        _visible = const [];
        _layoutGeneration++;
        _more = false;
      }
    });
    try {
      if (widget.local) {
        final library = ref.read(libraryFacadeProvider);
        if (!library.hasPreparedWorkIndex) {
          await library.audioLibraryCategorySnapshot();
        }
        if (!mounted || request != _request) return;
        final removals = ref.read(undoableRemovalStateProvider);
        final hiddenLibraryPaths = {
          for (final key in removals.hiddenKeys)
            if (key.namespace == 'library') key.id,
        };
        _allLocal = localCollectionWorks(library)
            .where(
              (work) => !hiddenLibraryPaths.contains(work.target!.targetPath),
            )
            .toList(growable: false);
        _allLocalSearchKeys = [
          for (final work in _allLocal)
            '${work.title}\x00${work.code}\x00${work.target?.targetPath ?? ''}'
                .toLowerCase(),
        ];
        _filterLocal(_field.text);
      } else {
        final controller = _online;
        if (controller == null) throw StateError('Online catalog unavailable');
        if (more) {
          await controller.loadMoreCategory(
            _category,
            searchQuery: _query,
            searchSession: true,
          );
        } else if (retry) {
          await controller.refreshCategory(
            _category,
            searchQuery: _query,
            searchSession: true,
          );
        } else {
          await controller.ensureCategoryLoaded(
            _category,
            searchQuery: _query,
            searchSession: true,
          );
        }
        if (!mounted || request != _request) return;
        final state = controller.categoryViewState(
          _category,
          searchQuery: _query,
          searchSession: true,
        );
        final next = state.works
            .map(CollectionWork.online)
            .toList(growable: false);
        var preservesPrefix = more && next.length >= _visible.length;
        for (var i = 0; preservesPrefix && i < _visible.length; i++) {
          if (next[i].id != _visible[i].id) preservesPrefix = false;
        }
        if (!preservesPrefix) _layoutGeneration++;
        _visible = next;
        _more = state.hasMore;
        _failed = state.lastError != null || state.needsLoadMoreRetry;
      }
    } catch (error, stack) {
      AppLogService.warning(
        'collection_picker_load_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted && request == _request) _failed = true;
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  void _filterLocal(String value) {
    _query = value.trim();
    final needle = _query.toLowerCase();
    if (needle.isEmpty) {
      _visible = _allLocal;
    } else {
      final matched = <CollectionWork>[];
      for (var i = 0; i < _allLocal.length; i++) {
        if (_allLocalSearchKeys[i].contains(needle) ||
            _allLocal[i].matchesNameOrCode(needle)) {
          matched.add(_allLocal[i]);
        }
      }
      _visible = matched;
    }
    _layoutGeneration++;
  }

  void _search(String value, {bool debounce = false}) {
    _searchDebounce?.cancel();
    if (debounce && widget.local && value.trim().isNotEmpty) {
      _searchDebounce = Timer(const Duration(milliseconds: 140), () {
        if (!mounted) return;
        _search(value);
      });
      return;
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (widget.local) {
      setState(() => _filterLocal(value));
    } else {
      _query = value.trim();
      unawaited(_load());
    }
  }

  void _toggle(CollectionWork work) {
    if (widget.single) {
      Navigator.pop(context, [work]);
      return;
    }
    setState(() {
      if (_selected.remove(work.id) == null) _selected[work.id] = work;
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final language = ref.read(appLanguageProviderInstanceProvider);
    final displayMode = ref.watch(workLibraryDisplayModeProvider);
    final isGridMode = displayMode == WorkLibraryDisplayMode.grid;
    final inset = AppSearchPageScaffold.resultsBottomInset(context);
    final showConfirm = _selected.isNotEmpty;
    final content = _visible.isEmpty
        ? _busy
              ? LibrarySkeletonListView(
                  topInset: AppSearchPageScaffold.controlsTopInset(
                    context,
                    hasSecondRow: false,
                  ),
                  bottomInset: inset,
                  displayMode: displayMode,
                )
              : Padding(
                  padding: EdgeInsets.only(
                    top: AppSearchPageScaffold.controlsTopInset(
                      context,
                      hasSecondRow: false,
                    ),
                    bottom: inset,
                  ),
                  child: AppEmptyState(
                    icon: _failed
                        ? Icons.error_outline_rounded
                        : Icons.search_off_rounded,
                    title: language.tr(
                      _failed ? 'operation_failed_retry' : 'no_results_found',
                    ),
                    actionLabel: _failed ? language.tr('retry') : null,
                    actionIcon: Icons.refresh_rounded,
                    onAction: _failed ? () => _load(retry: true) : null,
                  ),
                )
        : LayoutBuilder(
            builder: (context, constraints) {
              final innerWidth = math.max(
                0.0,
                constraints.maxWidth -
                    LibraryLikeCardMetrics.listHorizontalPadding * 2,
              );
              final columns = isGridMode
                  ? responsiveLibraryGridColumnCount(innerWidth)
                  : responsiveLibraryCardColumnCount(innerWidth);
              final gridCardWidth = isGridMode
                  ? responsiveLibraryGridCardWidth(
                      constraints.maxWidth,
                      columnCount: columns,
                    )
                  : 0.0;
              final coverLogicalWidth = isGridMode
                  ? math.max(
                      1.0,
                      gridCardWidth - LibraryLikeCardMetrics.coverDistance * 2,
                    )
                  : null;
              final rowCount = isGridMode || columns <= 1
                  ? _visible.length
                  : (_visible.length / columns).ceil();
              Widget buildTile(CollectionWork work) {
                final selected = _selected.containsKey(work.id);
                return CollectionWorkTile(
                  key: ValueKey(work.id),
                  work: work,
                  gridWidth: coverLogicalWidth,
                  onTap: () => _toggle(work),
                  selected: selected,
                  selectionMode: true,
                  onLongPress: () => _toggle(work),
                );
              }

              final workNameDisplay = ref.watch(workNameDisplayProvider);
              final coverResolution = ref.watch(coverImageResolutionProvider);
              final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
              return LibraryCardRenderScope(
                language: language.language,
                workNameDisplay: workNameDisplay,
                coverResolution: coverResolution,
                devicePixelRatio: devicePixelRatio,
                i18n: language,
                child: WorkCardThemeScope.provide(
                  context,
                  listTagLineMaxWidth: isGridMode
                      ? null
                      : LibraryLikeCardMetrics.listTagLineMaxWidth(
                          constraints.maxWidth,
                          columnCount: columns,
                        ),
                  child: CustomScrollView(
                    controller: _scroll,
                    cacheExtent: 480,
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          LibraryLikeCardMetrics.listHorizontalPadding,
                          AppSearchPageScaffold.controlsTopInset(
                            context,
                            hasSecondRow: false,
                          ),
                          LibraryLikeCardMetrics.listHorizontalPadding,
                          _more || _failed || _busy
                              ? 0
                              : inset + (showConfirm ? 64 : 0),
                        ),
                        sliver: isGridMode
                            ? SliverMasonryGrid.builder(
                                crossAxisCount: columns,
                                layoutKey: _layoutGeneration,
                                estimatedItemExtent:
                                    LibraryLikeCardMetrics.estimatedGridTileExtent(
                                      coverLogicalWidth!,
                                    ),
                                addAutomaticKeepAlives: false,
                                itemCount: _visible.length,
                                itemBuilder: (context, index) =>
                                    buildTile(_visible[index]),
                              )
                            : SliverFixedExtentList.builder(
                                itemExtent:
                                    LibraryLikeCardMetrics.rootTileHeight,
                                addAutomaticKeepAlives: false,
                                addRepaintBoundaries: columns <= 1,
                                itemCount: rowCount,
                                itemBuilder: (context, rowIndex) {
                                  if (columns <= 1) {
                                    return buildTile(_visible[rowIndex]);
                                  }
                                  final start = rowIndex * columns;
                                  return Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      for (
                                        var col = 0;
                                        col < columns;
                                        col++
                                      ) ...[
                                        if (col > 0)
                                          const SizedBox(
                                            width:
                                                kResponsiveLibraryCardSpacing,
                                          ),
                                        Expanded(
                                          child: start + col < _visible.length
                                              ? RepaintBoundary(
                                                  child: buildTile(
                                                    _visible[start + col],
                                                  ),
                                                )
                                              : const SizedBox.shrink(),
                                        ),
                                      ],
                                    ],
                                  );
                                },
                              ),
                      ),
                      if (_more || _failed || _busy)
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            LibraryLikeCardMetrics.listHorizontalPadding,
                            AppSpacing.xs,
                            LibraryLikeCardMetrics.listHorizontalPadding,
                            inset + (showConfirm ? 64 : 0),
                          ),
                          sliver: SliverToBoxAdapter(
                            child: Center(
                              child: _busy
                                  ? AppLoadingTitle(
                                      loading: true,
                                      child: Text(language.tr('my_load_more')),
                                    )
                                  : TextButton(
                                      style: appTextButtonStyle(),
                                      onPressed: () =>
                                          _load(more: _more, retry: _failed),
                                      child: Text(
                                        language.tr(
                                          _failed ? 'retry' : 'my_load_more',
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
    return AppSearchPageScaffold<void>(
      controller: _field,
      focusNode: _focus,
      requestInitialFocus: false,
      hintText: language.tr(
        widget.local ? 'search_audio_placeholder' : 'asmr_search_hint',
      ),
      translate: language.tr,
      onChanged: (value) {
        if (widget.local) {
          _search(value, debounce: _allLocal.length > 100);
        } else if (value.isEmpty) {
          _search(value);
        }
      },
      onSubmitted: _search,
      showConfirmButton: !widget.local,
      onConfirm: () => _search(_field.text),
      confirmLabel: language.tr('search'),
      onCloseOrClear: () {
        if (_field.text.isEmpty) {
          Navigator.pop(context);
          return;
        }
        _field.clear();
        _search('');
      },
      body: Stack(
        fit: StackFit.expand,
        children: [
          SearchHighlightScope(query: _query, child: content),
          Positioned(
            right: MediaQuery.paddingOf(context).right + AppSpacing.lg,
            bottom: inset,
            child: AppDeferredFade(
              visible: showConfirm,
              child: HeaderFloatingActionPill(
                icon: Icons.check_rounded,
                label: language.tr('collection_pick_count', {
                  'count': _selected.length,
                }),
                onTap: () => Navigator.pop(context, _selected.values.toList()),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
