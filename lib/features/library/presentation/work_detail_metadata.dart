import 'package:flutter/material.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/horizontal_edge_fade_scroll.dart';
import '../../../core/widgets/page_translation_scope.dart';

const EdgeInsets _workMetadataChipPadding = EdgeInsets.symmetric(
  horizontal: 9,
  vertical: 4,
);

class WorkDetailMetadata extends StatelessWidget {
  const WorkDetailMetadata({
    super.key,
    required this.voiceActors,
    required this.tags,
    required this.onCopy,
  });
  final List<String> voiceActors;
  final List<String> tags;
  final ValueChanged<String> onCopy;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rowIconColor = cs.onSurfaceVariant.withValues(alpha: 0.8);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Voice Actors row
        if (voiceActors.isNotEmpty) ...[
          Row(
            children: [
              Icon(
                Icons.record_voice_over_rounded,
                size: 16,
                color: rowIconColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildVoiceActorScroller(context, cs, voiceActors),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],

        // Tags row
        if (tags.isNotEmpty) ...[
          Row(
            children: [
              Icon(Icons.local_offer_rounded, size: 16, color: rowIconColor),
              const SizedBox(width: 8),
              Expanded(child: _buildTagScroller(context, cs, tags)),
            ],
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildVoiceActorCapsule(
    BuildContext context,
    ColorScheme cs,
    String voiceActor,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = AppDesignTokens.of(context);
    final chipRadius = BorderRadius.circular(tokens.radiusSmall);
    return Semantics(
      button: true,
      label: voiceActor,
      child: Material(
        color: Colors.transparent,
        child: ElementActionMenu(
          value: voiceActor,
          onCopy: () => onCopy(voiceActor),
          shape: RoundedRectangleBorder(borderRadius: chipRadius),
          child: AppEntryInkWell(
            key: ValueKey<String>('work_detail_voice_actor_$voiceActor'),
            onTap: () => onCopy(voiceActor),
            borderRadius: chipRadius,
            child: Ink(
              padding: _workMetadataChipPadding,
              decoration: BoxDecoration(
                color: cs.secondaryContainer.withValues(
                  alpha: isDark ? 0.36 : 0.68,
                ),
                borderRadius: chipRadius,
                border: tokens.highContrast
                    ? Border.all(
                        color: cs.secondary.withValues(
                          alpha: tokens.standardBorderAlpha,
                        ),
                        width: 0.8,
                      )
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.person_rounded,
                    size: AppDesignTokens.opticalIconSize(
                      Icons.person_rounded,
                      13,
                    ),
                    color: cs.secondary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    voiceActor,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: cs.onSecondaryContainer,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTagCapsule(BuildContext context, ColorScheme cs, String tag) {
    final displayLabel = tag.startsWith('#') ? tag : '#$tag';
    final value = displayLabel.substring(1);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tokens = AppDesignTokens.of(context);
    final chipRadius = BorderRadius.circular(tokens.radiusSmall);

    return Semantics(
      button: true,
      label: displayLabel,
      child: Material(
        color: Colors.transparent,
        child: ElementActionMenu(
          value: value,
          onCopy: () => onCopy(value),
          shape: RoundedRectangleBorder(borderRadius: chipRadius),
          child: AppEntryInkWell(
            key: ValueKey<String>('work_detail_tag_$displayLabel'),
            onTap: () => onCopy(value),
            borderRadius: chipRadius,
            child: Ink(
              padding: _workMetadataChipPadding,
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainerHighest.withValues(alpha: 0.42)
                    : cs.surfaceContainerHigh.withValues(alpha: 0.58),
                borderRadius: chipRadius,
                border: tokens.highContrast
                    ? Border.all(
                        color: cs.outlineVariant.withValues(
                          alpha: tokens.standardBorderAlpha,
                        ),
                        width: 0.8,
                      )
                    : null,
              ),
              child: Center(
                widthFactor: 1,
                child: WorkPageTranslationText(
                  value,
                  prefix: '#',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTagScroller(
    BuildContext context,
    ColorScheme cs,
    List<String> tags,
  ) {
    return _buildMetadataScroller(
      context,
      keyPrefix: 'tag',
      items: tags,
      gap: 6,
      itemBuilder: (tag) => _buildTagCapsule(context, cs, tag),
    );
  }

  Widget _buildVoiceActorScroller(
    BuildContext context,
    ColorScheme cs,
    List<String> voiceActors,
  ) {
    return _buildMetadataScroller(
      context,
      keyPrefix: 'voice_actor',
      items: voiceActors,
      gap: 8,
      itemBuilder: (voiceActor) =>
          _buildVoiceActorCapsule(context, cs, voiceActor),
    );
  }

  Widget _buildMetadataScroller(
    BuildContext context, {
    required String keyPrefix,
    required List<String> items,
    required double gap,
    required Widget Function(String) itemBuilder,
  }) {
    final lineHeight = Theme.of(context).textTheme.bodyMedium?.height ?? 1.5;
    final height =
        MediaQuery.textScalerOf(context).scale(12) * lineHeight +
        _workMetadataChipPadding.vertical +
        2;
    return HorizontalEdgeFadeScroll(
      key: ValueKey<String>('work_detail_${keyPrefix}_edge_fade'),
      builder: (scrollController) => SizedBox(
        height: height,
        child: ListView.builder(
          key: ValueKey<String>('work_detail_${keyPrefix}_scroller'),
          controller: scrollController,
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.zero,
          itemCount: items.length,
          itemBuilder: (context, index) => Padding(
            padding: EdgeInsets.only(
              right: index == items.length - 1 ? 0 : gap,
            ),
            child: itemBuilder(items[index]),
          ),
        ),
      ),
    );
  }
}
