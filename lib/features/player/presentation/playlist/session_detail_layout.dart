import '../../../../core/widgets/app_transitions.dart';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../app/presentation/element_action_menu.dart';
import '../../../../core/widgets/app_buttons.dart';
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
    required this.padding,
    required this.segmentPanelExpanded,
    required this.artwork,
    this.statusIndicators,
    required this.isVideo,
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
  });

  final bool isLandscape;
  final EdgeInsets padding;
  final bool segmentPanelExpanded;
  final Widget artwork;
  final Widget? statusIndicators;
  final bool isVideo;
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final compactLandscape =
        isLandscape && MediaQuery.sizeOf(context).height < 520;
    final titleOverArtwork =
        !segmentPanelExpanded && (!isLandscape || (isVideo && !isAndroid));
    final roomyLandscapeHeading =
        isLandscape && !titleOverArtwork && !compactLandscape;
    final heading = IgnorePointer(
      ignoring: !showCoverOverlays,
      child: AnimatedOpacity(
        key: const ValueKey('session_detail_title_fade'),
        opacity: showCoverOverlays ? 1 : 0,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : kAppFadeDuration,
        curve: kAppFadeCurve,
        child: Container(
          padding: isLandscape && !titleOverArtwork
              ? EdgeInsets.fromLTRB(
                  landscapeDetailTextInset,
                  0,
                  0,
                  compactLandscape ? 6 : 12,
                )
              : titleOverArtwork
              ? const EdgeInsets.fromLTRB(16, 28, 16, 12)
              : const EdgeInsets.fromLTRB(20, 50, 20, 4),
          decoration: titleOverArtwork
              ? const BoxDecoration(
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
                )
              : null,
          child: Column(
            key: ValueKey('session_detail_heading_$sessionId'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: MarqueeText(
                      key: ValueKey('title_marquee_$sessionId'),
                      text: title,
                      animateOnAndroid: true,
                      edgePadding: 0,
                      pauseDuration: const Duration(seconds: 1),
                      style:
                          (roomyLandscapeHeading
                                  ? Theme.of(context).textTheme.titleLarge
                                        ?.copyWith(fontSize: 20, height: 1.25)
                                  : Theme.of(context).textTheme.titleMedium)
                              ?.copyWith(
                                color: titleOverArtwork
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
                  if (statusIndicators != null)
                    IconTheme.merge(
                      data: IconThemeData(
                        color: titleOverArtwork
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
              SizedBox(height: roomyLandscapeHeading ? 6 : 4),
              _buildCredits(
                context,
                (roomyLandscapeHeading
                        ? Theme.of(
                            context,
                          ).textTheme.bodyMedium?.copyWith(fontSize: 13)
                        : Theme.of(context).textTheme.bodySmall)
                    ?.copyWith(
                      color: titleOverArtwork
                          ? Colors.white.withValues(alpha: 0.8)
                          : sessionDetailForeground(
                              cs,
                              SessionDetailForegroundLevel.muted,
                              darkFallback: cs.onSurface.withValues(
                                alpha: 0.65,
                              ),
                            ),
                    ),
              ),
            ],
          ),
        ),
      ),
    );
    final artworkWithHeading = Stack(
      fit: StackFit.expand,
      children: [
        artwork,
        if (titleOverArtwork)
          Positioned(left: 0, right: 0, bottom: 0, child: heading),
      ],
    );
    if (isLandscape) {
      return Padding(
        padding: EdgeInsets.only(left: padding.left, right: padding.right),
        child: CustomMultiChildLayout(
          key: const ValueKey('session_detail_landscape_layout'),
          delegate: _LandscapeDetailLayoutDelegate(
            topPadding: padding.top,
            bottomPadding: padding.bottom,
            estimatedProgressHeight: SessionProgressBar.preferredHeight(
              context,
              inlineTimecodes: true,
              compactSeekTarget: true,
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
                      borderRadius: BorderRadius.circular(16),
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
              child: Column(
                key: const ValueKey('session_detail_right_column'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!titleOverArtwork) heading,
                  Expanded(child: RepaintBoundary(child: subtitle)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        const coverHorizontalInset = 16.0;
        const secondaryTopPadding = 8.0;
        const minSubtitleHeight = 56.0;
        const expandedHeadingReserve = 114.0;
        const panelTopGap = 8.0;
        final coverHorizontalMargin = segmentPanelExpanded
            ? 0.0
            : coverHorizontalInset;
        final progressHeight = SessionProgressBar.preferredHeight(context);
        final fixedControlsHeight =
            progressHeight +
            PrimaryPlaybackControls.portraitHeight +
            secondaryTopPadding +
            PlaybackSecondaryControlSurface.height;
        final expandedCoverHeight = min(
          max(0.0, (constraints.maxWidth - coverHorizontalInset * 2) * 3 / 4),
          max(
            0.0,
            constraints.maxHeight -
                padding.vertical -
                fixedControlsHeight -
                minSubtitleHeight,
          ),
        );
        final coverHeight = segmentPanelExpanded ? 0.0 : expandedCoverHeight;

        return Padding(
          padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedContainer(
                duration: disableAnimations
                    ? Duration.zero
                    : kAppMotionStandard,
                curve: segmentPanelExpanded
                    ? kAppSpringCurve
                    : Curves.easeOutCubic,
                margin: EdgeInsets.symmetric(horizontal: coverHorizontalMargin),
                height: coverHeight,
                width: double.infinity,
                child: IgnorePointer(
                  ignoring: segmentPanelExpanded,
                  child: ExcludeFocus(
                    excluding: segmentPanelExpanded,
                    child: ExcludeSemantics(
                      excluding: segmentPanelExpanded,
                      child: AnimatedOpacity(
                        opacity: segmentPanelExpanded ? 0 : 1,
                        duration: disableAnimations
                            ? Duration.zero
                            : kAppMotionStandard,
                        curve: kAppFadeCurve,
                        child: CoverArtworkFrame(
                          borderRadius: BorderRadius.circular(16),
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
              if (!titleOverArtwork) heading,
              Expanded(child: RepaintBoundary(child: subtitle)),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: padding.left),
                child: RepaintBoundary(child: progress),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: padding.left),
                child: transport,
              ),
              AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : kAppMotionStandard,
                switchInCurve: kAppSpringCurve,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  return SizeTransition(
                    sizeFactor: animation,
                    axisAlignment: -1.0,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0.0, 0.2),
                        end: Offset.zero,
                      ).animate(animation),
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                  );
                },
                child: segmentPanelExpanded
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(
                          16,
                          panelTopGap,
                          16,
                          0,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: max(
                              200.0,
                              min(
                                460.0,
                                constraints.maxHeight -
                                    padding.vertical -
                                    coverHeight -
                                    progressHeight -
                                    PrimaryPlaybackControls.portraitHeight -
                                    expandedHeadingReserve -
                                    minSubtitleHeight -
                                    panelTopGap,
                              ),
                            ),
                          ),
                          child: segmentPanelBuilder(
                            const ValueKey('segments'),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey('segments_closed')),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCredits(BuildContext context, TextStyle? style) {
    final circle = circleName.trim();
    final voices = voiceActors
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .toList(growable: false);
    Widget credit(String value, String key) {
      if (value.isEmpty) return Text('--', style: style);
      final onCopy = onCopyCredit;
      if (onCopy == null) return Text(value, style: style);
      return ElementActionMenu(
        key: ValueKey(key),
        value: value,
        onCopy: () => onCopy(value),
        child: AppTextLink(
          onTap: () => onCopy(value),
          label: value,
          style: style,
          padding: const EdgeInsets.symmetric(vertical: 4),
        ),
      );
    }

    return HorizontalEdgeFadeScroll(
      key: ValueKey('session_detail_credits_$sessionId'),
      builder: (controller) => SingleChildScrollView(
        controller: controller,
        scrollDirection: Axis.horizontal,
        child: Material(
          type: MaterialType.transparency,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              credit(circle, 'session_detail_circle_$sessionId'),
              Text(' / ', style: style),
              if (voices.isEmpty) Text('--', style: style),
              for (var index = 0; index < voices.length; index++) ...[
                if (index > 0) Text('、', style: style),
                credit(
                  voices[index],
                  'session_detail_voice_${sessionId}_$index',
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum _LandscapeDetailSlot {
  artwork,
  progress,
  primaryTransport,
  secondaryTransport,
  segments,
  details,
}

class _LandscapeDetailLayoutDelegate extends MultiChildLayoutDelegate {
  _LandscapeDetailLayoutDelegate({
    required this.topPadding,
    required this.bottomPadding,
    required this.estimatedProgressHeight,
  });

  final double topPadding;
  final double bottomPadding;
  final double estimatedProgressHeight;

  @override
  void performLayout(Size size) {
    final compactHeight = size.height < 520;
    const maxContentWidth = 1680.0;
    final contentWidth = min(size.width, maxContentWidth);
    final contentLeft = (size.width - contentWidth) / 2;
    final bottomLine = max(topPadding, size.height - bottomPadding);

    // 1. Reserve the bottom-right vertical secondary controls column width,
    //    then lay out the main two-column stage to its left:
    //    Left  = cover (or expanded console panel) + progress bar below it.
    //    Right = title/credits + subtitles + primary playback controls below.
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
    final minRightWidth = compactHeight
        ? min(max(idealPrimaryWidth, mainWidth * 0.38), mainWidth * 0.50)
        : min(max(idealPrimaryWidth, mainWidth * 0.34), mainWidth * 0.44);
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

    final progressSize = layoutChild(
      _LandscapeDetailSlot.progress,
      BoxConstraints.tightFor(width: stageCoverWidth),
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

    // 2. Anchor the vertical secondary capsule so its collapsed orb (and the
    //    bottom toggle button when expanded) stays vertically centered on the
    //    same horizontal axis as the play button and progress bar.
    final secondaryBottom = min(
      bottomLine,
      primaryCenterY + PlaybackSecondaryControlSurface.height / 2,
    );
    final secondaryMaxHeight = min(
      playbackSecondaryControlsVerticalHeight,
      max(0.0, secondaryBottom - topPadding),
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
    // right-side primary playback controls.
    final progressTop =
        primaryTop + (primarySize.height - progressSize.height) / 2;

    final stageAvailableHeight = max(
      0.0,
      progressTop - topPadding - coverToProgressGap,
    );
    final stageCoverHeight = min(stageAvailableHeight, stageCoverWidth * 3 / 4);
    final stageTop =
        topPadding + max(0.0, stageAvailableHeight - stageCoverHeight) * 0.46;

    // Give the cover generous breathing room around all four sides inside its
    // left stage slot without shrinking the progress bar or expanded console.
    final coverScale = compactHeight ? 0.84 : 0.76;
    final coverWidth = stageCoverWidth * coverScale;
    final coverHeight = stageCoverHeight * coverScale;
    final coverLeft = stageLeft + (stageCoverWidth - coverWidth) / 2;
    final coverTop = stageTop + (stageCoverHeight - coverHeight) / 2;

    final detailsToPrimaryGap = compactHeight ? 8.0 : 16.0;
    final detailsTop = topPadding;
    final detailsHeight = max(
      0.0,
      primaryTop - detailsTop - detailsToPrimaryGap,
    );

    final segmentsGap = compactHeight ? 8.0 : 14.0;
    final segmentsTop = topPadding;
    final segmentsHeight = max(0.0, progressTop - segmentsTop - segmentsGap);

    layoutChild(
      _LandscapeDetailSlot.artwork,
      BoxConstraints.tight(Size(coverWidth, coverHeight)),
    );
    positionChild(_LandscapeDetailSlot.artwork, Offset(coverLeft, coverTop));
    positionChild(
      _LandscapeDetailSlot.progress,
      Offset(stageLeft, progressTop),
    );
    positionChild(
      _LandscapeDetailSlot.primaryTransport,
      Offset(primaryLeft, primaryTop),
    );
    positionChild(
      _LandscapeDetailSlot.secondaryTransport,
      Offset(secondaryLeft, secondaryTop),
    );

    layoutChild(
      _LandscapeDetailSlot.details,
      BoxConstraints.tight(Size(rightWidth, detailsHeight)),
    );
    positionChild(_LandscapeDetailSlot.details, Offset(detailsLeft, detailsTop));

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
      topPadding != oldDelegate.topPadding ||
      bottomPadding != oldDelegate.bottomPadding ||
      estimatedProgressHeight != oldDelegate.estimatedProgressHeight;
}
