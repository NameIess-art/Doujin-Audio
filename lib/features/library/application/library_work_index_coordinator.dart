import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show listEquals;

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../domain/library_node.dart';
import '../domain/library_work_index.dart';
import '../domain/library_work_index_store.dart';
import 'audio_detail_cache_service.dart';
import 'audio_detail_repository.dart';
import 'library_work_preparation_service.dart';

typedef PrepareLibraryWork =
    Future<LibraryWorkRecord> Function(
      LibraryNode work,
      AudioDetail detail,
      LibraryWorkRecord? previous,
      bool refreshFiles,
      bool Function() isCurrent,
    );

/// Owns only the published, rebuildable browse projection. Catalog mutations
/// continue to belong to LibraryService and its existing write coordinators.
final class LibraryWorkIndexCoordinator {
  LibraryWorkIndexCoordinator({
    required this.store,
    required this.details,
    required this.loadCards,
    required this.prepare,
    required this.waitForWrites,
    required this.catalogRevision,
    required this.progress,
    required this.inputFingerprint,
    required this.onRecordsChanged,
    this.currentWork,
  });

  final LibraryWorkIndexStore store;
  final AudioDetailCacheService details;
  final Future<List<LibraryNode>> Function() loadCards;
  final PrepareLibraryWork prepare;
  final Future<void> Function() waitForWrites;
  final int Function() catalogRevision;
  final void Function(String title, int processed, int total) progress;
  final String Function(LibraryNode work, AudioDetail detail) inputFingerprint;
  final void Function(Iterable<String>? keys) onRecordsChanged;
  final LibraryNode Function(LibraryNode)? currentWork;
  final _changes = StreamController<int>.broadcast();
  final _contentChanges = StreamController<int>.broadcast();
  Map<String, LibraryWorkRecord> _headers = {};
  Map<String, LibraryNode> _sourceCards = const {};
  List<LibraryWorkRecord>? _headerList;
  Future<void>? _tail;
  Future<void>? _artifactValidation;
  Timer? _scheduled;
  final Set<String> _changedDetails = {};
  int _epoch = 0;
  int revision = 0;
  int contentRevision = 0;
  int nodeRevision = 0;
  final _orderingRevisions = <LibrarySortCriterion, int>{};
  bool initialized = false;
  bool usable = true;
  bool _disposed = false;
  Object? error;
  int _catalogRevision = -1;
  final _missingArtifacts = <String>{};

  Stream<int> get changes => _changes.stream;
  Stream<int> get contentChanges => _contentChanges.stream;
  List<LibraryWorkRecord> get headers =>
      _headerList ??= List.unmodifiable(_headers.values);
  int get count => _headers.length;
  LibraryWorkRecord? resolved(AudioDetailTarget target) =>
      _headers[_key(target)];
  LibraryWorkRecord? resolvedByKey(String key) => _headers[key];

  int orderingRevision(LibrarySortCriterion criterion) =>
      _orderingRevisions[criterion] ?? 0;

  void _bumpOrdering(LibrarySortCriterion criterion) {
    _orderingRevisions.update(
      criterion,
      (revision) => revision + 1,
      ifAbsent: () => 1,
    );
  }

  void _updateDetailOrdering(AudioDetail? previous, AudioDetail? next) {
    if (identical(previous, next)) return;
    if (previous?.workTitle != next?.workTitle) {
      _bumpOrdering(LibrarySortCriterion.name);
    }
    if (!listEquals(previous?.voiceActors, next?.voiceActors)) {
      _bumpOrdering(LibrarySortCriterion.voiceActor);
    }
    if (previous?.releaseDate != next?.releaseDate) {
      _bumpOrdering(LibrarySortCriterion.releaseDate);
    }
    if (previous?.userRating != next?.userRating) {
      _bumpOrdering(LibrarySortCriterion.userRating);
    }
  }

  static bool sameBrowseNode(
    LibraryWorkRecord previous,
    LibraryWorkRecord next,
  ) =>
      previous.target == next.target &&
      previous.title == next.title &&
      previous.trackCount == next.trackCount &&
      previous.durationMs == next.durationMs &&
      previous.addedAtMs == next.addedAtMs &&
      previous.sourceRoot == next.sourceRoot &&
      identical(previous.firstTrack, next.firstTrack);

  static String _key(AudioDetailTarget target) =>
      AudioLibraryDetailKey.forTarget(target);

  Future<void> restore() async {
    final epoch = _epoch;
    final rows = await store.loadWorkCards();
    if (_disposed || epoch != _epoch) return;
    _headers = {for (final row in rows) _key(row.target): row};
    initialized = true;
    _publish();
    // Validate generated files in the background after startup cards are live,
    // so restore() never stalls first render or parallel catalog loading.
    late final Future<void> validation;
    validation = _validateRestoredArtifacts(epoch).whenComplete(() {
      if (identical(_artifactValidation, validation)) {
        _artifactValidation = null;
      }
    });
    _artifactValidation = validation;
    unawaited(validation);
  }

  Future<void> _validateRestoredArtifacts(int epoch) async {
    try {
      final artifacts = await store.loadWorkArtifactPaths();
      if (_disposed || epoch != _epoch || artifacts.isEmpty) return;
      final byKey = <String, List<String>>{
        for (final entry in artifacts.entries) _key(entry.key): entry.value,
      };
      final missing = IOOverrides.current == null
          ? await Isolate.run(() => _findMissingArtifactOwnersSync(byKey))
          : await _findMissingArtifactOwnersAsync(byKey);
      if (_disposed || epoch != _epoch) return;
      _missingArtifacts.addAll(missing);
    } catch (error, stackTrace) {
      AppLogService.warning(
        'library_work_artifact_validation_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void detailChanged(
    AudioDetailCacheChange change, {
    bool scheduleRefresh = true,
  }) {
    if (!initialized || _disposed) return;
    if (change.targetKeys == null) {
      _changedDetails.addAll(_headers.keys);
    } else {
      _changedDetails.addAll(change.targetKeys!);
    }
    if (scheduleRefresh) schedule();
  }

  void trackChanged(AudioDetailTarget target, {required bool scheduleRefresh}) {
    if (!initialized || _disposed) return;
    _changedDetails.add(_key(target));
    if (scheduleRefresh) schedule();
  }

  void schedule({
    AudioDetailTarget? refreshTarget,
    int? previousCatalogRevision,
  }) {
    if (_disposed || !initialized) return;
    _scheduled ??= Timer(Duration.zero, () {
      _scheduled = null;
      unawaited(
        refresh(
          refreshTarget: refreshTarget,
          previousCatalogRevision: previousCatalogRevision,
        ).catchError((Object error, StackTrace stackTrace) {
          AppLogService.warning(
            'library_work_preparation_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }),
      );
    });
  }

  void updatePlaybackTime(AudioDetailTarget target, MusicTrack track) {
    final playedAt = track.lastPlayedAt?.millisecondsSinceEpoch;
    if (playedAt == null) return;
    final key = _key(target);
    final header = _headers[key];
    if (header == null || (header.lastPlayedAtMs ?? 0) >= playedAt) return;
    _headers[key] = header.copyWith(
      lastPlayedAtMs: playedAt,
      firstTrack: target.isLibraryRootFolder ? null : track,
    );
    _bumpOrdering(LibrarySortCriterion.playbackTime);
    _publish(contentChanged: false, nodesChanged: false, keys: [key]);
  }

  Future<void> refresh({
    bool refreshFiles = false,
    AudioDetailTarget? refreshTarget,
    int? previousCatalogRevision,
    bool Function()? isActive,
  }) {
    _scheduled?.cancel();
    _scheduled = null;
    return _enqueue((epoch) async {
      final dirty = Set<String>.of(_changedDetails);
      try {
        await _refresh(
          epoch,
          refreshFiles: refreshFiles,
          refreshTarget: refreshTarget,
          previousCatalogRevision: previousCatalogRevision,
          isActive: isActive,
        );
        error = null;
      } catch (failure) {
        _changedDetails.addAll(dirty);
        if (failure is! AudioDetailOperationCancelled) {
          error = failure;
          _publish(nodesChanged: false, keys: const []);
        }
        rethrow;
      }
    });
  }

  Future<void> refreshSavedCover(
    AudioDetailTarget target, {
    required String Function() resolvedCover,
    required Future<String?> Function(String path) buildThumbnail,
  }) {
    if (!initialized || _disposed) return Future<void>.value();
    return _enqueue((epoch) async {
      final key = _key(target);
      bool current() => !_disposed && epoch == _epoch;
      if (!current() || !_headers.containsKey(key)) return;
      final coverPath = resolvedCover();
      final thumbnailPath = await buildThumbnail(coverPath);
      if (!current()) return;
      final previous = _headers[key]!;
      if (previous.coverPath == coverPath &&
          previous.thumbnailPath == thumbnailPath) {
        return;
      }
      final updated = await store.updateWorkCover(
        target,
        coverPath: coverPath,
        thumbnailPath: thumbnailPath,
      );
      if (!current() || !updated) return;
      final header = _headers[key]!;
      final next = header.copyWith(
        artwork: (coverPath: coverPath, thumbnailPath: thumbnailPath),
        detail: details.resolvedDetail(target),
      );
      _headers[key] = next;
      _updateDetailOrdering(header.detail, next.detail);
      _publish(contentChanged: false, nodesChanged: false, keys: [key]);
    });
  }

  Future<void> _enqueue(Future<void> Function(int epoch) operation) {
    final epoch = _epoch;
    final predecessor = _tail ?? Future<void>.value();
    final task = predecessor.then((_) => operation(epoch));
    final tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _tail = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tail, tail)) _tail = null;
      }),
    );
    return task;
  }

  Future<void> _refresh(
    int epoch, {
    required bool refreshFiles,
    required AudioDetailTarget? refreshTarget,
    required int? previousCatalogRevision,
    bool Function()? isActive,
  }) async {
    bool current() =>
        !_disposed && epoch == _epoch && (isActive?.call() ?? true);
    if (!current()) throw const AudioDetailOperationCancelled();
    if (_artifactValidation case final pendingValidation?) {
      await pendingValidation;
      if (!current()) throw const AudioDetailOperationCancelled();
    }
    if (!refreshFiles &&
        refreshTarget == null &&
        usable &&
        _catalogRevision == catalogRevision() &&
        _changedDetails.isEmpty &&
        _missingArtifacts.isEmpty) {
      return;
    }
    await waitForWrites();
    if (!current()) throw const AudioDetailOperationCancelled();
    final sourceRevision = catalogRevision();
    final reuseSources =
        !refreshFiles && usable && _catalogRevision == sourceRevision;
    final sources = reuseSources
        ? _sourceCards
        : {for (final card in await loadCards()) _key(targetFor(card)): card};
    if (!current()) throw const AudioDetailOperationCancelled();
    final removed = [
      if (!reuseSources)
        for (final entry in _headers.entries)
          if (!sources.containsKey(entry.key)) entry.value.target,
    ];
    // Reads stay batched even after the small detail LRU has been trimmed.
    final refreshKey = refreshTarget == null ? null : _key(refreshTarget);
    final targeted =
        !refreshFiles &&
        refreshKey != null &&
        (_catalogRevision == previousCatalogRevision ||
            _catalogRevision == sourceRevision);
    final changedDetails = targeted
        ? _changedDetails
              .where((key) => key == refreshKey || !sources.containsKey(key))
              .toSet()
        : Set<String>.of(_changedDetails);
    _changedDetails.removeAll(changedDetails);
    final catalogChanged = !targeted && _catalogRevision != sourceRevision;
    final keys = refreshFiles || catalogChanged
        ? sources.keys
        : {...changedDetails, ?refreshKey, if (!targeted) ..._missingArtifacts};
    final candidates = [
      for (final key in keys)
        if (sources[key] case final card?)
          (key: key, target: targetFor(card), card: card),
    ];
    final loaded = await details.loadMany(
      candidates.map((candidate) => candidate.target),
      isActive: current,
    );
    final next = <String, LibraryWorkRecord>{};
    final dirtyCandidates = <({int index, LibraryNode work})>[];
    var completed = 0;
    final fingerprintSlice = Stopwatch()..start();
    for (var i = 0; i < candidates.length; i++) {
      if (i > 0 && fingerprintSlice.elapsedMilliseconds >= 4) {
        await Future<void>.delayed(Duration.zero);
        if (!current() || sourceRevision != catalogRevision()) {
          throw const AudioDetailOperationCancelled();
        }
        fingerprintSlice.reset();
      }
      final (:key, :card, target: _) = candidates[i];
      final previousHeader = _headers[key];
      final detail = loaded[i].detail;
      final work = currentWork?.call(card) ?? card;
      final refreshThisWork = refreshFiles || key == refreshKey;
      if (!refreshThisWork &&
          previousHeader?.preparationVersion ==
              LibraryWorkPreparationService.preparationVersion &&
          !_missingArtifacts.contains(key) &&
          previousHeader!.sourceFingerprint == inputFingerprint(work, detail)) {
        if (!identical(previousHeader.detail, detail)) {
          next[key] = previousHeader.copyWith(detail: detail);
        }
        progress(card.name, ++completed, candidates.length);
        continue;
      }
      dirtyCandidates.add((index: i, work: work));
    }
    final previousByKey = <String, LibraryWorkRecord>{};
    final dirtyTargetsWithPrevious = [
      for (final item in dirtyCandidates)
        if (_headers[candidates[item.index].key] != null)
          candidates[item.index].target,
    ];
    if (dirtyTargetsWithPrevious.length > 1 ||
        (refreshFiles && dirtyTargetsWithPrevious.isNotEmpty)) {
      for (final record in await store.loadWorkIndexesForTargets(
        dirtyTargetsWithPrevious,
      )) {
        previousByKey[_key(record.target)] = record;
      }
      if (!current() || sourceRevision != catalogRevision()) {
        throw const AudioDetailOperationCancelled();
      }
    }
    final writes = <LibraryWorkRecord>[];
    final failures = <({Object error, StackTrace stack})>[];
    final concurrency = Platform.isWindows ? 4 : 2;
    for (var start = 0; start < dirtyCandidates.length; start += concurrency) {
      if (!current() || sourceRevision != catalogRevision()) {
        throw const AudioDetailOperationCancelled();
      }
      final end = (start + concurrency).clamp(0, dirtyCandidates.length);
      await Future.wait([
        for (var j = start; j < end; j++)
          () async {
            final item = dirtyCandidates[j];
            final i = item.index;
            final (:key, :target, :card) = candidates[i];
            final previousHeader = _headers[key];
            final detail = loaded[i].detail;
            final work = item.work;
            final refreshThisWork = refreshFiles || key == refreshKey;
            try {
              final previous = previousHeader == null
                  ? null
                  : previousByKey[key] ?? await store.loadWorkIndex(target);
              final record = await prepare(
                work,
                detail,
                previous,
                refreshThisWork,
                current,
              );
              if (!current()) throw const AudioDetailOperationCancelled();
              writes.add(record);
              next[key] = _withoutEntries(record);
            } on AudioDetailOperationCancelled {
              rethrow;
            } catch (error, stack) {
              _changedDetails.add(key);
              failures.add((error: error, stack: stack));
              AppLogService.warning(
                'library_work_preparation_failed target=${target.targetPath}',
                error: error,
                stackTrace: stack,
              );
            } finally {
              progress(card.name, ++completed, candidates.length);
            }
          }(),
      ]);
      // Let playback and input messages run between bounded work batches.
      await Future<void>.delayed(Duration.zero);
    }
    void checkCurrent() {
      if (!current() || sourceRevision != catalogRevision()) {
        throw const AudioDetailOperationCancelled();
      }
    }

    checkCurrent();
    // A cancelled preparation never publishes a partial directory. Failed
    // refreshes retain that work's previously committed generation.
    await store.replaceWorkIndex(
      writes,
      removedTargets: removed,
      checkCurrent: checkCurrent,
    );
    if (_disposed || epoch != _epoch) {
      throw const AudioDetailOperationCancelled();
    }
    final wasUsable = initialized && usable;
    var nodesChanged = removed.isNotEmpty;
    final changedKeys = <String>{};
    for (final target in removed) {
      final key = _key(target);
      _headers.remove(key);
      changedKeys.add(key);
      _missingArtifacts.remove(key);
    }
    for (final MapEntry(key: key, value: record) in next.entries) {
      final previous = _headers[key];
      final played = previous?.lastPlayedAtMs;
      final updated = played != null && played > (record.lastPlayedAtMs ?? 0)
          ? record.copyWith(
              lastPlayedAtMs: played,
              firstTrack: record.target.isLibraryRootFolder
                  ? null
                  : record.firstTrack?.copyWith(
                      lastPlayedAt: DateTime.fromMillisecondsSinceEpoch(played),
                    ),
            )
          : record;
      if (previous == null || !sameBrowseNode(previous, updated)) {
        nodesChanged = true;
      }
      if (previous?.lastPlayedAtMs != updated.lastPlayedAtMs) {
        _bumpOrdering(LibrarySortCriterion.playbackTime);
      }
      _updateDetailOrdering(previous?.detail, updated.detail);
      _headers[key] = updated;
      changedKeys.add(key);
    }
    _catalogRevision = sourceRevision;
    _sourceCards = sources;
    for (final record in writes) {
      _missingArtifacts.remove(_key(record.target));
    }
    initialized = true;
    if (failures.isEmpty) usable = true;
    error = failures.isEmpty ? null : failures.first.error;
    _publish(
      nodesChanged: nodesChanged || wasUsable != usable,
      keys: wasUsable == usable ? changedKeys : null,
    );
    if (failures.isNotEmpty) {
      _changedDetails.addAll(changedDetails);
      Error.throwWithStackTrace(failures.first.error, failures.first.stack);
    }
    if (targeted && _changedDetails.isNotEmpty) schedule();
  }

  void invalidateAfterRename() {
    if (_disposed) return;
    usable = false;
    _publish();
  }

  Future<void> flush() async {
    if (_scheduled != null) {
      await refresh();
    } else {
      await _tail;
    }
  }

  Future<void> reset() async {
    _epoch++;
    _scheduled?.cancel();
    _scheduled = null;
    await _tail;
    _headers = {};
    _sourceCards = const {};
    _changedDetails.clear();
    _catalogRevision = -1;
    error = null;
    _missingArtifacts.clear();
    initialized = false;
    usable = true;
    _publish();
  }

  void _publish({
    bool contentChanged = true,
    bool nodesChanged = true,
    Iterable<String>? keys,
  }) {
    _headerList = null;
    if (nodesChanged) nodeRevision++;
    onRecordsChanged(keys);
    _changes.add(++revision);
    if (contentChanged) {
      _contentChanges.add(++contentRevision);
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await reset();
    await _changes.close();
    await _contentChanges.close();
  }

  static AudioDetailTarget targetFor(LibraryNode node) => node is TrackNode
      ? AudioDetailTarget.singleAudioFile(node.path)
      : AudioDetailTarget.libraryRootFolder(node.path);

  static LibraryWorkRecord _withoutEntries(LibraryWorkRecord value) =>
      value.copyWith(entries: const []);
}

List<String> _findMissingArtifactOwnersSync(
  Map<String, List<String>> artifactsByOwnerKey,
) {
  final missing = <String>[];
  for (final entry in artifactsByOwnerKey.entries) {
    for (final artifact in entry.value) {
      if (!File(artifact).existsSync()) {
        missing.add(entry.key);
        break;
      }
    }
  }
  return missing;
}

Future<List<String>> _findMissingArtifactOwnersAsync(
  Map<String, List<String>> artifactsByOwnerKey,
) async {
  final missing = <String>[];
  final owners = artifactsByOwnerKey.entries.toList(growable: false);
  for (var start = 0; start < owners.length; start += 32) {
    final end = start + 32 < owners.length ? start + 32 : owners.length;
    await Future.wait([
      for (var i = start; i < end; i++)
        () async {
          for (final artifact in owners[i].value) {
            if (!await File(artifact).exists()) {
              missing.add(owners[i].key);
              break;
            }
          }
        }(),
    ]);
  }
  return missing;
}
