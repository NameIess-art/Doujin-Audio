import '../../../app/presentation/work_page_translation_host.dart';
import '../../../app/presentation/item_actions.dart';
import '../../player/presentation/queue_picker.dart';
import '../../work_collection/application/collection_playback.dart';
import '../../work_collection/presentation/collection_actions.dart';
import '../../../core/widgets/interaction_effects.dart';
import 'work_detail_breadcrumbs.dart';
import 'work_detail_actions.dart';
import '../domain/remote_media_source.dart' show RemoteLibraryWork;
import 'library_download_actions.dart';
import 'work_detail_entry_tile.dart';
import 'work_detail_metadata.dart';
import 'work_detail_entries.dart';
import 'work_detail_header.dart';
import 'dart:async';
import 'dart:math' as math;
import '../application/library_facade.dart'
    show AudioDetailRenameException, LibraryFacade;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../app/presentation/work_detail_navigation.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/playback_media_reference.dart';
import '../../../core/platform/file_cache_platform_gateway.dart'
    show CoverImageReference;
import '../../../core/ui/undoable_removal_service.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_edit_panel.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/drag_only_scrollbar.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../player/presentation/playback_providers.dart';
import '../../player/presentation/playlist/subtitle_editor_page.dart';
import '../../settings/presentation/settings_providers.dart';
import '../application/cover_artwork_cache_service.dart';
import '../application/work_text_service.dart';
import '../application/dlsite_metadata_service.dart';
import '../domain/library_node.dart' show FolderNode, TrackNode;
import '../domain/library_work_index.dart';
import 'audio_detail_editor.dart' show showAudioDetailEditor;
import 'library_providers.dart';
import 'library_removal_feedback.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../core/widgets/work_review_panel.dart';
import '../application/audio_detail_cache_service.dart';
import 'work_detail_review_actions.dart';
import 'work_image_viewer_page.dart';
import 'work_text_viewer_page.dart';

abstract interface class RemoteWorkDetail {
  String get title;
  String get folderName;
  Object get navigationKey;
  RemoteWorkDetail watchLatest(WidgetRef ref);
  String get workCode;
  String get rjCode;
  String get circleName;
  bool get hasSubtitle;
  List<String> get voiceActors;
  List<String> get tags;
  String? get preferredCoverUrl;
  List<String?> get alternateCoverUrls;

  WorkDirectorySource? cachedDirectory(WidgetRef ref);
  Future<void> initialize(WidgetRef ref);
  Future<WorkDirectorySource> refreshDirectory(
    WidgetRef ref, {
    bool forceRefresh = true,
  });
  String directoryErrorLabel(AppLanguageProvider i18n, Object error);

  bool get supportsReview;
  WorkReviewDraft watchReview(WidgetRef ref);
  bool syncsReviewWithCloud(WidgetRef ref);
  Future<void> saveReview(
    BuildContext context,
    WidgetRef ref,
    WorkReviewDraft draft,
  );
  bool get supportsEditInfo;
  Future<RemoteWorkDetail?> editInfo(BuildContext context, WidgetRef ref);
  bool get supportsEntryMutation;
  bool get playable;
  Future<bool> renameEntry(
    BuildContext context,
    WidgetRef ref,
    WorkEntryItem item,
  );
  Future<bool> setEntryAsCover(
    BuildContext context,
    WidgetRef ref,
    WorkEntryItem item,
  );
  Future<void> download(BuildContext context);
  Future<bool> play(WidgetRef ref, WorkEntryItem item);
  Future<MusicTrack?> queueTrack(WidgetRef ref, WorkEntryItem item);
  Future<bool> addToPlaylist(WidgetRef ref, WorkEntryItem item);
}

typedef WorkDetailEdition = ({
  String code,
  String label,
  Future<OnlineCatalogWorkDetail> Function() resolve,
});

abstract interface class LibrarySourceWorkDetail implements RemoteWorkDetail {
  RemoteLibraryWork get work;
  bool canDownload(WidgetRef ref);
}

abstract interface class OnlineCatalogWorkDetail implements RemoteWorkDetail {
  List<WorkWebsite> get websites;
  Future<List<WorkDetailEdition>> loadEditions(WidgetRef ref);
  CollectionWork get collectionWork;
}

class WorkDetailPage extends ConsumerStatefulWidget {
  const WorkDetailPage.forLocal({
    super.key,
    required AudioDetailTarget target,
    this.initialDetail,
    this.initialCoverPath,
  }) : localTarget = target,
       remoteWork = null,
       onlineAction = null;

  const WorkDetailPage.forRemote({
    super.key,
    required RemoteWorkDetail work,
    this.onlineAction,
  }) : remoteWork = work,
       localTarget = null,
       initialDetail = null,
       initialCoverPath = null;

  final AudioDetailTarget? localTarget;
  final RemoteWorkDetail? remoteWork;
  final Widget Function(OnlineCatalogWorkDetail)? onlineAction;
  final AudioDetail? initialDetail;
  final String? initialCoverPath;

  bool get isLocal => localTarget != null;

  @override
  ConsumerState<WorkDetailPage> createState() => _WorkDetailPageState();
}

class _WorkDetailPageState extends ConsumerState<WorkDetailPage>
    with TickerProviderStateMixin {
  static const _entryChecksDuringInteraction = 128;
  static const _entryChecksWhenIdle = 512;
  final ScrollController _scrollController = WindowsSmoothScrollController();
  final GlobalKey _pageStackKey = GlobalKey();
  final GlobalKey _loadingSkeletonKey = GlobalKey();
  ModalRoute<dynamic>? _route;
  bool get _isPageCurrent => mounted && (_route?.isCurrent ?? true);
  late final AnimationController _directoryFade;
  late final CurvedAnimation _directoryOpacity;
  late final AnimationController _directorySlide;
  late final CurvedAnimation _directorySlideProgress;
  late final CurvedAnimation _directoryIncomingCurve;
  late final Animation<double> _directoryIncomingOpacity;
  late final CurvedAnimation _directoryOutgoingCurve;
  late final Animation<double> _directoryOutgoingOpacity;
  int _directorySlideDirection = 0;
  ({
    List<String> path,
    String pathKey,
    List<WorkEntryItem> entries,
    ChildIndexGetter? findEntryIndex,
    bool hasError,
  })?
  _outgoingDirectory;
  bool? _directoryWasLoading;
  Rect? _departingSkeletonRect;
  final Map<AnimationController, ({Set<String> ids, Animation<double> opacity})>
  _entryLoadBatches = {};
  final Set<AnimationController> _pendingDisposeEntryLoadControllers = {};
  // Local state
  AudioDetailTarget? _localTarget;
  AudioDetail? _localDetail;
  StreamSubscription<AudioDetailCacheChange>? _localDetailSubscription;
  FolderNode? _localFolderNode;
  IndexedLocalWorkDirectory? _indexedLocalDirectory;
  LibraryWorkRecord? _indexedWork;
  StreamSubscription<int>? _preparedWorkSubscription;
  List<WorkTextFile> _localTextFiles = const [];
  List<CoverImageReference> _localImageReferences = const [];
  String? _localManualCover;
  bool _loadingLocal = true;
  bool _loadingInitialTree = false;
  int _localLoadRequest = 0;
  late final String _filesCommitKey =
      'work_detail_files_${identityHashCode(this)}';
  late final String _dataCommitKey =
      'work_detail_data_${identityHashCode(this)}';
  final List<({int? request, VoidCallback update})> _pendingDataUpdates = [];

  RemoteWorkDetail? _activeRemoteWork;
  WorkDirectorySource? _remoteDirectory;
  bool _loadingRemote = true;
  bool _requestingRemote = false;
  int _remoteLoadRequest = 0;
  bool _switchingEdition = false;
  Object? _remoteLoadError;
  DlsiteMetadata? _dlsiteMetadata;
  bool _showDlsiteMetadata = false;
  bool _loadingDlsiteMetadata = false;
  int _dlsiteRequest = 0;
  late AppLanguage _dlsiteLanguage;
  int _playRequest = 0;
  Object? _coverRequestKey;
  Future<String?>? _coverFuture;
  Object? _entriesKey;
  Set<UndoableRemovalKey> _hiddenEntries = const {};
  List<WorkEntryItem> _currentEntries = const [];
  ChildIndexGetter? _findEntryIndex;
  bool _hasPublishedLocalEntries = false;
  bool _preparingInitialEntries = false;
  late final String _entriesCommitKey =
      'work_detail_initial_entries_${identityHashCode(this)}';
  WorkDirectorySnapshot? _directory;
  bool _preparingDirectory = false;
  int _directoryRequest = 0;
  late final String _directoryCommitKey =
      'work_detail_directory_${identityHashCode(this)}';

  // Breadcrumb navigation state
  // Path stack: e.g. [] for root, ['EXデータ'] for subfolder
  final List<String> _currentPathSegments = [];
  final Map<String, double> _directoryScrollOffsets = <String, double>{};
  double _coverCollapseExtent = 0;
  Object? _headerSubtitleKey;
  Widget? _headerSubtitleWidget;
  Object? _headerCoverKey;
  Widget? _headerCoverWidget;

  @override
  void initState() {
    super.initState();
    if (!widget.isLocal) {
      _dlsiteLanguage = _resolveDlsiteLanguage();
      ref.listenManual(
        appLanguageStateProvider,
        (_, _) => _syncDlsiteLanguage(),
      );
      ref.listenManual(
        settingsStateProvider.select(
          (state) => state.value?.dlsiteMetadataLanguage,
        ),
        (_, _) => _syncDlsiteLanguage(),
      );
    }
    _directoryFade = AnimationController(
      vsync: this,
      duration: kAppFadeDuration,
      value: 1,
    )..addStatusListener(_handleDirectoryFadeStatus);
    _directoryOpacity = CurvedAnimation(
      parent: _directoryFade,
      curve: kAppFadeCurve,
    );
    _directorySlide = AnimationController(vsync: this, value: 1)
      ..addStatusListener(_handleDirectorySlideStatus);
    _directorySlideProgress = CurvedAnimation(
      parent: _directorySlide,
      curve: Curves.easeOutCubic,
    );
    _directoryIncomingCurve = CurvedAnimation(
      parent: _directorySlide,
      curve: const Interval(0, 0.55, curve: Curves.easeOut),
    );
    _directoryIncomingOpacity = _directoryIncomingCurve.drive(
      Tween<double>(begin: 0.25, end: 1),
    );
    _directoryOutgoingCurve = CurvedAnimation(
      parent: _directorySlide,
      curve: const Interval(0, 0.85, curve: Curves.easeOutCubic),
    );
    _directoryOutgoingOpacity = ReverseAnimation(_directoryOutgoingCurve);
    assert(
      widget.initialDetail == null ||
          (widget.initialDetail!.target.targetType ==
                  widget.localTarget!.targetType &&
              PathMatcher.equalsNormalized(
                widget.initialDetail!.target.targetPath,
                widget.localTarget!.targetPath,
              )),
    );
    _localTarget = widget.localTarget;
    if (widget.isLocal) {
      final library = ref.read(libraryFacadeProvider);
      final folderPath = _localTarget!.targetPath;
      final textService = ref.read(workTextServiceProvider);
      final prepared = library.resolvedPreparedWork(_localTarget!);
      if (prepared == null) {
        _localFolderNode = library.resolvedLibraryFolderTree(folderPath);
        _localTextFiles =
            textService.resolvedWorkTextFiles(folderPath) ?? const [];
        _localImageReferences =
            textService.resolvedWorkImageFiles(folderPath) ?? const [];
      }
      _localDetail =
          library.resolvedAudioDetail(_localTarget!) ??
          widget.initialDetail ??
          prepared?.detail ??
          library.categorySnapshot?.detailFor(_localTarget!);
      _localManualCover =
          library.resolvedCoverPathForFolder(folderPath) ??
          widget.initialCoverPath ??
          _localDetail?.cardCoverPath;
      _localDetailSubscription = library.detailCacheService.changes.listen((
        change,
      ) {
        final target = _localTarget;
        if (!mounted || target == null || !change.affects(target)) return;
        final updated = library.resolvedAudioDetail(target);
        if (updated != null && !identical(updated, _localDetail)) {
          _publishDataUpdate(() {
            if (_localTarget != target) return;
            final latest = library.resolvedAudioDetail(target);
            if (latest == null) return;
            if (_indexedWork == null &&
                latest.cardCoverPath != _localDetail?.cardCoverPath) {
              _localManualCover =
                  library.resolvedCoverPathForFolder(target.targetPath) ??
                  latest.cardCoverPath;
            }
            _localDetail = latest;
          });
        }
      });
      if (prepared != null) {
        _usePreparedWork(library, prepared);
        _preparedWorkSubscription = library.preparedWorkChanges.listen((_) {
          if (!mounted) return;
          final updated = library.resolvedPreparedWork(_localTarget!);
          if (identical(updated, _indexedWork)) return;
          final request = ++_localLoadRequest;
          _publishDataUpdate(() {
            if (updated == null) {
              _remoteLoadError = StateError(
                'The prepared work is unavailable.',
              );
            } else {
              _usePreparedWork(library, updated);
              _remoteLoadError = null;
            }
          }, request: request);
        });
      }
    } else {
      _activeRemoteWork = widget.remoteWork;
      _remoteDirectory = _activeRemoteWork!.cachedDirectory(ref);
      _loadingRemote = _remoteDirectory == null;
    }
    _directory = _directoryInput?.resolved;
    final initialRequest = ++_localLoadRequest;
    final indexed = _indexedLocalDirectory != null;
    if (indexed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && initialRequest == _localLoadRequest) {
          unawaited(_prepareDirectory(allowInitialDuringNavigation: true));
        }
      });
    } else if (widget.isLocal &&
        (_localFolderNode == null || _directory == null)) {
      _loadingInitialTree = true;
      final folderPath = _localTarget!.targetPath;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || initialRequest != _localLoadRequest) return;
        unawaited(_loadLocalTree(initialRequest, folderPath, initial: true));
      });
    }
    // File discovery can touch disk or SAF. Start it after navigation while
    // the indexed audio tree is already being prepared from the catalog.
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _filesCommitKey,
      allowDuringScroll: true,
      canRun: () => _isPageCurrent,
      commit: () {
        if (!mounted || initialRequest != _localLoadRequest) return;
        if (indexed) {
          return;
        } else if (widget.isLocal) {
          if (_localDetail == null) {
            unawaited(_loadLocalData(initial: true));
          } else {
            unawaited(
              _loadLocalFiles(initialRequest, _localTarget!.targetPath),
            );
          }
        } else {
          unawaited(_prepareDirectory());
          if (_remoteDirectory is! BrowsableWorkDirectory) {
            unawaited(_loadRemoteData());
          }
        }
      },
    );
  }

  @override
  void didUpdateWidget(covariant WorkDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isLocal && oldWidget.remoteWork != widget.remoteWork) {
      final oldKey = oldWidget.remoteWork?.navigationKey;
      if (_activeRemoteWork is OnlineCatalogWorkDetail &&
          _activeRemoteWork?.navigationKey != oldKey &&
          widget.remoteWork?.navigationKey == oldKey) {
        return;
      }
      _activeRemoteWork = widget.remoteWork;
    }
  }

  Future<void> _loadLocalData({
    bool initial = false,
    bool refresh = false,
  }) async {
    final request = initial ? _localLoadRequest : ++_localLoadRequest;
    if (!initial) _loadingInitialTree = false;
    UiInteractionCoordinator.instance.cancelCommit(_filesCommitKey);
    final target = _localTarget!;
    final folderPath = target.targetPath;
    final library = ref.read(libraryFacadeProvider);

    if (library.resolvedPreparedWork(target) != null) {
      await _loadPreparedLocal(request);
      return;
    }
    if (_indexedLocalDirectory != null) {
      setState(() {
        _indexedLocalDirectory = null;
        _indexedWork = null;
        _directory = null;
        _remoteLoadError = null;
      });
    }

    if (!_loadingLocal) setState(() => _loadingLocal = true);

    try {
      final detailResult = await library.loadAudioDetail(target);

      if (!mounted || request != _localLoadRequest) return;
      _publishDataUpdate(() {
        _localDetail = detailResult.detail;
        _localManualCover =
            library.resolvedCoverPathForFolder(folderPath) ??
            detailResult.detail.cardCoverPath;
      }, request: request);

      // Attachment scans and cover discovery wait for navigation.
      UiInteractionCoordinator.instance.scheduleCommit(
        key: _filesCommitKey,
        allowDuringScroll: true,
        canRun: () => _isPageCurrent,
        commit: () {
          if (mounted && request == _localLoadRequest) {
            if (!initial) unawaited(_loadLocalTree(request, folderPath));
            unawaited(_loadLocalFiles(request, folderPath, refresh: refresh));
          }
        },
      );
    } catch (_) {
      if (!mounted || request != _localLoadRequest) return;
      _publishDataUpdate(() {
        _loadingLocal = false;
      }, request: request);
    }
  }

  void _usePreparedWork(LibraryFacade library, LibraryWorkRecord work) {
    final previous = _indexedWork;
    _indexedWork = work;
    _localDetail =
        library.resolvedAudioDetail(work.target) ??
        work.detail ??
        AudioDetail.empty(work.target);
    _localManualCover = work.coverPath ?? work.thumbnailPath;
    if (previous?.target == work.target &&
        previous?.generation == work.generation) {
      return;
    }
    _indexedLocalDirectory = IndexedLocalWorkDirectory(
      work: work,
      loadEntries: (parent) =>
          library.loadPreparedWorkDirectory(work.target, parentPath: parent),
      loadCompleteEntries: () async =>
          (await library.loadPreparedWork(work.target))?.entries ?? const [],
      trackForPath: library.trackByPath,
    );
    _loadingLocal = false;
    _loadingInitialTree = false;
  }

  Future<void> _loadPreparedLocal(int request) async {
    final library = ref.read(libraryFacadeProvider);
    try {
      final work = await library.loadPreparedWork(
        _localTarget!,
        includeEntries: false,
      );
      if (!mounted || request != _localLoadRequest) return;
      if (work == null) throw StateError('The prepared work is unavailable.');
      _publishDataUpdate(() {
        _usePreparedWork(library, work);
        _remoteLoadError = null;
      }, request: request);
    } catch (error) {
      if (!mounted || request != _localLoadRequest) return;
      _publishDataUpdate(() {
        _loadingLocal = false;
        _loadingInitialTree = false;
        _remoteLoadError = error;
      }, request: request);
    }
  }

  Future<void> _loadLocalTree(
    int request,
    String folderPath, {
    bool initial = false,
  }) async {
    try {
      final tree = _localFolderNode != null && initial
          ? _localFolderNode
          : await ref
                .read(libraryFacadeProvider)
                .loadLibraryFolderTree(folderPath);
      if (!mounted || request != _localLoadRequest) return;
      if (!initial) {
        _publishDataUpdate(() => _localFolderNode = tree, request: request);
        return;
      }
      _localFolderNode = tree;
      if (tree != null) {
        await _prepareDirectory(allowInitialDuringNavigation: true);
      }
    } catch (_) {
      // Attachment discovery can still populate the directory independently.
    } finally {
      if (initial && mounted && request == _localLoadRequest) {
        _loadingInitialTree = false;
        if (_localFolderNode == null && !_loadingLocal) {
          await _prepareDirectory();
        }
      }
    }
  }

  Future<void> _loadLocalFiles(
    int request,
    String folderPath, {
    bool refresh = false,
  }) async {
    final library = ref.read(libraryFacadeProvider);
    final textService = ref.read(workTextServiceProvider);
    final previousCover = _localManualCover;
    bool isCurrent() => mounted && request == _localLoadRequest;

    if (previousCover == null || previousCover.trim().isEmpty) {
      unawaited(() async {
        try {
          final currentCover = await library.coverPathFutureForFolder(
            folderPath,
          );
          if (!isCurrent() || _localManualCover != previousCover) return;
          if (_localManualCover != currentCover) {
            _publishDataUpdate(() {
              if (_localManualCover == previousCover) {
                _localManualCover = currentCover;
              }
            }, request: request);
          }
        } catch (_) {
          // Retain the cover already provided by the library metadata.
        }
      }());
    }

    if (textService.canCombineWorkFiles(folderPath)) {
      final discovered = await textService.findWorkFiles(
        folderPath,
        refresh: refresh,
      );
      if (!isCurrent()) return;
      _publishDataUpdate(() {
        if (discovered.texts != null) _localTextFiles = discovered.texts!;
        if (discovered.images != null) {
          _localImageReferences = discovered.images!;
        }
        _loadingLocal = false;
      }, request: request);
      return;
    }

    await Future.wait<void>([
      () async {
        try {
          final texts = refresh
              ? await textService.refreshWorkTextFiles(folderPath)
              : await textService.findWorkTextFiles(folderPath);
          if (!isCurrent()) return;
          _publishDataUpdate(() => _localTextFiles = texts, request: request);
        } catch (_) {
          // Keep the indexed audio and other files available if discovery fails.
        }
      }(),
      () async {
        try {
          final candidateImages = refresh
              ? await textService.refreshWorkImageFiles(folderPath)
              : await textService.findWorkImageFiles(folderPath);
          if (!isCurrent()) return;
          _publishDataUpdate(
            () => _localImageReferences = candidateImages,
            request: request,
          );
        } catch (_) {
          // Text discovery can still complete independently.
        }
      }(),
    ]);
    if (isCurrent()) {
      _publishDataUpdate(() => _loadingLocal = false, request: request);
    }
  }

  void _publishDataUpdate(VoidCallback update, {int? request}) {
    if (!mounted || (request != null && request != _localLoadRequest)) return;
    _pendingDataUpdates.add((request: request, update: update));
    // Independent discoveries can finish during the next route transition.
    // Keep every field's result and publish them together after interaction.
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _dataCommitKey,
      structural: true,
      canRun: () => _isPageCurrent,
      commit: () {
        if (!mounted) return;
        final updates = _pendingDataUpdates
            .where(
              (item) =>
                  item.request == null || item.request == _localLoadRequest,
            )
            .toList(growable: false);
        _pendingDataUpdates.clear();
        if (updates.isEmpty) return;
        final beforeKey = _directorySourceKey;
        setState(() {
          for (final item in updates) {
            item.update();
          }
        });
        if (_remoteLoadError == null &&
            (_directorySourceKey != beforeKey ||
                (_directory == null && !_preparingDirectory))) {
          unawaited(_prepareDirectory());
        }
      },
    );
  }

  Object get _directorySourceKey => widget.isLocal
      ? (
          _indexedLocalDirectory,
          _localFolderNode,
          _localTextFiles,
          _localImageReferences,
          _localTarget?.targetPath,
          _loadingLocal,
          _loadingInitialTree,
        )
      : (_remoteDirectory, _loadingRemote);

  WorkDirectorySource? get _directoryInput {
    if (!widget.isLocal) return _remoteDirectory;
    if (_indexedLocalDirectory case final source?) return source;
    // Wait for a real source instead of computing an empty intermediate tree.
    if ((_loadingLocal || _loadingInitialTree) &&
        _localFolderNode == null &&
        _localTextFiles.isEmpty &&
        _localImageReferences.isEmpty) {
      return null;
    }
    return WorkDirectoryInput.local(
      root: _localFolderNode,
      texts: _localTextFiles,
      images: _localImageReferences,
      folderPath: _localTarget!.targetPath,
    );
  }

  Future<void> _prepareDirectory({
    bool allowInitialDuringNavigation = false,
  }) async {
    final source = _directoryInput;
    final browsable = source is BrowsableWorkDirectory;
    final input = browsable ? source.atPath(_currentPathSegments) : source;
    if (input == null) return;
    final cached = input.resolved;
    final loading = widget.isLocal ? _loadingLocal : _loadingRemote;
    if (cached != null &&
        identical(cached, _directory) &&
        (browsable ||
            loading ||
            cached.validDepth(_currentPathSegments) ==
                _currentPathSegments.length)) {
      _preparingDirectory = false;
      UiInteractionCoordinator.instance.cancelCommit(_directoryCommitKey);
      return;
    }
    final request = ++_directoryRequest;
    final localRequest = _localLoadRequest;
    _preparingDirectory = cached != _directory || _directory == null;
    bool isCurrent() =>
        mounted &&
        request == _directoryRequest &&
        localRequest == _localLoadRequest;
    final WorkDirectorySnapshot directory;
    try {
      directory = cached ?? await input.load();
    } on Object catch (error) {
      if (!browsable) rethrow;
      if (isCurrent()) {
        _publishDataUpdate(() {
          if (!isCurrent()) return;
          _preparingDirectory = false;
          _remoteLoadError = error;
        });
      }
      return;
    }
    if (!isCurrent()) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _directoryCommitKey,
      structural: true,
      allowDuringInteraction:
          allowInitialDuringNavigation && _directory == null,
      canRun: () => _isPageCurrent,
      commit: () {
        if (!isCurrent()) return;
        if (_directoryWasLoading == false &&
            !MediaQuery.disableAnimationsOf(context) &&
            (_route?.isCurrent ?? true)) {
          final previousIds = {
            for (final entry in _currentEntries)
              '${entry.type.name}:${entry.relativePath}',
          };
          final addedIds = {
            for (final entry in directory.entriesAt(_currentPathSegments))
              if (!previousIds.contains(
                '${entry.type.name}:${entry.relativePath}',
              ))
                '${entry.type.name}:${entry.relativePath}',
          };
          if (addedIds.isNotEmpty) {
            final controller = AnimationController(
              vsync: this,
              duration: kAppFadeDuration,
            );
            _entryLoadBatches[controller] = (
              ids: addedIds,
              opacity: controller.drive(CurveTween(curve: kAppFadeCurve)),
            );
            controller.addStatusListener((status) {
              if (status != AnimationStatus.completed || !mounted) return;
              if (_entryLoadBatches.remove(controller) == null) return;
              setState(() {});
              _scheduleDisposeEntryLoadControllers([controller]);
            });
            controller.forward();
          }
        }
        setState(() {
          _directory = directory;
          _preparingDirectory = false;
          if (!browsable &&
              !(widget.isLocal ? _loadingLocal : _loadingRemote)) {
            final depth = directory.validDepth(_currentPathSegments);
            if (depth < _currentPathSegments.length) {
              _cancelDirectorySlide();
              _currentPathSegments.removeRange(
                depth,
                _currentPathSegments.length,
              );
            }
          }
        });
      },
    );
  }

  void _scheduleDisposeEntryLoadControllers(
    Iterable<AnimationController> controllers,
  ) {
    final toDispose = controllers.toList(growable: false);
    if (toDispose.isEmpty) return;
    _pendingDisposeEntryLoadControllers.addAll(toDispose);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final controller in toDispose) {
        if (_pendingDisposeEntryLoadControllers.remove(controller)) {
          controller.dispose();
        }
      }
    });
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_filesCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_dataCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_directoryCommitKey);
    UiInteractionCoordinator.instance.cancelCommit(_entriesCommitKey);
    _pendingDataUpdates.clear();
    unawaited(_localDetailSubscription?.cancel());
    unawaited(_preparedWorkSubscription?.cancel());
    _scrollController.dispose();
    _directoryOpacity.dispose();
    _directoryFade.dispose();
    _directorySlideProgress.dispose();
    _directoryIncomingCurve.dispose();
    _directoryOutgoingCurve.dispose();
    _directorySlide.dispose();
    for (final controller in _entryLoadBatches.keys) {
      controller.dispose();
    }
    _entryLoadBatches.clear();
    for (final controller in _pendingDisposeEntryLoadControllers) {
      controller.dispose();
    }
    _pendingDisposeEntryLoadControllers.clear();
    super.dispose();
  }

  void _handleDirectoryFadeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        _departingSkeletonRect != null &&
        mounted) {
      setState(() => _departingSkeletonRect = null);
    }
  }

  void _handleDirectorySlideStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    if (!mounted || _outgoingDirectory == null) return;
    setState(() {
      _outgoingDirectory = null;
      _directorySlideDirection = 0;
    });
  }

  void _cancelDirectorySlide() {
    _outgoingDirectory = null;
    _directorySlideDirection = 0;
    _directorySlide.value = 1;
  }

  void _retireEntryLoadBatches() {
    if (_entryLoadBatches.isEmpty) return;
    final controllers = _entryLoadBatches.keys.toList(growable: false);
    _entryLoadBatches.clear();
    for (final controller in controllers) {
      controller.stop(canceled: false);
    }
    _scheduleDisposeEntryLoadControllers(controllers);
  }

  void _updateDirectoryMotion(bool isLoading) {
    if (MediaQuery.disableAnimationsOf(context) || _route?.isCurrent == false) {
      _departingSkeletonRect = null;
      _directoryFade.value = 1;
      _cancelDirectorySlide();
      _retireEntryLoadBatches();
      _directoryWasLoading = isLoading;
      return;
    }
    if (_directoryWasLoading == true && !isLoading) {
      final skeleton = _loadingSkeletonKey.currentContext?.findRenderObject();
      final page = _pageStackKey.currentContext?.findRenderObject();
      // Keep the fading skeleton at its painted position without reserving
      // sliver space that would push the newly loaded entries below it.
      _departingSkeletonRect =
          skeleton is RenderBox && skeleton.hasSize && page is RenderBox
          ? skeleton.localToGlobal(Offset.zero, ancestor: page) & skeleton.size
          : null;
      _directoryFade.forward(from: 0);
    } else if (isLoading && _directoryWasLoading != true) {
      _departingSkeletonRect = null;
      _directoryFade.value = 1;
      _cancelDirectorySlide();
    }
    _directoryWasLoading = isLoading;
  }

  Widget _directorySkeleton(double viewportHeight) => RepaintBoundary(
    key: const ValueKey('work_detail_entries_skeleton'),
    child: FileTreeSkeleton(
      viewportHeight: viewportHeight,
      rowPadding: const EdgeInsets.only(left: 12, right: 12),
      leadingGap: 14,
    ),
  );

  Animation<double> _entryLoadOpacity(String id) {
    if (_entryLoadBatches.isNotEmpty &&
        !MediaQuery.disableAnimationsOf(context)) {
      for (final batch in _entryLoadBatches.values) {
        if (batch.ids.contains(id)) return batch.opacity;
      }
    }
    return const AlwaysStoppedAnimation(1);
  }

  Future<void> _loadRemoteData({bool forceRefresh = false}) async {
    if (_requestingRemote) return;
    final work = _activeRemoteWork!;
    final request = ++_remoteLoadRequest;
    bool isCurrent() => mounted && request == _remoteLoadRequest;
    _requestingRemote = true;
    setState(() {
      _loadingRemote = true;
      _remoteLoadError = null;
    });
    try {
      await work.initialize(ref);
      if (!isCurrent() || _route?.isActive == false) return;
      if (!_isPageCurrent ||
          UiInteractionCoordinator.instance.isInteracting ||
          UiInteractionCoordinator.instance.isVisualUpdateDeferred) {
        UiInteractionCoordinator.instance.scheduleCommit(
          key: _filesCommitKey,
          canRun: () => _isPageCurrent,
          commit: () {
            if (isCurrent() && _route?.isActive != false) {
              unawaited(_loadRemoteData(forceRefresh: forceRefresh));
            }
          },
        );
        return;
      }
      final directory = await work.refreshDirectory(
        ref,
        forceRefresh: forceRefresh,
      );
      if (!isCurrent()) return;
      _publishDataUpdate(() {
        if (!isCurrent()) return;
        _remoteDirectory = directory;
        _loadingRemote = false;
        _remoteLoadError = null;
      });
    } catch (error) {
      if (!isCurrent()) return;
      _publishDataUpdate(() {
        if (!isCurrent()) return;
        _loadingRemote = false;
        _remoteLoadError = error;
      });
    } finally {
      if (isCurrent()) _requestingRemote = false;
    }
  }

  void _enterFolder(String folderName) {
    _switchDirectory([..._currentPathSegments, folderName]);
  }

  // Navigate back to specific level in breadcrumbs
  void _navigateToBreadcrumbIndex(int index) {
    _switchDirectory(_currentPathSegments.take(index + 1).toList());
  }

  void _switchDirectory(List<String> nextPath) {
    if (listEquals(nextPath, _currentPathSegments)) return;
    final source = _directoryInput;
    final browsable = source is BrowsableWorkDirectory;
    final incoming = browsable ? source.atPath(nextPath).resolved : null;
    _retireEntryLoadBatches();
    final previousKey = _currentPathSegments.join('/');
    final nextKey = nextPath.join('/');
    final currentOffset = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    if (_scrollController.hasClients) {
      _directoryScrollOffsets[previousKey] = currentOffset;
    }
    final direction = nextPath.length < _currentPathSegments.length ? -1 : 1;
    // Keep the current cover collapse state instead of snapping the header
    // back to maxHeight when drilling into a subfolder.
    final collapsedTarget = currentOffset.clamp(0.0, _coverCollapseExtent);
    final targetScrollOffset = direction < 0
        ? (_directoryScrollOffsets[nextKey] ?? collapsedTarget)
        : collapsedTarget;
    void switchPath() {
      _currentPathSegments
        ..clear()
        ..addAll(nextPath);
      if (browsable) {
        _directoryRequest++;
        UiInteractionCoordinator.instance.cancelCommit(_directoryCommitKey);
        _directory = incoming;
        _remoteLoadError = null;
        _preparingDirectory = incoming == null;
      }
    }

    void restoreScrollOffset() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        final maxExtent = _scrollController.position.maxScrollExtent;
        final clamped = targetScrollOffset.clamp(0.0, maxExtent);
        if ((_scrollController.offset - clamped).abs() > 0.5) {
          _scrollController.jumpTo(clamped);
        }
      });
    }

    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        _route?.isCurrent != false &&
        _directory != null &&
        (!browsable || incoming != null);
    if (!animate) {
      _cancelDirectorySlide();
      setState(switchPath);
      restoreScrollOffset();
      if (browsable && incoming == null) unawaited(_prepareDirectory());
      return;
    }
    final currentPath = List<String>.of(_currentPathSegments);
    final reverseToOutgoing =
        _directorySlide.isAnimating &&
        _outgoingDirectory != null &&
        direction != _directorySlideDirection &&
        listEquals(nextPath, _outgoingDirectory!.path);
    // Match visual offset across the easeOutCubic curve when bouncing back to
    // the departing directory mid-slide.
    final startValue = reverseToOutgoing
        ? (1 - math.pow(_directorySlideProgress.value.clamp(0.0, 1.0), 1 / 3))
              .toDouble()
              .clamp(0.0, 1.0)
        : 0.0;
    _directorySlide.duration = direction < 0
        ? AppInteractionEffects.of(context).pagePopDuration
        : AppInteractionEffects.of(context).pagePushDuration;
    setState(() {
      _outgoingDirectory = (
        path: currentPath,
        pathKey: currentPath.join('/'),
        entries: _currentEntries,
        findEntryIndex: _findEntryIndex,
        hasError: _remoteLoadError != null,
      );
      _directorySlideDirection = direction;
      switchPath();
    });
    _directorySlide.forward(from: startValue);
    restoreScrollOffset();
  }

  List<WorkEntryItem> _buildCurrentEntries(WidgetRef ref) {
    final directory = _directory;
    final entries =
        directory?.entriesAt(_currentPathSegments) ?? const <WorkEntryItem>[];
    final library = widget.isLocal ? ref.read(libraryFacadeProvider) : null;
    if (library != null) {
      ref.watch(
        libraryStateProvider.select(
          (state) =>
              state.value?.structureRevision ?? library.structureRevision,
        ),
      );
    }
    final structureRevision = library?.structureRevision;
    final hidden = library == null || directory == null
        ? const <UndoableRemovalKey>{}
        : ref
              .watch(
                undoableRemovalStateProvider.select((state) {
                  if (state.hiddenKeys.isEmpty) {
                    return const _HiddenRemovals(<UndoableRemovalKey>{});
                  }
                  final matching = <UndoableRemovalKey>{};
                  for (final key in state.hiddenKeys) {
                    if (key.namespace == 'library' &&
                        directory.containsRemovalPath(
                          _currentPathSegments,
                          key.id,
                        )) {
                      matching.add(key);
                    }
                  }
                  return _HiddenRemovals(matching);
                }),
              )
              .keys;
    final key = (entries, library, structureRevision);
    if (_entriesKey == key && setEquals(_hiddenEntries, hidden)) {
      return _currentEntries;
    }
    _entriesKey = key;
    _hiddenEntries = hidden;
    final indices =
        directory?.indicesAt(_currentPathSegments) ?? const <Key, int>{};
    final coordinator = UiInteractionCoordinator.instance;
    if (_preparingInitialEntries) coordinator.cancelCommit(_entriesCommitKey);
    _preparingInitialEntries =
        library != null &&
        !_hasPublishedLocalEntries &&
        entries.length > _entryChecksDuringInteraction;
    if (library == null) {
      _findEntryIndex = (key) => indices[key];
      return _currentEntries = entries;
    }
    bool isVisible(WorkEntryItem entry) =>
        _isLocalEntryVisible(library, entry, hidden);
    if (_preparingInitialEntries) {
      _prepareInitialEntries(
        entries,
        indices,
        isVisible: isVisible,
        sourceIsCurrent: () =>
            _entriesKey == key &&
            library.structureRevision == structureRevision,
      );
      _findEntryIndex = null;
      return _currentEntries = const [];
    }
    if (entries.isNotEmpty) _hasPublishedLocalEntries = true;
    _currentEntries = entries.where(isVisible).toList(growable: false);
    final projectedIndices = _currentEntries.length == entries.length
        ? indices
        : {
            for (var index = 0; index < _currentEntries.length; index++)
              _currentEntries[index].rowKey: index,
          };
    _findEntryIndex = (key) => projectedIndices[key];
    return _currentEntries;
  }

  bool _isLocalEntryVisible(
    LibraryFacade library,
    WorkEntryItem entry,
    Set<UndoableRemovalKey> hidden,
  ) {
    final removalPath = entry.removalPath;
    if (removalPath == null) return true;
    if (hidden.isNotEmpty && hidden.contains(libraryRemovalKey(removalPath))) {
      return false;
    }
    if (_indexedLocalDirectory != null) return true;
    if (entry.track != null) return library.trackByPath(removalPath) != null;
    final root = library.libraryRootForPath(removalPath);
    if (root != null) {
      return !library.isLibraryPathExcluded(root, removalPath);
    }
    final folder = entry.localFolder;
    if (folder == null) return true;
    var hasTracks = false;
    bool containsIndexedTrack(FolderNode node) {
      for (final child in node.children) {
        if (child is TrackNode) {
          hasTracks = true;
          if (library.trackByPath(child.path) != null) return true;
        } else if (child is FolderNode && containsIndexedTrack(child)) {
          return true;
        }
      }
      return false;
    }

    return containsIndexedTrack(folder) || !hasTracks;
  }

  void _prepareInitialEntries(
    List<WorkEntryItem> entries,
    Map<Key, int> sourceIndices, {
    required bool Function(WorkEntryItem) isVisible,
    required bool Function() sourceIsCurrent,
  }) {
    final coordinator = UiInteractionCoordinator.instance;
    final visible = <WorkEntryItem>[];
    final remappedIndices = <Key, int>{};
    var firstRemoved = entries.length;
    var next = 0;

    void scheduleSlice() {
      coordinator.scheduleCommit(
        key: _entriesCommitKey,
        allowDuringInteraction: true,
        structural: true,
        canRun: () => _isPageCurrent,
        commit: () {
          if (!sourceIsCurrent()) {
            // The library stream can defer its revision notification while a
            // route animates. Re-read the revision before resuming validation.
            setState(() {});
            return;
          }
          final interacting = coordinator.isInteracting;
          final budget = interacting
              ? coordinator.interactionFrameBudget
              : coordinator.frameBudget;
          final budgetUs = budget.inMicroseconds;
          final limit = interacting
              ? _entryChecksDuringInteraction
              : _entryChecksWhenIdle;
          final end = math.min(next + limit, entries.length);
          final elapsed = Stopwatch()..start();
          do {
            final index = next++;
            final entry = entries[index];
            if (isVisible(entry)) {
              // The supplied index already covers the prefix before removal.
              if (index > firstRemoved) {
                remappedIndices[entry.rowKey] = visible.length;
              }
              visible.add(entry);
            } else if (index < firstRemoved) {
              firstRemoved = index;
            }
          } while (next < end && elapsed.elapsedMicroseconds < budgetUs);
          if (next < entries.length) {
            scheduleSlice();
            return;
          }
          setState(() {
            _hasPublishedLocalEntries = true;
            _preparingInitialEntries = false;
            _currentEntries = visible.length == entries.length
                ? entries
                : visible;
            _findEntryIndex = (key) {
              final original = sourceIndices[key];
              if (original != null && original < firstRemoved) return original;
              return remappedIndices[key];
            };
          });
        },
      );
    }

    // The snapshot arrives independently of attachment discovery. Keep the
    // initial catalog recheck out of build and bound its work per frame.
    scheduleSlice();
  }

  // Set local image as cover
  Future<void> _setLocalImageAsCover(
    String imagePath, {
    String? sourcePath,
  }) async {
    final folderPath = _localTarget!.targetPath;
    final library = ref.read(libraryFacadeProvider);
    final savedCover = await library.setFolderManualCover(
      folderPath,
      imagePath,
      sourcePath: sourcePath,
    );
    if (savedCover == null) throw StateError('Folder cover was not saved');
    if (!mounted || _localTarget?.targetPath != folderPath) return;
    // Index notifications wait behind the viewer route. Read the committed
    // artwork now so the first frame of the return transition is current.
    final prepared = library.resolvedPreparedWork(_localTarget!);
    setState(() {
      if (prepared != null && prepared.generation == _indexedWork?.generation) {
        _usePreparedWork(library, prepared);
      } else {
        _localManualCover = savedCover;
      }
    });
  }

  Future<List<MusicTrack>> _collectPlayableLocalTracks() async {
    if (!widget.isLocal) return const [];
    final library = ref.read(libraryFacadeProvider);
    final removals = ref.read(undoableRemovalStateProvider);
    final tree = _localFolderNode;
    if (_indexedLocalDirectory != null) {
      final tracks = await library.loadPreparedWorkTracks(_localTarget!);
      return tracks
          .where(
            (track) => !removals.hiddenKeys.any(
              (key) =>
                  key.namespace == 'library' &&
                  PathMatcher.isWithinOrEqual(track.path, key.id),
            ),
          )
          .toList(growable: false);
    }
    if (tree == null) return const [];
    final hiddenFolderTracks = <String>{};
    void collectHiddenFolders(FolderNode folder) {
      if (removals.isHidden(libraryRemovalKey(folder.path))) {
        hiddenFolderTracks.addAll(folder.allTracks.map((track) => track.path));
        return;
      }
      for (final child in folder.children.whereType<FolderNode>()) {
        collectHiddenFolders(child);
      }
    }

    if (removals.hiddenKeys.isNotEmpty) {
      collectHiddenFolders(tree);
    }
    return tree.allTracks
        .where(
          (track) =>
              library.trackByPath(track.path) != null &&
              !hiddenFolderTracks.contains(track.path) &&
              !removals.isHidden(libraryRemovalKey(track.path)),
        )
        .toList(growable: false);
  }

  Future<bool> _playAudioItem(WorkEntryItem item) async {
    if (widget.isLocal && item.track != null) {
      final playback = ref.read(playbackFacadeProvider);
      final library = ref.read(libraryFacadeProvider);
      final removals = ref.read(undoableRemovalStateProvider);
      final tree = _localFolderNode;
      final tracks = tree != null || _indexedLocalDirectory != null
          ? await _collectPlayableLocalTracks()
          : [item.track!]
                .where(
                  (track) =>
                      library.trackByPath(track.path) != null &&
                      !removals.isHidden(libraryRemovalKey(track.path)),
                )
                .toList(growable: false);
      final index = tracks.indexWhere(
        (track) => track.path == item.track!.path,
      );
      if (index < 0) throw StateError('The selected media is unavailable.');
      return playback.playDirect(tracks, startIndex: index);
    }
    final remote = _activeRemoteWork;
    if (remote != null) return remote.play(ref, item);
    throw StateError('Playback is unavailable.');
  }

  Future<MusicTrack> _localQueueTrack(WorkEntryItem item) async {
    final track = item.track!;
    if (_indexedLocalDirectory == null) return track;
    return await ref
            .read(libraryFacadeProvider)
            .databaseRepository
            .loadTrackDetail(track.path) ??
        track;
  }

  Future<void> _handleEntryAction(
    WorkEntryItem item,
    WorkEntryAction action,
  ) async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    if (!(_activeRemoteWork?.playable ?? true) &&
        (action == WorkEntryAction.play ||
            action == WorkEntryAction.open ||
            action == WorkEntryAction.add ||
            action == WorkEntryAction.appendQueue)) {
      return;
    }
    try {
      switch (action) {
        case WorkEntryAction.open:
          switch (item.type) {
            case WorkEntryType.folder:
              _enterFolder(item.name);
            case WorkEntryType.text:
              await _openTextFile(item);
            case WorkEntryType.subtitle:
              await _openSubtitleFile(item);
            case WorkEntryType.image:
              await _openImageFile(item);
            case WorkEntryType.audio:
              await _handleEntryAction(item, WorkEntryAction.play);
          }
        case WorkEntryAction.play:
          final request = ++_playRequest;
          final played = await _playAudioItem(item);
          if (request == _playRequest && !played) {
            throw StateError('Playback could not start.');
          }
        case WorkEntryAction.appendQueue:
          final remote = _activeRemoteWork;
          await addAudioToQueue(
            context,
            ref,
            () => remote == null
                ? _localQueueTrack(item)
                : remote.queueTrack(ref, item),
          );
        case WorkEntryAction.add:
          final added = widget.isLocal && item.track != null
              ? await ref
                    .read(playbackFacadeProvider)
                    .addTrackToPlaylist(await _localQueueTrack(item))
              : await _activeRemoteWork!.addToPlaylist(ref, item);
          if (mounted) {
            showAppSnackBar(
              context,
              i18n.tr(
                added ? 'track_added_to_playlist' : 'track_already_in_playlist',
              ),
            );
          }
        case WorkEntryAction.remove:
          final removalPath = item.removalPath;
          if (widget.isLocal && removalPath != null) {
            await stageLibraryRemoval(
              context,
              ref,
              targetPath: removalPath,
              target: item.type == WorkEntryType.folder
                  ? LibraryRemovalTarget.folder
                  : LibraryRemovalTarget.track,
            );
          }
        case WorkEntryAction.rename:
          if (widget.isLocal) {
            await _renameLocalEntry(item);
          } else if (_activeRemoteWork case final remote?
              when remote.supportsEntryMutation) {
            if (await remote.renameEntry(context, ref, item) && mounted) {
              await _loadRemoteData(forceRefresh: true);
            }
          }
        case WorkEntryAction.setCover:
          if (widget.isLocal) {
            await _setLocalImageAsCover(
              item.imageItem?.path ?? item.fullPathOrUrl,
              sourcePath: item.imageItem?.sourcePath,
            );
          } else {
            final remote = _activeRemoteWork;
            if (remote == null ||
                !remote.supportsEntryMutation ||
                !await remote.setEntryAsCover(context, ref, item)) {
              return;
            }
          }
          if (mounted) {
            showAppSnackBar(
              context,
              i18n.tr('audio_detail_cover_saved'),
              tone: AppFeedbackTone.success,
            );
          }
        case WorkEntryAction.openContainingFolder:
          if (widget.isLocal &&
              defaultTargetPlatform == TargetPlatform.windows) {
            await openLocalContainingFolder(
              context,
              ref,
              _localEntrySourcePath(item),
            );
          }
        case WorkEntryAction.copy:
          _copyText(context, item.name);
      }
    } catch (_) {
      if (mounted) {
        showAppSnackBar(
          context,
          i18n.tr('operation_failed_retry'),
          tone: AppFeedbackTone.destructive,
        );
      }
    }
  }

  String _localEntrySourcePath(WorkEntryItem item) =>
      item.imageItem?.sourcePath ??
      (item.type == WorkEntryType.image
          ? ref
                .read(workTextServiceProvider)
                .sourcePathForWorkImage(
                  _localTarget!.targetPath,
                  item.fullPathOrUrl,
                )
          : item.fullPathOrUrl);

  Future<void> _renameLocalEntry(WorkEntryItem item) async {
    if (!widget.isLocal || item.fullPathOrUrl.isEmpty) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final sourcePath = _localEntrySourcePath(item);
    final name = PathMatcher.isContentUri(sourcePath)
        ? item.displayName
        : PathDisplay.fileName(
            sourcePath,
            withoutExtension: item.type != WorkEntryType.folder,
          );
    final targetName = await showAppTextInputPanel<String>(
      context: context,
      header: AppEditPanelHeader(
        title: i18n.tr('rename'),
        icon: Icons.drive_file_rename_outline_rounded,
      ),
      initialValue: name,
      decoration: InputDecoration(hintText: i18n.tr('rename')),
      cancelLabel: i18n.tr('cancel'),
      submitLabel: i18n.tr('save'),
      parse: (value) => value,
    );
    if (targetName == null || !mounted) return;
    try {
      final oldPath = sourcePath;
      await ref
          .read(audioPathCoordinatorProvider)
          .renameWorkEntryToName(
            libraryRootPath: _localTarget!.targetPath,
            entryPath: oldPath,
            targetName: targetName,
            isMedia: item.type == WorkEntryType.audio,
            isDirectory: item.type == WorkEntryType.folder,
          );
      if (!mounted) return;
      await _loadLocalData(refresh: true);
    } catch (error) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr(
          error is AudioDetailRenameException && error.reason == 'nameConflict'
              ? 'audio_detail_rename_conflict'
              : 'audio_detail_rename_failed',
        ),
        tone: AppFeedbackTone.warning,
      );
    }
  }

  List<UnifiedMenuEntry<WorkEntryAction>> _entryMenuItems(
    WorkEntryType type,
    String? removalLabel,
  ) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final canMutateEntry =
        widget.isLocal || (_activeRemoteWork?.supportsEntryMutation ?? false);
    return resolveItemValues<WorkEntryAction>(i18n, {
      if (type == WorkEntryType.audio &&
          (_activeRemoteWork?.playable ?? true)) ...{
        ItemAction.play: WorkEntryAction.play,
        ItemAction.playlist: WorkEntryAction.add,
        ItemAction.queue: WorkEntryAction.appendQueue,
      } else if (type != WorkEntryType.audio &&
          (_activeRemoteWork?.playable ?? true))
        (type == WorkEntryType.folder
                ? ItemAction.openFolder
                : ItemAction.openFile):
            WorkEntryAction.open,
      ItemAction.copyName: WorkEntryAction.copy,
      if (canMutateEntry) ...{
        ItemAction.renameFile: WorkEntryAction.rename,
        if (type == WorkEntryType.image)
          ItemAction.cover: WorkEntryAction.setCover,
      },
      if (widget.isLocal && defaultTargetPlatform == TargetPlatform.windows)
        ItemAction.folder: WorkEntryAction.openContainingFolder,
      if (removalLabel != null) ItemAction.remove: WorkEntryAction.remove,
    }, removeLabel: removalLabel == null ? null : i18n.tr(removalLabel));
  }

  Widget _buildRemoteViewer(Widget Function(WorkDirectorySnapshot?) viewer) {
    final source = _directoryInput;
    final initial = _directory;
    return source is BrowsableWorkDirectory
        ? FutureBuilder<WorkDirectorySnapshot>(
            future: source.loadComplete(),
            initialData: initial,
            builder: (context, snapshot) => viewer(snapshot.data ?? initial),
          )
        : viewer(initial);
  }

  // Open text file
  Future<void> _openTextFile(WorkEntryItem item) async {
    Widget viewer(List<WorkTextFile> files) {
      final text = item.textFile;
      var index = text == null
          ? 0
          : files.indexWhere((file) => file.relativePath == text.relativePath);
      if (index < 0 && text != null && widget.isLocal) {
        index = files.indexWhere((file) => file.path == text.path);
        if (index < 0) {
          final match = files.indexWhere((file) => file.name == text.name);
          if (match >= 0 &&
              files.lastIndexWhere((file) => file.name == text.name) == match) {
            index = match;
          }
        }
      }
      if (index < 0 && text != null) {
        return WorkTextViewerPage(files: [text]);
      }
      return WorkTextViewerPage(
        files: files,
        initialIndex: index,
      );
    }

    await Navigator.of(context).push<void>(
      buildAppPageRoute(
        context: context,
        child: widget.isLocal && _indexedLocalDirectory == null
            ? viewer(
                _localTextFiles
                    .where((file) => !file.isSubtitle)
                    .toList(growable: false),
              )
            : _buildRemoteViewer((data) => viewer(data?.texts ?? const [])),
      ),
    );
  }

  // Open subtitle file in subtitle editor
  Future<void> _openSubtitleFile(WorkEntryItem item) async {
    final file = item.textFile;
    var subtitlePath = (file?.path.trim().isNotEmpty == true
            ? file!.path
            : item.fullPathOrUrl)
        .trim();
    if (subtitlePath.isEmpty) return;
    final remote = _activeRemoteWork;
    if (!widget.isLocal &&
        remote is LibrarySourceWorkDetail &&
        PathMatcher.isRemoteUri(subtitlePath)) {
      subtitlePath = PlaybackMediaReference.bindRemoteSource(
        subtitlePath,
        remote.work.sourceId,
      );
    }
    final readOnly = !widget.isLocal || PathMatcher.isRemoteUri(subtitlePath);
    var savedAny = false;
    await Navigator.of(context).push<void>(
      buildAppPageRoute(
        context: context,
        child: SubtitleEditorPage.forFile(
          subtitlePath: subtitlePath,
          subtitleFileName: file?.name ?? item.name,
          subtitleFallbackUrls: file?.fallbackUrls ?? const [],
          subtitleGroupKey: widget.isLocal ? _localTarget?.targetPath : null,
          title: item.displayName,
          readOnly: readOnly,
          onSaved: widget.isLocal ? () => savedAny = true : null,
        ),
      ),
    );
    if (!mounted || !savedAny || !widget.isLocal) return;
    if (_indexedLocalDirectory != null) {
      await ref
          .read(libraryFacadeProvider)
          .refreshPreparedWorkFiles(_localTarget!);
    } else {
      await _loadLocalData(refresh: true);
    }
  }

  // Open image file
  Future<void> _openImageFile(WorkEntryItem item) async {
    WorkImageViewerPage viewer(
      List<WorkImageItem> images, [
      String? currentCoverPath,
    ]) {
      final image = item.imageItem;
      final index = image == null
          ? 0
          : images.indexWhere(
              (img) =>
                  img.path == image.path ||
                  img.relativePath == image.relativePath,
            );
      return WorkImageViewerPage(
        images: images.isEmpty && image != null ? [image] : images,
        initialIndex: math.max(0, index),
        currentCoverPath: currentCoverPath,
        onSetAsCover: widget.isLocal
            ? (img) async {
                await _setLocalImageAsCover(
                  img.path,
                  sourcePath: img.sourcePath,
                );
                return true;
              }
            : (_activeRemoteWork?.supportsEntryMutation ?? false)
            ? (img) async {
                final remote = _activeRemoteWork;
                if (remote == null) return false;
                final entry = WorkEntryItem(
                  name: img.name,
                  relativePath: img.relativePath,
                  type: WorkEntryType.image,
                  fullPathOrUrl: img.path,
                  imageItem: img,
                );
                return remote.setEntryAsCover(context, ref, entry);
              }
            : null,
      );
    }

    final folderPath = _localTarget?.targetPath;
    final library = ref.read(libraryFacadeProvider);
    String? coverSource(String? path) => path == null
        ? null
        : library.coverArtworkCacheService.sourcePathForFolderImage(path);
    final Widget page;
    if (folderPath == null) {
      page = _buildRemoteViewer((data) => viewer(data?.images ?? const []));
    } else if (_indexedLocalDirectory != null) {
      page = _buildRemoteViewer(
        (data) =>
            viewer(data?.images ?? const [], coverSource(_localManualCover)),
      );
    } else {
      final images = _directory?.images ?? const <WorkImageItem>[];
      final coverPath =
          library.resolvedCoverPathForFolder(folderPath) ?? _localManualCover;
      page = FutureBuilder<String?>(
        initialData: coverPath,
        future: coverPath == null
            ? library.coverPathFutureForFolder(folderPath)
            : null,
        builder: (context, snapshot) =>
            viewer(images, coverSource(snapshot.data)),
      );
    }

    await Navigator.of(
      context,
    ).push<void>(buildAppPageRoute(context: context, child: page));
  }

  Future<void> _handleLocalEdit() async {
    final detail = _localDetail;
    if (detail == null) return;
    final result = await showAudioDetailEditor(context, ref, detail.target);
    final savedDetail = result?.detail;
    if (!mounted || savedDetail == null) return;
    WorkDetailNavigationScope.maybeOf(
      context,
    )?.updateIdentity(('local', _localTarget), ('local', savedDetail.target));
    setState(() {
      _localTarget = savedDetail.target;
      _localDetail = savedDetail;
      _cancelDirectorySlide();
      _currentPathSegments.clear();
    });
    await _loadLocalData(refresh: true);
  }

  Future<void> _handleRemoteEdit(RemoteWorkDetail currentRemote) async {
    final updated = await currentRemote.editInfo(context, ref);
    if (!mounted || updated == null) return;
    WorkDetailNavigationScope.maybeOf(
      context,
    )?.updateIdentity(currentRemote.navigationKey, updated.navigationKey);
    setState(() {
      _activeRemoteWork = updated;
      _cancelDirectorySlide();
      _currentPathSegments.clear();
    });
    await _loadRemoteData(forceRefresh: true);
  }

  Future<void> _handleLocalDownload() async {
    await downloadAudioTargetFromAsmr(
      context: context,
      ref: ref,
      target: _localTarget!,
    );
  }

  void _showWorkActionFailed() {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr('operation_failed_retry'),
      tone: AppFeedbackTone.destructive,
    );
  }

  Future<void> _selectEdition(WorkDetailEdition edition) async {
    if (_switchingEdition || _activeRemoteWork?.workCode == edition.code) {
      return;
    }
    final original = _activeRemoteWork!.navigationKey;
    bool isCurrent() =>
        mounted &&
        _route?.isActive != false &&
        _activeRemoteWork?.navigationKey == original;
    setState(() => _switchingEdition = true);
    try {
      final work = await edition.resolve();
      if (!isCurrent()) return;
      final source =
          work.cachedDirectory(ref) ??
          await work.refreshDirectory(ref, forceRefresh: false);
      if (!isCurrent()) return;
      final directory = source.resolved ?? await source.load();
      if (!isCurrent()) return;

      final coordinator = UiInteractionCoordinator.instance;
      coordinator.cancelCommit(_filesCommitKey);
      coordinator.cancelCommit(_dataCommitKey);
      coordinator.cancelCommit(_directoryCommitKey);
      _pendingDataUpdates.clear();
      setState(() {
        _remoteLoadRequest++;
        _directoryRequest++;
        _playRequest++;
        _requestingRemote = false;
        _preparingDirectory = false;
        _loadingRemote = false;
        _remoteLoadError = null;
        _activeRemoteWork = work;
        _remoteDirectory = source;
        _directory = directory;
        _currentPathSegments.clear();
        _directoryScrollOffsets.clear();
        _cancelDirectorySlide();
        _retireEntryLoadBatches();
        _resetDlsiteMetadata();
      });
      if (!mounted) return;
      WorkDetailNavigationScope.maybeOf(
        context,
      )?.updateIdentity(original, work.navigationKey);
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
    } catch (_) {
      if (isCurrent()) _showWorkActionFailed();
    } finally {
      if (mounted) setState(() => _switchingEdition = false);
    }
  }

  Widget _buildWorkActions(
    AppLanguageProvider i18n,
    RemoteWorkDetail? remote,
    String displayTitle,
    String? coverPath,
  ) {
    final local = _localTarget;
    final online = remote is OnlineCatalogWorkDetail ? remote : null;
    final libraryWork = remote is LibrarySourceWorkDetail ? remote.work : null;
    final localRj = local == null
        ? AudioDetail.findRjCodeInText(libraryWork?.rjCode ?? '')
        : resolveAudioTargetRjCode(local, _localDetail);
    final origin = widget.remoteWork;
    final work = libraryWork != null
        ? CollectionWork.remote(libraryWork)
        : online?.collectionWork ??
              localCollectionWork(
                local!,
                displayTitle,
                coverPath,
                _localDetail,
              );
    final editCallback = remote == null
        ? (_localDetail == null ? null : _handleLocalEdit)
        : remote.supportsEditInfo
        ? () => unawaited(_handleRemoteEdit(remote))
        : null;
    Future<List<WorkDetailEdition>> loadEditions() async {
      final editions = await (origin as OnlineCatalogWorkDetail).loadEditions(
        ref,
      );
      final counts = <String, int>{};
      for (final edition in editions) {
        counts.update(edition.label, (count) => count + 1, ifAbsent: () => 1);
      }
      return [
        for (final edition in editions)
          if (counts[edition.label] == 1)
            edition
          else
            (
              code: edition.code,
              label: '${edition.label} · ${edition.code}',
              resolve: edition.resolve,
            ),
      ];
    }

    UnifiedMenuEntry<VoidCallback> buildEditionEntry(
      WorkDetailEdition edition,
    ) {
      final selected = edition.code == online?.workCode;
      return UnifiedMenuEntry.action(
        value: () => unawaited(_selectEdition(edition)),
        icon: selected ? Icons.check_rounded : null,
        label: edition.label,
        selected: selected,
      );
    }

    final websiteEnabled =
        !_switchingEdition && (libraryWork == null || localRj != null);
    final initialWebsites =
        online?.websites ??
        [
          (label: 'DLsite', uri: workDlsiteUri(localRj)),
          if (localRj == null)
            (label: i18n.tr('work_detail_website_unavailable'), uri: null),
        ];
    final loadWebsites = localRj == null
        ? null
        : () async {
            final site = await ref.read(localCatalogWebsiteLoaderProvider)(
              localRj,
            );
            return [?site];
          };
    UnifiedMenuEntry<VoidCallback> buildWebsiteEntry(WorkWebsite site) {
      final uri = site.uri;
      return UnifiedMenuEntry.action(
        value: uri == null ? null : () => openWorkWebsite(context, uri),
        enabled: uri != null,
        icon: uri == null ? null : Icons.language_rounded,
        label: site.label,
      );
    }

    WorkDetailBarAction button({
      required Key key,
      required String label,
      required IconData icon,
      required FutureOr<void> Function()? onPressed,
      bool secondary = false,
      bool emphasized = false,
    }) => WorkDetailBarAction(
      label: label,
      icon: icon,
      secondary: secondary,
      enabled: onPressed != null,
      onOverflowSelected: onPressed == null ? null : (_) => onPressed(),
      builder: (_, {required showLabel}) => WorkDetailActionButton(
        key: key,
        label: label,
        icon: icon,
        emphasized: emphasized,
        showLabel: showLabel,
        onPressed: onPressed,
      ),
    );

    return Consumer(
      builder: (context, ref, _) {
        final downloadEnabled =
            remote is! LibrarySourceWorkDetail || remote.canDownload(ref);
        final downloadCallback = _switchingEdition || !downloadEnabled
            ? null
            : remote == null
            ? _handleLocalDownload
            : () => remote.download(context);
        final collected = isWorkCollected(ref, work);
        final canCollect =
            libraryWork == null ||
            (canCollectWorks(ref, watch: true) &&
                ref.watch(
                  remoteLibraryControllerProvider.select(
                    (controller) =>
                        controller.canCollectRemoteWork(libraryWork),
                  ),
                ));
        final collectCallback = _switchingEdition || !canCollect
            ? null
            : () => chooseWorkGroups(context, ref, [work]);
        final collectLabel = i18n.tr(
          collected ? 'collection_collected' : 'collection_collect',
        );
        final collectIcon = collected
            ? Icons.star_rounded
            : Icons.star_border_rounded;
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: WorkDetailActionBar(
            key: const ValueKey('work_detail_action_bar'),
            items: [
            button(
              key: ValueKey(
                remote == null
                    ? 'work_detail_download'
                    : 'asmr_work_detail_download',
              ),
              label: i18n.tr('download'),
              icon: Icons.download_rounded,
              onPressed: downloadCallback,
            ),
            button(
              key: const ValueKey('work_detail_collect'),
              label: collectLabel,
              icon: collectIcon,
              emphasized: collected,
              onPressed: collectCallback,
            ),
            if (origin is OnlineCatalogWorkDetail)
              WorkDetailBarAction(
                label: i18n.tr('language'),
                icon: Icons.translate_rounded,
                secondary: true,
                dropdown: true,
                enabled: !_switchingEdition,
                onOverflowSelected: _switchingEdition
                    ? null
                    : (anchor) =>
                          showWorkDetailActionMenuPopup<WorkDetailEdition>(
                            anchorContext: anchor,
                            loadItems: loadEditions,
                            emptyLabel: i18n.tr(
                              'work_detail_language_unavailable',
                            ),
                            itemBuilder: buildEditionEntry,
                          ),
                builder: (_, {required showLabel}) =>
                    WorkDetailActionMenu<WorkDetailEdition>(
                      key: ValueKey(origin.navigationKey),
                      triggerKey: const ValueKey('work_detail_language'),
                      label: i18n.tr('language'),
                      icon: Icons.translate_rounded,
                      enabled: !_switchingEdition,
                      showLabel: showLabel,
                      emptyLabel: i18n.tr('work_detail_language_unavailable'),
                      loadItems: loadEditions,
                      itemBuilder: buildEditionEntry,
                    ),
              )
            else
              button(
                key: const ValueKey('work_detail_edit'),
                label: i18n.tr('edit'),
                icon: Icons.edit_rounded,
                secondary: true,
                onPressed: editCallback,
              ),
            WorkDetailBarAction(
              label: i18n.tr('work_detail_open_website'),
              icon: Icons.open_in_new_rounded,
              secondary: true,
              dropdown: true,
              enabled: websiteEnabled,
              onOverflowSelected: !websiteEnabled
                  ? null
                  : (anchor) => showWorkDetailActionMenuPopup<WorkWebsite>(
                      anchorContext: anchor,
                      initialItems: initialWebsites,
                      loadItems: loadWebsites,
                      emptyLabel: i18n.tr('work_detail_website_unavailable'),
                      itemBuilder: buildWebsiteEntry,
                    ),
              builder: (_, {required showLabel}) =>
                  WorkDetailActionMenu<WorkWebsite>(
                    key: ValueKey((online?.navigationKey, localRj)),
                    triggerKey: const ValueKey('work_detail_open_website'),
                    label: i18n.tr('work_detail_open_website'),
                    icon: Icons.open_in_new_rounded,
                    enabled: websiteEnabled,
                    showLabel: showLabel,
                    initialItems: initialWebsites,
                    loadItems: loadWebsites,
                    emptyLabel: i18n.tr('work_detail_website_unavailable'),
                    itemBuilder: buildWebsiteEntry,
                  ),
            ),
            ],
          ),
        );
      },
    );
  }

  AppLanguage _resolveDlsiteLanguage() => ref
      .read(settingsRepositoryProvider)
      .slice
      .state
      .dlsiteMetadataLanguage
      .resolve(ref.read(appLanguageProviderInstanceProvider).language);

  void _syncDlsiteLanguage() {
    final language = _resolveDlsiteLanguage();
    if (language == _dlsiteLanguage) return;
    setState(() {
      _dlsiteLanguage = language;
      _resetDlsiteMetadata();
    });
  }

  void _resetDlsiteMetadata() {
    _dlsiteRequest++;
    _dlsiteMetadata = null;
    _showDlsiteMetadata = false;
    _loadingDlsiteMetadata = false;
  }

  Future<void> _toggleDlsiteMetadata() async {
    _syncDlsiteLanguage();
    final rjCode = _activeRemoteWork?.rjCode ?? '';
    if (_loadingDlsiteMetadata ||
        AudioDetail.findRjCodeInText(rjCode) == null) {
      return;
    }
    if (_showDlsiteMetadata || _dlsiteMetadata != null) {
      setState(() => _showDlsiteMetadata = !_showDlsiteMetadata);
      return;
    }
    final request = ++_dlsiteRequest;
    final language = _dlsiteLanguage;
    setState(() => _loadingDlsiteMetadata = true);
    bool isCurrent() =>
        mounted &&
        request == _dlsiteRequest &&
        language == _resolveDlsiteLanguage();
    try {
      final metadata = await ref
          .read(libraryFacadeProvider)
          .metadataService
          .fetchByRjCode(rjCode, language: language);
      if (!isCurrent()) return;
      final normalized = metadata.copyWith(
        circleName: metadata.circleName.trim(),
        voiceActors: AudioDetail.normalizeList(metadata.voiceActors),
        tags: AudioDetail.normalizeList(metadata.tags),
      );
      if (normalized.circleName.isEmpty &&
          normalized.voiceActors.isEmpty &&
          normalized.tags.isEmpty) {
        setState(() => _loadingDlsiteMetadata = false);
        _showDlsiteFailure('work_dlsite_empty');
        return;
      }
      setState(() {
        _dlsiteMetadata = normalized;
        _showDlsiteMetadata = true;
        _loadingDlsiteMetadata = false;
      });
    } catch (error) {
      if (!isCurrent()) return;
      setState(() => _loadingDlsiteMetadata = false);
      _showDlsiteFailure(
        error is DlsiteMetadataException && error.isNotFound
            ? 'work_dlsite_not_found'
            : 'work_dlsite_failed',
      );
    }
  }

  void _showDlsiteFailure(String messageKey) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr(messageKey),
      tone: AppFeedbackTone.warning,
      icon: messageKey == 'work_dlsite_not_found'
          ? Icons.search_off_rounded
          : Icons.error_outline_rounded,
    );
  }

  Future<void> _saveLocalUserReview(WorkReviewDraft draft) async {
    final target = _localTarget;
    if (target == null) return;
    final saved = await saveLocalWorkUserReviewWithFeedback(
      context,
      ref,
      target,
      draft,
    );
    if (!mounted || saved == null) return;
    setState(() => _localDetail = saved.detail);
  }

  Future<void> _openUserReviewEditor({
    required String displayTitle,
    required String displayRj,
    required WorkReviewDraft current,
    RemoteWorkDetail? activeRemote,
  }) async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final remote = activeRemote ?? _activeRemoteWork;
    if (remote != null) {
      final draft = await showWorkReviewEditPanel(
        context: context,
        workTitle: displayTitle,
        rjCode: displayRj,
        initialStatus: current.listenStatus,
        initialUserRating: current.userRating,
        initialReviewText: current.reviewText,
        syncsWithCloud: remote.syncsReviewWithCloud(ref),
        translate: i18n.tr,
      );
      if (draft == null || !mounted) return;
      await remote.saveReview(context, ref, draft);
      return;
    }
    final target = _localTarget;
    if (target == null) return;
    final updated = await openLocalWorkReviewEditor(
      context,
      ref,
      target,
      fallbackTitle: displayTitle,
      initialDetail: _localDetail,
    );
    if (!mounted || updated == null) return;
    setState(() => _localDetail = updated);
  }

  @override
  Widget build(BuildContext context) {
    final page = WorkPageTranslationHost(child: _buildPage(context));
    return Builder(
      builder: (routeContext) {
        // Retained entry animations pause through TickerMode while covered.
        _route = ModalRoute.of(routeContext);
        if (_isPageCurrent) {
          UiInteractionCoordinator.instance.scheduleCommitFrame();
        }
        return page;
      },
    );
  }

  static void _ignoreEntryAction(WorkEntryAction _) {}

  Widget _buildDirectorySliver({
    required List<WorkEntryItem> entries,
    required ChildIndexGetter? findEntryIndex,
    required bool hasError,
    required ColorScheme cs,
    required String emptyFolderLabel,
    required Map<
      (WorkEntryType, String?),
      List<UnifiedMenuEntry<WorkEntryAction>>
    >
    entryMenus,
    required String moreLabel,
    required String unknownSizeLabel,
    required bool interactive,
    double contentLeftInset = 0,
    double contentRightInset = 0,
  }) {
    if (entries.isEmpty) {
      if (hasError) {
        return const SliverToBoxAdapter(child: SizedBox.shrink());
      }
      return SliverFillRemaining(
        hasScrollBody: false,
        child: AppEmptyState(
          icon: Icons.folder_open_rounded,
          title: emptyFolderLabel,
        ),
      );
    }
    final library = widget.isLocal && interactive
        ? ref.read(libraryFacadeProvider)
        : null;
    final workTargetPath = widget.isLocal ? _localTarget!.targetPath : null;
    final workRoot = library?.libraryRootForPath(workTargetPath!);
    final workIsWatchedLibrary =
        workRoot != null && library!.watchedLibraries.contains(workRoot);
    final hasWatchedLibraries =
        library != null && library.watchedLibraries.isNotEmpty;
    final isContentWork =
        workTargetPath != null && PathMatcher.isContentUri(workTargetPath);
    final directoryEndPadding = defaultTargetPlatform == TargetPlatform.windows
        ? 16.0
        : 8.0;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        10 + contentLeftInset,
        4,
        directoryEndPadding + contentRightInset,
        4,
      ),
      sliver: Theme(
        data: AppEntryInkWell.entryTheme(context),
        child: SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final item = entries[index];
              String? removalLabel;
              if (item.removalPath case final removalPath?
                  when library != null) {
                if (item.type == WorkEntryType.folder) {
                  if (workRoot != null && !isContentWork) {
                    removalLabel = workIsWatchedLibrary ? 'exclude' : 'remove';
                  } else {
                    final root = library.libraryRootForPath(removalPath);
                    if (item.localFolder != null || root != null) {
                      removalLabel = library.watchedLibraries.contains(root)
                          ? 'exclude'
                          : 'remove';
                    }
                  }
                } else if (!hasWatchedLibraries) {
                  removalLabel = 'remove';
                } else if (workRoot != null && !isContentWork) {
                  removalLabel = workIsWatchedLibrary && item.track != null
                      ? 'exclude'
                      : 'remove';
                } else {
                  removalLabel = library.isLibraryTrack(removalPath)
                      ? 'exclude'
                      : 'remove';
                }
              }
              final id = item.id;
              final menus = interactive
                  ? entryMenus.putIfAbsent((
                      item.type,
                      removalLabel,
                    ), () => _entryMenuItems(item.type, removalLabel))
                  : const <UnifiedMenuEntry<WorkEntryAction>>[];
              final onAction = interactive
                  ? (WorkEntryAction action) => _handleEntryAction(item, action)
                  : _ignoreEntryAction;
              Widget buildTile({bool isActiveTrack = false}) =>
                  WorkDetailEntryTile(
                    key: ValueKey(id),
                    item: item,
                    accentColor: cs.primary,
                    menuEntries: menus,
                    moreLabel: moreLabel,
                    unknownSizeLabel: unknownSizeLabel,
                    onAction: onAction,
                    isActiveTrack: isActiveTrack,
                    enabled: _activeRemoteWork?.playable ?? true,
                  );
              final Widget entryTile;
              if (item.type == WorkEntryType.audio) {
                final trackPath = item.track?.path ?? item.fullPathOrUrl;
                entryTile = Consumer(
                  builder: (context, tileRef, _) => buildTile(
                    isActiveTrack:
                        trackPath.isNotEmpty &&
                        tileRef.watch(isTrackActiveProvider(trackPath)),
                  ),
                );
              } else {
                entryTile = buildTile();
              }
              // Keep the row subtree stable when late files start or finish fading.
              final Widget tile = interactive
                  ? FadeTransition(
                      key: item.rowKey,
                      opacity: _entryLoadOpacity(id),
                      child: entryTile,
                    )
                  : KeyedSubtree(key: item.rowKey, child: entryTile);
              return interactive ? tile : ExcludeFocus(child: tile);
            },
            childCount: entries.length,
            addAutomaticKeepAlives: false,
            findChildIndexCallback: findEntryIndex,
          ),
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final remote = _activeRemoteWork?.watchLatest(ref);
    if (remote != null && !identical(remote, _activeRemoteWork)) {
      _activeRemoteWork = remote;
    }
    final hasDlsiteRj =
        AudioDetail.findRjCodeInText(remote?.rjCode ?? '') != null;
    String dlsiteTooltip = 'work_dlsite_show';
    if (!hasDlsiteRj) {
      dlsiteTooltip = 'work_dlsite_unavailable';
    } else if (_loadingDlsiteMetadata) {
      dlsiteTooltip = 'work_dlsite_loading';
    } else if (_showDlsiteMetadata) {
      dlsiteTooltip = 'work_dlsite_original';
    }

    // Resolve unified display fields
    String displayTitle = '';
    String displayRj = '';
    String displayCircle = '';
    bool? hasSubtitle;
    List<String> displayVoiceActors = const [];
    List<String> displayTags = const [];
    String? coverPath;

    final workNameDisplay = ref.watch(workNameDisplayProvider);
    if (widget.isLocal) {
      final detail = _localDetail;
      final folderName = PathDisplay.folderName(_localTarget!.targetPath);
      displayTitle = workNameDisplay.resolve(
        workTitle: detail?.workTitle,
        folderName: folderName,
      );
      displayRj = detail?.rjCode ?? '';
      displayCircle = detail?.circleName ?? '';
      hasSubtitle = _indexedWork?.hasSubtitle ?? _directory?.hasSubtitle;
      displayVoiceActors = detail?.voiceActors ?? const [];
      displayTags = detail?.tags ?? const [];
      coverPath = _localManualCover ?? detail?.cardCoverPath;
    } else {
      final work = remote!;
      displayTitle = workNameDisplay.resolve(
        workTitle: work.title,
        folderName: work.folderName,
      );
      displayRj = work.workCode;
      displayCircle = work.circleName;
      hasSubtitle = work.hasSubtitle || (_directory?.hasSubtitle ?? false);
      displayVoiceActors = work.voiceActors;
      displayTags = work.tags;
      coverPath = work.preferredCoverUrl;
      final metadata = _showDlsiteMetadata ? _dlsiteMetadata : null;
      if (metadata != null) {
        if (metadata.circleName.isNotEmpty) {
          displayCircle = metadata.circleName;
        }
        if (metadata.voiceActors.isNotEmpty) {
          displayVoiceActors = metadata.voiceActors;
        }
        if (metadata.tags.isNotEmpty) displayTags = metadata.tags;
      }
    }

    final tokens = AppDesignTokens.of(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final topSafeArea = mediaPadding.top;
    final leftSafeArea = mediaPadding.left;
    final rightSafeArea = mediaPadding.right;
    final bottomInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final textScaler = MediaQuery.textScalerOf(context);
    final rjBarHeight = math.max(40.0, textScaler.scale(13) * 1.4 + 14.0);
    final topOverlayClearance =
        AppPageHeaderMetrics.padding.top +
        AppPageHeaderMetrics.contentHeight +
        4;

    final subtitleAccent = cs.primary;
    final subtitleTextStyle = Theme.of(context).textTheme.labelMedium;
    final subtitleLabel = hasSubtitle == null
        ? null
        : i18n.tr(hasSubtitle ? 'asmr_has_subtitle' : 'asmr_no_subtitle');
    final subtitleLabelStyle = subtitleTextStyle?.copyWith(
      fontWeight: FontWeight.w600,
      color: hasSubtitle == true ? subtitleAccent : cs.onSurfaceVariant,
    );
    final subtitleKey = (
      hasSubtitle,
      i18n.language,
      subtitleAccent,
      cs.onSurfaceVariant,
      subtitleTextStyle,
    );
    if (_headerSubtitleKey != subtitleKey) {
      _headerSubtitleKey = subtitleKey;
      _headerSubtitleWidget = hasSubtitle == null
          ? null
          : Row(
              key: const ValueKey<String>('work_detail_subtitle_status'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  hasSubtitle
                      ? Icons.subtitles_rounded
                      : Icons.subtitles_off_rounded,
                  size: 16,
                  color: hasSubtitle ? subtitleAccent : cs.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.xxs),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 100),
                  child: Text(
                    subtitleLabel!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: subtitleLabelStyle,
                  ),
                ),
              ],
            );
    }

    // A same-path replacement can change just the prepared thumbnail.
    final headerPath = _indexedWork?.thumbnailPath ?? coverPath;
    final coverKey = (
      widget.isLocal,
      _localTarget,
      remote?.navigationKey,
      headerPath,
      _indexedWork?.generation,
    );
    if (_headerCoverKey != coverKey || _headerCoverWidget == null) {
      _headerCoverKey = coverKey;
      _headerCoverWidget = Consumer(
        builder: (context, coverRef, _) =>
            _buildCoverWidget(context, coverRef, headerPath),
      );
    }

    Widget buildBody(
      BuildContext context,
      WidgetRef ref,
      double width,
      double viewportHeight,
    ) {
      // Upgrade wide layouts (>= 640px) to a two-column split (left scrollable
      // summary rail + right full-height file tree) while keeping default
      // narrow split panes (<= 620px) and mobile portrait single-column.
      const twoColumnMinWidth = 640.0;
      final wideFullscreen = width >= twoColumnMinWidth;
      final twoColumnBandMaxWidth = tokens.readableContentMaxWidth + 160.0;
      final centeredInset = wideFullscreen
          ? math.max(0.0, (width - twoColumnBandMaxWidth) / 2)
          : 0.0;
      final contentLeftInset = math.max(leftSafeArea, centeredInset);
      final contentRightInset = math.max(rightSafeArea, centeredInset);
      final coverLeftInset = wideFullscreen ? centeredInset : 0.0;
      final coverRightInset = wideFullscreen ? centeredInset : 0.0;
      final coverWidth = math.max(
        0.0,
        width - coverLeftInset - coverRightInset,
      );

      // Include the safe area in the 4:3 cover and cap its height to keep the
      // metadata and directory accessible in wide or compact-height panes.
      final shortViewport = viewportHeight.isFinite && viewportHeight < 450.0;
      final compactViewport = viewportHeight.isFinite && viewportHeight < 680.0;
      final coverHeightCap = shortViewport
          ? math.min(380.0, viewportHeight * 0.36)
          : compactViewport
          ? math.min(380.0, viewportHeight * 0.42)
          : 380.0;
      final coverMaxHeight = (coverWidth * 3 / 4 - topSafeArea).clamp(
        0.0,
        coverHeightCap,
      );
      final minTitleCoverHeight =
          topOverlayClearance + textScaler.scale(15) * 1.25 + 14.0;
      final coverMinHeight = coverMaxHeight
          .clamp(
            0.0,
            math.max(
              minTitleCoverHeight,
              shortViewport
                  ? 84.0
                  : compactViewport
                  ? 112.0
                  : 120.0,
            ),
          )
          .toDouble();
      _coverCollapseExtent = coverMaxHeight - coverMinHeight;
      final entryMenus =
          <(WorkEntryType, String?), List<UnifiedMenuEntry<WorkEntryAction>>>{};
      final moreLabel = i18n.tr('more_actions');
      final unknownSizeLabel = i18n.tr('asmr_download_size_unknown');
      final currentEntries = _buildCurrentEntries(ref);
      final isLoading =
          ((widget.isLocal ? _loadingLocal : _loadingRemote) ||
              _loadingInitialTree ||
              _preparingInitialEntries ||
              _preparingDirectory ||
              _directory == null) &&
          currentEntries.isEmpty &&
          _remoteLoadError == null;
      _updateDirectoryMotion(isLoading);
      final breadcrumbBarHeight = math.max(
        36.0,
        MediaQuery.textScalerOf(context).scale(18) + 14,
      );
      final bandWidth = math.max(
        0.0,
        width - contentLeftInset - contentRightInset,
      );
      final leftRailWidth = wideFullscreen
          ? (bandWidth * 0.42).clamp(272.0, 420.0)
          : bandWidth;
      final metadataRowWidth = math.max(
        0.0,
        (wideFullscreen ? leftRailWidth : bandWidth) - 32,
      );
      final rjMaxWidth = metadataRowWidth * 0.45;
      final useCompactSubtitleStatus =
          hasSubtitle != null &&
          (wideFullscreen ? leftRailWidth : width) <
              (textScaler.scale(14) > 16.0 ? 440.0 : 400.0) &&
          !WorkDetailHeaderDelegate.canFitSubtitleLabel(
            context: context,
            availableWidth: metadataRowWidth,
            rjMaxWidth: rjMaxWidth,
            rjCode: displayRj,
            circleName: displayCircle,
            subtitleLabel: subtitleLabel!,
            subtitleStyle: subtitleLabelStyle,
          );
      final effectiveHeaderDelegate = WorkDetailHeaderDelegate(
        topSafeArea: topSafeArea,
        coverMaxHeight: coverMaxHeight,
        coverMinHeight: coverMinHeight,
        rjBarHeight: rjBarHeight,
        title: displayTitle,
        rjCode: displayRj,
        rjMaxWidth: rjMaxWidth,
        topOverlayClearance: topOverlayClearance,
        contentLeftInset: wideFullscreen ? 0.0 : contentLeftInset,
        contentRightInset: wideFullscreen ? 0.0 : contentRightInset,
        coverLeftInset: wideFullscreen ? 0.0 : coverLeftInset,
        coverRightInset: wideFullscreen ? 0.0 : coverRightInset,
        circleName: displayCircle,
        subtitleStatus: useCompactSubtitleStatus
            ? Tooltip(
                key: const ValueKey('work_detail_subtitle_status'),
                message: subtitleLabel,
                child: Icon(
                  hasSubtitle
                      ? Icons.subtitles_rounded
                      : Icons.subtitles_off_rounded,
                  size: 16,
                  color: hasSubtitle ? subtitleAccent : cs.onSurfaceVariant,
                ),
              )
            : _headerSubtitleWidget,
        coverWidget: _headerCoverWidget!,
        accentColor: cs.primary,
        surfaceColor: cs.surface,
        onCopyMetadata: _copyMetadata,
        textScaler: textScaler,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      );

      Widget buildSummaryDetails({required bool wrapMetadata}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          WorkDetailMetadata(
            voiceActors: displayVoiceActors,
            tags: displayTags,
            wrapLayout: wrapMetadata,
            onCopy: (value) => _copyText(context, value),
          ),
          if (widget.isLocal ||
              remote is LibrarySourceWorkDetail ||
              remote is OnlineCatalogWorkDetail) ...[
            if (remote is OnlineCatalogWorkDetail &&
                widget.onlineAction != null)
              widget.onlineAction!(remote),
            _buildWorkActions(i18n, remote, displayTitle, coverPath),
            const SizedBox(height: AppSpacing.tight),
          ],
          if (remote == null || remote.supportsReview)
            Consumer(
              builder: (context, ref, _) {
                final WorkReviewDraft review = remote != null
                    ? remote.watchReview(ref)
                    : (
                        listenStatus: _localDetail?.listenStatus,
                        userRating: _localDetail?.userRating,
                        reviewText: _localDetail?.reviewText ?? '',
                      );
                void applyDraft(WorkReviewDraft next) {
                  if (remote != null) {
                    unawaited(remote.saveReview(context, ref, next));
                  } else {
                    unawaited(_saveLocalUserReview(next));
                  }
                }

                return WorkUserReviewSection(
                  listenStatus: review.listenStatus,
                  userRating: review.userRating,
                  reviewText: review.reviewText,
                  translate: i18n.tr,
                  onStatusChanged: (status) => applyDraft((
                    listenStatus: status,
                    userRating: review.userRating,
                    reviewText: review.reviewText,
                  )),
                  onRatingChanged: (rating) => applyDraft((
                    listenStatus: review.listenStatus,
                    userRating: rating,
                    reviewText: review.reviewText,
                  )),
                  onOpenNoteEditor: () => unawaited(
                    _openUserReviewEditor(
                      displayTitle: displayTitle,
                      displayRj: displayRj,
                      current: review,
                      activeRemote: remote,
                    ),
                  ),
                  wrapCopyableNote: (context, note, child) => ElementActionMenu(
                    value: note,
                    onCopy: () => _copyText(context, note),
                    child: child,
                  ),
                );
              },
            ),
        ],
      );

      List<Widget> buildDirectorySlivers({
        required double leftPad,
        required double rightPad,
      }) => [
        if (isLoading)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              10 + leftPad,
              4,
              (defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 8.0) +
                  rightPad,
              4,
            ),
            sliver: SliverLayoutBuilder(
              builder: (context, constraints) => SliverToBoxAdapter(
                child: SizedBox(
                  key: _loadingSkeletonKey,
                  child: _directorySkeleton(
                    constraints.remainingPaintExtent - 4 - bottomInset,
                  ),
                ),
              ),
            ),
          )
        else
          SliverFadeTransition(
            key: const ValueKey('work_detail_entries_fade'),
            opacity: MediaQuery.disableAnimationsOf(context)
                ? const AlwaysStoppedAnimation(1)
                : _directoryOpacity,
            sliver: SliverHorizontalSlideSwitcher(
              progress: _directorySlideProgress,
              direction: _directorySlideDirection,
              currentKey: ValueKey<String>(
                'work_detail_dir:${_currentPathSegments.join('/')}',
              ),
              currentSliver: _buildDirectorySliver(
                entries: currentEntries,
                findEntryIndex: _findEntryIndex,
                hasError: _remoteLoadError != null,
                cs: cs,
                emptyFolderLabel: i18n.tr('empty_folder'),
                entryMenus: entryMenus,
                moreLabel: moreLabel,
                unknownSizeLabel: unknownSizeLabel,
                interactive: true,
                contentLeftInset: leftPad,
                contentRightInset: rightPad,
              ),
              outgoingKey: _outgoingDirectory == null
                  ? null
                  : ValueKey<String>(
                      'work_detail_dir:${_outgoingDirectory!.pathKey}',
                    ),
              outgoingSliver: _outgoingDirectory == null
                  ? null
                  : _buildDirectorySliver(
                      entries: _outgoingDirectory!.entries,
                      findEntryIndex: _outgoingDirectory!.findEntryIndex,
                      hasError: _outgoingDirectory!.hasError,
                      cs: cs,
                      emptyFolderLabel: i18n.tr('empty_folder'),
                      entryMenus: entryMenus,
                      moreLabel: moreLabel,
                      unknownSizeLabel: unknownSizeLabel,
                      interactive: false,
                      contentLeftInset: leftPad,
                      contentRightInset: rightPad,
                    ),
              incomingOpacity: _directoryIncomingOpacity,
              outgoingOpacity: _directoryOutgoingOpacity,
            ),
          ),
        if (bottomInset > 0)
          SliverToBoxAdapter(
            child: SizedBox(
              key: const ValueKey<String>('work_detail_playback_inset'),
              height: bottomInset,
            ),
          ),
      ];

      if (wideFullscreen) {
        _coverCollapseExtent = 0.0;
        final headerClearance = AppPageHeaderMetrics.contentTopInset(context);
        final rightScrollable = ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: CustomScrollView(
            controller: _scrollController,
            physics: isLoading ? const NeverScrollableScrollPhysics() : null,
            slivers: [
              SliverToBoxAdapter(
                child: SizedBox(height: headerClearance + breadcrumbBarHeight),
              ),
              ...buildDirectorySlivers(leftPad: 6, rightPad: 0),
            ],
          ),
        );
        final rightPane = Stack(
          key: _pageStackKey,
          children: [
            if (defaultTargetPlatform == TargetPlatform.windows)
              DragOnlyScrollbar(
                key: const ValueKey('work_detail_scrollbar'),
                controller: _scrollController,
                padding: EdgeInsets.only(
                  top: headerClearance + breadcrumbBarHeight,
                  bottom: bottomInset,
                ),
                child: rightScrollable,
              )
            else
              rightScrollable,
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: headerClearance + breadcrumbBarHeight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: cs.surface,
                  border: Border(
                    bottom: BorderSide(color: appOverlayBorderColor(cs, tokens)),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, headerClearance, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: WorkDetailBreadcrumbs(
                      segments: List.of(_currentPathSegments),
                      entryCount: currentEntries.length,
                      i18n: i18n,
                      onNavigate: _navigateToBreadcrumbIndex,
                    ),
                  ),
                ),
              ),
            ),
            if (!isLoading &&
                _departingSkeletonRect != null &&
                !_directoryFade.isCompleted &&
                !MediaQuery.disableAnimationsOf(context))
              Positioned.fromRect(
                rect: _departingSkeletonRect!,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: 0,
                    maxWidth: _departingSkeletonRect!.width,
                    minHeight: 0,
                    maxHeight: double.infinity,
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: FadeTransition(
                          opacity: ReverseAnimation(_directoryOpacity),
                          child: _directorySkeleton(
                            _departingSkeletonRect!.height,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );

        return Padding(
          key: const ValueKey<String>('work_detail_two_column_layout'),
          padding: EdgeInsets.only(
            left: contentLeftInset,
            right: contentRightInset,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: leftRailWidth,
                child: SingleChildScrollView(
                  key: const ValueKey<String>('work_detail_summary_rail'),
                  padding: EdgeInsets.fromLTRB(
                    0,
                    headerClearance,
                    0,
                    bottomInset + 20,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      effectiveHeaderDelegate.buildStaticSummaryHeader(context),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                        child: buildSummaryDetails(wrapMetadata: true),
                      ),
                    ],
                  ),
                ).withWindowsSmoothScroll(),
              ),
              Padding(
                padding: EdgeInsets.only(top: headerClearance),
                child: VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: appOverlayBorderColor(cs, tokens),
                ),
              ),
              Expanded(child: rightPane),
            ],
          ),
        );
      }

      final body = Stack(
        key: _pageStackKey,
        children: [
          ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(scrollbars: false),
            child: CustomScrollView(
              controller: _scrollController,
              physics: isLoading ? const NeverScrollableScrollPhysics() : null,
              slivers: [
                // 1. Collapsible Sticky Header
                SliverPersistentHeader(
                  pinned: true,
                  delegate: effectiveHeaderDelegate,
                ),

                // 2. Collapsible Details: Voice Actors, Tags, and Review
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16 + contentLeftInset,
                      4,
                      16 + contentRightInset,
                      0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        buildSummaryDetails(wrapMetadata: false),
                        const SizedBox(height: 4),
                        Divider(
                          height: 1,
                          color: appOverlayBorderColor(cs, tokens),
                        ),
                        if (_currentPathSegments.isEmpty)
                          SizedBox(
                            height: breadcrumbBarHeight,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: WorkDetailBreadcrumbs(
                                segments: List.of(_currentPathSegments),
                                entryCount: currentEntries.length,
                                i18n: i18n,
                                onNavigate: _navigateToBreadcrumbIndex,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                if (_currentPathSegments.isNotEmpty)
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _WorkDetailBreadcrumbsHeaderDelegate(
                      segments: List<String>.unmodifiable(_currentPathSegments),
                      entryCount: currentEntries.length,
                      i18n: i18n,
                      language: i18n.language,
                      surfaceColor: cs.surface,
                      borderColor: appOverlayBorderColor(cs, tokens),
                      height: breadcrumbBarHeight,
                      leftInset: contentLeftInset,
                      rightInset: contentRightInset,
                      onNavigate: _navigateToBreadcrumbIndex,
                    ),
                  ),

                // 4. Directory File Tree List
                ...buildDirectorySlivers(
                  leftPad: contentLeftInset,
                  rightPad: contentRightInset,
                ),
              ],
            ),
          ),
          if (!isLoading &&
              _departingSkeletonRect != null &&
              !_directoryFade.isCompleted &&
              !MediaQuery.disableAnimationsOf(context))
            Positioned.fromRect(
              rect: _departingSkeletonRect!,
              child: ClipRect(
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: 0,
                  maxWidth: _departingSkeletonRect!.width,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: FadeTransition(
                        opacity: ReverseAnimation(_directoryOpacity),
                        child: _directorySkeleton(
                          _departingSkeletonRect!.height,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
      if (defaultTargetPlatform != TargetPlatform.windows) return body;
      return DragOnlyScrollbar(
        key: const ValueKey('work_detail_scrollbar'),
        controller: _scrollController,
        padding: EdgeInsets.only(
          top:
              topSafeArea +
              coverMinHeight +
              rjBarHeight +
              (_currentPathSegments.isNotEmpty ? breadcrumbBarHeight : 0.0),
          bottom: bottomInset,
        ),
        child: body,
      );
    }

    return PopScope<void>(
      canPop: _currentPathSegments.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _currentPathSegments.isNotEmpty) {
          _navigateToBreadcrumbIndex(_currentPathSegments.length - 2);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: ScrollActivityGate(
          onMetricsChanged: ref
              .read(libraryCoverUiControllerProvider)
              .viewportChanged,
          child: PageHeaderInset(
            topInset: AppPageHeaderMetrics.contentTopInset(context),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wideFullscreen = constraints.maxWidth >= 640.0;
                final twoColumnBandMaxWidth =
                    tokens.readableContentMaxWidth + 160.0;
                final centeredInset = wideFullscreen
                    ? math.max(
                        0.0,
                        (constraints.maxWidth - twoColumnBandMaxWidth) / 2,
                      )
                    : 0.0;
                final headerLeftInset = math.max(leftSafeArea, centeredInset);
                final headerRightInset = math.max(rightSafeArea, centeredInset);
                return Stack(
                  children: [
                    AppPageContentTransition(
                      backgroundColor: cs.surface,
                      child: Consumer(
                        builder: (context, ref, _) => buildBody(
                          context,
                          ref,
                          constraints.maxWidth,
                          constraints.maxHeight,
                        ),
                      ),
                    ),
                    if (_remoteLoadError case final error?)
                      AppOperationFeedback(
                        key: const ValueKey('work_detail_directory_error'),
                        message: widget.isLocal
                            ? i18n.tr('operation_failed_retry')
                            : (remote ?? _activeRemoteWork!)
                                  .directoryErrorLabel(i18n, error),
                        actionLabel: i18n.tr('retry'),
                        onAction: () {
                          if (widget.isLocal) {
                            unawaited(_loadLocalData(refresh: true));
                          } else if (_remoteDirectory
                                  is BrowsableWorkDirectory &&
                              _currentPathSegments.isNotEmpty) {
                            setState(() => _remoteLoadError = null);
                            unawaited(_prepareDirectory());
                          } else {
                            unawaited(_loadRemoteData(forceRefresh: true));
                          }
                        },
                      ),
                    Positioned(
                      top: 0,
                      left: headerLeftInset,
                      right: headerRightInset,
                      child: TopPageHeader(
                        key: const ValueKey('work_detail_page_header'),
                        showFadeMask: false,
                        titleWidget: const SizedBox.shrink(),
                        leading: AppOverlayIconButton(
                          buttonKey: const ValueKey<String>(
                            'work_detail_back_button',
                          ),
                          icon: const Icon(Icons.chevron_left_rounded),
                          onPressed: () => Navigator.of(context).maybePop(),
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).backButtonTooltip,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (remote != null &&
                                remote is! OnlineCatalogWorkDetail &&
                                remote is! LibrarySourceWorkDetail) ...[
                              AppOverlayIconButton(
                                buttonKey: const ValueKey<String>(
                                  'asmr_work_detail_download',
                                ),
                                onPressed: () => remote.download(context),
                                tooltip: i18n.tr('download'),
                                icon: const Icon(
                                  Icons.download_rounded,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.tight),
                            ],
                            if (remote is! LibrarySourceWorkDetail &&
                                (remote?.supportsEditInfo ?? false)) ...[
                              AppOverlayIconButton(
                                buttonKey: const ValueKey<String>(
                                  'work_detail_edit',
                                ),
                                onPressed: () =>
                                    unawaited(_handleRemoteEdit(remote!)),
                                tooltip: i18n.tr('edit'),
                                icon: const Icon(Icons.edit_rounded, size: 20),
                              ),
                              const SizedBox(width: AppSpacing.tight),
                            ] else if (remote != null &&
                                remote is! LibrarySourceWorkDetail) ...[
                              Semantics(
                                toggled: _showDlsiteMetadata,
                                child: AppOverlayIconButton(
                                  buttonKey: const ValueKey(
                                    'work_detail_dlsite',
                                  ),
                                  onPressed:
                                      _loadingDlsiteMetadata || !hasDlsiteRj
                                      ? null
                                      : _toggleDlsiteMetadata,
                                  tooltip: i18n.tr(dlsiteTooltip),
                                  icon: _loadingDlsiteMetadata
                                      ? Builder(
                                          builder: (context) => SizedBox.square(
                                            dimension: 20,
                                            child: CircularProgressIndicator(
                                              key: const ValueKey(
                                                'work_detail_dlsite_loading',
                                              ),
                                              strokeWidth: 2,
                                              color: IconTheme.of(
                                                context,
                                              ).color,
                                            ),
                                          ),
                                        )
                                      : _showDlsiteMetadata
                                      ? const Icon(
                                          Icons.undo_rounded,
                                          key: ValueKey(
                                            'work_detail_dlsite_revert',
                                          ),
                                          size: 20,
                                        )
                                      : Builder(
                                          builder: (context) => Text(
                                            'DL',
                                            textScaler: TextScaler.noScaling,
                                            style: TextStyle(
                                              color: IconTheme.of(
                                                context,
                                              ).color,
                                              fontSize: 15,
                                              fontWeight: FontWeight.bold,
                                              shadows: AppOverlayIconButton
                                                  .iconShadows,
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.tight),
                            ],
                            const WorkPageTranslationButton(overlay: true),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  void _copyMetadata(String value) => _copyText(context, value);

  Widget _buildCoverWidget(
    BuildContext context,
    WidgetRef ref,
    String? coverPath,
  ) {
    final String? trimmedCover = coverPath?.trim();
    final bool hasValidCover = trimmedCover != null && trimmedCover.isNotEmpty;
    final bool isRemoteCover =
        hasValidCover &&
        (trimmedCover.startsWith('http://') ||
            trimmedCover.startsWith('https://') ||
            !widget.isLocal);

    final coverResolution = ref.watch(coverImageResolutionProvider);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final logicalCoverWidth = math.min(
      viewportWidth > 0 ? viewportWidth : 400.0,
      AppDesignTokens.of(context).readableContentMaxWidth,
    );
    final headerCacheWidth = coverThumbnailCacheWidth(
      logicalWidth: logicalCoverWidth,
      devicePixelRatio: dpr,
      resolution: coverResolution,
    );

    if (isRemoteCover) {
      final remoteUrl = trimmedCover;
      final library = ref.read(libraryFacadeProvider);
      final cache = library.coverArtworkCacheService;
      final coverUi = ref.read(libraryCoverUiControllerProvider);
      final alternateUrls = <String>[
        for (final url in [...?_activeRemoteWork?.alternateCoverUrls])
          if (url != null && url.trim().isNotEmpty && url.trim() != remoteUrl)
            url.trim(),
      ];
      String? resolvePreviewPath() {
        for (final url in alternateUrls) {
          final preview = library.resolvedCoverPathForRemoteCover(url);
          if (preview != null) return preview;
        }
        return null;
      }

      return _WorkCoverScopesBuilder(
        cache: cache,
        scopes: <String>[remoteUrl, ...alternateUrls],
        builder: (context, revisionToken) {
          final resolved = library.resolvedCoverPathForRemoteCover(remoteUrl);
          final previewPath = resolvePreviewPath();
          final coverRevision = resolved != null
              ? null
              : (cache.revisionForScope(remoteUrl), revisionToken);
          Widget coverPlaceholder(BuildContext context) {
            if (previewPath == null) return const CoverFallbackArtwork();
            // List thumbnails and main covers can be different URLs. Reuse the
            // list's decoded pixels while the main image downloads and decodes.
            return LocalCoverImage(
              path: previewPath,
              cacheWidth: coverThumbnailCacheWidth(
                logicalWidth:
                    LibraryLikeCardMetrics.coverHeight *
                    LibraryLikeCardMetrics.coverAspectRatio,
                devicePixelRatio: dpr,
                resolution: coverResolution,
              ),
              useDefaultCacheWidth: false,
              deferLoadDuringInteraction: true,
              fit: BoxFit.cover,
              alignment: const Alignment(0, -0.25),
            );
          }

          final requestKey = (remoteUrl, resolved, coverRevision);
          if (_coverRequestKey != requestKey) {
            _coverRequestKey = requestKey;
            _coverFuture = resolved != null
                ? Future.value(resolved)
                : coverUi.deferredRemoteCover(remoteUrl, context: context);
          }
          return AsyncRemoteCoverImage(
            deferLoadDuringInteraction: true,
            onImageError: cache.reportArtworkReadFailure,
            url: remoteUrl,
            future: _coverFuture!,
            initialPath: resolved,
            retryFutureBuilder: () =>
                coverUi.deferredRemoteCover(remoteUrl, context: context),
            retryDelay: const Duration(seconds: 3),
            maxRetryAttempts: 3,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.25),
            cacheWidth: headerCacheWidth,
            loadingBuilder: (context) =>
                CoverLoadingArtwork(placeholder: coverPlaceholder(context)),
            fallbackBuilder: coverPlaceholder,
          );
        },
      );
    } else if (widget.isLocal && _indexedWork != null) {
      return AsyncLocalCoverImage(
        future: SynchronousFuture<String?>(coverPath),
        initialPath: coverPath,
        requestKey: (_indexedWork!.target, _indexedWork!.generation, coverPath),
        cacheWidth: headerCacheWidth,
        useDefaultCacheWidth: false,
        fit: BoxFit.cover,
        alignment: const Alignment(0, -0.25),
      );
    } else if (widget.isLocal) {
      final library = ref.read(libraryFacadeProvider);
      final cache = library.coverArtworkCacheService;
      final targetPath = _localTarget!.targetPath;
      return _WorkCoverScopesBuilder(
        cache: cache,
        scopes: <String>[targetPath],
        builder: (context, revisionToken) {
          final resolved =
              library.resolvedCoverPathForFolder(targetPath) ?? coverPath;
          final coverRevision = resolved != null
              ? null
              : (cache.revisionForScope(targetPath), revisionToken);
          final requestKey = (_localTarget, resolved, coverRevision);
          if (_coverRequestKey != requestKey) {
            _coverRequestKey = requestKey;
            _coverFuture = Future.value(resolved);
          }
          Future<String?> retryCover() async {
            // The initial discovery still owns this lookup, including results
            // waiting behind navigation. Do not start a second discovery.
            if (_loadingLocal) return _localManualCover;
            final request = _localLoadRequest;
            final path = await ref
                .read(libraryCoverUiControllerProvider)
                .deferredFolderCover(
                  _localTarget!.targetPath,
                  context: context,
                );
            if (mounted &&
                request == _localLoadRequest &&
                _localManualCover != path) {
              _publishDataUpdate(
                () => _localManualCover = path,
                request: request,
              );
            }
            return path;
          }

          return AsyncLocalCoverImage(
            deferLoadDuringInteraction: true,
            onImageError: cache.reportArtworkReadFailure,
            future: _coverFuture!,
            requestKey: resolved,
            initialPath: resolved,
            retryFutureBuilder: retryCover,
            cacheWidth: headerCacheWidth,
            useDefaultCacheWidth: false,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.25),
          );
        },
      );
    } else {
      return const LocalCoverImage(
        fit: BoxFit.cover,
        alignment: Alignment(0, -0.25),
      );
    }
  }

  void _copyText(BuildContext context, String rawValue) {
    final value = rawValue.trim();
    if (value.isEmpty) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    unawaited(() async {
      try {
        await Clipboard.setData(ClipboardData(text: value));
        if (!context.mounted) return;
        unawaited(
          AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
        );
        showAppSnackBar(
          context,
          i18n.tr('copied_to_clipboard', {'value': value}),
          icon: Icons.content_copy_rounded,
        );
      } catch (error, stackTrace) {
        AppLogService.warning(
          'work_detail_clipboard_copy_failed',
          error: error,
          stackTrace: stackTrace,
        );
        if (!context.mounted) return;
        showAppSnackBar(
          context,
          i18n.tr('operation_failed_retry'),
          tone: AppFeedbackTone.warning,
        );
      }
    }());
  }
}

class _WorkDetailBreadcrumbsHeaderDelegate
    extends SliverPersistentHeaderDelegate {
  const _WorkDetailBreadcrumbsHeaderDelegate({
    required this.segments,
    required this.entryCount,
    required this.i18n,
    required this.language,
    required this.surfaceColor,
    required this.borderColor,
    required this.height,
    required this.onNavigate,
    this.leftInset = 0,
    this.rightInset = 0,
  });

  final List<String> segments;
  final int entryCount;
  final AppLanguageProvider i18n;
  final AppLanguage language;
  final Color surfaceColor;
  final Color borderColor;
  final double height;
  final ValueChanged<int> onNavigate;
  final double leftInset;
  final double rightInset;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return DecoratedBox(
      key: const ValueKey<String>('work_detail_pinned_breadcrumbs'),
      decoration: BoxDecoration(
        color: surfaceColor,
        border: Border(
          bottom: BorderSide(
            color: overlapsContent ? borderColor : Colors.transparent,
            width: 0.8,
          ),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16 + leftInset, 0, 16 + rightInset, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: WorkDetailBreadcrumbs(
            segments: segments,
            entryCount: entryCount,
            i18n: i18n,
            onNavigate: onNavigate,
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(
    covariant _WorkDetailBreadcrumbsHeaderDelegate oldDelegate,
  ) =>
      !listEquals(segments, oldDelegate.segments) ||
      entryCount != oldDelegate.entryCount ||
      language != oldDelegate.language ||
      surfaceColor != oldDelegate.surfaceColor ||
      borderColor != oldDelegate.borderColor ||
      height != oldDelegate.height ||
      leftInset != oldDelegate.leftInset ||
      rightInset != oldDelegate.rightInset;
}

@immutable
class _HiddenRemovals {
  const _HiddenRemovals(this.keys);

  final Set<UndoableRemovalKey> keys;

  @override
  bool operator ==(Object other) =>
      other is _HiddenRemovals && setEquals(other.keys, keys);

  @override
  int get hashCode => Object.hashAllUnordered(keys);
}

class _WorkCoverScopesBuilder extends StatefulWidget {
  const _WorkCoverScopesBuilder({
    required this.cache,
    required this.scopes,
    required this.builder,
  });

  final CoverArtworkCacheService cache;
  final List<String> scopes;
  final Widget Function(BuildContext context, int revisionToken) builder;

  @override
  State<_WorkCoverScopesBuilder> createState() =>
      _WorkCoverScopesBuilderState();
}

class _WorkCoverScopesBuilderState extends State<_WorkCoverScopesBuilder> {
  final List<ValueListenable<int>> _listenables = <ValueListenable<int>>[];
  int _revisionToken = 0;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(covariant _WorkCoverScopesBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.cache, widget.cache) ||
        !listEquals(oldWidget.scopes, widget.scopes)) {
      _detach();
      _attach();
    }
  }

  void _attach() {
    for (final scope in widget.scopes) {
      final listenable = widget.cache.scopeNotifier(scope);
      listenable.addListener(_onScopeChanged);
      _listenables.add(listenable);
    }
  }

  void _detach() {
    for (final listenable in _listenables) {
      listenable.removeListener(_onScopeChanged);
    }
    _listenables.clear();
  }

  void _onScopeChanged() {
    if (!mounted) return;
    setState(() => _revisionToken++);
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _revisionToken);
}
