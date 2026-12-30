import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'listening_time_chart.dart' show compactListeningTime;
import '../state/app_runtime_providers.dart';
import '../theme/app_styles.dart';
import '../theme/app_design_tokens.dart';
import '../../core/widgets/app_buttons.dart';
import '../../core/logging/app_log_service.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/app_search_suggestions.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/confirm_action_dialog.dart';
import '../../core/widgets/mobile_overlay_inset.dart';
import '../../core/widgets/operation_feedback.dart';
import '../../core/widgets/page_header_inset.dart';
import '../../core/widgets/scroll_activity_gate.dart';
import '../../core/widgets/shimmer_loading.dart';
import '../../core/widgets/top_page_header.dart';
import '../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../features/asmr/presentation/asmr_providers.dart';
import '../../features/asmr/presentation/voice_actor_label.dart';
import '../../features/asmr/application/asmr_library_controller.dart';
import '../../core/widgets/unified_popup_menu.dart';

enum MyInterestType {
  tags(
    'my_interests',
    'my_no_interests',
    'my_add_interest',
    'my_excluded_tags',
    'my_listened_tag',
    'my_catalog',
    'my_search_tags',
  ),
  voiceActors(
    'my_voice_interests',
    'my_no_voice_interests',
    'my_add_voice_interest',
    'my_excluded_voice_actors',
    'my_listened_voice_actor',
    'my_voice_catalog',
    'my_voice_search',
  ),
  circles(
    'my_circle_interests',
    'my_no_circle_interests',
    'my_add_circle_interest',
    'my_excluded_circles',
    'my_listened_circle',
    'my_circle_catalog',
    'my_circle_search',
  );

  const MyInterestType(
    this.titleKey,
    this.emptyKey,
    this.addKey,
    this.excludedKey,
    this.listenedKey,
    this.catalogKey,
    this.searchKey,
  );
  IconData get icon => switch (this) {
    tags => Icons.local_offer_rounded,
    voiceActors => Icons.record_voice_over_rounded,
    circles => Icons.storefront_rounded,
  };
  final String titleKey;
  final String emptyKey;
  final String addKey;
  final String excludedKey;
  final String listenedKey;
  final String catalogKey;
  final String searchKey;
}

typedef _InterestCatalogInputs = ({
  List<AsmrTag> tags,
  List<AsmrTagInterest> automatic,
  Set<String> selected,
  Set<String> excluded,
});

typedef _InterestCatalogStatus = (bool loading, bool complete, Object? error);

typedef _InterestCatalogView = ({
  List<String> items,
  Map<String, String> labels,
  Map<String, List<String>> lowerAliases,
  Map<String, double> automatic,
  Set<String> selected,
});

/// All interest editors share the searchable catalog and draft confirmation.
class MyTagManagementPage extends ConsumerStatefulWidget {
  const MyTagManagementPage({
    super.key,
    required this.excluded,
    this.type = MyInterestType.tags,
  });
  final bool excluded;
  final MyInterestType type;

  @override
  ConsumerState<MyTagManagementPage> createState() =>
      _MyTagManagementPageState();
}

class _MyTagManagementPageState extends ConsumerState<MyTagManagementPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scrollController = WindowsSmoothScrollController();
  late final _avatars = widget.type == MyInterestType.voiceActors
      ? VoiceAvatarCatalog()
      : null;
  final _changes = <String, bool>{};
  final _draftRevision = ValueNotifier(0);
  final _catalogRevision = ValueNotifier(0);
  bool _saving = false;
  bool _selectedOnly = false;

  Future<void> _resetLearning(
    AsmrLibraryController controller,
    String key,
    String name,
  ) async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('my_reset_learning'),
      message: i18n.tr('my_reset_learning_prompt', {'name': name}),
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('confirm'),
    );
    if (!mounted || !confirmed || _saving) return;
    setState(() => _saving = true);
    try {
      await controller.resetInterestLearning(switch (widget.type) {
        MyInterestType.tags => AsmrInterestKind.tag,
        MyInterestType.voiceActors => AsmrInterestKind.voiceActor,
        MyInterestType.circles => AsmrInterestKind.circle,
      }, key);
    } catch (error, stack) {
      AppLogService.error(
        'interest_reset_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          i18n.tr('operation_failed_retry'),
          tone: AppFeedbackTone.destructive,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _refreshCatalog(notify: false);
        });
      }
    }
  }

  bool _confirmingDiscard = false;
  bool _discardConfirmed = false;
  AsmrLibraryController? _catalogController;
  _InterestCatalogInputs? _catalogInputs;
  _InterestCatalogStatus? _catalogStatus;
  _InterestCatalogView? _catalogView;
  String _activeQuery = '';
  String? _matchedQuery;
  List<String>? _matchingItems;

  @override
  void initState() {
    super.initState();
    _search.addListener(_handleSearchChanged);
  }

  void _handleSearchChanged() {
    if (!_search.value.composing.isCollapsed) return;
    final nextQuery = _search.text.trim().toLowerCase();
    if (nextQuery == _activeQuery) return;
    _avatars?.searchChanged();
    _activeQuery = nextQuery;
    _catalogRevision.value++;
  }

  void _invalidateCatalogView() {
    _catalogView = null;
    _matchedQuery = null;
    _matchingItems = null;
  }

  _InterestCatalogStatus _readCatalogStatus(AsmrLibraryController controller) =>
      switch (widget.type) {
        MyInterestType.tags => (
          controller.isLoadingTagCatalog,
          controller.tagCatalogComplete,
          controller.tagCatalogError,
        ),
        MyInterestType.voiceActors => (
          controller.isLoadingVoiceActorCatalog,
          controller.voiceActorCatalogComplete,
          controller.voiceActorCatalogError,
        ),
        MyInterestType.circles => (
          controller.isLoadingCircleCatalog,
          controller.circleCatalogComplete,
          controller.circleCatalogError,
        ),
      };

  void _refreshCatalog({bool notify = true}) {
    // Saving can publish preferences before its recommendation refresh
    // completes. Keep the outgoing editor in its current order.
    if (_saving) return;
    final controller = _catalogController;
    if (controller == null) return;
    final next = _readCatalogInputs(controller);
    final previous = _catalogInputs;
    final inputsChanged =
        previous == null ||
        !identical(previous.tags, next.tags) ||
        !identical(previous.automatic, next.automatic) ||
        !setEquals(previous.selected, next.selected) ||
        !setEquals(previous.excluded, next.excluded);
    _catalogInputs = next;
    final nextStatus = _readCatalogStatus(controller);
    final statusChanged = _catalogStatus != nextStatus;
    _catalogStatus = nextStatus;
    if (inputsChanged) {
      _invalidateCatalogView();
    }
    if (notify && (inputsChanged || statusChanged)) {
      _catalogRevision.value++;
    }
  }

  void _watchCatalog(AsmrLibraryController? controller) {
    if (identical(controller, _catalogController)) return;
    _catalogController?.removeListener(_refreshCatalog);
    _catalogController = controller;
    controller?.addListener(_refreshCatalog);
    _catalogInputs = null;
    _catalogStatus = null;
    _invalidateCatalogView();
    if (controller != null) {
      // Catalog loading may notify listeners immediately. Start it after the
      // deferred list has mounted and subscribed to the controller.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_catalogController, controller)) return;
        unawaited(_loadCatalog(controller));
      });
    }
  }

  @override
  void didUpdateWidget(covariant MyTagManagementPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.type != widget.type ||
        oldWidget.excluded != widget.excluded) {
      _catalogInputs = null;
      _catalogStatus = null;
      _invalidateCatalogView();
    }
  }

  Future<void> _loadCatalog(AsmrLibraryController controller) =>
      switch (widget.type) {
        MyInterestType.tags => controller.ensureTagCatalog(),
        MyInterestType.voiceActors => controller.ensureVoiceActorCatalog(),
        MyInterestType.circles => controller.ensureCircleCatalog(),
      };

  @override
  void dispose() {
    _catalogController?.removeListener(_refreshCatalog);
    _avatars?.dispose();
    _search.removeListener(_handleSearchChanged);
    _catalogRevision.dispose();
    _draftRevision.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _confirmDiscardAndPop() async {
    if (_confirmingDiscard || _saving || _changes.isEmpty) return;
    _confirmingDiscard = true;
    try {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final discard = await showConfirmActionDialog(
        context: context,
        title: i18n.tr('my_unsaved_title'),
        message: i18n.tr('my_unsaved_message', {'count': _changes.length}),
        cancelLabel: i18n.tr('cancel'),
        confirmLabel: i18n.tr('confirm'),
        icon: Icons.warning_amber_rounded,
      );
      if (discard && mounted) {
        setState(() => _discardConfirmed = true);
        Navigator.of(context).pop();
      }
    } finally {
      _confirmingDiscard = false;
    }
  }

  Future<void> _confirm() async {
    if (!mounted) return;
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null || _saving || _changes.isEmpty) return;
    setState(() => _saving = true);
    try {
      await switch (widget.type) {
        MyInterestType.tags => controller.applyTagSelections(
          excluded: widget.excluded,
          changes: _changes,
        ),
        MyInterestType.voiceActors => controller.applyVoiceActorSelections(
          excluded: widget.excluded,
          changes: _changes,
        ),
        MyInterestType.circles => controller.applyCircleSelections(
          excluded: widget.excluded,
          changes: _changes,
        ),
      };
      if (mounted) {
        setState(() => _discardConfirmed = true);
        Navigator.of(context).pop();
      }
    } catch (error, stackTrace) {
      AppLogService.error(
        'my_tag_selections_save_failed type=${widget.type.name} excluded=${widget.excluded}',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      setState(() {
        _saving = false;
        _refreshCatalog(notify: false);
      });
      showAppSnackBar(
        context,
        i18n.tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
        actionLabel: i18n.tr('retry'),
        onAction: () {
          if (!mounted) return;
          unawaited(_confirm());
        },
      );
    }
  }

  _InterestCatalogView _buildCatalogView(AsmrLibraryController controller) {
    final inputs = _catalogInputs ??= _readCatalogInputs(controller);
    final weights = widget.excluded
        ? <String, double>{}
        : {
            for (final interest in inputs.automatic)
              if (interest.weight > 0) interest.tag.key: interest.weight,
          };
    final ranks = {for (final (rank, key) in weights.keys.indexed) key: rank};
    final tags = inputs.tags
        .where((tag) => widget.excluded || !inputs.excluded.contains(tag.key))
        .toList();
    tags.sort((a, b) {
      final automatic = (weights.containsKey(b.key) ? 1 : 0).compareTo(
        weights.containsKey(a.key) ? 1 : 0,
      );
      if (automatic != 0) return automatic;
      if (ranks.containsKey(a.key)) {
        return ranks[a.key]!.compareTo(ranks[b.key]!);
      }
      // The saved selection sets the order for this editor. Drafts only
      // affect the highlight, so a tap never moves the target.
      final selected = (inputs.selected.contains(b.key) ? 1 : 0).compareTo(
        inputs.selected.contains(a.key) ? 1 : 0,
      );
      if (selected != 0) return selected;
      final name = a.name.compareTo(b.name);
      return name != 0 ? name : a.key.compareTo(b.key);
    });
    return (
      items: [for (final tag in tags) tag.key],
      labels: {for (final tag in tags) tag.key: tag.name},
      lowerAliases: {
        for (final tag in tags)
          tag.key: [for (final alias in tag.aliases) alias.toLowerCase()],
      },
      automatic: weights,
      selected: inputs.selected,
    );
  }

  List<String> _visibleItems(_InterestCatalogView view) {
    final query = _activeQuery;
    final previous = _matchedQuery;
    if (previous == query) return _matchingItems!;
    // Adding characters cannot introduce matches outside the previous result.
    final candidates = previous != null && query.contains(previous)
        ? _matchingItems!
        : view.items;
    _matchedQuery = query;
    _matchingItems = query.isEmpty
        ? view.items
        : [
            for (final key in candidates)
              if (view.lowerAliases[key]!.any((alias) => alias.contains(query)))
                key,
          ];
    return _matchingItems!;
  }

  _InterestCatalogInputs _readCatalogInputs(AsmrLibraryController controller) =>
      (
        tags: switch (widget.type) {
          MyInterestType.tags => controller.allTags,
          MyInterestType.voiceActors => controller.allVoiceActors,
          MyInterestType.circles => controller.allCircles,
        },
        automatic: switch (widget.type) {
          MyInterestType.tags => controller.interestTags,
          MyInterestType.voiceActors => controller.voiceActorInterests,
          MyInterestType.circles => controller.circleInterests,
        },
        excluded: Set.of(switch (widget.type) {
          MyInterestType.tags => controller.excludedTagKeys,
          MyInterestType.voiceActors => controller.excludedVoiceActorKeys,
          MyInterestType.circles => controller.excludedCircleKeys,
        }),
        selected: Set.of(
          widget.excluded
              ? switch (widget.type) {
                  MyInterestType.tags => controller.excludedTagKeys,
                  MyInterestType.voiceActors =>
                    controller.excludedVoiceActorKeys,
                  MyInterestType.circles => controller.excludedCircleKeys,
                }
              : switch (widget.type) {
                  MyInterestType.tags => controller.manualInterestTagKeys,
                  MyInterestType.voiceActors =>
                    controller.manualInterestVoiceActorKeys,
                  MyInterestType.circles => controller.manualInterestCircleKeys,
                },
        ),
      );

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final controller = ref.watch(asmrLibraryControllerProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final safeBottom = math.max(
      MediaQuery.paddingOf(context).bottom,
      MobileOverlayInset.of(context),
    );
    const searchHeight = 38.0;
    const searchPadding = AppPageHeaderMetrics.padding;
    final headerTopInset = AppPageHeaderMetrics.contentTopInset(
      context,
      additionalHeight: searchHeight + searchPadding.top,
    );
    final content = controller == null
        ? Center(
            child: AppEmptyState(
              icon: Icons.label_off_rounded,
              title: i18n.tr('${widget.type.catalogKey}_incomplete'),
            ),
          )
        : ListenableBuilder(
            listenable: _catalogRevision,
            builder: (context, _) {
              final view = _catalogView ??= _buildCatalogView(controller);
              final avatars = _avatars;
              Widget voiceLabel(String key, Text text) => VoiceActorLabel(
                name: view.labels[key]!,
                aliases: view.lowerAliases[key]!,
                size: VoiceActorLabel.catalogSize,
                catalog: avatars,
                child: text,
              );
              final matches = _visibleItems(view);
              final automatic = matches
                  .takeWhile(view.automatic.containsKey)
                  .toList();
              final items = !_selectedOnly && automatic.isEmpty
                  ? matches
                  : [
                      for (final key in matches.skip(automatic.length))
                        if (!_selectedOnly ||
                            (_changes[key] ?? view.selected.contains(key)))
                          key,
                    ];
              final (loading, complete, error) = _catalogStatus ??=
                  _readCatalogStatus(controller);
              return LayoutBuilder(
                builder: (context, constraints) {
                  final horizontalInset = math.max(
                    AppSpacing.md,
                    (constraints.maxWidth - tokens.readableContentMaxWidth) / 2,
                  );
                  return CustomScrollView(
                    controller: _scrollController,
                    slivers: [
                      SliverToBoxAdapter(
                        child: SizedBox(height: headerTopInset),
                      ),
                      if (!complete)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              horizontalInset,
                              AppSpacing.xs,
                              horizontalInset,
                              AppSpacing.sm,
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                                vertical: AppSpacing.xs,
                              ),
                              decoration: BoxDecoration(
                                color: error == null
                                    ? tokens.warningContainer
                                    : cs.errorContainer,
                                borderRadius: BorderRadius.circular(
                                  tokens.radiusSmall,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    error == null
                                        ? Icons.warning_amber_rounded
                                        : Icons.error_outline_rounded,
                                    color: error == null
                                        ? tokens.onWarningContainer
                                        : cs.onErrorContainer,
                                    size: 20,
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Expanded(
                                    child: Text(
                                      i18n.tr(
                                        '${widget.type.catalogKey}_${error == null ? 'incomplete' : 'error'}',
                                      ),
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: error == null
                                                ? tokens.onWarningContainer
                                                : cs.onErrorContainer,
                                          ),
                                    ),
                                  ),
                                  TextButton(
                                    style: appCompactTextButtonStyle(
                                      platform: theme.platform,
                                      foregroundColor: error == null
                                          ? tokens.onWarningContainer
                                          : cs.onErrorContainer,
                                    ),
                                    onPressed: loading
                                        ? null
                                        : () => _loadCatalog(controller),
                                    child: Text(i18n.tr('my_retry')),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (automatic.isNotEmpty)
                        SliverPadding(
                          padding: EdgeInsets.symmetric(
                            horizontal: horizontalInset,
                          ),
                          sliver: SliverList.builder(
                            itemCount: automatic.length,
                            itemBuilder: (context, index) {
                              final key = automatic[index];
                              final name = view.labels[key]!;
                              return Row(
                                spacing: AppSpacing.sm,
                                children: [
                                  Expanded(
                                    child: Align(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: AppElementChip(
                                        key: ValueKey(key),
                                        label: name,
                                        labelBuilder: avatars == null
                                            ? null
                                            : (text) => voiceLabel(key, text),
                                        maxWidth: double.infinity,
                                        accentColor: cs.primary,
                                        selected: true,
                                        muted: true,
                                        mutedHint: i18n.tr(
                                          widget.type.listenedKey,
                                        ),
                                        onPressed: null,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    compactListeningTime(
                                      i18n,
                                      view.automatic[key]!,
                                    ),
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                  ),
                                  IconButton(
                                    style: appCompactIconButtonStyle(
                                      size: AppControlMetrics
                                          .compactIconButtonSize,
                                      platform: theme.platform,
                                    ),
                                    tooltip: i18n.tr('my_reset_learning'),
                                    onPressed: _saving
                                        ? null
                                        : () => _resetLearning(
                                            controller,
                                            key,
                                            name,
                                          ),
                                    icon: const Icon(Icons.restart_alt_rounded),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      if (items.isEmpty && automatic.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: AppEmptyState(
                              icon: _search.text.trim().isNotEmpty
                                  ? Icons.search_off_rounded
                                  : Icons.label_off_rounded,
                              title: i18n.tr(
                                _search.text.trim().isNotEmpty
                                    ? 'no_results_found'
                                    : widget.type.emptyKey,
                              ),
                              message: _search.text.trim().isNotEmpty
                                  ? i18n.tr('search_no_match')
                                  : i18n.tr(widget.type.titleKey),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          // Fixed-extent chip rows include 8px bottom gap.
                          padding: EdgeInsets.fromLTRB(
                            horizontalInset,
                            0,
                            horizontalInset,
                            safeBottom + 80,
                          ),
                          sliver: ListenableBuilder(
                            listenable: _draftRevision,
                            builder: (context, _) => AppElementChipSliver(
                              items: items,
                              labels: view.labels,
                              leadingWidth: avatars == null
                                  ? 0
                                  : VoiceActorLabel.catalogSize +
                                        VoiceActorLabel.gap,
                              labelBuilder: avatars == null ? null : voiceLabel,
                              resolveRowCount: true,
                              isSelected: (key) =>
                                  _changes[key] ?? view.selected.contains(key),
                              readOnly: _saving,
                              onToggle: (key) {
                                final value =
                                    !(_changes[key] ??
                                        view.selected.contains(key));
                                if (value == view.selected.contains(key)) {
                                  _changes.remove(key);
                                } else {
                                  _changes[key] = value;
                                }
                                _draftRevision.value++;
                                if (_selectedOnly) _catalogRevision.value++;
                              },
                            ),
                          ),
                        ),
                    ],
                  ).withWindowsSmoothScroll();
                },
              );
            },
          );
    return ListenableBuilder(
      listenable: _draftRevision,
      builder: (context, child) => PopScope(
        canPop: !_saving && (_changes.isEmpty || _discardConfirmed),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || _saving || _changes.isEmpty || _discardConfirmed) {
            return;
          }
          unawaited(_confirmDiscardAndPop());
        },
        child: child!,
      ),
      child: Scaffold(
        body: SafeArea(
          top: false,
          bottom: false,
          child: ScrollActivityGate(
            idleDelay: Duration(milliseconds: _avatars == null ? 160 : 150),
            child: PageHeaderInset(
              topInset: headerTopInset,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: AppDeferredContent(
                      placeholder: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth:
                                tokens.readableContentMaxWidth +
                                2 * AppSpacing.md,
                          ),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              AppSpacing.md,
                              headerTopInset,
                              AppSpacing.md,
                              0,
                            ),
                            child: Align(
                              alignment: AlignmentDirectional.topStart,
                              child: Wrap(
                                spacing: AppSpacing.xs,
                                runSpacing: AppSpacing.xs,
                                children: [
                                  for (final width in const [
                                    72.0,
                                    92.0,
                                    64.0,
                                    76.0,
                                    88.0,
                                  ])
                                    ShimmerContainer(
                                      width: width,
                                      height: 28,
                                      borderRadius: AppRadius.small,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      builder: (_) {
                        _watchCatalog(controller);
                        return content;
                      },
                    ),
                  ),
                  Positioned(
                    right: math.max(
                      AppSpacing.md,
                      (MediaQuery.sizeOf(context).width -
                              tokens.readableContentMaxWidth) /
                          2,
                    ),
                    bottom: AppSpacing.md + safeBottom,
                    child: AppPageContentTransition(
                      child: ListenableBuilder(
                        listenable: _draftRevision,
                        builder: (context, _) {
                          final hasChanges = _changes.isNotEmpty;
                          final canConfirm =
                              controller != null && !_saving && hasChanges;
                          final label = hasChanges
                              ? i18n.tr('my_confirm_count', {
                                  'count': _changes.length,
                                })
                              : i18n.tr('confirm');
                          return HeaderFloatingActionPill(
                            pillKey: const ValueKey('my_tags_confirm'),
                            icon: Icons.check_rounded,
                            label: label,
                            onTap: canConfirm ? _confirm : null,
                          );
                        },
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: TopPageHeader(
                      titleWidget: ListenableBuilder(
                        listenable: _catalogRevision,
                        builder: (context, _) => HeaderTopCapsule(
                          loading:
                              _saving ||
                              (controller != null &&
                                  _readCatalogStatus(controller).$1),
                          title: i18n.tr(
                            widget.excluded
                                ? widget.type.excludedKey
                                : widget.type.addKey,
                          ),
                          leading: Icon(
                            widget.excluded
                                ? Icons.block_rounded
                                : widget.type.icon,
                          ),
                        ),
                      ),
                      leading: AppHeaderBackButton(
                        onPressed: () {
                          if (_saving) return;
                          if (_changes.isNotEmpty && !_discardConfirmed) {
                            unawaited(_confirmDiscardAndPop());
                            return;
                          }
                          Navigator.of(context).maybePop();
                        },
                      ),
                      trailing: controller == null
                          ? null
                          : HeaderFloatingButton(
                              child: ListenableBuilder(
                                listenable: _catalogRevision,
                                builder: (context, _) => IconButton(
                                  key: const ValueKey(
                                    'my_tag_selection_filter',
                                  ),
                                  tooltip: i18n.tr(
                                    widget.excluded
                                        ? 'my_only_excluded'
                                        : 'my_only_selected',
                                  ),
                                  isSelected: _selectedOnly,
                                  icon: const Icon(Icons.filter_alt_outlined),
                                  selectedIcon: const Icon(
                                    Icons.filter_alt_rounded,
                                  ),
                                  style: appCompactIconButtonStyle(
                                    size: tokens.isClassicBarStyle
                                        ? AppPageHeaderMetrics
                                              .classicButtonSizeFor(
                                                theme.platform,
                                              )
                                        : AppPageHeaderMetrics.buttonSize,
                                    shape: tokens.isClassicBarStyle
                                        ? const RoundedRectangleBorder(
                                            borderRadius: AppRadius.borderSmall,
                                          )
                                        : const CircleBorder(),
                                    backgroundColor: _selectedOnly
                                        ? cs.primaryContainer
                                        : Colors.transparent,
                                    foregroundColor: _selectedOnly
                                        ? cs.onPrimaryContainer
                                        : cs.onSurface,
                                  ),
                                  onPressed: () {
                                    _selectedOnly = !_selectedOnly;
                                    _catalogRevision.value++;
                                  },
                                ),
                              ),
                            ),
                      additionalChild: Padding(
                        padding: tokens.isClassicBarStyle
                            ? const EdgeInsets.fromLTRB(12, 2, 12, 2)
                            : searchPadding,
                        child: () {
                          final isClassic = tokens.isClassicBarStyle;
                          final effectiveHeight = isClassic
                              ? 34.0
                              : searchHeight;
                          final searchField = TextField(
                            contextMenuBuilder: buildAppEditableTextMenu,
                            controller: _search,
                            focusNode: _searchFocus,
                            textInputAction: TextInputAction.search,
                            textAlignVertical: TextAlignVertical.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: isClassic ? 13.5 : 14,
                            ),
                            decoration: InputDecoration(
                              hintText: i18n.tr(widget.type.searchKey),
                              hintStyle: theme.textTheme.bodyMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                                fontSize: isClassic ? 13.5 : 14,
                              ),
                              filled: false,
                              fillColor: Colors.transparent,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.only(
                                right: AppSpacing.xs,
                              ),
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                color: cs.onSurfaceVariant,
                                size: isClassic ? 18 : 20,
                              ),
                              prefixIconConstraints: BoxConstraints.tightFor(
                                width: effectiveHeight,
                                height: effectiveHeight,
                              ),
                              suffixIconConstraints: BoxConstraints.tightFor(
                                width: effectiveHeight,
                                height: effectiveHeight,
                              ),
                              suffixIcon:
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _search,
                                    builder: (context, value, _) =>
                                        value.text.isEmpty
                                        ? const SizedBox.shrink()
                                        : IconButton(
                                            onPressed: _search.clear,
                                            style: appCompactIconButtonStyle(
                                              size: effectiveHeight,
                                              iconSize: AppControlMetrics
                                                  .buttonIconSize,
                                              shape: isClassic
                                                  ? const RoundedRectangleBorder(
                                                      borderRadius:
                                                          AppRadius.borderSmall,
                                                    )
                                                  : HeaderFloatingButton
                                                        .highlightShape,
                                              foregroundColor:
                                                  cs.onSurfaceVariant,
                                            ),
                                            tooltip: MaterialLocalizations.of(
                                              context,
                                            ).deleteButtonTooltip,
                                            icon: const Icon(
                                              Icons.clear_rounded,
                                            ),
                                          ),
                                  ),
                            ),
                          );
                          if (isClassic) {
                            final isDark = theme.brightness == Brightness.dark;
                            final restBorder = appOverlayBorderColor(
                              cs,
                              tokens,
                            );
                            return SizedBox(
                              key: const ValueKey('my_tag_search_capsule'),
                              height: effectiveHeight,
                              child: ListenableBuilder(
                                listenable: _searchFocus,
                                child: ClipRRect(
                                  borderRadius: AppRadius.borderSmall,
                                  child: searchField,
                                ),
                                builder: (context, child) => DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? cs.surfaceContainer
                                        : cs.surfaceContainerHigh.withValues(
                                            alpha: 0.72,
                                          ),
                                    borderRadius: AppRadius.borderSmall,
                                    border: Border.all(
                                      color: _searchFocus.hasFocus
                                          ? cs.primary
                                          : restBorder,
                                      width: _searchFocus.hasFocus ? 1.5 : 1.0,
                                    ),
                                  ),
                                  child: child,
                                ),
                              ),
                            );
                          }
                          return HeaderFloatingSurface(
                            key: const ValueKey('my_tag_search_capsule'),
                            child: searchField,
                          );
                        }(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
