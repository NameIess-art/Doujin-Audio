import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/ui/ui_operation_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/cache/app_cache_service.dart';
import '../application/storage_usage_service.dart';

class StorageUsageCard extends ConsumerStatefulWidget {
  const StorageUsageCard({super.key});

  @override
  ConsumerState<StorageUsageCard> createState() => _StorageUsageCardState();
}

class _StorageUsageCardState extends ConsumerState<StorageUsageCard> {
  Future<StorageUsageSnapshot>? _storageUsageFuture;
  bool _refreshNeeded = true;
  late final _loadKey = 'storage_usage_load_${identityHashCode(this)}';
  late final _resultKey = 'storage_usage_result_${identityHashCode(this)}';

  ModalRoute<dynamic>? _route;

  void _loadStorageUsage() {
    final published = Completer<StorageUsageSnapshot>();
    _storageUsageFuture = published.future;
    void publish(VoidCallback complete) {
      if (!mounted || !identical(_storageUsageFuture, published.future)) return;
      UiInteractionCoordinator.instance.scheduleCommit(
        key: _resultKey,
        commit: () {
          if (mounted && identical(_storageUsageFuture, published.future)) {
            complete();
          }
        },
      );
    }

    unawaited(
      ref
          .read(dataSupportStorageUsageServiceProvider)
          .load()
          .then(
            (snapshot) => publish(() => published.complete(snapshot)),
            onError: (Object error, StackTrace stackTrace) =>
                publish(() => published.completeError(error, stackTrace)),
          ),
    );
  }

  void _reloadStorageUsage() {
    if (!mounted) return;
    _refreshNeeded = true;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _loadKey,
      commit: () {
        if (!mounted || !(_route?.isCurrent ?? true)) return;
        _refreshNeeded = false;
        setState(_loadStorageUsage);
      },
    );
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelCommit(_loadKey);
    UiInteractionCoordinator.instance.cancelCommit(_resultKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    ref.listen(uiOperationForScopeProvider(UiOperationScope.settingsCache), (
      previous,
      next,
    ) {
      final operationJustCompleted =
          next.hasResult &&
          (previous?.operationId != next.operationId ||
              previous?.hasResult != true);
      if (operationJustCompleted) {
        _reloadStorageUsage();
      }
    });
    final content = FutureBuilder<StorageUsageSnapshot>(
      key: const ValueKey('data-support-storage-usage'),
      future: _storageUsageFuture,
      builder: (context, snapshot) {
        final Widget card;
        final String phase;
        if (snapshot.hasData && snapshot.data!.isAvailable) {
          card = _StorageUsageCard(snapshot: snapshot.data!);
          phase = 'loaded';
        } else if (_storageUsageFuture == null ||
            snapshot.connectionState == ConnectionState.waiting) {
          card = const _StorageUsageCard(snapshot: null);
          phase = 'loading';
        } else {
          card = _StorageUsageUnavailableCard(onRetry: _reloadStorageUsage);
          phase = 'unavailable';
        }
        return AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kAppFadeDuration,
          switchInCurve: kAppFadeCurve,
          switchOutCurve: kAppFadeCurve,
          child: KeyedSubtree(key: ValueKey(phase), child: card),
        );
      },
    );
    return Builder(
      builder: (context) {
        _route = ModalRoute.of(context);
        if (_refreshNeeded && (_route?.isCurrent ?? true)) {
          _reloadStorageUsage();
        }
        return content;
      },
    );
  }
}

class _StorageUsageUnavailableCard extends StatelessWidget {
  const _StorageUsageUnavailableCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final needsBorder =
        tokens.highContrast ||
        tokens.pureBlack ||
        MediaQuery.highContrastOf(context);
    return Card(
      key: const ValueKey('data-support-storage-unavailable'),
      shape: needsBorder
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.radiusCard),
              side: BorderSide(
                color: cs.outlineVariant.withValues(
                  alpha: tokens.standardBorderAlpha,
                ),
              ),
            )
          : null,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Icon(Icons.sd_storage_outlined, color: cs.onSurface),
        title: Text(i18n.tr('storage_usage_title')),
        subtitle: Text(i18n.tr('storage_usage_unavailable')),
        trailing: IconButton(
          onPressed: onRetry,
          tooltip: i18n.tr('storage_usage_retry'),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ),
    );
  }
}

class _StorageUsageCard extends StatelessWidget {
  const _StorageUsageCard({required this.snapshot});

  final StorageUsageSnapshot? snapshot;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final current = snapshot;
    final isLoaded = current != null;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryHsl = HSLColor.fromColor(cs.primary);
    final warningHsl = HSLColor.fromColor(tokens.warning);
    final isAchromaticTheme = primaryHsl.saturation < 0.14;
    final warningClashesWithPrimary =
        !isAchromaticTheme &&
        _hueDistance(primaryHsl.hue, warningHsl.hue) < 38;
    final cacheColor = warningClashesWithPrimary
        ? tokens.textFileColor
        : tokens.warning;
    final otherCandidate = isAchromaticTheme
        ? tokens.textFileColor
        : cs.tertiary;
    final otherColor =
        _hueDistance(
              HSLColor.fromColor(otherCandidate).hue,
              HSLColor.fromColor(cacheColor).hue,
            ) <
            28
        ? tokens.success
        : otherCandidate;
    final availableColor = Color.alphaBlend(
      cs.outlineVariant.withValues(alpha: isDark ? 0.55 : 0.72),
      cs.surfaceContainerLow,
    );

    final audioLibrarySegment = (
      bytes: current?.audioLibraryBytes ?? 0,
      color: cs.primary,
      label: i18n.tr('storage_usage_audio_library'),
      key: 'audio-library',
    );
    final applicationCacheSegment = (
      bytes: current?.applicationCacheBytes ?? 0,
      color: cacheColor,
      label: i18n.tr('storage_usage_app_cache'),
      key: 'app-cache',
    );
    final otherUsedSegment = (
      bytes: current?.otherUsedBytes ?? 0,
      color: otherColor,
      label: i18n.tr('storage_usage_other'),
      key: 'other',
    );
    final availableSegment = (
      bytes: current?.availableBytes ?? 0,
      color: availableColor,
      label: i18n.tr('storage_usage_available'),
      key: 'available',
    );
    final segments = [
      audioLibrarySegment,
      applicationCacheSegment,
      otherUsedSegment,
      availableSegment,
    ];

    final needsBorder =
        tokens.highContrast ||
        tokens.pureBlack ||
        MediaQuery.highContrastOf(context);
    return Card(
      shape: needsBorder
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.radiusCard),
              side: BorderSide(
                color: cs.outlineVariant.withValues(
                  alpha: tokens.standardBorderAlpha,
                ),
              ),
            )
          : null,
      child: Padding(
        key: ValueKey(
          isLoaded
              ? 'data-support-storage-card'
              : 'data-support-storage-loading',
        ),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.sd_storage_rounded, color: cs.onSurface),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('storage_usage_title'),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        i18n.tr('storage_usage_total'),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  isLoaded
                      ? AppCacheService.formatBytes(current.totalBytes)
                      : '--',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                key: const ValueKey('data-support-storage-bar'),
                height: 12,
                child: ColoredBox(
                  color: cs.surfaceContainerHighest,
                  child: SizedBox.expand(
                    child: isLoaded && current.totalBytes > 0
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final segment in segments)
                                if (segment.bytes > 0)
                                  Expanded(
                                    key: ValueKey(
                                      'data-support-storage-segment-${segment.key}',
                                    ),
                                    flex: _storageSegmentFlex(
                                      segment.bytes,
                                      current.totalBytes,
                                    ),
                                    child: ColoredBox(color: segment.color),
                                  ),
                            ],
                          )
                        : null,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                Widget buildLegendRow(
                  ({int bytes, Color color, String label, String key}) segment,
                ) => _StorageUsageLegendRow(
                  color: segment.color,
                  label: segment.label,
                  value: isLoaded
                      ? AppCacheService.formatBytes(segment.bytes)
                      : '--',
                );
                if (constraints.maxWidth >= 480) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(child: buildLegendRow(segments[0])),
                          const SizedBox(width: 20),
                          Expanded(child: buildLegendRow(segments[1])),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(child: buildLegendRow(segments[2])),
                          const SizedBox(width: 20),
                          Expanded(child: buildLegendRow(segments[3])),
                        ],
                      ),
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final segment in segments)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: buildLegendRow(segment),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  int _storageSegmentFlex(int bytes, int totalBytes) {
    return ((bytes / totalBytes) * 10000).round().clamp(1, 10000);
  }

  static double _hueDistance(double first, double second) {
    final diff = (first - second).abs();
    return diff > 180 ? 360 - diff : diff;
  }
}

class _StorageUsageLegendRow extends StatelessWidget {
  const _StorageUsageLegendRow({
    required this.color,
    required this.label,
    required this.value,
  });

  final Color color;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.bodySmall;
    return Row(
      children: [
        SizedBox.square(
          dimension: 10,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle,
          ),
        ),
        const SizedBox(width: 8),
        Text(value, style: textStyle?.copyWith(fontWeight: FontWeight.w600)),
      ],
    );
  }
}
