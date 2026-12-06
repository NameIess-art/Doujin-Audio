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
    this.landscapeCloseButton,
    this.landscapeCloseTop = 0,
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
  final Widget? landscapeCloseButton;
  final double landscapeCloseTop;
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
            closeTop: landscapeCloseTop,
          ),
          children: [
            if (landscapeCloseButton != null)
              LayoutId(
                id: _LandscapeDetailSlot.closeButton,
                child: landscapeCloseButton!,
              ),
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
              child: Align(
                alignment: Alignment.centerRight,
                heightFactor: 1,
                child: transport,
              ),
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
  closeButton,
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
    required this.closeTop,
  });

  final double topPadding;
  final double bottomPadding;
  final double closeTop;

  @override
  void performLayout(Size size) {
    final compactHeight = size.height < 520;
    const maxContentWidth = 1680.0;
    final contentWidth = min(size.width, maxContentWidth);
    final contentLeft = (size.width - contentWidth) / 2;
    final columnGap = (compactHeight || contentWidth < 680) ? 20.0 : 32.0;
    final deckGap = compactHeight ? 12.0 : 20.0;
    final progressToControlsGap = compactHeight ? 6.0 : 14.0;
    final minControlsGap = compactHeight ? 16.0 : 28.0;

    final progressSize = layoutChild(
      _LandscapeDetailSlot.progress,
      BoxConstraints.tightFor(width: contentWidth),
    );

    final idealPrimaryWidth = compactHeight ? 248.0 : 304.0;
    final minPrimaryWidth = compactHeight ? 220.0 : 256.0;
    final maxPrimaryWidth = max(0.0, contentWidth);
    final availableForPair = max(0.0, contentWidth - minControlsGap);
    final primaryWidth =
        (idealPrimaryWidth + playbackSecondaryControlsWidth <= availableForPair
                ? idealPrimaryWidth
                : min(
                    idealPrimaryWidth,
                    max(
                      minPrimaryWidth,
                      availableForPair - playbackSecondaryControlsWidth,
                    ),
                  ))
            .clamp(0.0, maxPrimaryWidth)
            .toDouble();
    final secondaryWidth = min(
      playbackSecondaryControlsWidth,
      max(0.0, contentWidth - primaryWidth - minControlsGap),
    );

    final primarySize = layoutChild(
      _LandscapeDetailSlot.primaryTransport,
      BoxConstraints.tightFor(width: primaryWidth),
    );
    final secondarySize = layoutChild(
      _LandscapeDetailSlot.secondaryTransport,
      BoxConstraints.tightFor(width: secondaryWidth),
    );

    final controlsRowHeight = max(primarySize.height, secondarySize.height);
    final controlsBottom = size.height - bottomPadding;
    final controlsTop = controlsBottom - controlsRowHeight;
    final primaryTop =
        controlsTop + (controlsRowHeight - primarySize.height) / 2;
    final secondaryTop =
        controlsTop + (controlsRowHeight - secondarySize.height) / 2;
    final progressTop =
        controlsTop - progressToControlsGap - progressSize.height;

    final secondaryLeft = contentLeft + contentWidth - secondarySize.width;
    final centeredPrimaryLeft = contentLeft + (contentWidth - primaryWidth) / 2;
    final canCenterPrimary =
        !compactHeight &&
        centeredPrimaryLeft >= contentLeft &&
        centeredPrimaryLeft + primaryWidth + minControlsGap <= secondaryLeft;
    final primaryLeft = canCenterPrimary ? centeredPrimaryLeft : contentLeft;

    final stageBottom = progressTop - deckGap;
    final stageAvailableHeight = max(0.0, stageBottom - topPadding);
    final closeSize = hasChild(_LandscapeDetailSlot.closeButton)
        ? layoutChild(
            _LandscapeDetailSlot.closeButton,
            BoxConstraints.loose(size),
          )
        : Size.zero;
    final closeGap = compactHeight ? 10.0 : 16.0;
    final minCoverLeft = closeSize.width > 0
        ? contentLeft + closeSize.width + (compactHeight ? 8.0 : 10.0)
        : contentLeft;
    double computeStageCoverWidth(double availableStageWidth) {
      final minRightWidth = compactHeight
          ? min(220.0, availableStageWidth * 0.34)
          : min(320.0, availableStageWidth * 0.30);
      final maxCoverWidthByRight = max(
        0.0,
        availableStageWidth - columnGap - minRightWidth,
      );
      return min(
        maxCoverWidthByRight,
        stageAvailableHeight * 4 / 3,
      ).floorToDouble();
    }

    // Prioritize the largest 4:3 cover that fits, keeping its left margin
    // unchanged unless a very compact viewport needs extra room to clear the
    // close button.
    final coverScale = compactHeight ? 0.90 : 0.82;
    var stageLeft = contentLeft;
    var stageCoverWidth = computeStageCoverWidth(contentWidth);
    var coverWidth = stageCoverWidth * coverScale;
    var coverLeft = stageLeft + (stageCoverWidth - coverWidth) / 2;
    if (coverLeft < minCoverLeft) {
      final shift = minCoverLeft - coverLeft;
      stageLeft = min(contentLeft + contentWidth, stageLeft + shift);
      stageCoverWidth = computeStageCoverWidth(
        max(0.0, contentLeft + contentWidth - stageLeft),
      );
      coverWidth = stageCoverWidth * coverScale;
      coverLeft = stageLeft + (stageCoverWidth - coverWidth) / 2;
    }
    final stageCoverHeight = stageCoverWidth * 3 / 4;
    final extraVertical = max(0.0, stageAvailableHeight - stageCoverHeight);
    final stageTop = topPadding + extraVertical * 0.46;

    // Give the cover balanced breathing room inside its left stage slot
    // without shrinking the title/subtitle column or the expanded console.
    final coverHeight = stageCoverHeight * coverScale;
    final coverTop = stageTop + (stageCoverHeight - coverHeight) / 2;

    final detailsLeft = stageLeft + stageCoverWidth + columnGap;
    final rightWidth = max(0.0, contentLeft + contentWidth - detailsLeft);

    final segmentsGap = compactHeight ? 8.0 : 16.0;
    final alignedSegmentsHeight = max(
      0.0,
      progressTop - stageTop - segmentsGap,
    );
    final segmentsTop =
        (alignedSegmentsHeight < 260 && stageTop - topPadding > 4)
        ? topPadding
        : stageTop;
    final segmentsHeight = max(0.0, progressTop - segmentsTop - segmentsGap);
    final segmentsLeft = closeSize.width > 0
        ? max(stageLeft, contentLeft + closeSize.width + closeGap)
        : stageLeft;
    final segmentsWidth = max(0.0, detailsLeft - columnGap - segmentsLeft);

    if (hasChild(_LandscapeDetailSlot.closeButton)) {
      positionChild(
        _LandscapeDetailSlot.closeButton,
        Offset(contentLeft, closeTop),
      );
    }
    layoutChild(
      _LandscapeDetailSlot.artwork,
      BoxConstraints.tight(Size(coverWidth, coverHeight)),
    );
    positionChild(_LandscapeDetailSlot.artwork, Offset(coverLeft, coverTop));
    positionChild(
      _LandscapeDetailSlot.progress,
      Offset(contentLeft, progressTop),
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
      BoxConstraints.tight(Size(rightWidth, stageCoverHeight)),
    );
    positionChild(_LandscapeDetailSlot.details, Offset(detailsLeft, stageTop));

    layoutChild(
      _LandscapeDetailSlot.segments,
      BoxConstraints.tight(Size(segmentsWidth, segmentsHeight)),
    );
    positionChild(
      _LandscapeDetailSlot.segments,
      Offset(segmentsLeft, segmentsTop),
    );
  }

  @override
  bool shouldRelayout(_LandscapeDetailLayoutDelegate oldDelegate) =>
      topPadding != oldDelegate.topPadding ||
      bottomPadding != oldDelegate.bottomPadding ||
      closeTop != oldDelegate.closeTop;
}
