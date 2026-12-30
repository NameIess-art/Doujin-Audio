import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/logging/app_log_service.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/playback_media_reference.dart';
import '../domain/online_subtitle_store.dart';
import '../domain/playback_track_cache.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/subtitle_parser.dart';
import '../../../core/platform/app_platform.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/persistence/app_preferences.dart';
import '../../../core/translation/text_translation_service.dart';
import '../../library/application/work_text_service.dart';
import 'subtitle_ai_engine.dart';
import 'subtitle_generation.dart';
import 'subtitle_model_store.dart';

part 'playback_online_subtitles.dart';

class SubtitleSourceChanged implements Exception {
  const SubtitleSourceChanged();
}

typedef PlaybackTrackResolver = MusicTrack? Function(String trackPath);
typedef PlaybackSubtitleLoader =
    Future<SubtitleTrack?> Function(String trackPath, MusicTrack? track);
typedef _SubtitleSource = (String?, String?, String?, String?, String?);

enum SubtitleGenerationStatus { running, completed, noMatch, cancelled, failed }

class SubtitleBatchProgress {
  const SubtitleBatchProgress({
    required this.total,
    required this.completed,
    required this.succeeded,
    required this.skipped,
    required this.failed,
    required this.currentTrackPath,
    required this.active,
  });

  final int total;
  final int completed;
  final int succeeded;
  final int skipped;
  final int failed;
  final String? currentTrackPath;
  final bool active;
}

class SubtitleGenerationJob {
  SubtitleGenerationJob({required this.trackPath, required this.kind});

  final String trackPath;
  final SubtitleDraftKind kind;
  SubtitleGenerationStatus _status = SubtitleGenerationStatus.running;
  SubtitleTaskProgress? _progress;
  String? _errorMessage;
  String? _errorMessageKey;
  bool _cancelRequested = false;
  bool _commitLocked = false;
  final Completer<void> _cancellation = Completer<void>();

  SubtitleGenerationStatus get status => _status;
  SubtitleTaskProgress? get progress => _progress;
  String? get errorMessage => _errorMessage;
  String? get errorMessageKey => _errorMessageKey;
  bool get cancellationRequested => _cancelRequested;
}

class PlaybackSubtitleService extends ChangeNotifier {
  PlaybackSubtitleService({
    required PlaybackTrackResolver trackResolver,
    OnlineSubtitleStore? onlineStore,
    PlaybackTrackCache? audioCache,
    Future<String?> Function(String, String)? downloadedAudio,
    this.downloadChanges,
    FileCachePlatformGateway? fileCacheGateway,
    void Function(String trackPath, SubtitleTrack? track)? onTrackLoaded,
    PlaybackSubtitleLoader? subtitleLoader,
    Future<Directory> Function()? subtitlesDirectoryResolver,
    Future<Directory> Function()? remoteSubtitlesDirectoryResolver,
    Map<String, Duration>? initialOffsets,
    SubtitleAiEngine? aiEngine,
    DateTime Function()? now,
  }) : _trackResolver = trackResolver,
       _onlineStore = onlineStore,
       _audioCache = audioCache,
       _downloadedAudio = downloadedAudio,
       _fileCacheGateway =
           fileCacheGateway ?? FileCachePlatformGateway.instance,
       _onTrackLoaded = onTrackLoaded,
       _subtitleLoader = subtitleLoader,
       _subtitlesDirectoryResolver =
           subtitlesDirectoryResolver ?? _defaultSubtitlesDirectory,
       _remoteSubtitlesDirectoryResolver =
           remoteSubtitlesDirectoryResolver ?? _defaultRemoteSubtitlesDirectory,
       _aiEngine = aiEngine ?? SubtitleAiEngine(),
       _now = now ?? DateTime.now {
    if (initialOffsets != null) {
      for (final entry in initialOffsets.entries) {
        final key = _trackKey(entry.key);
        _offsets[key] = entry.value;
        _offsetRawPaths[key] = entry.key;
      }
    }
    _settingsReady = _loadPersistedSettings();
  }

  final PlaybackTrackResolver _trackResolver;
  final OnlineSubtitleStore? _onlineStore;
  final PlaybackTrackCache? _audioCache;
  final Future<String?> Function(String, String)? _downloadedAudio;
  final Stream<int?> Function(String work)? downloadChanges;

  Future<String?> _findDownloadedAudio(MusicTrack track) async {
    final work = track.remoteMetadata?['workKey'];
    final relative = track.remoteMetadata?['trackRelativePath'];
    if (!track.isRemoteAsmr || work is! String || relative is! String) {
      return null;
    }
    return _downloadedAudio?.call(work, relative);
  }

  Future<String?> findLocalAudio(MusicTrack track, String playedPath) async {
    final downloaded = await _findDownloadedAudio(track);
    if (downloaded != null) return downloaded;
    if (_audioCache case final PlaybackCacheReader reader) {
      return reader.findCachedTrackPath(track, playedPath: playedPath);
    }
    return null;
  }

  bool _localOffsetsDirty = false;
  int _localOffsetsRevision = 0;
  Future<void>? _offsetPersistInFlight;
  final Map<String, int> _offsetRevisions = <String, int>{};
  final _pendingOnlineOffsets = <String, Duration>{};
  final _onlineWrites = <String>{};
  final _onlineKeys = Expando<String>('online_subtitle_identity');
  final _selectedOriginals = <String, String>{};
  MusicTrack? _lastKeyTrack;

  final FileCachePlatformGateway _fileCacheGateway;
  final void Function(String trackPath, SubtitleTrack? track)? _onTrackLoaded;
  final PlaybackSubtitleLoader? _subtitleLoader;
  final Future<Directory> Function() _subtitlesDirectoryResolver;
  final Future<Directory> Function() _remoteSubtitlesDirectoryResolver;
  final SubtitleAiEngine _aiEngine;
  final DateTime Function() _now;
  WorkTextService? _remoteTextService;
  bool _disposed = false;
  static const _automaticRetryInterval = Duration(seconds: 30);
  static const _persistOffsetsDebounce = Duration(milliseconds: 350);
  final Map<String, ({_SubtitleSource source, DateTime retryAt})>
  _automaticRetries = {};
  final Expando<SubtitleLanguage> _cachedTrackLanguages =
      Expando<SubtitleLanguage>('subtitle_track_language');
  Timer? _persistOffsetsTimer;
  late final Future<void> _settingsReady;
  SubtitleGenerationJob? _generationJob;
  bool Function()? _retryLastGeneration;
  SubtitleBatchProgress? _batchProgress;
  bool _batchCancelRequested = false;

  SubtitleModelStore get modelStore => _aiEngine.modelStore;
  TextTranslationService get translationService => _aiEngine.translationService;
  SubtitleAsrModelOption get activeAsrModel => _aiEngine.currentAsrModel;
  SubtitleGenerationJob? get generationJob => _generationJob;
  SubtitleBatchProgress? get batchProgress => _batchProgress;
  bool get isBatchRunning => _batchProgress?.active == true;
  bool isModelTaskRunningFor(SubtitleDraftKind kind) {
    final job = _generationJob;
    return job != null &&
        job.status == SubtitleGenerationStatus.running &&
        job.kind == kind;
  }

  bool get canRetryGeneration {
    if (isBatchRunning) return false;
    final job = _generationJob;
    return _retryLastGeneration != null &&
        job != null &&
        (job.status == SubtitleGenerationStatus.failed ||
            job.status == SubtitleGenerationStatus.noMatch);
  }

  bool retryGeneration() {
    if (!canRetryGeneration) return false;
    return _retryLastGeneration!.call();
  }

  bool canEditSubtitle(String trackPath) =>
      managesOnline(trackPath) ||
      _trackResolver(trackPath)?.isRemoteMedia != true;

  bool startScriptGeneration(
    String trackPath,
    String scriptPath, {
    VoidCallback? onApplied,
  }) => _startGeneration(
    trackPath,
    SubtitleDraftKind.script,
    (onProgress, isCancelled, cancellation) => prepareScriptSubtitle(
      trackPath,
      scriptPath,
      onProgress: onProgress,
      isCancelled: isCancelled,
      cancellation: cancellation,
    ),
    onApplied,
  );

  bool startTranscriptionGeneration(
    String trackPath, {
    required PrimarySubtitleRevision expectedPrimary,
    String? language,
    VoidCallback? onApplied,
  }) => _startGeneration(
    trackPath,
    SubtitleDraftKind.transcription,
    (onProgress, isCancelled, cancellation) => prepareTranscriptionSubtitle(
      trackPath,
      language: language,
      onProgress: onProgress,
      isCancelled: isCancelled,
      cancellation: cancellation,
    ),
    onApplied,
    expectedPrimary: expectedPrimary,
  );

  bool startTranslationGeneration(
    String trackPath,
    String targetLanguage, {
    String? sourceLanguage,
    bool sourceJapaneseConfirmed = false,
    VoidCallback? onApplied,
  }) => _startGeneration(
    trackPath,
    SubtitleDraftKind.translation,
    (onProgress, isCancelled, cancellation) => prepareTranslation(
      trackPath,
      targetLanguage,
      sourceLanguage: sourceLanguage,
      sourceJapaneseConfirmed: sourceJapaneseConfirmed,
      onProgress: onProgress,
      isCancelled: isCancelled,
      cancellation: cancellation,
    ),
    onApplied,
  );

  /// Runs offline ASR (and optional translation) sequentially across a whole
  /// work's track list, reusing existing per-track checkpoints and skipping
  /// tracks that already have subtitles unless [overwriteExisting] is true.
  bool startBatchWorkSubtitles(
    List<String> trackPaths, {
    String? asrLanguage,
    String? translateTargetLanguage,
    bool overwriteExisting = false,
    bool translateOnly = false,
  }) {
    if (_disposed || trackPaths.isEmpty) return false;
    if (_generationJob?.status == SubtitleGenerationStatus.running ||
        isBatchRunning) {
      return false;
    }
    final uniquePaths = <String>[];
    final seen = <String>{};
    for (final trackPath in trackPaths) {
      if (trackPath.isEmpty) continue;
      if (seen.add(_trackKey(trackPath))) uniquePaths.add(trackPath);
    }
    if (uniquePaths.isEmpty) return false;
    _retryLastGeneration = null;
    _batchCancelRequested = false;
    _batchProgress = SubtitleBatchProgress(
      total: uniquePaths.length,
      completed: 0,
      succeeded: 0,
      skipped: 0,
      failed: 0,
      currentTrackPath: uniquePaths.first,
      active: true,
    );
    _notifyIfActive();
    unawaited(
      _runBatchWorkSubtitles(
        uniquePaths,
        asrLanguage: asrLanguage,
        translateTargetLanguage: translateTargetLanguage,
        overwriteExisting: overwriteExisting,
        translateOnly: translateOnly,
      ),
    );
    return true;
  }

  Future<void> _runBatchWorkSubtitles(
    List<String> trackPaths, {
    String? asrLanguage,
    String? translateTargetLanguage,
    required bool overwriteExisting,
    required bool translateOnly,
  }) async {
    var completed = 0;
    var succeeded = 0;
    var skipped = 0;
    var failed = 0;
    try {
      for (final trackPath in trackPaths) {
        if (_disposed || _batchCancelRequested) break;
        _batchProgress = SubtitleBatchProgress(
          total: trackPaths.length,
          completed: completed,
          succeeded: succeeded,
          skipped: skipped,
          failed: failed,
          currentTrackPath: trackPath,
          active: true,
        );
        _notifyIfActive();

        var trackOk = true;
        try {
          if (!translateOnly) {
            final isOnline = managesOnline(trackPath);
            final target = await transcriptionSubtitleTarget(trackPath);
            if (_disposed || _batchCancelRequested) break;
            var hasExistingSubtitle = target.sourcePath != null;
            if (!hasExistingSubtitle && isOnline) {
              hasExistingSubtitle =
                  customPathFor(trackPath) != null ||
                  (trackSync(trackPath)?.cues.isNotEmpty ?? false) ||
                  (await availableSubtitleFiles(trackPath)).isNotEmpty;
              if (_disposed || _batchCancelRequested) break;
            }
            if (hasExistingSubtitle && !overwriteExisting) {
              if (translateTargetLanguage == null) {
                skipped++;
                completed++;
                continue;
              }
            } else {
              final job = SubtitleGenerationJob(
                trackPath: trackPath,
                kind: SubtitleDraftKind.transcription,
              );
              _generationJob = job;
              _retryLastGeneration = null;
              _notifyIfActive();
              await _runGeneration(
                job,
                (onProgress, isCancelled, cancellation) =>
                    prepareTranscriptionSubtitle(
                      trackPath,
                      language: asrLanguage,
                      onProgress: onProgress,
                      isCancelled: () =>
                          isCancelled() || _batchCancelRequested,
                      cancellation: cancellation,
                    ),
                null,
                target,
              );
              if (_disposed || _batchCancelRequested) break;
              if (job.status != SubtitleGenerationStatus.completed) {
                trackOk = false;
              }
            }
          }

          if (trackOk &&
              translateTargetLanguage != null &&
              translateTargetLanguage.isNotEmpty) {
            final existingTrack = trackSync(trackPath) ?? await load(trackPath);
            if (_disposed || _batchCancelRequested) break;
            if (existingTrack == null || existingTrack.cues.isEmpty) {
              if (translateOnly) {
                skipped++;
                completed++;
                continue;
              }
              trackOk = false;
            } else {
              final job = SubtitleGenerationJob(
                trackPath: trackPath,
                kind: SubtitleDraftKind.translation,
              );
              _generationJob = job;
              _retryLastGeneration = null;
              _notifyIfActive();
              await _runGeneration(
                job,
                (onProgress, isCancelled, cancellation) => prepareTranslation(
                  trackPath,
                  translateTargetLanguage,
                  onProgress: onProgress,
                  isCancelled: () => isCancelled() || _batchCancelRequested,
                  cancellation: cancellation,
                ),
                null,
                null,
              );
              if (_disposed || _batchCancelRequested) break;
              if (job.status != SubtitleGenerationStatus.completed) {
                trackOk = false;
              }
            }
          }
        } catch (error, stackTrace) {
          if (_disposed || _batchCancelRequested) break;
          AppLogService.warning(
            'subtitle_batch_track_failed',
            error: error,
            stackTrace: stackTrace,
          );
          trackOk = false;
        }

        if (trackOk) {
          succeeded++;
        } else {
          failed++;
        }
        completed++;
      }
    } finally {
      if (!_disposed) {
        _batchProgress = SubtitleBatchProgress(
          total: trackPaths.length,
          completed: completed,
          succeeded: succeeded,
          skipped: skipped,
          failed: failed,
          currentTrackPath: null,
          active: false,
        );
        _notifyIfActive();
      }
    }
  }

  void cancelBatchGeneration() {
    if (_disposed) return;
    _batchCancelRequested = true;
    cancelGeneration();
    _notifyIfActive();
  }

  void clearBatchProgress() {
    if (_disposed || isBatchRunning) return;
    _batchProgress = null;
    _notifyIfActive();
  }

  int _availabilityRevision = 0;
  int get availabilityRevision => _availabilityRevision;

  void _notifyIfActive({bool availabilityChanged = false}) {
    if (_disposed) return;
    if (availabilityChanged) _availabilityRevision++;
    notifyListeners();
  }

  String? _lastTrackKeyInput;
  String? _lastTrackKeyValue;

  String _trackKey(String trackPath) {
    final track = _onlineStore == null ? null : _trackResolver(trackPath);
    if (trackPath == _lastTrackKeyInput &&
        identical(_lastKeyTrack, track) &&
        _lastTrackKeyValue != null) {
      return _lastTrackKeyValue!;
    }
    _lastKeyTrack = track;
    final String key;
    final source = _onlineStore == null ? null : _onlineSource(trackPath, track);
    if (source != null && track != null && track.path == source) {
      key = _onlineKeys[track] ??= _onlineKey(source, track);
    } else if (source != null) {
      key = _onlineKey(source, track);
    } else {
      key = PathMatcher.equivalenceKey(trackPath);
    }
    _lastTrackKeyInput = trackPath;
    _lastTrackKeyValue = key;
    return key;
  }

  bool _startGeneration(
    String trackPath,
    SubtitleDraftKind kind,
    Future<SubtitleDraft?> Function(
      void Function(SubtitleTaskProgress),
      bool Function(),
      Future<void>,
    )
    prepare,
    VoidCallback? onApplied, {
    PrimarySubtitleRevision? expectedPrimary,
  }) {
    if (_disposed || isBatchRunning) return false;
    if (_onlineWrites.contains(_trackKey(trackPath))) return false;
    final existing = _generationJob;
    if (existing?.status == SubtitleGenerationStatus.running) {
      return false;
    }
    final job = SubtitleGenerationJob(trackPath: trackPath, kind: kind);
    _generationJob = job;
    _retryLastGeneration = () => _startGeneration(
      trackPath,
      kind,
      prepare,
      onApplied,
      expectedPrimary: expectedPrimary,
    );
    _notifyIfActive();
    unawaited(_runGeneration(job, prepare, onApplied, expectedPrimary));
    return true;
  }

  Future<void> _runGeneration(
    SubtitleGenerationJob job,
    Future<SubtitleDraft?> Function(
      void Function(SubtitleTaskProgress),
      bool Function(),
      Future<void>,
    )
    prepare,
    VoidCallback? onApplied,
    PrimarySubtitleRevision? expectedPrimary,
  ) async {
    try {
      final targetKey = _trackKey(job.trackPath);
      final draft = await prepare(
        (progress) {
          if (_disposed ||
              !identical(_generationJob, job) ||
              job._cancelRequested) {
            return;
          }
          job._progress = progress;
          _notifyIfActive();
        },
        () => _disposed || job._cancelRequested,
        job._cancellation.future,
      );
      if (_disposed || job._cancelRequested) {
        job._status = SubtitleGenerationStatus.cancelled;
      } else if (draft == null || draft.cues.isEmpty) {
        job._status = SubtitleGenerationStatus.noMatch;
      } else {
        if (_trackKey(job.trackPath) != targetKey) {
          throw const SubtitleSourceChanged();
        }
        job._progress = const SubtitleTaskProgress('saving', 0, '');
        _notifyIfActive();
        await saveDraft(
          job.trackPath,
          draft,
          isCancelled: () => _disposed || job._cancelRequested,
          onCommitStarted: () => job._commitLocked = true,
          expectedPrimary: expectedPrimary,
        );
        if (_disposed) {
          job._status = SubtitleGenerationStatus.cancelled;
          return;
        }
        if (job._cancelRequested && !job._commitLocked) {
          job._status = SubtitleGenerationStatus.cancelled;
          return;
        }
        job._status = SubtitleGenerationStatus.completed;
        try {
          onApplied?.call();
        } catch (error, stackTrace) {
          AppLogService.warning(
            'subtitle_applied_but_enable_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    } on SubtitleTaskCancelled {
      job._status = SubtitleGenerationStatus.cancelled;
    } on SubtitleAlignmentTooLarge {
      job._errorMessageKey = 'subtitle_alignment_too_large';
      job._status = SubtitleGenerationStatus.failed;
    } on TextTranslationFailure catch (failure) {
      if (_disposed || job._cancelRequested) {
        job._status = SubtitleGenerationStatus.cancelled;
      } else {
        job._errorMessageKey = switch (failure) {
          TextTranslationFailure.unavailable => 'work_translation_unavailable',
          TextTranslationFailure.invalidResponse =>
            'work_translation_invalid_response',
          TextTranslationFailure.rateLimited => 'work_translation_rate_limited',
          TextTranslationFailure.unusualTraffic =>
            'work_translation_unusual_traffic',
          TextTranslationFailure.unauthorized =>
            'work_translation_unauthorized',
          TextTranslationFailure.misconfigured =>
            'work_translation_misconfigured',
        };
        AppLogService.warning('subtitle_online_translation_failed_$failure');
        job._status = SubtitleGenerationStatus.failed;
      }
    } catch (error, stackTrace) {
      if (_disposed || job._cancelRequested) {
        job._status = SubtitleGenerationStatus.cancelled;
      } else {
        if (job.kind == SubtitleDraftKind.transcription &&
            error is PlatformException &&
            error.code == 'subtitle_exists') {
          _retryLastGeneration = null;
          job._errorMessageKey = 'subtitle_transcription_source_changed';
        } else {
          job._errorMessage = error.toString();
        }
        AppLogService.warning(
          'subtitle_generation_failed',
          error: error,
          stackTrace: stackTrace,
        );
        job._status = SubtitleGenerationStatus.failed;
      }
    } finally {
      if (!_disposed && identical(_generationJob, job)) _notifyIfActive();
    }
  }

  void cancelGeneration() {
    if (_disposed) return;
    final job = _generationJob;
    if (job == null ||
        job.status != SubtitleGenerationStatus.running ||
        job._commitLocked ||
        (job.progress?.stage == 'saving' &&
            job.kind != SubtitleDraftKind.translation)) {
      return;
    }
    job._cancelRequested = true;
    if (!job._cancellation.isCompleted) job._cancellation.complete();
    _notifyIfActive();
  }

  void clearGenerationJob() {
    if (_disposed) return;
    final job = _generationJob;
    if (job == null || job.status == SubtitleGenerationStatus.running) return;
    _generationJob = null;
    _retryLastGeneration = null;
    _notifyIfActive();
  }

  final Map<String, Future<SubtitleTrack?>> _loading =
      <String, Future<SubtitleTrack?>>{};
  final Map<String, SubtitleTrack?> _tracks = <String, SubtitleTrack?>{};
  final Map<String, String> _trackRawPaths = <String, String>{};
  final Map<String, Future<SubtitleTrack?>> _results =
      <String, Future<SubtitleTrack?>>{};
  final Map<String, _SubtitleSource> _resultSources = {};
  final Map<String, _SubtitleSource> _loadingSources = {};
  final Map<String, Duration> _offsets = <String, Duration>{};
  final Map<String, String> _offsetRawPaths = <String, String>{};
  final Map<String, String> _customPaths = <String, String>{};
  final Set<String> _editingDocumentPaths = <String>{};
  final Map<String, String> _customRawPaths = <String, String>{};
  final Map<String, int> _trackRevisions = <String, int>{};
  int _generation = 0;
  String? _mostRecentTrackKey;
  static final RegExp _assEventsHeaderPattern = RegExp(
    r'^\[events\]',
    caseSensitive: false,
    multiLine: true,
  );
  static final RegExp _lrcTimestampDetectPattern = RegExp(
    r'\[\d+:\d{1,2}(?:[.:]\d{1,3})?\]',
  );

  bool hasResult(String trackPath) {
    final key = _trackKey(trackPath);
    _refreshSubtitleSource(trackPath, key: key);
    return _tracks.containsKey(key);
  }

  /// Null means discovery is pending. An empty track has no overlay content.
  ({bool? available, Duration? retryAfter}) overlaySubtitleAvailability(
    String trackPath,
  ) {
    final key = _trackKey(trackPath);
    final source = _refreshSubtitleSource(trackPath, key: key);
    if (_tracks.containsKey(key)) {
      return (
        available: _tracks[key]?.cues.isNotEmpty == true,
        retryAfter: null,
      );
    }
    final retry = _automaticRetries[key];
    if (retry != null && retry.source == source) {
      final delay = retry.retryAt.difference(_now());
      if (delay > Duration.zero) return (available: false, retryAfter: delay);
    }
    return (available: null, retryAfter: null);
  }

  bool isLoading(String trackPath) {
    final key = _trackKey(trackPath);
    _refreshSubtitleSource(trackPath, key: key);
    return _loading.containsKey(key);
  }

  bool hasKnownSubtitle(String trackPath) {
    return trackSync(trackPath)?.cues.isNotEmpty == true ||
        _hasRemoteSubtitleUrl(_trackResolver(trackPath));
  }

  Duration getOffset(String trackPath) =>
      _offsets[_trackKey(trackPath)] ?? Duration.zero;

  String? customPathFor(String trackPath) => _customPaths[_trackKey(trackPath)];

  Future<List<String>> localTracksWithCustomSubtitles() async {
    await _settingsReady;
    return [
      for (final track in _customRawPaths.values)
        if (!_isRemote(track)) track,
    ];
  }

  bool _isRemote(String trackPath) =>
      trackPath.startsWith('https://') || trackPath.startsWith('http://');

  Future<PrimarySubtitleRevision> transcriptionSubtitleTarget(
    String trackPath,
  ) => managesOnline(trackPath)
      ? Future.value((sourcePath: null, revision: null))
      : _fileCacheGateway.primarySubtitleRevision(
          trackPath: trackPath,
          groupKey: _trackResolver(trackPath)?.groupKey,
        );

  Future<bool> hasLocalSubtitleFile(
    String trackPath, {
    bool includeImported = false,
  }) async {
    await _settingsReady;
    final key = _trackKey(trackPath);
    final customPath = _customPaths[key];
    if (includeImported &&
        customPath != null &&
        await _loadFromFile(customPath) != null) {
      return true;
    }
    if (_isRemote(trackPath) || key.startsWith('online:')) {
      return _customPaths.containsKey(key) || trackSync(trackPath) != null;
    }
    if (trackPath.startsWith('content://')) {
      return await _fileCacheGateway.resolveTrackSubtitle(
            path: trackPath,
            groupKey: _trackResolver(trackPath)?.groupKey,
          ) !=
          null;
    }
    return await findSubtitleFileForAudio(trackPath) != null;
  }

  Future<Set<String>> Function(List<String>) localSubtitleAvailabilityProbe() {
    final directories = LocalSubtitleDirectoryIndex();
    return (trackPaths) async {
      await _settingsReady;
      final found = <String>{};
      final documentGroups = <String, String?>{};
      for (final trackPath in trackPaths) {
        final key = _trackKey(trackPath);
        final customPath = _customPaths[key];
        if (customPath != null && await _loadFromFile(customPath) != null) {
          found.add(trackPath);
        } else if (_isRemote(trackPath) || key.startsWith('online:')) {
          if (customPath != null || trackSync(trackPath) != null) {
            found.add(trackPath);
          }
        } else if (trackPath.startsWith('content://')) {
          documentGroups[trackPath] = _trackResolver(trackPath)?.groupKey;
        } else if (await directories.hasSubtitle(trackPath)) {
          found.add(trackPath);
        }
      }
      found.addAll(await _fileCacheGateway.checkTrackSubtitles(documentGroups));
      return found;
    };
  }

  SubtitleLanguage classifyCurrentSubtitle(String trackPath) {
    final track = trackSync(trackPath);
    if (track == null || track.cues.isEmpty) return SubtitleLanguage.unknown;
    return _cachedTrackLanguages[track] ??= classifySubtitleLanguage(
      track.cues,
    );
  }

  Future<bool> isTimedSubtitleFile(String filePath) async {
    final bytes = await _readSubtitleInput(filePath);
    if (bytes == null) return false;
    final parsed = await _parseSubtitleBytes(
      sourcePath: filePath,
      bytes: bytes,
      extension: PathMatcher.isRemoteUri(filePath)
          ? '.txt'
          : path.extension(filePath).toLowerCase(),
    );
    return parsed != null && parsed.cues.isNotEmpty;
  }

  Future<SubtitleDraft?> prepareScriptSubtitle(
    String trackPath,
    String scriptPath, {
    void Function(SubtitleTaskProgress)? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) => _withSubtitleAudio(trackPath, cancellation, isCancelled, (audio) async {
    if (!PathMatcher.isRemoteUri(scriptPath)) {
      return _aiEngine.prepareScript(
        audio,
        scriptPath,
        onProgress: onProgress,
        isCancelled: isCancelled,
        cancellation: cancellation,
      );
    }
    final bytes = await _readSubtitleInput(scriptPath);
    if (bytes == null) throw const FileSystemException('Script unavailable');
    final temp = await _remoteSubtitlesDirectoryResolver();
    await temp.create(recursive: true);
    final dir = await temp.createTemp('subtitle-script-');
    try {
      final script = await File(
        path.join(dir.path, 'script.txt'),
      ).writeAsBytes(bytes);
      return await _aiEngine.prepareScript(
        audio,
        script.path,
        onProgress: onProgress,
        isCancelled: isCancelled,
        cancellation: cancellation,
      );
    } finally {
      await dir.delete(recursive: true);
    }
  });

  Future<SubtitleDraft?> prepareTranscriptionSubtitle(
    String trackPath, {
    String? language,
    void Function(SubtitleTaskProgress)? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) => _withSubtitleAudio(
    trackPath,
    cancellation,
    isCancelled,
    (audio) => _aiEngine.prepareTranscription(
      audio,
      language: language,
      onProgress: onProgress,
      isCancelled: isCancelled,
      cancellation: cancellation,
    ),
  );

  Future<SubtitleDraft> prepareTranslation(
    String trackPath,
    String targetLanguage, {
    String? sourceLanguage,
    bool sourceJapaneseConfirmed = false,
    void Function(SubtitleTaskProgress)? onProgress,
    bool Function()? isCancelled,
    Future<void>? cancellation,
  }) async {
    final source = await translationSourceCues(trackPath);
    final effectiveSource = sourceLanguage != null && sourceLanguage.isNotEmpty
        ? normalizeSubtitleSourceLanguage(sourceLanguage)
        : (sourceJapaneseConfirmed
              ? 'ja'
              : detectSubtitleSourceLanguage(source));
    return _aiEngine.prepareTranslation(
      source,
      targetLanguage,
      sourceLanguage: effectiveSource,
      trackPath: trackPath,
      onProgress: onProgress,
      isCancelled: isCancelled,
      cancellation: cancellation,
    );
  }

  static List<SubtitleCue> _extractSourceCues(
    SubtitleTrack track, {
    required bool legacyTranslation,
  }) => track.cues
      .map(
        (cue) => SubtitleCue(
          start: cue.start,
          end: cue.end,
          text:
              cue.originalText ??
              (legacyTranslation ? cue.text.split('\n').first : cue.text),
        ),
      )
      .toList(growable: false);

  Future<bool> _isLegacyTranslationTrack(
    String trackPath,
    SubtitleTrack track,
  ) async {
    if (isTranslatedSubtitleFile(path.basename(track.sourcePath))) {
      return true;
    }
    if (track.sourcePath.startsWith('content://') &&
        track.cues.any((cue) => cue.originalText == null)) {
      final files = await _fileCacheGateway.listTrackSubtitles(
        trackPath: trackPath,
        groupKey: _trackResolver(trackPath)?.groupKey,
      );
      return files.any(
        (file) =>
            file.sourcePath == track.sourcePath &&
            isTranslatedSubtitleFile(file.name),
      );
    }
    return false;
  }

  Future<List<SubtitleCue>> translationSourceCues(String trackPath) async {
    final track = trackSync(trackPath) ?? await load(trackPath);
    if (track == null || track.cues.isEmpty) {
      throw StateError('No subtitles to translate');
    }
    final legacyTranslation = await _isLegacyTranslationTrack(trackPath, track);
    return _extractSourceCues(track, legacyTranslation: legacyTranslation);
  }

  Future<String> detectSubtitleSourceLanguageForTrack(String trackPath) async {
    final track = trackSync(trackPath) ?? await load(trackPath);
    if (track == null || track.cues.isEmpty) return 'auto';
    final legacyTranslation = await _isLegacyTranslationTrack(trackPath, track);
    return detectSubtitleSourceLanguage(
      _extractSourceCues(track, legacyTranslation: legacyTranslation),
    );
  }

  String detectCurrentSubtitleSourceLanguage(String trackPath) {
    final track = trackSync(trackPath);
    if (track == null || track.cues.isEmpty) return 'auto';
    final legacyTranslation = isTranslatedSubtitleFile(
      path.basename(track.sourcePath),
    );
    return detectSubtitleSourceLanguage(
      _extractSourceCues(track, legacyTranslation: legacyTranslation),
    );
  }

  Future<List<SubtitleCue>> japaneseSourceCues(
    String trackPath, {
    bool sourceJapaneseConfirmed = false,
  }) async {
    final source = await translationSourceCues(trackPath);
    final language = classifySubtitleLanguage(source);
    if (language == SubtitleLanguage.other ||
        (language == SubtitleLanguage.unknown && !sourceJapaneseConfirmed)) {
      throw StateError('Subtitle source is not Japanese');
    }
    return source;
  }

  Future<SubtitleTrack> saveDraft(
    String trackPath,
    SubtitleDraft draft, {
    bool Function()? isCancelled,
    VoidCallback? onCommitStarted,
    PrimarySubtitleRevision? expectedPrimary,
  }) async {
    await _settingsReady;
    if (isCancelled?.call() == true) throw const SubtitleTaskCancelled();
    _validateCues(trackPath, draft.cues);
    final translation = draft.kind == SubtitleDraftKind.translation;
    final useSrt = translation || draft.kind == SubtitleDraftKind.transcription;
    final extension = useSrt ? '.srt' : '.lrc';
    final content = useSrt ? _srtContent(draft.cues) : _lrcContent(draft.cues);
    final bytes = Uint8List.fromList(utf8.encode(content));
    final normalizedTarget = draft.targetLanguage == null
        ? null
        : normalizeSubtitleTargetLanguage(draft.targetLanguage!);
    final targetLanguage = normalizedTarget == null
        ? null
        : subtitleTranslationFileTag(normalizedTarget);
    if (translation && targetLanguage == null) {
      throw ArgumentError.value(draft.targetLanguage, 'targetLanguage');
    }
    final suffix = translation ? '.translated.$targetLanguage' : null;
    if (managesOnline(trackPath)) {
      return _saveOnline(
        trackPath,
        bytes,
        extension,
        name:
            '${draft.kind.name}${targetLanguage == null ? '' : '.$targetLanguage'}$extension',
        kind: draft.kind.name,
        isCancelled: isCancelled,
        onCommitStarted: onCommitStarted,
      );
    }
    if (isCancelled?.call() == true) throw const SubtitleTaskCancelled();
    onCommitStarted?.call();
    String? savedPath;
    if (draft.kind == SubtitleDraftKind.transcription) {
      if (expectedPrimary == null || _isRemote(trackPath)) {
        throw ArgumentError(
          'Local transcription needs a checked primary subtitle',
        );
      }
      savedPath = await _fileCacheGateway.saveTranscribedSubtitle(
        trackPath: trackPath,
        groupKey: _trackResolver(trackPath)?.groupKey,
        bytes: bytes,
        expected: expectedPrimary,
      );
    } else if (_isRemote(trackPath)) {
      final dest = await _remoteSubtitleFile(trackPath, extension);
      if (translation) {
        savedPath = await FileCachePlatformGateway.saveNewSubtitleFile(
          directory: dest.parent,
          fileName: '${_remoteSubtitleName(trackPath)}$suffix$extension',
          bytes: bytes,
        );
      } else {
        await _writeSubtitleContent(dest, content);
        savedPath = dest.path;
      }
    } else {
      savedPath = await _fileCacheGateway.saveTrackSubtitle(
        trackPath: trackPath,
        groupKey: _trackResolver(trackPath)?.groupKey,
        extension: extension,
        bytes: bytes,
        overwrite: !translation,
        createNew: translation,
        fileNameSuffix: suffix,
      );
    }
    if (savedPath == null) {
      throw StateError('Failed to save subtitle beside audio');
    }
    final savedFromFile = await _loadFromFile(savedPath);
    if (savedFromFile == null || savedFromFile.cues.isEmpty) {
      throw StateError('Generated subtitle file could not be read');
    }
    return _rememberAndApplySubtitle(
      trackPath,
      savedFromFile,
      isCancelled: isCancelled,
    );
  }

  Future<Directory> _remoteSubtitleDirectory(String trackPath) async {
    final root = await _subtitlesDirectoryResolver();
    return Directory(
      path.join(root.path, md5.convert(utf8.encode(trackPath)).toString()),
    );
  }

  static final RegExp _invalidRemoteFileNameChars = RegExp(
    r'[<>:"/\\|?*\x00-\x1F\x7F]+',
  );
  static final RegExp _trailingDotsOrSpaces = RegExp(r'[. ]+$');
  static final RegExp _windowsReservedFileName = RegExp(
    r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\..*)?$',
    caseSensitive: false,
  );

  static String _sanitizeRemoteFileName(
    String raw, {
    String fallback = 'subtitle',
  }) {
    var sanitized = raw
        .replaceAll(_invalidRemoteFileNameChars, '_')
        .replaceAll(_trailingDotsOrSpaces, '')
        .trim();
    if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
      return fallback;
    }
    if (_windowsReservedFileName.hasMatch(sanitized)) {
      sanitized = '_$sanitized';
    }
    return sanitized;
  }

  static String _remoteSubtitleName(String trackPath) {
    final uri = Uri.tryParse(trackPath);
    final raw = uri == null
        ? ''
        : uri.pathSegments.lastWhere(
            (segment) => segment.isNotEmpty,
            orElse: () => '',
          );
    return _sanitizeRemoteFileName(raw);
  }

  Future<File> _remoteSubtitleFile(String trackPath, String extension) async {
    final name = _remoteSubtitleName(trackPath);
    final stem = _sanitizeRemoteFileName(path.basenameWithoutExtension(name));
    final dir = await _remoteSubtitleDirectory(trackPath);
    await dir.create(recursive: true);
    return File(path.join(dir.path, '$stem$extension'));
  }

  Future<List<({String sourcePath, String name})>> availableSubtitleFiles(
    String trackPath,
  ) async {
    await _settingsReady;
    if (managesOnline(trackPath)) return _onlineChoices(trackPath);
    final files = <String, ({String sourcePath, String name})>{};
    if (_isRemote(trackPath)) {
      final track = _trackResolver(trackPath);
      if (track?.isRemoteMedia == true) {
        final source = _subtitleSource(trackPath);
        final generation = _generation;
        final original = await _loadAsmrTrack(
          track!,
          isCurrent: () =>
              generation == _generation && source == _subtitleSource(trackPath),
        );
        if (original != null) {
          files[original.sourcePath] = (
            sourcePath: original.sourcePath,
            name:
                track.remoteMetadata?['subtitleTitle']?.toString() ??
                path.basename(original.sourcePath),
          );
        }
      }
      final directory = await _remoteSubtitleDirectory(trackPath);
      if (await directory.exists()) {
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is File &&
              supportedSubtitleExtensions.contains(
                path.extension(entity.path).toLowerCase(),
              )) {
            files[entity.path] = (
              sourcePath: entity.path,
              name: path.basename(entity.path),
            );
          }
        }
      }
    } else {
      for (final file in await _fileCacheGateway.listTrackSubtitles(
        trackPath: trackPath,
        groupKey: _trackResolver(trackPath)?.groupKey,
      )) {
        files[file.sourcePath] = file;
      }
    }
    final key = _trackKey(trackPath);
    final currentPath = _customPaths[key] ?? trackSync(trackPath)?.sourcePath;
    if (currentPath != null &&
        !files.containsKey(currentPath) &&
        await _fileCacheGateway.readDocumentBytes(currentPath) != null) {
      files[currentPath] = (
        sourcePath: currentPath,
        name: path.basename(currentPath),
      );
    }
    return files.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  Future<SubtitleTrack> selectSubtitleFile(
    String trackPath,
    String sourcePath,
  ) async {
    if (_generationJob?.status == SubtitleGenerationStatus.running) {
      throw StateError('Cannot switch subtitles during generation');
    }
    if (managesOnline(trackPath)) return _selectOnline(trackPath, sourcePath);
    final files = await availableSubtitleFiles(trackPath);
    if (!files.any((file) => file.sourcePath == sourcePath)) {
      throw StateError('Subtitle file is unavailable for this audio');
    }
    final subtitle = await _loadFromFile(sourcePath);
    if (subtitle == null) throw StateError('Subtitle file could not be read');
    if (_generationJob?.status == SubtitleGenerationStatus.running) {
      throw StateError('Cannot switch subtitles during generation');
    }
    return _rememberAndApplySubtitle(trackPath, subtitle);
  }

  Future<SubtitleTrack> _rememberAndApplySubtitle(
    String trackPath,
    SubtitleTrack subtitle, {
    bool Function()? isCancelled,
    Future<void> Function()? finishMove,
  }) async {
    if (isCancelled?.call() == true) throw const SubtitleTaskCancelled();
    final key = _trackKey(trackPath);
    final previousPath = _customPaths[key];
    final previousRawPath = _customRawPaths[key];
    _customPaths[key] = subtitle.sourcePath;
    _customRawPaths[key] = trackPath;
    try {
      await _persistCustomPaths(throwOnFailure: true);
      if (isCancelled?.call() == true) throw const SubtitleTaskCancelled();
      if (finishMove != null) await finishMove();
    } catch (_) {
      if (previousPath == null) {
        _customPaths.remove(key);
        _customRawPaths.remove(key);
      } else {
        _customPaths[key] = previousPath;
        if (previousRawPath != null) {
          _customRawPaths[key] = previousRawPath;
        }
      }
      await _persistCustomPaths();
      rethrow;
    }
    return _applySubtitle(trackPath, subtitle);
  }

  Future<void> setTrackOffset(String trackPath, Duration offset) async {
    final key = _trackKey(trackPath);
    _offsetRevisions[key] = (_offsetRevisions[key] ?? 0) + 1;
    if (offset == Duration.zero) {
      _offsets.remove(key);
      _offsetRawPaths.remove(key);
    } else {
      _offsets[key] = offset;
      _offsetRawPaths[key] = trackPath;
    }
    if (managesOnline(trackPath)) {
      _pendingOnlineOffsets[key] = offset;
      _offsetRawPaths.remove(key);
    } else {
      _localOffsetsDirty = true;
      _localOffsetsRevision++;
    }
    _schedulePersistOffsets();
    final currentTrack = trackSync(trackPath);
    if (currentTrack != null) {
      final updatedTrack = currentTrack.withOffset(offset);
      _tracks[key] = updatedTrack;
      _results[key] = SynchronousFuture<SubtitleTrack?>(updatedTrack);
      _onTrackLoaded?.call(trackPath, updatedTrack);
    }
    _notifyIfActive();
  }

  final _importingTracks = <String>{};

  Future<SubtitleTrack?> importSubtitle(
    String trackPath,
    String filePath, {
    String? fileName,
    bool overwrite = false,
  }) async {
    final key = _trackKey(trackPath);
    if (!_importingTracks.add(key)) return null;
    try {
      await _settingsReady;
      final bytes = await _readSubtitleInput(filePath);
      if (bytes == null) return null;
      final extension = path.extension(fileName ?? filePath).toLowerCase();
      final parsed = await _parseSubtitleBytes(
        sourcePath: filePath,
        bytes: bytes,
        extension: extension,
      );
      if (parsed == null || parsed.cues.isEmpty) return null;
      if (_disposed || key != _trackKey(trackPath)) {
        throw const SubtitleSourceChanged();
      }
      if (managesOnline(trackPath)) {
        return await _saveOnline(
          trackPath,
          bytes,
          extension,
          name: path.basename(fileName ?? filePath),
        );
      }
      if (_isRemote(trackPath)) {
        if (_customPaths.containsKey(key) && !overwrite) return null;
        final dest = await _remoteSubtitleFile(trackPath, extension);
        return await _importRemoteSubtitle(trackPath, filePath, dest, bytes);
      }
      final savedPath = await _fileCacheGateway.saveTrackSubtitle(
        trackPath: trackPath,
        groupKey: _trackResolver(trackPath)?.groupKey,
        extension: extension,
        bytes: bytes,
        sourcePath: filePath,
        overwrite: overwrite,
      );
      if (savedPath == null) return null;
      final saved = await _loadFromFile(savedPath);
      if (saved == null) {
        throw StateError('Imported subtitle could not be read');
      }
      return await _rememberAndApplySubtitle(trackPath, saved);
    } catch (error, stackTrace) {
      AppLogService.warning(
        'import_subtitle_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } finally {
      _importingTracks.remove(key);
    }
  }

  Future<SubtitleTrack> _importRemoteSubtitle(
    String trackPath,
    String source,
    File destination,
    Uint8List bytes,
  ) async {
    final isDocument = source.startsWith('content://');
    if (!isDocument &&
        path.equals(path.absolute(source), destination.absolute.path)) {
      final existing = await _loadFromFile(destination.path);
      if (existing == null) throw StateError('Cannot read subtitle');
      return _rememberAndApplySubtitle(trackPath, existing);
    }
    final staging = await destination.parent.createTemp('.import-');
    final temporary = File(path.join(staging.path, 'incoming'));
    final backup = File(path.join(staging.path, 'original'));
    var installed = false;
    var committed = false;
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      if (await destination.exists()) await destination.rename(backup.path);
      await temporary.rename(destination.path);
      installed = true;
      final saved = await _loadFromFile(destination.path);
      if (saved == null || saved.cues.isEmpty) {
        throw StateError('Imported subtitle could not be read');
      }
      return await _rememberAndApplySubtitle(
        trackPath,
        saved,
        finishMove: () async {
          if (isDocument) {
            if (!await _fileCacheGateway.deleteDocumentPath(source)) {
              throw StateError('Failed to move subtitle source');
            }
          } else {
            await File(source).delete();
          }
          committed = true;
        },
      );
    } finally {
      if (!committed) {
        if (await backup.exists()) {
          await backup.rename(destination.path);
        } else if (installed) {
          await destination.delete();
        }
      }
      try {
        await staging.delete(recursive: true);
      } on FileSystemException catch (error, stackTrace) {
        AppLogService.warning(
          'subtitle_import_cleanup_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  String _resolvedSubtitleExtension(String sourcePath, {String? fileName}) {
    final candidates = <String?>[fileName, sourcePath];
    for (final candidate in candidates) {
      final resolved = _normalizedSubtitleExtension(
        _subtitleExtensionFromCandidate(candidate),
      );
      if (resolved.isNotEmpty) return resolved;
    }
    return '';
  }

  Future<
    ({
      Uint8List bytes,
      String content,
      Uint8List editedBytes,
      SubtitleTrack parsed,
    })
  >
  _prepareEditedSubtitleContent({
    required String targetPath,
    required String sourcePath,
    required List<SubtitleCue> cues,
    required SubtitleTrack originalTrack,
    String? fileName,
  }) async {
    _validateCues(
      targetPath,
      cues,
      allowEmpty: true,
      allowExistingTiming: originalTrack.hasSameCueTimings(cues),
    );
    // Callers can replace every cue in place without supplying source IDs.
    final replaceInPlace =
        cues.length == originalTrack.cues.length &&
        cues.every((cue) => cue.assSourceLine == null);
    final editedCues = cues.indexed
        .map((entry) {
          final (index, cue) = entry;
          final original =
              cue.originalText ??
              (cues.length == originalTrack.cues.length
                  ? originalTrack.cues[index].originalText
                  : null);
          return SubtitleCue(
            start: cue.start,
            end: cue.end,
            text: cue.text,
            assSourceLine: replaceInPlace
                ? originalTrack.cues[index].assSourceLine
                : cue.assSourceLine,
            originalText:
                original != null &&
                    (cue.text == original || cue.text.startsWith('$original\n'))
                ? original
                : null,
          );
        })
        .toList(growable: false);
    final bytes = await _fileCacheGateway.readDocumentBytes(sourcePath);
    if (bytes == null) throw const SubtitleSourceChanged();
    final raw = await Isolate.run(() => decodeWorkText(bytes).text);
    final sourceRevision = originalTrack.sourceRevision;
    final isContent = sourcePath.startsWith('content://');
    if (sourceRevision != null &&
        sourceRevision != subtitleSourceRevision(raw) &&
        // Android resolves SAF subtitles with UTF-8 before returning the text.
        (!isContent ||
            sourceRevision !=
                subtitleSourceRevision(
                  utf8.decode(bytes, allowMalformed: true),
                ))) {
      throw const SubtitleSourceChanged();
    }
    final extension = _resolvedSubtitleExtension(
      sourcePath,
      fileName: fileName,
    );
    final formatHint =
        extension.isNotEmpty &&
            path.extension(sourcePath).toLowerCase() != extension
        ? (fileName ?? sourcePath)
        : sourcePath;
    final content = _editedSubtitleContent(
      formatHint,
      raw,
      originalTrack.cues,
      editedCues,
    );
    final editedBytes = Uint8List.fromList(utf8.encode(content));
    final parsed = await _parseSubtitleBytes(
      sourcePath: sourcePath,
      bytes: editedBytes,
      extension: extension,
      allowEmpty: true,
    );
    if (parsed == null || parsed.cues.length != cues.length) {
      throw StateError('Edited cues cannot be stored in the subtitle format');
    }
    return (
      bytes: bytes,
      content: content,
      editedBytes: editedBytes,
      parsed: parsed,
    );
  }

  Future<SubtitleTrack?> loadSubtitleFileForEditing(
    String sourcePath, {
    String? fileName,
    List<String> fallbackUrls = const [],
  }) async {
    final trimmed = sourcePath.trim();
    if (trimmed.isEmpty) return null;
    final extension = _resolvedSubtitleExtension(trimmed, fileName: fileName);
    final Uint8List? bytes;
    if (PathMatcher.isRemoteUri(trimmed)) {
      final textService = _remoteTextService ??= WorkTextService(
        platformGateway: _fileCacheGateway,
      );
      bytes = await textService.readDocumentBytes(
        WorkTextFile(
          name: fileName ?? path.basename(Uri.parse(trimmed).path),
          relativePath: '',
          path: trimmed,
          fallbackUrls: fallbackUrls,
        ),
      );
    } else {
      bytes = await _fileCacheGateway.readDocumentBytes(trimmed);
    }
    if (bytes == null) return null;
    return _parseSubtitleBytes(
      sourcePath: trimmed,
      bytes: bytes,
      extension: extension,
      allowEmpty: true,
    );
  }

  Future<SubtitleTrack> saveEditedSubtitleFile(
    String sourcePath,
    List<SubtitleCue> cues, {
    required SubtitleTrack source,
    String? fileName,
    String? groupKey,
  }) async {
    if (PathMatcher.isRemoteUri(sourcePath)) {
      throw UnsupportedError('Remote subtitle files cannot be saved directly.');
    }
    await _settingsReady;
    final effectiveSourcePath = source.sourcePath.isNotEmpty
        ? source.sourcePath
        : sourcePath;
    final prepared = await _prepareEditedSubtitleContent(
      targetPath: effectiveSourcePath,
      sourcePath: effectiveSourcePath,
      cues: cues,
      originalTrack: source,
      fileName: fileName,
    );
    final isContent = effectiveSourcePath.startsWith('content://');
    if (isContent) {
      if (!_editingDocumentPaths.add(effectiveSourcePath)) {
        throw const SubtitleSourceChanged();
      }
      try {
        final savedPath = await _fileCacheGateway.writeTrackSubtitle(
          trackPath: effectiveSourcePath,
          groupKey: groupKey,
          path: effectiveSourcePath,
          bytes: prepared.editedBytes,
          expectedRevision: sha256.convert(prepared.bytes).toString(),
        );
        var bindingsChanged = false;
        if (savedPath != effectiveSourcePath) {
          _customPaths.updateAll((_, value) {
            if (value != effectiveSourcePath) return value;
            bindingsChanged = true;
            return savedPath;
          });
        }
        if (bindingsChanged) await _persistCustomPaths();
        final saved = SubtitleTrack(
          sourcePath: savedPath,
          cues: prepared.parsed.cues,
          sourceRevision: prepared.parsed.sourceRevision,
        );
        final updatedCached = _syncEditedSubtitleFileToCachedTracks(
          effectiveSourcePath,
          saved,
        );
        if (bindingsChanged && !updatedCached) _notifyIfActive();
        return saved;
      } on PlatformException catch (error) {
        if (error.code == 'subtitle_source_changed') {
          throw const SubtitleSourceChanged();
        }
        rethrow;
      } finally {
        _editingDocumentPaths.remove(effectiveSourcePath);
      }
    }
    final latestBytes = await _fileCacheGateway.readDocumentBytes(
      effectiveSourcePath,
    );
    if (!listEquals(prepared.bytes, latestBytes)) {
      throw const SubtitleSourceChanged();
    }
    await _writeSubtitleContent(File(effectiveSourcePath), prepared.content);
    final savedFromFile = await loadSubtitleFileForEditing(
      effectiveSourcePath,
      fileName: fileName,
    );
    if (savedFromFile == null) {
      throw StateError('Edited subtitle file could not be read');
    }
    _syncEditedSubtitleFileToCachedTracks(effectiveSourcePath, savedFromFile);
    return savedFromFile;
  }

  bool _syncEditedSubtitleFileToCachedTracks(
    String previousSourcePath,
    SubtitleTrack saved,
  ) {
    var updatedAny = false;
    for (final entry in _tracks.entries.toList(growable: false)) {
      final cached = entry.value;
      if (cached == null ||
          !PathMatcher.equalsNormalized(cached.sourcePath, previousSourcePath)) {
        continue;
      }
      final trackKey = entry.key;
      final edited = saved.withOffset(_offsets[trackKey] ?? Duration.zero);
      _trackRevisions[trackKey] = (_trackRevisions[trackKey] ?? 0) + 1;
      _tracks[trackKey] = edited;
      _results[trackKey] = SynchronousFuture<SubtitleTrack?>(edited);
      final rawTrackPath = _trackRawPaths[trackKey];
      if (rawTrackPath != null) {
        _onTrackLoaded?.call(rawTrackPath, edited);
      }
      updatedAny = true;
    }
    if (updatedAny) {
      _notifyIfActive();
    }
    return updatedAny;
  }

  Future<SubtitleTrack> saveEditedSubtitle(
    String trackPath,
    List<SubtitleCue> cues, {
    SubtitleTrack? source,
  }) async {
    if (!canEditSubtitle(trackPath)) {
      throw StateError('ASMR.ONE subtitles cannot be edited');
    }
    await _settingsReady;

    final current = await load(trackPath);
    if (source != null && source.sourcePath != current?.sourcePath) {
      throw const SubtitleSourceChanged();
    }
    if (current == null) throw StateError('No subtitle file to edit');
    final originalTrack = source ?? current;
    final key = _trackKey(trackPath);
    final selectedPath = _customPaths[key];
    final sourcePath = originalTrack.sourcePath;
    final isContent = sourcePath.startsWith('content://');
    final prepared = await _prepareEditedSubtitleContent(
      targetPath: trackPath,
      sourcePath: sourcePath,
      cues: cues,
      originalTrack: originalTrack,
    );
    final bytes = prepared.bytes;
    final content = prepared.content;
    final editedBytes = prepared.editedBytes;
    final parsed = prepared.parsed;
    if (managesOnline(trackPath)) {
      if (_customPaths[key] != selectedPath ||
          !listEquals(
            bytes,
            await _fileCacheGateway.readDocumentBytes(sourcePath),
          )) {
        throw const SubtitleSourceChanged();
      }
      return _saveOnline(
        trackPath,
        editedBytes,
        path.extension(sourcePath),
        name: 'edited${path.extension(sourcePath)}',
        kind: 'edited',
        editing: sourcePath,
      );
    }
    if (isContent) {
      if (_customPaths[key] != selectedPath ||
          !_editingDocumentPaths.add(sourcePath)) {
        throw const SubtitleSourceChanged();
      }
      try {
        final savedPath = await _fileCacheGateway.writeTrackSubtitle(
          trackPath: trackPath,
          groupKey: _trackResolver(trackPath)?.groupKey,
          path: sourcePath,
          bytes: editedBytes,
          expectedRevision: sha256.convert(bytes).toString(),
        );
        final selectionChanged = _customPaths[key] != selectedPath;
        var bindingsChanged = false;
        if (savedPath != sourcePath) {
          _customPaths.updateAll((_, value) {
            if (value != sourcePath) return value;
            bindingsChanged = true;
            return savedPath;
          });
        }
        if (bindingsChanged) await _persistCustomPaths();
        // The native transaction already validated the committed bytes. A
        // separate provider read may fail even though the edit was committed.
        final saved = SubtitleTrack(
          sourcePath: savedPath,
          cues: parsed.cues,
          sourceRevision: parsed.sourceRevision,
        );
        final expectedPath = selectedPath == sourcePath
            ? savedPath
            : selectedPath;
        if (selectionChanged || _customPaths[key] != expectedPath) {
          if (bindingsChanged) _notifyIfActive();
          return saved.withOffset(getOffset(trackPath));
        }
        return _applySubtitle(trackPath, saved, availabilityChanged: false);
      } on PlatformException catch (error) {
        if (error.code == 'subtitle_source_changed') {
          throw const SubtitleSourceChanged();
        }
        rethrow;
      } finally {
        _editingDocumentPaths.remove(sourcePath);
      }
    }
    final latestBytes = await _fileCacheGateway.readDocumentBytes(sourcePath);
    if (!listEquals(bytes, latestBytes)) throw const SubtitleSourceChanged();
    await _writeSubtitleContent(File(sourcePath), content);
    final savedFromFile = await _loadFromFile(sourcePath);
    if (savedFromFile == null) {
      throw StateError('Edited subtitle file could not be read');
    }
    return _applySubtitle(trackPath, savedFromFile, availabilityChanged: false);
  }

  SubtitleTrack _applySubtitle(
    String trackPath,
    SubtitleTrack subtitle, {
    bool availabilityChanged = true,
  }) {
    final key = _trackKey(trackPath);
    _automaticRetries.remove(key);
    final edited = subtitle.withOffset(getOffset(trackPath));
    _trackRevisions[key] = (_trackRevisions[key] ?? 0) + 1;
    _putCachedTrack(key, trackPath, edited, _subtitleSource(trackPath));
    _onTrackLoaded?.call(trackPath, edited);
    _notifyIfActive(availabilityChanged: availabilityChanged);

    return edited;
  }

  static void _validateCues(
    String trackPath,
    List<SubtitleCue> cues, {
    bool allowEmpty = false,
    bool allowExistingTiming = false,
  }) {
    if (trackPath.isEmpty || (cues.isEmpty && !allowEmpty)) {
      throw ArgumentError('A track and subtitle cues are required.');
    }
    for (var index = 0; index < cues.length; index++) {
      final cue = cues[index];
      if (cue.start < Duration.zero ||
          cue.end <= cue.start ||
          cue.text.trim().isEmpty ||
          (!allowExistingTiming &&
              index > 0 &&
              cue.start < cues[index - 1].end)) {
        throw ArgumentError(
          'Subtitle cues must be ordered and non-overlapping.',
        );
      }
    }
  }

  static String _srtContent(List<SubtitleCue> cues, {bool webVtt = false}) {
    final content = cues.indexed
        .map((entry) {
          final (index, cue) = entry;
          final start = _srtTime(cue.start);
          final end = _srtTime(cue.end);
          final timing = webVtt
              ? '${start.replaceAll(',', '.')} --> ${end.replaceAll(',', '.')}'
              : '$start --> $end';
          var text = cue.text.trim();
          final original = cue.originalText;
          if (!webVtt && original != null) {
            if (text == original) {
              text = '$original\n$subtitleTranslationBoundary';
            } else if (text.startsWith('$original\n')) {
              text =
                  '$original\n$subtitleTranslationBoundary${text.substring(original.length + 1)}';
            }
          }
          return '${index + 1}\n$timing\n$text';
        })
        .join('\n\n');
    return '${webVtt ? 'WEBVTT\n\n' : ''}$content\n';
  }

  static String _lrcContent(List<SubtitleCue> cues) {
    final lines = <String>[];
    for (final cue in cues) {
      for (final line in cue.text.trim().split('\n')) {
        lines.add('[${_lrcTime(cue.start)}]$line');
      }
      lines.add('[${_lrcTime(cue.end)}]');
    }
    return '${lines.join('\n')}\n';
  }

  static String _editedSubtitleContent(
    String sourcePath,
    String original,
    List<SubtitleCue> originalCues,
    List<SubtitleCue> cues,
  ) {
    var extension = path.extension(sourcePath).toLowerCase();
    if (!const {
      '.srt',
      '.lrc',
      '.vtt',
      '.webvtt',
      '.ass',
      '.ssa',
    }.contains(extension)) {
      final raw = original.trimLeft().replaceFirst('\uFEFF', '');
      if (raw.startsWith('WEBVTT')) {
        extension = '.vtt';
      } else if (_assEventsHeaderPattern.hasMatch(raw)) {
        extension = '.ass';
      } else if (_lrcTimestampDetectPattern.hasMatch(raw)) {
        extension = '.lrc';
      } else {
        extension = '.srt';
      }
    }
    if (cues.isEmpty && extension != '.ass' && extension != '.ssa') return '\n';
    return switch (extension) {
      '.lrc' => _lrcContent(cues),
      '.vtt' || '.webvtt' => _srtContent(cues, webVtt: true),
      '.srt' => _srtContent(cues),
      '.ass' || '.ssa' => _assContent(original, originalCues, cues),
      _ => throw StateError('Unsupported subtitle format: $extension'),
    };
  }

  static String _assContent(
    String original,
    List<SubtitleCue> originalCues,
    List<SubtitleCue> cues,
  ) {
    final lines = original.replaceAll('\r\n', '\n').split('\n');
    final originalByLine = {
      for (final cue in originalCues) ?cue.assSourceLine: cue,
    };
    final editedByLine = <int, SubtitleCue>{};
    final insertBeforeLine = <int, List<SubtitleCue>>{};
    var pendingNewCues = <SubtitleCue>[];
    for (final cue in cues) {
      final line = cue.assSourceLine;
      if (line == null) {
        pendingNewCues.add(cue);
      } else {
        editedByLine[line] = cue;
        if (pendingNewCues.isNotEmpty) {
          insertBeforeLine[line] = pendingNewCues;
          pendingNewCues = [];
        }
      }
    }
    var inEvents = false;
    List<String>? columns;
    List<String>? defaultColumns;
    final kept = <String>[];
    var insertionIndex = -1;
    for (final (index, line) in lines.indexed) {
      final trimmed = line.trim().replaceFirst('\uFEFF', '');
      if (trimmed.startsWith('[')) {
        inEvents = trimmed.toLowerCase() == '[events]';
        columns = null;
      }
      if (inEvents && trimmed.toLowerCase().startsWith('format:')) {
        columns = trimmed
            .substring(7)
            .split(',')
            .map((column) => column.trim().toLowerCase())
            .toList();
        defaultColumns = columns;
        insertionIndex = kept.length + 1;
      }
      final previous = originalByLine[index];
      if (previous == null) {
        kept.add(line);
        continue;
      }
      final cue = editedByLine.remove(index);
      if (cue == null) continue;
      if (columns == null || !trimmed.toLowerCase().startsWith('dialogue:')) {
        throw StateError('ASS dialogue changed while editing');
      }
      final start = columns.indexOf('start');
      final end = columns.indexOf('end');
      final text = columns.indexOf('text');
      final values = line.substring(line.indexOf(':') + 1).split(',');
      if (start < 0 ||
          end < 0 ||
          text != columns.length - 1 ||
          values.length < columns.length) {
        throw StateError('Unsupported ASS event format');
      }
      if (cue.start != previous.start) values[start] = _assTime(cue.start);
      if (cue.end != previous.end) values[end] = _assTime(cue.end);
      if (cue.text != previous.text) {
        values.replaceRange(text, values.length, [
          cue.text.trim().replaceAll('\n', r'\N'),
        ]);
      }
      for (final inserted in insertBeforeLine[index] ?? const <SubtitleCue>[]) {
        kept.add(_newAssDialogue(columns, inserted));
      }
      kept.add(
        '${line.substring(0, line.indexOf(':') + 1)}${values.join(',')}',
      );
      insertionIndex = kept.length;
    }
    if (editedByLine.isNotEmpty ||
        defaultColumns == null ||
        insertionIndex < 0) {
      throw StateError('Unsupported ASS event format');
    }
    kept.insertAll(insertionIndex, [
      for (final cue in pendingNewCues) _newAssDialogue(defaultColumns, cue),
    ]);
    return kept.join('\n');
  }

  static String _newAssDialogue(List<String> columns, SubtitleCue cue) {
    final fields = columns.map(
      (column) => switch (column) {
        'start' => _assTime(cue.start),
        'end' => _assTime(cue.end),
        'text' => cue.text.trim().replaceAll('\n', r'\N'),
        'style' => 'Default',
        'marked' => 'Marked=0',
        'layer' || 'marginl' || 'marginr' || 'marginv' => '0',
        _ => '',
      },
    );
    return 'Dialogue: ${fields.join(',')}';
  }

  static String _assTime(Duration duration) {
    final time = _srtTime(duration).replaceAll(',', '.');
    return time.substring(0, time.length - 1);
  }

  static String _lrcTime(Duration duration) {
    final milliseconds = duration.inMilliseconds;
    final minutes = milliseconds ~/ 60000;
    final seconds = (milliseconds ~/ 1000) % 60;
    final millis = milliseconds % 1000;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}.${millis.toString().padLeft(3, '0')}';
  }

  static Future<void> _writeSubtitleContent(
    File destFile,
    String content,
  ) async {
    final tempFile = File('${destFile.path}.tmp');
    final backupFile = File('${destFile.path}.bak');
    var committed = false;
    var backedUp = false;
    try {
      await tempFile.writeAsString(content, flush: true);
      if (await backupFile.exists()) await backupFile.delete();
      if (await destFile.exists()) {
        await destFile.rename(backupFile.path);
        backedUp = true;
      }
      await tempFile.rename(destFile.path);
      committed = true;
      if (backedUp && await backupFile.exists()) {
        try {
          await backupFile.delete();
        } catch (error, stackTrace) {
          AppLogService.warning(
            'subtitle_backup_cleanup_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    } catch (_) {
      if (!committed && backedUp && await backupFile.exists()) {
        try {
          await backupFile.rename(destFile.path);
        } catch (rollbackError, rollbackStack) {
          AppLogService.warning(
            'subtitle_write_rollback_failed',
            error: rollbackError,
            stackTrace: rollbackStack,
          );
        }
      }
      rethrow;
    } finally {
      if (!committed && await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {
          // Best-effort cleanup of temp file after failed write.
        }
      }
    }
  }

  static String _srtTime(Duration duration) {
    final milliseconds = duration.inMilliseconds;
    final hours = milliseconds ~/ 3600000;
    final minutes = (milliseconds ~/ 60000) % 60;
    final seconds = (milliseconds ~/ 1000) % 60;
    final millis = milliseconds % 1000;
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')},${millis.toString().padLeft(3, '0')}';
  }

  static Future<Directory> _defaultSubtitlesDirectory() async {
    final supportDir = await getApplicationSupportDirectory();
    final dir = Directory(path.join(supportDir.path, 'imported_subtitles'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<Directory> _defaultRemoteSubtitlesDirectory() async {
    final temporary = await getTemporaryDirectory();
    return Directory(path.join(temporary.path, 'asmr_subtitles'));
  }

  Future<void> reloadPersistedOffsets() async {
    if (_disposed) return;
    await _settingsReady;
    if (_disposed) return;
    try {
      final rawOffsets = await AppPreferences.getStringList(
        'subtitle_track_offsets',
      );
      if (rawOffsets == null || _disposed) return;
      var changed = false;
      for (final item in rawOffsets) {
        final idx = item.lastIndexOf('|');
        if (idx <= 0) continue;
        final rawTrackKey = item.substring(0, idx);
        final ms = int.tryParse(item.substring(idx + 1));
        if (ms == null || rawTrackKey.isEmpty) continue;
        final key = PathMatcher.equivalenceKey(rawTrackKey);
        if (!_offsets.containsKey(key)) {
          _offsets[key] = Duration(milliseconds: ms);
          _offsetRawPaths[key] = rawTrackKey;
          changed = true;
        }
      }
      if (changed && !_disposed) notifyListeners();
    } catch (error, stack) {
      AppLogService.warning(
        'Failed to reload persisted subtitle offsets',
        error: error,
        stackTrace: stack,
      );
    }
  }

  Future<void> _loadPersistedSettings() async {
    try {
      final rawOffsets = await AppPreferences.getStringList(
        'subtitle_track_offsets',
      );
      if (rawOffsets != null) {
        for (final item in rawOffsets) {
          final idx = item.lastIndexOf('|');
          if (idx > 0) {
            final rawTrackKey = item.substring(0, idx);
            final ms = int.tryParse(item.substring(idx + 1));
            if (ms != null && rawTrackKey.isNotEmpty) {
              final key = PathMatcher.equivalenceKey(rawTrackKey);
              if (!_offsets.containsKey(key)) {
                _offsets[key] = Duration(milliseconds: ms);
                _offsetRawPaths[key] = rawTrackKey;
              }
            }
          }
        }
      }
      final rawCustom = await AppPreferences.getStringList(
        'subtitle_custom_paths',
      );
      if (rawCustom != null) {
        for (final item in rawCustom) {
          String? rawTrackKey;
          String? customPath;
          if (item.startsWith('{')) {
            try {
              final decoded = jsonDecode(item);
              if (decoded is Map) {
                final track = decoded['track'];
                final pathValue = decoded['path'];
                if (track is String && pathValue is String) {
                  rawTrackKey = track;
                  customPath = pathValue;
                }
              }
            } catch (_) {
              // Fall back to legacy delimiter parsing (e.g. a legacy path
              // literally starting with '{').
            }
          }
          if (rawTrackKey == null || customPath == null) {
            final idx = item.lastIndexOf('|');
            if (idx > 0) {
              rawTrackKey = item.substring(0, idx);
              customPath = item.substring(idx + 1);
            }
          }
          if (rawTrackKey != null &&
              customPath != null &&
              rawTrackKey.isNotEmpty &&
              customPath.isNotEmpty) {
            final key = PathMatcher.equivalenceKey(rawTrackKey);
            if (!_customPaths.containsKey(key)) {
              _customPaths[key] = customPath;
              _customRawPaths[key] = rawTrackKey;
            }
          }
        }
      }
    } catch (error, stack) {
      AppLogService.warning(
        'Failed to load persisted subtitle settings',
        error: error,
        stackTrace: stack,
      );
    }
  }

  void _schedulePersistOffsets() {
    _persistOffsetsTimer?.cancel();
    _persistOffsetsTimer = Timer(_persistOffsetsDebounce, () {
      _persistOffsetsTimer = null;
      unawaited(_persistOffsets());
    });
  }

  Future<void> _flushPendingOffsets() async {
    final timer = _persistOffsetsTimer;
    if (timer != null) {
      timer.cancel();
      _persistOffsetsTimer = null;
    }
    if (_offsetPersistInFlight != null) {
      await _offsetPersistInFlight;
    }
    if (_pendingOnlineOffsets.isNotEmpty || _localOffsetsDirty) {
      await _persistOffsets();
    }
  }

  Future<void> _persistOffsets() {
    final active = _offsetPersistInFlight;
    if (active != null) {
      return active.then((_) {
        if (_pendingOnlineOffsets.isNotEmpty || _localOffsetsDirty) {
          return _persistOffsets();
        }
      });
    }
    final run = _drainOffsetPersistence();
    _offsetPersistInFlight = run;
    return run.whenComplete(() {
      if (identical(_offsetPersistInFlight, run)) {
        _offsetPersistInFlight = null;
      }
    });
  }

  Future<void> _drainOffsetPersistence() async {
    while (_pendingOnlineOffsets.isNotEmpty || _localOffsetsDirty) {
      final pending = Map.of(_pendingOnlineOffsets);
      var onlineFailed = false;
      for (final entry in pending.entries) {
        try {
          await _onlineStore!.setOffset(entry.key, entry.value);
          if (_pendingOnlineOffsets[entry.key] == entry.value) {
            _pendingOnlineOffsets.remove(entry.key);
          }
        } catch (error, stack) {
          onlineFailed = true;
          AppLogService.warning(
            'online_subtitle_offset_failed',
            error: error,
            stackTrace: stack,
          );
        }
      }
      if (_localOffsetsDirty) {
        final revision = _localOffsetsRevision;
        final list = _offsets.entries
            .where((e) => !e.key.startsWith('online:'))
            .map(
              (e) =>
                  '${_offsetRawPaths[e.key] ?? e.key}|${e.value.inMilliseconds}',
            )
            .toList(growable: false);
        final saved = await AppPreferences.setStringList(
          'subtitle_track_offsets',
          list,
        );
        if (saved && _localOffsetsRevision == revision) {
          _localOffsetsDirty = false;
        } else if (!saved) {
          break;
        }
      }
      if (onlineFailed && !_localOffsetsDirty) {
        break;
      }
    }
  }

  Future<void> _persistCustomPaths({bool throwOnFailure = false}) async {
    await _flushPendingOffsets();
    final list = _customPaths.entries
        .where((e) => !e.key.startsWith('online:'))
        .map(
          (e) => jsonEncode(<String, String>{
            'track': _customRawPaths[e.key] ?? e.key,
            'path': e.value,
          }),
        )
        .toList(growable: false);
    final saved = await AppPreferences.setStringList(
      'subtitle_custom_paths',
      list,
    );
    if (!saved && throwOnFailure) {
      throw StateError('Failed to save subtitle file selection');
    }
  }

  Future<void> shutdown() async {
    if (_disposed) return;
    try {
      await _flushPendingOffsets();
      if (_pendingOnlineOffsets.isNotEmpty) await _persistOffsets();
    } finally {
      dispose();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    final job = _generationJob;
    if (job != null && job.status == SubtitleGenerationStatus.running) {
      job._cancelRequested = true;
      if (!job._cancellation.isCompleted) job._cancellation.complete();
    }
    final timer = _persistOffsetsTimer;
    if (timer != null) {
      timer.cancel();
      _persistOffsetsTimer = null;
      unawaited(_persistOffsets());
    }
    final remoteTextService = _remoteTextService;
    _remoteTextService = null;
    if (remoteTextService != null) {
      unawaited(remoteTextService.dispose());
    }
    _aiEngine.dispose();
    super.dispose();
  }

  Future<SubtitleTrack?> load(String trackPath) =>
      _load(trackPath, automatic: false);

  Future<SubtitleTrack?> loadForEditing(String trackPath) =>
      _load(trackPath, automatic: false, reload: true);

  Future<SubtitleTrack?> _load(
    String trackPath, {
    required bool automatic,
    _SubtitleSource? validatedSource,
    bool reload = false,
  }) {
    if (_disposed) return SynchronousFuture<SubtitleTrack?>(null);
    final key = _trackKey(trackPath);
    var source = validatedSource ?? _refreshSubtitleSource(trackPath, key: key);
    if (!reload && _tracks.containsKey(key)) {
      _touchCachedTrack(key);
      return _results.putIfAbsent(
        key,
        () => SynchronousFuture<SubtitleTrack?>(_tracks[key]),
      );
    }
    final existing = _loading[key];
    if (existing != null) return existing;
    final retry = _automaticRetries[key];
    if (automatic &&
        retry != null &&
        retry.source == source &&
        _now().isBefore(retry.retryAt)) {
      return SynchronousFuture<SubtitleTrack?>(null);
    }
    _automaticRetries.remove(key);
    final requestGeneration = _generation;
    final requestRevision = _trackRevisions[key] ?? 0;
    late final Future<SubtitleTrack?> task;
    task = () async {
      try {
        await _settingsReady;
        if (_disposed) return null;
        if (managesOnline(trackPath)) {
          await _restoreOnline(
            trackPath,
            key,
            () =>
                identical(_loading[key], task) &&
                requestRevision == (_trackRevisions[key] ?? 0) &&
                key == _trackKey(trackPath),
          );
          if (!identical(_loading[key], task) || key != _trackKey(trackPath)) {
            return trackSync(trackPath);
          }
        }
        source = _subtitleSource(trackPath);
        if (identical(_loading[key], task)) {
          _loadingSources[key] = source;
        }
        final track = _trackResolver(trackPath);
        final hadCustomPath = source.$5 != null;
        final subtitleTrack =
            await (_subtitleLoader?.call(trackPath, track) ??
                _loadTrack(
                  trackPath,
                  track,
                  isCurrent: () =>
                      !_disposed &&
                      requestGeneration == _generation &&
                      identical(_loading[key], task) &&
                      source == _subtitleSource(trackPath),
                  onMissingCustomPath: () {
                    source = (source.$1, source.$2, source.$3, source.$4, null);
                    if (identical(_loading[key], task)) {
                      _loadingSources[key] = source;
                    }
                  },
                ));
        if (_disposed) return subtitleTrack;
        if (requestRevision != (_trackRevisions[key] ?? 0)) {
          return trackSync(trackPath);
        }
        if (source != _subtitleSource(trackPath)) {
          return trackSync(trackPath);
        }
        if (requestGeneration != _generation ||
            !identical(_loading[key], task)) {
          return subtitleTrack;
        }
        final cachedTrack = _tracks[key];
        if (reload &&
            cachedTrack != null &&
            subtitleTrack != null &&
            cachedTrack.sourceRevision != null &&
            cachedTrack.sourceRevision == subtitleTrack.sourceRevision &&
            cachedTrack.sourcePath == subtitleTrack.sourcePath &&
            cachedTrack.offset == subtitleTrack.offset &&
            _resultSources[key] == source) {
          // Editing still checks the current source. Reusing an unchanged
          // track keeps the playback view and overlay from reloading it.
          _touchCachedTrack(key);
          return cachedTrack;
        }
        if (subtitleTrack != null ||
            (!_hasRemoteSubtitleUrl(track) &&
                !_selectedOriginals.containsKey(key))) {
          _putCachedTrack(key, trackPath, subtitleTrack, source);
        } else {
          // Progress-driven consumers may revisit a failed URL every tick.
          // Explicit loads bypass this temporary cooldown.
          _automaticRetries[key] = (
            source: source,
            retryAt: _now().add(_automaticRetryInterval),
          );
          if (_automaticRetries.length > 20) {
            _automaticRetries.remove(_automaticRetries.keys.first);
          }
        }
        _onTrackLoaded?.call(trackPath, subtitleTrack);
        _notifyIfActive(
          availabilityChanged:
              (cachedTrack != null) != (subtitleTrack != null) ||
              (hadCustomPath && source.$5 == null),
        );
        return subtitleTrack;
      } finally {
        if (identical(_loading[key], task)) {
          unawaited(_loading.remove(key));
          _loadingSources.remove(key);
        }
      }
    }();
    _loading[key] = task;
    _loadingSources[key] = source;
    return task;
  }

  SubtitleTrack? trackSync(String trackPath) {
    final key = _trackKey(trackPath);
    _refreshSubtitleSource(trackPath, key: key);
    if (!_tracks.containsKey(key)) return null;
    _touchCachedTrack(key);
    return _tracks[key];
  }

  String? _lastSourceKey;
  MusicTrack? _lastSourceTrack;
  Map<String, dynamic>? _lastSourceRemoteMetadata;
  String? _lastSourceCustomPath;
  String? _lastSelectedOriginal;
  _SubtitleSource? _lastSourceValue;

  _SubtitleSource _refreshSubtitleSource(String trackPath, {String? key}) {
    final trackKey = key ?? _trackKey(trackPath);
    final resolvedTrack = _trackResolver(trackPath);
    final metadata = resolvedTrack?.remoteMetadata;
    final customPath = _customPaths[trackKey];
    final _SubtitleSource source;
    if (_lastSourceValue != null &&
        _lastSourceKey == trackKey &&
        identical(_lastSourceTrack, resolvedTrack) &&
        identical(_lastSourceRemoteMetadata, metadata) &&
        _lastSourceCustomPath == customPath &&
        _lastSelectedOriginal == _selectedOriginals[trackKey]) {
      source = _lastSourceValue!;
    } else {
      source = _sourceForTrack(resolvedTrack, trackKey);
      _lastSelectedOriginal = _selectedOriginals[trackKey];
      _lastSourceKey = trackKey;
      _lastSourceTrack = resolvedTrack;
      _lastSourceRemoteMetadata = metadata;
      _lastSourceCustomPath = customPath;
      _lastSourceValue = source;
    }
    if (_resultSources.containsKey(trackKey) &&
        _resultSources[trackKey] != source) {
      _tracks.remove(trackKey);
      _trackRawPaths.remove(trackKey);
      unawaited(_results.remove(trackKey));
      _resultSources.remove(trackKey);
      if (_mostRecentTrackKey == trackKey) _mostRecentTrackKey = null;
    }
    if (_loadingSources.containsKey(trackKey) &&
        _loadingSources[trackKey] != source) {
      unawaited(_loading.remove(trackKey));
      _loadingSources.remove(trackKey);
    }
    return source;
  }

  _SubtitleSource _subtitleSource(String trackPath) =>
      _sourceForTrack(_trackResolver(trackPath), _trackKey(trackPath));

  _SubtitleSource _sourceForTrack(MusicTrack? track, String key) {
    final metadata = track == null
        ? null
        : _selectedRemoteTrack(track, key).remoteMetadata;
    return (
      metadata?['subtitleUrl']?.toString(),
      metadata?['subtitleExtension']?.toString(),
      metadata?['subtitleSourcePath']?.toString(),
      metadata?['subtitleTitle']?.toString(),
      _customPaths[key],
    );
  }

  String? textAt(
    String trackPath,
    Duration position, {
    SubtitleTrack? subtitleTrack,
    bool persistent = false,
  }) {
    return _textAt(subtitleTrack ?? trackSync(trackPath), position, persistent);
  }

  ({String? text, Future<SubtitleTrack?>? loading}) readPlaybackSubtitle(
    String trackPath,
    Duration position, {
    bool loadIfMissing = true,
    bool loadOnTrackChange = false,
    bool automatic = true,
  }) {
    final key = _trackKey(trackPath);
    final source = _refreshSubtitleSource(trackPath, key: key);
    final hasCached = _tracks.containsKey(key);
    if (hasCached) _touchCachedTrack(key);
    final track = hasCached ? _tracks[key] : null;
    final shouldLoad =
        loadIfMissing &&
        (loadOnTrackChange ||
            (track == null && !hasCached && !_loading.containsKey(key)));
    return (
      text: _textAt(track, position, false),
      loading: shouldLoad
          ? _load(trackPath, automatic: automatic, validatedSource: source)
          : null,
    );
  }

  SubtitleTrack? _cachedTextTrack;
  bool _cachedTextPersistent = false;
  SubtitleCue? _cachedTextCue;
  String? _cachedTextValue;
  bool _cachedWindowValid = false;
  Duration? _cachedWindowStart;
  Duration? _cachedWindowEnd;

  String? _textAt(SubtitleTrack? track, Duration position, bool persistent) {
    if (track == null) return null;
    final effectivePosition = position - track.offset;
    if (identical(track, _cachedTextTrack) &&
        persistent == _cachedTextPersistent &&
        _cachedWindowValid &&
        (_cachedWindowStart == null ||
            effectivePosition >= _cachedWindowStart!) &&
        (_cachedWindowEnd == null || effectivePosition < _cachedWindowEnd!)) {
      return _cachedTextValue;
    }
    final resolved = track.cueWindowAt(position, persistent: persistent);
    final cue = resolved.cue;
    final sameTrackAndCue =
        identical(track, _cachedTextTrack) &&
        persistent == _cachedTextPersistent &&
        identical(cue, _cachedTextCue);
    _cachedTextTrack = track;
    _cachedTextPersistent = persistent;
    _cachedTextCue = cue;
    if (!sameTrackAndCue) {
      final text = cue?.text.trim();
      _cachedTextValue = text == null || text.isEmpty ? null : text;
    }
    _cachedWindowValid = true;
    _cachedWindowStart = resolved.validStart;
    _cachedWindowEnd = resolved.validEnd;
    return _cachedTextValue;
  }

  void clear() {
    _generation++;
    _loading.clear();
    _trackRevisions.clear();
    _tracks.clear();
    _trackRawPaths.clear();
    _results.clear();
    _resultSources.clear();
    _loadingSources.clear();
    _automaticRetries.clear();
    _mostRecentTrackKey = null;
    _cachedTextTrack = null;
    _cachedTextCue = null;
    _cachedTextValue = null;
    _cachedWindowValid = false;
    _cachedWindowStart = null;
    _cachedWindowEnd = null;
    _notifyIfActive(availabilityChanged: true);
  }

  Future<SubtitleTrack?> _loadTrack(
    String trackPath,
    MusicTrack? track, {
    required bool Function() isCurrent,
    required void Function() onMissingCustomPath,
  }) async {
    SubtitleTrack? loaded;
    final key = _trackKey(trackPath);
    final customPath = _customPaths[key];
    if (customPath != null) {
      final result = await _loadCustomFromFile(customPath);
      loaded = result.track;
      if (loaded == null &&
          result.confirmedMissing &&
          !managesOnline(trackPath) &&
          !_editingDocumentPaths.contains(customPath) &&
          _customPaths[key] == customPath) {
        _customPaths.remove(key);
        _customRawPaths.remove(key);
        onMissingCustomPath();
        await _persistCustomPaths();
      }
    }
    if (loaded == null) {
      if (trackPath.startsWith('content://')) {
        loaded = await _loadContentTrack(trackPath, track);
      } else if (track?.isRemoteMedia == true && track != null) {
        loaded = await _loadAsmrTrack(
          _selectedRemoteTrack(track, key),
          isCurrent: isCurrent,
        );
      } else {
        final file = await findSubtitleFileForAudio(trackPath);
        if (file != null) loaded = await _loadFromFile(file.path);
      }
    }
    if (loaded != null) {
      final offset = getOffset(trackPath);
      if (offset != Duration.zero) {
        loaded = loaded.withOffset(offset);
      }
    }
    return loaded;
  }

  Future<({SubtitleTrack? track, bool confirmedMissing})> _loadCustomFromFile(
    String filePath,
  ) async {
    try {
      final bytes = await _fileCacheGateway.readDocumentBytes(filePath);
      if (bytes == null) {
        final confirmedMissing = await _isConfirmedMissingSubtitlePath(
          filePath,
        );
        return (track: null, confirmedMissing: confirmedMissing);
      }
      final parsed = await _parseSubtitleBytes(
        sourcePath: filePath,
        bytes: bytes,
        extension: path.extension(filePath).toLowerCase(),
        allowEmpty: true,
      );
      return (track: parsed, confirmedMissing: false);
    } catch (error, stackTrace) {
      AppLogService.warning(
        'custom_subtitle_file_load_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return (track: null, confirmedMissing: false);
    }
  }

  Future<bool> _isConfirmedMissingSubtitlePath(String filePath) async {
    if (PathMatcher.isContentUri(filePath)) {
      try {
        return await _fileCacheGateway.documentPathExistence(filePath) == false;
      } catch (_) {
        return false;
      }
    }
    try {
      return await FileSystemEntity.type(filePath) ==
          FileSystemEntityType.notFound;
    } on FileSystemException {
      return false;
    }
  }

  Future<SubtitleTrack?> _loadFromFile(String filePath) async =>
      (await _loadCustomFromFile(filePath)).track;

  static Future<SubtitleTrack?> _parseSubtitleBytes({
    required String sourcePath,
    required Uint8List bytes,
    required String extension,
    bool allowEmpty = false,
  }) => Isolate.run(() {
    final raw = decodeWorkText(bytes).text;
    if (allowEmpty) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed == 'WEBVTT') {
        return SubtitleTrack(
          sourcePath: sourcePath,
          cues: const [],
          sourceRevision: subtitleSourceRevision(raw),
        );
      }
    }
    return parseSubtitleTrackSync(
      sourcePath: sourcePath,
      raw: raw,
      extension: extension,
    );
  });

  static Future<({String raw, SubtitleTrack? track})>
  _decodeAndParseSubtitleBytes({
    required String sourcePath,
    required Uint8List bytes,
    required String extension,
  }) => Isolate.run(() {
    final raw = decodeWorkText(bytes).text;
    final trimmed = raw.trim();
    final track = trimmed.isEmpty || trimmed == 'WEBVTT'
        ? SubtitleTrack(
            sourcePath: sourcePath,
            cues: const [],
            sourceRevision: subtitleSourceRevision(raw),
          )
        : parseSubtitleTrackSync(
            sourcePath: sourcePath,
            raw: raw,
            extension: extension,
          );
    return (raw: raw, track: track);
  });

  bool _hasRemoteSubtitleUrl(MusicTrack? track) {
    if (track?.isRemoteMedia != true) return false;
    return track?.remoteMetadata?['subtitleUrl']
            ?.toString()
            .trim()
            .isNotEmpty ==
        true;
  }

  void _putCachedTrack(
    String trackKey,
    String rawTrackPath,
    SubtitleTrack? track,
    _SubtitleSource source,
  ) {
    _tracks.remove(trackKey);
    _tracks[trackKey] = track;
    _trackRawPaths[trackKey] = rawTrackPath;
    _mostRecentTrackKey = trackKey;
    _resultSources[trackKey] = source;
    _results[trackKey] = SynchronousFuture<SubtitleTrack?>(track);
    _trimResults();
  }

  void _touchCachedTrack(String trackKey) {
    if (_mostRecentTrackKey == trackKey || !_tracks.containsKey(trackKey)) {
      return;
    }
    final track = _tracks.remove(trackKey);
    _tracks[trackKey] = track;
    _mostRecentTrackKey = trackKey;
  }

  void _trimResults() {
    while (_tracks.length > 20) {
      final oldestKey = _tracks.keys.first;
      _tracks.remove(oldestKey);
      _trackRawPaths.remove(oldestKey);
      _resultSources.remove(oldestKey);
      unawaited(_results.remove(oldestKey));
      if (_mostRecentTrackKey == oldestKey) {
        _mostRecentTrackKey = null;
      }
    }
  }

  Future<SubtitleTrack?> _loadContentTrack(
    String trackPath,
    MusicTrack? track,
  ) async {
    if (identical(_fileCacheGateway, FileCachePlatformGateway.instance) &&
        !AppPlatform.isAndroid) {
      return null;
    }
    try {
      final raw = await _fileCacheGateway.resolveTrackSubtitle(
        path: trackPath,
        groupKey: track?.groupKey,
      );
      if (raw == null) return null;
      final text = raw['text']?.toString();
      final extension = raw['extension']?.toString();
      final sourcePath = raw['sourcePath']?.toString();
      if (text == null ||
          sourcePath == null ||
          sourcePath.isEmpty ||
          extension == null ||
          extension.isEmpty) {
        return null;
      }
      if (text.trim().isEmpty) {
        return SubtitleTrack(
          sourcePath: sourcePath,
          cues: const [],
          sourceRevision: subtitleSourceRevision(text),
        );
      }
      return parseSubtitleTrackFromRaw(
        sourcePath: sourcePath,
        raw: text,
        extension: extension,
      );
    } catch (error, stackTrace) {
      AppLogService.warning(
        'content_subtitle_load_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<SubtitleTrack?> _loadAsmrTrack(
    MusicTrack track, {
    required bool Function() isCurrent,
  }) async {
    final metadata = track.remoteMetadata;
    if (metadata == null) return null;
    final subtitleUrl = metadata['subtitleUrl']?.toString().trim() ?? '';
    if (subtitleUrl.isEmpty) return null;
    final subtitleExtension = _resolveAsmrSubtitleExtension(
      metadata['subtitleExtension']?.toString().trim(),
      subtitleUrl: subtitleUrl,
      subtitleSourcePath: metadata['subtitleSourcePath']?.toString(),
      subtitleTitle: metadata['subtitleTitle']?.toString(),
    );
    try {
      final dir = await _remoteSubtitlesDirectoryResolver();
      final safeKey = sha256
          .convert(
            utf8.encode(
              json.encode([
                track.path,
                subtitleUrl,
                metadata['subtitleExtension']?.toString(),
                metadata['subtitleSourcePath']?.toString(),
                metadata['subtitleTitle']?.toString(),
              ]),
            ),
          )
          .toString();
      final localFile = File(
        path.join(
          dir.path,
          '$safeKey-remote${subtitleExtension.isEmpty ? '.txt' : subtitleExtension}',
        ),
      );
      final lease = AppCacheService.protectPaths([
        localFile.path,
        '${localFile.path}.tmp',
        '${localFile.path}.bak',
      ]);
      try {
        await dir.create(recursive: true);
        final cached = await _loadFromFile(localFile.path);
        if (cached != null) {
          if (!isCurrent()) return null;
          await localFile.setLastModified(DateTime.now());
          return isCurrent() ? cached : null;
        }
        if (_disposed) return null;
        final textService = _remoteTextService ??= WorkTextService(
          platformGateway: _fileCacheGateway,
        );
        final bytes = await textService.readDocumentBytes(
          WorkTextFile(
            name: metadata['subtitleTitle']?.toString() ?? 'subtitle',
            relativePath: metadata['subtitleSourcePath']?.toString() ?? '',
            path: subtitleUrl,
          ),
        );
        if (bytes == null || bytes.isEmpty || !isCurrent()) return null;
        final decoded = await _decodeAndParseSubtitleBytes(
          sourcePath: localFile.path,
          bytes: bytes,
          extension: path.extension(localFile.path).toLowerCase(),
        );
        if (!isCurrent()) return null;
        await _writeSubtitleContent(localFile, decoded.raw);
        AppCacheService.scheduleEnforce();
        return isCurrent() ? decoded.track : null;
      } finally {
        lease.release();
      }
    } catch (error, stackTrace) {
      AppLogService.warning(
        'asmr_subtitle_load_failed',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  String _resolveAsmrSubtitleExtension(
    String? metadataExtension, {
    required String subtitleUrl,
    String? subtitleSourcePath,
    String? subtitleTitle,
  }) {
    final normalized = _normalizedSubtitleExtension(metadataExtension ?? '');
    if (normalized.isNotEmpty) return normalized;
    for (final candidate in <String?>[
      subtitleSourcePath,
      subtitleTitle,
      subtitleUrl,
    ]) {
      final resolved = _normalizedSubtitleExtension(
        _subtitleExtensionFromCandidate(candidate),
      );
      if (resolved.isNotEmpty) return resolved;
    }
    return '';
  }

  String _normalizedSubtitleExtension(String extension) {
    final trimmed = extension.trim().toLowerCase();
    if (trimmed.isEmpty) return '';
    return trimmed.startsWith('.') ? trimmed : '.$trimmed';
  }

  String _subtitleExtensionFromCandidate(String? candidate) {
    if (candidate == null) return '';
    final trimmed = candidate.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    final sourcePath = uri != null && uri.hasScheme ? uri.path : trimmed;
    return path.extension(sourcePath);
  }
}
