import 'dart:math';
import '../../core/media/audio_detail.dart';
import '../../features/asmr/domain/asmr_models.dart';
import '../../features/asmr/domain/asmr_tag_interest.dart';
import '../../features/library/application/library_facade.dart';
import '../../features/player/domain/listening_activity.dart';
import '../../features/player/domain/listening_insights.dart';
import '../../features/work_collection/application/collection_playback.dart';
import '../../features/work_collection/domain/collection_work.dart';

class MyWork {
  MyWork(this.work, {this.local, this.review});
  final CollectionWork work;
  final AudioDetail? local;
  final AsmrWork? review;
  String get key => work.code.isEmpty ? work.id : work.code.toUpperCase();
  String get listeningKey {
    if (AudioDetail.findRjCodeInText(key) == key) return 'rj:$key';
    if (work.online case final online?) return 'asmr:${online.id}';
    if (work.lan case final lan?) return 'remote:${lan.uniqueKey}';
    return 'local:${work.target!.targetPath.replaceAll('\\', '/').toLowerCase()}';
  }

  bool get _remoteNewer {
    if (review == null) return false;
    final localTime = local?.reviewUpdatedAt;
    final onlineTime = review?.reviewUpdatedAt;
    if (localTime == null) {
      return onlineTime != null || local?.listenStatus == null;
    }
    return onlineTime != null && !onlineTime.isBefore(localTime);
  }

  WorkListenStatus? get status =>
      _remoteNewer ? review?.listenStatus : local?.listenStatus;
  int get updated =>
      (_remoteNewer ? review?.reviewUpdatedAt : local?.reviewUpdatedAt)
          ?.millisecondsSinceEpoch ??
      0;
  List<String> get tags => local?.tags ?? review?.tags ?? const [];
  List<String> get voices =>
      local?.voiceActors ?? review?.voiceActors ?? const [];
  String get circle => local?.circleName ?? review?.circleName ?? '';
  bool matches(int kind, AsmrTag tag, {Set<String>? normalizedAliases}) {
    if (kind == 0 &&
        tag.onlineId != null &&
        review?.tagIds.contains(tag.onlineId) == true) {
      return true;
    }
    final aliases =
        normalizedAliases ??
        {for (final alias in tag.aliases) normalizeAsmrTag(alias)};
    if (aliases.isEmpty) return false;
    if (kind == 2) {
      return aliases.contains(normalizeAsmrTag(circle));
    }
    final names = kind == 0 ? tags : voices;
    for (final name in names) {
      if (aliases.contains(normalizeAsmrTag(name))) return true;
    }
    return false;
  }
}

List<MyWork> personalWorks(LibraryFacade library, List<AsmrWork> reviewed) {
  final items = <String, MyWork>{};
  for (final online in reviewed) {
    final entry = MyWork(CollectionWork.online(online), review: online);
    items[entry.key] = entry;
  }
  for (final work in localCollectionWorks(library)) {
    final target = work.target!;
    final detail = library.resolvedAudioDetail(target);
    final entry = MyWork(work, local: detail);
    final old = items[entry.key];
    if (old?.local != null && old!.updated >= entry.updated) continue;
    items[entry.key] = old?.review == null
        ? entry
        : MyWork(work, local: detail, review: old!.review);
  }
  return items.values.toList(growable: false);
}

ListeningWorkMeta resolveListeningWorkMeta(
  ListeningHistoryEntry entry, {
  required Map<String, MyWork> byListeningKey,
  required Map<String, MyWork> byRjCode,
}) {
  final rj = entry.rjCode?.toUpperCase();
  final matched =
      byListeningKey[entry.workKey] ?? (rj == null ? null : byRjCode[rj]);
  final meta = entry.track.remoteMetadata;

  List<String> readList(Object? raw) {
    if (raw is! List) return const <String>[];
    final out = <String>[];
    for (final item in raw) {
      if (item is String && item.trim().isNotEmpty) {
        out.add(item.trim());
      } else if (item is Map) {
        final name = item['name']?.toString().trim();
        if (name != null && name.isNotEmpty) out.add(name);
      }
    }
    return out;
  }

  final voices = <String>{
    ...?matched?.voices,
    ...readList(meta?['voiceActors']),
    ...readList(meta?['vas']),
  }.toList(growable: false);

  var circle = matched?.circle.trim() ?? '';
  if (circle.isEmpty) {
    final rawCircle = meta?['circleName'] ?? meta?['circle'];
    if (rawCircle is String) {
      circle = rawCircle.trim();
    } else if (rawCircle is Map) {
      circle = rawCircle['name']?.toString().trim() ?? '';
    }
  }

  final tags = <String>{
    ...?matched?.tags,
    ...entry.track.tags,
    ...readList(meta?['tags']),
  }.toList(growable: false);

  final status =
      matched?.status ??
      WorkListenStatus.tryFromWireValue(meta?['listenStatus']?.toString());
  final completed =
      status == WorkListenStatus.listened || status == WorkListenStatus.replay;

  return (
    voiceActors: voices,
    circleName: circle,
    tags: tags,
    completed: completed,
  );
}

enum PersonalWorkMode { discover, local, saved, replay }

MyWork? pickPersonalWork(
  Iterable<MyWork> candidates,
  Set<String> seen,
  bool Function(CollectionWork) collected,
  String? previous,
  Random random,
  List<List<AsmrTagInterest>> interests, {
  PersonalWorkMode mode = PersonalWorkMode.discover,
  Set<String> skipped = const {},
}) {
  MyWork? result;
  MyWork? repeat;
  var best = double.infinity;
  var fresh = false;
  final weights = [
    for (final list in interests)
      {
        for (final (i, entry) in list.indexed)
          for (final alias in entry.tag.aliases)
            normalizeAsmrTag(alias): 1 - i / list.length,
      },
  ];
  for (final entry in candidates) {
    if (skipped.contains(entry.key)) continue;
    final played =
        seen.contains(entry.listeningKey) ||
        entry.status == WorkListenStatus.listened ||
        entry.status == WorkListenStatus.replay ||
        entry.status == WorkListenStatus.listening;
    final saved = entry.review?.isFavorite == true || collected(entry.work);
    final eligible = switch (mode) {
      PersonalWorkMode.discover => true,
      PersonalWorkMode.local => entry.work.isLocal,
      PersonalWorkMode.saved => saved && !played,
      PersonalWorkMode.replay => played,
    };
    if (!eligible) continue;
    if (entry.key == previous) {
      repeat = entry;
      continue;
    }
    final unseen = !played && entry.status == null && !saved;
    if (fresh && !unseen) continue;
    if (!fresh && unseen) {
      best = double.infinity;
      fresh = true;
    }
    var weight = 1.0;
    for (final (i, names) in [
      entry.tags,
      entry.voices,
      [entry.circle],
    ].indexed) {
      for (final name in names) {
        weight += weights[i][normalizeAsmrTag(name)] ?? 0;
      }
    }
    final score = -log(1 - random.nextDouble()) / weight;
    if (score < best) {
      best = score;
      result = entry;
    }
  }
  return result ?? repeat;
}
