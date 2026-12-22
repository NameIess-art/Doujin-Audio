import '../../../core/widgets/app_entry_ink_well.dart';
import 'dlsite_metadata_review_form.dart';
import 'dlsite_metadata_review_loading.dart';
import 'dlsite_metadata_review_navigation.dart';
import 'library_providers.dart';
import '../../settings/presentation/settings_providers.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/time_text_formatters.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/confirm_action_dialog.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/top_page_header.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../application/audio_detail_repository.dart';
import '../application/dlsite_metadata_query.dart';
import '../application/library_entry_editor_service.dart';
import 'folder_cover_selector.dart';

enum DlsiteMetadataReviewOutcome { applied, confirmed, skipped }

typedef RemoteMetadataEditSaver =
    Future<AudioDetail> Function(
      AudioDetail current,
      DlsiteMetadata edited, {
      required String folderName,
      required bool preserveDuration,
    });

typedef RemoteMetadataCandidateApplier =
    Future<AudioDetail> Function(
      AudioDetail current,
      DlsiteMetadata metadata, {
      required bool saveCover,
    });

class DlsiteMetadataReviewResult {
  const DlsiteMetadataReviewResult.applied(this.detail, this.saveCover)
    : outcome = DlsiteMetadataReviewOutcome.applied,
      metadata = null;

  const DlsiteMetadataReviewResult.confirmed(this.metadata, this.saveCover)
    : outcome = DlsiteMetadataReviewOutcome.confirmed,
      detail = null;

  const DlsiteMetadataReviewResult.skipped([this.saveCover])
    : outcome = DlsiteMetadataReviewOutcome.skipped,
      detail = null,
      metadata = null;

  final DlsiteMetadataReviewOutcome outcome;
  final AudioDetail? detail;
  final DlsiteMetadata? metadata;
  final bool? saveCover;

  bool get isApplied => outcome == DlsiteMetadataReviewOutcome.applied;
  bool get isConfirmed => outcome == DlsiteMetadataReviewOutcome.confirmed;
}

class DlsiteMetadataReviewPage extends ConsumerStatefulWidget {
  const DlsiteMetadataReviewPage({
    super.key,
    required this.detail,
    this.rjCode,
    this.searchTitles = const <String>[],
    this.batchIndex,
    this.batchTotal,
    this.allowSkip = false,
    this.missingOnly = false,
    this.initialSaveCover = true,
    this.initialCandidates,
    this.canNavigatePrevious = false,
    this.canNavigateNext = false,
    this.onBatchNavigate,
    this.onBatchExclude,
    this.onCompleted,
    this.editing = false,
    this.remoteSaveEdits,
    this.remoteApplyMetadata,
    this.remoteInitialCoverUrl,
    this.allowRename = true,
  }) : assert(
         editing ||
             initialCandidates != null ||
             rjCode != null ||
             searchTitles.length > 0,
       );

  const DlsiteMetadataReviewPage.edit({
    super.key,
    required this.detail,
    this.remoteSaveEdits,
    this.remoteApplyMetadata,
    this.remoteInitialCoverUrl,
    this.allowRename = true,
  }) : rjCode = null,
       searchTitles = const <String>[],
       batchIndex = null,
       batchTotal = null,
       allowSkip = false,
       missingOnly = false,
       initialSaveCover = false,
       initialCandidates = null,
       canNavigatePrevious = false,
       canNavigateNext = false,
       onBatchNavigate = null,
       onBatchExclude = null,
       onCompleted = null,
       editing = true;

  final AudioDetail detail;
  final String? rjCode;
  final List<String> searchTitles;
  final int? batchIndex;
  final int? batchTotal;
  final bool allowSkip;
  final bool missingOnly;
  final bool initialSaveCover;
  final List<DlsiteMetadata>? initialCandidates;
  final bool canNavigatePrevious;
  final bool canNavigateNext;
  final ValueChanged<int>? onBatchNavigate;
  final VoidCallback? onBatchExclude;
  final ValueChanged<DlsiteMetadataReviewResult>? onCompleted;
  final bool editing;
  final RemoteMetadataEditSaver? remoteSaveEdits;
  final RemoteMetadataCandidateApplier? remoteApplyMetadata;
  final String? remoteInitialCoverUrl;
  final bool allowRename;

  @override
  ConsumerState<DlsiteMetadataReviewPage> createState() =>
      _DlsiteMetadataReviewPageState();
}

class _DlsiteMetadataReviewPageState
    extends ConsumerState<DlsiteMetadataReviewPage> {
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _folderNameFieldKey = GlobalKey();
  final GlobalKey _releaseDateFieldKey = GlobalKey();
  final GlobalKey _durationFieldKey = GlobalKey();
  final GlobalKey _ratingFieldKey = GlobalKey();
  final ScrollController _scrollController = WindowsSmoothScrollController();
  double _headerHeight = 0;
  bool _headerMeasurementScheduled = false;
  Object? _lastHeaderLayoutKey;
  double _bottomActionsHeight = 46.0;
  double? _pendingBottomActionsHeight;
  bool _bottomActionsMeasurementScheduled = false;
  final _titleController = TextEditingController();
  final _folderNameController = TextEditingController();
  final _rjDigitsController = TextEditingController();
  final _circleController = TextEditingController();
  final _voiceActorsController = TextEditingController();
  final _tagsController = TextEditingController();
  final _releaseDateController = TextEditingController();
  final _durationController = TextEditingController();
  final _ratingController = TextEditingController();

  DlsiteMetadata? _metadata;
  AudioDetail? _editingDetail;
  AudioDetail? _fetchedAppliedDetail;
  int _coverRefreshVersion = 0;
  List<DlsiteMetadata> _candidates = const <DlsiteMetadata>[];
  int _candidateIndex = 0;
  Object? _error;
  bool _loading = true;
  bool _saving = false;
  bool _saveCover = true;
  bool _durationEdited = false;
  bool _dirty = false;
  bool _updatingFields = false;
  bool _confirmingDiscard = false;
  bool _validate = false;
  List<String> _initialFields = const [];
  bool _initialSaveCover = false;

  List<TextEditingController> get _fields => [
    _folderNameController,
    _rjDigitsController,
    _titleController,
    _circleController,
    _voiceActorsController,
    _tagsController,
    _releaseDateController,
    _durationController,
    _ratingController,
  ];

  void _rememberDraft() {
    _initialFields = _fields.map((field) => field.text).toList();
    _initialSaveCover = _saveCover;
    _dirty = false;
    _validate = false;
  }

  void _onDraftChanged() {
    if (_updatingFields) return;
    final dirty =
        _saveCover != _initialSaveCover ||
        !listEquals(
          _initialFields,
          _fields.map((field) => field.text).toList(),
        );
    if (_dirty != dirty || _validate) setState(() => _dirty = dirty);
  }

  Future<bool> _confirmDiscard() async {
    if (_saving || _confirmingDiscard) return false;
    if (!_dirty) return true;
    _confirmingDiscard = true;
    try {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final discard = await showConfirmActionDialog(
        context: context,
        title: i18n.tr('metadata_unsaved_title'),
        message: i18n.tr('metadata_unsaved_message'),
        cancelLabel: i18n.tr('cancel'),
        confirmLabel: i18n.tr('discard_changes'),
      );
      return mounted && discard && readAppRoute(context)?.isCurrent != false;
    } finally {
      _confirmingDiscard = false;
    }
  }

  Future<void> _requestClose() async {
    if (await _confirmDiscard() && mounted) {
      final applied = _fetchedAppliedDetail;
      Navigator.of(context).pop(
        applied == null
            ? null
            : DlsiteMetadataReviewResult.applied(applied, false),
      );
    }
  }

  Future<void> _changeCandidate(int index) async {
    if (await _confirmDiscard() && mounted) _showCandidate(index);
  }

  int _durationCalculationGeneration = 0;

  UiOperationScope get _operationScope => UiOperationScope.metadataReview(
    '${widget.detail.target.targetType.dbValue}|${widget.detail.target.targetPath}',
  );

  @override
  void initState() {
    super.initState();
    if (widget.editing) {
      _initializeEditor();
    } else if (widget.initialCandidates != null) {
      _initializeWithCandidates(widget.initialCandidates!);
    } else {
      unawaited(_fetch());
    }
    _rememberDraft();
    for (final field in _fields) {
      field.addListener(_onDraftChanged);
    }
  }

  @override
  void didUpdateWidget(DlsiteMetadataReviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final workChanged =
        widget.detail.target != oldWidget.detail.target ||
        widget.detail != oldWidget.detail ||
        widget.batchIndex != oldWidget.batchIndex ||
        widget.rjCode != oldWidget.rjCode ||
        !listEquals(widget.initialCandidates, oldWidget.initialCandidates) ||
        !listEquals(widget.searchTitles, oldWidget.searchTitles);

    if (workChanged) {
      _saving = false;
      if (widget.editing) {
        _initializeEditor();
      } else if (widget.initialCandidates != null) {
        setState(() {
          _initializeWithCandidates(widget.initialCandidates!);
        });
      } else {
        unawaited(_fetch());
      }
      _rememberDraft();
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_durationCommitKey);
    for (final field in _fields) {
      field.removeListener(_onDraftChanged);
    }
    _scrollController.dispose();
    _titleController.dispose();
    _folderNameController.dispose();
    _rjDigitsController.dispose();
    _circleController.dispose();
    _voiceActorsController.dispose();
    _tagsController.dispose();
    _releaseDateController.dispose();
    _durationController.dispose();
    _ratingController.dispose();
    super.dispose();
  }

  void _initializeWithCandidates(List<DlsiteMetadata> candidates) {
    _candidates = candidates;
    _candidateIndex = 0;
    _error = null;
    _editingDetail = null;
    _saving = false;
    if (candidates.isNotEmpty) {
      final metadata = candidates[0];
      _populateFields(metadata);
      _metadata = metadata;
      _loading = false;
      _saveCover =
          widget.initialSaveCover &&
          widget.detail.target.isLibraryRootFolder &&
          metadata.coverUrl != null;
    } else {
      _metadata = null;
      _loading = false;
    }
    _rememberDraft();
  }

  void _initializeEditor() {
    UiInteractionCoordinator.instance.cancelCommit(_durationCommitKey);
    _durationController.removeListener(_markDurationEdited);
    final detail = widget.detail;
    final metadata = DlsiteMetadata(
      rjCode: detail.rjCode,
      workTitle: detail.workTitle,
      circleName: detail.circleName,
      voiceActors: detail.voiceActors,
      tags: detail.tags,
      releaseDate: detail.releaseDate,
      duration: detail.duration,
      salesCount: detail.salesCount,
      rating: detail.rating,
    );
    _folderNameController.text = PathDisplay.fileName(
      detail.target.targetPath,
      withoutExtension: !detail.target.isLibraryRootFolder,
    );
    _populateFields(metadata);
    _metadata = metadata;
    _editingDetail = detail;
    _fetchedAppliedDetail = null;
    _coverRefreshVersion = 0;
    _candidates = <DlsiteMetadata>[metadata];
    _loading = false;
    _saveCover = false;
    _durationEdited = false;
    _durationController.addListener(_markDurationEdited);
    _rememberDraft();
    final generation = ++_durationCalculationGeneration;
    if (detail.duration == null && widget.remoteSaveEdits == null) {
      UiInteractionCoordinator.instance.scheduleCommit(
        key: _durationCommitKey,
        commit: () {
          if (mounted) {
            unawaited(_completeEditorDuration(detail.target, generation));
          }
        },
      );
    }
  }

  String get _durationCommitKey =>
      'metadata_editor_${identityHashCode(this)}_duration';

  void _markDurationEdited() => _durationEdited = true;

  Future<void> _completeEditorDuration(
    AudioDetailTarget target,
    int generation,
  ) async {
    try {
      final library = ref.read(libraryFacadeProvider);
      final route = readAppRoute(context);
      bool shouldCancel() =>
          !mounted ||
          route?.isActive == false ||
          generation != _durationCalculationGeneration;
      await library.calculateMissingLibraryDuration(
        target.targetPath,
        shouldCancel: shouldCancel,
      );
      if (shouldCancel() ||
          (_editingDetail ?? widget.detail).target != target ||
          _saving ||
          _durationEdited ||
          _durationController.text.trim().isNotEmpty) {
        return;
      }
      final duration = library.resolvedAudioDetail(target)?.duration;
      if (duration == null) return;
      _durationController.removeListener(_markDurationEdited);
      _initialFields[7] = formatDurationHms(duration);
      _durationController.text = _initialFields[7];
      _durationController.addListener(_markDurationEdited);
      setState(() {
        _editingDetail = (_editingDetail ?? widget.detail).copyWith(
          duration: duration,
        );
      });
    } catch (error, stackTrace) {
      AppLogService.warning(
        'audio_detail_editor_duration_calculation_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _fetch({bool forceRefresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _metadata = null;
      _candidates = const <DlsiteMetadata>[];
      _candidateIndex = 0;
    });
    final initialCandidates = widget.initialCandidates;
    if (initialCandidates != null) {
      _showCandidate(0, initialCandidates);
      return;
    }
    try {
      final candidates = await ref
          .read(uiOperationServiceProvider)
          .run<List<DlsiteMetadata>>(
            scope: _operationScope,
            labelKey: 'dlsite_review_title',
            task: (_) async {
              final library = ref.read(libraryFacadeProvider);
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
              final rjCode = widget.rjCode;
              return rjCode != null
                  ? <DlsiteMetadata>[
                      await library.fetchPreferredMetadata(
                        rjCode,
                        language: language,
                        forceRefresh: forceRefresh,
                      ),
                    ]
                  : library.searchPreferredMetadataByTitles(
                      widget.searchTitles,
                      language: language,
                      forceRefresh: forceRefresh,
                    );
            },
          );
      if (!mounted) return;
      _showCandidate(0, candidates);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _showCandidate(int index, [List<DlsiteMetadata>? candidates]) {
    final nextCandidates = candidates ?? _candidates;
    if (nextCandidates.isEmpty) return;
    final nextIndex = index.clamp(0, nextCandidates.length - 1).toInt();
    final metadata = nextCandidates[nextIndex];
    _populateFields(metadata);
    setState(() {
      _candidateIndex = nextIndex;
      _candidates = nextCandidates;
      _metadata = metadata;
      _loading = false;
      _saveCover =
          widget.initialSaveCover &&
          widget.detail.target.isLibraryRootFolder &&
          metadata.coverUrl != null;
      _rememberDraft();
    });
  }

  void _populateFields(DlsiteMetadata metadata) {
    _updatingFields = true;
    _rjDigitsController.text = AudioDetail.rjCodeDigits(metadata.rjCode) ?? '';
    _titleController.text = metadata.workTitle;
    _circleController.text = metadata.circleName;
    _voiceActorsController.text = metadata.voiceActors.join('\uFF0C');
    _tagsController.text = metadata.tags.join('\uFF0C');
    _releaseDateController.text = metadata.releaseDate == null
        ? ''
        : formatDateYmd(metadata.releaseDate!);
    _durationController.text = metadata.duration == null
        ? ''
        : formatDurationHms(metadata.duration!);
    _ratingController.text = formatLibraryLikeRating(metadata.rating);
    if (widget.missingOnly) {
      final detail = widget.detail;
      if (detail.workTitle.trim().isNotEmpty) {
        _titleController.text = detail.workTitle;
      }
      if (detail.circleName.trim().isNotEmpty) {
        _circleController.text = detail.circleName;
      }
      if (detail.voiceActors.isNotEmpty) {
        _voiceActorsController.text = detail.voiceActors.join('，');
      }
      if (detail.tags.isNotEmpty) _tagsController.text = detail.tags.join('，');
      if (detail.releaseDate != null) {
        _releaseDateController.text = formatDateYmd(detail.releaseDate!);
      }
      if (detail.duration != null) {
        _durationController.text = formatDurationHms(detail.duration!);
      }
      if (detail.rating != null) {
        _ratingController.text = formatLibraryLikeRating(detail.rating);
      }
    }
    _updatingFields = false;
  }

  String get _draftRjCode {
    final digits = _rjDigitsController.text;
    if (digits.isNotEmpty) return 'RJ$digits';
    final savedCode = _metadata?.rjCode.trim().toUpperCase() ?? '';
    // Preserve older values the numeric field cannot represent on unrelated edits.
    if (savedCode != 'RJ' && AudioDetail.rjCodeDigits(savedCode) == null) {
      return savedCode;
    }
    return '';
  }

  Future<void> _apply() async {
    final metadata = _metadata;
    if (metadata == null || _saving) return;
    setState(() => _validate = true);
    GlobalKey? firstInvalidFieldKey;
    if (widget.editing &&
        widget.allowRename &&
        _folderNameController.text.trim().isEmpty) {
      firstInvalidFieldKey = _folderNameFieldKey;
    } else if (metadataDateErrorKey(_releaseDateController.text) != null) {
      firstInvalidFieldKey = _releaseDateFieldKey;
    } else if (metadataDurationErrorKey(_durationController.text) != null) {
      firstInvalidFieldKey = _durationFieldKey;
    } else if (metadataRatingErrorKey(_ratingController.text) != null) {
      firstInvalidFieldKey = _ratingFieldKey;
    }
    if (firstInvalidFieldKey != null) {
      showAppSnackBar(
        context,
        ProviderScope.containerOf(context, listen: false)
            .read(appLanguageProviderInstanceProvider)
            .tr('metadata_validation_failed'),
        tone: AppFeedbackTone.warning,
      );
      final targetKey = firstInvalidFieldKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final fieldContext = targetKey.currentContext;
        if (fieldContext != null && fieldContext.mounted) {
          unawaited(
            Scrollable.ensureVisible(
              fieldContext,
              duration: const Duration(milliseconds: 220),
              alignment: 0.25,
            ),
          );
        }
      });
      return;
    }
    final edited = metadata.copyWith(
      rjCode: widget.editing
          ? _draftRjCode
          : widget.missingOnly && widget.detail.hasRjCode
          ? widget.detail.rjCode
          : metadata.rjCode,
      workTitle: _titleController.text.trim(),
      circleName: _circleController.text.trim(),
      voiceActors: AudioDetail.normalizeList(
        _voiceActorsController.text.split(RegExp(r'[,，]')),
      ),
      tags: AudioDetail.normalizeList(
        _tagsController.text.split(RegExp(r'[,，]')),
      ),
      releaseDate: parseDateYmd(_releaseDateController.text.trim()),
      duration: parseDurationCompact(_durationController.text.trim()),
      rating: _ratingController.text.trim().isEmpty
          ? null
          : double.tryParse(_ratingController.text.trim()),
    );

    if (!widget.editing && widget.onCompleted != null) {
      _finish(DlsiteMetadataReviewResult.confirmed(edited, _saveCover));
      return;
    }

    setState(() {
      _saving = true;
    });

    if (widget.editing) {
      await _saveEdits(edited);
      return;
    }
    await _applyDlsiteMetadata(edited);
  }

  void _showCurrentWarning(String key) {
    if (!mounted || readAppRoute(context)?.isCurrent != true) return;
    showAppSnackBar(
      context,
      ref.read(appLanguageProviderInstanceProvider).tr(key),
      tone: AppFeedbackTone.warning,
    );
  }

  Future<void> _runSaveFlow(Future<bool> Function() task) async {
    var popped = false;
    try {
      popped = await task();
    } on AudioDetailRenameException catch (error) {
      _showCurrentWarning(
        error.reason == 'nameConflict'
            ? 'audio_detail_rename_conflict'
            : 'audio_detail_rename_failed',
      );
    } on HttpException catch (error) {
      _showCurrentWarning(
        error.message.contains('remote_source_edit_disabled')
            ? 'remote_source_edit_disabled'
            : error.message.contains('remote_source_unauthorized')
            ? 'remote_source_auth_failed'
            : 'audio_detail_save_failed',
      );
    } catch (_) {
      _showCurrentWarning('audio_detail_save_failed');
    } finally {
      if (mounted && !popped && _saving) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _applyDlsiteMetadata(DlsiteMetadata edited) =>
      _runSaveFlow(() async {
        if (widget.remoteApplyMetadata != null) {
          final savedDetail = await ref
              .read(uiOperationServiceProvider)
              .run<AudioDetail>(
                scope: _operationScope,
                labelKey: 'audio_detail_save_failed',
                task: (_) => widget.remoteApplyMetadata!(
                  widget.detail,
                  edited,
                  saveCover: _saveCover,
                ),
              );
          if (!mounted || readAppRoute(context)?.isCurrent != true) {
            return false;
          }
          return _finish(
            DlsiteMetadataReviewResult.applied(savedDetail, _saveCover),
          );
        }

        final language = ref
            .read(settingsRepositoryProvider)
            .slice
            .state
            .dlsiteMetadataLanguage
            .resolve(ref.read(appLanguageProviderInstanceProvider).language);
        final result = await ref
            .read(uiOperationServiceProvider)
            .run<DlsiteMetadataApplyResult>(
              scope: _operationScope,
              labelKey: 'audio_detail_save_failed',
              task: (_) => ref
                  .read(libraryFacadeProvider)
                  .applyDlsiteMetadata(
                    widget.detail,
                    edited,
                    saveCover: _saveCover,
                    language: language,
                    missingOnly: widget.missingOnly,
                  ),
            );
        if (!mounted || readAppRoute(context)?.isCurrent != true) return false;
        if (result.coverFailed) {
          _showCurrentWarning('dlsite_cover_save_failed');
        }
        return _finish(
          DlsiteMetadataReviewResult.applied(result.detail, _saveCover),
        );
      });

  Future<void> _saveEdits(DlsiteMetadata edited) => _runSaveFlow(() async {
    final paths = ref.read(audioPathCoordinatorProvider);
    final library = ref.read(libraryFacadeProvider);
    final operations = ref.read(uiOperationServiceProvider);
    var detail = _editingDetail ?? widget.detail;
    var backupFailed = false;
    final folderName = _folderNameController.text.trim();
    if (widget.allowRename && folderName.isEmpty) {
      throw const FormatException('Folder name cannot be empty.');
    }
    if (widget.remoteSaveEdits != null) {
      final savedDetail = await operations.run<AudioDetail>(
        scope: _operationScope,
        labelKey: 'audio_detail_save_failed',
        task: (_) => widget.remoteSaveEdits!(
          detail,
          edited,
          folderName: folderName,
          preserveDuration: !_durationEdited,
        ),
      );
      if (!mounted) return false;
      if (readAppRoute(context)?.isCurrent == true) {
        return _finish(DlsiteMetadataReviewResult.applied(savedDetail, false));
      }
      _rememberDraft();
      return false;
    }
    if (folderName !=
        PathDisplay.fileName(
          detail.target.targetPath,
          withoutExtension: !detail.target.isLibraryRootFolder,
        )) {
      final renameResult = await paths.renameAudioDetailTargetToName(
        detail,
        folderName,
      );
      detail = renameResult.detail;
      _editingDetail = detail;
      backupFailed = renameResult.backupFailed;
    }
    final saveResult = await operations.run<AudioDetailSaveResult>(
      scope: _operationScope,
      labelKey: 'audio_detail_save_failed',
      task: (_) => library.saveAudioDetail(
        detail.copyWith(
          rjCode: edited.rjCode,
          workTitle: edited.workTitle,
          circleName: edited.circleName,
          voiceActors: edited.voiceActors,
          tags: edited.tags,
          releaseDate: edited.releaseDate,
          duration: edited.duration,
          rating: edited.rating,
        ),
        preserveExistingDuration: !_durationEdited,
      ),
    );
    if (!mounted) return false;
    if (readAppRoute(context)?.isCurrent == true) {
      if (backupFailed || saveResult.documentFailed) {
        _showCurrentWarning('audio_detail_backup_failed');
      }
      return _finish(
        DlsiteMetadataReviewResult.applied(saveResult.detail, false),
      );
    }
    _rememberDraft();
    return false;
  });

  void _handleCoverSelected(String coverPath) {
    final detail = _editingDetail ?? widget.detail;
    setState(() {
      _editingDetail = detail.copyWith(
        cardCoverPath: coverPath,
        cardCoverSelected: true,
      );
    });
    showAppSnackBar(
      context,
      ref
          .read(appLanguageProviderInstanceProvider)
          .tr('audio_detail_cover_saved'),
      tone: AppFeedbackTone.success,
    );
  }

  Future<void> _fetchInfoFromEditor() async {
    if (!widget.editing || _saving || _loading) return;
    final detail = _editingDetail ?? widget.detail;
    final draftRj = _draftRjCode;
    final draftTitle = _titleController.text.trim();
    final draftFolder = _folderNameController.text.trim();
    var query = ref
        .read(libraryFacadeProvider)
        .buildDlsiteMetadataQuery(
          detail.copyWith(rjCode: draftRj, workTitle: draftTitle),
        );
    if (query.rjCode == null && draftFolder.isNotEmpty) {
      final rjFromFolder = AudioDetail.findRjCodeInText(draftFolder);
      if (rjFromFolder != null) {
        query = DlsiteMetadataQuery(rjCode: rjFromFolder);
      } else {
        final seen = <String>{};
        query = DlsiteMetadataQuery(
          searchTitles: <String>[draftFolder, ...query.searchTitles]
              .map((value) => value.trim())
              .where((value) => value.isNotEmpty && seen.add(value))
              .toList(growable: false),
        );
      }
    }
    if (!query.hasQuery) {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      showAppSnackBar(
        context,
        i18n.tr('audio_detail_fetch_missing_query'),
        tone: AppFeedbackTone.warning,
      );
      return;
    }
    final result = await Navigator.of(context).push<DlsiteMetadataReviewResult>(
      buildAppPageRoute(
        context: context,
        child: DlsiteMetadataReviewPage(
          detail: detail,
          rjCode: query.rjCode,
          searchTitles: query.searchTitles,
          remoteApplyMetadata: widget.remoteApplyMetadata,
        ),
      ),
    );
    final applied = result?.detail;
    if (!mounted || result == null || !result.isApplied || applied == null) {
      return;
    }
    final diskFolderName = PathDisplay.fileName(
      applied.target.targetPath,
      withoutExtension: !applied.target.isLibraryRootFolder,
    );
    final preservedFolderEdit =
        draftFolder.isNotEmpty && draftFolder != diskFolderName;
    final nextMetadata = DlsiteMetadata(
      rjCode: applied.rjCode,
      workTitle: applied.workTitle,
      circleName: applied.circleName,
      voiceActors: applied.voiceActors,
      tags: applied.tags,
      releaseDate: applied.releaseDate,
      duration: applied.duration,
      salesCount: applied.salesCount,
      rating: applied.rating,
    );
    _durationController.removeListener(_markDurationEdited);
    if (!preservedFolderEdit) {
      _folderNameController.text = diskFolderName;
    }
    _populateFields(nextMetadata);
    _durationEdited = false;
    _durationController.addListener(_markDurationEdited);
    setState(() {
      _editingDetail = applied;
      _fetchedAppliedDetail = applied;
      _metadata = nextMetadata;
      _candidates = <DlsiteMetadata>[nextMetadata];
      if (result.saveCover == true) {
        _coverRefreshVersion++;
      }
      _rememberDraft();
      if (preservedFolderEdit) {
        _initialFields[0] = diskFolderName;
        _dirty = true;
      }
    });
  }

  Future<void> _skip() async {
    if (await _confirmDiscard() && mounted) {
      _finish(DlsiteMetadataReviewResult.skipped(_saveCover));
    }
  }

  Future<void> _excludeWork() async {
    if (await _confirmDiscard() && mounted) {
      _dirty = false;
      widget.onBatchExclude?.call();
    }
  }

  Future<void> _navigateWork(int offset) async {
    if (await _confirmDiscard() && mounted) {
      widget.onBatchNavigate?.call(offset);
    }
  }

  bool _finish(DlsiteMetadataReviewResult result) {
    _dirty = false;
    final onCompleted = widget.onCompleted;
    if (onCompleted != null) {
      onCompleted(result);
      return false;
    }
    if (readAppRoute(context)?.isCurrent == true) {
      Navigator.of(context).pop(result);
      return true;
    }
    return false;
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

  void _scheduleBottomActionsHeight(double height) {
    if (height <= 0) return;
    if ((height - _bottomActionsHeight).abs() <= 0.5 &&
        _pendingBottomActionsHeight == null) {
      return;
    }
    _pendingBottomActionsHeight = height;
    if (_bottomActionsMeasurementScheduled) return;
    _bottomActionsMeasurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bottomActionsMeasurementScheduled = false;
      final measured = _pendingBottomActionsHeight;
      _pendingBottomActionsHeight = null;
      if (!mounted || measured == null) return;
      if ((measured - _bottomActionsHeight).abs() > 0.5) {
        setState(() => _bottomActionsHeight = measured);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final metadata = _metadata;
    final editingDetail = _editingDetail ?? widget.detail;
    final library = ref.read(libraryFacadeProvider);
    final coverUrl = !widget.editing && widget.detail.target.isLibraryRootFolder
        ? metadata?.coverUrl
        : null;
    final coverCacheWidth = coverCacheWidthForResolution(
      ref.watch(coverImageResolutionProvider),
    );

    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final hasBatchNavigation =
        widget.onBatchNavigate != null ||
        (widget.batchIndex != null && widget.batchTotal != null);
    final shortHeight = mediaSize.height < 480;
    final bottomSafeInset = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final coverMaxHeight = math.min(
      360.0,
      math.max(180.0, mediaSize.height * 0.48),
    );
    final coverMaxWidth = math.min(
      480.0,
      coverMaxHeight * kStandardCoverAspectRatio,
    );
    final reviewTitle = widget.editing
        ? i18n.tr('audio_detail_edit_info')
        : i18n.tr('dlsite_review_title');
    final targetName = PathDisplay.fileName(widget.detail.target.targetPath);
    final hasCandidateNavigation = _candidates.length > 1 && !_loading;

    _scheduleHeaderMeasurement((
      reviewTitle,
      targetName,
      widget.batchIndex,
      widget.batchTotal,
      hasCandidateNavigation,
      mediaSize.width,
      shortHeight,
      mediaPadding.top,
      MediaQuery.textScalerOf(context),
      i18n.language,
    ));

    final defaultHeaderHeight =
        mediaPadding.top + (shortHeight ? 100.0 : 135.0);
    final effectiveHeaderHeight = _headerHeight > 0
        ? _headerHeight
        : defaultHeaderHeight;
    final listTopPadding =
        effectiveHeaderHeight + AppPageHeaderMetrics.firstContentSpacing;

    final Widget? headerTrailing = widget.editing
        ? HeaderFloatingButton(
            child: IconButton(
              key: const ValueKey<String>('audio_detail_edit_fetch_info'),
              tooltip: i18n.tr('audio_detail_fetch_info'),
              onPressed: _saving || _loading ? null : _fetchInfoFromEditor,
              icon: const Icon(Icons.cloud_download_rounded),
            ),
          )
        : hasCandidateNavigation
        ? HeaderActionPill(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                onPressed: _candidateIndex <= 0 || _saving
                    ? null
                    : () => _changeCandidate(_candidateIndex - 1),
                tooltip: i18n.tr('previous'),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Text(
                '${_candidateIndex + 1} / ${_candidates.length}',
                style: Theme.of(
                  context,
                ).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                onPressed: _candidateIndex >= _candidates.length - 1 || _saving
                    ? null
                    : () => _changeCandidate(_candidateIndex + 1),
                tooltip: i18n.tr('next'),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          )
        : null;

    final page = Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: PageHeaderInset(
        topInset: listTopPadding,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxContentWidth = AppDesignTokens.of(
              context,
            ).readableContentMaxWidth;
            final centeredPadding =
                (constraints.maxWidth - maxContentWidth) / 2;
            final leftPadding = math.max(
              mediaPadding.left + 16.0,
              centeredPadding,
            );
            final rightPadding = math.max(
              mediaPadding.right + 16.0,
              centeredPadding,
            );
            final confirmLabel = i18n.tr(widget.editing ? 'save' : 'confirm');
            final hasConfirmButton = _metadata != null || _loading;
            final textScale = MediaQuery.textScalerOf(
              context,
            ).scale(1.0).clamp(1.0, 2.0);
            final hasBottomActions = hasBatchNavigation || hasConfirmButton;
            final bottomInset =
                bottomSafeInset +
                32.0 +
                (hasBottomActions ? _bottomActionsHeight : 0.0);
            return Stack(
              children: [
                Positioned.fill(
                  child: AppPageContentTransition(
                    child: PlaceholderContentTransition(
                      showPlaceholder: _loading,
                      placeholder: ClipRect(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            leftPadding,
                            listTopPadding,
                            rightPadding,
                            0,
                          ),
                          child: Stack(
                            children: [
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: MetadataReviewSkeleton(
                                  coverBounds: BoxConstraints(
                                    maxWidth: coverMaxWidth,
                                    maxHeight: coverMaxHeight,
                                  ),
                                  showCover:
                                      widget.detail.target.isLibraryRootFolder,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      content: _error != null
                          ? Padding(
                              padding: EdgeInsets.fromLTRB(
                                leftPadding,
                                listTopPadding,
                                rightPadding,
                                bottomInset,
                              ),
                              child: DlsiteReviewErrorView(
                                onRetry: () =>
                                    unawaited(_fetch(forceRefresh: true)),
                                onSkip: widget.allowSkip ? _skip : null,
                              ),
                            )
                          : ListView(
                              controller: _scrollController,
                              padding: EdgeInsets.fromLTRB(
                                leftPadding,
                                listTopPadding,
                                rightPadding,
                                bottomInset,
                              ),
                              children: [
                                if (!widget.editing &&
                                    _metadata?.dlsiteRegionRestricted ==
                                        true) ...[
                                  Builder(
                                    builder: (context) {
                                      final tokens = AppDesignTokens.of(
                                        context,
                                      );
                                      final needsBorder =
                                          tokens.highContrast ||
                                          tokens.pureBlack;
                                      return Container(
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: tokens.warningContainer,
                                          borderRadius: BorderRadius.circular(
                                            tokens.radiusControl,
                                          ),
                                          border: needsBorder
                                              ? Border.all(
                                                  color: tokens
                                                      .onWarningContainer
                                                      .withValues(alpha: 0.45),
                                                )
                                              : null,
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.info_outline_rounded,
                                              color: tokens.onWarningContainer,
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Text(
                                                i18n.tr(
                                                  'dlsite_region_restricted',
                                                ),
                                                key: const ValueKey(
                                                  'dlsite_region_restricted',
                                                ),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(
                                                      color: tokens
                                                          .onWarningContainer,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                if (widget.editing &&
                                    editingDetail.target.isLibraryRootFolder &&
                                    widget.remoteSaveEdits == null) ...[
                                  Center(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: coverMaxWidth,
                                        maxHeight: coverMaxHeight,
                                      ),
                                      child: FolderCoverSelector(
                                        key: ValueKey<String>(
                                          _coverRefreshVersion == 0
                                              ? 'metadata_edit_cover_${editingDetail.target.targetPath}'
                                              : 'metadata_edit_cover_${editingDetail.target.targetPath}_$_coverRefreshVersion',
                                        ),
                                        folderPath:
                                            editingDetail.target.targetPath,
                                        initialCoverPath: library
                                            .resolvedCoverPathForFolder(
                                              editingDetail.target.targetPath,
                                            ),
                                        compactNavigation: true,
                                        showLabel: false,
                                        onCoverSelected: _handleCoverSelected,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                ] else if (widget.editing &&
                                    widget.remoteInitialCoverUrl != null &&
                                    widget
                                        .remoteInitialCoverUrl!
                                        .isNotEmpty) ...[
                                  Center(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: coverMaxWidth,
                                        maxHeight: coverMaxHeight,
                                      ),
                                      child: CoverArtworkFrame(
                                        borderRadius: BorderRadius.circular(
                                          AppDesignTokens.of(
                                            context,
                                          ).radiusSection,
                                        ),
                                        child: AspectRatio(
                                          aspectRatio:
                                              kStandardCoverAspectRatio,
                                          child: AsyncRemoteCoverImage(
                                            url: widget.remoteInitialCoverUrl!,
                                            future: ref
                                                .read(
                                                  libraryCoverUiControllerProvider,
                                                )
                                                .deferredRemoteCover(
                                                  widget.remoteInitialCoverUrl!,
                                                ),
                                            initialPath: library
                                                .resolvedCoverPathForRemoteCover(
                                                  widget.remoteInitialCoverUrl!,
                                                ),
                                            retryFutureBuilder: () => ref
                                                .read(
                                                  libraryCoverUiControllerProvider,
                                                )
                                                .deferredRemoteCover(
                                                  widget.remoteInitialCoverUrl!,
                                                ),
                                            fit: BoxFit.cover,
                                            cacheWidth: coverCacheWidth,
                                            useDefaultCacheWidth:
                                                coverCacheWidth != null,
                                            loadingBuilder: (_) =>
                                                const CoverLoadingArtwork(
                                                  placeholder:
                                                      CoverFallbackArtwork(),
                                                ),
                                            fallbackBuilder: (_) =>
                                                const CoverFallbackArtwork(),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                ],
                                if (coverUrl != null) ...[
                                  Center(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: coverMaxWidth,
                                        maxHeight: coverMaxHeight,
                                      ),
                                      child: CoverArtworkFrame(
                                        borderRadius: BorderRadius.circular(
                                          AppDesignTokens.of(
                                            context,
                                          ).radiusSection,
                                        ),
                                        child: AspectRatio(
                                          aspectRatio:
                                              kStandardCoverAspectRatio,
                                          child: AsyncRemoteCoverImage(
                                            url: coverUrl,
                                            future: ref
                                                .read(
                                                  libraryCoverUiControllerProvider,
                                                )
                                                .deferredRemoteCover(coverUrl),
                                            initialPath: library
                                                .resolvedCoverPathForRemoteCover(
                                                  coverUrl,
                                                ),
                                            retryFutureBuilder: () => ref
                                                .read(
                                                  libraryCoverUiControllerProvider,
                                                )
                                                .deferredRemoteCover(coverUrl),
                                            fit: BoxFit.cover,
                                            cacheWidth: coverCacheWidth,
                                            useDefaultCacheWidth:
                                                coverCacheWidth != null,
                                            loadingBuilder: (_) =>
                                                const CoverLoadingArtwork(
                                                  placeholder:
                                                      CoverFallbackArtwork(),
                                                ),
                                            fallbackBuilder: (_) =>
                                                const CoverFallbackArtwork(),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Theme(
                                    data: AppEntryInkWell.entryTheme(context),
                                    child: SwitchListTile(
                                      value: _saveCover,
                                      onChanged: (value) {
                                        unawaited(
                                          AppInteractionFeedback.trigger(
                                            AppInteractionFeedbackType
                                                .selection,
                                          ),
                                        );
                                        setState(() {
                                          _saveCover = value;
                                          _onDraftChanged();
                                        });
                                      },
                                      shape: const RoundedRectangleBorder(
                                        borderRadius: AppRadius.borderMedium,
                                      ),
                                      contentPadding:
                                          AppControlMetrics.modalTilePadding,
                                      title: Text(i18n.tr('dlsite_save_cover')),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                ],
                                DlsiteMetadataReviewForm(
                                  existing: editingDetail,
                                  missingOnly: widget.missingOnly,
                                  editing: widget.editing,
                                  allowRename: widget.allowRename,
                                  validate: _validate,
                                  enabled: !_saving,
                                  isLibraryRootFolder:
                                      editingDetail.target.isLibraryRootFolder,
                                  metadata: metadata,
                                  folderNameController: _folderNameController,
                                  rjDigitsController: _rjDigitsController,
                                  titleController: _titleController,
                                  circleController: _circleController,
                                  voiceActorsController: _voiceActorsController,
                                  tagsController: _tagsController,
                                  releaseDateController: _releaseDateController,
                                  durationController: _durationController,
                                  ratingController: _ratingController,
                                  folderNameFieldKey: _folderNameFieldKey,
                                  releaseDateFieldKey: _releaseDateFieldKey,
                                  durationFieldKey: _durationFieldKey,
                                  ratingFieldKey: _ratingFieldKey,
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
                if (hasBottomActions)
                  Positioned(
                    left: leftPadding,
                    right: rightPadding,
                    bottom: 16 + bottomSafeInset,
                    height: math.max(108.0, 108.0 * textScale),
                    child: CustomMultiChildLayout(
                      delegate: _ReviewBottomActionsDelegate(
                        onOccupiedHeightChanged: _scheduleBottomActionsHeight,
                      ),
                      children: [
                        if (hasBatchNavigation)
                          LayoutId(
                            id: _ReviewBottomActionSlot.navigation,
                            child: AppPageContentTransition(
                              child: ReviewWorkNavigation(
                                skeleton: _loading,
                                batchIndex: widget.batchIndex,
                                batchTotal: widget.batchTotal,
                                canNavigatePrevious: widget.canNavigatePrevious,
                                canNavigateNext: widget.canNavigateNext,
                                saving: _saving,
                                previousLabel: i18n.tr('previous'),
                                nextLabel: i18n.tr('next'),
                                onNavigatePrevious: () => _navigateWork(-1),
                                onNavigateNext: () => _navigateWork(1),
                                skipLabel: widget.allowSkip
                                    ? i18n.tr('batch_review_skip')
                                    : null,
                                onSkip: widget.allowSkip ? _skip : null,
                                excludeLabel: widget.onBatchExclude != null
                                    ? i18n.tr('batch_review_exclude')
                                    : null,
                                onExclude: widget.onBatchExclude != null
                                    ? _excludeWork
                                    : null,
                              ),
                            ),
                          ),
                        if (hasConfirmButton)
                          LayoutId(
                            id: _ReviewBottomActionSlot.confirm,
                            child: AppPageContentTransition(
                              child: ReviewConfirmButton(
                                saving: _saving,
                                onTap: _loading ? null : _apply,
                                label: confirmLabel,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: math.max(mediaPadding.left, centeredPadding - 16),
                  right: math.max(mediaPadding.right, centeredPadding - 16),
                  child: KeyedSubtree(
                    key: const ValueKey<String>('dlsite_review_header'),
                    child: TopPageHeader(
                      key: _headerKey,
                      icon: widget.editing
                          ? Icons.edit_note_rounded
                          : Icons.rate_review_rounded,
                      leading: AppHeaderBackButton(
                        enabled: !_saving,
                        onPressed: _requestClose,
                      ),
                      title: reviewTitle,
                      trailing: headerTrailing,
                      additionalChild: Padding(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          shortHeight ? 4 : 8,
                          16,
                          0,
                        ),
                        child: HeaderFloatingSurface(
                          key: const ValueKey<String>(
                            'dlsite_review_target_name',
                          ),
                          height: null,
                          padding: EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: shortHeight ? 5 : 9,
                          ),
                          child: Text(
                            targetName,
                            maxLines: shortHeight ? 1 : 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurface,
                                  fontWeight: FontWeight.w700,
                                  height: 1.25,
                                ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    return PopScope<Object?>(
      canPop: !_dirty && !_saving && _fetchedAppliedDetail == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_requestClose());
      },
      child: page,
    );
  }
}

enum _ReviewBottomActionSlot { navigation, confirm }

class _ReviewBottomActionsDelegate extends MultiChildLayoutDelegate {
  _ReviewBottomActionsDelegate({required this.onOccupiedHeightChanged});

  final ValueChanged<double> onOccupiedHeightChanged;

  static const double _horizontalGap = 12.0;
  static const double _verticalGap = 8.0;

  @override
  void performLayout(Size size) {
    final childConstraints = BoxConstraints.loose(size);
    final navSize = hasChild(_ReviewBottomActionSlot.navigation)
        ? layoutChild(_ReviewBottomActionSlot.navigation, childConstraints)
        : null;
    final confirmSize = hasChild(_ReviewBottomActionSlot.confirm)
        ? layoutChild(_ReviewBottomActionSlot.confirm, childConstraints)
        : null;

    final stacked =
        navSize != null &&
        confirmSize != null &&
        navSize.width + _horizontalGap + confirmSize.width > size.width;
    final occupiedHeight = stacked
        ? confirmSize.height + _verticalGap + navSize.height
        : math.max(navSize?.height ?? 0.0, confirmSize?.height ?? 0.0);
    onOccupiedHeightChanged(occupiedHeight);

    if (confirmSize != null) {
      positionChild(
        _ReviewBottomActionSlot.confirm,
        Offset(size.width - confirmSize.width, size.height - confirmSize.height),
      );
    }
    if (navSize != null) {
      final navY = stacked
          ? math.max(
              0.0,
              size.height - confirmSize.height - _verticalGap - navSize.height,
            )
          : size.height - navSize.height;
      positionChild(_ReviewBottomActionSlot.navigation, Offset(0, navY));
    }
  }

  @override
  bool shouldRelayout(covariant _ReviewBottomActionsDelegate oldDelegate) =>
      false;
}
