import 'package:flutter/foundation.dart';

import '../../../core/media/audio_detail.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/search_query_utils.dart';
import '../../library/application/library_facade.dart';
import '../../player/application/playback_subtitle_service.dart';
import '../domain/collection_work.dart';
import 'collection_controller.dart';

typedef CollectionSuggestions = ({List<String> voices, List<String> tags});

const _isolateSearchThreshold = 128;

List<int> _matchNormalizedSearchEntries(
  ({List<String> normalized, List<String> all, List<String> any}) input,
) {
  final matches = <int>[];
  final terms = (all: input.all, any: input.any);
  for (var index = 0; index < input.normalized.length; index++) {
    if (matchesNormalizedSearchText(input.normalized[index], terms)) {
      matches.add(index);
    }
  }
  return matches;
}

CollectionSuggestions _sortTerms((Map<String, int>, Map<String, int>) counts) {
  List<String> ranked(Map<String, int> terms) =>
      terms.keys.toList(growable: false)..sort((a, b) {
        final byCount = terms[b]!.compareTo(terms[a]!);
        return byCount == 0 ? compareNatural(a, b) : byCount;
      });
  return (voices: ranked(counts.$1), tags: ranked(counts.$2));
}

/// The page owns one index per group, visibility and library revision.
final class CollectionSearchIndex {
  CollectionSearchIndex(this.library, this.group, this.hiddenIds);

  final LibraryFacade library;
  final WorkGroup group;
  final Set<String> hiddenIds;
  final _normalized = <String, String>{};

  Iterable<CollectionWork> get _works sync* {
    for (final item in group.items) {
      if (!hiddenIds.contains(item.work.id)) yield item.work;
    }
  }

  Future<CollectionSuggestions?> suggestions(bool Function() isCurrent) async {
    final voiceCounts = <String, int>{};
    final tagCounts = <String, int>{};
    void addTerms(Map<String, int> counts, Iterable<String> terms) {
      for (final raw in terms) {
        final term = raw.trim();
        if (term.isEmpty) continue;
        counts[term] = (counts[term] ?? 0) + 1;
      }
    }

    final slice = Stopwatch()..start();
    for (final work in _works) {
      if (slice.elapsedMicroseconds >= 1000) {
        await Future<void>.delayed(Duration.zero);
        if (!isCurrent()) return null;
        slice.reset();
      }
      if (work.online case final online?) {
        addTerms(voiceCounts, online.voiceActors);
        addTerms(tagCounts, online.tags);
      } else if (work.lan case final peer?) {
        addTerms(voiceCounts, peer.voiceActors);
        addTerms(tagCounts, peer.tags);
      } else if (work.target case final target?) {
        final prepared = library.resolvedPreparedWork(target);
        final detail = prepared?.detail ?? library.resolvedAudioDetail(target);
        if (detail != null) {
          addTerms(voiceCounts, detail.voiceActors);
          addTerms(tagCounts, detail.tags);
        }
      }
    }
    final counts = (voiceCounts, tagCounts);
    if (voiceCounts.length + tagCounts.length < 512) return _sortTerms(counts);
    return compute(_sortTerms, counts);
  }

  Future<List<CollectionWork>?> search(
    SearchElements terms,
    SearchFilters filters,
    PlaybackSubtitleService subtitles,
    bool Function() isCurrent,
  ) async {
    final lowerTerms = (
      all: [for (final term in terms.all) term.toLowerCase()],
      any: [for (final term in terms.any) term.toLowerCase()],
    );
    final matches = <CollectionWork>[];
    final textOnly = filters == emptySearchFilters;
    final slice = Stopwatch()..start();
    final works = _works.toList(growable: false);
    if (textOnly && lowerTerms.all.isEmpty && lowerTerms.any.isEmpty) {
      matches.addAll(works);
    } else if (textOnly && works.length >= _isolateSearchThreshold) {
      final normalized = <String>[];
      for (final work in works) {
        normalized.add(_normalizedText(work));
        if (slice.elapsedMicroseconds >= 1000) {
          await Future<void>.delayed(Duration.zero);
          if (!isCurrent()) return null;
          slice.reset();
        }
      }
      final matchingIndices = await compute(_matchNormalizedSearchEntries, (
        normalized: normalized,
        all: lowerTerms.all,
        any: lowerTerms.any,
      ));
      if (!isCurrent()) return null;
      matches.addAll(matchingIndices.map((index) => works[index]));
    } else {
      for (final work in works) {
        if (slice.elapsedMicroseconds >= 1000) {
          await Future<void>.delayed(Duration.zero);
          if (!isCurrent()) return null;
          slice.reset();
        }
        final cached = textOnly ? _normalized[work.id] : null;
        if (cached != null
            ? matchesNormalizedSearchText(cached, lowerTerms)
            : _matchesWork(work, lowerTerms, filters)) {
          matches.add(work);
        }
      }
    }
    final expected = filters.hasSubtitle;
    if (expected == null || !matches.any((work) => work.target != null)) {
      return matches;
    }
    final custom = await subtitles.localTracksWithCustomSubtitles();
    if (!isCurrent()) return null;
    final customTargets = <AudioDetailTarget>{};
    for (final path in custom) {
      customTargets.add(library.audioDetailTargetForPath(path));
      if (slice.elapsedMicroseconds >= 1000) {
        await Future<void>.delayed(Duration.zero);
        if (!isCurrent()) return null;
        slice.reset();
      }
    }
    final probe = library.hasPreparedWorkIndex
        ? null
        : subtitles.localSubtitleAvailabilityProbe();
    final result = <CollectionWork>[];
    // Resolve only text/metadata matches. Share directory lookups and bound
    // both the number of in-flight folder loads and each platform message.
    for (var start = 0; start < matches.length; start += 8) {
      if (!isCurrent()) return null;
      final batch = matches.getRange(
        start,
        (start + 8).clamp(0, matches.length),
      );
      final keep = await Future.wait(
        batch.map((work) async {
          final target = work.target;
          if (target == null) return true;
          final prepared = library.resolvedPreparedWork(target);
          if (prepared?.hasSubtitle == true || customTargets.contains(target)) {
            return expected;
          }
          if (prepared != null || probe == null) return !expected;
          final tracks = target.isLibraryRootFolder
              ? (await library.loadLibraryFolderTree(
                      target.targetPath,
                    ))?.allTracks ??
                    const []
              : [?library.trackByPath(target.targetPath)];
          for (var offset = 0; offset < tracks.length; offset += 32) {
            if (!isCurrent()) return false;
            final end = (offset + 32).clamp(0, tracks.length);
            final found = await probe([
              for (var i = offset; i < end; i++) tracks[i].path,
            ]);
            if (found.isNotEmpty) return expected;
          }
          return !expected;
        }),
      );
      if (!isCurrent()) return null;
      for (var i = 0; i < keep.length; i++) {
        if (keep[i]) result.add(matches[start + i]);
      }
      if (slice.elapsedMicroseconds >= 1000) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
    }
    return result;
  }

  bool _matchesWork(
    CollectionWork work,
    SearchElements lowerTerms,
    SearchFilters filters,
  ) {
    final List<String> Function() texts;
    double? rating;
    int? userRating;
    WorkListenStatus? listenStatus;
    Duration? duration;
    DateTime? releaseDate;
    bool? hasSubtitle;

    if (work.online case final online?) {
      texts = () => [
        online.title,
        online.workCode,
        online.circleName,
        ...online.voiceActors,
        ...online.tags,
        online.reviewText,
      ];
      rating = online.rating;
      userRating = online.userRating;
      listenStatus = online.listenStatus;
      duration = online.duration;
      releaseDate = online.releaseDate;
      hasSubtitle = online.hasSubtitle;
    } else if (work.lan case final peer?) {
      texts = () => [
        peer.title,
        peer.folderName,
        peer.rjCode,
        peer.circleName,
        ...peer.voiceActors,
        ...peer.tags,
        peer.reviewText,
      ];
      rating = peer.rating;
      userRating = peer.userRating;
      listenStatus = WorkListenStatus.tryFromWireValue(peer.listenStatus);
      duration = Duration(milliseconds: peer.durationMs);
      if (peer.releaseDateMs case final date?) {
        releaseDate = DateTime.fromMillisecondsSinceEpoch(date);
      }
      hasSubtitle = peer.hasSubtitle;
    } else if (work.target case final target?) {
      final prepared = library.resolvedPreparedWork(target);
      final detail = prepared?.detail ?? library.resolvedAudioDetail(target);
      texts = () => [
        work.title,
        work.folderName,
        work.code,
        if (detail != null) ...[
          detail.workTitle,
          detail.rjCode,
          detail.circleName,
          ...detail.voiceActors,
          ...detail.tags,
          detail.reviewText,
        ],
      ];
      rating = detail?.rating;
      userRating = detail?.userRating;
      listenStatus = detail?.listenStatus;
      if (filters.minimumDuration != null || filters.maximumDuration != null) {
        duration = detail?.duration;
        if (duration == null && prepared != null) {
          duration = Duration(milliseconds: prepared.durationMs);
        }
        if (duration == null && !target.isLibraryRootFolder) {
          duration = library.trackByPath(target.targetPath)?.duration;
        }
      }
      releaseDate = detail?.releaseDate;
    } else {
      texts = () => [work.title, work.code];
      hasSubtitle = false;
    }

    if ((lowerTerms.all.isNotEmpty || lowerTerms.any.isNotEmpty) &&
        !matchesNormalizedSearchText(
          _normalizedText(work, texts),
          lowerTerms,
        )) {
      return false;
    }
    if (hasSubtitle != null &&
        filters.hasSubtitle != null &&
        hasSubtitle != filters.hasSubtitle) {
      return false;
    }
    return matchesSearchMetadata(
      filters,
      rating: rating,
      userRating: userRating,
      listenStatus: listenStatus,
      duration: duration,
      releaseDate: releaseDate,
    );
  }

  String _normalizedText(
    CollectionWork work, [
    List<String> Function()? texts,
  ]) => _normalized[work.id] ??= normalizeSearchText(
    (texts ?? _textsForWork(work))(),
  );

  List<String> Function() _textsForWork(CollectionWork work) {
    if (work.online case final online?) {
      return () => [
        online.title,
        online.workCode,
        online.circleName,
        ...online.voiceActors,
        ...online.tags,
        online.reviewText,
      ];
    }
    if (work.lan case final peer?) {
      return () => [
        peer.title,
        peer.folderName,
        peer.rjCode,
        peer.circleName,
        ...peer.voiceActors,
        ...peer.tags,
        peer.reviewText,
      ];
    }
    if (work.target case final target?) {
      final prepared = library.resolvedPreparedWork(target);
      final detail = prepared?.detail ?? library.resolvedAudioDetail(target);
      return () => [
        work.title,
        work.folderName,
        work.code,
        if (detail != null) ...[
          detail.workTitle,
          detail.rjCode,
          detail.circleName,
          ...detail.voiceActors,
          ...detail.tags,
          detail.reviewText,
        ],
      ];
    }
    return () => [work.title, work.code];
  }
}
