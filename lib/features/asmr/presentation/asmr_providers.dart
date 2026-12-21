import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ui/interaction_deferred_stream.dart';
import '../../../core/logging/app_log_service.dart';
import '../application/asmr_download_manager.dart';
import '../application/asmr_library_controller.dart';
import '../application/asmr_playback_coordinator.dart';
import '../domain/asmr_models.dart';

final asmrDownloadManagerProvider = Provider<AsmrDownloadManager?>((ref) {
  return null;
});

final asmrLibraryControllerProvider = Provider<AsmrLibraryController?>((ref) {
  return null;
});

({String label, Uri? uri}) asmrWorkWebsite(AsmrWork work) {
  final source = work.preferredResource;
  if (source.source == AsmrCatalogSource.japaneseAsmr) {
    final uri = Uri.tryParse(source.pageUrl);
    return (
      label: 'Japanese ASMR',
      uri:
          uri?.scheme == 'https' &&
              (uri?.host == 'japaneseasmr.com' ||
                  uri?.host == 'www.japaneseasmr.com')
          ? uri
          : null,
    );
  }
  final code = work.workCode;
  return (
    label: 'ASMR.ONE',
    uri: code.isNotEmpty
        ? Uri.https('www.asmr.one', '/work/$code')
        : source.id > 0
        ? Uri.https('www.asmr.one', '/work/${source.id}')
        : null,
  );
}

final asmrTagInterestsProvider =
    StreamProvider.autoDispose<List<AsmrTagInterest>>(
      (ref) =>
          _interestStream(ref, (controller) => controller.interestTags, 'tag'),
    );

final asmrVoiceActorInterestsProvider =
    StreamProvider.autoDispose<List<AsmrTagInterest>>(
      (ref) => _interestStream(
        ref,
        (controller) => controller.voiceActorInterests,
        'voice',
      ),
    );

final asmrCircleInterestsProvider =
    StreamProvider.autoDispose<List<AsmrTagInterest>>(
      (ref) => _interestStream(
        ref,
        (controller) => controller.circleInterests,
        'circle',
      ),
    );

Stream<List<AsmrTagInterest>> _interestStream(
  Ref ref,
  List<AsmrTagInterest> Function(AsmrLibraryController) read,
  String kind,
) async* {
  final controller = ref.watch(asmrLibraryControllerProvider);
  if (controller == null) {
    yield const [];
    return;
  }
  try {
    await controller.ensureTagInterests();
  } catch (error, stack) {
    AppLogService.warning(
      'asmr_${kind}_interests_load_failed',
      error: error,
      stackTrace: stack,
    );
    rethrow;
  }
  final useVersions = controller.supportsVersionedSnapshots;
  yield* interactionDeferredListenableStream(
    source: controller,
    version: useVersions ? () => controller.interestViewVersion : null,
    read: () => read(controller),
    deferInitialRead: true,
    structural: true,
  ).distinct((previous, next) => identical(previous, next));
}

final asmrLibraryGlobalStateProvider =
    StreamProvider<AsmrLibraryGlobalViewState?>((ref) {
      final controller = ref.watch(asmrLibraryControllerProvider);
      if (controller == null) return Stream.value(null);
      final useVersions = controller.supportsVersionedSnapshots;
      return interactionDeferredListenableStream(
        source: controller,
        version: useVersions ? () => controller.globalRevision : null,
        read: () => controller.globalViewState,
      );
    });

typedef AsmrCategoryStateRequest = ({
  AsmrCategoryType category,
  String searchQuery,
  bool searchSession,
});

final asmrCategoryStateProvider = StreamProvider.autoDispose
    .family<AsmrCategoryViewState?, AsmrCategoryStateRequest>((ref, request) {
      final controller = ref.watch(asmrLibraryControllerProvider);
      if (controller == null) return Stream.value(null);
      final useVersions = controller.supportsVersionedSnapshots;
      return interactionDeferredListenableStream(
        source: controller,
        deferInitialRead:
            request.searchQuery.isNotEmpty ||
            request.searchSession ||
            !controller.hasLoadedCategory(request.category),
        structural: true,
        version: useVersions
            ? () => controller.categoryViewVersion(
                request.category,
                searchQuery: request.searchQuery,
                searchSession: request.searchSession,
              )
            : null,
        read: () => controller.categoryViewState(
          request.category,
          searchQuery: request.searchQuery,
          searchSession: request.searchSession,
        ),
      );
    });

final asmrAuthStateProvider = StreamProvider<AsmrAuthViewState?>((ref) {
  final controller = ref.watch(asmrLibraryControllerProvider);
  if (controller == null) return Stream.value(null);
  final useVersions = controller.supportsVersionedSnapshots;
  return interactionDeferredListenableStream(
    source: controller,
    version: useVersions ? () => controller.authViewVersion : null,
    read: () => controller.authViewState,
  );
});

final asmrSyncStateProvider = StreamProvider<AsmrSyncViewState?>((ref) {
  final controller = ref.watch(asmrLibraryControllerProvider);
  if (controller == null) return Stream.value(null);
  final useVersions = controller.supportsVersionedSnapshots;
  return interactionDeferredListenableStream(
    source: controller,
    version: useVersions ? () => controller.syncViewVersion : null,
    read: () => controller.syncViewState,
  );
});

final asmrPlaybackCoordinatorProvider = Provider<AsmrPlaybackCoordinator?>(
  (ref) => null,
);

final asmrDownloadTaskIdsProvider = StreamProvider<List<String>>((ref) {
  final manager = ref.watch(asmrDownloadManagerProvider);
  return manager?.taskIdsStream ?? Stream.value(const <String>[]);
});

final asmrDownloadButtonViewStateProvider =
    StreamProvider<AsmrDownloadButtonViewState>((ref) {
      final manager = ref.watch(asmrDownloadManagerProvider);
      return manager?.buttonViewStateStream ??
          Stream.value(
            const AsmrDownloadButtonViewState(visible: false, progress: null),
          );
    });

final _asmrDownloadTaskSnapshotProvider = StreamProvider.autoDispose
    .family<AsmrDownloadTaskSnapshot?, String>((ref, workId) {
      final manager = ref.watch(asmrDownloadManagerProvider);
      return manager?.taskStream(workId) ?? Stream.value(null);
    });

final asmrDownloadTaskProvider = Provider.autoDispose
    .family<AsmrDownloadTaskSnapshot?, String>((ref, workId) {
      final manager = ref.watch(asmrDownloadManagerProvider);
      return ref.watch(_asmrDownloadTaskSnapshotProvider(workId)).value ??
          manager?.getTask(workId);
    });
