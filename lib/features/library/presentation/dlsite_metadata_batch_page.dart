import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/operation_feedback.dart';
import 'library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../application/dlsite_metadata_batch_session.dart';
import '../domain/audio_library_category.dart';
import '../domain/remote_media_source.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/top_page_header.dart';

import 'dlsite_metadata_batch_setup.dart';
import 'dlsite_metadata_work_picker_page.dart';
import 'dlsite_metadata_batch_results_page.dart';

export 'dlsite_metadata_batch_setup.dart' show DlsiteMetadataBatchScope;
export 'dlsite_metadata_work_picker_page.dart'
    show DlsiteMetadataWorkPickerPage;
export 'dlsite_metadata_batch_results_page.dart'
    show DlsiteMetadataBatchResultsPage;
export 'dlsite_metadata_batch_review_page.dart'
    show DlsiteMetadataBatchReviewPage;

class DlsiteMetadataBatchPage extends ConsumerStatefulWidget {
  const DlsiteMetadataBatchPage({
    super.key,
    this.entries,
    this.initialTargets,
    this.remoteSourceId,
    this.initialRemoteWorkIds,
    this.initialScope = DlsiteMetadataBatchScope.anyMissing,
  });

  final List<AudioLibraryCategoryEntry>? entries;
  final Set<AudioDetailTarget>? initialTargets;
  final String? remoteSourceId;
  final Set<String>? initialRemoteWorkIds;
  final DlsiteMetadataBatchScope initialScope;

  @override
  ConsumerState<DlsiteMetadataBatchPage> createState() =>
      _DlsiteMetadataBatchPageState();
}

class _DlsiteMetadataBatchPageState
    extends ConsumerState<DlsiteMetadataBatchPage> {
  List<AudioLibraryCategoryEntry> _entries =
      const <AudioLibraryCategoryEntry>[];
  List<AudioLibraryCategoryEntry> _anyMissingEntries =
      const <AudioLibraryCategoryEntry>[];
  List<AudioLibraryCategoryEntry> _noMetadataEntries =
      const <AudioLibraryCategoryEntry>[];
  List<AudioLibraryCategoryEntry> _hasRjCodeEntries =
      const <AudioLibraryCategoryEntry>[];
  List<AudioLibraryCategoryEntry> _specificEntries =
      const <AudioLibraryCategoryEntry>[];
  late DlsiteMetadataBatchScope _scope;
  Object? _error;
  final GlobalKey _headerKey = GlobalKey();
  double _headerHeight = 0;
  bool _headerMeasurementScheduled = false;
  Object? _lastHeaderLayoutKey;

  void _setEntries(List<AudioLibraryCategoryEntry> entries) {
    _entries = entries;
    _anyMissingEntries = entries
        .where((entry) => entry.detail.hasMissingMetadata)
        .toList(growable: false);
    _noMetadataEntries = entries
        .where((entry) => entry.detail.hasNoMetadata)
        .toList(growable: false);
    _hasRjCodeEntries = entries
        .where((entry) => entry.detail.hasRjCode)
        .toList(growable: false);
    if (_specificEntries.isNotEmpty) {
      final byTarget = <AudioDetailTarget, AudioLibraryCategoryEntry>{
        for (final entry in entries) entry.target: entry,
      };
      _specificEntries = <AudioLibraryCategoryEntry>[
        for (final entry in _specificEntries) ?byTarget[entry.target],
      ];
    }
  }

  void _scheduleHeaderMeasurement(Object layoutKey) {
    if (_headerHeight > 0 && _lastHeaderLayoutKey == layoutKey) return;
    _lastHeaderLayoutKey = layoutKey;
    if (_headerMeasurementScheduled) return;
    _headerMeasurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _headerMeasurementScheduled = false;
      if (!mounted) return;
      final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null) return;
      final h = box.size.height;
      if (h > 0 && (_headerHeight == 0 || (h - _headerHeight).abs() > 0.5)) {
        setState(() => _headerHeight = h);
      }
    });
  }

  bool _loading = false;

  List<AudioLibraryCategoryEntry> get _selectedEntries => switch (_scope) {
    DlsiteMetadataBatchScope.anyMissing => _anyMissingEntries,
    DlsiteMetadataBatchScope.noMetadata => _noMetadataEntries,
    DlsiteMetadataBatchScope.hasRjCode => _hasRjCodeEntries,
    DlsiteMetadataBatchScope.all => _entries,
    DlsiteMetadataBatchScope.specific => _specificEntries,
  };

  @override
  void initState() {
    super.initState();
    _scope = widget.initialScope;
    final entries = widget.entries;
    if (entries != null) {
      _setEntries(entries);
    } else if (widget.remoteSourceId != null) {
      _setEntries(_buildRemoteEntries());
      if (_entries.isEmpty) {
        _loading = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_load());
        });
      }
    } else {
      _loading = true;
      final cachedSnapshot = ref.read(libraryFacadeProvider).categorySnapshot;
      if (cachedSnapshot != null) {
        final initialTargets = widget.initialTargets;
        _setEntries(
          initialTargets == null
              ? cachedSnapshot.entries
              : cachedSnapshot.entries
                    .where((entry) => initialTargets.contains(entry.target))
                    .toList(growable: false),
        );
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_load());
      });
    }
  }

  Future<void> _pickSpecific() async {
    final result = await Navigator.of(context)
        .push<List<AudioLibraryCategoryEntry>>(
          buildAppPageRoute(
            context: context,
            child: DlsiteMetadataWorkPickerPage(
              entries: _entries,
              initialSelection: _specificEntries,
            ),
          ),
        );
    if (!mounted) return;
    if (result != null) {
      setState(() {
        _specificEntries = result;
        _scope = DlsiteMetadataBatchScope.specific;
      });
    }
  }

  List<AudioLibraryCategoryEntry> _buildRemoteEntries() {
    final sourceId = widget.remoteSourceId;
    if (sourceId == null) return const <AudioLibraryCategoryEntry>[];
    final works = ref.read(remoteLibraryControllerProvider).worksFor(sourceId);
    final filterIds = widget.initialRemoteWorkIds;
    return <AudioLibraryCategoryEntry>[
      for (final w in works)
        if (filterIds == null || filterIds.contains(w.workId))
          _remoteWorkToCategoryEntry(w),
    ];
  }

  static AudioLibraryCategoryEntry _remoteWorkToCategoryEntry(
    RemoteLibraryWork w,
  ) {
    final folderName = w.folderName.trim().isNotEmpty
        ? w.folderName.trim()
        : w.title;
    final target = AudioDetailTarget.libraryRootFolder(
      '/${w.sourceId}/${w.workId}/$folderName',
    );
    final detail = AudioDetail(
      target: target,
      rjCode: w.rjCode,
      workTitle: w.title,
      circleName: w.circleName,
      voiceActors: w.voiceActors,
      tags: w.tags,
      releaseDate: w.releaseDateMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(w.releaseDateMs!),
      duration: w.durationMs > 0 ? Duration(milliseconds: w.durationMs) : null,
      salesCount: w.salesCount,
      rating: w.rating,
    );
    return AudioLibraryCategoryEntry(
      target: target,
      title: w.title,
      path: w.workId,
      isFolder: true,
      detail: detail,
      tracks: const <MusicTrack>[],
    );
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      if (widget.remoteSourceId != null) {
        final ctrl = ref.read(remoteLibraryControllerProvider);
        if (ctrl.worksFor(widget.remoteSourceId!).isEmpty) {
          await ctrl.refreshSource(widget.remoteSourceId!);
        }
        if (!mounted) return;
        setState(() {
          _setEntries(_buildRemoteEntries());
          _loading = false;
        });
        return;
      }
      final snapshot = await ref
          .read(uiOperationServiceProvider)
          .run<AudioLibraryCategorySnapshot>(
            scope: UiOperationScope.metadataBatch,
            labelKey: 'batch_metadata',
            task: (_) =>
                ref.read(libraryFacadeProvider).audioLibraryCategorySnapshot(),
          );
      if (!mounted) return;
      final initialTargets = widget.initialTargets;
      final loadedEntries = initialTargets == null
          ? snapshot.entries
          : snapshot.entries
                .where((entry) => initialTargets.contains(entry.target))
                .toList(growable: false);
      setState(() {
        _setEntries(loadedEntries);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _run() async {
    final queue = List<AudioLibraryCategoryEntry>.of(_selectedEntries);
    if (queue.isEmpty) return;
    final language = ref
        .read(settingsRepositoryProvider)
        .slice
        .state
        .dlsiteMetadataLanguage
        .resolve(
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(appLanguageProviderInstanceProvider).language,
        );
    final session = widget.remoteSourceId != null
        ? DlsiteMetadataBatchSession.forRemoteSource(
            entries: queue,
            library: ref.read(libraryFacadeProvider),
            remoteController: ref.read(remoteLibraryControllerProvider),
            sourceId: widget.remoteSourceId!,
            language: language,
          )
        : DlsiteMetadataBatchSession.forLibrary(
            entries: queue,
            library: ref.read(libraryFacadeProvider),
            language: language,
          );
    try {
      await Navigator.of(context).push<void>(
        buildAppPageRoute(
          context: context,
          child: DlsiteMetadataBatchResultsPage(
            session: session,
            ownsSession: false,
          ),
        ),
      );
      if (!mounted) return;
      if (widget.remoteSourceId != null) {
        setState(() {
          _error = null;
          _setEntries(_buildRemoteEntries());
        });
        return;
      }
      if (widget.entries == null) {
        await _load();
      } else if (session.appliedCount > 0) {
        final library = ref.read(libraryFacadeProvider);
        try {
          final loaded = await library.detailCacheService.loadMany(
            _entries.map((entry) => entry.target),
            isActive: () => mounted,
          );
          if (!mounted) return;
          final refreshed = <AudioLibraryCategoryEntry>[
            for (var index = 0; index < _entries.length; index++)
              AudioLibraryCategoryEntry(
                target: _entries[index].target,
                title: _entries[index].title,
                path: _entries[index].path,
                isFolder: _entries[index].isFolder,
                detail: loaded[index].detail,
                tracks: _entries[index].tracks,
              ),
          ];
          setState(() {
            _error = null;
            _setEntries(refreshed);
          });
        } catch (error, stackTrace) {
          AppLogService.warning(
            'batch_metadata_refresh_entries_failed',
            error: error,
            stackTrace: stackTrace,
          );
          if (!mounted) return;
          setState(() {
            _error = error;
          });
        }
      }
    } finally {
      session.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final canStart = !_loading && _selectedEntries.isNotEmpty;
    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final maxWidth = AppDesignTokens.of(context).readableContentMaxWidth;
    return Scaffold(
      backgroundColor: cs.surface,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final gutter = (constraints.maxWidth - maxWidth) / 2;
          final shortHeight = constraints.maxHeight < 480;
          _scheduleHeaderMeasurement((
            _error != null,
            constraints.maxWidth,
            shortHeight,
            mediaPadding.top,
            MediaQuery.textScalerOf(context),
            i18n.language,
          ));
          final effectiveHeaderHeight = _headerHeight > 0
              ? _headerHeight
              : (_error == null
                    ? mediaPadding.top + (shortHeight ? 100.0 : 140.0)
                    : AppPageHeaderMetrics.headerHeight(context));
          final contentTopInset =
              effectiveHeaderHeight + AppPageHeaderMetrics.firstContentSpacing;
          return PageHeaderInset(
            topInset: contentTopInset,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  child: AppPageContentTransition(
                    child: _error != null
                        ? Padding(
                            padding: EdgeInsets.only(top: contentTopInset),
                            child: AppEmptyState(
                              icon: Icons.cloud_off_rounded,
                              title: i18n.tr('batch_metadata_load_failed'),
                              actionIcon: Icons.refresh_rounded,
                              actionLabel: i18n.tr('retry'),
                              onAction: _load,
                            ),
                          )
                        : BatchMetadataSetupView(
                            topInset: contentTopInset,
                            scope: _scope,
                            allCount: _entries.length,
                            noMetadataCount: _noMetadataEntries.length,
                            anyMissingCount: _anyMissingEntries.length,
                            hasRjCodeCount: _hasRjCodeEntries.length,
                            specificCount: _specificEntries.length,
                            onScopeChanged: (scope) {
                              setState(() {
                                _scope = scope;
                              });
                              if (scope == DlsiteMetadataBatchScope.specific &&
                                  _specificEntries.isEmpty) {
                                _pickSpecific();
                              }
                            },
                            onPickSpecific: _pickSpecific,
                          ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: math.max(mediaPadding.left, gutter - 16),
                  right: math.max(mediaPadding.right, gutter - 16),
                  child: TopPageHeader(
                    key: _headerKey,
                    icon: Icons.cloud_download_rounded,
                    title: i18n.tr('batch_metadata'),
                    leading: const AppHeaderBackButton(),
                    additionalChild: _error != null
                        ? null
                        : Padding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              shortHeight ? 4 : 8,
                              16,
                              0,
                            ),
                            child: HeaderFloatingSurface(
                              height: null,
                              padding: EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: shortHeight ? 5 : 9,
                              ),
                              child: Text(
                                i18n.tr('batch_metadata_hint'),
                                maxLines: shortHeight ? 1 : null,
                                overflow: shortHeight
                                    ? TextOverflow.ellipsis
                                    : TextOverflow.clip,
                                style: Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      height: 1.4,
                                    ),
                              ),
                            ),
                          ),
                  ),
                ),
                if (_error == null)
                  Positioned(
                    right: math.max(mediaPadding.right + 16, gutter),
                    bottom: 16 + bottomInset,
                    child: AppPageContentTransition(
                      child: HeaderFloatingActionPill(
                        pillKey: const ValueKey<String>('batch_metadata_start'),
                        icon: Icons.play_arrow_rounded,
                        label: i18n.tr('batch_metadata_start'),
                        onTap: canStart ? _run : null,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
