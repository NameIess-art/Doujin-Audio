import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

import '../immutable_collections.dart';
import 'music_track.dart';
import 'natural_sort.dart';
import 'path_matcher.dart';

const Set<String> remoteMediaAudioExtensions = <String>{
  '.mp3',
  '.aac',
  '.m4a',
  '.ogg',
  '.oga',
  '.opus',
  '.wav',
  '.flac',
  '.3gp',
  '.mp4',
  '.m4v',
  '.webm',
  '.mkv',
  '.avi',
  '.mov',
  '.wmv',
};

const Set<String> remoteMediaVideoExtensions = <String>{
  '.mp4',
  '.m4v',
  '.webm',
  '.mkv',
  '.avi',
  '.mov',
  '.wmv',
};

const Set<String> remoteMediaSubtitleExtensions = <String>{
  '.vtt',
  '.webvtt',
  '.lrc',
  '.srt',
  '.ass',
  '.ssa',
};

const Set<String> remoteMediaTextExtensions = <String>{'.txt', '.md', '.pdf'};

const Set<String> remoteMediaImageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
  '.heic',
  '.heif',
};

@immutable
class RemoteMediaFile {
  RemoteMediaFile({
    required this.hash,
    required this.title,
    required this.type,
    required this.streamUrl,
    required this.downloadUrl,
    required this.lowQualityUrl,
    required this.duration,
    required this.size,
    required List<RemoteMediaFile> children,
    required this.workId,
    required this.workTitle,
    required this.sourceId,
    required this.relativePath,
    this.workKey,
    this.originalRelativePath,
  }) : children = immutableList(children);

  final String hash;
  final String title;
  final String type;
  final String? streamUrl;
  final String? downloadUrl;
  final String? lowQualityUrl;
  final Duration duration;
  final int size;
  final List<RemoteMediaFile> children;
  final int workId;
  final String workTitle;
  final String sourceId;
  final String relativePath;
  // Download folder flattening must not change path-based online identities.
  final String? originalRelativePath;
  final String? workKey;

  bool get isFolder => type == 'folder';
  bool get isAudio =>
      (type == 'audio' || type == 'video') &&
      remoteMediaAudioExtensions.contains(resolvedExtension);
  bool get isVideo =>
      !isFolder && remoteMediaVideoExtensions.contains(resolvedExtension);
  String get stableKey => hash.trim().isNotEmpty
      ? 'hash:$hash'
      : 'path:${originalRelativePath ?? relativePath}';
  bool get isSubtitle =>
      !isFolder && remoteMediaSubtitleExtensions.contains(resolvedExtension);
  bool get isText =>
      !isFolder &&
      !isSubtitle &&
      (remoteMediaTextExtensions.contains(resolvedExtension) ||
          (type == 'text' &&
              !remoteMediaSubtitleExtensions.contains(resolvedExtension)) ||
          type == 'pdf');
  bool get isImage =>
      !isFolder &&
      (remoteMediaImageExtensions.contains(resolvedExtension) ||
          type == 'image');
  String? get remoteImageUrl {
    if (!isImage) return null;
    final stream = streamUrl?.trim();
    if (stream != null && PathMatcher.isRemoteUri(stream)) return stream;
    final download = downloadUrl?.trim();
    return download != null && PathMatcher.isRemoteUri(download)
        ? download
        : null;
  }

  late final bool hasBrowsableContent =
      isAudio || children.any((child) => child.hasBrowsableContent);
  String get stemKey => _matchingStem(relativePath);
  String get baseNameStem => _matchingStem(title);
  late final String resolvedExtension = _resolvedExtensionForCandidates(
    <String?>[title, streamUrl, downloadUrl, lowQualityUrl],
  );
  String get displayTitle =>
      isAudio ? path.basenameWithoutExtension(title) : title;

  RemoteMediaFile withChildren(
    List<RemoteMediaFile> children, {
    String? relativePath,
  }) => RemoteMediaFile(
    hash: hash,
    title: title,
    type: type,
    streamUrl: streamUrl,
    downloadUrl: downloadUrl,
    lowQualityUrl: lowQualityUrl,
    duration: duration,
    size: size,
    children: children,
    workId: workId,
    workTitle: workTitle,
    sourceId: sourceId,
    relativePath: relativePath ?? this.relativePath,
    originalRelativePath:
        originalRelativePath ??
        (relativePath != null && relativePath != this.relativePath
            ? this.relativePath
            : null),
    workKey: workKey,
  );

  MusicTrack toMusicTrack({
    String? groupTitleOverride,
    String? remoteCoverUrl,
    String? remoteMetadataKind,
    Map<String, Object?>? remoteMetadata,
    Iterable<String> preferredPlaybackUrls = const <String>[],
  }) {
    final fullQualityPlaybackUrls =
        <String>[
              ...preferredPlaybackUrls.map((url) => url.trim()),
              streamUrl?.trim() ?? '',
              downloadUrl?.trim() ?? '',
            ]
            .where((url) => url.isNotEmpty && url != lowQualityUrl?.trim())
            .toSet()
            .toList(growable: false);
    final playbackUrls = <String>[
      ...fullQualityPlaybackUrls,
      lowQualityUrl?.trim() ?? '',
    ].where((url) => url.isNotEmpty).toSet().toList(growable: false);
    final metadata = Map<String, Object?>.from(
      remoteMetadata ?? const <String, Object?>{},
    );
    metadata['playbackUrls'] ??= playbackUrls;
    metadata['fullQualityPlaybackUrls'] ??= fullQualityPlaybackUrls;
    final resolvedPlaybackUrls = metadata['playbackUrls'] as List<String>;
    final playbackUrl = resolvedPlaybackUrls.isEmpty
        ? ''
        : resolvedPlaybackUrls.first;
    return MusicTrack(
      path: playbackUrl,
      displayName: displayTitle,
      groupKey: 'asmr-work-${workKey ?? metadata['workKey'] ?? workId}',
      groupTitle: groupTitleOverride ?? workTitle,
      groupSubtitle: sourceId,
      isSingle: false,
      isVideo: isVideo,
      remoteCoverUrl: remoteCoverUrl,
      remoteMetadataKind:
          remoteMetadataKind ??
          (workKey?.startsWith('source:japaneseAsmr:') == true
              ? 'jp-asmr'
              : null),
      remoteMetadata: metadata,
      duration: duration,
      fileSizeBytes: size,
    );
  }

  factory RemoteMediaFile.fromJson(
    Map<String, dynamic> json, {
    String parentPath = '',
  }) {
    final title = (json['title'] as String?) ?? '';
    final nextPath = parentPath.isEmpty ? title : '$parentPath/$title';
    final children = (json['children'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map((child) => RemoteMediaFile.fromJson(child, parentPath: nextPath))
        .toList(growable: false);
    final work = json['work'] as Map<String, dynamic>?;
    return RemoteMediaFile(
      hash: (json['hash'] as String?) ?? '',
      title: title,
      type: (json['type'] as String?) ?? '',
      streamUrl: json['mediaStreamUrl'] as String?,
      downloadUrl: json['mediaDownloadUrl'] as String?,
      lowQualityUrl: json['streamLowQualityUrl'] as String?,
      duration: Duration(
        milliseconds: (((json['duration'] as num?)?.toDouble() ?? 0) * 1000)
            .round(),
      ),
      size: (json['size'] as num?)?.toInt() ?? 0,
      children: children,
      workId: (work?['id'] as num?)?.toInt() ?? 0,
      workTitle: (json['workTitle'] as String?) ?? '',
      sourceId: (work?['source_id'] as String?) ?? '',
      relativePath: nextPath,
      workKey: json['workKey'] as String?,
    );
  }
}

List<RemoteMediaFile> sortRemoteMediaTreeNaturally(
  Iterable<RemoteMediaFile> nodes,
) {
  final sorted = nodes.map((node) {
    if (node.children.isEmpty) return node;
    return node.withChildren(sortRemoteMediaTreeNaturally(node.children));
  }).toList();
  sorted.sort((left, right) {
    return compareNaturalTreeEntries(
      leftIsFolder: left.isFolder,
      leftName: left.title,
      leftPath: left.relativePath,
      rightIsFolder: right.isFolder,
      rightName: right.title,
      rightPath: right.relativePath,
    );
  });
  return List<RemoteMediaFile>.unmodifiable(sorted);
}

bool isRemoteMediaTreeSortedNaturally(List<RemoteMediaFile> nodes) {
  for (var index = 0; index < nodes.length; index++) {
    final current = nodes[index];
    if (index > 0 &&
        compareNaturalTreeEntries(
              leftIsFolder: nodes[index - 1].isFolder,
              leftName: nodes[index - 1].title,
              leftPath: nodes[index - 1].relativePath,
              rightIsFolder: current.isFolder,
              rightName: current.title,
              rightPath: current.relativePath,
            ) >
            0) {
      return false;
    }
    if (current.children.isNotEmpty &&
        !isRemoteMediaTreeSortedNaturally(current.children)) {
      return false;
    }
  }
  return true;
}

String _matchingStem(String value) {
  var current = value.toLowerCase();
  while (current.isNotEmpty) {
    final extension = path.extension(current);
    if (extension.isEmpty) break;
    if (!remoteMediaSubtitleExtensions.contains(extension) &&
        !remoteMediaAudioExtensions.contains(extension)) {
      break;
    }
    current = path.withoutExtension(current);
  }
  return current;
}

String _resolvedExtensionForCandidates(List<String?> candidates) {
  for (final candidate in candidates) {
    final extension = _pathExtensionFromCandidate(candidate);
    if (extension.isNotEmpty) {
      return extension;
    }
  }
  return '';
}

String _pathExtensionFromCandidate(String? candidate) {
  if (candidate == null) return '';
  final trimmed = candidate.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  final sourcePath = uri != null && uri.hasScheme ? uri.path : trimmed;
  return path.extension(sourcePath).toLowerCase();
}
