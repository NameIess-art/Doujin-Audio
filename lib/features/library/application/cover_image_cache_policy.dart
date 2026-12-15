import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../../core/ui/cover_image_retention.dart';
import '../../../core/media/cover_image_resolution.dart';

export '../../../core/media/cover_image_format.dart';

class CoverImageCacheBudget {
  const CoverImageCacheBudget({
    required this.maximumSize,
    required this.maximumSizeBytes,
  });

  final int maximumSize;
  final int maximumSizeBytes;
}

CoverImageCacheBudget coverImageCacheBudgetForResolution(
  CoverImageResolution resolution,
) {
  switch (resolution) {
    case CoverImageResolution.memorySaver:
      return const CoverImageCacheBudget(
        maximumSize: 120,
        maximumSizeBytes: 32 * 1024 * 1024,
      );
    case CoverImageResolution.balanced:
      return const CoverImageCacheBudget(
        maximumSize: 200,
        maximumSizeBytes: 50 * 1024 * 1024,
      );
    case CoverImageResolution.high:
      return const CoverImageCacheBudget(
        maximumSize: 180,
        maximumSizeBytes: 96 * 1024 * 1024,
      );
    case CoverImageResolution.ultraHigh:
      return const CoverImageCacheBudget(
        maximumSize: 120,
        maximumSizeBytes: 96 * 1024 * 1024,
      );
    case CoverImageResolution.original:
      return const CoverImageCacheBudget(
        maximumSize: 80,
        maximumSizeBytes: 96 * 1024 * 1024,
      );
  }
}

void applyCoverImageCachePolicy(
  CoverImageResolution resolution, {
  ImageCache? imageCache,
  bool clear = false,
}) {
  final cache = imageCache ?? PaintingBinding.instance.imageCache;
  final budget = coverImageCacheBudgetForResolution(resolution);
  final useDesktopBudget =
      defaultTargetPlatform == TargetPlatform.windows &&
      resolution != CoverImageResolution.memorySaver;
  cache.maximumSizeBytes = useDesktopBudget
      ? 256 * 1024 * 1024
      : budget.maximumSizeBytes;
  cache.maximumSize = useDesktopBudget ? 1200 : budget.maximumSize;
  // Partition retained completers below ImageCache's byte cap so combined live
  // GPU textures do not double the configured memory budget.
  configureRetainedCoverBudget(
    maximumSize: (cache.maximumSize * 3) ~/ 4,
    maximumSizeBytes: (cache.maximumSizeBytes * 65) ~/ 100,
  );
  if (clear) {
    releaseRetainedCoverImages();
    cache.clear();
  }
}

void trimCoverImageCacheOnMemoryPressure({ImageCache? imageCache}) {
  final cache = imageCache ?? PaintingBinding.instance.imageCache;
  releaseRetainedCoverImages();
  cache.clear();
  // Mounted covers still own their decoded frames; keep them discoverable so
  // another card can share the same image after memory pressure.
}
