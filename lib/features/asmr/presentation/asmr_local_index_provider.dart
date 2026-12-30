import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../library/presentation/library_providers.dart';
import '../../work_collection/application/collection_playback.dart';
import '../../work_collection/domain/collection_work.dart';
import '../domain/asmr_models.dart';

final asmrLocalIndexProvider =
    Provider.autoDispose<Map<String, CollectionWork>>((ref) {
      ref.watch(
        libraryStateProvider.select((state) {
          final s = state.value;
          return (
            s?.structureRevision,
            s?.detailRevision,
            s?.contentRevision,
            s?.categorySnapshotRevision,
          );
        }),
      );
      final works = localCollectionWorks(ref.watch(libraryFacadeProvider));
      final index = <String, CollectionWork>{};
      for (final work in works) {
        final code = normalizeAsmrWorkCode(work.code);
        if (code.isNotEmpty) index.putIfAbsent(code, () => work);
      }
      return index;
    });
