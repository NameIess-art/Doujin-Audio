import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../../../app/presentation/element_action_menu.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/horizontal_edge_fade_scroll.dart';
import '../../../../core/widgets/marquee_text.dart';
import '../../../../core/widgets/async_cover_image.dart';
import 'playlist_progress_widgets.dart';
import 'playlist_shared_helpers.dart';
import 'playlist_transport_controls.dart';

class SessionDetailLayout extends StatelessWidget {
  const SessionDetailLayout({
    super.key,
    required this.isLandscape,
    this.compactLandscape,
    required this.padding,
    required this.segmentPanelExpanded,
    required this.artwork,
    this.statusIndicators,
    required this.title,
    this.circleName = '',
    this.voiceActors = const [],
    this.onCopyCredit,
    required this.sessionId,
    required this.progress,
    this.primaryTransport = const SizedBox.shrink(),
    required this.transport,
    required this.subtitle,
    required this.segmentPanelBuilder,
    this.showCoverOverlays = true,
    this.hasTimeSegments = false,
    this.hasWaveform = false,
  });

  final bool isLandscape;
  final bool? compactLandscape;
  final EdgeInsets padding;
  final bool segmentPanelExpanded;
  final Widget artwork;
  final Widget? statusIndicators;
  final String title;
  final String circleName;
  final List<String> voiceActors;
  final ValueChanged<String>? onCopyCredit;
  final String sessionId;
  final Widget progress;
  final Widget primaryTransport;
  final Widget transport;
  final Widget subtitle;
  final Widget Function(Key key) segmentPanelBuilder;
  final bool showCoverOverlays;
  final bool hasTimeSegments;
  final bool hasWaveform;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final viewSize = MediaQuery.sizeOf(context);
    final phoneLandscape =
        Theme.of(context).platform != TargetPlatform.windows &&
        isLandscape &&
        viewSize.shortestSide < 600;
    final effectiveCompactLandscape =
        compactLandscape ??
        (isLandscape && (phoneLandscape || viewSize.height < 520));
    final titleOverArtwork = !isLandscape && !segmentPanelExpanded;
    final roomyLandscapeHeading = isLandscape && !effectiveCompactLandscape;
    Widget buildHeading({
      required bool overArtwork,
      required bool primarySlot,
    }) {
      final content = Padding(
        padding: isLandscape && !overArtwork
            ? EdgeInsets.fromLTRB(
                landscapeDetailTextInset,
                0,
                0,
                effectiveCompactLandscape ? 6 : 12,
              )
            : overArtwork
            ? const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.xl,
                AppSpacing.md,
                AppSpacing.sm,
              )
            : const EdgeInsetsDirectional.fromSTEB(76, 8, 20, 4),
        child: Column(
          key: primarySlot
              ? ValueKey('session_detail_heading_$sessionId')
              : null,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: RepaintBoundary(
                    child: MarqueeText(
                      key: primarySlot
                          ? ValueKey('title_marquee_$sessionId')
                          : null,
                      text: title,
                      animateOnAndroid: primarySlot,
                      edgePadding: 0,
                      pauseDuration: const Duration(seconds: 1),
                      style:
                          (roomyLandscapeHeading
                                  ? Theme.of(context).textTheme.titleLarge
                                        ?.copyWith(fontSize: 20, height: 1.25)
                                  : Theme.of(context).textTheme.titleMedium)
                              ?.copyWith(
                                color: overArtwork
                                    ? Colors.white
                                    : sessionDetailForeground(
                                        cs,
                                        SessionDetailForegroundLevel.strong,
                                        darkFallback: cs.onSurface,
                                      ),
                                fontWeight: FontWeight.w700,
                              ),
                    ),
                  ),
                ),
                if (statusIndicators != null)
                  IconTheme.merge(
                    data: IconThemeData(
                      color: overArtwork
                          ? Colors.white
                          : sessionDetailForeground(
                              cs,
                              SessionDetailForegroundLevel.muted,
                            ),
                    ),
                    child: statusIndicators!,
                  ),
              ],
            ),
            _buildCredits(
              context,
              roomyLandscapeHeading ? 6 : 4,
              (roomyLandscapeHeading
                      ? Theme.of(
                          context,
                        ).textTheme.bodyMedium?.copyWith(fontSize: 13)
                      : Theme.of(context).textTheme.bodySmall)
                  ?.copyWith(
                    color: overArtwork
                        ? Colors.white.withValues(alpha: 0.8)
                        : sessionDetailForeground(
                            cs,
                            SessionDetailForegroundLevel.muted,
                            darkFallback: cs.onSurface.withValues(alpha: 0.65),
                          ),
                  ),
              includeKeys: primarySlot,
            ),
          ],
        ),
      );
      return IgnorePointer(
        ignoring: !showCoverOverlays || !primarySlot,
        child: AppAnimatedOpacity(
          key: primarySlot ? const ValueKey('session_detail_title_fade') : null,
          opacity: showCoverOverlays ? 1 : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kAppMotionSlow,
          curve: Curves.easeOutQuad,
          child: overArtwork
              ? Stack(
                  children: [
                    // Keep the gradient transparent to taps on the video underneath.
                    const Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Color(0x66000000),
                                Color(0xCC000000),
                              ],
                              stops: [0.0, 0.45, 1.0],
                            ),
                          ),
                        ),
                      ),
                    ),
                    content,
                  ],
                )
              : content,
        ),
      );
    }

    final heading = buildHeading(
      overArtwork: titleOverArtwork,
      primarySlot: true,
    );
    final artworkWithHeading = Stack(
      fit: StackFit.expand,
      children: [
        artwork,
        if (!isLandscape)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: titleOverArtwork
                ? heading
                : buildHeading(overArtwork: true, primarySlot: false),
          ),
      ],
    );
    if (isLandscape) {
      return Padding(
        padding: EdgeInsets.only(left: padding.left, right: padding.right),
        child: CustomMultiChildLayout(
          key: const ValueKey('session_detail_landscape_layout'),
          delegate: _LandscapeDetailLayoutDelegate(
            phoneLandscape:
                Theme.of(context).platform == TargetPlatform.android &&
                viewSize.shortestSide < 600,
            compactLandscape: effectiveCompactLandscape,
            topPadding: padding.top,
            bottomPadding: padding.bottom,
            estimatedProgressHeight: SessionProgressBar.preferredHeight(
              context,
              inlineTimecodes: true,
              compactSeekTarget: true,
              hasTimeSegments: hasTimeSegments,
              hasWaveform: hasWaveform,
            ),
          ),
          children: [
            LayoutId(
              id: _LandscapeDetailSlot.artwork,
              child: Visibility(
                visible: !segmentPanelExpanded,
                maintainState: true,
                child: Align(
                  key: const ValueKey('session_detail_cover_area'),
                  child: AspectRatio(
                    aspectRatio: 4 / 3,
                    child: CoverArtworkFrame(
                      borderRadius: BorderRadius.circular(
                        AppDesignTokens.of(context).radiusSection,
                      ),
                      child: artworkWithHeading,
                    ),
                  ),
                ),
              ),
            ),
            LayoutId(
              id: _LandscapeDetailSlot.progress,
              child: RepaintBoundary(child: progress),
            ),
            LayoutId(
              id: _LandscapeDetailSlot.primaryTransport,
              child: Align(heightFactor: 1, child: primaryTransport),
            ),
            LayoutId(
              id: _LandscapeDetailSlot.secondaryTransport,
              child: transport,
            ),
            LayoutId(
              id: _LandscapeDetailSlot.segments,
              child: AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : kAppFadeDuration,
                switchInCurve: kAppFadeCurve,
                switchOutCurve: kAppFadeCurve,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  fit: StackFit.expand,
                  children: [
                    for (final child in previousChildren)
                      ExcludeFocus(
                        child: ExcludeSemantics(
                          child: IgnorePointer(child: child),
                        ),
                      ),
                    ?currentChild,
                  ],
                ),
                child: segmentPanelExpanded
                    ? segmentPanelBuilder(const ValueKey('segments_landscape'))
                    : null,
              ),
            ),
            LayoutId(
              id: _LandscapeDetailSlot.details,
              child: RepaintBoundary(
                key: const ValueKey('session_detail_right_column'),
                child: subtitle,
              ),
            ),
            if (!titleOverArtwork)
              LayoutId(id: _LandscapeDetailSlot.heading, child: heading),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        const coverHorizontalInset = portraitDetailPanelInset;
        final expandedCoverHeight = min(
          max(
            0.0,
            (constraints.maxWidth - coverHorizontalInset * 2) * 3 / 4,
          ),
          max(
            0.0,
            constraints.maxHeight -
                padding.vertical -
                SessionProgressBar.preferredHeight(
                  context,
                  hasTimeSegments: hasTimeSegments,
                  hasWaveform: hasWaveform,
                ) -
                TransportPlaybackControlPanel.portraitHeight -
                _portraitMinSubtitleHeight,
          ),
        );

        return Padding(
          padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
          child: CustomMultiChildLayout(
            delegate: _PortraitDetailLayoutDelegate(
              controlsInset: padding.left,
              expandedCoverHeight: expandedCoverHeight,
            ),
            children: [
              LayoutId(
                id: _PortraitDetailSlot.artwork,
                child: AnimatedContainer(
                  duration: disableAnimations
                      ? Duration.zero
                      : kAppMotionStandard,
                  curve: segmentPanelExpanded
                      ? kAppSpringCurve
                      : Curves.easeOutCubic,
                  margin: EdgeInsets.symmetric(
                    horizontal: segmentPanelExpanded ? 0 : coverHorizontalInset,
                  ),
                  height: segmentPanelExpanded ? 0 : expandedCoverHeight,
                  child: IgnorePointer(
                    ignoring: segmentPanelExpanded,
                    child: ExcludeFocus(
                      excluding: segmentPanelExpanded,
                      child: ExcludeSemantics(
                        excluding: segmentPanelExpanded,
                        child: AppAnimatedOpacity(
                          opacity: segmentPanelExpanded ? 0 : 1,
                          duration: disableAnimations
                              ? Duration.zero
                              : kAppMotionStandard,
                          curve: kAppFadeCurve,
                          child: CoverArtworkFrame(
                            borderRadius: BorderRadius.circular(
                              AppDesignTokens.of(context).radiusSection,
                            ),
                            child: OverflowBox(
                              alignment: Alignment.topCenter,
                              minHeight: expandedCoverHeight,
                              maxHeight: expandedCoverHeight,
                              child: artworkWithHeading,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              LayoutId(
                id: _PortraitDetailSlot.heading,
                child: AnimatedSwitcher(
                  duration: disableAnimations
                      ? Duration.zero
                      : kAppFadeDuration,
                  switchInCurve: kAppFadeCurve,
                  switchOutCurve: kAppFadeCurve,
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      for (final child in previousChildren)
                        ExcludeFocus(
                          child: ExcludeSemantics(
                            child: IgnorePointer(child: child),
                          ),
                        ),
                      ?currentChild,
                    ],
                  ),
                  child: !titleOverArtwork
                      ? KeyedSubtree(
                          key: const ValueKey('portrait_expanded_heading'),
                          child: heading,
                        )
                      : const SizedBox.shrink(
                          key: ValueKey('portrait_collapsed_heading'),
                        ),
                ),
              ),
              LayoutId(
                id: _PortraitDetailSlot.subtitle,
                child: ClipRect(child: RepaintBoundary(child: subtitle)),
              ),
              LayoutId(
                id: _PortraitDetailSlot.progress,
                child: RepaintBoundary(child: progress),
              ),
              LayoutId(id: _PortraitDetailSlot.transport, child: transport),
              LayoutId(
                id: _PortraitDetailSlot.segments,
                child: AnimatedSwitcher(
                  duration: disableAnimations
                      ? Duration.zero
                      : kAppMotionStandard,
                  switchInCurve: kAppSpringCurve,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) => SizeTransition(
                    sizeFactor: animation,
                    axisAlignment: -1.0,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0.0, 0.2),
                        end: Offset.zero,
                      ).animate(animation),
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                  ),
                  child: segmentPanelExpanded
                      ? Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: segmentPanelBuilder(
                            const ValueKey('segments'),
                          ),
                        )
                      : const SizedBox.shrink(key: ValueKey('segments_closed')),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCredits(
    BuildContext context,
    double gap,
    TextStyle? style, {
    bool includeKeys = true,
  }) {
    final circle = circleName.trim();
    final voices = voiceActors
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .toList(growable: false);
    Widget credit(String value, String key, LibraryLikeElementKind kind) {
      final onCopy = onCopyCredit;
      if (onCopy == null) return Text(value, style: style);
      final isWindows = Theme.of(context).platform == TargetPlatform.windows;
      return ElementActionMenu(
        key: includeKeys ? ValueKey(key) : null,
        value: value,
        kind: kind,
        onCopy: () => onCopy(value),
        child: AppTextLink(
          onTap: isWindows ? null : () => onCopy(value),
          onHover: isWindows ? (_) {} : null,
          label: value,
          style: style,
          padding: const EdgeInsets.symmetric(vertical: 4),
        ),
      );
    }

    if (circle.isEmpty && voices.isEmpty) return const SizedBox.shrink();
    final separator = Localizations.localeOf(context).languageCode == 'en'
        ? ', '
        : '、';
    return Padding(
      padding: EdgeInsets.only(top: gap),
      child: HorizontalEdgeFadeScroll(
        key: includeKeys ? ValueKey('session_detail_credits_$sessionId') : null,
        builder: (controller) => SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          child: Material(
            type: MaterialType.transparency,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (circle.isNotEmpty)
                  credit(
                    circle,
                    'session_detail_circle_$sessionId',
                    LibraryLikeElementKind.circle,
                  ),
                if (circle.isNotEmpty && voices.isNotEmpty)
                  Text(' / ', style: style),
                for (var index = 0; index < voices.length; index++) ...[
                  if (index > 0) Text(separator, style: style),
                  credit(
                    voices[index],
                    'session_detail_voice_${sessionId}_$index',
                    LibraryLikeElementKind.voiceActor,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const _portraitMinSubtitleHeight = 56.0;

enum _PortraitDetailSlot {
  artwork,
  heading,
  subtitle,
  progress,
  transport,
  segments,
}

class _PortraitDetailLayoutDelegate extends MultiChildLayoutDelegate {
  _PortraitDetailLayoutDelegate({
    required this.controlsInset,
    required this.expandedCoverHeight,
  });

  final double controlsInset;
  final double expandedCoverHeight;

  @override
  void performLayout(Size size) {
    final fullWidth = BoxConstraints.tightFor(width: size.width);
    final controlsWidth = BoxConstraints.tightFor(
      width: max(0.0, size.width - controlsInset * 2),
    );
    final progress = layoutChild(_PortraitDetailSlot.progress, controlsWidth);
    final transport = layoutChild(_PortraitDetailSlot.transport, controlsWidth);
    final headingHeight = hasChild(_PortraitDetailSlot.heading)
        ? layoutChild(_PortraitDetailSlot.heading, fullWidth).height
        : 0.0;
    final remainingHeight = max(
      0.0,
      size.height - headingHeight - progress.height - transport.height,
    );

    // Let the console use the remaining height above the bottom inset. Its
    // animated height leaves a shrinking viewport for the mounted subtitles.
    const panelInset = portraitDetailPanelInset;
    final panel = layoutChild(
      _PortraitDetailSlot.segments,
      BoxConstraints.tightFor(
        width: max(0.0, size.width - panelInset * 2),
      ).copyWith(maxHeight: remainingHeight),
    );
    final maxArtworkHeight = panel.height > 0
        ? remainingHeight - panel.height
        : max(0.0, remainingHeight - _portraitMinSubtitleHeight);
    final artwork = layoutChild(
      _PortraitDetailSlot.artwork,
      fullWidth.copyWith(maxHeight: min(expandedCoverHeight, maxArtworkHeight)),
    );
    positionChild(_PortraitDetailSlot.artwork, Offset.zero);
    if (hasChild(_PortraitDetailSlot.heading)) {
      positionChild(_PortraitDetailSlot.heading, Offset(0, artwork.height));
    }
    final subtitleTop = artwork.height + headingHeight;
    final subtitleHeight = max(
      0.0,
      remainingHeight - artwork.height - panel.height,
    );
    layoutChild(
      _PortraitDetailSlot.subtitle,
      BoxConstraints.tight(Size(size.width, subtitleHeight)),
    );
    positionChild(_PortraitDetailSlot.subtitle, Offset(0, subtitleTop));
    final progressTop = subtitleTop + subtitleHeight;
    positionChild(
      _PortraitDetailSlot.progress,
      Offset(controlsInset, progressTop),
    );
    positionChild(
      _PortraitDetailSlot.transport,
      Offset(controlsInset, progressTop + progress.height),
    );
    positionChild(
      _PortraitDetailSlot.segments,
      Offset(panelInset, size.height - panel.height),
    );
  }

  @override
  bool shouldRelayout(covariant _PortraitDetailLayoutDelegate oldDelegate) =>
      controlsInset != oldDelegate.controlsInset ||
      expandedCoverHeight != oldDelegate.expandedCoverHeight;
}

enum _LandscapeDetailSlot {
  artwork,
  progress,
  primaryTransport,
  secondaryTransport,
  segments,
  heading,
  details,
}

class _LandscapeDetailLayoutDelegate extends MultiChildLayoutDelegate {
  _LandscapeDetailLayoutDelegate({
    required this.phoneLandscape,
    required this.compactLandscape,
    required this.topPadding,
    required this.bottomPadding,
    required this.estimatedProgressHeight,
  });

  final bool phoneLandscape;
  final bool compactLandscape;
  final double topPadding;
  final double bottomPadding;
  final double estimatedProgressHeight;

  @override
  void performLayout(Size size) {
    final compactHeight = compactLandscape || size.height < 520;
    const maxContentWidth = 1680.0;
    final contentWidth = min(size.width, maxContentWidth);
    final contentLeft = (size.width - contentWidth) / 2;
    final bottomLine = max(topPadding, size.height - bottomPadding);

    // 1. Reserve the bottom-right vertical secondary controls column width,
    //    then lay out the main two-column stage to its left:
    //    Left  = cover (or expanded console panel) + progress bar below it.
    //    Right = subtitles + primary playback controls below.
    final secondaryWidth = min(
      PlaybackSecondaryControlSurface.height,
      contentWidth,
    );
    final railGap = compactHeight ? 12.0 : 24.0;
    final mainWidth = max(0.0, contentWidth - secondaryWidth - railGap);
    final columnGap = (compactHeight || mainWidth < 640) ? 20.0 : 32.0;
    final coverToProgressGap = compactHeight ? 10.0 : 18.0;
    final stageLeft = contentLeft;

    final idealPrimaryWidth = compactHeight ? 248.0 : 304.0;
    final preferredRightWidth = compactHeight
        ? min(max(idealPrimaryWidth, mainWidth * 0.38), mainWidth * 0.50)
        : min(max(idealPrimaryWidth, mainWidth * 0.34), mainWidth * 0.44);
    final minRightWidth = phoneLandscape
        ? max(224.0, preferredRightWidth)
        : preferredRightWidth;
    final maxStageWidthByRight = max(
      0.0,
      contentLeft + mainWidth - stageLeft - columnGap - minRightWidth,
    );
    final estimatedPrimaryHeight = compactHeight
        ? PrimaryPlaybackControls.compactLandscapeHeight
        : PrimaryPlaybackControls.landscapeHeight;
    final estimatedProgressTop =
        bottomLine -
        estimatedPrimaryHeight +
        (estimatedPrimaryHeight - estimatedProgressHeight) / 2;
    final estimatedStageHeight = max(
      0.0,
      estimatedProgressTop - topPadding - coverToProgressGap,
    );
    final stageCoverWidth = min(
      maxStageWidthByRight,
      estimatedStageHeight * 4 / 3,
    ).floorToDouble();

    final coverScale = compactHeight || phoneLandscape ? 0.86 : 0.88;
    final coverWidth = stageCoverWidth * coverScale;
    final progressSize = layoutChild(
      _LandscapeDetailSlot.progress,
      BoxConstraints.tightFor(width: coverWidth),
    );

    final detailsLeft = stageLeft + stageCoverWidth + columnGap;
    final rightWidth = max(0.0, contentLeft + mainWidth - detailsLeft);
    final primaryWidth = min(idealPrimaryWidth, rightWidth);
    final primarySize = layoutChild(
      _LandscapeDetailSlot.primaryTransport,
      BoxConstraints.tightFor(width: primaryWidth),
    );
    final primaryTop = bottomLine - primarySize.height;
    final primaryLeft =
        detailsLeft + max(0.0, (rightWidth - primarySize.width) / 2);
    final primaryCenterY = primaryTop + primarySize.height / 2;

    // The heading spans the subtitles and the rail. Both start below it.
    var headingBottom = topPadding;
    if (hasChild(_LandscapeDetailSlot.heading)) {
      final headingSize = layoutChild(
        _LandscapeDetailSlot.heading,
        BoxConstraints.tightFor(
          width: max(0.0, contentLeft + contentWidth - detailsLeft),
        ),
      );
      positionChild(
        _LandscapeDetailSlot.heading,
        Offset(detailsLeft, topPadding),
      );
      headingBottom += headingSize.height;
    }

    // 2. Anchor the vertical secondary capsule so its collapsed orb (and the
    //    bottom toggle button when expanded) stays vertically centered on the
    //    same horizontal axis as the play button and progress bar.
    final secondaryBottom = min(
      bottomLine,
      primaryCenterY + PlaybackSecondaryControlSurface.height / 2,
    );
    final secondaryMaxHeight = min(
      playbackSecondaryControlsVerticalHeight,
      max(0.0, secondaryBottom - headingBottom),
    );
    final secondarySize = layoutChild(
      _LandscapeDetailSlot.secondaryTransport,
      BoxConstraints(
        minWidth: secondaryWidth,
        maxWidth: secondaryWidth,
        maxHeight: secondaryMaxHeight,
      ),
    );
    final secondaryLeft = contentLeft + contentWidth - secondarySize.width;
    final secondaryTop = secondaryBottom - secondarySize.height;

    // Keep the progress bar vertically aligned on the same axis as the
    // right-side primary playback controls without clipping below bottomLine
    // when narrow covers fall back to stacked timecodes.
    final progressTop = min(
      bottomLine - progressSize.height,
      primaryTop + (primarySize.height - progressSize.height) / 2,
    );

    final stageAvailableHeight = max(
      0.0,
      progressTop - topPadding - coverToProgressGap,
    );
    final coverHeight = min(stageAvailableHeight, coverWidth * 3 / 4);
    final coverLeft = stageLeft + (stageCoverWidth - coverWidth) / 2;
    // Center in the detail viewport unless that would crowd the progress bar.
    final latestCoverTop = topPadding + (stageAvailableHeight - coverHeight);
    final coverTop = ((size.height - coverHeight) / 2).clamp(
      topPadding,
      latestCoverTop,
    );

    final detailsToPrimaryGap = compactHeight ? 8.0 : 16.0;
    final detailsTop = headingBottom;
    final detailsHeight = max(
      0.0,
      primaryTop - detailsTop - detailsToPrimaryGap,
    );

    final segmentsGap = compactHeight ? 8.0 : 14.0;
    final segmentsTop = topPadding + 44 + (compactHeight ? 8 : 0);
    final segmentsHeight = max(0.0, progressTop - segmentsTop - segmentsGap);

    layoutChild(
      _LandscapeDetailSlot.artwork,
      BoxConstraints.tight(Size(coverWidth, coverHeight)),
    );
    positionChild(_LandscapeDetailSlot.artwork, Offset(coverLeft, coverTop));
    positionChild(
      _LandscapeDetailSlot.progress,
      Offset(coverLeft, progressTop),
    );
    positionChild(
      _LandscapeDetailSlot.primaryTransport,
      Offset(primaryLeft, primaryTop),
    );
    positionChild(
      _LandscapeDetailSlot.secondaryTransport,
      Offset(secondaryLeft, secondaryTop),
    );

    // The collapsed controls sit below the subtitles. Only reserve the rail
    // while it extends into the subtitle viewport.
    final detailsWidth = secondaryTop >= detailsTop + detailsHeight
        ? max(0.0, contentLeft + contentWidth - detailsLeft)
        : rightWidth;
    layoutChild(
      _LandscapeDetailSlot.details,
      BoxConstraints.tight(Size(detailsWidth, detailsHeight)),
    );
    positionChild(
      _LandscapeDetailSlot.details,
      Offset(detailsLeft, detailsTop),
    );

    layoutChild(
      _LandscapeDetailSlot.segments,
      BoxConstraints.tight(Size(stageCoverWidth, segmentsHeight)),
    );
    positionChild(
      _LandscapeDetailSlot.segments,
      Offset(stageLeft, segmentsTop),
    );
  }

  @override
  bool shouldRelayout(_LandscapeDetailLayoutDelegate oldDelegate) =>
      phoneLandscape != oldDelegate.phoneLandscape ||
      compactLandscape != oldDelegate.compactLandscape ||
      topPadding != oldDelegate.topPadding ||
      bottomPadding != oldDelegate.bottomPadding ||
      estimatedProgressHeight != oldDelegate.estimatedProgressHeight;
}
