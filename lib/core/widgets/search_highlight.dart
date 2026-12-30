import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../media/search_query_utils.dart';
import '../ui/app_design_tokens.dart';

/// Carries the active search terms down to text widgets that highlight them.
class SearchHighlightScope extends InheritedWidget {
  SearchHighlightScope({super.key, required String query, required super.child})
    : terms = extractSearchTerms(query);

  const SearchHighlightScope.withTerms({
    super.key,
    required this.terms,
    required super.child,
  });

  final List<String> terms;

  static final Expando<List<String>> _lowerTermsCache = Expando<List<String>>();

  static List<String> _lowerTermsFor(List<String> terms) {
    if (terms.isEmpty) return const <String>[];
    final cached = _lowerTermsCache[terms];
    if (cached != null) return cached;
    final computed = <String>[
      for (final term in terms)
        if (term.isNotEmpty) term.toLowerCase(),
    ];
    _lowerTermsCache[terms] = computed;
    return computed;
  }

  static List<String> termsOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<SearchHighlightScope>()
            ?.terms ??
        const <String>[];
  }

  static List<String> lowerTermsOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<SearchHighlightScope>();
    return scope == null ? const <String>[] : _lowerTermsFor(scope.terms);
  }

  @override
  bool updateShouldNotify(SearchHighlightScope oldWidget) {
    if (oldWidget.terms.length != terms.length) return true;
    for (var i = 0; i < terms.length; i++) {
      if (oldWidget.terms[i] != terms[i]) return true;
    }
    return false;
  }
}

/// Renders [text] and emphasizes every span matching the enclosing
/// [SearchHighlightScope] terms. Falls back to a plain [Text] when there is
/// nothing to highlight.
class SearchHighlightedText extends StatelessWidget {
  const SearchHighlightedText({
    super.key,
    required this.text,
    required this.style,
    this.terms,
    this.maxLines = 2,
    this.softWrap,
    this.strutStyle,
    this.overflow = TextOverflow.ellipsis,
    this.showBackground = true,
  });

  final String text;
  final TextStyle style;
  final List<String>? terms;
  final int? maxLines;
  final bool? softWrap;
  final StrutStyle? strutStyle;
  final TextOverflow overflow;
  final bool showBackground;

  @override
  Widget build(BuildContext context) {
    final lowerTerms = terms != null
        ? SearchHighlightScope._lowerTermsFor(terms!)
        : SearchHighlightScope.lowerTermsOf(context);
    final ranges = lowerTerms.isEmpty
        ? const <(int, int)>[]
        : _matchedRangesLower(text, lowerTerms);
    if (ranges.isEmpty) {
      return Text(
        text,
        style: style,
        maxLines: maxLines,
        softWrap: softWrap,
        strutStyle: strutStyle,
        overflow: overflow,
      );
    }
    final resolvedStyle = DefaultTextStyle.of(context).style.merge(style);
    final highlightedText = RichText(
      text: TextSpan(
        style: resolvedStyle,
        children: _buildSpans(context, ranges),
      ),
      locale: Localizations.maybeLocaleOf(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: maxLines,
      softWrap: softWrap ?? true,
      strutStyle: strutStyle,
      overflow: overflow,
    );
    if (!showBackground) return highlightedText;
    return _RoundedSearchHighlights(
      ranges: ranges,
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.18),
      radius: AppDesignTokens.of(context).radiusMicro,
      child: highlightedText,
    );
  }

  List<TextSpan> _buildSpans(BuildContext context, List<(int, int)> ranges) {
    final cs = Theme.of(context).colorScheme;
    final highlightStyle = TextStyle(
      color: cs.primary,
      fontWeight: FontWeight.w900,
    );
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final range in ranges) {
      if (range.$1 > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, range.$1)));
      }
      spans.add(
        TextSpan(
          text: text.substring(range.$1, range.$2),
          style: highlightStyle,
        ),
      );
      cursor = range.$2;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }
    return spans;
  }
}

class _RoundedSearchHighlights extends SingleChildRenderObjectWidget {
  const _RoundedSearchHighlights({
    required this.ranges,
    required this.color,
    required this.radius,
    required RichText super.child,
  });

  final List<(int, int)> ranges;
  final Color color;
  final double radius;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRoundedSearchHighlights(ranges, color, radius);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderRoundedSearchHighlights renderObject,
  ) {
    renderObject
      ..ranges = ranges
      ..color = color
      ..radius = radius
      ..markNeedsPaint();
  }
}

class _RenderRoundedSearchHighlights extends RenderProxyBox {
  _RenderRoundedSearchHighlights(this.ranges, this.color, this.radius);

  List<(int, int)> ranges;
  Color color;
  double radius;

  @override
  void paint(PaintingContext context, Offset offset) {
    final paragraph = child! as RenderParagraph;
    final canvas = context.canvas;
    final paint = Paint()..color = color;
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds.shift(offset));
    // Use the laid-out glyph boxes so wrapping, ellipsis and text scaling
    // share the exact same geometry as the foreground text.
    for (final (start, end) in ranges) {
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      )) {
        // Tight struts can put glyph boxes outside the line. Fit the background
        // before rounding so clipping does not cut off its corners.
        final rect = box.toRect().intersect(bounds);
        if (rect.isEmpty) continue;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            rect.shift(offset),
            Radius.circular(radius),
          ),
          paint,
        );
      }
    }
    canvas.restore();
    super.paint(context, offset);
  }
}

/// Non-overlapping, ascending `(start, end)` offsets of every lowercased term occurrence.
List<(int, int)> _matchedRangesLower(String text, List<String> lowerTerms) {
  final lowerText = text.toLowerCase();
  if (lowerText.length != text.length) return const <(int, int)>[];
  final found = <(int, int)>[];
  for (final needle in lowerTerms) {
    if (needle.isEmpty) continue;
    var index = lowerText.indexOf(needle);
    while (index != -1) {
      found.add((index, index + needle.length));
      index = lowerText.indexOf(needle, index + needle.length);
    }
  }
  if (found.isEmpty) return const <(int, int)>[];
  found.sort((a, b) => a.$1 == b.$1 ? b.$2.compareTo(a.$2) : a.$1 - b.$1);
  final merged = <(int, int)>[found.first];
  for (final range in found.skip(1)) {
    final last = merged.last;
    if (range.$1 <= last.$2) {
      if (range.$2 > last.$2) merged[merged.length - 1] = (last.$1, range.$2);
      continue;
    }
    merged.add(range);
  }
  return merged;
}
