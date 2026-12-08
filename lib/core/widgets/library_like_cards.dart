import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'app_buttons.dart';
import 'interaction_effects.dart';
import '../../app/theme/app_styles.dart';
import '../media/time_text_formatters.dart';
import '../translation/text_translation_service.dart';
import '../ui/visual_settings_providers.dart' show WorkLibraryDisplayMode;
import 'async_cover_image.dart';
import 'marquee_text.dart';
import 'scroll_activity_gate.dart';
import 'search_highlight.dart';
import 'shimmer_loading.dart';
import 'sliver_masonry_grid.dart';
import 'page_translation_scope.dart';

const _libraryLikeInfoLineHeight = LibraryLikeCardMetrics.contentHeight / 5;

const double kResponsiveLibraryCardMinWidth = 420;
const double kResponsiveLibraryGridMinWidth = 188;
const double kResponsiveLibraryCardSpacing = 8;
const String kLibraryLikeTagSeparator = '   ';

int responsiveLibraryCardColumnCount(double availableWidth) {
  if (!availableWidth.isFinite || availableWidth <= 0) return 1;
  final count =
      ((availableWidth + kResponsiveLibraryCardSpacing) /
              (kResponsiveLibraryCardMinWidth + kResponsiveLibraryCardSpacing))
          .floor();
  return count < 1 ? 1 : count;
}

int responsiveLibraryGridColumnCount(double availableWidth) {
  if (!availableWidth.isFinite || availableWidth <= 0) return 2;
  final count = (availableWidth / kResponsiveLibraryGridMinWidth).floor();
  return count < 2 ? 2 : count;
}

double responsiveLibraryGridCardWidth(
  double availableWidth, {
  required int columnCount,
  double horizontalPadding = LibraryLikeCardMetrics.listHorizontalPadding * 2,
}) {
  final usableWidth = math.max(0.0, availableWidth - horizontalPadding);
  return columnCount <= 0 ? usableWidth : usableWidth / columnCount;
}

class LibraryLikeCardMetrics {
  const LibraryLikeCardMetrics._();

  static const double coverHeight = 90;
  static const double contentHeight = coverHeight;
  static const double rootTileHeight = contentHeight + coverDistance * 2;
  static const double coverAspectRatio = kStandardCoverAspectRatio;
  static const double coverRadius = 8;
  static const double coverDistance = AppSpacing.xs;
  static const double cardRadius = coverRadius + coverDistance;
  static const double listHorizontalPadding = AppSpacing.xs;
  static const EdgeInsets rootTilePadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.xs,
  );

  static const RoundedRectangleBorder cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(cardRadius)),
  );
}

class LibraryLikeSkeletonCard extends StatelessWidget {
  const LibraryLikeSkeletonCard({super.key, this.animate = true});

  final bool animate;

  @override
  Widget build(BuildContext context) {
    const coverWidth =
        LibraryLikeCardMetrics.coverHeight *
        LibraryLikeCardMetrics.coverAspectRatio;
    const content = Padding(
      padding: EdgeInsets.all(8),
      child: SizedBox(
        height: LibraryLikeCardMetrics.contentHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ShimmerContainer(
              width: coverWidth,
              height: LibraryLikeCardMetrics.coverHeight,
              borderRadius: LibraryLikeCardMetrics.coverRadius,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _SkeletonInfoLine(textWidth: double.infinity),
                  _SkeletonInfoLine(icon: true, textWidth: 110),
                  _SkeletonInfoLine(icon: true, textWidth: 140),
                  _SkeletonInfoLine(icon: true, textWidth: 160),
                  SizedBox(
                    height: _libraryLikeInfoLineHeight,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: ShimmerContainer(
                        width: 140,
                        height: 9,
                        borderRadius: 4,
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
    return const Card(
      margin: EdgeInsets.zero,
      shape: LibraryLikeCardMetrics.cardShape,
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
    return SizedBox(
      height: _libraryLikeInfoLineHeight,
      child: Row(
        children: [
          if (icon) ...[
            const ShimmerContainer(width: 11, height: 11, borderRadius: 4),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ShimmerContainer(
                width: textWidth,
                height: 11,
                borderRadius: 4,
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
        final columnCount = responsiveLibraryCardColumnCount(
          constraints.maxWidth,
        );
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
    return Padding(
      padding: const EdgeInsets.all(LibraryLikeCardMetrics.coverDistance),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AspectRatio(
            aspectRatio: LibraryLikeCardMetrics.coverAspectRatio,
            child: ShimmerContainer(
              width: double.infinity,
              height: double.infinity,
              borderRadius: LibraryLikeCardMetrics.coverRadius,
            ),
          ),
          const SizedBox(height: 8),
          const ShimmerContainer(
            width: double.infinity,
            height: 13,
            borderRadius: 4,
          ),
          const SizedBox(height: 5),
          const Align(
            alignment: Alignment.centerLeft,
            child: ShimmerContainer(width: 110, height: 13, borderRadius: 4),
          ),
          const SizedBox(height: 8),
          const Row(
            children: [
              ShimmerContainer(width: 11, height: 11, borderRadius: 4),
              SizedBox(width: 6),
              Expanded(
                child: ShimmerContainer(
                  width: double.infinity,
                  height: 10,
                  borderRadius: 4,
                ),
              ),
              SizedBox(width: 10),
              ShimmerContainer(width: 58, height: 10, borderRadius: 4),
            ],
          ),
          const SizedBox(height: 6),
          const Row(
            children: [
              ShimmerContainer(width: 11, height: 11, borderRadius: 4),
              SizedBox(width: 6),
              ShimmerContainer(width: 96, height: 10, borderRadius: 4),
            ],
          ),
          for (var i = 0; i < tagLineCount; i++) ...[
            const SizedBox(height: 5),
            Row(
              children: [
                SizedBox(
                  width: 11,
                  height: 11,
                  child: i == 0
                      ? const ShimmerContainer(
                          width: 11,
                          height: 11,
                          borderRadius: 4,
                        )
                      : null,
                ),
                const SizedBox(width: 6),
                ShimmerContainer(
                  width: i.isEven ? 116 : 84,
                  height: 10,
                  borderRadius: 4,
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          const Row(
            children: [
              ShimmerContainer(width: 40, height: 10, borderRadius: 4),
              Spacer(),
              ShimmerContainer(width: 64, height: 10, borderRadius: 4),
            ],
          ),
        ],
      ),
    );
  }
}

typedef LibraryLikeElementBuilder = Widget Function(String value, Widget child);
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
  });

  final String label;
  final String text;
  final IconData icon;
  final bool isSecondary;
  final bool highlightAccent;
  final String trailingText;
  final List<({String text, String value})> elements;
  final String separator;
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
  });

  final List<String> voiceActors;
  final String circleName;
  final String workCode;
  final List<String> tags;
  final DateTime? releaseDate;
  final double? rating;
  final int? userRating;
  final bool hasReviewNote;
}

List<LibraryLikeInfoLineData> buildLibraryLikeInfoLines({
  required LibraryLikeInfoMetadata metadata,
  required String voiceActorLabel,
  required String circleLabel,
  required String tagsLabel,
  required String releaseDateLabel,
  required String ratingLabel,
  String? userRatingLabel,
  String? reviewNoteLabel,
  String listSeparator = '\uFF0C',
  String tagSeparator = kLibraryLikeTagSeparator,
  String Function(String)? translateTag,
}) {
  final result = <LibraryLikeInfoLineData>[];
  if (metadata.voiceActors.isNotEmpty) {
    final actors = _normalizeLibraryLikeList(metadata.voiceActors);
    result.add(
      LibraryLikeInfoLineData(
        voiceActorLabel,
        actors.join(listSeparator),
        icon: Icons.record_voice_over_rounded,
        elements: [for (final actor in actors) (text: actor, value: actor)],
        separator: listSeparator,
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
        icon: Icons.storefront_outlined,
        trailingText: workCode,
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
      ),
    );
  }
  final releaseDate = formatLibraryLikeDate(metadata.releaseDate);
  final rating = formatLibraryLikeRating(metadata.rating);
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

Widget _libraryLikeText(
  String text, {
  required TextStyle style,
  required bool hasSearchTerms,
  int? maxLines = 2,
  bool? softWrap,
  StrutStyle? strutStyle,
  TextOverflow overflow = TextOverflow.ellipsis,
}) {
  if (!hasSearchTerms) {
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

Widget _libraryLikeElement(
  LibraryLikeElementBuilder? builder,
  String value,
  Widget child,
) => builder == null || value.isEmpty ? child : builder(value, child);

Widget _libraryLikeElementSequence(
  BuildContext context, {
  required List<_LibraryLikeElement> elements,
  required String separator,
  required LibraryLikeElementBuilder elementBuilder,
  required TextStyle style,
  required bool hasSearchTerms,
  bool wrap = false,
  StrutStyle? strutStyle,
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
          maxLines: wrap ? null : 1,
          softWrap: wrap,
          overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
          strutStyle: strutStyle,
        ),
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
                      maxLines: null,
                      softWrap: true,
                      overflow: TextOverflow.visible,
                      strutStyle: strutStyle,
                    ),
                  ),
                ),
                Text(separator, style: style, strutStyle: strutStyle),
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
                maxLines: null,
                softWrap: true,
                overflow: TextOverflow.visible,
                strutStyle: strutStyle,
              ),
            ),
      ],
    );
  }
  return _InlineElementSequenceRow(
    separator: separator,
    style: style,
    strutStyle: strutStyle,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    children: [
      for (final element in elements)
        _libraryLikeElement(
          elementBuilder,
          element.value,
          _libraryLikeText(
            element.text,
            style: style,
            hasSearchTerms: hasSearchTerms,
            maxLines: 1,
            softWrap: false,
            strutStyle: strutStyle,
          ),
        ),
    ],
  );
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
        RenderBoxContainerDefaultsMixin<RenderBox, _InlineElementRowParentData> {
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
        if (visibleCount > 0 && sepPainter != null) {
          _separatorXs.add(x);
        }
        final childX = x + leadingSep;
        parentData
          ..visible = true
          ..offset = Offset(childX, 0);
        x = childX + child.size.width;
        if (child.size.height > rowHeight) rowHeight = child.size.height;
        visibleCount++;
        lastVisibleChild = child;
        lastVisibleX = childX;
        continue;
      }

      final available = maxWidth - x - leadingSep;
      if (available <= 0) {
        overflowed = true;
        parentData.visible = false;
        child.layout(const BoxConstraints.tightFor(width: 0, height: 0));
        if (visibleCount > 0) {
          if (x + ellipsisWidth <= maxWidth) {
            _paintEllipsis = true;
            _ellipsisX = x;
            x += ellipsisWidth;
          } else if (lastVisibleChild != null) {
            final shrunk = math.max(0.0, maxWidth - lastVisibleX);
            lastVisibleChild.layout(
              BoxConstraints(maxWidth: shrunk, maxHeight: maxHeight),
              parentUsesSize: true,
            );
            x = lastVisibleX + lastVisibleChild.size.width;
          }
        }
        continue;
      }

      child.layout(looseChildConstraints, parentUsesSize: true);
      if (child.size.width <= available) {
        if (visibleCount > 0 && sepPainter != null) {
          _separatorXs.add(x);
        }
        final childX = x + leadingSep;
        parentData
          ..visible = true
          ..offset = Offset(childX, 0);
        x = childX + child.size.width;
        if (child.size.height > rowHeight) rowHeight = child.size.height;
        visibleCount++;
        lastVisibleChild = child;
        lastVisibleX = childX;
        continue;
      }

      overflowed = true;
      if (available >= ellipsisWidth) {
        child.layout(
          BoxConstraints(maxWidth: available, maxHeight: maxHeight),
          parentUsesSize: true,
        );
        if (visibleCount > 0 && sepPainter != null) {
          _separatorXs.add(x);
        }
        final childX = x + leadingSep;
        parentData
          ..visible = true
          ..offset = Offset(childX, 0);
        x = childX + child.size.width;
        if (child.size.height > rowHeight) rowHeight = child.size.height;
        visibleCount++;
        lastVisibleChild = child;
        lastVisibleX = childX;
      } else {
        parentData.visible = false;
        child.layout(const BoxConstraints.tightFor(width: 0, height: 0));
        if (visibleCount > 0) {
          if (x + ellipsisWidth <= maxWidth) {
            _paintEllipsis = true;
            _ellipsisX = x;
            x += ellipsisWidth;
          } else if (lastVisibleChild != null) {
            final shrunk = math.max(0.0, maxWidth - lastVisibleX);
            lastVisibleChild.layout(
              BoxConstraints(maxWidth: shrunk, maxHeight: maxHeight),
              parentUsesSize: true,
            );
            x = lastVisibleX + lastVisibleChild.size.width;
          }
        }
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
    final content = SizedBox(
      height: LibraryLikeCardMetrics.contentHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          coverBuilder(coverWidth),
          const SizedBox(width: 10),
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
    );
    return defaultTargetPlatform == TargetPlatform.android
        ? content
        : MarqueePauseScope(
            isPaused: false,
            hoverToRun: defaultTargetPlatform == TargetPlatform.windows,
            child: content,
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final titleStyle = theme.textTheme.titleMedium!.copyWith(
      fontWeight: isWindows ? null : FontWeight.w800,
      fontSize: isWindows ? null : 14,
      color: cs.onSurface,
    );
    final infoStyle = theme.textTheme.labelSmall!.copyWith(
      fontWeight: isWindows ? null : FontWeight.w700,
      fontSize: isWindows ? null : 11,
      color: cs.onSurface.withValues(alpha: 0.82),
    );
    final primaryLines = lines.where((line) => !line.isSecondary).toList();
    final secondaryLines = lines.where((line) => line.isSecondary).toList();
    final textScaler = MediaQuery.textScalerOf(context);
    final hasSearchTerms = SearchHighlightScope.lowerTermsOf(context).isNotEmpty;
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
                  style: _libraryLikeFixedLineStyle(titleStyle),
                  hasSearchTerms: hasSearchTerms,
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    titleLeading!,
                    Expanded(
                      child: LibraryLikeCardText(
                        text: title,
                        style: _libraryLikeFixedLineStyle(titleStyle),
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
        ),
      ],
    );
    // Five fixed-height rows already fit the cover at normal text sizes.
    // Keep scaling for larger accessibility fonts or additional metadata rows.
    final titleSize = titleStyle.fontSize!;
    final infoSize = infoStyle.fontSize!;
    final fitsWithoutScaling =
        primaryLines.length <= 3 &&
        textScaler.scale(titleSize) <= titleSize &&
        textScaler.scale(infoSize) <= infoSize;
    return SizedBox(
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
  }
}

Widget _libraryLikeSecondaryInfo(
  BuildContext context,
  List<LibraryLikeInfoLineData> lines, {
  Color? accentColor,
  Widget? trailingActions,
  LibraryLikeElementBuilder? elementBuilder,
  bool? hasSearchTerms,
}) {
  final showSearchHighlight =
      hasSearchTerms ?? SearchHighlightScope.lowerTermsOf(context).isNotEmpty;
  final theme = Theme.of(context);
  final isWindows = theme.platform == TargetPlatform.windows;
  final color = theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.80);
  final highlightColor = accentColor ?? theme.colorScheme.primary;
  final style = isWindows
      ? theme.textTheme.bodySmall!.copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w400,
          color: color,
        )
      : TextStyle(fontSize: 11, fontWeight: FontWeight.w400, color: color);
  final highlightStyle = style.copyWith(
    color: highlightColor,
    fontWeight: FontWeight.w700,
  );
  final row = SizedBox(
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
                        SizedBox(width: lines[i].highlightAccent ? 8 : 12),
                      _LazyCardTooltip(
                        message: lines[i].label,
                        child: Icon(
                          lines[i].icon,
                          size: 12,
                          color: lines[i].highlightAccent
                              ? highlightColor
                              : color,
                        ),
                      ),
                      if (lines[i].text.isNotEmpty) ...[
                        const SizedBox(width: 3),
                        _libraryLikeElement(
                          elementBuilder,
                          lines[i].text,
                          _libraryLikeText(
                            lines[i].text,
                            hasSearchTerms: showSearchHighlight,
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
            if (lines.isNotEmpty) const SizedBox(width: 6),
            trailingActions,
          ],
        ],
      ),
    ),
  );
  if (isWindows || trailingActions == null) return row;
  // Expand the vertical touch target for compact mobile bottom-right actions
  // without altering the 18px line layout.
  return _ExpandedVerticalHitBox(
    topOverflow: 10,
    bottomOverflow: 6,
    child: row,
  );
}

class _ExpandedVerticalHitBox extends SingleChildRenderObjectWidget {
  const _ExpandedVerticalHitBox({
    required this.topOverflow,
    required this.bottomOverflow,
    required super.child,
  });

  final double topOverflow;
  final double bottomOverflow;

  @override
  _RenderExpandedVerticalHitBox createRenderObject(BuildContext context) =>
      _RenderExpandedVerticalHitBox(
        topOverflow: topOverflow,
        bottomOverflow: bottomOverflow,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderExpandedVerticalHitBox renderObject,
  ) {
    renderObject
      ..topOverflow = topOverflow
      ..bottomOverflow = bottomOverflow;
  }
}

class _RenderExpandedVerticalHitBox extends RenderProxyBox {
  _RenderExpandedVerticalHitBox({
    required this.topOverflow,
    required this.bottomOverflow,
  });

  double topOverflow;
  double bottomOverflow;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (position.dx < 0 || position.dx >= size.width) return false;
    if (position.dy < -topOverflow ||
        position.dy >= size.height + bottomOverflow) {
      return false;
    }
    final target = child;
    if (target == null || size.height <= 0) return false;
    final maxY = math.max(0.0, size.height - 0.5);
    final clampedY = position.dy.clamp(0.0, maxY);
    if (clampedY == position.dy) {
      return target.hitTest(result, position: position);
    }
    return result.addWithRawTransform(
      transform: Matrix4.translationValues(0, clampedY - position.dy, 0),
      position: position,
      hitTest: (result, transformed) =>
          target.hitTest(result, position: transformed),
    );
  }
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
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _LibraryLikeCardAction(Icons.add_circle_rounded, addLabel, onAdd, compact),
      _LibraryLikeCardAction(Icons.play_arrow_rounded, playLabel, onPlay, compact),
    ],
  );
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
    if (value && ScrollActivityGate.isScrollingWithoutDependencyOf(context)) {
      return;
    }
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
    final theme = Theme.of(context);
    final isWindows = theme.platform == TargetPlatform.windows;
    final motion = _motion;
    final baseColor = _baseColor(theme.colorScheme);
    final color = motion == null ? baseColor : motion.resolveColor(baseColor);
    final opacity = motion?.opacity ?? 1.0;
    final scale = motion?.scale ?? 1.0;
    var buttonWidth = isWindows ? 22.0 : 34.0;
    if (widget.compact) {
      buttonWidth = widget.icon == Icons.play_arrow_rounded
          ? _libraryLikeInfoLineHeight
          : (isWindows ? 20.0 : 26.0);
    }
    final glyph = Icon(
      widget.icon,
      size: _libraryLikeInfoLineHeight,
      color: opacity < 1 ? color.withValues(alpha: color.a * opacity) : color,
    );
    return _LazyCardTooltip(
      message: widget.label,
      includeSemantics: false,
      child: Semantics(
        container: true,
        button: true,
        enabled: _enabled,
        label: widget.label,
        child: InkResponse(
          mouseCursor: WidgetStateMouseCursor.clickable,
          onTap: widget.onTap,
          canRequestFocus: _enabled,
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashFactory: NoSplash.splashFactory,
          onHover: _enabled ? _setHover : null,
          onHighlightChanged: _enabled ? _setPressed : null,
          containedInkWell: true,
          customBorder: const CircleBorder(),
          radius: isWindows ? 12 : 18,
          child: SizedBox(
            width: buttonWidth,
            height: _libraryLikeInfoLineHeight,
            child: Center(
              child: !AppInteractionEffects.of(context).animateDecorativeScale ||
                      scale == 1.0
                  ? glyph
                  : Transform.scale(
                      scale: scale,
                      transformHitTests: false,
                      child: glyph,
                    ),
            ),
          ),
        ),
      ),
    );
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

  static final RegExp _lineBreakPattern = RegExp(r'[\r\n]+');

  final String text;
  final TextStyle style;
  final Widget? interactiveText;
  final bool? hasSearchTerms;

  @override
  Widget build(BuildContext context) {
    final normalizedText = text.contains('\n') || text.contains('\r')
        ? text.replaceAll(_lineBreakPattern, ' ')
        : text;
    final animate =
        defaultTargetPlatform == TargetPlatform.windows &&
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
          maxLines: 1,
          softWrap: false,
          strutStyle: _libraryLikeFixedLineStrut(style),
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
    this.listSeparator = '\uFF0C',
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
  final String listSeparator;
  final String tagSeparator;
  final bool loading;
  final Widget? trailingActions;
  final Widget Function(double coverWidth) coverBuilder;
  final Color? accentColor;
  final WorkLibraryDisplayMode displayMode;
  final double? gridContentWidth;
  final LibraryLikeElementBuilder? elementBuilder;

  @override
  Widget build(BuildContext context) {
    final parts = textTranslationText(title, fileName: titleFileName);
    return WorkPageTranslationBuilder(
      texts: [parts.source, if (!loading) ...metadata.tags],
      builder: (context, translate, _) {
        final translatedTitle = '${translate(parts.source)}${parts.suffix}';
        final resolvedMetadata = loading
            ? LibraryLikeInfoMetadata(workCode: metadata.workCode)
            : metadata;
        if (displayMode == WorkLibraryDisplayMode.grid) {
          return LibraryLikeSingleAudioGridCardContent(
            title: translatedTitle,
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
            translateTag: translate,
            elementBuilder: elementBuilder,
            contentWidth: gridContentWidth,
          );
        }
        return LibraryLikeWorkCardContent(
          title: translatedTitle,
          lines: buildLibraryLikeInfoLines(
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
            translateTag: translate,
          ),
          coverBuilder: coverBuilder,
          accentColor: accentColor,
          trailingActions: trailingActions,
          elementBuilder: elementBuilder,
        );
      },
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
    this.listSeparator = '\uFF0C',
    this.loading = false,
    this.coverBuilder,
    this.accentColor,
    this.titleLeading,
    this.translateTag,
    this.trailingActions,
    this.elementBuilder,
    this.contentWidth,
  });

  static final RegExp _lineBreakPattern = RegExp(r'[\r\n]+');

  final String title;
  final LibraryLikeInfoMetadata metadata;
  final String voiceActorLabel;
  final String circleLabel;
  final String tagsLabel;
  final String releaseDateLabel;
  final String ratingLabel;
  final String? userRatingLabel;
  final String? reviewNoteLabel;
  final String listSeparator;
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
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final resolvedAccent = accentColor ?? cs.primary;
    final titleStyle = theme.textTheme.titleMedium!.copyWith(
      fontWeight: isWindows ? FontWeight.w700 : FontWeight.w800,
      fontSize: isWindows ? 13.5 : 13.5,
      height: 1.28,
      color: cs.onSurface,
    );
    final infoStyle = theme.textTheme.labelSmall!.copyWith(
      fontWeight: isWindows ? FontWeight.w500 : FontWeight.w600,
      fontSize: 11.5,
      height: 1.32,
      color: cs.onSurface.withValues(alpha: 0.84),
    );
    final tagStyle = infoStyle.copyWith(
      color: Color.lerp(
        infoStyle.color,
        cs.onSurfaceVariant.withValues(alpha: 0.65),
        0.45,
      ),
    );
    final footerColor = cs.onSurfaceVariant.withValues(alpha: 0.84);
    final footerStyle =
        (isWindows ? theme.textTheme.bodySmall! : const TextStyle()).copyWith(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          height: 1.2,
          color: footerColor,
        );
    final highlightFooterStyle = footerStyle.copyWith(
      color: resolvedAccent,
      fontWeight: FontWeight.w700,
    );

    final normalizedTitle = title.contains('\n') || title.contains('\r')
        ? title.replaceAll(_lineBreakPattern, ' ')
        : title;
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
    final hasFooter =
        !loading &&
        (ratingText.isNotEmpty ||
            releaseDateText.isNotEmpty ||
            hasUserRating ||
            hasReviewNote);

    final infoLineHeight =
        MediaQuery.textScalerOf(context).scale(infoStyle.fontSize!) *
        (infoStyle.height ?? 1.32);
    final hasSearchTerms = SearchHighlightScope.lowerTermsOf(context).isNotEmpty;

    Widget buildForWidth(double cardWidth) {
      final titleWidget = _libraryLikeText(
        normalizedTitle,
        style: titleStyle,
        hasSearchTerms: hasSearchTerms,
        maxLines: 3,
        softWrap: true,
      );

      final maxWorkCodeWidth = circle.isNotEmpty
          ? math.max(0.0, cardWidth - 23)
          : cardWidth;

      return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (coverBuilder != null) ...[
              coverBuilder!(cardWidth),
              const SizedBox(height: 6),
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
              const SizedBox(height: 5),
              Row(
                children: [
                  if (circle.isNotEmpty) ...[
                    _LazyCardTooltip(
                      message: circleLabel,
                      child: Icon(
                        Icons.storefront_outlined,
                        size: 12,
                        color: resolvedAccent,
                      ),
                    ),
                    const SizedBox(width: 5),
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
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                      ),
                    ),
                    if (workCode.isNotEmpty) const SizedBox(width: 6),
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
                          SearchHighlightedText(
                            text: workCode,
                            terms: hasRjPrefix ? const ['RJ'] : null,
                            showBackground: !hasRjPrefix,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: hasRjPrefix
                                ? infoStyle
                                : infoStyle.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w700,
                                  ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (!loading && voiceActors.isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 12,
                    height: infoLineHeight,
                    child: Center(
                      child: _LazyCardTooltip(
                        message: voiceActorLabel,
                        child: Icon(
                          Icons.record_voice_over_rounded,
                          size: 12,
                          color: resolvedAccent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: elementBuilder == null
                        ? _libraryLikeText(
                            voiceActors.join(listSeparator),
                            style: infoStyle,
                            hasSearchTerms: hasSearchTerms,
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
                            separator: listSeparator,
                            elementBuilder: elementBuilder!,
                            style: infoStyle,
                            hasSearchTerms: hasSearchTerms,
                            wrap: true,
                          ),
                  ),
                ],
              ),
            ],
            if (!loading && tags.isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 12,
                    height: infoLineHeight,
                    child: Center(
                      child: _LazyCardTooltip(
                        message: tagsLabel,
                        child: Icon(
                          Icons.local_offer_rounded,
                          size: 12,
                          color: resolvedAccent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        for (final tag in tags)
                          _libraryLikeElement(
                            elementBuilder,
                            tag.value,
                            _libraryLikeText(
                              tag.text,
                              style: tagStyle,
                              hasSearchTerms: hasSearchTerms,
                              maxLines: null,
                              softWrap: true,
                              overflow: TextOverflow.visible,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
            if (loading) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: Icon(
                  Icons.hourglass_top_rounded,
                  size: 12,
                  color: resolvedAccent,
                ),
              ),
            ],
            if (hasFooter || trailingActions != null) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  if (hasFooter &&
                      (ratingText.isNotEmpty || hasUserRating || hasReviewNote))
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (ratingText.isNotEmpty) ...[
                                _LazyCardTooltip(
                                  message: ratingLabel,
                                  child: Icon(
                                    Icons.star_rounded,
                                    size: 12,
                                    color: footerColor,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                _libraryLikeElement(
                                  elementBuilder,
                                  ratingText,
                                  _libraryLikeText(
                                    ratingText,
                                    hasSearchTerms: hasSearchTerms,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: footerStyle,
                                  ),
                                ),
                              ],
                              if (hasUserRating) ...[
                                if (ratingText.isNotEmpty)
                                  const SizedBox(width: 6),
                                _LazyCardTooltip(
                                  message: userRatingLabel ?? ratingLabel,
                                  child: Icon(
                                    Icons.star_rounded,
                                    size: 12,
                                    color: resolvedAccent,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                _libraryLikeElement(
                                  elementBuilder,
                                  '${metadata.userRating}',
                                  _libraryLikeText(
                                    '${metadata.userRating}',
                                    hasSearchTerms: hasSearchTerms,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: highlightFooterStyle,
                                  ),
                                ),
                              ],
                              if (hasReviewNote) ...[
                                if (ratingText.isNotEmpty || hasUserRating)
                                  const SizedBox(width: 6),
                                _LazyCardTooltip(
                                  message: reviewNoteLabel ?? '',
                                  child: Icon(
                                    Icons.notes_rounded,
                                    size: 12,
                                    color: resolvedAccent,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (hasFooter &&
                      (ratingText.isNotEmpty ||
                          hasUserRating ||
                          hasReviewNote) &&
                      releaseDateText.isNotEmpty)
                    const SizedBox(width: 6),
                  if (hasFooter && releaseDateText.isNotEmpty)
                    Expanded(
                      flex: 2,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: _LazyCardTooltip(
                          message: releaseDateLabel,
                          child: _libraryLikeElement(
                            elementBuilder,
                            releaseDateText,
                            _libraryLikeText(
                              releaseDateText,
                              hasSearchTerms: hasSearchTerms,
                              maxLines: 1,
                              softWrap: false,
                              style: footerStyle,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (trailingActions != null) ...[
                    if (hasFooter) const SizedBox(width: 4),
                    trailingActions!,
                  ],
                ],
              ),
            ],
          ],
        );
      }

      final knownWidth = contentWidth;
      if (knownWidth != null) {
        return buildForWidth(knownWidth);
      }
      return LayoutBuilder(
        builder: (context, constraints) => buildForWidth(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 0.0,
        ),
      );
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
  Widget build(BuildContext context) {
    final content = _LibraryLikeCardInfo(
      title: title,
      lines: lines,
      accentColor: accentColor,
      trailingActions: trailingActions,
      titleLeading: titleLeading,
      elementBuilder: elementBuilder,
    );
    return defaultTargetPlatform == TargetPlatform.android
        ? content
        : MarqueePauseScope(
            isPaused: false,
            hoverToRun: defaultTargetPlatform == TargetPlatform.windows,
            child: content,
          );
  }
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
  final LibraryLikeElementBuilder? elementBuilder;
  final bool? hasSearchTerms;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final lineCount = lines.clamp(1, _maxLines);
    final hasRjPrefix = trailingText.toUpperCase().startsWith('RJ');
    final showSearchHighlight =
        hasSearchTerms ?? SearchHighlightScope.lowerTermsOf(context).isNotEmpty;
    final fixedStyle = _libraryLikeFixedLineStyle(
      icon == Icons.local_offer_rounded
          ? style.copyWith(
              color: Color.lerp(
                style.color,
                cs.onSurfaceVariant.withValues(alpha: 0.6),
                0.5,
              ),
            )
          : style,
    );
    Widget buildValue(String value) => loading
        ? Align(
            alignment: Alignment.centerLeft,
            child: Icon(
              Icons.hourglass_top_rounded,
              size: 12,
              color: accentColor ?? cs.primary,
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
                    strutStyle: _libraryLikeFixedLineStrut(fixedStyle),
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
              child: Center(
                child: Icon(icon, size: 11, color: accentColor ?? cs.primary),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: buildValue(text)),
        ],
        if (!loading && trailingText.isNotEmpty) ...[
          if (text.isNotEmpty) const SizedBox(width: 8),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.topRight,
              child: _libraryLikeElement(
                elementBuilder,
                trailingText,
                SearchHighlightedText(
                  text: trailingText,
                  terms: hasRjPrefix
                      ? (showSearchHighlight
                            ? ['RJ', ...SearchHighlightScope.termsOf(context)]
                            : const ['RJ'])
                      : null,
                  showBackground: !hasRjPrefix,
                  maxLines: 1,
                  softWrap: false,
                  style: fixedStyle.copyWith(color: cs.onSurfaceVariant),
                  strutStyle: _libraryLikeFixedLineStrut(fixedStyle),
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
/// preserving hover tooltips, touch long-press tooltips, semantics tooltips,
/// and `find.byTooltip` lookup.
class _LazyCardTooltip extends Tooltip {
  const _LazyCardTooltip({
    required String super.message,
    super.child,
    bool includeSemantics = true,
  }) : _includeSemantics = includeSemantics,
       super(excludeFromSemantics: true);

  final bool _includeSemantics;

  @override
  State<Tooltip> createState() => _LazyCardTooltipState();
}

class _LazyCardTooltipState extends State<_LazyCardTooltip> {
  Timer? _showTimer;
  Timer? _hideTimer;
  OverlayEntry? _entry;
  bool _hovered = false;

  String get _message => widget.message ?? '';

  void _cancelTimers() {
    _showTimer?.cancel();
    _showTimer = null;
    _hideTimer?.cancel();
    _hideTimer = null;
  }

  void _removeEntry() {
    final entry = _entry;
    if (entry == null) return;
    _entry = null;
    if (entry.mounted) {
      entry.remove();
    }
    entry.dispose();
  }

  void _handleHoverChanged(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    if (!hovered) {
      _cancelTimers();
      _removeEntry();
      return;
    }
    if (!mounted ||
        _message.isEmpty ||
        ScrollActivityGate.isScrollingWithoutDependencyOf(context)) {
      return;
    }
    _cancelTimers();
    final wait =
        TooltipTheme.of(context).waitDuration ??
        const Duration(milliseconds: 400);
    _showTimer = Timer(wait, () {
      _showTimer = null;
      if (mounted && _hovered) {
        _showOverlay(autoHide: false);
      }
    });
  }

  void _handleLongPress() {
    if (!mounted || _message.isEmpty) return;
    _cancelTimers();
    _showOverlay(autoHide: true);
  }

  void _showOverlay({required bool autoHide}) {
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
    final theme = Theme.of(context);
    final tooltipTheme = TooltipTheme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final decoration =
        tooltipTheme.decoration ??
        BoxDecoration(
          color: (isDark ? Colors.white : Colors.grey[700]!).withValues(
            alpha: 0.9,
          ),
          borderRadius: const BorderRadius.all(Radius.circular(4)),
        );
    final textStyle =
        tooltipTheme.textStyle ??
        theme.textTheme.bodyMedium?.copyWith(
          color: isDark ? Colors.black : Colors.white,
          fontSize: 12,
        );
    final padding =
        tooltipTheme.padding ??
        const EdgeInsets.symmetric(horizontal: 10, vertical: 6);
    final verticalOffset = tooltipTheme.verticalOffset ?? 20.0;
    final preferBelow = tooltipTheme.preferBelow ?? true;
    final margin = (tooltipTheme.margin ?? const EdgeInsets.all(8)).resolve(
      Directionality.of(context),
    );
    final constraints =
        tooltipTheme.constraints ?? const BoxConstraints(minHeight: 24);
    final message = _message;

    final entry = OverlayEntry(
      builder: (_) => Positioned.fill(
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
                      child: Text(message, style: textStyle),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    if (autoHide) {
      final showDuration =
          tooltipTheme.showDuration ?? const Duration(milliseconds: 1500);
      _hideTimer = Timer(showDuration, () {
        _hideTimer = null;
        _removeEntry();
      });
    }
  }

  @override
  void didUpdateWidget(covariant _LazyCardTooltip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message && _entry != null) {
      if (_message.isEmpty) {
        _cancelTimers();
        _removeEntry();
      } else {
        _entry!.markNeedsBuild();
      }
    }
  }

  @override
  void deactivate() {
    _hovered = false;
    _cancelTimers();
    _removeEntry();
    super.deactivate();
  }

  @override
  void dispose() {
    _hovered = false;
    _cancelTimers();
    _removeEntry();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _LazyTooltipTrigger(
      message: _message,
      includeSemantics: widget._includeSemantics,
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      onHoverChanged: _handleHoverChanged,
      onLongPress: _handleLongPress,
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
    required this.onLongPress,
    super.child,
  });

  final String message;
  final bool includeSemantics;
  final TextDirection textDirection;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onLongPress;

  @override
  _RenderLazyTooltipTrigger createRenderObject(BuildContext context) =>
      _RenderLazyTooltipTrigger(
        message: message,
        includeSemantics: includeSemantics,
        textDirection: textDirection,
        onHoverChanged: onHoverChanged,
        onLongPress: onLongPress,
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
      onLongPress: onLongPress,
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
    required VoidCallback onLongPress,
  }) : _message = message,
       _includeSemantics = includeSemantics,
       _textDirection = textDirection,
       _onHoverChanged = onHoverChanged,
       _onLongPress = onLongPress;

  String _message;
  bool _includeSemantics;
  TextDirection _textDirection;
  ValueChanged<bool> _onHoverChanged;
  VoidCallback _onLongPress;
  int? _touchPointer;
  Offset? _touchOrigin;
  Timer? _longPressTimer;

  void update({
    required String message,
    required bool includeSemantics,
    required TextDirection textDirection,
    required ValueChanged<bool> onHoverChanged,
    required VoidCallback onLongPress,
  }) {
    final semanticsChanged =
        _message != message ||
        _includeSemantics != includeSemantics ||
        _textDirection != textDirection;
    _message = message;
    _includeSemantics = includeSemantics;
    _textDirection = textDirection;
    _onHoverChanged = onHoverChanged;
    _onLongPress = onLongPress;
    if (semanticsChanged) {
      markNeedsSemanticsUpdate();
    }
  }

  void _cancelTouchLongPress() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _touchPointer = null;
    _touchOrigin = null;
  }

  @override
  void detach() {
    _cancelTouchLongPress();
    super.detach();
  }

  @override
  void dispose() {
    _cancelTouchLongPress();
    super.dispose();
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
    if (_message.isEmpty) return;
    // Observe touch presses passively instead of competing in the gesture arena
    // so an enclosing card's long-press (e.g. multi-select) is never blocked.
    if (event is PointerDownEvent && event.kind != PointerDeviceKind.mouse) {
      if (_touchPointer != null) return;
      _touchPointer = event.pointer;
      _touchOrigin = event.position;
      _longPressTimer = Timer(kLongPressTimeout, () {
        _longPressTimer = null;
        _touchPointer = null;
        _touchOrigin = null;
        if (attached) _onLongPress();
      });
    } else if (event is PointerMoveEvent && _touchPointer == event.pointer) {
      final origin = _touchOrigin;
      if (origin != null && (event.position - origin).distance > kTouchSlop) {
        _cancelTouchLongPress();
      }
    } else if ((event is PointerUpEvent || event is PointerCancelEvent) &&
        _touchPointer == event.pointer) {
      _cancelTouchLongPress();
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
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      positionDependentBox(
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
