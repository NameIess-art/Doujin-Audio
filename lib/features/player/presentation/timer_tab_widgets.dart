part of 'timer_tab.dart';

class _ModeSelector extends ConsumerWidget {
  const _ModeSelector({
    required this.value,
    required this.onChanged,
    this.showSubtitle = true,
    this.compact = false,
  });

  final TimerMode value;
  final ValueChanged<TimerMode> onChanged;
  final bool showSubtitle;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;

    Widget modeCard(
      TimerMode mode,
      String title,
      String subtitle,
      IconData icon,
    ) {
      final selected = value == mode;
      final tokens = AppDesignTokens.of(context);
      final restColor = selected
          ? Color.alphaBlend(
              cs.primaryContainer.withValues(alpha: 0.6),
              compact ? appFloatingSurfaceColor(cs) : cs.surfaceContainerLow,
            )
          : cs.surfaceContainer;
      final radius = BorderRadius.circular(tokens.radiusCard);
      final titleColor = selected
          ? appReadableOnColor(restColor)
          : cs.onSurface;
      final iconBoxColor = selected
          ? cs.primary
          : cs.primary.withValues(alpha: 0.12);

      return Padding(
        padding: EdgeInsets.only(bottom: compact ? 6 : 8),
        child: Material(
          color: restColor,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: selected
                ? BorderSide(color: cs.primary, width: 1.5)
                : BorderSide(color: appOverlayBorderColor(cs, tokens)),
          ),
          clipBehavior: Clip.antiAlias,
          child: AppEntryInkWell(
            borderRadius: radius,
            onTap: () => onChanged(mode),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12 : 14,
                vertical: compact ? 10 : 12,
              ),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: iconBoxColor,
                      borderRadius: BorderRadius.circular(tokens.radiusSmall),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: selected ? cs.onPrimary : cs.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: compact ? 13 : 14,
                            fontWeight: FontWeight.w700,
                            color: titleColor,
                          ),
                        ),
                        if (showSubtitle)
                          Text(
                            subtitle,
                            style: TextStyle(
                              fontSize: 12,
                              color: selected
                                  ? titleColor
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_circle_rounded,
                      color: cs.primary,
                      size: 20,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        modeCard(
          TimerMode.manual,
          i18n.tr('manual_start'),
          i18n.tr('manual_start_subtitle'),
          Icons.play_circle_outline_rounded,
        ),
        modeCard(
          TimerMode.trigger,
          i18n.tr('auto_start_after_play'),
          i18n.tr('trigger_start_subtitle'),
          Icons.sensors_rounded,
        ),
      ],
    );
  }
}

class _TimerPanelCard extends StatelessWidget {
  const _TimerPanelCard({
    required this.child,
    this.border,
    this.elevated = false,
  });

  final Widget child;
  final Border? border;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusOverlay);
    final effectiveBorder =
        border ??
        (tokens.pureBlack || tokens.highContrast
            ? Border.all(
                color: appOverlayBorderColor(cs, tokens, elevated: elevated),
              )
            : null);

    if (elevated) {
      return AppModalSurface(border: effectiveBorder, child: child);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        color: cs.surfaceContainerLow,
        border: effectiveBorder,
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

class _TimerSummaryChip extends StatelessWidget {
  const _TimerSummaryChip({
    required this.icon,
    required this.text,
    this.foregroundColor,
    this.backgroundColor,
    this.compact = false,
    this.allowWrap = false,
  });

  final IconData icon;
  final String text;
  final Color? foregroundColor;
  final Color? backgroundColor;
  final bool compact;
  final bool allowWrap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = foregroundColor ?? cs.onSurfaceVariant;
    final bg = backgroundColor ?? cs.surfaceContainerHighest;
    final textStyle =
        (compact
                ? Theme.of(context).textTheme.labelSmall
                : Theme.of(context).textTheme.labelMedium)
            ?.copyWith(
              color: fg,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            );

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 9 : 10,
        vertical: compact ? 5 : 6,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: allowWrap
            ? BorderRadius.circular(18)
            : AppRadius.borderCapsule,
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 13 : 14, color: fg),
          SizedBox(width: compact ? 5 : 6),
          if (allowWrap)
            Flexible(
              child: Text(text, softWrap: true, style: textStyle),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 180 : 220),
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
        ],
      ),
    );
  }
}

class _TimerFieldLabel extends StatelessWidget {
  const _TimerFieldLabel({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 12, color: cs.onSurfaceVariant),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}
