import 'package:flutter/material.dart';

import '../../../../core/media/time_text_formatters.dart';
import '../../../../core/ui/app_design_tokens.dart';
import '../../../../core/ui/app_styles.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/target_countdown_builder.dart';
import '../../../../core/widgets/top_page_header.dart';
import 'playlist_shared_helpers.dart';

class TimerCountdownCapsule extends StatelessWidget {
  const TimerCountdownCapsule({
    super.key,
    required this.remaining,
    required this.active,
    required this.autoResumeAt,
    required this.onTap,
    this.showBackground = true,
  });

  final Duration remaining;
  final bool active;
  final DateTime? autoResumeAt;
  final VoidCallback? onTap;
  final bool showBackground;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isClassic = AppDesignTokens.of(context).isClassicBarStyle;
    final radius = isClassic ? AppRadius.borderSmall : AppRadius.borderCapsule;

    // When auto-resume is pending, show the auto-resume countdown instead.
    final showAutoResume = autoResumeAt != null;

    return TargetCountdownBuilder(
      target: autoResumeAt,
      builder: (context, autoResumeRemaining) {
        final displayDuration = showAutoResume
            ? autoResumeRemaining
            : remaining;
        final hasRemaining = displayDuration > Duration.zero;

        final content = Material(
          color: showBackground
              ? cs.primary.withValues(alpha: isClassic ? 0.12 : 0.14)
              : Colors.transparent,
          borderRadius: radius,
          child: AppEntryInkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isClassic ? 8 : 8,
                vertical: isClassic ? 4 : 4,
              ),
              child: Center(
                widthFactor: 1,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        showAutoResume
                            ? Icons.alarm_rounded
                            : active
                            ? Icons.timer_rounded
                            : hasRemaining
                            ? Icons.timer_rounded
                            : Icons.alarm_off_rounded,
                        size: 14,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        hasRemaining
                            ? formatDurationCompact(displayDuration)
                            : '00:00',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: cs.primary,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        if (isClassic) {
          return SizedBox(height: 30, child: content);
        }
        return showBackground
            ? HeaderFloatingSurface(
                padding: const EdgeInsets.all(3),
                child: SizedBox(height: 38, child: content),
              )
            : SizedBox(height: 38, child: content);
      },
    );
  }
}

class TimecodeLabel extends StatelessWidget {
  const TimecodeLabel({
    super.key,
    required this.text,
    this.alignEnd = false,
    this.compact = false,
    this.reserveText,
    this.fontSize,
  });

  final String text;
  final bool compact;
  final bool alignEnd;
  final String? reserveText;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;

    final label = Text(
      text,
      textAlign: alignEnd ? TextAlign.end : TextAlign.start,
      style: theme.textTheme.labelMedium?.copyWith(
        color: sessionDetailForeground(
          cs,
          SessionDetailForegroundLevel.muted,
          darkFallback: compact
              ? cs.onSurfaceVariant.withValues(alpha: 0.86)
              : cs.onSurface.withValues(alpha: 0.8),
        ),
        fontWeight: compact
            ? FontWeight.w500
            : isWindows
            ? FontWeight.w600
            : FontWeight.w800,
        letterSpacing: 0.5,
        fontSize: fontSize ?? (compact ? 11 : 13),
        height: 1.1,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final reserved = reserveText;
    if (reserved == null) return label;
    return Stack(
      children: [
        // Keep a stable layout while the visible time changes its hour fields.
        // The zero-opacity template neither paints nor contributes semantics.
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(reserved, style: label.style, maxLines: 1),
          ),
        ),
        Positioned.fill(child: label),
      ],
    );
  }
}
