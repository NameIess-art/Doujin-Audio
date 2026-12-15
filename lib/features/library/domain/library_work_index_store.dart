import '../../../core/media/audio_detail.dart';
import 'library_work_index.dart';

abstract interface class LibraryWorkIndexStore {
  /// Replaces complete works and their entries atomically. It never writes
  /// the authoritative user metadata supplied in a work's detail projection.
  /// A throwing [checkCurrent] aborts the transaction.
  Future<void> replaceWorkIndex(
    Iterable<LibraryWorkRecord> works, {
    Iterable<AudioDetailTarget> removedTargets = const [],
    void Function()? checkCurrent,
  });

  Future<LibraryWorkRecord?> loadWorkIndex(
    AudioDetailTarget target, {
    bool includeEntries = true,
  });

  Future<List<LibraryWorkRecord>> loadWorkCards({int offset = 0, int? limit});
  Future<List<LibraryWorkRecord>> loadWorkIndexes({bool forSearch = false});
  Future<List<LibraryWorkRecord>> loadWorkIndexesForTargets(
    Iterable<AudioDetailTarget> targets,
  );
  Future<List<LibraryWorkRecord>> loadWorkCardsForTargets(
    Iterable<AudioDetailTarget> targets,
  );

  Future<bool> updateWorkCover(
    AudioDetailTarget target, {
    required String coverPath,
    required String? thumbnailPath,
  });
  Future<int> countWorkCards();
  Future<List<LibraryWorkEntry>> loadWorkDirectory(
    AudioDetailTarget target, {
    String parentPath = '',
  });
  Future<List<LibraryWorkRecord>> loadWorkPreparationStates();
  Future<Map<AudioDetailTarget, List<String>>> loadWorkArtifactPaths();
  Future<Set<AudioDetailTarget>?> searchWorkTargets({
    required List<String> requiredTerms,
    required List<String> optionalTerms,
  });
  Future<void> clearWorkIndex();
}
