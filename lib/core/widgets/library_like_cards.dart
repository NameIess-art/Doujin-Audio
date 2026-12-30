import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'app_buttons.dart';
import 'app_tap_highlight.dart';
import 'interaction_effects.dart';
import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../ui/color_contrast.dart';
import '../media/audio_detail.dart' show WorkListenStatus;
import '../media/time_text_formatters.dart';
import '../translation/text_translation_service.dart';
import '../ui/visual_settings_providers.dart' show WorkLibraryDisplayMode;
import 'async_cover_image.dart';
import 'marquee_text.dart';
import 'rj_code_text.dart';
import 'scroll_activity_gate.dart';
import 'search_highlight.dart';
import 'shimmer_loading.dart';
import 'sliver_masonry_grid.dart';
import 'page_translation_scope.dart';

const _libraryLikeInfoLineHeight = LibraryLikeCardMetrics.contentHeight / 5;

const double kResponsiveLibraryCardMinWidth = 350;
const double kResponsiveLibraryGridMinWidth = 192;
const double kResponsiveLibraryCardSpacing = 8;
const int kMaxResponsiveLibraryCardColumns = 4;
const int kMaxResponsiveLibraryGridColumns = 7;
const String kLibraryLikeTagSeparator = '   ';

int responsiveLibraryCardColumnCount(double availableWidth) {
  if (!availableWidth.isFinite || availableWidth <= 0) return 1;
  final count =
      ((availableWidth + kResponsiveLibraryCardSpacing) /
              (kResponsiveLibraryCardMinWidth + kResponsiveLibraryCardSpacing))
          .floor();
  return count.clamp(1, kMaxResponsiveLibraryCardColumns);
}

int responsiveLibraryGridColumnCount(double availableWidth) {
  if (!availableWidth.isFinite || availableWidth <= 0) return 2;
  final count = (availableWidth / kResponsiveLibraryGridMinWidth).floor();
  return count.clamp(2, kMaxResponsiveLibraryGridColumns);
}

double responsiveLibraryGridCardWidth(
  double availableWidth, {
  required int columnCount,
  double horizontalPadding = LibraryLikeCardMetrics.listHorizontalPadding * 2,
}) {
  final usableWidth = math.max(0.0, availableWidth - horizontalPadding);
  return columnCount <= 0 ? usableWidth : usableWidth / columnCount;
}

@immutable
class ResponsiveLibraryCardGridMetrics {
  const ResponsiveLibraryCardGridMetrics({
    required this.columns,
    required this.gridContentWidth,
    required this.listTagLineMaxWidth,
  });

  factory ResponsiveLibraryCardGridMetrics.resolve(
    double availableWidth, {
    required bool isGridMode,
  }) {
    final innerWidth = math.max(
      0.0,
      availableWidth - LibraryLikeCardMetrics.listHorizontalPadding * 2,
    );
    final columns = isGridMode
        ? responsiveLibraryGridColumnCount(innerWidth)
        : responsiveLibraryCardColumnCount(innerWidth);
    final gridContentWidth = isGridMode
        ? math.max(
            1.0,
            responsiveLibraryGridCardWidth(
                  availableWidth,
                  columnCount: columns,
                ) -
                LibraryLikeCardMetrics.coverDistance * 2,
          )
        : null;
    final listTagLineMaxWidth = isGridMode
        ? null
        : LibraryLikeCardMetrics.listTagLineMaxWidth(
            availableWidth,
            columnCount: columns,
          );
    return ResponsiveLibraryCardGridMetrics(
      columns: columns,
      gridContentWidth: gridContentWidth,
      listTagLineMaxWidth: listTagLineMaxWidth,
    );
  }

  final int columns;
  final double? gridContentWidth;
  final double? listTagLineMaxWidth;
}

Widget buildResponsiveLibraryCardsSliver({
  Key? masonryKey,
  required bool isGridMode,
  required ResponsiveLibraryCardGridMetrics metrics,
  required int itemCount,
  required Widget Function(BuildContext context, int index) itemBuilder,
  Object? layoutKey,
  ChildIndexGetter? findChildIndexCallback,
  bool wrapMultiColumnWithRepaintBoundary = true,
  bool useVariableHeightSingleColumnList = false,
  bool addAutomaticKeepAlives = false,
}) {
  if (isGridMode) {
    return SliverMasonryGrid.builder(
      key: masonryKey,
      crossAxisCount: metrics.columns,
      layoutKey: layoutKey,
      estimatedItemExtent: LibraryLikeCardMetrics.estimatedGridTileExtent(
        metrics.gridContentWidth!,
      ),
      addAutomaticKeepAlives: addAutomaticKeepAlives,
      findChildIndexCallback: findChildIndexCallback,
      itemCount: itemCount,
      itemBuilder: itemBuilder,
    );
  }
  final columns = metrics.columns;
  if (columns <= 1 && useVariableHeightSingleColumnList) {
    return SliverList.builder(
      addAutomaticKeepAlives: addAutomaticKeepAlives,
      findChildIndexCallback: findChildIndexCallback,
      itemCount: itemCount,
      itemBuilder: itemBuilder,
    );
  }
  final rowCount = columns <= 1 ? itemCount : (itemCount / columns).ceil();
  return SliverFixedExtentList.builder(
    itemExtent: LibraryLikeCardMetrics.rootTileHeight,
    addAutomaticKeepAlives: addAutomaticKeepAlives,
    addRepaintBoundaries: columns <= 1 || !wrapMultiColumnWithRepaintBoundary,
    findChildIndexCallback: columns <= 1 ? findChildIndexCallback : null,
    itemCount: rowCount,
    itemBuilder: (context, rowIndex) {
      if (columns <= 1) return itemBuilder(context, rowIndex);
      final start = rowIndex * columns;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var col = 0; col < columns; col++) ...[
            if (col > 0) const SizedBox(width: kResponsiveLibraryCardSpacing),
            Expanded(
              child: start + col < itemCount
                  ? (wrapMultiColumnWithRepaintBoundary
                        ? RepaintBoundary(
                            child: itemBuilder(context, start + col),
                          )
                        : itemBuilder(context, start + col))
                  : const SizedBox.shrink(),
            ),
          ],
        ],
      );
    },
  );
}

class LibraryLikeCardMetrics {
  const LibraryLikeCardMetrics._();

  static const double coverHeight = 90;
  static const double contentHeight = coverHeight;
  static const double rootTileHeight = contentHeight + coverDistance * 2;
  static const double coverAspectRatio = kStandardCoverAspectRatio;
  static const double coverRadius = AppRadius.small;
  static const double coverDistance = AppSpacing.xxs;
  static const double cardRadius = coverRadius + coverDistance;
  static const double listHorizontalPadding = AppSpacing.sm;
  static const EdgeInsets rootTilePadding = EdgeInsets.symmetric(
    horizontal: coverDistance,
  );

  static double cardRadiusOf(BuildContext context) =>
      AppDesignTokens.of(context).radiusCard;

  static double coverRadiusOf(BuildContext context) =>
      AppDesignTokens.of(context).coverRadius;

  static RoundedRectangleBorder cardShapeOf(BuildContext context) =>
      RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadiusOf(context)),
      );

  static double estimatedGridTileExtent(double coverWidth) =>
      coverWidth / coverAspectRatio + 148;

  static const RoundedRectangleBorder cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(cardRadius)),
  );

  /// Conservative upper bound for a single-line tag/actor row inside a list
  /// card, including a +16px safety margin so exact truncation still happens
  /// during [_RenderInlineElementSequenceRow.performLayout].
  static double listTagLineMaxWidth(
    double availableWidth, {
    required int columnCount,
  }) {
    final innerWidth = math.max(
      0.0,
      availableWidth - listHorizontalPadding * 2,
    );
    final cols = columnCount < 1 ? 1 : columnCount;
    final cardWidth =
        (innerWidth - (cols - 1) * kResponsiveLibraryCardSpacing) / cols;
    return math.max(
      0.0,
      cardWidth -
          coverDistance * 2 -
          coverHeight * coverAspectRatio -
          AppSpacing.xs -
          11 -
          AppSpacing.xs +
          16,
    );
  }
}

enum WorkSourceRibbonTone { primary, tertiary, primaryContainer }

class WorkSourceRibbon extends StatelessWidget {
  const WorkSourceRibbon({
    super.key,
    required this.label,
    this.tone = WorkSourceRibbonTone.primary,
  });

  final WorkSourceRibbonTone tone;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (background, foreground) = switch (tone) {
      WorkSourceRibbonTone.primary => (colors.primary, colors.onPrimary),
      WorkSourceRibbonTone.tertiary => (colors.tertiary, colors.onTertiary),
      WorkSourceRibbonTone.primaryContainer => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
    };
    return Positioned(
      top: 0,
      right: 0,
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: BorderRadius.only(
            topRight: Radius.circular(
              LibraryLikeCardMetrics.coverRadiusOf(context),
            ),
          ),
          child: SizedBox.square(
            dimension: 60,
            child: Stack(
              children: [
                Positioned(
                  top: 15,
                  right: -21,
                  width: 90,
                  height: 18,
                  child: Transform.rotate(
                    angle: math.pi / 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: background,
                        boxShadow: [
                          BoxShadow(
                            color: colors.shadow.withValues(alpha: 0.35),
                            blurRadius: 3,
                            offset: const Offset(0, 1.5),
                          ),
                        ],
                      ),
                      child: Center(
                        child: SizedBox(
                          width: 48,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              label,
                              style: TextStyle(
                                color: foreground,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LibraryLikeSkeletonCard extends StatelessWidget {
  const LibraryLikeSkeletonCard({super.key, this.animate = true});

  final bool animate;

  @override
  Widget build(BuildContext context) {
    const coverWidth =
        LibraryLikeCardMetrics.coverHeight *
        LibraryLikeCardMetrics.coverAspectRatio;
    final content = Padding(
      padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
      child: SizedBox(
        height: LibraryLikeCardMetrics.contentHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ShimmerContainer(
              width: coverWidth,
              height: LibraryLikeCardMetrics.coverHeight,
              borderRadius: LibraryLikeCardMetrics.coverRadiusOf(context),
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const _SkeletonInfoLine(textWidth: double.infinity),
                  const _SkeletonInfoLine(icon: true, textWidth: 110),
                  const _SkeletonInfoLine(icon: true, textWidth: 140),
                  const _SkeletonInfoLine(icon: true, textWidth: 160),
                  SizedBox(
                    height: _libraryLikeInfoLineHeight,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: ShimmerContainer(
                        width: 140,
                        height: 9,
                        borderRadius: AppDesignTokens.of(context).radiusMicro,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!animate) return content;
    return Card(
      margin: EdgeInsets.zero,
      shape: LibraryLikeCardMetrics.cardShapeOf(context),
      color: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      child: ShimmerLoader(child: content),
    );
  }
}

class _SkeletonInfoLine extends StatelessWidget {
  const _SkeletonInfoLine({required this.textWidth, this.icon = false});

  final double textWidth;
  final bool icon;

  @override
  Widget build(BuildContext context) {
    final microRadius = AppDesignTokens.of(context).radiusMicro;
    return SizedBox(
      height: _libraryLikeInfoLineHeight,
      child: Row(
        children: [
          if (icon) ...[
            ShimmerContainer(width: 11, height: 11, borderRadius: microRadius),
            const SizedBox(width: AppSpacing.xs),
          ],
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ShimmerContainer(
                width: textWidth,
                height: 11,
                borderRadius: microRadius,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class LibrarySkeletonListView extends StatelessWidget {
  const LibrarySkeletonListView({
    super.key,
    required this.topInset,
    required this.bottomInset,
    this.itemCount = 5,
    this.displayMode = WorkLibraryDisplayMode.list,
  });

  final double topInset;
  final double bottomInset;
  final int itemCount;
  final WorkLibraryDisplayMode displayMode;

  @override
  Widget build(BuildContext context) {
    if (displayMode == WorkLibraryDisplayMode.grid) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = math.max(
            0.0,
            constraints.maxWidth -
                LibraryLikeCardMetrics.listHorizontalPadding * 2,
          );
          final columnCount = responsiveLibraryGridColumnCount(innerWidth);
          final cardWidth = responsiveLibraryGridCardWidth(
            constraints.maxWidth,
            columnCount: columnCount,
          );
          final estimatedHeight =
              cardWidth / LibraryLikeCardMetrics.coverAspectRatio + 132;
          final contentHeight = math.max(0.0, constraints.maxHeight - topInset);
          final rows = math.max(2, (contentHeight / estimatedHeight).ceil());
          final totalItems = math.max(itemCount, rows * columnCount);
          return ExcludeSemantics(
            child: ShimmerLoader(
              child: CustomScrollView(
                primary: false,
                physics: const NeverScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      LibraryLikeCardMetrics.listHorizontalPadding,
                      topInset,
                      LibraryLikeCardMetrics.listHorizontalPadding,
                      bottomInset,
                    ),
                    sliver: SliverMasonryGrid.builder(
                      crossAxisCount: columnCount,
                      addAutomaticKeepAlives: false,
                      addRepaintBoundaries: false,
                      addSemanticIndexes: false,
                      itemCount: totalItems,
                      itemBuilder: (context, index) => _LibraryGridSkeletonCard(
                        tagLineCount: 2 + (index % 3),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final innerWidth = math.max(
          0.0,
          constraints.maxWidth -
              LibraryLikeCardMetrics.listHorizontalPadding * 2,
        );
        final columnCount = responsiveLibraryCardColumnCount(innerWidth);
        final contentHeight = math.max(
          0.0,
          // Loading rows also cover the reserved space behind the bottom dock.
          constraints.maxHeight - topInset,
        );
        final rowCount = math.max(
          itemCount,
          (contentHeight / LibraryLikeCardMetrics.rootTileHeight).ceil(),
        );
        return ExcludeSemantics(
          // Loading cards are decorative and share one animation layer for
          // the viewport. Transition placeholders mute it through TickerMode.
          child: ShimmerLoader(
            child: ListView.builder(
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              itemExtent: LibraryLikeCardMetrics.rootTileHeight,
              cacheExtent: 0,
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              addSemanticIndexes: false,
              padding: EdgeInsets.fromLTRB(
                LibraryLikeCardMetrics.listHorizontalPadding,
                topInset,
                LibraryLikeCardMetrics.listHorizontalPadding,
                bottomInset,
              ),
              itemCount: rowCount,
              itemBuilder: (context, rowIndex) => columnCount <= 1
                  ? const LibraryLikeSkeletonCard(animate: false)
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (
                          var column = 0;
                          column < columnCount;
                          column++
                        ) ...[
                          if (column > 0)
                            const SizedBox(
                              width: kResponsiveLibraryCardSpacing,
                            ),
                          const Expanded(
                            child: LibraryLikeSkeletonCard(animate: false),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _LibraryGridSkeletonCard extends StatelessWidget {
  const _LibraryGridSkeletonCard({required this.tagLineCount});

  final int tagLineCount;

  @override
  Widget build(BuildContext context) {
    final microRadius = AppDesignTokens.of(context).radiusMicro;
    return Padding(
      padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: LibraryLikeCardMetrics.coverAspectRatio,
            child: ShimmerContainer(
              width: double.infinity,
              height: double.infinity,
              borderRadius: LibraryLikeCardMetrics.coverRadiusOf(context),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          ShimmerContainer(
            width: double.infinity,
            height: 13,
            borderRadius: microRadius,
          ),
          const SizedBox(height: AppSpacing.xxs),
          Align(
            alignment: Alignment.centerLeft,
            child: ShimmerContainer(
              width: 110,
              height: 13,
              borderRadius: microRadius,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              ShimmerContainer(
                width: 11,
                height: 11,
                borderRadius: microRadius,
              ),
              const SizedBox(width: AppSpacing.tight),
              Expanded(
                child: ShimmerContainer(
                  width: double.infinity,
                  height: 10,
                  borderRadius: microRadius,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              ShimmerContainer(
                width: 58,
                height: 10,
                borderRadius: microRadius,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.tight),
          Row(
            children: [
              ShimmerContainer(
                width: 11,
                height: 11,
                borderRadius: microRadius,
              ),
              const SizedBox(width: AppSpacing.tight),
              ShimmerContainer(
                width: 96,
                height: 10,
                borderRadius: microRadius,
              ),
            ],
          ),
          for (var i = 0; i < tagLineCount; i++) ...[
            const SizedBox(height: AppSpacing.xxs),
            Row(
              children: [
                SizedBox(
                  width: 11,
                  height: 11,
                  child: i == 0
                      ? ShimmerContainer(
                          width: 11,
                          height: 11,
                          borderRadius: microRadius,
                        )
                      : null,
                ),
                const SizedBox(width: AppSpacing.tight),
                ShimmerContainer(
                  width: i.isEven ? 116 : 84,
                  height: 10,
                  borderRadius: microRadius,
                ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              ShimmerContainer(
                width: 40,
                height: 10,
                borderRadius: microRadius,
              ),
              const Spacer(),
              ShimmerContainer(
                width: 64,
                height: 10,
                borderRadius: microRadius,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum LibraryLikeElementKind { other, tag, voiceActor, circle }

typedef LibraryLikeElementBuilder =
    Widget Function(String value, Widget child, {LibraryLikeElementKind kind});
typedef _LibraryLikeElement = ({String text, String value});

class LibraryLikeInfoLineData {
  const LibraryLikeInfoLineData(
    this.label,
    this.text, {
    required this.icon,
    this.isSecondary = false,
    this.highlightAccent = false,
    this.trailingText = '',
    this.elements = const [],
    this.separator = '',
    this.elementKind = LibraryLikeElementKind.other,
  });

  final String label;
  final String text;
  final IconData icon;
  final bool isSecondary;
  final bool highlightAccent;
  final String trailingText;
  final List<({String text, String value})> elements;
  final String separator;
  final LibraryLikeElementKind elementKind;
}

class LibraryLikeInfoMetadata {
  const LibraryLikeInfoMetadata({
    this.voiceActors = const <String>[],
    this.circleName = '',
    this.workCode = '',
    this.tags = const <String>[],
    this.releaseDate,
    this.rating,
    this.userRating,
    this.hasReviewNote = false,
    this.duration,
  });

  final List<String> voiceActors;
  final String circleName;
  final String workCode;
  final List<String> tags;
  final DateTime? releaseDate;
  final double? rating;
  final int? userRating;
  final bool hasReviewNote;
  final Duration? duration;
}

String _defaultListSeparator(BuildContext? context) {
  final language = context == null
      ? null
      : Localizations.maybeLocaleOf(context)?.languageCode;
  return switch (language) {
    'en' => ', ',
    'ja' => '\u3001',
    _ => '\uFF0C',
  };
}

List<LibraryLikeInfoLineData> buildLibraryLikeInfoLines({
  BuildContext? context,
  required LibraryLikeInfoMetadata metadata,
  required String voiceActorLabel,
  required String circleLabel,
  required String tagsLabel,
  required String releaseDateLabel,
  required String ratingLabel,
  String? userRatingLabel,
  String? reviewNoteLabel,
  String? durationLabel,
  String? listSeparator,
  String tagSeparator = kLibraryLikeTagSeparator,
  String Function(String)? translateTag,
}) {
  final result = <LibraryLikeInfoLineData>[];
  if (metadata.voiceActors.isNotEmpty) {
    listSeparator ??= _defaultListSeparator(context);
    final actors = _normalizeLibraryLikeList(metadata.voiceActors);
    result.add(
      LibraryLikeInfoLineData(
        voiceActorLabel,
        actors.join(listSeparator),
        icon: Icons.record_voice_over_rounded,
        elements: [for (final actor in actors) (text: actor, value: actor)],
        separator: listSeparator,
        elementKind: LibraryLikeElementKind.voiceActor,
      ),
    );
  }
  final circle = metadata.circleName.trim();
  final workCode = metadata.workCode.trim();
  if (circle.isNotEmpty || workCode.isNotEmpty) {
    result.add(
      LibraryLikeInfoLineData(
        circleLabel,
        circle,
        icon: Icons.storefront_rounded,
        trailingText: workCode,
        elementKind: LibraryLikeElementKind.circle,
      ),
    );
  }
  if (metadata.tags.isNotEmpty) {
    final tags = _libraryLikeTagElements(metadata.tags, translateTag);
    result.add(
      LibraryLikeInfoLineData(
        tagsLabel,
        tags.map((tag) => tag.text).join(tagSeparator),
        icon: Icons.local_offer_rounded,
        elements: tags,
        separator: tagSeparator,
        elementKind: LibraryLikeElementKind.tag,
      ),
    );
  }
  final releaseDate = formatLibraryLikeDate(metadata.releaseDate);
  final rating = formatLibraryLikeRating(metadata.rating);
  final duration = metadata.duration;
  if (duration != null && duration > Duration.zero) {
    result.add(
      LibraryLikeInfoLineData(
        durationLabel ?? '',
        formatDurationCompact(duration),
        icon: Icons.schedule_rounded,
        isSecondary: true,
      ),
    );
  }
  if (releaseDate.isNotEmpty) {
    result.add(
      LibraryLikeInfoLineData(
        releaseDateLabel,
        releaseDate,
        icon: Icons.calendar_today_rounded,
        isSecondary: true,
      ),
    );
  }
  if (rating.isNotEmpty) {
    result.add(
      LibraryLikeInfoLineData(
        ratingLabel,
        rating,
        icon: Icons.star_rounded,
        isSecondary: true,
      ),
    );
  }
  if (metadata.userRating != null &&
      metadata.userRating! >= 1 &&
      metadata.userRating! <= 5) {
    result.add(
      LibraryLikeInfoLineData(
        userRatingLabel ?? ratingLabel,
        '${metadata.userRating}',
        icon: Icons.star_rounded,
        isSecondary: true,
        highlightAccent: true,
      ),
    );
  }
  if (metadata.hasReviewNote) {
    result.add(
      LibraryLikeInfoLineData(
        reviewNoteLabel ?? '',
        '',
        icon: Icons.notes_rounded,
        isSecondary: true,
        highlightAccent: true,
      ),
    );
  }
  return result;
}

String formatLibraryLikeDate(DateTime? value) {
  if (value == null) return '';
  return formatDateYmd(value);
}

String formatLibraryLikeRating(double? value) {
  if (value == null || value <= 0) return '';
  return value.toStringAsFixed(value.truncateToDouble() == value ? 0 : 1);
}

List<String> _normalizeLibraryLikeList(Iterable<String> values) {
  final seen = <String>{};
  final result = <String>[];
  for (final value in values) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || !seen.add(trimmed)) continue;
    result.add(trimmed);
  }
  return result;
}

List<_LibraryLikeElement> _libraryLikeTagElements(
  List<String> values,
  String Function(String)? translate,
) {
  final seen = <String>{};
  final result = <_LibraryLikeElement>[];
  for (final value in values) {
    final translated = (translate?.call(value) ?? value).trim();
    if (translated.isEmpty || !seen.add(translated)) continue;
    final original = value.trim();
    result.add((
      text: translated.startsWith('#') ? translated : '#$translated',
      value: original.startsWith('#') ? original.substring(1) : original,
    ));
  }
  return result;
}

/// Shares card-level theme and text environment so scrolling metadata elements
/// avoid redundant `Theme.of`, `DefaultTextStyle.of`, `MediaQuery`, and
/// `Directionality` dependency registrations on every tag and badge.
Color resolveWorkListenStatusDotColor(
  WorkListenStatus status, {
  required ColorScheme colorScheme,
  required AppDesignTokens tokens,
}) {
  final accent = switch (status) {
    WorkListenStatus.marked => tokens.warning,
    WorkListenStatus.listening => colorScheme.primary,
    WorkListenStatus.listened => tokens.success,
    WorkListenStatus.replay => colorScheme.tertiary,
    WorkListenStatus.postponed => colorScheme.onSurfaceVariant,
  };
  return appReadableAccentColor(accent, Colors.black);
}

class WorkCardThemeScope extends InheritedWidget {
  WorkCardThemeScope({
    super.key,
    required this.platform,
    required this.colorScheme,
    required this.borderRadius,
    required this.textDirection,
    this.defaultStyle,
    this.textScaler,
    this.locale,
    this.theme,
    this.listTagLineMaxWidth,
    required super.child,
  }) : _cachedTextContext =
           defaultStyle != null && textScaler != null && theme != null
           ? _CardTextContext(
               defaultStyle: defaultStyle,
               textDirection: textDirection,
               textScaler: textScaler,
               locale: locale,
               theme: theme,
               borderRadius: borderRadius,
               listTagLineMaxWidth: listTagLineMaxWidth,
             )
           : null;

  factory WorkCardThemeScope.provide(
    BuildContext context, {
    Key? key,
    double? listTagLineMaxWidth,
    required Widget child,
  }) {
    final theme = Theme.of(context);
    final radius = AppDesignTokens.of(context).radiusSmall;
    return WorkCardThemeScope(
      key: key,
      platform: theme.platform,
      colorScheme: theme.colorScheme,
      borderRadius: radius,
      textDirection: Directionality.of(context),
      defaultStyle: DefaultTextStyle.of(context).style,
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      theme: theme,
      listTagLineMaxWidth: listTagLineMaxWidth,
      child: child,
    );
  }

  final TargetPlatform platform;
  final ColorScheme colorScheme;
  final double borderRadius;
  final TextDirection textDirection;
  final TextStyle? defaultStyle;
  final TextScaler? textScaler;
  final Locale? locale;
  final ThemeData? theme;
  final double? listTagLineMaxWidth;
  final _CardTextContext? _cachedTextContext;

  static WorkCardThemeScope? readOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<WorkCardThemeScope>();

  static WorkCardThemeScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkCardThemeScope>();

  _CardTextContext? get _textContext => _cachedTextContext;

  bool? get highContrast => _cachedTextContext?.highContrast;

  Color? get coverBorderColor => _cachedTextContext?.coverBorderColor;

  Color? listenStatusDotColor(WorkListenStatus status) =>
      _cachedTextContext?.listenStatusDotColor(status);

  @override
  bool updateShouldNotify(WorkCardThemeScope oldWidget) =>
      platform != oldWidget.platform ||
      colorScheme != oldWidget.colorScheme ||
      borderRadius != oldWidget.borderRadius ||
      textDirection != oldWidget.textDirection ||
      defaultStyle != oldWidget.defaultStyle ||
      textScaler != oldWidget.textScaler ||
      locale != oldWidget.locale ||
      theme != oldWidget.theme ||
      listTagLineMaxWidth != oldWidget.listTagLineMaxWidth;
}

class _CardTextContext {
  _CardTextContext({
    required this.defaultStyle,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
    required this.theme,
    this.borderRadius,
    this.listTagLineMaxWidth,
  });

  factory _CardTextContext.of(BuildContext context) {
    final scoped = WorkCardThemeScope.maybeOf(context)?._textContext;
    if (scoped != null) return scoped;
    final theme = Theme.of(context);
    return _CardTextContext(
      defaultStyle: DefaultTextStyle.of(context).style,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      theme: theme,
      borderRadius: AppDesignTokens.of(context).radiusSmall,
    );
  }

  final TextStyle defaultStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;
  final ThemeData theme;
  final double? borderRadius;
  final double? listTagLineMaxWidth;

  final Map<TextStyle, TextStyle> _resolvedStyles = <TextStyle, TextStyle>{};

  late final double resolvedBorderRadius =
      borderRadius ??
      theme.extension<AppDesignTokens>()?.radiusSmall ??
      AppDesignTokens.defaultRadiusSmall;

  late final bool isWindows = theme.platform == TargetPlatform.windows;
  late final ColorScheme colorScheme = theme.colorScheme;
  late final AppDesignTokens? designTokens = theme.extension<AppDesignTokens>();
  late final bool highContrast = designTokens?.highContrast ?? false;
  late final Color? coverBorderColor = designTokens == null
      ? null
      : appOverlayBorderColor(colorScheme, designTokens!);
  final Map<WorkListenStatus, Color> _listenStatusDotColors =
      <WorkListenStatus, Color>{};

  Color? listenStatusDotColor(WorkListenStatus status) {
    final tokens = designTokens;
    if (tokens == null) return null;
    return _listenStatusDotColors.putIfAbsent(
      status,
      () => resolveWorkListenStatusDotColor(
        status,
        colorScheme: colorScheme,
        tokens: tokens,
      ),
    );
  }

  late final TextStyle listTitleStyle = theme.textTheme.titleMedium!.copyWith(
    fontWeight: isWindows ? null : FontWeight.w800,
    fontSize: isWindows ? null : 14,
    color: colorScheme.onSurface,
  );
  late final TextStyle listTitleFixedStyle = _libraryLikeFixedLineStyle(
    listTitleStyle,
  );
  late final TextStyle listInfoStyle = theme.textTheme.labelSmall!.copyWith(
    fontWeight: isWindows ? null : FontWeight.w700,
    fontSize: isWindows ? null : 11,
    color: colorScheme.onSurface.withValues(alpha: highContrast ? 1 : 0.82),
  );
  late final TextStyle listInfoFixedStyle = _libraryLikeFixedLineStyle(
    listInfoStyle,
  );
  late final StrutStyle? listInfoStrut = _libraryLikeFixedLineStrut(
    listInfoFixedStyle,
  );
  late final TextStyle listTagFixedStyle = _libraryLikeFixedLineStyle(
    listInfoStyle.copyWith(
      color: Color.lerp(
        listInfoStyle.color,
        colorScheme.onSurfaceVariant.withValues(alpha: highContrast ? 1 : 0.6),
        0.5,
      ),
    ),
  );
  late final StrutStyle? listTagStrut = _libraryLikeFixedLineStrut(
    listTagFixedStyle,
  );
  late final TextStyle listWorkCodeStyle = listInfoFixedStyle.copyWith(
    color: colorScheme.onSurfaceVariant,
  );
  late final Color listSecondaryColor = colorScheme.onSurfaceVariant.withValues(
    alpha: highContrast ? 1 : 0.80,
  );
  late final TextStyle listSecondaryStyle =
      (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w400,
        color: listSecondaryColor,
      );
  late final TextStyle listSecondaryHighlightStyle = listSecondaryStyle
      .copyWith(color: colorScheme.primary, fontWeight: FontWeight.w700);

  late final TextStyle gridTitleStyle = theme.textTheme.titleMedium!.copyWith(
    fontWeight: isWindows ? FontWeight.w700 : FontWeight.w800,
    fontSize: 13.5,
    height: 1.28,
    color: colorScheme.onSurface,
  );
  late final TextStyle gridInfoStyle = theme.textTheme.labelSmall!.copyWith(
    fontWeight: isWindows ? FontWeight.w500 : FontWeight.w600,
    fontSize: 11.5,
    height: 1.32,
    color: colorScheme.onSurface.withValues(alpha: highContrast ? 1 : 0.84),
  );
  late final TextStyle gridTagStyle = gridInfoStyle.copyWith(
    color: Color.lerp(
      gridInfoStyle.color,
      colorScheme.onSurfaceVariant.withValues(alpha: highContrast ? 1 : 0.65),
      0.45,
    ),
  );
  late final Color gridFooterColor = colorScheme.onSurfaceVariant.withValues(
    alpha: highContrast ? 1 : 0.84,
  );
  late final TextStyle gridFooterStyle =
      (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        height: 1.2,
        color: gridFooterColor,
      );
  late final TextStyle gridHighlightFooterStyle = gridFooterStyle.copyWith(
    color: colorScheme.primary,
    fontWeight: FontWeight.w700,
  );
  late final double gridInfoLineHeight =
      textScaler.scale(gridInfoStyle.fontSize!) *
      (gridInfoStyle.height ?? 1.32);

  Widget wrapWithScope(Widget child) => WorkCardThemeScope(
    platform: theme.platform,
    colorScheme: colorScheme,
    borderRadius: resolvedBorderRadius,
    textDirection: textDirection,
    defaultStyle: defaultStyle,
    textScaler: textScaler,
    locale: locale,
    theme: theme,
    child: child,
  );

  TextStyle resolveStyle(TextStyle style) {
    if (!style.inherit) return style;
    return _resolvedStyles.putIfAbsent(style, () => defaultStyle.merge(style));
  }
}

/// Lightweight [Text] subclass for scrolling cards. Preserves `find.text` and
/// `Text.style` / `maxLines` / `overflow` inspection while bypassing per-text
/// `DefaultTextStyle`, `MediaQuery`, `SelectionRegistrar`, `Directionality`,
/// and `Localizations` lookups.
class _FastCardText extends Text {
  const _FastCardText(
    super.data, {
    required super.style,
    required TextDirection super.textDirection,
    required TextScaler super.textScaler,
    super.locale,
    super.maxLines,
    super.softWrap,
    super.strutStyle,
    super.overflow,
    required this.resolvedStyle,
    this.useCachedLeaf = true,
  });

  final TextStyle resolvedStyle;
  final bool useCachedLeaf;

  @override
  Widget build(BuildContext context) {
    if (useCachedLeaf) {
      return _FastTextLeaf(
        rawText: data ?? '',
        resolvedStyle: resolvedStyle,
        textDirection: textDirection ?? TextDirection.ltr,
        textScaler: textScaler ?? TextScaler.noScaling,
        locale: locale,
        maxLines: maxLines,
        softWrap: softWrap ?? true,
        strutStyle: strutStyle,
        overflow: overflow ?? TextOverflow.clip,
      );
    }
    return RichText(
      text: TextSpan(text: data, style: resolvedStyle),
      textDirection: textDirection,
      textScaler: textScaler ?? TextScaler.noScaling,
      locale: locale,
      maxLines: maxLines,
      softWrap: softWrap ?? true,
      strutStyle: strutStyle,
      overflow: overflow ?? TextOverflow.clip,
    );
  }
}

class _FastTextLeaf extends RichText {
  _FastTextLeaf({
    required this.rawText,
    required this.resolvedStyle,
    required TextDirection super.textDirection,
    required super.textScaler,
    super.locale,
    super.maxLines,
    required super.softWrap,
    super.strutStyle,
    required super.overflow,
  }) : super(
         text: TextSpan(text: rawText, style: resolvedStyle),
       );

  final String rawText;
  final TextStyle resolvedStyle;

  @override
  _RenderFastTextLeaf createRenderObject(BuildContext context) =>
      _RenderFastTextLeaf(
        rawText: rawText,
        resolvedStyle: resolvedStyle,
        text: text,
        textDirection: textDirection!,
        textScaler: textScaler,
        locale: locale,
        maxLines: maxLines,
        softWrap: softWrap,
        strutStyle: strutStyle,
        overflow: overflow,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderFastTextLeaf renderObject,
  ) {
    renderObject.updateFast(
      rawText: rawText,
      resolvedStyle: resolvedStyle,
      text: text,
      textDirection: textDirection!,
      textScaler: textScaler,
      locale: locale,
      maxLines: maxLines,
      softWrap: softWrap,
      strutStyle: strutStyle,
      overflow: overflow,
    );
  }
}

class _RenderFastTextLeaf extends RenderParagraph {
  _RenderFastTextLeaf({
    required String rawText,
    required TextStyle resolvedStyle,
    required InlineSpan text,
    required super.textDirection,
    required super.textScaler,
    super.locale,
    super.maxLines,
    required super.softWrap,
    super.strutStyle,
    required super.overflow,
  }) : _rawText = rawText,
       _resolvedStyle = resolvedStyle,
       super(text);

  static const int _maxCacheEntries = 512;
  static const int _maxCachedTextLength = 64;
  static final Map<Object, TextPainter> _singleLineCache =
      <Object, TextPainter>{};

  static TextPainter _cachedSingleLinePainter(
    String text,
    TextStyle style,
    StrutStyle? strutStyle,
    TextDirection direction,
    TextScaler scaler,
    Locale? locale,
  ) {
    final key = (text, style, strutStyle, direction, scaler, locale);
    final cached = _singleLineCache.remove(key);
    if (cached != null) {
      _singleLineCache[key] = cached;
      return cached;
    }
    if (_singleLineCache.length >= _maxCacheEntries) {
      final oldestKey = _singleLineCache.keys.first;
      _singleLineCache.remove(oldestKey)?.dispose();
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
      strutStyle: strutStyle,
      maxLines: 1,
    )..layout();
    _singleLineCache[key] = painter;
    return painter;
  }

  static double measureSingleLineWidth(
    String text,
    TextStyle style,
    StrutStyle? strutStyle,
    TextDirection direction,
    TextScaler scaler,
    Locale? locale,
  ) {
    if (text.length <= _maxCachedTextLength && !text.contains('\n')) {
      return _cachedSingleLinePainter(
        text,
        style,
        strutStyle,
        direction,
        scaler,
        locale,
      ).width;
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
      strutStyle: strutStyle,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  String _rawText;
  TextStyle _resolvedStyle;
  // The shared cache may evict a painter while this paragraph is on screen.
  // Keep the layout choice and borrow the painter only for each synchronous use.
  bool _usesSingleLineLayout = false;
  bool _zeroWidth = false;

  void updateFast({
    required String rawText,
    required TextStyle resolvedStyle,
    required InlineSpan text,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required int? maxLines,
    required bool softWrap,
    required StrutStyle? strutStyle,
    required TextOverflow overflow,
  }) {
    if (_rawText == rawText &&
        _resolvedStyle == resolvedStyle &&
        this.textDirection == textDirection &&
        this.textScaler == textScaler &&
        this.locale == locale &&
        this.maxLines == maxLines &&
        this.softWrap == softWrap &&
        this.strutStyle == strutStyle &&
        this.overflow == overflow) {
      return;
    }
    _rawText = rawText;
    _resolvedStyle = resolvedStyle;
    _usesSingleLineLayout = false;
    _zeroWidth = false;
    this.text = text;
    this.textDirection = textDirection;
    this.textScaler = textScaler;
    this.locale = locale;
    this.maxLines = maxLines;
    this.softWrap = softWrap;
    this.strutStyle = strutStyle;
    this.overflow = overflow;
  }

  bool get _canTrySingleLineCache =>
      _rawText.length <= _maxCachedTextLength && !_rawText.contains('\n');

  TextPainter _singleLinePainter() => _cachedSingleLinePainter(
    _rawText,
    _resolvedStyle,
    strutStyle,
    textDirection,
    textScaler,
    locale,
  );

  @override
  double computeMinIntrinsicWidth(double height) {
    if (_canTrySingleLineCache && !softWrap) {
      return _singleLinePainter().width;
    }
    return super.computeMinIntrinsicWidth(height);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    if (_canTrySingleLineCache) {
      return _singleLinePainter().width;
    }
    return super.computeMaxIntrinsicWidth(height);
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) {
    if (_usesSingleLineLayout) {
      return _singleLinePainter().computeDistanceToActualBaseline(baseline);
    }
    if (_zeroWidth) return 0.0;
    return super.computeDistanceToActualBaseline(baseline);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    if (constraints.maxWidth <= 0) return constraints.smallest;
    if (_canTrySingleLineCache) {
      final cached = _singleLinePainter();
      if (cached.width <= constraints.maxWidth ||
          (!softWrap && overflow != TextOverflow.ellipsis)) {
        return constraints.constrain(cached.size);
      }
    }
    return super.computeDryLayout(constraints);
  }

  @override
  void performLayout() {
    // Overflowed inline-row items receive 0x0 constraints; skip shaping entirely.
    if (constraints.maxWidth <= 0) {
      _usesSingleLineLayout = false;
      _zeroWidth = true;
      size = constraints.smallest;
      return;
    }
    _zeroWidth = false;
    if (_canTrySingleLineCache) {
      final cached = _singleLinePainter();
      if (cached.width <= constraints.maxWidth ||
          (!softWrap && overflow != TextOverflow.ellipsis)) {
        _usesSingleLineLayout = true;
        size = constraints.constrain(cached.size);
        return;
      }
    }
    _usesSingleLineLayout = false;
    super.performLayout();
  }

  @override
  bool hitTestSelf(Offset position) => !_zeroWidth;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      false;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_zeroWidth) return;
    if (!_usesSingleLineLayout) {
      super.paint(context, offset);
      return;
    }
    if (size.isEmpty) return;
    final painter = _singleLinePainter();
    final needsClip =
        overflow != TextOverflow.visible &&
        (painter.width > size.width + 0.01 ||
            painter.height > size.height + 0.01);
    if (needsClip) {
      context.canvas.save();
      context.canvas.clipRect(offset & size);
      painter.paint(context.canvas, offset);
      context.canvas.restore();
    } else {
      painter.paint(context.canvas, offset);
    }
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    if (_usesSingleLineLayout || _zeroWidth) {
      config
        ..label = _rawText
        ..textDirection = textDirection;
      return;
    }
    super.describeSemanticsConfiguration(config);
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    if (_usesSingleLineLayout || _zeroWidth) {
      node.updateWith(
        config: config,
        childrenInInversePaintOrder: children.toList(growable: false),
      );
      return;
    }
    super.assembleSemanticsNode(node, config, children);
  }
}

/// Lightweight [Icon] subclass for scrolling cards. Preserves `find.byIcon`
/// and `Icon.color` / `Icon.size` inspection while painting via a globally
/// cached [TextPainter] in a single [LeafRenderObjectWidget].
class _CompactCardIcon extends Icon {
  const _CompactCardIcon(
    super.icon, {
    super.size,
    super.color,
    super.textDirection,
  });

  @override
  Widget build(BuildContext context) => _FastGlyphIcon(
    icon: icon!,
    size: size ?? 24.0,
    color: color ?? IconTheme.of(context).color ?? const Color(0xFF000000),
    textDirection: textDirection ?? TextDirection.ltr,
  );
}

class _FastGlyphIcon extends LeafRenderObjectWidget {
  const _FastGlyphIcon({
    required this.icon,
    required this.size,
    required this.color,
    required this.textDirection,
  });

  final IconData icon;
  final double size;
  final Color color;
  final TextDirection textDirection;

  @override
  _RenderFastGlyphIcon createRenderObject(BuildContext context) =>
      _RenderFastGlyphIcon(
        icon: icon,
        iconSize: size,
        color: color,
        textDirection: textDirection,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFastGlyphIcon renderObject,
  ) {
    renderObject.update(
      icon: icon,
      iconSize: size,
      color: color,
      textDirection: textDirection,
    );
  }
}

class _RenderFastGlyphIcon extends RenderBox {
  _RenderFastGlyphIcon({
    required IconData icon,
    required double iconSize,
    required Color color,
    required TextDirection textDirection,
  }) : _icon = icon,
       _iconSize = iconSize,
       _color = color,
       _textDirection = textDirection;

  static final Map<Object, TextPainter> _painterCache = <Object, TextPainter>{};

  static TextPainter _cachedPainter(
    IconData icon,
    double size,
    Color color,
    TextDirection direction,
  ) {
    final key = (
      icon.codePoint,
      icon.fontFamily,
      icon.fontPackage,
      size,
      color.toARGB32(),
      direction,
    );
    final cached = _painterCache[key];
    if (cached != null) return cached;
    if (_painterCache.length >= 128) {
      final oldestKey = _painterCache.keys.first;
      _painterCache.remove(oldestKey)?.dispose();
    }
    final painter = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          inherit: false,
          color: color,
          fontSize: size,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          height: 1.0,
        ),
      ),
      textDirection: direction,
      maxLines: 1,
    )..layout();
    _painterCache[key] = painter;
    return painter;
  }

  IconData _icon;
  double _iconSize;
  Color _color;
  TextDirection _textDirection;

  void update({
    required IconData icon,
    required double iconSize,
    required Color color,
    required TextDirection textDirection,
  }) {
    final sizeChanged = _iconSize != iconSize;
    final paintChanged =
        sizeChanged ||
        _icon != icon ||
        _color != color ||
        _textDirection != textDirection;
    if (!paintChanged) return;
    _icon = icon;
    _iconSize = iconSize;
    _color = color;
    _textDirection = textDirection;
    if (sizeChanged) {
      markNeedsLayout();
    } else {
      markNeedsPaint();
    }
  }

  @override
  bool get sizedByParent => false;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(Size.square(_iconSize));

  @override
  void performLayout() {
    size = constraints.constrain(Size.square(_iconSize));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final painter = _cachedPainter(_icon, _iconSize, _color, _textDirection);
    final dx = (size.width - painter.width) / 2;
    final dy = (size.height - painter.height) / 2;
    painter.paint(context.canvas, offset + Offset(dx, dy));
  }
}

Widget _libraryLikeText(
  String text, {
  required TextStyle style,
  required bool hasSearchTerms,
  _CardTextContext? textContext,
  int? maxLines = 2,
  bool? softWrap,
  StrutStyle? strutStyle,
  TextOverflow overflow = TextOverflow.ellipsis,
  bool useCachedLeaf = true,
}) {
  if (!hasSearchTerms) {
    if (textContext != null) {
      return _FastCardText(
        text,
        style: style,
        resolvedStyle: textContext.resolveStyle(style),
        textDirection: textContext.textDirection,
        textScaler: textContext.textScaler,
        locale: textContext.locale,
        maxLines: maxLines,
        softWrap: softWrap,
        strutStyle: strutStyle,
        overflow: overflow,
        useCachedLeaf: useCachedLeaf,
      );
    }
    return Text(
      text,
      style: style,
      maxLines: maxLines,
      softWrap: softWrap,
      strutStyle: strutStyle,
      overflow: overflow,
    );
  }
  return SearchHighlightedText(
    text: text,
    style: style,
    maxLines: maxLines,
    softWrap: softWrap,
    strutStyle: strutStyle,
    overflow: overflow,
  );
}

class _FastWorkCodeText extends SearchHighlightedText {
  const _FastWorkCodeText({
    required super.text,
    required super.style,
    required this.resolvedStyle,
    required this.primaryColor,
    required this.textDirection,
    required this.textScaler,
    this.locale,
    super.strutStyle,
    super.overflow,
  }) : super(
         terms: const ['RJ'],
         showBackground: false,
         maxLines: 1,
         softWrap: false,
       );

  final TextStyle resolvedStyle;
  final Color primaryColor;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;

  @override
  Widget build(BuildContext context) => RichText(
    text: rjCodeSpan(
      text.substring(2),
      style: resolvedStyle,
      markColor: primaryColor,
    ),
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
    maxLines: 1,
    softWrap: false,
    strutStyle: strutStyle,
    overflow: overflow,
  );
}

Widget _libraryLikeWorkCodeText({
  required BuildContext context,
  required String workCode,
  required bool hasRjPrefix,
  required bool showSearchHighlight,
  required TextStyle style,
  required ColorScheme colorScheme,
  required TextOverflow overflow,
  StrutStyle? strutStyle,
  _CardTextContext? textContext,
}) {
  if (hasRjPrefix && !showSearchHighlight) {
    final baseStyle = textContext?.resolveStyle(style) ?? style;
    return _FastWorkCodeText(
      text: workCode,
      style: style,
      resolvedStyle: baseStyle,
      primaryColor: colorScheme.primary,
      textDirection: textContext?.textDirection ?? Directionality.of(context),
      textScaler: textContext?.textScaler ?? MediaQuery.textScalerOf(context),
      locale: textContext?.locale,
      strutStyle: strutStyle,
      overflow: overflow,
    );
  }
  return SearchHighlightedText(
    text: workCode,
    terms: hasRjPrefix
        ? (showSearchHighlight
              ? ['RJ', ...SearchHighlightScope.termsOf(context)]
              : const ['RJ'])
        : null,
    showBackground: !hasRjPrefix,
    maxLines: 1,
    softWrap: false,
    overflow: overflow,
    style: hasRjPrefix
        ? style
        : style.copyWith(
            color: colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
    strutStyle: strutStyle,
  );
}

Widget _libraryLikeElement(
  LibraryLikeElementBuilder? builder,
  String value,
  Widget child, {
  LibraryLikeElementKind kind = LibraryLikeElementKind.other,
}) => builder == null || value.isEmpty
    ? child
    : builder(value, child, kind: kind);

Widget _libraryLikeElementSequence(
  BuildContext context, {
  required List<_LibraryLikeElement> elements,
  required String separator,
  required LibraryLikeElementBuilder elementBuilder,
  required TextStyle style,
  required bool hasSearchTerms,
  _CardTextContext? textContext,
  bool wrap = false,
  StrutStyle? strutStyle,
  LibraryLikeElementKind elementKind = LibraryLikeElementKind.other,
}) {
  if (elements.length == 1) {
    final element = elements.first;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: _libraryLikeElement(
        elementBuilder,
        element.value,
        _libraryLikeText(
          element.text,
          style: style,
          hasSearchTerms: hasSearchTerms,
          textContext: textContext,
          maxLines: wrap ? null : 1,
          softWrap: wrap,
          overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
          strutStyle: strutStyle,
        ),
        kind: elementKind,
      ),
    );
  }
  if (wrap) {
    return Wrap(
      children: [
        for (var i = 0; i < elements.length; i++)
          if (i + 1 < elements.length && separator.isNotEmpty)
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: _libraryLikeElement(
                    elementBuilder,
                    elements[i].value,
                    _libraryLikeText(
                      elements[i].text,
                      style: style,
                      hasSearchTerms: hasSearchTerms,
                      textContext: textContext,
                      maxLines: null,
                      softWrap: true,
                      overflow: TextOverflow.visible,
                      strutStyle: strutStyle,
                    ),
                    kind: elementKind,
                  ),
                ),
                _libraryLikeText(
                  separator,
                  style: style,
                  hasSearchTerms: false,
                  textContext: textContext,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                  strutStyle: strutStyle,
                ),
              ],
            )
          else
            _libraryLikeElement(
              elementBuilder,
              elements[i].value,
              _libraryLikeText(
                elements[i].text,
                style: style,
                hasSearchTerms: hasSearchTerms,
                textContext: textContext,
                maxLines: null,
                softWrap: true,
                overflow: TextOverflow.visible,
                strutStyle: strutStyle,
              ),
              kind: elementKind,
            ),
      ],
    );
  }
  Widget buildInlineRow(
    List<_LibraryLikeElement> rowElements,
    TextDirection direction,
    TextScaler scaler,
  ) => _InlineElementSequenceRow(
    separator: separator,
    style: style,
    strutStyle: strutStyle,
    textDirection: direction,
    textScaler: scaler,
    children: [
      for (final element in rowElements)
        _libraryLikeElement(
          elementBuilder,
          element.value,
          _libraryLikeText(
            element.text,
            style: style,
            hasSearchTerms: hasSearchTerms,
            textContext: textContext,
            maxLines: 1,
            softWrap: false,
            strutStyle: strutStyle,
          ),
          kind: elementKind,
        ),
    ],
  );

  final textDirection =
      textContext?.textDirection ?? Directionality.of(context);
  final textScaler =
      textContext?.textScaler ?? MediaQuery.textScalerOf(context);
  final maxRowWidth = textContext?.listTagLineMaxWidth;
  if (!hasSearchTerms &&
      textContext != null &&
      maxRowWidth != null &&
      maxRowWidth.isFinite &&
      elements.length > 6 &&
      !(textContext.isWindows && !MarqueePauseScope.isPausedOf(context))) {
    final resolvedStyle = textContext.resolveStyle(style);
    final sepWidth = separator.isEmpty
        ? 0.0
        : _RenderInlineElementSequenceRow._cachedPainter(
            separator,
            style,
            strutStyle,
            textDirection,
            textScaler,
          ).width;
    var x = 0.0;
    var count = 0;
    for (var i = 0; i < elements.length; i++) {
      final width = _RenderFastTextLeaf.measureSingleLineWidth(
        elements[i].text,
        resolvedStyle,
        strutStyle,
        textDirection,
        textScaler,
        textContext.locale,
      );
      final nextX = (i > 0 ? x + sepWidth : 0.0) + width;
      count = i + 1;
      // Retain the first overflowing element so the row computes the exact
      // same truncation and ellipsis behavior without mounting hidden tails.
      if (nextX > maxRowWidth) break;
      x = nextX;
    }
    final visibleElements = count < elements.length
        ? elements.sublist(0, count)
        : elements;
    return buildInlineRow(visibleElements, textDirection, textScaler);
  }
  return buildInlineRow(elements, textDirection, textScaler);
}

class _InlineElementSequenceRow extends MultiChildRenderObjectWidget {
  const _InlineElementSequenceRow({
    required this.separator,
    required this.style,
    required this.strutStyle,
    required this.textDirection,
    required this.textScaler,
    required super.children,
  });

  final String separator;
  final TextStyle style;
  final StrutStyle? strutStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;

  @override
  _RenderInlineElementSequenceRow createRenderObject(BuildContext context) =>
      _RenderInlineElementSequenceRow(
        separator: separator,
        style: style,
        strutStyle: strutStyle,
        textDirection: textDirection,
        textScaler: textScaler,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderInlineElementSequenceRow renderObject,
  ) {
    renderObject.update(
      separator: separator,
      style: style,
      strutStyle: strutStyle,
      textDirection: textDirection,
      textScaler: textScaler,
    );
  }
}

class _InlineElementRowParentData extends ContainerBoxParentData<RenderBox> {
  bool visible = true;
}

class _RenderInlineElementSequenceRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _InlineElementRowParentData>,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _InlineElementRowParentData
        > {
  _RenderInlineElementSequenceRow({
    required String separator,
    required TextStyle style,
    required StrutStyle? strutStyle,
    required TextDirection textDirection,
    required TextScaler textScaler,
  }) : _separator = separator,
       _style = style,
       _strutStyle = strutStyle,
       _textDirection = textDirection,
       _textScaler = textScaler;

  static final Map<Object, TextPainter> _painterCache = <Object, TextPainter>{};

  static TextPainter _cachedPainter(
    String text,
    TextStyle style,
    StrutStyle? strutStyle,
    TextDirection direction,
    TextScaler scaler,
  ) {
    final key = (text, style, strutStyle, direction, scaler);
    final cached = _painterCache[key];
    if (cached != null) return cached;
    if (_painterCache.length >= 64) {
      final oldestKey = _painterCache.keys.first;
      _painterCache.remove(oldestKey)?.dispose();
    }
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      strutStyle: strutStyle,
      maxLines: 1,
    )..layout();
    _painterCache[key] = painter;
    return painter;
  }

  String _separator;
  TextStyle _style;
  StrutStyle? _strutStyle;
  TextDirection _textDirection;
  TextScaler _textScaler;

  final List<double> _separatorXs = <double>[];
  bool _paintEllipsis = false;
  double _ellipsisX = 0.0;
  double _rowHeight = 0.0;

  void update({
    required String separator,
    required TextStyle style,
    required StrutStyle? strutStyle,
    required TextDirection textDirection,
    required TextScaler textScaler,
  }) {
    if (_separator == separator &&
        _style == style &&
        _strutStyle == strutStyle &&
        _textDirection == textDirection &&
        _textScaler == textScaler) {
      return;
    }
    _separator = separator;
    _style = style;
    _strutStyle = strutStyle;
    _textDirection = textDirection;
    _textScaler = textScaler;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _InlineElementRowParentData) {
      child.parentData = _InlineElementRowParentData();
    }
  }

  @override
  void performLayout() {
    _separatorXs.clear();
    _paintEllipsis = false;
    _ellipsisX = 0.0;

    final maxWidth = constraints.maxWidth;
    final bounded = maxWidth.isFinite;
    final maxHeight = constraints.maxHeight;
    final looseChildConstraints = BoxConstraints(maxHeight: maxHeight);

    final sepPainter = _separator.isEmpty
        ? null
        : _cachedPainter(
            _separator,
            _style,
            _strutStyle,
            _textDirection,
            _textScaler,
          );
    final sepWidth = sepPainter?.width ?? 0.0;
    final ellipsisPainter = bounded
        ? _cachedPainter(
            '\u2026',
            _style,
            _strutStyle,
            _textDirection,
            _textScaler,
          )
        : null;
    final ellipsisWidth = ellipsisPainter?.width ?? 0.0;

    var x = 0.0;
    var rowHeight = sepPainter?.height ?? 0.0;
    var visibleCount = 0;
    var overflowed = false;
    RenderBox? lastVisibleChild;
    var lastVisibleX = 0.0;

    void placeVisibleChild(
      RenderBox child,
      _InlineElementRowParentData parentData,
      double leadingSep,
    ) {
      if (visibleCount > 0 && sepPainter != null) _separatorXs.add(x);
      final childX = x + leadingSep;
      parentData
        ..visible = true
        ..offset = Offset(childX, 0);
      x = childX + child.size.width;
      if (child.size.height > rowHeight) rowHeight = child.size.height;
      visibleCount++;
      lastVisibleChild = child;
      lastVisibleX = childX;
    }

    void hideOverflowedChild(
      RenderBox child,
      _InlineElementRowParentData parentData,
    ) {
      parentData.visible = false;
      child.layout(const BoxConstraints.tightFor(width: 0, height: 0));
      if (visibleCount <= 0) return;
      if (x + ellipsisWidth <= maxWidth) {
        _paintEllipsis = true;
        _ellipsisX = x;
        x += ellipsisWidth;
      } else if (lastVisibleChild case final last?) {
        final shrunk = math.max(0.0, maxWidth - lastVisibleX);
        last.layout(
          BoxConstraints(maxWidth: shrunk, maxHeight: maxHeight),
          parentUsesSize: true,
        );
        x = lastVisibleX + last.size.width;
      }
    }

    for (var child = firstChild; child != null; child = childAfter(child)) {
      final parentData = child.parentData! as _InlineElementRowParentData;
      if (overflowed) {
        parentData.visible = false;
        child.layout(const BoxConstraints.tightFor(width: 0, height: 0));
        continue;
      }

      final leadingSep = visibleCount > 0 ? sepWidth : 0.0;
      if (!bounded) {
        child.layout(looseChildConstraints, parentUsesSize: true);
        placeVisibleChild(child, parentData, leadingSep);
        continue;
      }

      final available = maxWidth - x - leadingSep;
      if (available <= 0) {
        overflowed = true;
        hideOverflowedChild(child, parentData);
        continue;
      }

      child.layout(looseChildConstraints, parentUsesSize: true);
      if (child.size.width <= available) {
        placeVisibleChild(child, parentData, leadingSep);
        continue;
      }

      overflowed = true;
      if (available >= ellipsisWidth) {
        child.layout(
          BoxConstraints(maxWidth: available, maxHeight: maxHeight),
          parentUsesSize: true,
        );
        placeVisibleChild(child, parentData, leadingSep);
      } else {
        hideOverflowedChild(child, parentData);
      }
    }

    _rowHeight = rowHeight;
    size = constraints.constrain(Size(x, rowHeight));
    final isRtl = _textDirection == TextDirection.rtl;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final parentData = child.parentData! as _InlineElementRowParentData;
      if (!parentData.visible) continue;
      final dy = (size.height - child.size.height) / 2;
      final dx = isRtl
          ? size.width - parentData.offset.dx - child.size.width
          : parentData.offset.dx;
      parentData.offset = Offset(dx, dy);
    }
    if (isRtl) {
      for (var i = 0; i < _separatorXs.length; i++) {
        _separatorXs[i] = size.width - _separatorXs[i] - sepWidth;
      }
      if (_paintEllipsis) {
        _ellipsisX = size.width - _ellipsisX - ellipsisWidth;
      }
    }
  }

  @override
  bool paintsChild(RenderBox child) =>
      (child.parentData! as _InlineElementRowParentData).visible;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      if ((child.parentData! as _InlineElementRowParentData).visible) {
        visitor(child);
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      final parentData = child.parentData! as _InlineElementRowParentData;
      if (!parentData.visible) continue;
      context.paintChild(child, parentData.offset + offset);
    }
    if (_separatorXs.isNotEmpty && _separator.isNotEmpty) {
      final sepPainter = _cachedPainter(
        _separator,
        _style,
        _strutStyle,
        _textDirection,
        _textScaler,
      );
      final sepY = (size.height - sepPainter.height) / 2;
      for (final sx in _separatorXs) {
        sepPainter.paint(context.canvas, offset + Offset(sx, sepY));
      }
    }
    if (_paintEllipsis) {
      final ellipsisPainter = _cachedPainter(
        '\u2026',
        _style,
        _strutStyle,
        _textDirection,
        _textScaler,
      );
      final ellipsisY = (_rowHeight - ellipsisPainter.height) / 2;
      ellipsisPainter.paint(
        context.canvas,
        offset + Offset(_ellipsisX, ellipsisY),
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (var child = lastChild; child != null; child = childBefore(child)) {
      final parentData = child.parentData! as _InlineElementRowParentData;
      if (!parentData.visible) continue;
      final isHit = result.addWithPaintOffset(
        offset: parentData.offset,
        position: position,
        hitTest: (result, transformed) =>
            child!.hitTest(result, position: transformed),
      );
      if (isHit) return true;
    }
    return false;
  }
}

Widget _wrapCardMarqueeScope(BuildContext context, Widget content) {
  final platform =
      WorkCardThemeScope.maybeOf(context)?.platform ??
      Theme.of(context).platform;
  return platform == TargetPlatform.android
      ? content
      : MarqueePauseScope(
          isPaused: false,
          hoverToRun: platform == TargetPlatform.windows,
          child: content,
        );
}

final RegExp _cardLineBreakPattern = RegExp(r'[\r\n]+');

String _normalizeSingleLineText(String value) =>
    value.contains('\n') || value.contains('\r')
    ? value.replaceAll(_cardLineBreakPattern, ' ')
    : value;

class LibraryLikeWorkCardContent extends StatelessWidget {
  const LibraryLikeWorkCardContent({
    super.key,
    required this.title,
    required this.lines,
    required this.coverBuilder,
    this.accentColor,
    this.trailingActions,
    this.elementBuilder,
  });

  final String title;
  final List<LibraryLikeInfoLineData> lines;
  final Widget Function(double coverWidth) coverBuilder;
  final Color? accentColor;
  final Widget? trailingActions;
  final LibraryLikeElementBuilder? elementBuilder;

  @override
  Widget build(BuildContext context) {
    const coverWidth =
        LibraryLikeCardMetrics.coverHeight *
        LibraryLikeCardMetrics.coverAspectRatio;
    return _wrapCardMarqueeScope(
      context,
      SizedBox(
        height: LibraryLikeCardMetrics.contentHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            coverBuilder(coverWidth),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: _LibraryLikeCardInfo(
                title: title,
                lines: lines,
                accentColor: accentColor,
                trailingActions: trailingActions,
                elementBuilder: elementBuilder,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryLikeCardInfo extends StatelessWidget {
  const _LibraryLikeCardInfo({
    required this.title,
    required this.lines,
    this.accentColor,
    this.trailingActions,
    this.titleLeading,
    this.elementBuilder,
  });

  final String title;
  final List<LibraryLikeInfoLineData> lines;
  final Color? accentColor;
  final Widget? trailingActions;
  final Widget? titleLeading;
  final LibraryLikeElementBuilder? elementBuilder;

  @override
  Widget build(BuildContext context) {
    final inheritedScope = WorkCardThemeScope.maybeOf(context);
    final inheritedContext = inheritedScope?._textContext;
    final textContext = inheritedContext ?? _CardTextContext.of(context);
    final titleStyle = textContext.listTitleStyle;
    final infoStyle = textContext.listInfoStyle;
    final primaryLines = <LibraryLikeInfoLineData>[];
    final secondaryLines = <LibraryLikeInfoLineData>[];
    for (final line in lines) {
      if (line.isSecondary) {
        secondaryLines.add(line);
      } else {
        primaryLines.add(line);
      }
    }
    final textScaler = textContext.textScaler;
    final hasSearchTerms = SearchHighlightScope.lowerTermsOf(
      context,
    ).isNotEmpty;
    final info = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: _libraryLikeInfoLineHeight,
          ),
          child: titleLeading == null
              ? LibraryLikeCardText(
                  text: title,
                  style: textContext.listTitleFixedStyle,
                  hasSearchTerms: hasSearchTerms,
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxHeight: _libraryLikeInfoLineHeight,
                      ),
                      child: titleLeading!,
                    ),
                    Expanded(
                      child: LibraryLikeCardText(
                        text: title,
                        style: textContext.listTitleFixedStyle,
                        hasSearchTerms: hasSearchTerms,
                      ),
                    ),
                  ],
                ),
        ),
        for (final line in primaryLines)
          LibraryLikeDetailInfoLine(
            label: line.label,
            icon: line.icon,
            text: line.text,
            trailingText: line.trailingText,
            style: infoStyle,
            loading: false,
            accentColor: accentColor,
            elements: line.elements,
            separator: line.separator,
            elementKind: line.elementKind,
            elementBuilder: elementBuilder,
            hasSearchTerms: hasSearchTerms,
          ),
        _libraryLikeSecondaryInfo(
          context,
          secondaryLines,
          accentColor: accentColor,
          trailingActions: trailingActions,
          elementBuilder: elementBuilder,
          hasSearchTerms: hasSearchTerms,
          textContext: textContext,
        ),
      ],
    );
    // Five fixed-height rows already fit the cover at normal text sizes.
    // Keep scaling for larger accessibility fonts or additional metadata rows
    // so list cards stay aligned to the fixed row extent without overflowing.
    final titleSize = titleStyle.fontSize!;
    final infoSize = infoStyle.fontSize!;
    final fitsWithoutScaling =
        primaryLines.length <= 3 &&
        textScaler.scale(titleSize) <= titleSize &&
        textScaler.scale(infoSize) <= infoSize;
    final content = SizedBox(
      height: LibraryLikeCardMetrics.contentHeight,
      child: fitsWithoutScaling
          ? info
          : LayoutBuilder(
              builder: (context, constraints) => FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: LibraryLikeCardMetrics.contentHeight,
                  ),
                  child: SizedBox(width: constraints.maxWidth, child: info),
                ),
              ),
            ),
    );
    if (inheritedContext != null) return content;
    return textContext.wrapWithScope(content);
  }
}

Widget _libraryLikeSecondaryInfo(
  BuildContext context,
  List<LibraryLikeInfoLineData> lines, {
  Color? accentColor,
  Widget? trailingActions,
  LibraryLikeElementBuilder? elementBuilder,
  bool? hasSearchTerms,
  _CardTextContext? textContext,
}) {
  final showSearchHighlight =
      hasSearchTerms ?? SearchHighlightScope.lowerTermsOf(context).isNotEmpty;
  final theme = textContext?.theme ?? Theme.of(context);
  final textDirection = textContext?.textDirection ?? TextDirection.ltr;
  final color =
      textContext?.listSecondaryColor ??
      theme.colorScheme.onSurfaceVariant.withValues(
        alpha: theme.extension<AppDesignTokens>()?.highContrast == true
            ? 1
            : 0.80,
      );
  final highlightColor = accentColor ?? theme.colorScheme.primary;
  final style =
      textContext?.listSecondaryStyle ??
      (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w400,
        color: color,
      );
  final highlightStyle = accentColor == null && textContext != null
      ? textContext.listSecondaryHighlightStyle
      : style.copyWith(color: highlightColor, fontWeight: FontWeight.w700);
  return SizedBox(
    height: _libraryLikeInfoLineHeight,
    child: Align(
      alignment: Alignment.bottomRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (lines.isNotEmpty)
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < lines.length; i++) ...[
                      if (i > 0)
                        SizedBox(
                          width: lines[i].highlightAccent
                              ? AppSpacing.xs
                              : AppSpacing.sm,
                        ),
                      _LazyCardTooltip(
                        message: lines[i].label,
                        textDirection: textDirection,
                        child: _CompactCardIcon(
                          lines[i].icon,
                          size: 12,
                          color: lines[i].highlightAccent
                              ? highlightColor
                              : color,
                          textDirection: textDirection,
                        ),
                      ),
                      if (lines[i].text.isNotEmpty) ...[
                        const SizedBox(width: AppSpacing.micro),
                        _libraryLikeElement(
                          elementBuilder,
                          lines[i].text,
                          _libraryLikeText(
                            lines[i].text,
                            hasSearchTerms: showSearchHighlight,
                            textContext: textContext,
                            maxLines: 1,
                            style: lines[i].highlightAccent
                                ? highlightStyle
                                : style,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          if (trailingActions != null) ...[
            if (lines.isNotEmpty) const SizedBox(width: AppSpacing.tight),
            trailingActions,
          ],
        ],
      ),
    ),
  );
}

class LibraryLikeCardActions extends StatelessWidget {
  const LibraryLikeCardActions({
    super.key,
    required this.addLabel,
    required this.playLabel,
    this.onAdd,
    this.onPlay,
    this.compact = false,
  });

  final String addLabel;
  final String playLabel;
  final VoidCallback? onAdd;
  final VoidCallback? onPlay;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final platform =
        WorkCardThemeScope.maybeOf(context)?.platform ??
        Theme.of(context).platform;
    final isWindows = platform == TargetPlatform.windows;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _LibraryLikeCardAction(
          Icons.add_circle_rounded,
          addLabel,
          onAdd,
          compact,
        ),
        if (!isWindows) const SizedBox(width: AppSpacing.xxs),
        _LibraryLikeCardAction(
          Icons.play_arrow_rounded,
          playLabel,
          onPlay,
          compact,
        ),
      ],
    );
  }
}

class _LibraryLikeCardAction extends StatefulWidget {
  const _LibraryLikeCardAction(this.icon, this.label, this.onTap, this.compact);

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool compact;

  @override
  State<_LibraryLikeCardAction> createState() => _LibraryLikeCardActionState();
}

class _LibraryLikeCardActionState extends State<_LibraryLikeCardAction>
    with TickerProviderStateMixin {
  _ActionMotion? _motion;

  bool get _enabled => widget.onTap != null;

  _ActionMotion _ensureMotion() =>
      _motion ??= _ActionMotion(this, _onMotionChanged);

  void _onMotionChanged() {
    if (mounted) setState(() {});
  }

  Color _baseColor(ColorScheme colors) => _enabled
      ? colors.onSurfaceVariant
      : colors.onSurface.withValues(alpha: 0.38);

  void _syncMotion() {
    final motion = _motion;
    if (motion == null) return;
    if (!_enabled) {
      motion.hovered = false;
      motion.pressed = false;
    }
    final theme = Theme.of(context);
    final baseColor = _baseColor(theme.colorScheme);
    final feedback = resolveAppButtonIconFeedback(
      context: context,
      pressed: motion.pressed,
      hovered: motion.hovered,
      enabled: _enabled,
      baseColor: baseColor,
    );
    motion.animateTo(
      feedback.scale,
      feedback.color ?? baseColor,
      feedback.opacity,
      feedback.duration,
      effects: AppInteractionEffects.of(context),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_motion != null) _syncMotion();
  }

  @override
  void didUpdateWidget(covariant _LibraryLikeCardAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_motion != null && (oldWidget.onTap != null) != _enabled) {
      _syncMotion();
    }
  }

  @override
  void dispose() {
    _motion?.dispose();
    super.dispose();
  }

  void _setHover(bool value) {
    if (!value && _motion == null) return;
    final motion = _ensureMotion();
    if (motion.hovered == value) return;
    motion.hovered = value;
    _syncMotion();
  }

  void _setPressed(bool value) {
    if (!value && _motion == null) return;
    final motion = _ensureMotion();
    if (motion.pressed == value) return;
    motion.pressed = value;
    _syncMotion();
  }

  @override
  Widget build(BuildContext context) {
    final scope = WorkCardThemeScope.maybeOf(context);
    final platform = scope?.platform ?? Theme.of(context).platform;
    final colorScheme = scope?.colorScheme ?? Theme.of(context).colorScheme;
    final textDirection =
        scope?.textDirection ??
        Directionality.maybeOf(context) ??
        TextDirection.ltr;
    final isWindows = platform == TargetPlatform.windows;
    final motion = _motion;
    final baseColor = _baseColor(colorScheme);
    final color = motion == null ? baseColor : motion.resolveColor(baseColor);
    final opacity = motion?.opacity ?? 1.0;
    final scale = motion?.scale ?? 1.0;
    var buttonWidth = isWindows ? 22.0 : 34.0;
    if (widget.compact) {
      buttonWidth = widget.icon == Icons.play_arrow_rounded
          ? _libraryLikeInfoLineHeight
          : (isWindows ? 20.0 : 26.0);
    }
    final glyph = _CompactCardIcon(
      widget.icon,
      size: _libraryLikeInfoLineHeight,
      color: opacity < 1 ? color.withValues(alpha: color.a * opacity) : color,
      textDirection: textDirection,
    );
    final scaledGlyph =
        motion == null ||
            scale == 1.0 ||
            !AppInteractionEffects.of(context).animateDecorativeScale
        ? glyph
        : Transform.scale(scale: scale, transformHitTests: false, child: glyph);
    final tokens = AppDesignTokens.of(context);
    return _CompactActionInkResponse(
      customBorder: tokens.iconButtonShape,
      cornerRadius: tokens.iconButtonCornerRadius,
      label: widget.label,
      width: buttonWidth,
      height: _libraryLikeInfoLineHeight,
      textDirection: textDirection,
      onTap: widget.onTap,
      canRequestFocus: _enabled,
      onHover: _enabled ? _setHover : null,
      onHighlightChanged: _enabled ? _setPressed : null,
      highlight: _enabled && (motion?.pressed ?? false)
          ? appPressedTint(colorScheme)
          : _enabled && (motion?.hovered ?? false)
          ? appHoverTint(colorScheme)
          : null,
      focusOutlineColor: _enabled && isWindows ? colorScheme.primary : null,
      child: _LazyCardTooltip(
        message: widget.label,
        includeSemantics: false,
        textDirection: textDirection,
        child: scaledGlyph,
      ),
    );
  }
}

/// Lightweight [InkResponse] subclass for card trailing action buttons.
/// Preserves `find.byType(InkResponse)`, keyboard focus activation, hover/press
/// feedback, and button semantics without mounting full Material ink,
/// [Actions], [GestureDetector], [MouseRegion], [Semantics], [SizedBox], and
/// [Center] trees per button.
class _CompactActionInkResponse extends InkResponse {
  const _CompactActionInkResponse({
    required super.customBorder,
    required this.cornerRadius,
    required this.label,
    required this.width,
    required this.height,
    required this.textDirection,
    required super.onTap,
    required super.canRequestFocus,
    required super.onHover,
    required super.onHighlightChanged,
    required this.highlight,
    required this.focusOutlineColor,
    required super.child,
  }) : super(
         mouseCursor: WidgetStateMouseCursor.clickable,
         hoverColor: Colors.transparent,
         highlightColor: Colors.transparent,
         splashFactory: NoSplash.splashFactory,
         containedInkWell: true,
       );

  final double? cornerRadius;
  final String label;
  final double width;
  final double height;
  final TextDirection textDirection;
  final Color? highlight;
  final Color? focusOutlineColor;

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (onTap == null || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      onTap!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    Widget buildHitRegion(bool focused) => _CompactActionHitRegion(
      config: _CompactActionHitConfig(
        cornerRadius: cornerRadius,
        label: label,
        width: width,
        height: height,
        textDirection: textDirection,
        enabled: onTap != null,
        onTap: onTap,
        onHover: onHover,
        onHighlightChanged: onHighlightChanged,
        highlight: highlight,
        focusOutlineColor: focused ? focusOutlineColor : null,
      ),
      child: child,
    );
    if (!canRequestFocus) return buildHitRegion(false);
    return _CompactActionFocusHost(
      onKeyEvent: _handleKeyEvent,
      builder: buildHitRegion,
    );
  }
}

class _CompactActionFocusHost extends StatefulWidget {
  const _CompactActionFocusHost({
    required this.onKeyEvent,
    required this.builder,
  });

  final FocusOnKeyEventCallback onKeyEvent;
  final Widget Function(bool focused) builder;

  @override
  State<_CompactActionFocusHost> createState() =>
      _CompactActionFocusHostState();
}

class _CompactActionFocusHostState extends State<_CompactActionFocusHost> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: true,
      includeSemantics: false,
      onFocusChange: (focused) {
        if (_focused == focused) return;
        setState(() => _focused = focused);
      },
      onKeyEvent: widget.onKeyEvent,
      child: widget.builder(_focused),
    );
  }
}

final class _CompactActionHitConfig {
  const _CompactActionHitConfig({
    required this.cornerRadius,
    required this.label,
    required this.width,
    required this.height,
    required this.textDirection,
    required this.enabled,
    required this.onTap,
    required this.onHover,
    required this.onHighlightChanged,
    required this.highlight,
    required this.focusOutlineColor,
  });

  final double? cornerRadius;
  final String label;
  final double width;
  final double height;
  final TextDirection textDirection;
  final bool enabled;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onHover;
  final ValueChanged<bool>? onHighlightChanged;
  final Color? highlight;
  final Color? focusOutlineColor;
}

class _CompactActionHitRegion extends SingleChildRenderObjectWidget {
  const _CompactActionHitRegion({required this.config, super.child});

  final _CompactActionHitConfig config;

  @override
  _RenderCompactActionHitRegion createRenderObject(BuildContext context) =>
      _RenderCompactActionHitRegion(config);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCompactActionHitRegion renderObject,
  ) {
    renderObject.update(config);
  }
}

class _RenderCompactActionHitRegion extends RenderShiftedBox
    implements MouseTrackerAnnotation {
  _RenderCompactActionHitRegion(this._config) : super(null);

  _CompactActionHitConfig _config;
  TapGestureRecognizer? _tapRecognizer;
  Timer? _releaseHighlight;

  void update(_CompactActionHitConfig next) {
    final prev = _config;
    _config = next;
    if (prev.cornerRadius != next.cornerRadius ||
        prev.highlight != next.highlight ||
        prev.focusOutlineColor != next.focusOutlineColor) {
      markNeedsPaint();
    }
    if (!next.enabled) _disposeRecognizer();
    if (prev.width != next.width || prev.height != next.height) {
      markNeedsLayout();
    }
    if (prev.label != next.label ||
        prev.enabled != next.enabled ||
        prev.textDirection != next.textDirection ||
        (prev.onTap == null) != (next.onTap == null)) {
      markNeedsSemanticsUpdate();
    }
  }

  void _disposeRecognizer() {
    _releaseHighlight?.cancel();
    _releaseHighlight = null;
    _tapRecognizer?.dispose();
    _tapRecognizer = null;
  }

  @override
  void detach() {
    _disposeRecognizer();
    super.detach();
  }

  @override
  void dispose() {
    _disposeRecognizer();
    super.dispose();
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(Size(_config.width, _config.height));

  @override
  void performLayout() {
    size = constraints.constrain(Size(_config.width, _config.height));
    final target = child;
    if (target == null) return;
    target.layout(BoxConstraints.loose(size), parentUsesSize: true);
    final parentData = target.parentData! as BoxParentData;
    parentData.offset = Offset(
      (size.width - target.size.width) / 2,
      (size.height - target.size.height) / 2,
    );
  }

  double get _radius => size.shortestSide / 2;

  double? get _effectiveCorner {
    final corner = _config.cornerRadius;
    if (corner == null) return null;
    return math.min(corner * 0.65, _radius);
  }

  RRect _bounds(Offset offset, double corner) => RRect.fromRectAndRadius(
    Rect.fromCenter(
      center: size.center(offset),
      width: size.shortestSide,
      height: size.shortestSide,
    ),
    Radius.circular(corner),
  );

  void _draw(Canvas canvas, Offset offset, Paint paint, {double inset = 0}) {
    final corner = _effectiveCorner;
    if (corner == null) {
      canvas.drawCircle(size.center(offset), _radius - inset, paint);
    } else {
      canvas.drawRRect(_bounds(offset, corner).deflate(inset), paint);
    }
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    // The extra row width spaces the icons. Gate the tooltip and glyph too.
    final corner = _effectiveCorner;
    if (corner != null) {
      if (!_bounds(Offset.zero, corner).contains(position)) return false;
    } else {
      final delta = position - size.center(Offset.zero);
      if (delta.distanceSquared > _radius * _radius) return false;
    }
    return super.hitTest(result, position: position);
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final highlight = _config.highlight;
    if (highlight != null) {
      _draw(context.canvas, offset, Paint()..color = highlight);
    }
    super.paint(context, offset);
    final outline = _config.focusOutlineColor;
    if (outline != null && _radius > 0.9) {
      _draw(
        context.canvas,
        offset,
        Paint()
          ..color = outline
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8,
        inset: 0.9,
      );
    }
  }

  @override
  bool get validForMouseTracker => attached;

  @override
  MouseCursor get cursor =>
      _config.enabled ? SystemMouseCursors.click : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter =>
      _config.onHover != null ? _handleEnter : null;

  @override
  PointerExitEventListener? get onExit =>
      _config.onHover != null ? _handleExit : null;

  void _handleEnter(PointerEnterEvent _) => _config.onHover?.call(true);

  void _handleExit(PointerExitEvent _) => _config.onHover?.call(false);

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (!_config.enabled || _config.onTap == null) return;
    if (event is PointerDownEvent &&
        (event.kind != PointerDeviceKind.mouse ||
            event.buttons == kPrimaryMouseButton)) {
      final recognizer = _tapRecognizer ??= TapGestureRecognizer()
        ..onTapDown = (_) {
          _releaseHighlight?.cancel();
          _config.onHighlightChanged?.call(true);
        }
        ..onTapUp = (details) {
          if (details.kind == PointerDeviceKind.touch) {
            _releaseHighlight = Timer(kAppQuickTapFeedback, () {
              _config.onHighlightChanged?.call(false);
            });
          } else {
            _config.onHighlightChanged?.call(false);
          }
        }
        ..onTapCancel = () {
          _config.onHighlightChanged?.call(false);
        }
        ..onTap = () {
          _config.onTap?.call();
        };
      recognizer.addPointer(event);
    }
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..isButton = true
      ..isEnabled = _config.enabled
      ..label = _config.label
      ..textDirection = _config.textDirection;
    if (_config.enabled && _config.onTap != null) {
      config.onTap = () => _config.onTap?.call();
    }
  }
}

class _ActionMotion {
  _ActionMotion(this._vsync, this._onChanged);

  final TickerProvider _vsync;
  final VoidCallback _onChanged;
  AnimationController? _scaleAnimation;
  AnimationController? _colorAnimation;
  bool hovered = false;
  bool pressed = false;
  double opacity = 1;
  double _targetScale = 1;
  Color? _fromColor;
  Color? _targetColor;

  double get scale => _scaleAnimation?.value ?? _targetScale;

  Color resolveColor(Color fallback) {
    final target = _targetColor ?? fallback;
    final from = _fromColor ?? target;
    return Color.lerp(from, target, _colorAnimation?.value ?? 1) ?? target;
  }

  void _setValueSilently(AnimationController? controller, double value) {
    if (controller == null) return;
    controller.removeListener(_onChanged);
    controller.value = value;
    controller.addListener(_onChanged);
  }

  void animateTo(
    double targetScale,
    Color targetColor,
    double targetOpacity,
    Duration duration, {
    required AppInteractionEffects effects,
  }) {
    var changedImmediately = false;
    if (opacity != targetOpacity) {
      opacity = targetOpacity;
      changedImmediately = true;
    }
    final curve = effects.cardFeedbackCurve;
    if (effects.animateDecorativeScale &&
        (_targetScale != targetScale || _scaleAnimation?.isAnimating == true)) {
      final from = scale;
      _targetScale = targetScale;
      if (duration == Duration.zero) {
        _setValueSilently(_scaleAnimation, targetScale);
        changedImmediately = true;
      } else {
        final controller = _scaleAnimation ??= AnimationController.unbounded(
          vsync: _vsync,
          value: from,
        )..addListener(_onChanged);
        unawaited(
          controller.animateTo(targetScale, duration: duration, curve: curve),
        );
      }
    }
    if (_targetColor == null || duration == Duration.zero) {
      if (_targetColor != targetColor || _fromColor != targetColor) {
        changedImmediately = true;
      }
      _fromColor = targetColor;
      _targetColor = targetColor;
      _setValueSilently(_colorAnimation, 1);
      if (changedImmediately) _onChanged();
      return;
    }
    if (_targetColor == targetColor &&
        (!effects.animateDecorativeScale ||
            _colorAnimation?.isAnimating != true)) {
      if (changedImmediately) _onChanged();
      return;
    }
    _fromColor = resolveColor(targetColor);
    _targetColor = targetColor;
    final controller = _colorAnimation ??= AnimationController(vsync: _vsync)
      ..addListener(_onChanged);
    _setValueSilently(controller, 0);
    if (changedImmediately) _onChanged();
    unawaited(controller.animateTo(1, duration: duration, curve: curve));
  }

  void dispose() {
    _scaleAnimation?.dispose();
    _colorAnimation?.dispose();
  }
}

class LibraryLikeCardText extends StatelessWidget {
  const LibraryLikeCardText({
    super.key,
    required this.text,
    required this.style,
    this.interactiveText,
    this.hasSearchTerms,
  });

  final String text;
  final TextStyle style;
  final Widget? interactiveText;
  final bool? hasSearchTerms;

  @override
  Widget build(BuildContext context) {
    final normalizedText = _normalizeSingleLineText(text);
    final platform =
        WorkCardThemeScope.maybeOf(context)?.platform ??
        Theme.of(context).platform;
    final animate =
        platform == TargetPlatform.windows &&
        !MarqueePauseScope.isPausedOf(context) &&
        !MediaQuery.disableAnimationsOf(context);
    final child =
        interactiveText ??
        _libraryLikeText(
          normalizedText,
          style: style,
          hasSearchTerms:
              hasSearchTerms ??
              SearchHighlightScope.lowerTermsOf(context).isNotEmpty,
          textContext: WorkCardThemeScope.readOf(context)?._textContext,
          maxLines: 1,
          softWrap: false,
          strutStyle: _libraryLikeFixedLineStrut(style),
          useCachedLeaf: false,
        );
    if (!animate) return child;
    return IgnorePointer(
      ignoring: interactiveText == null,
      child: MarqueeText(
        text: normalizedText,
        style: style,
        pauseDuration: const Duration(seconds: 1),
        edgePadding: 0,
        child: child,
      ),
    );
  }
}

class LibraryLikeMetadataWorkCardContent extends StatelessWidget {
  const LibraryLikeMetadataWorkCardContent({
    super.key,
    required this.title,
    this.titleFileName = false,
    required this.metadata,
    required this.voiceActorLabel,
    required this.circleLabel,
    required this.tagsLabel,
    required this.releaseDateLabel,
    required this.ratingLabel,
    this.userRatingLabel,
    this.reviewNoteLabel,
    required this.coverBuilder,
    this.listSeparator,
    this.tagSeparator = kLibraryLikeTagSeparator,
    this.loading = false,
    this.accentColor,
    this.trailingActions,
    this.displayMode = WorkLibraryDisplayMode.list,
    this.gridContentWidth,
    this.elementBuilder,
  });

  final String title;
  final bool titleFileName;
  final LibraryLikeInfoMetadata metadata;
  final String voiceActorLabel;
  final String circleLabel;
  final String tagsLabel;
  final String releaseDateLabel;
  final String ratingLabel;
  final String? userRatingLabel;
  final String? reviewNoteLabel;
  final String? listSeparator;
  final String tagSeparator;
  final bool loading;
  final Widget? trailingActions;
  final Widget Function(double coverWidth) coverBuilder;
  final Color? accentColor;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final LibraryLikeElementBuilder? elementBuilder;

  Widget _buildCard(
    BuildContext context, {
    required String resolvedTitle,
    required LibraryLikeInfoMetadata resolvedMetadata,
    String Function(String)? translateTag,
  }) {
    if (displayMode == WorkLibraryDisplayMode.grid) {
      return LibraryLikeSingleAudioGridCardContent(
        title: resolvedTitle,
        metadata: resolvedMetadata,
        voiceActorLabel: voiceActorLabel,
        circleLabel: circleLabel,
        tagsLabel: tagsLabel,
        releaseDateLabel: releaseDateLabel,
        ratingLabel: ratingLabel,
        userRatingLabel: userRatingLabel,
        reviewNoteLabel: reviewNoteLabel,
        listSeparator: listSeparator,
        loading: loading,
        coverBuilder: coverBuilder,
        accentColor: accentColor,
        trailingActions: trailingActions,
        translateTag: translateTag,
        elementBuilder: elementBuilder,
        contentWidth: gridContentWidth,
      );
    }
    return LibraryLikeWorkCardContent(
      title: resolvedTitle,
      lines: buildLibraryLikeInfoLines(
        context: context,
        metadata: resolvedMetadata,
        voiceActorLabel: voiceActorLabel,
        circleLabel: circleLabel,
        tagsLabel: tagsLabel,
        releaseDateLabel: releaseDateLabel,
        ratingLabel: ratingLabel,
        userRatingLabel: userRatingLabel,
        reviewNoteLabel: reviewNoteLabel,
        listSeparator: listSeparator,
        tagSeparator: tagSeparator,
        translateTag: translateTag,
      ),
      coverBuilder: coverBuilder,
      accentColor: accentColor,
      trailingActions: trailingActions,
      elementBuilder: elementBuilder,
    );
  }

  @override
  Widget build(BuildContext context) {
    final resolvedMetadata = loading
        ? LibraryLikeInfoMetadata(workCode: metadata.workCode)
        : metadata;
    if (!WorkPageTranslationBuilder.isEnabledOf(context)) {
      return _buildCard(
        context,
        resolvedTitle: title,
        resolvedMetadata: resolvedMetadata,
      );
    }
    final parts = textTranslationText(title, fileName: titleFileName);
    return WorkPageTranslationBuilder(
      texts: [parts.source, if (!loading) ...metadata.tags],
      builder: (context, translate, _) => _buildCard(
        context,
        resolvedTitle: '${translate(parts.source)}${parts.suffix}',
        resolvedMetadata: resolvedMetadata,
        translateTag: translate,
      ),
    );
  }
}

class LibraryLikeSingleAudioGridCardContent extends StatelessWidget {
  const LibraryLikeSingleAudioGridCardContent({
    super.key,
    required this.title,
    required this.metadata,
    required this.voiceActorLabel,
    required this.circleLabel,
    required this.tagsLabel,
    required this.releaseDateLabel,
    required this.ratingLabel,
    this.userRatingLabel,
    this.reviewNoteLabel,
    this.durationLabel,
    this.listSeparator,
    this.loading = false,
    this.coverBuilder,
    this.accentColor,
    this.titleLeading,
    this.translateTag,
    this.trailingActions,
    this.elementBuilder,
    this.contentWidth,
  });

  final String title;
  final LibraryLikeInfoMetadata metadata;
  final String voiceActorLabel;
  final String circleLabel;
  final String tagsLabel;
  final String releaseDateLabel;
  final String ratingLabel;
  final String? userRatingLabel;
  final String? reviewNoteLabel;
  final String? durationLabel;
  final String? listSeparator;
  final bool loading;
  final Widget Function(double coverWidth)? coverBuilder;
  final Color? accentColor;
  final Widget? titleLeading;
  final String Function(String)? translateTag;
  final Widget? trailingActions;
  final LibraryLikeElementBuilder? elementBuilder;
  final double? contentWidth;

  @override
  Widget build(BuildContext context) {
    final inheritedScope = WorkCardThemeScope.maybeOf(context);
    final inheritedContext = inheritedScope?._textContext;
    final textContext = inheritedContext ?? _CardTextContext.of(context);
    final cs = textContext.colorScheme;
    final textDirection = textContext.textDirection;
    final resolvedAccent = accentColor ?? cs.primary;
    final separator = listSeparator ?? _defaultListSeparator(context);
    final titleStyle = textContext.gridTitleStyle;
    final infoStyle = textContext.gridInfoStyle;
    final tagStyle = textContext.gridTagStyle;
    final footerColor = textContext.gridFooterColor;
    final footerStyle = textContext.gridFooterStyle;
    final highlightFooterStyle = accentColor == null
        ? textContext.gridHighlightFooterStyle
        : footerStyle.copyWith(
            color: resolvedAccent,
            fontWeight: FontWeight.w700,
          );

    final normalizedTitle = _normalizeSingleLineText(title);
    final circle = metadata.circleName.trim();
    final workCode = metadata.workCode.trim();
    final hasRjPrefix = workCode.toUpperCase().startsWith('RJ');
    final voiceActors = _normalizeLibraryLikeList(metadata.voiceActors);
    final tags = _libraryLikeTagElements(metadata.tags, translateTag);
    final ratingText = formatLibraryLikeRating(metadata.rating);
    final releaseDateText = formatLibraryLikeDate(metadata.releaseDate);
    final hasUserRating =
        metadata.userRating != null &&
        metadata.userRating! >= 1 &&
        metadata.userRating! <= 5;
    final hasReviewNote = metadata.hasReviewNote;
    final durationText =
        metadata.duration != null && metadata.duration! > Duration.zero
        ? formatDurationCompact(metadata.duration!)
        : '';
    final hasLeftFooter =
        ratingText.isNotEmpty ||
        hasUserRating ||
        hasReviewNote ||
        durationText.isNotEmpty;
    final leftFooterItemCount =
        (ratingText.isNotEmpty ? 1 : 0) +
        (hasUserRating ? 1 : 0) +
        (hasReviewNote ? 1 : 0) +
        (durationText.isNotEmpty ? 1 : 0);
    final hasFooter = !loading && (hasLeftFooter || releaseDateText.isNotEmpty);

    final infoLineHeight = textContext.gridInfoLineHeight;
    final hasSearchTerms = SearchHighlightScope.lowerTermsOf(
      context,
    ).isNotEmpty;

    Widget buildGridIconBox(String label, IconData icon) => SizedBox(
      width: 12,
      height: infoLineHeight,
      child: Center(
        child: _LazyCardTooltip(
          message: label,
          textDirection: textDirection,
          child: _CompactCardIcon(
            icon,
            size: 12,
            color: resolvedAccent,
            textDirection: textDirection,
          ),
        ),
      ),
    );

    List<Widget> buildLeftFooterItem({
      required bool leadingGap,
      required String tooltip,
      required IconData icon,
      required Color color,
      String? value,
      TextStyle? textStyle,
      bool searchable = true,
      bool wrapElement = true,
    }) => [
      if (leadingGap) const SizedBox(width: AppSpacing.tight),
      _LazyCardTooltip(
        message: tooltip,
        textDirection: textDirection,
        child: _CompactCardIcon(
          icon,
          size: 12,
          color: color,
          textDirection: textDirection,
        ),
      ),
      if (value != null) ...[
        const SizedBox(width: AppSpacing.micro),
        wrapElement
            ? _libraryLikeElement(
                elementBuilder,
                value,
                _libraryLikeText(
                  value,
                  hasSearchTerms: searchable && hasSearchTerms,
                  textContext: textContext,
                  maxLines: 1,
                  softWrap: false,
                  style: textStyle!,
                ),
              )
            : _libraryLikeText(
                value,
                hasSearchTerms: searchable && hasSearchTerms,
                textContext: textContext,
                maxLines: 1,
                softWrap: false,
                style: textStyle!,
              ),
      ],
    ];

    Widget buildForWidth(double cardWidth) {
      final titleWidget = _libraryLikeText(
        normalizedTitle,
        style: titleStyle,
        hasSearchTerms: hasSearchTerms,
        textContext: textContext,
        maxLines: 3,
        softWrap: true,
      );

      final maxWorkCodeWidth = circle.isNotEmpty
          ? math.min(
              math.max(0.0, cardWidth - 23),
              math.max(84.0, cardWidth * 0.55),
            )
          : cardWidth;

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (coverBuilder != null) ...[
            coverBuilder!(cardWidth),
            const SizedBox(height: AppSpacing.tight),
          ],
          if (titleLeading == null)
            titleWidget
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                titleLeading!,
                Expanded(child: titleWidget),
              ],
            ),
          if (circle.isNotEmpty || workCode.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xxs),
            Row(
              children: [
                if (circle.isNotEmpty) ...[
                  _LazyCardTooltip(
                    message: circleLabel,
                    textDirection: textDirection,
                    child: _CompactCardIcon(
                      Icons.storefront_rounded,
                      size: 12,
                      color: resolvedAccent,
                      textDirection: textDirection,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: _libraryLikeElement(
                        elementBuilder,
                        circle,
                        _libraryLikeText(
                          circle,
                          style: infoStyle,
                          hasSearchTerms: hasSearchTerms,
                          textContext: textContext,
                          maxLines: 1,
                          softWrap: false,
                        ),
                        kind: LibraryLikeElementKind.circle,
                      ),
                    ),
                  ),
                  if (workCode.isNotEmpty)
                    const SizedBox(width: AppSpacing.tight),
                ],
                if (workCode.isNotEmpty)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxWorkCodeWidth),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: circle.isNotEmpty
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: _libraryLikeElement(
                        elementBuilder,
                        workCode,
                        _libraryLikeWorkCodeText(
                          context: context,
                          workCode: workCode,
                          hasRjPrefix: hasRjPrefix,
                          showSearchHighlight: false,
                          style: infoStyle,
                          colorScheme: cs,
                          overflow: TextOverflow.visible,
                          textContext: textContext,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (!loading && voiceActors.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xxs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                buildGridIconBox(
                  voiceActorLabel,
                  Icons.record_voice_over_rounded,
                ),
                const SizedBox(width: AppSpacing.xxs),
                Expanded(
                  child: elementBuilder == null
                      ? _libraryLikeText(
                          voiceActors.join(separator),
                          style: infoStyle,
                          hasSearchTerms: hasSearchTerms,
                          textContext: textContext,
                          maxLines: null,
                          softWrap: true,
                          overflow: TextOverflow.visible,
                        )
                      : _libraryLikeElementSequence(
                          context,
                          elements: [
                            for (final actor in voiceActors)
                              (text: actor, value: actor),
                          ],
                          separator: separator,
                          elementBuilder: elementBuilder!,
                          style: infoStyle,
                          hasSearchTerms: hasSearchTerms,
                          textContext: textContext,
                          wrap: true,
                          elementKind: LibraryLikeElementKind.voiceActor,
                        ),
                ),
              ],
            ),
          ],
          if (!loading && tags.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xxs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                buildGridIconBox(tagsLabel, Icons.local_offer_rounded),
                const SizedBox(width: AppSpacing.xxs),
                Expanded(
                  child: tags.length == 1
                      ? Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: _libraryLikeElement(
                            elementBuilder,
                            tags.first.value,
                            _libraryLikeText(
                              tags.first.text,
                              style: tagStyle,
                              hasSearchTerms: hasSearchTerms,
                              textContext: textContext,
                              maxLines: null,
                              softWrap: true,
                              overflow: TextOverflow.visible,
                            ),
                            kind: LibraryLikeElementKind.tag,
                          ),
                        )
                      : Wrap(
                          spacing: AppSpacing.tight,
                          runSpacing: AppSpacing.micro,
                          children: [
                            for (final tag in tags)
                              _libraryLikeElement(
                                elementBuilder,
                                tag.value,
                                _libraryLikeText(
                                  tag.text,
                                  style: tagStyle,
                                  hasSearchTerms: hasSearchTerms,
                                  textContext: textContext,
                                  maxLines: null,
                                  softWrap: true,
                                  overflow: TextOverflow.visible,
                                ),
                                kind: LibraryLikeElementKind.tag,
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ],
          if (loading) ...[
            const SizedBox(height: AppSpacing.xxs),
            Align(
              alignment: Alignment.centerLeft,
              child: _CompactCardIcon(
                Icons.hourglass_top_rounded,
                size: 12,
                color: resolvedAccent,
                textDirection: textDirection,
              ),
            ),
          ],
          if (hasFooter || trailingActions != null) ...[
            const SizedBox(height: AppSpacing.tight),
            Builder(
              builder: (_) {
                final leftFooterItems = hasFooter && hasLeftFooter
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (ratingText.isNotEmpty)
                            ...buildLeftFooterItem(
                              leadingGap: false,
                              tooltip: ratingLabel,
                              icon: Icons.star_rounded,
                              color: footerColor,
                              value: ratingText,
                              textStyle: footerStyle,
                            ),
                          if (hasUserRating)
                            ...buildLeftFooterItem(
                              leadingGap: ratingText.isNotEmpty,
                              tooltip: userRatingLabel ?? ratingLabel,
                              icon: Icons.star_rounded,
                              color: resolvedAccent,
                              value: '${metadata.userRating}',
                              textStyle: highlightFooterStyle,
                            ),
                          if (hasReviewNote)
                            ...buildLeftFooterItem(
                              leadingGap:
                                  ratingText.isNotEmpty || hasUserRating,
                              tooltip: reviewNoteLabel ?? '',
                              icon: Icons.notes_rounded,
                              color: resolvedAccent,
                            ),
                          if (durationText.isNotEmpty)
                            ...buildLeftFooterItem(
                              leadingGap:
                                  ratingText.isNotEmpty ||
                                  hasUserRating ||
                                  hasReviewNote,
                              tooltip: durationLabel ?? '',
                              icon: Icons.schedule_rounded,
                              color: footerColor,
                              value: durationText,
                              textStyle: footerStyle,
                              searchable: false,
                              wrapElement: false,
                            ),
                        ],
                      )
                    : null;
                final releaseDateWidget =
                    hasFooter && releaseDateText.isNotEmpty
                    ? _LazyCardTooltip(
                        message: releaseDateLabel,
                        textDirection: textDirection,
                        child: _libraryLikeElement(
                          elementBuilder,
                          releaseDateText,
                          _libraryLikeText(
                            releaseDateText,
                            hasSearchTerms: hasSearchTerms,
                            textContext: textContext,
                            maxLines: 1,
                            softWrap: false,
                            style: footerStyle,
                          ),
                        ),
                      )
                    : null;
                final actionsWidget = trailingActions;
                final stackFooter =
                    leftFooterItems != null &&
                    releaseDateWidget != null &&
                    cardWidth > 0 &&
                    (cardWidth < 130 ||
                        (textContext.textScaler.scale(11) > 13.5 &&
                            cardWidth < 210));
                if (stackFooter) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: leftFooterItems,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.micro),
                      Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: releaseDateWidget,
                              ),
                            ),
                          ),
                          if (actionsWidget != null) ...[
                            const SizedBox(width: AppSpacing.xxs),
                            actionsWidget,
                          ],
                        ],
                      ),
                    ],
                  );
                }
                final roomyFooter =
                    cardWidth >= 180 && textContext.textScaler.scale(11) <= 12;
                final skipLeftFittedBox =
                    roomyFooter &&
                    leftFooterItemCount <= 1 &&
                    durationText.isEmpty;
                final skipDateFittedBox =
                    roomyFooter && leftFooterItemCount <= 1;
                return Row(
                  children: [
                    if (leftFooterItems != null)
                      Expanded(
                        flex: releaseDateWidget != null
                            ? (leftFooterItemCount > 1 ? 5 : 2)
                            : 1,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: skipLeftFittedBox
                              ? leftFooterItems
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: leftFooterItems,
                                ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (leftFooterItems != null && releaseDateWidget != null)
                      const SizedBox(width: AppSpacing.tight),
                    if (releaseDateWidget != null)
                      Expanded(
                        flex: leftFooterItems != null
                            ? (leftFooterItemCount > 1 ? 4 : 3)
                            : 2,
                        child: skipDateFittedBox
                            ? Align(
                                alignment: Alignment.centerRight,
                                child: releaseDateWidget,
                              )
                            : FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: releaseDateWidget,
                              ),
                      ),
                    if (actionsWidget != null) ...[
                      if (hasFooter) const SizedBox(width: AppSpacing.xxs),
                      actionsWidget,
                    ],
                  ],
                );
              },
            ),
          ],
        ],
      );
    }

    final knownWidth = contentWidth;
    final body = knownWidth != null
        ? buildForWidth(knownWidth)
        : LayoutBuilder(
            builder: (context, constraints) => buildForWidth(
              constraints.maxWidth.isFinite ? constraints.maxWidth : 0.0,
            ),
          );
    if (inheritedScope != null ||
        (elementBuilder == null && trailingActions == null)) {
      return body;
    }
    return textContext.wrapWithScope(body);
  }
}

class LibraryLikeSingleAudioCardContent extends StatelessWidget {
  const LibraryLikeSingleAudioCardContent({
    super.key,
    required this.title,
    required this.lines,
    this.accentColor,
    this.trailingActions,
    this.titleLeading,
    this.elementBuilder,
  });

  final String title;
  final List<LibraryLikeInfoLineData> lines;
  final Color? accentColor;
  final Widget? trailingActions;
  final Widget? titleLeading;
  final LibraryLikeElementBuilder? elementBuilder;

  @override
  Widget build(BuildContext context) => _wrapCardMarqueeScope(
    context,
    _LibraryLikeCardInfo(
      title: title,
      lines: lines,
      accentColor: accentColor,
      trailingActions: trailingActions,
      titleLeading: titleLeading,
      elementBuilder: elementBuilder,
    ),
  );
}

class LibraryLikeDetailInfoLine extends StatelessWidget {
  static const int _maxLines = 5;

  const LibraryLikeDetailInfoLine({
    super.key,
    required this.label,
    required this.icon,
    required this.text,
    required this.style,
    required this.loading,
    this.lines = 1,
    this.accentColor,
    this.enableMarquee = true,
    this.trailingText = '',
    this.elements = const [],
    this.separator = '',
    this.elementKind = LibraryLikeElementKind.other,
    this.elementBuilder,
    this.hasSearchTerms,
  });

  final String label;
  final IconData icon;
  final String text;
  final TextStyle style;
  final bool loading;
  final int lines;
  final Color? accentColor;
  final bool enableMarquee;
  final String trailingText;
  final List<({String text, String value})> elements;
  final String separator;
  final LibraryLikeElementKind elementKind;
  final LibraryLikeElementBuilder? elementBuilder;
  final bool? hasSearchTerms;

  @override
  Widget build(BuildContext context) {
    final textContext = WorkCardThemeScope.readOf(context)?._textContext;
    final cs = (textContext?.theme ?? Theme.of(context)).colorScheme;
    final textDirection = textContext?.textDirection ?? TextDirection.ltr;
    final lineCount = lines.clamp(1, _maxLines);
    final hasRjPrefix = trailingText.toUpperCase().startsWith('RJ');
    final showSearchHighlight =
        hasSearchTerms ?? SearchHighlightScope.lowerTermsOf(context).isNotEmpty;
    final bool usePrecomputedStyles =
        textContext != null && identical(style, textContext.listInfoStyle);
    final fixedStyle = usePrecomputedStyles
        ? (icon == Icons.local_offer_rounded
              ? textContext.listTagFixedStyle
              : textContext.listInfoFixedStyle)
        : _libraryLikeFixedLineStyle(
            icon == Icons.local_offer_rounded
                ? style.copyWith(
                    color: Color.lerp(
                      style.color,
                      cs.onSurfaceVariant.withValues(
                        alpha:
                            (textContext?.highContrast ??
                                AppDesignTokens.of(context).highContrast)
                            ? 1
                            : 0.6,
                      ),
                      0.5,
                    ),
                  )
                : style,
          );
    final fixedStrut = usePrecomputedStyles
        ? (icon == Icons.local_offer_rounded
              ? textContext.listTagStrut
              : textContext.listInfoStrut)
        : _libraryLikeFixedLineStrut(fixedStyle);
    Widget buildValue(String value) => loading
        ? Align(
            alignment: Alignment.centerLeft,
            child: _CompactCardIcon(
              Icons.hourglass_top_rounded,
              size: 12,
              color: accentColor ?? cs.primary,
              textDirection: textDirection,
            ),
          )
        : lineCount > 1
        ? _LibraryLikeMultiLineInfoText(
            text: value,
            style: fixedStyle,
            lines: lineCount,
            enableMarquee: enableMarquee,
          )
        : LibraryLikeCardText(
            text: value,
            style: fixedStyle,
            hasSearchTerms: showSearchHighlight,
            interactiveText: elementBuilder == null || value.isEmpty
                ? null
                : _libraryLikeElementSequence(
                    context,
                    elements: elements.isEmpty
                        ? [(text: value, value: value)]
                        : elements,
                    separator: separator,
                    elementBuilder: elementBuilder!,
                    style: fixedStyle,
                    hasSearchTerms: showSearchHighlight,
                    textContext: textContext,
                    strutStyle: fixedStrut,
                    elementKind: elementKind,
                  ),
          );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (text.isNotEmpty || trailingText.isEmpty || loading) ...[
          SizedBox(
            width: 11,
            height: _libraryLikeInfoLineHeight,
            child: _LazyCardTooltip(
              message: label,
              textDirection: textDirection,
              child: Center(
                child: _CompactCardIcon(
                  icon,
                  size: 11,
                  color: accentColor ?? cs.primary,
                  textDirection: textDirection,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(flex: 2, child: buildValue(text)),
        ],
        if (!loading && trailingText.isNotEmpty) ...[
          if (text.isNotEmpty) const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.topRight,
              child: _libraryLikeElement(
                elementBuilder,
                trailingText,
                _libraryLikeWorkCodeText(
                  context: context,
                  workCode: trailingText,
                  hasRjPrefix: hasRjPrefix,
                  showSearchHighlight: showSearchHighlight,
                  style: usePrecomputedStyles
                      ? textContext.listWorkCodeStyle
                      : fixedStyle.copyWith(color: cs.onSurfaceVariant),
                  colorScheme: cs,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: fixedStrut,
                  textContext: textContext,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _LibraryLikeMultiLineInfoText extends StatelessWidget {
  const _LibraryLikeMultiLineInfoText({
    required this.text,
    required this.style,
    required this.lines,
    required this.enableMarquee,
  });

  final String text;
  final TextStyle style;
  final int lines;
  final bool enableMarquee;

  @override
  Widget build(BuildContext context) {
    if (lines == 2 && enableMarquee) {
      final splitLines = _splitLibraryLikeName(text);
      if (splitLines.$2.isNotEmpty) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LibraryLikeMarqueeLine(
              text: splitLines.$1,
              style: style,
              enableMarquee: enableMarquee,
              height: _libraryLikeInfoLineHeight,
            ),
            LibraryLikeMarqueeLine(
              text: splitLines.$2,
              style: style,
              enableMarquee: enableMarquee,
              height: _libraryLikeInfoLineHeight,
            ),
          ],
        );
      }
    }

    return SearchHighlightedText(
      text: text,
      maxLines: lines,
      softWrap: true,
      style: style,
      strutStyle: _libraryLikeFixedLineStrut(style),
    );
  }
}

TextStyle _libraryLikeFixedLineStyle(TextStyle style) {
  final fontSize = style.fontSize;
  if (fontSize == null || fontSize <= 0) return style;
  return style.copyWith(height: _libraryLikeInfoLineHeight / fontSize);
}

StrutStyle? _libraryLikeFixedLineStrut(TextStyle style) {
  final fontSize = style.fontSize;
  if (fontSize == null || fontSize <= 0) return null;
  return StrutStyle(
    fontSize: fontSize,
    height: _libraryLikeInfoLineHeight / fontSize,
    forceStrutHeight: true,
  );
}

class LibraryLikeMarqueeLine extends StatelessWidget {
  const LibraryLikeMarqueeLine({
    super.key,
    required this.text,
    required this.style,
    this.enableMarquee = true,
    this.height = 16,
  });

  final String text;
  final TextStyle style;
  final bool enableMarquee;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: height,
      child: enableMarquee
          ? MarqueeText(text: text, style: style, scrollSpeed: 26)
          : SearchHighlightedText(text: text, maxLines: 1, style: style),
    );
  }
}

(String, String) _splitLibraryLikeName(String value) {
  final text = value.trim();
  if (text.length <= 18) {
    return (text, '');
  }

  final middle = text.length ~/ 2;
  var splitIndex = middle;
  var bestDistance = text.length;
  for (var i = 1; i < text.length - 1; i++) {
    final char = text[i];
    if (!_isLibraryLikeSplitChar(char)) {
      continue;
    }
    final distance = (i - middle).abs();
    if (distance < bestDistance) {
      bestDistance = distance;
      splitIndex = i + 1;
    }
  }

  final first = text.substring(0, splitIndex).trim();
  final second = text.substring(splitIndex).trim();
  if (first.isEmpty || second.isEmpty) {
    return (text, '');
  }
  return (first, second);
}

bool _isLibraryLikeSplitChar(String char) {
  const separators = <String>{
    ' ',
    '_',
    '-',
    '.',
    ',',
    '/',
    '\uFF0C',
    '\u3001',
    '\uFF08',
    '\uFF09',
    '(',
    ')',
    '[',
    ']',
    '\u3010',
    '\u3011',
    '+',
  };
  return separators.contains(char);
}

/// Lightweight [Tooltip] subclass for scrolling library cards.
/// Avoids eagerly mounting [RawTooltip], [OverlayPortal], [MouseRegion],
/// [Listener], and a [TickerProviderStateMixin] on every card icon while
/// preserving hover tooltips, semantics tooltips, and `find.byTooltip` lookup.
/// Touch long-press never shows the tooltip.
class _LazyCardTooltip extends Tooltip {
  const _LazyCardTooltip({
    required String super.message,
    super.child,
    bool includeSemantics = true,
    this.textDirection,
  }) : _includeSemantics = includeSemantics,
       super(excludeFromSemantics: true);

  final bool _includeSemantics;
  final TextDirection? textDirection;

  @override
  State<Tooltip> createState() => _LazyCardTooltipState();
}

@visibleForTesting
int debugLazyCardTooltipScrollListenerCount = 0;

class _LazyCardTooltipState extends State<_LazyCardTooltip>
    with WidgetsBindingObserver {
  Timer? _showTimer;
  OverlayEntry? _entry;
  bool _entryRebuildScheduled = false;
  bool _hovered = false;
  bool _observingLifecycle = false;
  ValueListenable<bool>? _scrolling;

  String get _message => widget.message ?? '';

  void _attachLifecycleObserver() {
    if (_observingLifecycle) return;
    _observingLifecycle = true;
    WidgetsBinding.instance.addObserver(this);
  }

  void _detachLifecycleObserver() {
    if (!_observingLifecycle) return;
    _observingLifecycle = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _dismissAll();
    }
  }

  void _dismissAll() {
    _hovered = false;
    _cancelTimers();
    _removeEntry();
    _detachScrollListener();
    _detachLifecycleObserver();
  }

  void _handleScrollingChanged() {
    if (_scrolling?.value == true) {
      _cancelTimers();
      _removeEntry();
      if (!_hovered) {
        _detachScrollListener();
      }
    }
  }

  void _attachScrollListener() {
    final nextScrolling = ScrollActivityGate.scrollingListenableOf(context);
    if (identical(_scrolling, nextScrolling)) return;
    if (_scrolling != null) {
      _scrolling!.removeListener(_handleScrollingChanged);
      assert(() {
        debugLazyCardTooltipScrollListenerCount--;
        return true;
      }());
    }
    _scrolling = nextScrolling;
    if (nextScrolling != null) {
      nextScrolling.addListener(_handleScrollingChanged);
      assert(() {
        debugLazyCardTooltipScrollListenerCount++;
        return true;
      }());
    }
  }

  void _detachScrollListener() {
    final current = _scrolling;
    if (current == null) return;
    current.removeListener(_handleScrollingChanged);
    _scrolling = null;
    assert(() {
      debugLazyCardTooltipScrollListenerCount--;
      return true;
    }());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hovered || _entry != null || _scrolling != null) {
      final inactive =
          !TooltipVisibility.of(context) ||
          !TickerMode.valuesOf(context).enabled ||
          ModalRoute.isCurrentOf(context) == false;
      if (inactive) {
        _dismissAll();
        return;
      }
      _attachScrollListener();
    }
    _markEntryNeedsBuild();
  }

  void _markEntryNeedsBuild() {
    final entry = _entry;
    if (entry == null) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_entryRebuildScheduled) return;
      _entryRebuildScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _entryRebuildScheduled = false;
        if (mounted && identical(_entry, entry)) {
          entry.markNeedsBuild();
        }
      });
      return;
    }
    entry.markNeedsBuild();
  }

  void _cancelTimers() {
    _showTimer?.cancel();
    _showTimer = null;
  }

  void _removeEntry() {
    _entryRebuildScheduled = false;
    final entry = _entry;
    if (entry == null) return;
    _entry = null;
    entry
      ..remove()
      ..dispose();
  }

  void _handlePointerDown() {
    _cancelTimers();
    _removeEntry();
    if (!_hovered) {
      _detachScrollListener();
    }
  }

  void _handleHoverChanged(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    if (!hovered) {
      _cancelTimers();
      _removeEntry();
      _detachScrollListener();
      _detachLifecycleObserver();
      return;
    }
    if (!mounted ||
        _message.isEmpty ||
        !TooltipVisibility.of(context) ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false) {
      _hovered = false;
      return;
    }
    if (ScrollActivityGate.isScrollingWithoutDependencyOf(context)) {
      return;
    }
    _attachScrollListener();
    _attachLifecycleObserver();
    _cancelTimers();
    final wait =
        TooltipTheme.of(context).waitDuration ??
        const Duration(milliseconds: 600);
    _showTimer = Timer(wait, () {
      _showTimer = null;
      if (mounted &&
          _hovered &&
          TooltipVisibility.of(context) &&
          TickerMode.valuesOf(context).enabled &&
          ModalRoute.isCurrentOf(context) != false &&
          !ScrollActivityGate.isScrollingWithoutDependencyOf(context)) {
        _showOverlay();
      }
    });
  }

  void _showOverlay() {
    if (!mounted || _message.isEmpty) return;
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final overlayBox = overlay?.context.findRenderObject() as RenderBox?;
    if (box == null ||
        !box.attached ||
        !box.hasSize ||
        overlay == null ||
        overlayBox == null ||
        !overlayBox.hasSize) {
      return;
    }
    _removeEntry();
    final target = box.localToGlobal(
      box.size.center(Offset.zero),
      ancestor: overlayBox,
    );

    final entry = OverlayEntry(
      builder: (_) {
        if (!mounted || _message.isEmpty) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final tooltipTheme = TooltipTheme.of(context);
        final decoration =
            tooltipTheme.decoration ??
            BoxDecoration(
              color: cs.inverseSurface.withValues(alpha: 0.94),
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusSmall,
              ),
            );
        final textStyle =
            tooltipTheme.textStyle ??
            theme.textTheme.bodyMedium?.copyWith(
              color: cs.onInverseSurface,
              fontSize: 12,
            );
        final padding =
            tooltipTheme.padding ??
            const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: AppSpacing.tight,
            );
        final verticalOffset = tooltipTheme.verticalOffset ?? 20.0;
        final preferBelow = tooltipTheme.preferBelow ?? true;
        final margin =
            (tooltipTheme.margin ?? const EdgeInsets.all(AppSpacing.xs))
                .resolve(Directionality.of(context));
        final constraints =
            tooltipTheme.constraints ?? const BoxConstraints(minHeight: 24);
        return Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: CustomSingleChildLayout(
                delegate: _LazyTooltipPositionDelegate(
                  target: target,
                  verticalOffset: verticalOffset,
                  preferBelow: preferBelow,
                  margin: margin.horizontal / 2,
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: ConstrainedBox(
                    constraints: constraints,
                    child: DecoratedBox(
                      decoration: decoration,
                      child: Padding(
                        padding: padding,
                        child: Text(_message, style: textStyle),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    _entry = entry;
    overlay.insert(entry);
  }

  @override
  void didUpdateWidget(covariant _LazyCardTooltip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message) {
      if (_message.isEmpty) {
        _hovered = false;
        _cancelTimers();
        _removeEntry();
        _detachScrollListener();
      } else {
        _markEntryNeedsBuild();
      }
    }
  }

  @override
  void deactivate() {
    _dismissAll();
    super.deactivate();
  }

  @override
  void dispose() {
    _dismissAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _LazyTooltipTrigger(
      message: _message,
      includeSemantics: widget._includeSemantics,
      textDirection:
          widget.textDirection ??
          Directionality.maybeOf(context) ??
          TextDirection.ltr,
      onHoverChanged: _handleHoverChanged,
      onPointerDown: _handlePointerDown,
      child: widget.child,
    );
  }
}

class _LazyTooltipTrigger extends SingleChildRenderObjectWidget {
  const _LazyTooltipTrigger({
    required this.message,
    required this.includeSemantics,
    required this.textDirection,
    required this.onHoverChanged,
    required this.onPointerDown,
    super.child,
  });

  final String message;
  final bool includeSemantics;
  final TextDirection textDirection;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onPointerDown;

  @override
  _RenderLazyTooltipTrigger createRenderObject(BuildContext context) =>
      _RenderLazyTooltipTrigger(
        message: message,
        includeSemantics: includeSemantics,
        textDirection: textDirection,
        onHoverChanged: onHoverChanged,
        onPointerDown: onPointerDown,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLazyTooltipTrigger renderObject,
  ) {
    renderObject.update(
      message: message,
      includeSemantics: includeSemantics,
      textDirection: textDirection,
      onHoverChanged: onHoverChanged,
      onPointerDown: onPointerDown,
    );
  }
}

class _RenderLazyTooltipTrigger extends RenderProxyBox
    implements MouseTrackerAnnotation {
  _RenderLazyTooltipTrigger({
    required String message,
    required bool includeSemantics,
    required TextDirection textDirection,
    required ValueChanged<bool> onHoverChanged,
    required VoidCallback onPointerDown,
  }) : _message = message,
       _includeSemantics = includeSemantics,
       _textDirection = textDirection,
       _onHoverChanged = onHoverChanged,
       _onPointerDown = onPointerDown;

  String _message;
  bool _includeSemantics;
  TextDirection _textDirection;
  ValueChanged<bool> _onHoverChanged;
  VoidCallback _onPointerDown;

  void update({
    required String message,
    required bool includeSemantics,
    required TextDirection textDirection,
    required ValueChanged<bool> onHoverChanged,
    required VoidCallback onPointerDown,
  }) {
    final semanticsChanged =
        _message != message ||
        _includeSemantics != includeSemantics ||
        _textDirection != textDirection;
    _message = message;
    _includeSemantics = includeSemantics;
    _textDirection = textDirection;
    _onHoverChanged = onHoverChanged;
    _onPointerDown = onPointerDown;
    if (semanticsChanged) {
      markNeedsSemanticsUpdate();
    }
  }

  @override
  bool get validForMouseTracker => attached && _message.isNotEmpty;

  @override
  MouseCursor get cursor => MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter =>
      _message.isNotEmpty ? _handleEnter : null;

  @override
  PointerExitEventListener? get onExit =>
      _message.isNotEmpty ? _handleExit : null;

  void _handleEnter(PointerEnterEvent _) => _onHoverChanged(true);

  void _handleExit(PointerExitEvent _) => _onHoverChanged(false);

  @override
  bool hitTestSelf(Offset position) => _message.isNotEmpty;

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (event is PointerDownEvent && _message.isNotEmpty) {
      _onPointerDown();
    }
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_includeSemantics && _message.isNotEmpty) {
      config
        ..tooltip = _message
        ..textDirection = _textDirection;
    }
  }
}

class _LazyTooltipPositionDelegate extends SingleChildLayoutDelegate {
  const _LazyTooltipPositionDelegate({
    required this.target,
    required this.verticalOffset,
    required this.preferBelow,
    required this.margin,
  });

  final Offset target;
  final double verticalOffset;
  final bool preferBelow;
  final double margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.max(0.0, constraints.maxWidth - margin * 2);
    final maxHeight = math.max(0.0, constraints.maxHeight - margin * 2);
    return BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: target,
    verticalOffset: verticalOffset,
    preferBelow: preferBelow,
    margin: margin,
  );

  @override
  bool shouldRelayout(_LazyTooltipPositionDelegate oldDelegate) =>
      target != oldDelegate.target ||
      verticalOffset != oldDelegate.verticalOffset ||
      preferBelow != oldDelegate.preferBelow ||
      margin != oldDelegate.margin;
}
