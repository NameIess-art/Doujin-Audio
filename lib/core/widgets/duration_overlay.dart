import 'package:flutter/material.dart';

import '../media/time_text_formatters.dart';
import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import 'library_like_cards.dart' show WorkCardThemeScope;

class DurationOverlay extends StatelessWidget {
  const DurationOverlay({super.key, required this.duration});

  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (duration <= Duration.zero) return const SizedBox.shrink();
    return CoverOverlayLabel(label: formatDurationCompact(duration));
  }
}

class CoverOverlayLabel extends StatelessWidget {
  const CoverOverlayLabel({super.key, required this.label, this.dotColor});

  final String label;
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final highContrast =
        WorkCardThemeScope.maybeOf(context)?.highContrast ??
        tokens.highContrast;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: highContrast ? 0.9 : 0.68),
        borderRadius: BorderRadius.circular(tokens.radiusMicro),
        border: Border.all(
          color: Colors.white.withValues(alpha: highContrast ? 0.45 : 0.14),
          width: 0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xxs,
          vertical: AppSpacing.micro,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dotColor != null) ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dotColor,
                ),
                child: const SizedBox.square(dimension: 5),
              ),
              const SizedBox(width: AppSpacing.xxs),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
