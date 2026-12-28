import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/painting.dart';

import '../media/path_matcher.dart';

// Keep recent completers without a live listener: hidden animated covers must
// stop decoding, while recycled cards can still reuse the same decoded image.
int _maximumRetainedCoverBytes = 50 * 1024 * 1024;
int _maximumRetainedCovers = 200;
final LinkedHashMap<ImageProvider<Object>, _RetainedCover> _retainedCovers =
    LinkedHashMap<ImageProvider<Object>, _RetainedCover>();
final _providersBySource = <(String, double), Set<ImageProvider<Object>>>{};
final Map<String, int> _coverPathRevisions = <String, int>{};
final _revisionListeners = <String, Set<VoidCallback>>{};
int _retainedCoverBytes = 0;

// Cache immutable strings only. Revisions must be read live after a repair.
final _coverPaths = <String, _CoverPath>{};

final class _CoverPath {
  _CoverPath(this.path);
  final String path;
  late final normalized = PathMatcher.normalize(path);
  late final key = PathMatcher.equivalenceKey(path);
}

_CoverPath _coverPath(String path) {
  final cached = _coverPaths[path];
  if (cached != null) return cached;
  if (_coverPaths.length >= 512) _coverPaths.remove(_coverPaths.keys.first);
  return _coverPaths[path] = _CoverPath(path);
}

String normalizedCoverPath(String path) => _coverPath(path).normalized;

int coverPathRevision(String path) =>
    path.isEmpty || _coverPathRevisions.isEmpty
    ? 0
    : (_coverPathRevisions[_coverPath(path).key] ?? 0);

void configureRetainedCoverBudget({
  required int maximumSize,
  required int maximumSizeBytes,
}) {
  _maximumRetainedCovers = maximumSize;
  _maximumRetainedCoverBytes = maximumSizeBytes;
  _trimRetainedCovers();
}

void retainCoverImage(
  ImageProvider<Object> provider,
  ImageConfiguration configuration, {
  ImageStream? stream,
  ImageInfo? info,
}) {
  if (!isCurrentCoverImage(provider)) {
    unawaited(provider.evict(configuration: configuration));
    return;
  }
  final retained = _retainedCovers.remove(provider);
  if (retained != null) {
    _retainedCovers[provider] = retained;
    if (retained.sourceKey case final source?) {
      _providersBySource[source]!
        ..remove(provider)
        ..add(provider);
    }
    return;
  }

  final cover = _RetainedCover(
    sourceKey: _fileSourceKey(provider),
    requestedWidth: provider is ResizeImage ? provider.width : null,
    requestedHeight: provider is ResizeImage ? provider.height : null,
    requestedPolicy: provider is ResizeImage ? provider.policy : null,
  );
  _retainedCovers[provider] = cover;
  if (cover.sourceKey case final source?) {
    _providersBySource.putIfAbsent(source, () => {}).add(provider);
  }
  final completer = stream?.completer;
  if (stream != null && info != null && completer != null) {
    cover.stream = stream;
    cover.handle = completer.keepAlive();
    cover.bytes = info.sizeBytes;
    cover.width = info.image.width;
    cover.height = info.image.height;
    _retainedCoverBytes += cover.bytes;
    _trimRetainedCovers();
    unawaited(
      provider
          .obtainKey(configuration)
          .then<void>(
            (key) {
              if (identical(_retainedCovers[provider], cover)) {
                cover.key = key;
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              if (identical(_retainedCovers[provider], cover)) {
                _removeRetainedCover(provider);
              }
            },
          ),
    );
    return;
  }
  _trimRetainedCovers();
  unawaited(
    provider
        .obtainKey(configuration)
        .then<void>(
          (key) {
            if (!identical(_retainedCovers[provider], cover)) return;
            cover.key = key;
            final resolved = provider.resolve(configuration);
            cover.stream = resolved;
            cover.listener = ImageStreamListener(
              (resolvedInfo, _) {
                try {
                  if (!identical(_retainedCovers[provider], cover)) return;
                  cover.handle = resolved.completer!.keepAlive();
                  cover.bytes = resolvedInfo.sizeBytes;
                  cover.width = resolvedInfo.image.width;
                  cover.height = resolvedInfo.image.height;
                  _retainedCoverBytes += cover.bytes;
                  _trimRetainedCovers();
                } finally {
                  resolvedInfo.dispose();
                  cover.stopListening();
                }
              },
              onError: (_, _) {
                if (identical(_retainedCovers[provider], cover)) {
                  _removeRetainedCover(provider);
                }
              },
            );
            resolved.addListener(cover.listener!);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (identical(_retainedCovers[provider], cover)) {
              _removeRetainedCover(provider);
            }
          },
        ),
  );
}

bool hasRetainedCoverImage(ImageProvider<Object> provider) =>
    _retainedCovers[provider]?.handle != null;

void restoreRetainedCoverImage(ImageProvider<Object> provider) {
  final cover = _retainedCovers[provider];
  final key = cover?.key;
  final completer = cover?.stream?.completer;
  if (cover?.handle == null || key == null || completer == null) return;
  // ImageCache's live index disappears when its last listener is removed. Put
  // the retained completer back under the original key before Image resolves.
  final cache = PaintingBinding.instance.imageCache;
  if (!cache.containsKey(key)) cache.putIfAbsent(key, () => completer);
}

({ImageProvider<Object> provider, bool isAdequate})? retainedCoverImageFor(
  ImageProvider<Object> requested,
) {
  if (!isCurrentCoverImage(requested)) return null;
  if (_retainedCovers[requested]?.handle != null) {
    return (provider: requested, isAdequate: true);
  }
  final sourceKey = _fileSourceKey(requested);
  if (sourceKey == null) return null;
  final candidates = _providersBySource[sourceKey];
  if (candidates == null) return null;
  ImageProvider<Object>? selected;
  _RetainedCover? selectedCover;
  var selectedIsAdequate = false;
  for (final provider in candidates) {
    final cover = _retainedCovers[provider]!;
    if (cover.handle == null || !isCurrentCoverImage(provider)) continue;
    final adequate = _isRetainedCoverAdequate(
      provider: provider,
      cover: cover,
      requested: requested,
    );
    // Prefer the smallest adequate decode; otherwise show the best preview.
    if (selectedCover == null ||
        (adequate && !selectedIsAdequate) ||
        (adequate == selectedIsAdequate &&
            (adequate
                ? cover.bytes < selectedCover.bytes
                : cover.bytes > selectedCover.bytes))) {
      selected = provider;
      selectedCover = cover;
      selectedIsAdequate = adequate;
    }
  }
  return selected == null
      ? null
      : (provider: selected, isAdequate: selectedIsAdequate);
}

class _RevisionedFileImage extends FileImage {
  const _RevisionedFileImage(super.file, {required this.revision, super.scale});

  final int revision;

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is _RevisionedFileImage &&
        other.file.path == file.path &&
        other.scale == scale &&
        other.revision == revision;
  }

  @override
  int get hashCode => Object.hash(file.path, scale, revision);
}

FileImage coverFileImage(String path, {int? revision}) {
  final file = File(normalizedCoverPath(path));
  final current = revision ?? coverPathRevision(path);
  return current == 0
      ? FileImage(file)
      : _RevisionedFileImage(file, revision: current);
}

/// Watch only the matching path, including aliases and all decode sizes.
VoidCallback? watchCoverRevision(
  ImageProvider<Object> provider,
  VoidCallback onRepair,
) {
  final source = _fileSource(provider);
  if (source == null) return null;
  final key = _coverPath(source.file.path).key;
  final listeners = _revisionListeners.putIfAbsent(key, () => {});
  listeners.add(onRepair);
  return () {
    listeners.remove(onRepair);
    if (listeners.isEmpty) _revisionListeners.remove(key);
  };
}

ImageProvider<Object> currentCoverImage(ImageProvider<Object> provider) {
  if (isCurrentCoverImage(provider)) return provider;
  final source = _fileSource(provider)!;
  final fresh = _RevisionedFileImage(
    source.file,
    scale: source.scale,
    revision: coverPathRevision(source.file.path),
  );
  if (provider is! ResizeImage) return fresh;
  return ResizeImage(
    fresh,
    width: provider.width,
    height: provider.height,
    policy: provider.policy,
    allowUpscaling: provider.allowUpscaling,
  );
}

bool isCurrentCoverImage(ImageProvider<Object> provider) {
  final source = _fileSource(provider);
  if (source == null) return true;
  final revision = source is _RevisionedFileImage ? source.revision : 0;
  return revision == coverPathRevision(source.file.path);
}

FileImage? _fileSource(ImageProvider<Object> provider) {
  if (provider is FileImage) return provider;
  if (provider is ResizeImage && provider.imageProvider is FileImage) {
    return provider.imageProvider as FileImage;
  }
  return null;
}

(String, double)? _fileSourceKey(ImageProvider<Object> provider) {
  final source = _fileSource(provider);
  return source == null
      ? null
      : (_coverPath(source.file.path).key, source.scale);
}

void releaseRetainedCoverImages() {
  for (final provider in _retainedCovers.keys.toList(growable: false)) {
    _removeRetainedCover(provider);
  }
}

void releaseRetainedCoverImage(ImageProvider<Object> provider) {
  _removeRetainedCover(provider);
}

/// Evicts every retained and ImageCache entry referencing [path] across all
/// decode sizes and bumps its revision token so mounted widgets reload in-place
/// repairs.
void releaseRetainedCoverImagesForPath(String path) {
  if (path.isEmpty) return;
  final normalizedKey = _coverPath(path).key;
  _coverPathRevisions[normalizedKey] =
      (_coverPathRevisions[normalizedKey] ?? 0) + 1;
  final matchingSources = _providersBySource.keys
      .where((key) => key.$1 == normalizedKey)
      .toList(growable: false);
  ImageCache? imageCache;
  try {
    imageCache = PaintingBinding.instance.imageCache;
  } catch (_) {
    // Pure Dart unit tests without an initialized Flutter binding have no ImageCache.
  }
  for (final source in matchingSources) {
    final providers = _providersBySource[source]?.toList(growable: false);
    if (providers == null) continue;
    for (final provider in providers) {
      final key = _retainedCovers[provider]?.key;
      _removeRetainedCover(provider);
      if (imageCache != null) {
        if (key != null) {
          imageCache.evict(key);
        } else {
          unawaited(provider.evict(cache: imageCache));
        }
      }
    }
  }
  // Evict a bare FileImage entry if it was cached without retention metadata.
  if (imageCache != null) {
    unawaited(
      FileImage(File(normalizedCoverPath(path))).evict(cache: imageCache),
    );
  }
  final listeners = _revisionListeners[normalizedKey];
  if (listeners != null) {
    for (final notify in listeners.toList(growable: false)) {
      notify();
    }
  }
}

bool _isRetainedCoverAdequate({
  required ImageProvider<Object> provider,
  required _RetainedCover cover,
  required ImageProvider<Object> requested,
}) {
  if (provider is FileImage) return true;
  if (requested is! ResizeImage) return false;
  final reqWidth = requested.width;
  final reqHeight = requested.height;
  // If the retained ResizeImage was decoded with bounds >= requested bounds
  // under a compatible policy, it is already at native max even when the
  // source image's natural pixels are smaller than requested.width/height.
  if (provider is ResizeImage) {
    final widthOk =
        reqWidth == null ||
        cover.requestedWidth == null ||
        cover.requestedWidth! >= reqWidth;
    final heightOk =
        reqHeight == null ||
        cover.requestedHeight == null ||
        cover.requestedHeight! >= reqHeight;
    final policyCompatible =
        requested.policy == ResizeImagePolicy.fit ||
        cover.requestedPolicy == requested.policy;
    if (widthOk && heightOk && policyCompatible) return true;
  }
  if (requested.policy == ResizeImagePolicy.fit &&
      reqWidth != null &&
      reqHeight != null) {
    // Under ResizeImagePolicy.fit, the image fills at least one bounding edge
    // (or is already at full native resolution when smaller than both).
    return (cover.width >= reqWidth && cover.height <= reqHeight) ||
        (cover.height >= reqHeight && cover.width <= reqWidth) ||
        (cover.width >= reqWidth && cover.height >= reqHeight);
  }
  return (reqWidth == null || cover.width >= reqWidth) &&
      (reqHeight == null || cover.height >= reqHeight);
}

void _trimRetainedCovers() {
  while (_retainedCovers.length > _maximumRetainedCovers ||
      _retainedCoverBytes > _maximumRetainedCoverBytes) {
    _removeRetainedCover(_retainedCovers.keys.first);
  }
}

void _removeRetainedCover(ImageProvider<Object> provider) {
  final cover = _retainedCovers.remove(provider);
  if (cover == null) return;
  if (cover.sourceKey case final source?) {
    final candidates = _providersBySource[source]!;
    candidates.remove(provider);
    if (candidates.isEmpty) _providersBySource.remove(source);
  }
  _retainedCoverBytes -= cover.bytes;
  cover.stopListening();
  cover.handle?.dispose();
}

final class _RetainedCover {
  _RetainedCover({
    required this.sourceKey,
    this.requestedWidth,
    this.requestedHeight,
    this.requestedPolicy,
  });

  // Normalize once on retention, rather than for every candidate during scroll.
  final (String, double)? sourceKey;
  final int? requestedWidth;
  final int? requestedHeight;
  final ResizeImagePolicy? requestedPolicy;
  Object? key;
  ImageStream? stream;
  ImageStreamListener? listener;
  ImageStreamCompleterHandle? handle;
  int bytes = 0;
  int width = 0;
  int height = 0;

  void stopListening() {
    final current = listener;
    if (current == null) return;
    listener = null;
    stream!.removeListener(current);
  }
}
