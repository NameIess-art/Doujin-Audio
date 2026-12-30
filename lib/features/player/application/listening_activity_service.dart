import 'dart:async';
import 'dart:math' as math;

import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../../../core/logging/app_log_service.dart';
import '../domain/listening_activity.dart';
import '../domain/playback_usage.dart';

typedef ListeningInterestRecorder =
    Future<void> Function({
      required String batchId,
      required List<({List<String> tags, Duration duration})> contributions,
    });

typedef ListeningWorkUsageUpdate = ({
  String workKey,
  MusicTrack track,
  int addedMilliseconds,
  int totalMilliseconds,
  int lastPlayedAtMs,
});

/// Imports durable player batches before acknowledging them at their source.
final class ListeningActivityService {
  ListeningActivityService({
    required ListeningActivityRepository repository,
    ListeningActivityDetailsRepository? detailsRepository,
    required Future<List<PlaybackUsageBatch>> Function() readUsage,
    required Future<void> Function(List<String>) acknowledgeUsage,
    required FutureOr<MusicTrack?> Function(String) resolveTrack,
    required ListeningInterestRecorder recordInterests,
    ListeningInterestRecorder? recordVoiceActorInterests,
    ListeningInterestRecorder? recordCircleInterests,
    Future<AudioDetail> Function(MusicTrack)? resolveLocalAudioDetail,
    DateTime Function()? now,
  }) : _repository = repository,
       _details =
           detailsRepository ??
           (repository is ListeningActivityDetailsRepository
               ? repository as ListeningActivityDetailsRepository
               : null),
       _readUsage = readUsage,
       _acknowledgeUsage = acknowledgeUsage,
       _resolveTrack = resolveTrack,
       _recordInterests = recordInterests,
       _recordVoiceActorInterests = recordVoiceActorInterests,
       _recordCircleInterests = recordCircleInterests,
       _resolveLocalAudioDetail = resolveLocalAudioDetail,
       _now = now ?? DateTime.now;

  final ListeningActivityRepository _repository;
  ListeningActivityDetailsRepository? _details;

  void bindListeningDetails(
    ListeningActivityDetailsRepository? Function(ListeningActivityRepository)
    resolve,
  ) {
    _details ??= resolve(_repository);
  }

  Future<List<ListeningWorkDuration>> loadWorkDurationsForDate(
    DateTime date,
  ) async {
    final details = _details;
    if (details == null) {
      throw UnsupportedError('Daily listening details unavailable');
    }
    return details.loadWorkDurationsForDate(date);
  }

  Future<List<ListeningWorkDuration>> loadWorkDurationsInRange({
    DateTime? start,
    DateTime? endExclusive,
  }) async {
    final details = _details;
    if (details == null) {
      throw UnsupportedError('Listening report details unavailable');
    }
    return details.loadWorkDurationsInRange(
      start: start,
      endExclusive: endExclusive,
    );
  }

  Future<double?> loadOtherDeviceShare() async =>
      _details?.loadOtherDeviceShare();

  Future<void> removeHistoryEntries(Set<String>? keys) => _serialize(() async {
    final details = _details;
    if (details != null) {
      await details.removeHistoryEntries(keys);
    } else {
      final targets = keys ?? <String>{};
      if (keys == null) {
        ListeningHistoryEntry? cursor;
        while (true) {
          final page = await _repository.loadHistory(after: cursor, limit: 128);
          targets.addAll(page.map((entry) => entry.workKey));
          if (page.length < 128) break;
          cursor = page.last;
        }
      }
      for (final key in targets) {
        await _repository.removeHistoryEntry(key);
      }
    }
    await _reloadAfterHistoryEdit();
  }, reportError: false);

  final Future<List<PlaybackUsageBatch>> Function() _readUsage;
  final Future<void> Function(List<String>) _acknowledgeUsage;
  final FutureOr<MusicTrack?> Function(String) _resolveTrack;
  final ListeningInterestRecorder _recordInterests;
  final ListeningInterestRecorder? _recordVoiceActorInterests;
  final ListeningInterestRecorder? _recordCircleInterests;
  final Future<AudioDetail> Function(MusicTrack)? _resolveLocalAudioDetail;
  final DateTime Function() _now;
  final _changes = StreamController<ListeningActivityView>.broadcast();
  final _workUsageUpdates =
      StreamController<List<ListeningWorkUsageUpdate>>.broadcast();
  ListeningActivityView? _view;
  Future<void> _tail = Future.value();
  Timer? _timer;
  bool _disposed = false;
  Future<void>? _disposeFuture;
  Future<void>? _startFuture;
  Timer? _playbackRefreshTimer;
  bool _needsReload = true;
  DateTime? _loadedDay;
  bool _needsHistoryReload = false;
  // Retry reading totals for committed batches without emitting them twice.
  final _pendingWorkUsageUpdates = <String>{};

  Stream<ListeningActivityView> get states => Stream.multi((events) {
    final subscription = _changes.stream.listen(
      events.addSync,
      onError: events.addErrorSync,
    );
    final view = _view;
    if (view != null) events.addSync(view);
    events.onCancel = subscription.cancel;
  }, isBroadcast: true);

  Stream<List<ListeningWorkUsageUpdate>> get workUsageUpdates =>
      _workUsageUpdates.stream;

  Future<Map<String, int>> loadWorkTotalMilliseconds(
    Iterable<String> workKeys,
  ) => _repository.loadWorkTotalMilliseconds(workKeys);

  Future<void> _serialize(
    Future<void> Function() action, {
    bool reportError = true,
  }) {
    if (_disposeFuture != null) return Future<void>.value();
    final task = _tail.then((_) async {
      if (_disposed) return;
      try {
        await action();
      } catch (error, stack) {
        if (reportError) _changes.addError(error, stack);
        rethrow;
      }
    });
    _tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<void> start() {
    if (_disposeFuture != null || _timer != null) return Future<void>.value();
    return _startFuture ??= _start().whenComplete(() => _startFuture = null);
  }

  Future<void> _start() async {
    try {
      await refresh();
    } catch (error, stack) {
      AppLogService.error(
        'listening_activity_import_failed',
        error: error,
        stackTrace: stack,
      );
    }
    if (_disposeFuture != null) return;
    _timer ??= Timer.periodic(const Duration(seconds: 30), (_) {
      _refreshInBackground();
    });
  }

  void schedulePlaybackRefresh() {
    if (_disposeFuture != null) return;
    // Let the native ledger accrue audible time before checkpointing it.
    _playbackRefreshTimer ??= Timer(const Duration(milliseconds: 500), () {
      _playbackRefreshTimer = null;
      _refreshInBackground();
    });
  }

  void _refreshInBackground() {
    unawaited(
      refresh(forceReload: false).catchError((Object error, StackTrace stack) {
        AppLogService.error(
          'listening_activity_import_failed',
          error: error,
          stackTrace: stack,
        );
      }),
    );
  }

  Future<void> refresh({bool forceReload = true}) => _serialize(() async {
    // Explicit refreshes also observe changes outside the usage importer.
    // Polling retains the snapshot until a successful import changes its data.
    // The chart's date window must also advance when an idle page crosses midnight.
    if (forceReload || _loadedDay != _today()) _needsReload = true;
    final batches = await _readUsage();
    final liveTracks = <String, FutureOr<MusicTrack?>>{};
    final localDetails = <String, AudioDetail>{};
    for (final batch in batches) {
      final days = <ListeningDayContribution>[];
      final interests = <({List<String> tags, Duration duration})>[];
      final voiceInterests = <({List<String> tags, Duration duration})>[];
      final circleInterests = <({List<String> tags, Duration duration})>[];
      for (final day in batch.days) {
        final works = <ListeningWorkContribution>[];
        for (final work in day.works) {
          final track = await _resolveUsageTrack(work, liveTracks);
          AudioDetail? detail;
          final resolveLocalAudioDetail = _resolveLocalAudioDetail;
          if (!track.isRemoteMedia && resolveLocalAudioDetail != null) {
            detail =
                localDetails[track.path] ??
                await resolveLocalAudioDetail(track);
            localDetails[track.path] = detail;
          }
          final rj = AudioDetail.findRjCodeInText(detail?.rjCode ?? '');
          works.add(
            ListeningWorkContribution(
              workKey: work.key,
              track: rj == null
                  ? track
                  : track.copyWith(remoteMetadata: {...?track.remoteMetadata, 'rjCode': rj}),
              milliseconds: work.milliseconds,
              lastPlayedAtMs: work.lastPlayedAtMs,
            ),
          );
          final tags = <String>{
            ...track.tags,
            ..._metadataTags(track.remoteMetadata?['tags']),
            ...?detail?.tags,
          }.toList();
          if (tags.isNotEmpty) {
            interests.add((
              tags: tags,
              duration: Duration(milliseconds: work.milliseconds),
            ));
          }
          final voiceActors = <String>{
            ..._metadataTags(track.remoteMetadata?['voiceActors']),
            ..._metadataTags(track.remoteMetadata?['vas']),
            ...?detail?.voiceActors,
          }.toList();
          if (voiceActors.isNotEmpty) {
            voiceInterests.add((
              tags: voiceActors,
              duration: Duration(milliseconds: work.milliseconds),
            ));
          }
          final circles = <String>{
            track.remoteCircleName,
            if (detail != null) detail.circleName.trim(),
          }..remove('');
          if (circles.isNotEmpty) {
            circleInterests.add((
              tags: circles.toList(),
              duration: Duration(milliseconds: work.milliseconds),
            ));
          }
        }
        days.add(
          ListeningDayContribution(
            date: day.date,
            totalMs: day.totalMs,
            works: works,
          ),
        );
      }
      final imported = await _repository.importBatch(batch.id, days);
      if (imported) {
        _needsReload = true;
        if (_workUsageUpdates.hasListener) {
          _pendingWorkUsageUpdates.add(batch.id);
        }
      }
      if (_pendingWorkUsageUpdates.contains(batch.id)) {
        final aggregated =
            <String, ({MusicTrack track, int addedMs, int lastPlayedAtMs})>{};
        for (final day in days) {
          for (final work in day.works) {
            if (work.milliseconds <= 0) continue;
            final prev = aggregated[work.workKey];
            if (prev == null) {
              aggregated[work.workKey] = (
                track: work.track,
                addedMs: work.milliseconds,
                lastPlayedAtMs: work.lastPlayedAtMs,
              );
            } else {
              aggregated[work.workKey] = (
                track: work.lastPlayedAtMs >= prev.lastPlayedAtMs
                    ? work.track
                    : prev.track,
                addedMs: prev.addedMs + work.milliseconds,
                lastPlayedAtMs: math.max(
                  prev.lastPlayedAtMs,
                  work.lastPlayedAtMs,
                ),
              );
            }
          }
        }
        if (aggregated.isNotEmpty) {
          final totals = await _repository.loadWorkTotalMilliseconds(
            aggregated.keys,
          );
          if (!_disposed) {
            _workUsageUpdates.add(<ListeningWorkUsageUpdate>[
              for (final entry in aggregated.entries)
                (
                  workKey: entry.key,
                  track: entry.value.track,
                  addedMilliseconds: entry.value.addedMs,
                  totalMilliseconds: totals[entry.key] ?? entry.value.addedMs,
                  lastPlayedAtMs: entry.value.lastPlayedAtMs,
                ),
            ]);
          }
        }
        _pendingWorkUsageUpdates.remove(batch.id);
      }
      // Retry the complete batch if either the preference write or native ack
      // failed. Both database and interest imports are independently idempotent.
      await _recordInterests(batchId: batch.id, contributions: interests);
      await _recordVoiceActorInterests?.call(
        batchId: batch.id,
        contributions: voiceInterests,
      );
      await _recordCircleInterests?.call(
        batchId: batch.id,
        contributions: circleInterests,
      );
      await _acknowledgeUsage([batch.id]);
    }
    if (_needsReload) {
      await _reload();
    } else if (_needsHistoryReload) {
      await _reloadHistory();
    }
  });

  HistoryRange? _range;
  String _keyword = '';
  Future<void> filterHistory(HistoryRange? range, {String keyword = ''}) =>
      _serialize(() async {
        await _reloadHistory(
          reset: true,
          range: range,
          keyword: keyword.trim().toLowerCase(),
        );
      }, reportError: false);

  Future<void> loadMoreHistory() => _serialize(() async {
    if (_view?.hasMoreHistory == true) await _reloadHistory(append: true);
  }, reportError: false);

  Future<ListeningHistoryEntry?> removeHistoryEntry(String workKey) async {
    ListeningHistoryEntry? removed;
    await _serialize(() async {
      removed = await _repository.removeHistoryEntry(workKey);
      if (removed != null) await _reloadAfterHistoryEdit();
    });
    return removed;
  }

  Future<void> restoreHistoryEntry(ListeningHistoryEntry entry) =>
      _serialize(() async {
        await _repository.restoreHistoryEntry(entry);
        await _reloadAfterHistoryEdit();
      });

  Future<void> _reloadAfterHistoryEdit() async {
    _needsHistoryReload = true;
    try {
      await _reloadHistory();
    } catch (error, stack) {
      // A failed refresh must not invalidate a successful edit or its undo.
      AppLogService.error(
        'listening_history_reload_failed',
        error: error,
        stackTrace: stack,
      );
      _refreshInBackground();
    }
  }

  Future<void> seedHistory(List<ListeningHistoryEntry> entries) =>
      _serialize(() async {
        _needsHistoryReload = true;
        await _repository.seedHistory(entries);
        await _reloadHistory();
      });

  Future<void> _reload() async {
    final days = List<ListeningDay>.unmodifiable(await _repository.loadDays());
    await _reloadHistory(days: days);
    _loadedDay = _today();
    _needsReload = false;
  }

  Future<void> _reloadHistory({
    bool append = false,
    bool reset = false,
    HistoryRange? range,
    String? keyword,
    List<ListeningDay>? days,
  }) async {
    const size = ListeningActivityView.historyBatchSize;
    final current = _view?.history ?? const <ListeningHistoryEntry>[];
    final take = append || reset ? size : math.max(size, current.length);
    final filter = reset ? range : _range;
    final query = keyword ?? _keyword;
    final rows = <ListeningHistoryEntry>[];
    var cursor = append ? current.last : null;
    final details = _details;
    if (query.isNotEmpty && details != null) {
      rows.addAll(
        await details.searchHistory(
          query,
          range: filter,
          after: cursor,
          limit: take + 1,
        ),
      );
    } else {
      final batchSize = query.isEmpty ? take + 1 : math.max(128, take + 1);
      do {
        final page = await _repository.loadHistory(
          range: filter,
          after: cursor,
          limit: batchSize,
        );
        rows.addAll(
          query.isEmpty
              ? page
              : page.where((entry) => entry.matchesKeyword(query)),
        );
        if (page.length < batchSize) break;
        cursor = page.last;
      } while (rows.length <= take && !_disposed);
    }
    _keyword = query;
    _range = filter;
    final view = ListeningActivityView(
      days: days ?? _view?.days ?? const [],
      history: List.unmodifiable([if (append) ...current, ...rows.take(take)]),
      hasMoreHistory: rows.length > take,
    );
    _view = view;
    _needsHistoryReload = false;
    _changes.add(view);
  }

  DateTime _today() {
    final now = _now();
    return DateTime(now.year, now.month, now.day);
  }

  Future<MusicTrack> _resolveUsageTrack(
    PlaybackUsageWork work,
    Map<String, FutureOr<MusicTrack?>> liveTracks,
  ) async {
    final path = work.path ?? work.uri ?? work.key;
    final live = await liveTracks.putIfAbsent(path, () => _resolveTrack(path));
    final descriptor = work.descriptor;
    if (descriptor != null) {
      final recorded = MusicTrack.fromJson(
        Map<String, dynamic>.from(descriptor),
      );
      // Native batches describe what was heard. Startup catalog projections can
      // omit these fields; keep their current name/path without losing metadata.
      return (live ?? recorded).copyWith(
        tags: recorded.tags.isNotEmpty ? recorded.tags : live?.tags,
        remoteMetadataKind:
            recorded.remoteMetadataKind ?? live?.remoteMetadataKind,
        remoteMetadata: recorded.remoteMetadata == null
            ? live?.remoteMetadata
            : {...?live?.remoteMetadata, ...recorded.remoteMetadata!},
      );
    }
    if (live != null) return live;
    final previous = await _repository.findTrack(work.key);
    if (previous != null) return previous;
    return MusicTrack(
      path: path,
      displayName: work.title ?? path,
      groupKey: work.key,
      groupTitle: work.subtitle ?? work.title ?? path,
      groupSubtitle: AudioDetail.findRjCodeInText(work.key) ?? '',
      isSingle: false,
      remoteCoverUrl: work.artUri,
    );
  }

  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    _timer?.cancel();
    _playbackRefreshTimer?.cancel();
    await _tail;
    _disposed = true;
    await _changes.close();
    await _workUsageUpdates.close();
  }
}

Iterable<String> _metadataTags(Object? value) sync* {
  if (value is! List) return;
  for (final tag in value) {
    if (tag is String) yield tag;
    if (tag is Map && tag['name'] is String) yield tag['name'] as String;
  }
}
