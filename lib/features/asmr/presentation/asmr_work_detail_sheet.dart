import '../../../core/media/music_track.dart';
import '../../work_collection/application/collection_playback.dart';
import '../../work_collection/presentation/collection_play_actions.dart';
import '../../../app/state/app_runtime_providers.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/work_detail_navigation.dart';
import '../../../core/ui/app_styles.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/work_review_panel.dart';
import '../../../app/localization/app_language_provider.dart';
import '../../../core/ui/interaction_deferred_stream.dart';
import '../../library/presentation/work_detail_entries.dart';
import '../../library/presentation/library_providers.dart';
import '../../library/presentation/work_detail_actions.dart';
import '../../library/presentation/work_image_viewer_page.dart';
import '../application/asmr_library_controller.dart';
import '../application/asmr_work_content_mapping.dart'
    show buildAsmrWorkTextFile;
import '../../work_collection/presentation/collection_actions.dart';
import '../../library/presentation/work_detail_page.dart';
import '../domain/asmr_models.dart';
import 'asmr_download_page.dart';
import 'asmr_error_text.dart';
import 'asmr_favorite_action.dart';
import 'asmr_providers.dart';

Future<void> showAsmrWorkDetailSheet(
  BuildContext context,
  AsmrWork work, {
  bool returnToMain = false,
}) => WorkDetailNavigation.openFrom(
  context,
  ('asmr', work.workKey),
  (routeContext) => buildAppPageRoute<void>(
    context: routeContext,
    settings: const RouteSettings(name: workDetailRouteName),
    separateHeader: true,
    child: buildAsmrWorkDetailPage(work: work),
  ),
  returnToMain: returnToMain,
);

WorkDetailPage buildAsmrWorkDetailPage({Key? key, required AsmrWork work}) =>
    WorkDetailPage.forRemote(
      key: key,
      work: _AsmrWorkDetail(work),
      onlineAction: (detail) => Consumer(
        builder: (context, ref, _) {
          final code = detail.collectionWork.code;
          final local = ref.watch(
            asmrLocalIndexProvider.select((index) => index[code]),
          );
          if (local == null) return const SizedBox.shrink();
          ref.watch(appLanguageStateProvider);
          final i18n = ref.read(appLanguageProviderInstanceProvider);
          return Align(
            alignment: Alignment.centerLeft,
            child: AppLabelledButton(
              FilledButton.icon,
              style: appTonalButtonStyle(context),
              icon: const Icon(
                Icons.folder_open_rounded,
                size: AppControlMetrics.buttonIconSize,
              ),
              label: Text(
                '${i18n.tr('asmr_local_available')}  \u00b7  ${i18n.tr('asmr_open_local')}',
              ),
              onPressed: () => openCollectionWork(context, ref, local),
            ),
          );
        },
      ),
    );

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

final _workReviewProvider = StreamProvider.autoDispose
    .family<WorkReviewDraft?, AsmrWork>((ref, work) {
      final controller = ref.watch(asmrLibraryControllerProvider);
      if (controller == null) return Stream.value(null);
      return interactionDeferredListenableStream(
        source: controller,
        read: () => readAsmrWorkReviewDraft(controller, work),
      ).distinct();
    });

class _AsmrWorkDetail implements OnlineCatalogWorkDetail {
  const _AsmrWorkDetail(this.work);

  final AsmrWork work;

  @override
  String get title => work.title;
  @override
  String get folderName => '';
  @override
  Object get navigationKey => ('asmr', work.workKey);
  @override
  RemoteWorkDetail watchLatest(WidgetRef ref) => this;
  @override
  String get workCode => work.workCode;
  @override
  String get rjCode => work.rjCode;
  @override
  String get circleName => work.circleName;
  @override
  bool get hasSubtitle => work.hasSubtitle;
  @override
  List<String> get voiceActors => work.voiceActors;
  @override
  List<String> get tags => work.tags;
  @override
  String? get preferredCoverUrl {
    final url = work.preferredCoverUrl;
    return url.isEmpty ? work.browseCoverUrls.firstOrNull : url;
  }

  @override
  List<String?> get alternateCoverUrls => work.browseCoverUrls;

  @override
  List<WorkWebsite> get websites => [
    (
      label: 'DLsite',
      uri: workDlsiteUri(
        work.rjCode.isEmpty ? null : work.rjCode,
        sourceUrl: work.sourceUrl,
      ),
    ),
    asmrWorkWebsite(work),
  ];

  AsmrLibraryController _controller(WidgetRef ref) =>
      ref.read(asmrLibraryControllerProvider) ??
      (throw StateError('asmr_controller_unavailable'));

  @override
  Future<List<WorkDetailEdition>> loadEditions(WidgetRef ref) async {
    final controller = _controller(ref);
    final one = work.resourceFor(AsmrCatalogSource.asmrOne);
    if (one != null) {
      final info = await controller.fetchWorkInfo(one.id);
      if (info.work.id != one.id) {
        throw const FormatException('Unexpected ASMR.ONE work information');
      }
      return [
        for (final edition in info.editions)
          (
            code: edition.code,
            label: edition.label,
            resolve: () async {
              if (edition.code == work.workCode) return this;
              final next = await controller.fetchWorkInfo(edition.asmrOneId);
              if (next.work.id != edition.asmrOneId ||
                  next.work.workCode != edition.code) {
                throw const FormatException('Unexpected ASMR.ONE edition');
              }
              return _AsmrWorkDetail(next.work);
            },
          ),
      ];
    }

    if (work.rjCode.isEmpty) return const [];
    final metadata = await ref
        .read(libraryFacadeProvider)
        .metadataService
        .fetchByRjCode(work.rjCode);
    final editions = metadata.languageEditions;
    final resolved = List<AsmrWork?>.filled(editions.length, null);
    const maxConcurrency = 4;
    for (var start = 0; start < editions.length; start += maxConcurrency) {
      final end = start + maxConcurrency > editions.length
          ? editions.length
          : start + maxConcurrency;
      await Future.wait([
        for (var index = start; index < end; index++)
          () async {
            final edition = editions[index];
            resolved[index] = edition.rjCode == work.rjCode
                ? work
                : await controller.findWorkByRjCode(edition.rjCode);
          }(),
      ]);
    }
    final matches = <WorkDetailEdition>[];
    for (var index = 0; index < editions.length; index++) {
      final available = resolved[index];
      if (available == null) continue;
      final edition = editions[index];
      matches.add((
        code: edition.rjCode,
        label: edition.label,
        resolve: () async => _AsmrWorkDetail(available),
      ));
    }
    return matches;
  }

  @override
  WorkDirectorySource? cachedDirectory(WidgetRef ref) {
    final tree = ref
        .read(asmrLibraryControllerProvider)
        ?.trackTreeFor(work.workKey);
    return tree == null ? null : AsmrWorkDirectoryInput(tree);
  }

  @override
  Future<void> initialize(WidgetRef ref) =>
      _controller(ref).initializeForVisiblePage();

  @override
  Future<WorkDirectorySource> refreshDirectory(
    WidgetRef ref, {
    bool forceRefresh = true,
  }) async => AsmrWorkDirectoryInput(
    await _controller(ref).ensureTrackTree(work, forceRefresh: forceRefresh),
  );

  @override
  String directoryErrorLabel(AppLanguageProvider i18n, Object error) =>
      localizedAsmrCatalogErrorText(i18n, error);

  @override
  bool get supportsReview => true;

  @override
  WorkReviewDraft watchReview(WidgetRef ref) {
    final streamed = ref.watch(_workReviewProvider(work)).value;
    if (streamed != null) return streamed;
    return readAsmrWorkReviewDraft(
      ref.read(asmrLibraryControllerProvider),
      work,
    );
  }

  @override
  bool syncsReviewWithCloud(WidgetRef ref) {
    final controller = ref.read(asmrLibraryControllerProvider);
    return (controller?.isAsmrAccountLoggedIn ?? false) &&
        work.resourceFor(AsmrCatalogSource.asmrOne) != null;
  }

  @override
  Future<void> saveReview(
    BuildContext context,
    WidgetRef ref,
    WorkReviewDraft draft,
  ) async {
    await saveAsmrWorkReviewWithFeedback(context, ref, work, draft);
  }

  @override
  bool get supportsEditInfo => false;

  @override
  Future<RemoteWorkDetail?> editInfo(
    BuildContext context,
    WidgetRef ref,
  ) async => null;

  @override
  bool get supportsEntryMutation => false;

  @override
  bool get playable => true;

  @override
  Future<bool> renameEntry(
    BuildContext context,
    WidgetRef ref,
    WorkEntryItem item,
  ) async => false;

  @override
  Future<bool> setEntryAsCover(
    BuildContext context,
    WidgetRef ref,
    WorkEntryItem item,
  ) async => false;

  @override
  Future<void> download(BuildContext context) async {
    await Navigator.of(context).push<AsmrDownloadPageResult>(
      buildAppPageRoute<AsmrDownloadPageResult>(
        context: context,
        child: AsmrDownloadPage(work: work),
      ),
    );
  }

  @override
  CollectionWork get collectionWork => CollectionWork.online(work);

  @override
  Future<bool> play(WidgetRef ref, WorkEntryItem item) =>
      ref
          .read(asmrPlaybackCoordinatorProvider)
          ?.playDirectTrack(work, item.remoteReference as AsmrTrackFile) ??
      (throw StateError('Playback is unavailable.'));

  @override
  Future<MusicTrack?> queueTrack(WidgetRef ref, WorkEntryItem item) async {
    final tracks = await _controller(
      ref,
    ).loadPlayableTracksStartingAt(work, item.remoteReference as AsmrTrackFile);
    return tracks.firstOrNull;
  }

  @override
  Future<bool> addToPlaylist(WidgetRef ref, WorkEntryItem item) =>
      ref
          .read(asmrPlaybackCoordinatorProvider)
          ?.addTrackToPlaylist(work, item.remoteReference as AsmrTrackFile) ??
      (throw StateError('Playback is unavailable.'));
}

class AsmrWorkDirectoryInput implements WorkDirectorySource {
  const AsmrWorkDirectoryInput(this.tree, {this.rootPath = ''});

  final List<AsmrTrackFile> tree;
  final String rootPath;

  @override
  WorkDirectorySnapshot? get resolved =>
      resolvedWorkDirectory(tree, (tree, rootPath));

  @override
  Future<WorkDirectorySnapshot> load() => prepareWorkDirectory(
    tree,
    (tree, rootPath),
    (tree: tree, rootPath: rootPath),
    _buildAsmrWorkDirectorySnapshot,
  );
}

WorkDirectorySnapshot buildAsmrWorkDirectorySnapshot(
  List<AsmrTrackFile> tree,
) => _buildAsmrWorkDirectorySnapshot((tree: tree, rootPath: ''));

WorkDirectorySnapshot _buildAsmrWorkDirectorySnapshot(
  ({List<AsmrTrackFile> tree, String rootPath}) input,
) {
  final (:tree, :rootPath) = input;
  final directories = <String, List<WorkEntryItem>>{rootPath: []};
  final images = <WorkImageItem>[];
  var hasSubtitle = false;

  String childPath(String parent, String name) =>
      parent.isEmpty ? name : '$parent/$name';

  final texts = collectAsmrWorkTextFiles(tree);
  final textsByPath = {for (final text in texts) text.relativePath: text};
  void remoteTree(List<AsmrTrackFile> nodes, String path) {
    final entries = directories.putIfAbsent(path, () => []);
    for (final node in nodes) {
      hasSubtitle |= node.isSubtitle;
      // Japanese ASMR wraps its catalog in a site-name folder. It is not a
      // work directory; keep the source nodes and paths for playback/downloads.
      if (path.isEmpty && node.isFolder && node.title == 'japaneseasmr.com') {
        remoteTree(node.children, path);
        continue;
      }
      if (node.isFolder) {
        entries.add(
          WorkEntryItem(
            name: node.title,
            relativePath: node.relativePath,
            type: WorkEntryType.folder,
            remoteReference: node,
          ),
        );
        remoteTree(node.children, childPath(path, node.title));
      } else if (node.isAudio) {
        entries.add(
          WorkEntryItem(
            name: node.displayTitle,
            relativePath: node.relativePath,
            type: WorkEntryType.audio,
            remoteExtension: node.resolvedExtension,
            isRemoteVideo: node.isVideo,
            fullPathOrUrl: node.streamUrl ?? '',
            duration: node.duration,
            fileSizeBytes: node.size,
            remoteReference: node,
          ),
        );
      } else if (node.isText) {
        entries.add(
          WorkEntryItem(
            name: node.title,
            relativePath: node.relativePath,
            type: WorkEntryType.text,
            remoteExtension: node.resolvedExtension,
            textFile: textsByPath[node.relativePath],
            fileSizeBytes: node.size,
            remoteReference: node,
          ),
        );
      } else if (node.isSubtitle) {
        final subtitleFile = buildAsmrWorkTextFile(node);
        entries.add(
          WorkEntryItem(
            name: node.title,
            relativePath: node.relativePath,
            type: WorkEntryType.subtitle,
            remoteExtension: node.resolvedExtension,
            fullPathOrUrl:
                subtitleFile?.path ?? (node.streamUrl ?? node.downloadUrl ?? ''),
            textFile: subtitleFile,
            fileSizeBytes: node.size,
            remoteReference: node,
          ),
        );
      } else if (node.isImage) {
        final image = WorkImageItem(
          name: node.title,
          path: node.remoteImageUrl ?? '',
          relativePath: node.relativePath,
        );
        images.add(image);
        entries.add(
          WorkEntryItem(
            name: image.name,
            relativePath: image.relativePath,
            type: WorkEntryType.image,
            remoteExtension: node.resolvedExtension,
            fileSizeBytes: node.size,
            fullPathOrUrl: image.path,
            remoteReference: node,
            imageItem: image,
          ),
        );
      }
    }
  }

  remoteTree(tree, rootPath);
  return WorkDirectorySnapshot(
    directories: directories,
    images: images,
    texts: texts,
    hasSubtitle: hasSubtitle,
  );
}
