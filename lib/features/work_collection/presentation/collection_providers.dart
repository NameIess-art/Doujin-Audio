import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../library/presentation/library_providers.dart';
import '../application/collection_controller.dart';
import '../application/collection_playback.dart';
import '../domain/collection_store.dart';

final collectionStoreProvider = Provider<CollectionStore?>((ref) => null);

final collectionControllerProvider =
    ChangeNotifierProvider<CollectionController?>((ref) {
      final store = ref.watch(collectionStoreProvider);
      if (store == null) return null;
      final library = ref.watch(libraryFacadeProvider);
      final remote = ref.read(remoteLibraryControllerProvider);
      final controller = CollectionController(
        store,
        connectedWorks: () => remote.connectedLanWorks,
        localCollectionId: ref.read(lanMediaServerServiceProvider).collectionIdForTarget,
        onMembershipChanged: remote.scheduleCollectionSync,
        catalog: () => localCollectionWorks(library),
        catalogChanges: library.states
            .map(
              (s) => (
                s.structureRevision,
                s.detailRevision,
                s.contentRevision,
                s.categorySnapshotRevision,
              ),
            )
            .distinct()
            .map((s) => s.$1),
      );
      // Only catalog replacement and connectivity affect LAN membership.
      List<Object> catalogs() => [
        for (final s in remote.sources)
          if (s.isLan && remote.canEnterSource(s.id)) remote.worksFor(s.id),
      ];
      var previous = catalogs();
      ref.listen(remoteLibraryControllerProvider, (_, _) {
        final current = catalogs();
        if (listEquals(previous, current)) return;
        previous = current;
        controller.rebind();
      });
      return controller;
    });
