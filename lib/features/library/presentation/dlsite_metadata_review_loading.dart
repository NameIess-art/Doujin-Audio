import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/operation_feedback.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/shimmer_loading.dart';

class MetadataReviewSkeleton extends StatelessWidget {
  const MetadataReviewSkeleton({
    super.key,
    required this.showCover,
    required this.coverBounds,
  });

  final bool showCover;
  final BoxConstraints coverBounds;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final fieldCount = (MediaQuery.sizeOf(context).height / 68).ceil();
    return ShimmerLoader(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showCover) ...[
            Center(
              child: ConstrainedBox(
                constraints: coverBounds,
                child: const AspectRatio(
                  key: ValueKey<String>('dlsite_review_skeleton_cover'),
                  aspectRatio: kStandardCoverAspectRatio,
                  child: ShimmerContainer(borderRadius: 16),
                ),
              ),
            ),
            const ListTile(
              contentPadding: AppControlMetrics.modalTilePadding,
              title: Align(
                alignment: Alignment.centerLeft,
                child: ShimmerContainer(
                  key: ValueKey<String>(
                    'dlsite_review_skeleton_save_cover_label',
                  ),
                  width: 150,
                  height: 14,
                ),
              ),
              trailing: SizedBox(
                width: 60,
                height: 40,
                child: Center(
                  child: ShimmerContainer(
                    key: ValueKey<String>('dlsite_review_skeleton_save_cover'),
                    width: 52,
                    height: 32,
                    borderRadius: 16,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          for (var index = 0; index < fieldCount; index++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                key: ValueKey<String>('dlsite_review_skeleton_field_$index'),
                height: index == 1 ? 44 : 56,
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(tokens.radiusControl),
                  border: Border.all(color: appOverlayBorderColor(cs, tokens)),
                ),
                child: ShimmerContainer(
                  width: index.isEven ? 140 : 180,
                  height: 14,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class DlsiteReviewErrorView extends StatelessWidget {
  const DlsiteReviewErrorView({super.key, required this.onRetry, this.onSkip});

  final VoidCallback onRetry;
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppEmptyState(
              icon: Icons.cloud_off_rounded,
              title: i18n.tr('dlsite_fetch_failed'),
              actionLabel: i18n.tr('retry'),
              actionIcon: Icons.refresh_rounded,
              onAction: onRetry,
            ),
            if (onSkip != null)
              TextButton(
                style: appTextButtonStyle(),
                onPressed: onSkip,
                child: Text(i18n.tr('skip')),
              ),
          ],
        ),
      ),
    );
  }
}
