import 'package:flutter/material.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../app/presentation/element_action_menu.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/rj_code_text.dart';

class WorkDetailHeaderDelegate extends SliverPersistentHeaderDelegate {
  WorkDetailHeaderDelegate({
    required this.topSafeArea,
    required this.coverMaxHeight,
    required this.coverMinHeight,
    required this.rjBarHeight,
    required this.title,
    required this.rjCode,
    required this.circleName,
    required this.coverWidget,
    required this.accentColor,
    required this.surfaceColor,
    required this.onCopyMetadata,
    this.rjMaxWidth = double.infinity,
    this.topOverlayClearance = 0.0,
    this.contentLeftInset = 0.0,
    this.contentRightInset = 0.0,
    this.coverLeftInset = 0.0,
    this.coverRightInset = 0.0,
    this.subtitleStatus,
  });

  final double topSafeArea;
  final double coverMaxHeight;
  final double coverMinHeight;
  final double rjBarHeight;
  final String title;
  final String rjCode;
  final String circleName;
  final Widget coverWidget;
  final Color accentColor;
  final Color surfaceColor;
  final ValueChanged<String> onCopyMetadata;
  final double rjMaxWidth;
  final double topOverlayClearance;
  final double contentLeftInset;
  final double contentRightInset;
  final double coverLeftInset;
  final double coverRightInset;
  final Widget? subtitleStatus;

  // Reuse text and metadata while the sliver only changes cover geometry.
  late final Widget _title = RepaintBoundary(
    child: Align(
      alignment: Alignment.centerLeft,
      child: Builder(builder: _buildTitle),
    ),
  );
  late final Widget _rjBar = Builder(builder: _buildRjBar);
  late final Widget _coverGradient = DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.black.withValues(alpha: 0.56),
          Colors.black.withValues(alpha: 0.14),
          Colors.transparent,
          Colors.black.withValues(alpha: 0.84),
        ],
        stops: const [0.0, 0.24, 0.46, 1.0],
      ),
    ),
  );

  Widget _buildTitle(BuildContext context) {
    final baseTitleStyle = Theme.of(context).textTheme.titleSmall;
    return ElementActionMenu(
      value: title,
      onCopy: () => onCopyMetadata(title),
      child: TextButton(
        key: const ValueKey<String>('work_detail_title_copy'),
        onPressed: title.isEmpty ? null : () => onCopyMetadata(title),
        clipBehavior: Clip.none,
        style: appTextButtonStyle(
          style: ButtonStyle(
            foregroundColor: const WidgetStatePropertyAll(Colors.white),
            backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
            side: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused)
                  ? const BorderSide(color: Colors.white, width: 2)
                  : BorderSide.none,
            ),
            overlayColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.pressed)) return Colors.white24;
              if (states.contains(WidgetState.hovered)) return Colors.white12;
              return null;
            }),
            shape: const WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: AppRadius.borderSmall),
            ),
            textStyle: WidgetStatePropertyAll(
              DefaultTextStyle.of(context).style,
            ),
            padding: const WidgetStatePropertyAll(EdgeInsets.zero),
            minimumSize: const WidgetStatePropertyAll(Size.zero),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            alignment: Alignment.centerLeft,
          ),
        ),
        child: WorkPageTranslationText(
          title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: baseTitleStyle?.fontFamily,
            fontFamilyFallback: baseTitleStyle?.fontFamilyFallback,
            fontFeatures: baseTitleStyle?.fontFeatures,
            fontSize: 15,
            fontWeight: FontWeight.bold,
            height: 1.25,
            shadows: const [
              Shadow(
                color: Colors.black87,
                blurRadius: 4,
                offset: Offset(0, 1),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRjBar(BuildContext context) => Container(
    key: const ValueKey('work_detail_metadata_bar'),
    decoration: BoxDecoration(color: surfaceColor),
    padding: EdgeInsets.fromLTRB(
      16 + contentLeftInset,
      0,
      16 + contentRightInset,
      0,
    ),
    alignment: Alignment.centerLeft,
    child: Material(
      type: MaterialType.transparency,
      child: Row(
        children: [
          _buildRjCode(context),
          const SizedBox(width: 8),
          VerticalDivider(
            width: 1,
            thickness: 1,
            indent: 12,
            endIndent: 12,
            color: appOverlayBorderColor(
              Theme.of(context).colorScheme,
              AppDesignTokens.of(context),
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.storefront_rounded,
            size: 14,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                button: circleName.isNotEmpty,
                label: circleName.isNotEmpty ? circleName : null,
                child: ElementActionMenu(
                  value: circleName,
                  kind: LibraryLikeElementKind.circle,
                  onCopy: () => onCopyMetadata(circleName),
                  child: AppTextLink(
                    key: const ValueKey<String>('work_detail_circle_copy'),
                    label: circleName.isNotEmpty ? circleName : '--',
                    onTap: circleName.isEmpty
                        ? null
                        : () => onCopyMetadata(circleName),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (subtitleStatus != null) ...[
            const SizedBox(width: 8),
            subtitleStatus!,
          ],
        ],
      ),
    ),
  );

  Widget _buildRjCode(BuildContext context) {
    final code = rjCode.trim();
    final codeStyle = Theme.of(context).textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.bold,
      fontSize: 13,
      color: accentColor,
    );
    if (code.isEmpty || code.toUpperCase() == 'RJ') {
      return Text.rich(rjCodeSpan(''), style: codeStyle);
    }
    final digits = AudioDetail.rjCodeDigits(code);
    final displayCode = digits == null ? code : 'RJ$digits';
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: rjMaxWidth),
      child: Semantics(
        button: true,
        label: displayCode,
        child: ElementActionMenu(
          value: displayCode,
          onCopy: () => onCopyMetadata(displayCode),
          child: AppTextLink(
            key: const ValueKey<String>('work_detail_rj_copy'),
            onTap: () => onCopyMetadata(displayCode),
            label: displayCode,
            labelSpan: digits == null ? null : rjCodeSpan(digits),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            style: codeStyle,
          ),
        ),
      ),
    );
  }

  @override
  double get maxExtent => topSafeArea + coverMaxHeight + rjBarHeight;

  @override
  double get minExtent => topSafeArea + coverMinHeight + rjBarHeight;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final framed = coverLeftInset > 0 || coverRightInset > 0;
    final currentCoverHeight =
        coverMaxHeight -
        (shrinkOffset).clamp(0.0, coverMaxHeight - coverMinHeight);

    // Following content passes beneath the header only after the cover collapses.
    final contentUnderlaps = shrinkOffset > maxExtent - minExtent;

    return Material(
      color: surfaceColor,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: rjBarHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                boxShadow: contentUnderlaps
                    ? [
                        BoxShadow(
                          color: Theme.of(context).colorScheme.shadow
                              .withValues(
                                alpha:
                                    Theme.of(context).brightness ==
                                        Brightness.dark
                                    ? 0.36
                                    : 0.16,
                              ),
                          blurRadius: 6,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: _rjBar,
            ),
          ),
          // Cover Image area with Gradient and Title
          Positioned(
            key: const ValueKey('work_detail_cover_bounds'),
            top: 0,
            left: coverLeftInset,
            right: coverRightInset,
            height: topSafeArea + currentCoverHeight,
            // Paint after the metadata row so its opaque surface does not
            // cover the shadow along the full-width artwork's bottom edge.
            child: CoverArtworkFrame(
              borderRadius: framed
                  ? BorderRadius.vertical(
                      bottom: Radius.circular(
                        AppDesignTokens.of(context).radiusCard,
                      ),
                    )
                  : BorderRadius.zero,
              showBorder: framed,
              showShadow: !framed,
              clipBehavior: framed ? Clip.antiAlias : Clip.hardEdge,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(child: coverWidget),
                  // Keep the gradient's antialiased edge outside the artwork
                  // clip so fractional heights cannot expose a bright row.
                  Positioned.fill(
                    bottom: -1 / MediaQuery.devicePixelRatioOf(context),
                    child: _coverGradient,
                  ),
                  // Work title (max 3 lines) at the bottom of the cover.
                  // Clip below the top overlay bar so large text scales or
                  // compact collapse heights never paint over header buttons
                  // while preserving zero title relayout during scroll.
                  Positioned(
                    top: topSafeArea + topOverlayClearance,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ClipRect(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned(
                            left: 16 + (contentLeftInset - coverLeftInset),
                            right: 16 + (contentRightInset - coverRightInset),
                            bottom: 10,
                            child: _title,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(covariant WorkDetailHeaderDelegate oldDelegate) {
    return oldDelegate.topSafeArea != topSafeArea ||
        oldDelegate.coverMaxHeight != coverMaxHeight ||
        oldDelegate.coverMinHeight != coverMinHeight ||
        oldDelegate.rjBarHeight != rjBarHeight ||
        oldDelegate.onCopyMetadata != onCopyMetadata ||
        oldDelegate.rjMaxWidth != rjMaxWidth ||
        oldDelegate.topOverlayClearance != topOverlayClearance ||
        oldDelegate.contentLeftInset != contentLeftInset ||
        oldDelegate.contentRightInset != contentRightInset ||
        oldDelegate.coverLeftInset != coverLeftInset ||
        oldDelegate.coverRightInset != coverRightInset ||
        oldDelegate.title != title ||
        oldDelegate.rjCode != rjCode ||
        oldDelegate.circleName != circleName ||
        oldDelegate.subtitleStatus != subtitleStatus ||
        oldDelegate.coverWidget != coverWidget ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.surfaceColor != surfaceColor;
  }
}
