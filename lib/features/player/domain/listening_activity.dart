import '../../../core/media/music_track.dart';
import '../../../core/media/audio_detail.dart';

String listeningWorkKey(MusicTrack track) {
  final rj = AudioDetail.findRjCodeInText(
    [
      track.remoteMetadata?['sourceId'],
      track.groupSubtitle,
      track.groupTitle,
      track.path,
    ].join(' '),
  );
  if (rj != null) return 'rj:${rj.toUpperCase()}';
  final id = track.remoteMetadata?['id'];
  if (track.isRemoteAsmr && id != null) return 'asmr:$id';
  if (track.isRemoteSource) {
    final workKey = track.remoteMetadata?['workKey']?.toString().trim() ?? '';
    if (workKey.isNotEmpty) return 'remote:$workKey';
  }
  return 'local:${track.groupKey.replaceAll('\\', '/').toLowerCase()}';
}

final class ListeningDay {
  const ListeningDay({required this.date, required this.duration});
  final DateTime date;
  final Duration duration;
}

final class ListeningHistoryEntry {
  const ListeningHistoryEntry({
    required this.workKey,
    required this.track,
    this.lastPlayedAt,
    this.legacyOrder = 0,
  });
  final String workKey;
  final MusicTrack track;
  final DateTime? lastPlayedAt;
  final int legacyOrder;

  String? get rjCode {
    final metadata = track.remoteMetadata;
    final resources = metadata?['resources'];
    return AudioDetail.findRjCodeInText([
      metadata?['rjCode'],
      workKey,
      metadata?['sourceId'],
      if (resources is List)
        for (final resource in resources.whereType<Map<Object?, Object?>>())
          resource['code'],
      metadata?['syncWorkKey'],
      metadata?['folderName'],
      track.groupSubtitle,
      track.groupTitle,
      track.groupKey,
      track.path,
      track.displayName,
    ].join(' '));
  }

  bool matchesKeyword(String keyword) {
    if (keyword.isEmpty) return true;
    return [
      track.groupTitle,
      track.groupSubtitle,
      track.displayName,
      workKey,
      track.remoteMetadata?['title'],
      track.remoteMetadata?['sourceId'],
      track.remoteMetadata?['rjCode'],
      rjCode,
    ].any((value) => value?.toString().toLowerCase().contains(keyword) == true);
  }

  MusicTrack get snapshot {
    final code = rjCode;
    if (code == null || track.remoteMetadata?['rjCode'] == code) return track;
    return track.copyWith(remoteMetadata: {...?track.remoteMetadata, 'rjCode': code});
  }
}

final class ListeningActivityView {
  const ListeningActivityView({
    this.days = const [],
    this.history = const [],
    this.hasMoreHistory = false,
  });
  final List<ListeningDay> days;
  static const historyBatchSize = 30;

  final List<ListeningHistoryEntry> history;
  final bool hasMoreHistory;
}

final class ListeningWorkContribution {
  const ListeningWorkContribution({
    required this.workKey,
    required this.track,
    required this.milliseconds,
    required this.lastPlayedAtMs,
  });
  final String workKey;
  final MusicTrack track;
  final int milliseconds;
  final int lastPlayedAtMs;
}

final class ListeningDayContribution {
  const ListeningDayContribution({
    required this.date,
    required this.totalMs,
    required this.works,
  });
  final String date;
  final int totalMs;
  final List<ListeningWorkContribution> works;
}

typedef ListeningWorkDuration = ({
  ListeningHistoryEntry entry,
  Duration duration,
});

abstract interface class ListeningActivityDetailsRepository {
  Future<List<ListeningHistoryEntry>> searchHistory(
    String keyword, {
    HistoryRange? range,
    ListeningHistoryEntry? after,
    required int limit,
  });
  Future<List<ListeningWorkDuration>> loadWorkDurationsForDate(DateTime date);
  Future<List<ListeningWorkDuration>> loadWorkDurationsInRange({
    DateTime? start,
    DateTime? endExclusive,
  });
  Future<double?> loadOtherDeviceShare();
  Future<void> removeHistoryEntries(Set<String>? keys);
}

typedef HistoryRange = ({DateTime start, DateTime endExclusive});

abstract class ListeningActivityRepository {
  Future<bool> importBatch(String batchId, List<ListeningDayContribution> days);
  Future<List<ListeningDay>> loadDays();
  Future<Map<String, int>> loadWorkTotalMilliseconds(
    Iterable<String> workKeys,
  ) async => const <String, int>{};
  Future<List<ListeningHistoryEntry>> loadHistory({
    HistoryRange? range,
    ListeningHistoryEntry? after,
    int limit = 40,
  });
  Future<ListeningHistoryEntry?> removeHistoryEntry(String workKey);
  Future<void> restoreHistoryEntry(ListeningHistoryEntry entry);
  Future<MusicTrack?> findTrack(String workKey);
  Future<void> seedHistory(List<ListeningHistoryEntry> entries);
}
