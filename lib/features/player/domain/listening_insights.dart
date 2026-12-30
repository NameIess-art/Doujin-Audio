import '../../../core/immutable_collections.dart';
import 'listening_activity.dart';

enum ListeningReportRange { days7, days30, thisYear, allTime }

final class ListeningRankedItem {
  const ListeningRankedItem({
    required this.label,
    required this.duration,
    required this.workCount,
  });

  final String label;
  final Duration duration;
  final int workCount;
}

typedef ListeningWorkMeta = ({
  List<String> voiceActors,
  String circleName,
  List<String> tags,
  bool completed,
});

final class ListeningInsightsReport {
  ListeningInsightsReport({
    required this.range,
    required this.totalDuration,
    required this.activeDays,
    required this.dailyAverage,
    required this.currentStreakDays,
    required this.longestStreakDays,
    required this.totalWorksHeard,
    required this.completedWorksCount,
    required this.completionRate,
    required List<Duration> weekdayTotals,
    required List<ListeningWorkDuration> topWorks,
    required List<ListeningRankedItem> topVoiceActors,
    required List<ListeningRankedItem> topCircles,
    required List<ListeningRankedItem> topTags,
  }) : weekdayTotals = immutableList(weekdayTotals),
       topWorks = immutableList(topWorks),
       topVoiceActors = immutableList(topVoiceActors),
       topCircles = immutableList(topCircles),
       topTags = immutableList(topTags);

  final ListeningReportRange range;
  final Duration totalDuration;
  final int activeDays;
  final Duration dailyAverage;
  final int currentStreakDays;
  final int longestStreakDays;
  final int totalWorksHeard;
  final int completedWorksCount;
  final double? completionRate;

  /// Index 0 = Monday .. 6 = Sunday.
  final List<Duration> weekdayTotals;
  final List<ListeningWorkDuration> topWorks;
  final List<ListeningRankedItem> topVoiceActors;
  final List<ListeningRankedItem> topCircles;
  final List<ListeningRankedItem> topTags;

  bool get isEmpty => totalDuration <= Duration.zero && topWorks.isEmpty;
}

({DateTime? start, DateTime? endExclusive}) listeningReportBounds(
  ListeningReportRange range, {
  required DateTime now,
}) {
  final today = _dayOnly(now);
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  return switch (range) {
    ListeningReportRange.days7 => (
      start: DateTime(today.year, today.month, today.day - 6),
      endExclusive: tomorrow,
    ),
    ListeningReportRange.days30 => (
      start: DateTime(today.year, today.month, today.day - 29),
      endExclusive: tomorrow,
    ),
    ListeningReportRange.thisYear => (
      start: DateTime(today.year),
      endExclusive: tomorrow,
    ),
    ListeningReportRange.allTime => (start: null, endExclusive: null),
  };
}

DateTime _dayOnly(DateTime d) {
  final local = d.toLocal();
  return DateTime(local.year, local.month, local.day);
}

int _computeCurrentStreak(Set<DateTime> activeDates, DateTime today) {
  if (activeDates.isEmpty) return 0;
  final yesterday = DateTime(today.year, today.month, today.day - 1);
  final start = activeDates.contains(today)
      ? today
      : (activeDates.contains(yesterday) ? yesterday : null);
  if (start == null) return 0;
  var cursor = start;
  var streak = 0;
  while (activeDates.contains(cursor)) {
    streak++;
    cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
  }
  return streak;
}

int _computeLongestStreak(Iterable<DateTime> dates) {
  final sorted = dates.toSet().toList()..sort();
  if (sorted.isEmpty) return 0;
  var best = 1;
  var current = 1;
  for (var i = 1; i < sorted.length; i++) {
    final expected = DateTime(
      sorted[i - 1].year,
      sorted[i - 1].month,
      sorted[i - 1].day + 1,
    );
    if (sorted[i] == expected) {
      current++;
      if (current > best) best = current;
    } else {
      current = 1;
    }
  }
  return best;
}

ListeningInsightsReport buildListeningInsightsReport({
  required ListeningReportRange range,
  required List<ListeningDay> allDays,
  required List<ListeningWorkDuration> rangeWorks,
  required ListeningWorkMeta Function(ListeningHistoryEntry entry)
  resolveWorkMeta,
  DateTime? now,
  int topLimit = 10,
}) {
  final reference = now ?? DateTime.now();
  final today = _dayOnly(reference);
  final bounds = listeningReportBounds(range, now: reference);

  final allActiveDates = <DateTime>{};
  final rangeActiveDates = <DateTime>{};
  final weekdayTotals = List<Duration>.filled(7, Duration.zero);
  var totalMs = 0;

  for (final day in allDays) {
    if (day.duration <= Duration.zero) continue;
    final date = _dayOnly(day.date);
    allActiveDates.add(date);
    if (bounds.start != null && date.isBefore(bounds.start!)) continue;
    if (bounds.endExclusive != null && !date.isBefore(bounds.endExclusive!)) {
      continue;
    }
    rangeActiveDates.add(date);
    totalMs += day.duration.inMilliseconds;
    final weekdayIndex = date.weekday - 1; // 0 = Monday .. 6 = Sunday
    weekdayTotals[weekdayIndex] += day.duration;
  }

  final activeDays = rangeActiveDates.length;
  final totalDuration = Duration(milliseconds: totalMs);
  final dailyAverage = activeDays > 0
      ? Duration(milliseconds: totalMs ~/ activeDays)
      : Duration.zero;

  final voiceAcc = <String, ({String label, int ms, int works})>{};
  final circleAcc = <String, ({String label, int ms, int works})>{};
  final tagAcc = <String, ({String label, int ms, int works})>{};

  void addRank(
    Map<String, ({String label, int ms, int works})> map,
    String rawLabel,
    int ms,
  ) {
    final trimmed = rawLabel.trim();
    if (trimmed.isEmpty) return;
    final key = trimmed.toLowerCase();
    final existing = map[key];
    if (existing == null) {
      map[key] = (label: trimmed, ms: ms, works: 1);
    } else {
      map[key] = (
        label: existing.label,
        ms: existing.ms + ms,
        works: existing.works + 1,
      );
    }
  }

  final positiveWorks = <ListeningWorkDuration>[];
  var completedCount = 0;

  for (final item in rangeWorks) {
    final ms = item.duration.inMilliseconds;
    if (ms <= 0) continue;
    positiveWorks.add(item);
    final meta = resolveWorkMeta(item.entry);
    if (meta.completed) completedCount++;

    final seenVoices = <String>{};
    for (final va in meta.voiceActors) {
      final norm = va.trim().toLowerCase();
      if (norm.isNotEmpty && seenVoices.add(norm)) {
        addRank(voiceAcc, va, ms);
      }
    }
    if (meta.circleName.trim().isNotEmpty) {
      addRank(circleAcc, meta.circleName, ms);
    }
    final seenTags = <String>{};
    for (final tag in meta.tags) {
      final norm = tag.trim().toLowerCase();
      if (norm.isNotEmpty && seenTags.add(norm)) {
        addRank(tagAcc, tag, ms);
      }
    }
  }

  positiveWorks.sort((a, b) {
    final byMs = b.duration.compareTo(a.duration);
    return byMs != 0 ? byMs : a.entry.workKey.compareTo(b.entry.workKey);
  });

  List<ListeningRankedItem> topRanked(
    Map<String, ({String label, int ms, int works})> map,
  ) {
    final entries = map.values.toList()
      ..sort((a, b) {
        final byMs = b.ms.compareTo(a.ms);
        if (byMs != 0) return byMs;
        final byWorks = b.works.compareTo(a.works);
        if (byWorks != 0) return byWorks;
        return a.label.toLowerCase().compareTo(b.label.toLowerCase());
      });
    return entries
        .take(topLimit)
        .map(
          (e) => ListeningRankedItem(
            label: e.label,
            duration: Duration(milliseconds: e.ms),
            workCount: e.works,
          ),
        )
        .toList(growable: false);
  }

  final totalWorks = positiveWorks.length;
  return ListeningInsightsReport(
    range: range,
    totalDuration: totalDuration,
    activeDays: activeDays,
    dailyAverage: dailyAverage,
    currentStreakDays: _computeCurrentStreak(allActiveDates, today),
    longestStreakDays: _computeLongestStreak(allActiveDates),
    totalWorksHeard: totalWorks,
    completedWorksCount: completedCount,
    completionRate: totalWorks > 0 ? completedCount / totalWorks : null,
    weekdayTotals: weekdayTotals,
    topWorks: positiveWorks.take(topLimit).toList(growable: false),
    topVoiceActors: topRanked(voiceAcc),
    topCircles: topRanked(circleAcc),
    topTags: topRanked(tagAcc),
  );
}
