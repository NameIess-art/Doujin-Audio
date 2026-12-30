import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/ui/color_contrast.dart';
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
    this.textScaler,
    this.devicePixelRatio,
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
  final TextScaler? textScaler;
  final double? devicePixelRatio;

  static const double _barHorizontalPadding = 16.0;
  static const double _linkHorizontalPadding = 6.0;
  static const double _rjDividerStorefrontWidth =
      8.0 + 1.0 + 8.0 + 14.0 + 4.0;
  static const double _subtitleGap = 8.0;
  static const double _subtitleIconAndGapWidth = 16.0 + 5.0;

  static TextStyle? _rjCodeStyle(BuildContext context, Color accentColor) =>
      Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.bold,
        fontSize: 13,
        color: accentColor,
      );

  static TextStyle? _circleStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
      );

  /// Returns whether the metadata row at [availableWidth] fits the RJ code,
  /// untruncated [circleName], and full [subtitleLabel] on one line.
  static bool canFitSubtitleLabel({
    required BuildContext context,
    required double availableWidth,
    required double rjMaxWidth,
    required String rjCode,
    required String circleName,
    required String subtitleLabel,
    required TextStyle? subtitleStyle,
    double subtitleLabelMaxWidth = 100.0,
  }) {
    if (availableWidth <= 0) return false;
    final defaultStyle = DefaultTextStyle.of(context).style;
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    double measureWidth(InlineSpan span, {double maxWidth = double.infinity}) {
      final painter = TextPainter(
        text: span,
        maxLines: 1,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout(maxWidth: maxWidth);
      final width = painter.width.ceilToDouble();
      painter.dispose();
      return width;
    }

    final code = rjCode.trim();
    final codeStyle = defaultStyle.merge(
      _rjCodeStyle(context, Colors.transparent),
    );
    final double rjWidth;
    if (code.isEmpty || code.toUpperCase() == 'RJ') {
      rjWidth = measureWidth(
        TextSpan(style: codeStyle, children: [rjCodeSpan('')]),
      );
    } else {
      final digits = AudioDetail.rjCodeDigits(code);
      final span = digits == null
          ? TextSpan(text: code, style: codeStyle)
          : TextSpan(
              style: codeStyle,
              children: [
                rjCodeSpan(digits, prefix: AudioDetail.workCodePrefix(code)),
              ],
            );
      rjWidth = math.min(
        rjMaxWidth,
        measureWidth(span) + _linkHorizontalPadding * 2,
      );
    }

    final circleText = circleName.isNotEmpty ? circleName : '--';
    final circleStyle = defaultStyle.merge(_circleStyle(context));
    final circleWidth =
        measureWidth(TextSpan(text: circleText, style: circleStyle)) +
        _linkHorizontalPadding * 2;
    final resolvedSubtitleStyle = defaultStyle.merge(subtitleStyle);
    final labelWidth = math.min(
      subtitleLabelMaxWidth,
      measureWidth(TextSpan(text: subtitleLabel, style: resolvedSubtitleStyle)),
    );
    final requiredWidth =
        rjWidth +
        _rjDividerStorefrontWidth +
        circleWidth +
        _subtitleGap +
        _subtitleIconAndGapWidth +
        labelWidth;
    return requiredWidth <= availableWidth;
  }

  // Cache one title widget per max-lines bucket (1..3) so scrolling only
  // updates the title at discrete height thresholds instead of clipping glyphs.
  final Map<int, Widget> _titleByMaxLines = <int, Widget>{};
  Widget _titleForMaxLines(int maxLines) => _titleByMaxLines.putIfAbsent(
    maxLines,
    () => RepaintBoundary(
      child: Align(
        alignment: Alignment.centerLeft,
        child: Builder(
          builder: (context) => _buildTitle(context, maxLines: maxLines),
        ),
      ),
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

  Widget _buildTitle(BuildContext context, {required int maxLines}) {
    final theme = Theme.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    final baseTitleStyle = theme.textTheme.titleSmall;
    final titleText = WorkPageTranslationText(
      title,
      maxLines: maxLines,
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
    );
    return ElementActionMenu(
      value: title,
      onCopy: () => onCopyMetadata(title),
      child: isWindows
          ? _WindowsHoverableTitle(
              key: const ValueKey<String>('work_detail_title_copy'),
              child: titleText,
            )
          : TextButton(
              key: const ValueKey<String>('work_detail_title_copy'),
              onPressed: title.isEmpty ? null : () => onCopyMetadata(title),
              clipBehavior: Clip.none,
              style: appTextButtonStyle(
                style: ButtonStyle(
                  foregroundColor: const WidgetStatePropertyAll(Colors.white),
                  backgroundColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  side: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.focused)
                        ? const BorderSide(color: Colors.white, width: 2)
                        : BorderSide.none,
                  ),
                  overlayColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.pressed)) {
                      return Colors.white24;
                    }
                    if (states.contains(WidgetState.hovered)) {
                      return Colors.white12;
                    }
                    return null;
                  }),
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppDesignTokens.of(context).radiusSmall,
                      ),
                    ),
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
              child: titleText,
            ),
    );
  }

  Widget _buildRjBar(BuildContext context) => Container(
    key: const ValueKey('work_detail_metadata_bar'),
    decoration: BoxDecoration(color: surfaceColor),
    padding: EdgeInsets.fromLTRB(
      _barHorizontalPadding + contentLeftInset,
      0,
      _barHorizontalPadding + contentRightInset,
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
              child: Builder(
                builder: (context) {
                  final isWindows =
                      Theme.of(context).platform == TargetPlatform.windows;
                  return Semantics(
                    button: !isWindows && circleName.isNotEmpty,
                    label: circleName.isNotEmpty ? circleName : null,
                    child: ElementActionMenu(
                      value: circleName,
                      kind: LibraryLikeElementKind.circle,
                      onCopy: () => onCopyMetadata(circleName),
                      child: AppTextLink(
                        key: const ValueKey<String>('work_detail_circle_copy'),
                        label: circleName.isNotEmpty ? circleName : '--',
                        onTap: isWindows || circleName.isEmpty
                            ? null
                            : () => onCopyMetadata(circleName),
                        onHover: isWindows && circleName.isNotEmpty
                            ? (_) {}
                            : null,
                        padding: const EdgeInsets.symmetric(
                          horizontal: _linkHorizontalPadding,
                          vertical: 4,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _circleStyle(context),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (subtitleStatus != null) ...[
            const SizedBox(width: _subtitleGap),
            subtitleStatus!,
          ],
        ],
      ),
    ),
  );

  Widget _buildRjCode(BuildContext context) {
    final code = rjCode.trim();
    final codeStyle = _rjCodeStyle(context, accentColor);
    if (code.isEmpty || code.toUpperCase() == 'RJ') {
      return Text.rich(rjCodeSpan(''), style: codeStyle);
    }
    final digits = AudioDetail.rjCodeDigits(code);
    final displayCode = digits == null
        ? code
        : '${AudioDetail.workCodePrefix(code)}$digits';
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: rjMaxWidth),
      child: Semantics(
        button: !isWindows,
        label: displayCode,
        child: ElementActionMenu(
          value: displayCode,
          onCopy: () => onCopyMetadata(displayCode),
          child: AppTextLink(
            key: const ValueKey<String>('work_detail_rj_copy'),
            onTap: isWindows ? null : () => onCopyMetadata(displayCode),
            onHover: isWindows ? (_) {} : null,
            label: displayCode,
            labelSpan: digits == null
                ? null
                : rjCodeSpan(digits, prefix: AudioDetail.workCodePrefix(code)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            padding: const EdgeInsets.symmetric(
              horizontal: _linkHorizontalPadding,
              vertical: 4,
            ),
            style: codeStyle,
          ),
        ),
      ),
    );
  }

  /// Renders a non-sliver cover + title + metadata bar for the desktop
  /// two-column summary rail, sharing identical artwork, typography, and
  /// copy/translation behavior with the collapsible sliver header.
  Widget buildStaticSummaryHeader(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final effectiveDpr =
        devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _barHorizontalPadding),
          child: AspectRatio(
            aspectRatio: kStandardCoverAspectRatio,
            child: CoverArtworkFrame(
              key: const ValueKey('work_detail_cover_bounds'),
              borderRadius: BorderRadius.circular(tokens.radiusCard),
              showBorder: true,
              showShadow: false,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(child: coverWidget),
                  Positioned.fill(
                    bottom: -1 / effectiveDpr,
                    child: _coverGradient,
                  ),
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: 10,
                    child: _titleForMaxLines(3),
                  ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(height: rjBarHeight, child: _rjBar),
      ],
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
    final effectiveTextScaler = textScaler ?? MediaQuery.textScalerOf(context);
    final effectiveDpr =
        devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context);
    final availableTitleHeight = currentCoverHeight - topOverlayClearance - 10;
    final titleLineHeight = effectiveTextScaler.scale(15) * 1.25;
    final maxTitleLines = titleLineHeight > 0
        ? (availableTitleHeight / titleLineHeight).floor().clamp(1, 3)
        : 1;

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
                    bottom: -1 / effectiveDpr,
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
                            child: _titleForMaxLines(maxTitleLines),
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
        oldDelegate.textScaler != textScaler ||
        oldDelegate.devicePixelRatio != devicePixelRatio ||
        oldDelegate.coverWidget != coverWidget ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.surfaceColor != surfaceColor;
  }
}

class _WindowsHoverableTitle extends StatefulWidget {
  const _WindowsHoverableTitle({super.key, required this.child});

  final Widget child;

  @override
  State<_WindowsHoverableTitle> createState() => _WindowsHoverableTitleState();
}

class _WindowsHoverableTitleState extends State<_WindowsHoverableTitle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hoverColor = appReadableAccentColor(
      cs.primary,
      const Color(0xFF141414),
      minContrast: 4.5,
    );
    return MouseRegion(
      cursor: SystemMouseCursors.contextMenu,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: _hovered ? hoverColor : Colors.white),
        child: widget.child,
      ),
    );
  }
}
