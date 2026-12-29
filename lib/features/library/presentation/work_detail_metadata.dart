import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/horizontal_edge_fade_scroll.dart';
import '../../../core/widgets/page_translation_scope.dart';

const EdgeInsets _workMetadataChipPadding = EdgeInsets.symmetric(
  horizontal: AppSpacing.xs,
  vertical: AppSpacing.xxs,
);

class WorkDetailMetadata extends StatelessWidget {
  const WorkDetailMetadata({
    super.key,
    required this.voiceActors,
    required this.tags,
    required this.onCopy,
    this.wrapLayout = false,
  });
  final List<String> voiceActors;
  final List<String> tags;
  final ValueChanged<String> onCopy;
  final bool wrapLayout;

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
            crossAxisAlignment: wrapLayout
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Padding(
                padding: EdgeInsets.only(top: wrapLayout ? 4 : 0),
                child: Icon(
                  Icons.record_voice_over_rounded,
                  size: 16,
                  color: rowIconColor,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: _buildVoiceActorScroller(context, cs, voiceActors),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.tight),
        ],

        // Tags row
        if (tags.isNotEmpty) ...[
          Row(
            crossAxisAlignment: wrapLayout
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Padding(
                padding: EdgeInsets.only(top: wrapLayout ? AppSpacing.xxs : 0),
                child: Icon(
                  Icons.local_offer_rounded,
                  size: 16,
                  color: rowIconColor,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(child: _buildTagScroller(context, cs, tags)),
            ],
          ),
          const SizedBox(height: AppSpacing.tight),
        ],
      ],
    );
  }

  Widget _buildVoiceActorCapsule(
    BuildContext context,
    ColorScheme cs,
    String voiceActor,
  ) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isWindows = theme.platform == TargetPlatform.windows;
    final tokens = AppDesignTokens.of(context);
    final chipRadius = BorderRadius.circular(tokens.radiusSmall);
    final fillColor = cs.secondaryContainer.withValues(
      alpha: isDark ? 0.36 : 0.68,
    );
    final border = tokens.highContrast
        ? Border.all(
            color: cs.secondary.withValues(alpha: tokens.standardBorderAlpha),
            width: 0.8,
          )
        : null;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.person_rounded,
          size: AppDesignTokens.opticalIconSize(Icons.person_rounded, 13),
          color: cs.secondary,
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            voiceActor,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: cs.onSecondaryContainer,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
    return Semantics(
      button: !isWindows,
      label: voiceActor,
      child: Material(
        color: Colors.transparent,
        child: ElementActionMenu(
          value: voiceActor,
          kind: LibraryLikeElementKind.voiceActor,
          onCopy: () => onCopy(voiceActor),
          shape: RoundedRectangleBorder(borderRadius: chipRadius),
          child: isWindows
              ? _WindowsHoverCapsule(
                  key: ValueKey<String>('work_detail_voice_actor_$voiceActor'),
                  borderRadius: chipRadius,
                  fillColor: fillColor,
                  border: border,
                  child: content,
                )
              : AppEntryInkWell(
                  key: ValueKey<String>('work_detail_voice_actor_$voiceActor'),
                  onTap: () => onCopy(voiceActor),
                  borderRadius: chipRadius,
                  child: Ink(
                    padding: _workMetadataChipPadding,
                    decoration: BoxDecoration(
                      color: fillColor,
                      borderRadius: chipRadius,
                      border: border,
                    ),
                    child: content,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildTagCapsule(BuildContext context, ColorScheme cs, String tag) {
    final displayLabel = tag.startsWith('#') ? tag : '#$tag';
    final value = displayLabel.substring(1);
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final tokens = AppDesignTokens.of(context);
    final chipRadius = BorderRadius.circular(tokens.radiusSmall);

    final fillColor = appChipUnselectedFill(cs);
    final border = tokens.highContrast
        ? Border.all(
            color: cs.outlineVariant.withValues(
              alpha: tokens.standardBorderAlpha,
            ),
            width: 0.8,
          )
        : null;
    final content = Center(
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
    );
    return Semantics(
      button: !isWindows,
      label: displayLabel,
      child: Material(
        color: Colors.transparent,
        child: ElementActionMenu(
          value: value,
          kind: LibraryLikeElementKind.tag,
          onCopy: () => onCopy(value),
          shape: RoundedRectangleBorder(borderRadius: chipRadius),
          child: isWindows
              ? _WindowsHoverCapsule(
                  key: ValueKey<String>('work_detail_tag_$displayLabel'),
                  borderRadius: chipRadius,
                  fillColor: fillColor,
                  border: border,
                  child: content,
                )
              : AppEntryInkWell(
                  key: ValueKey<String>('work_detail_tag_$displayLabel'),
                  onTap: () => onCopy(value),
                  borderRadius: chipRadius,
                  child: Ink(
                    padding: _workMetadataChipPadding,
                    decoration: BoxDecoration(
                      color: fillColor,
                      borderRadius: chipRadius,
                      border: border,
                    ),
                    child: content,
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
      itemBuilder: (voiceActor) =>
          _buildVoiceActorCapsule(context, cs, voiceActor),
    );
  }

  Widget _buildMetadataScroller(
    BuildContext context, {
    required String keyPrefix,
    required List<String> items,
    required Widget Function(String) itemBuilder,
  }) {
    if (wrapLayout) {
      return Wrap(
        key: ValueKey<String>('work_detail_${keyPrefix}_wrap'),
        spacing: AppSpacing.tight,
        runSpacing: AppSpacing.tight,
        children: [for (final item in items) itemBuilder(item)],
      );
    }
    final lineHeight = Theme.of(context).textTheme.bodyMedium?.height ?? 1.5;
    final height =
        math.max(
          MediaQuery.textScalerOf(context).scale(12) * lineHeight,
          16.0,
        ) +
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
            padding: EdgeInsets.only(right: index == items.length - 1 ? 0 : 8),
            child: itemBuilder(items[index]),
          ),
        ),
      ),
    );
  }
}

class _WindowsHoverCapsule extends StatefulWidget {
  const _WindowsHoverCapsule({
    super.key,
    required this.borderRadius,
    required this.fillColor,
    required this.border,
    required this.child,
  });

  final BorderRadius borderRadius;
  final Color fillColor;
  final Border? border;
  final Widget child;

  @override
  State<_WindowsHoverCapsule> createState() => _WindowsHoverCapsuleState();
}

class _WindowsHoverCapsuleState extends State<_WindowsHoverCapsule> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = _hovered
        ? Color.alphaBlend(appHoverTint(cs), widget.fillColor)
        : widget.fillColor;
    return MouseRegion(
      cursor: SystemMouseCursors.contextMenu,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: widget.borderRadius,
          border: widget.border,
        ),
        child: Padding(padding: _workMetadataChipPadding, child: widget.child),
      ),
    );
  }
}
