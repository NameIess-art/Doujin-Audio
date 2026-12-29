import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_settings_group_card.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/shimmer_loading.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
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
  StorageUsageSnapshot? _lastAvailableSnapshot;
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
        if (snapshot.hasData && snapshot.data!.isAvailable) {
          _lastAvailableSnapshot = snapshot.data!;
        }
        final resolved = (snapshot.hasData && snapshot.data!.isAvailable)
            ? snapshot.data!
            : (snapshot.connectionState == ConnectionState.waiting
                  ? _lastAvailableSnapshot
                  : null);
        final Widget card;
        final String phase;
        if (resolved != null) {
          card = _StorageUsageCard(
            snapshot: resolved,
            onRefresh: _reloadStorageUsage,
            refreshing: snapshot.connectionState == ConnectionState.waiting,
          );
          phase = 'loaded';
        } else if (_storageUsageFuture == null ||
            snapshot.connectionState == ConnectionState.waiting) {
          card = const _StorageUsageCard(
            snapshot: null,
            onRefresh: null,
            refreshing: true,
          );
          phase = 'loading';
        } else {
          card = _StorageUsageUnavailableCard(
            onRetry: _reloadStorageUsage,
            noLocalDrives: snapshot.data?.noLocalDrives ?? false,
            cacheBytes: snapshot.data?.totalCacheBytes,
          );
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
  const _StorageUsageUnavailableCard({
    required this.onRetry,
    required this.noLocalDrives,
    required this.cacheBytes,
  });

  final bool noLocalDrives;
  final int? cacheBytes;

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    return AppSettingsCard(
      key: const ValueKey('data-support-storage-unavailable'),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: SizedBox(
          width: 40,
          child: Icon(
            Icons.sd_storage_rounded,
            color: cs.primary,
            size: AppDesignTokens.opticalIconSize(Icons.sd_storage_rounded, 30),
          ),
        ),
        title: Text(i18n.tr('storage_usage_title')),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              i18n.tr(
                noLocalDrives
                    ? 'storage_usage_no_drives'
                    : 'storage_usage_unavailable',
              ),
            ),
            if (noLocalDrives && cacheBytes != null)
              Text(i18n.tr('storage_usage_cache_total', {
                'size': AppCacheService.formatBytes(cacheBytes!),
              })),
          ],
        ),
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
  const _StorageUsageCard({
    required this.snapshot,
    required this.onRefresh,
    required this.refreshing,
  });

  final StorageUsageSnapshot? snapshot;
  final VoidCallback? onRefresh;
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final current = snapshot;
    final isLoaded = current != null;
    const titleWeight = FontWeight.w700;

    final isDark = theme.brightness == Brightness.dark;
    final primaryHsl = HSLColor.fromColor(cs.primary);
    final warningHsl = HSLColor.fromColor(tokens.warning);
    final isAchromaticTheme = primaryHsl.saturation < 0.14;
    final warningClashesWithPrimary =
        !isAchromaticTheme && _hueDistance(primaryHsl.hue, warningHsl.hue) < 38;
    final cacheColor = warningClashesWithPrimary
        ? tokens.textFileColor
        : tokens.warning;
    final otherCandidate = isAchromaticTheme
        ? tokens.textFileColor
        : cs.tertiary;
    final cacheHue = HSLColor.fromColor(cacheColor).hue;
    final otherColor =
        [
          otherCandidate,
          tokens.success,
          tokens.textFileColor,
          cs.error,
          warningHsl.withHue((cacheHue + 120) % 360).toColor(),
          warningHsl.withHue((cacheHue + 240) % 360).toColor(),
        ].firstWhere((color) {
          final hue = HSLColor.fromColor(color).hue;
          return _hueDistance(hue, cacheHue) >= 28 &&
              (isAchromaticTheme || _hueDistance(hue, primaryHsl.hue) >= 28);
        });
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
      label: i18n.tr(
        current != null && current.cacheOutsideLibraryBytes > 0
            ? 'storage_usage_library_drive_cache'
            : 'storage_usage_app_cache',
      ),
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

    return AppSettingsCard(
      child: Padding(
        key: ValueKey(
          isLoaded
              ? 'data-support-storage-card'
              : 'data-support-storage-loading',
        ),
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 40,
                  child: Icon(
                    Icons.sd_storage_rounded,
                    color: cs.primary,
                    size: AppDesignTokens.opticalIconSize(
                      Icons.sd_storage_rounded,
                      30,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i18n.tr('storage_usage_title'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: titleWeight,
                        ),
                      ),
                      Text(
                        current != null && current.drives.isNotEmpty
                            ? i18n.tr('storage_usage_drives', {
                                'drives': current.drives.join(' / '),
                              })
                            : i18n.tr(
                                theme.platform == TargetPlatform.windows
                                    ? 'storage_usage_total_windows'
                                    : 'storage_usage_total',
                              ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!isLoaded)
                  const ShimmerLoader(
                    child: ShimmerContainer(width: 72, height: 20),
                  )
                else ...[
                  Text(
                    AppCacheService.formatBytes(current.totalBytes),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: titleWeight,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    key: const ValueKey('data-support-storage-refresh'),
                    style: appCompactIconButtonStyle(
                      size: 32,
                      iconSize: 18,
                      foregroundColor: cs.onSurfaceVariant,
                    ),
                    tooltip: i18n.tr('refresh'),
                    onPressed: refreshing ? null : onRefresh,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ],
            ),
            const SizedBox(height: AppControlMetrics.sectionGap),
            if (!isLoaded)
              const ShimmerLoader(child: ShimmerContainer(height: 12))
            else
              Semantics(
                label:
                    '${i18n.tr('storage_usage_title')}: '
                    '${segments.map((s) => '${s.label} ${AppCacheService.formatBytes(s.bytes)}').join(', ')}',
                readOnly: true,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(
                    AppDesignTokens.of(context).radiusCapsule,
                  ),
                  child: SizedBox(
                    key: const ValueKey('data-support-storage-bar'),
                    height: 12,
                    child: ColoredBox(
                      color: cs.surfaceContainerHighest,
                      child: SizedBox.expand(
                        child: current.totalBytes > 0
                            ? Row(
                                spacing: AppSpacing.micro,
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
                                        child: Tooltip(
                                          message:
                                              '${segment.label} · '
                                              '${AppCacheService.formatBytes(segment.bytes)} · '
                                              '${((segment.bytes / current.totalBytes) * 100).round()}%',
                                          child: ColoredBox(
                                            color: segment.color,
                                          ),
                                        ),
                                      ),
                                ],
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: AppControlMetrics.sectionGap),
            LayoutBuilder(
              builder: (context, constraints) {
                Widget buildLegendRow(
                  ({int bytes, Color color, String label, String key}) segment,
                ) => _StorageUsageLegendRow(
                  color: segment.color,
                  outlined: segment.key == 'available',
                  label: segment.label,
                  value: isLoaded
                      ? AppCacheService.formatBytes(segment.bytes)
                      : null,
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
                      const SizedBox(height: AppSpacing.tight),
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
                  spacing: AppSpacing.tight,
                  children: [
                    for (final segment in segments) buildLegendRow(segment),
                  ],
                );
              },
            ),
            if (current != null && current.cacheOutsideLibraryBytes > 0) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                i18n.tr('storage_usage_cache_total', {
                  'size': AppCacheService.formatBytes(current.totalCacheBytes),
                }),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  int _storageSegmentFlex(int bytes, int totalBytes) {
    return ((bytes / totalBytes) * 10000).round().clamp(200, 10000);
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
    this.outlined = false,
  });

  final Color color;
  final String label;
  final String? value;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textStyle = theme.textTheme.bodySmall;
    return Row(
      children: [
        SizedBox.square(
          dimension: 10,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              border: outlined
                  ? Border.all(color: theme.colorScheme.outlineVariant)
                  : null,
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusSmall / 2,
              ),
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
        if (value == null)
          const ShimmerLoader(child: ShimmerContainer(width: 56, height: 14))
        else
          Text(
            value!,
            style: textStyle?.copyWith(
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}
