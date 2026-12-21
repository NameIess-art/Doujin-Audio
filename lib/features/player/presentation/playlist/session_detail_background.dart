import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Image, ImageFilter, PictureRecorder;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../../app/theme/app_design_tokens.dart';
import '../../../../core/widgets/async_cover_image.dart';
import 'session_detail_theme.dart';

class SessionDetailBlurredCoverBackground extends StatefulWidget {
  const SessionDetailBlurredCoverBackground({
    super.key,
    required this.isDark,
    required this.requestKey,
    required this.coverPathFuture,
    required this.initialCoverPath,
    this.coverPreview,
    this.onImageError,
  });

  final bool isDark;
  final Object requestKey;
  final Future<String?> coverPathFuture;
  final String? initialCoverPath;
  final ui.Image? coverPreview;
  final ValueChanged<String>? onImageError;

  @override
  State<SessionDetailBlurredCoverBackground> createState() =>
      _SessionDetailBlurredCoverBackgroundState();
}

class _SessionDetailBlurredCoverBackgroundState
    extends State<SessionDetailBlurredCoverBackground> {
  static const double _lightBlurSigma = 18.0;
  static const double _darkBlurSigma = 30.0;

  Widget? _cachedChild;

  @override
  void didUpdateWidget(
    covariant SessionDetailBlurredCoverBackground oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);
    final previewAppearedOrCleared =
        (oldWidget.coverPreview == null) != (widget.coverPreview == null);
    if (oldWidget.isDark != widget.isDark ||
        oldWidget.requestKey != widget.requestKey ||
        oldWidget.coverPathFuture != widget.coverPathFuture ||
        oldWidget.initialCoverPath != widget.initialCoverPath ||
        previewAppearedOrCleared ||
        oldWidget.onImageError != widget.onImageError) {
      _cachedChild = null;
    }
  }

  Widget _buildBackground(Widget image, {Object? sourceKey}) {
    final isDark = widget.isDark;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Render the blur on a downsampled offscreen texture isolated in its
        // own RepaintBoundary so first-frame rasterization avoids full-screen
        // large-radius GPU blur and theme color transitions only repaint the veil.
        RepaintBoundary(
          key: const ValueKey('session_detail_blurred_cover_layer'),
          child: ClipRect(
            child: SessionDetailBlurredCoverSurface(
              sigma: isDark ? _darkBlurSigma : _lightBlurSigma,
              scale: isDark ? 1.12 : 1.08,
              sourceKey: sourceKey,
              child: image,
            ),
          ),
        ),
        _SessionDetailBackgroundVeil(isDark: isDark),
      ],
    );
  }

  Widget _buildPreview(BuildContext context) {
    final preview = widget.coverPreview;
    if (preview == null) return const _SessionDetailBackgroundVeil();
    // The route owns this decoded cover and only supplies it for its track.
    return _buildBackground(
      RawImage(image: preview, fit: BoxFit.cover),
      sourceKey: widget.initialCoverPath,
    );
  }

  @override
  Widget build(BuildContext context) {
    return _cachedChild ??= Positioned.fill(
      child: IgnorePointer(
        child: AsyncCoverImage(
          key: ValueKey(widget.requestKey),
          future: widget.coverPathFuture,
          requestKey: widget.requestKey,
          initialPath: widget.initialCoverPath,
          fallbackBuilder: _buildPreview,
          loadingBuilder: _buildPreview,
          imageBuilder: (_, path) => RetryingFileImage(
            key: ValueKey(path),
            path: path,
            onImageError: widget.onImageError,
            // Keep using the decoded flight preview until a cold background
            // request can start without competing with the route animation.
            deferLoadDuringInteraction: true,
            cacheWidth: 200,
            useDefaultCacheWidth: false,
            gaplessPlayback: false,
            fit: BoxFit.cover,
            fallbackBuilder: _buildPreview,
            resolvedFrameBuilder: (context, image, frame, synchronous) =>
                frame == null && !synchronous
                ? _buildPreview(context)
                : _buildBackground(image, sourceKey: path),
          ),
        ),
      ),
    );
  }
}

/// Blurs a cover image into a compact offscreen texture before upscaling so
/// the detail background avoids full-screen large-sigma GPU blur passes.
class SessionDetailBlurredCoverSurface extends SingleChildRenderObjectWidget {
  const SessionDetailBlurredCoverSurface({
    super.key,
    required this.sigma,
    required this.scale,
    this.sourceKey,
    required super.child,
  });

  static const double maxTextureExtent = 128.0;

  final double sigma;
  final double scale;
  final Object? sourceKey;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderSessionDetailBlurredCover(
        sigma: sigma,
        scale: scale,
        sourceKey: sourceKey,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderSessionDetailBlurredCover renderObject,
  ) {
    renderObject
      ..sigma = sigma
      ..scale = scale
      ..sourceKey = sourceKey;
  }
}

class RenderSessionDetailBlurredCover extends RenderProxyBox {
  RenderSessionDetailBlurredCover({
    required double sigma,
    required double scale,
    Object? sourceKey,
  }) : _sigma = sigma,
       _scale = scale,
       _sourceKey = sourceKey;

  double _sigma;
  double get sigma => _sigma;
  set sigma(double value) {
    if (_sigma == value) return;
    _sigma = value;
    // Keep the previous blurred texture visible while the new sigma renders
    // asynchronously instead of flashing blank.
    _generation++;
    _clearPending();
    markNeedsPaint();
  }

  double _scale;
  double get scale => _scale;
  set scale(double value) {
    if (_scale == value) return;
    _scale = value;
    markNeedsPaint();
  }

  Object? _sourceKey;
  Object? get sourceKey => _sourceKey;
  set sourceKey(Object? value) {
    if (_sourceKey == value) return;
    _sourceKey = value;
    markNeedsPaint();
  }

  ui.Image? _cachedSource;
  ui.Image? _blurredTexture;
  Object? _cachedSourceKey;
  double? _cachedSigma;
  int _cachedWidth = 0;
  int _cachedHeight = 0;

  ui.Image? _pendingSource;
  Object? _pendingSourceKey;
  double? _pendingSigma;
  int _pendingWidth = 0;
  int _pendingHeight = 0;
  int _generation = 0;
  bool _disposed = false;

  @visibleForTesting
  Size? get debugBlurredTextureSize => _blurredTexture == null
      ? null
      : Size(_cachedWidth.toDouble(), _cachedHeight.toDouble());

  void _clearPending() {
    _pendingSource?.dispose();
    _pendingSource = null;
    _pendingSourceKey = null;
    _pendingSigma = null;
    _pendingWidth = 0;
    _pendingHeight = 0;
  }

  void _invalidateCache() {
    _generation++;
    _clearPending();
    _cachedSource?.dispose();
    _cachedSource = null;
    _blurredTexture?.dispose();
    _blurredTexture = null;
    _cachedSourceKey = null;
    _cachedSigma = null;
    _cachedWidth = 0;
    _cachedHeight = 0;
  }

  @override
  void dispose() {
    _disposed = true;
    _invalidateCache();
    super.dispose();
  }

  RenderImage? _findRenderImage(RenderObject? node) {
    if (node == null) return null;
    if (node is RenderImage) return node;
    RenderImage? found;
    node.visitChildren((child) {
      found ??= _findRenderImage(child);
    });
    return found;
  }

  void _scheduleBlurredTextureIfNeeded(ui.Image source) {
    final sourceW = source.width.toDouble();
    final sourceH = source.height.toDouble();
    final longest = math.max(sourceW, sourceH);
    final downscale =
        longest > SessionDetailBlurredCoverSurface.maxTextureExtent
        ? SessionDetailBlurredCoverSurface.maxTextureExtent / longest
        : 1.0;
    final targetW = math.max(1, (sourceW * downscale).round());
    final targetH = math.max(1, (sourceH * downscale).round());

    final currentKey = _sourceKey;
    final matchesCachedImage =
        _cachedSource != null && source.isCloneOf(_cachedSource!);
    final matchesCachedKey =
        currentKey != null && _cachedSourceKey == currentKey;
    if (_blurredTexture != null &&
        _cachedSigma == _sigma &&
        ((matchesCachedImage &&
                _cachedWidth == targetW &&
                _cachedHeight == targetH) ||
            matchesCachedKey)) {
      return;
    }

    final matchesPendingImage =
        _pendingSource != null && source.isCloneOf(_pendingSource!);
    final matchesPendingKey =
        currentKey != null && _pendingSourceKey == currentKey;
    if (_pendingSource != null &&
        _pendingSigma == _sigma &&
        ((matchesPendingImage &&
                _pendingWidth == targetW &&
                _pendingHeight == targetH) ||
            matchesPendingKey)) {
      return;
    }

    final generation = ++_generation;
    _clearPending();
    final sourceClone = source.clone();
    _pendingSource = sourceClone;
    _pendingSourceKey = currentKey;
    _pendingSigma = _sigma;
    _pendingWidth = targetW;
    _pendingHeight = targetH;

    final targetSize = Size(targetW.toDouble(), targetH.toDouble());
    final bounds = Offset.zero & targetSize;
    // Scale sigma relative to a canonical 600px reference viewport so blur
    // intensity stays consistent regardless of source cover resolution and
    // never invalidates on window resize.
    final sigma = _sigma;
    final scaledSigma = sigma * (math.max(targetW, targetH) / 600.0);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, bounds);
    final filterPaint = Paint()
      ..imageFilter = ui.ImageFilter.blur(
        sigmaX: scaledSigma,
        sigmaY: scaledSigma,
        tileMode: TileMode.clamp,
      );
    canvas.saveLayer(bounds, filterPaint);
    canvas.drawImageRect(
      sourceClone,
      Rect.fromLTWH(0, 0, sourceW, sourceH),
      bounds,
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    final picture = recorder.endRecording();

    unawaited(
      picture
          .toImage(targetW, targetH)
          .then(
            (blurred) {
              picture.dispose();
              if (_disposed || generation != _generation) {
                blurred.dispose();
                return;
              }
              final readySource = _pendingSource;
              _pendingSource = null;
              _pendingSourceKey = null;
              _pendingSigma = null;
              _pendingWidth = 0;
              _pendingHeight = 0;

              _cachedSource?.dispose();
              _blurredTexture?.dispose();
              _cachedSource = readySource;
              _blurredTexture = blurred;
              _cachedSourceKey = currentKey;
              _cachedSigma = sigma;
              _cachedWidth = targetW;
              _cachedHeight = targetH;
              markNeedsPaint();
            },
            onError: (Object _, StackTrace _) {
              picture.dispose();
              if (!_disposed && generation == _generation) {
                _clearPending();
              }
            },
          ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty) return;
    final source = _findRenderImage(child)?.image;
    if (source == null) {
      if (_blurredTexture == null) {
        super.paint(context, offset);
        return;
      }
    } else {
      _scheduleBlurredTextureIfNeeded(source);
    }
    final blurred = _blurredTexture;
    if (blurred == null) return;
    final destBounds = offset & size;
    final scaledWidth = size.width * _scale;
    final scaledHeight = size.height * _scale;
    final scaledDest = Rect.fromLTWH(
      offset.dx + (size.width - scaledWidth) / 2,
      offset.dy + (size.height - scaledHeight) / 2,
      scaledWidth,
      scaledHeight,
    );
    final canvas = context.canvas;
    canvas.save();
    canvas.clipRect(destBounds);
    paintImage(
      canvas: canvas,
      rect: scaledDest,
      image: blurred,
      fit: BoxFit.cover,
    );
    canvas.restore();
  }
}

class _SessionDetailBackgroundVeil extends StatelessWidget {
  const _SessionDetailBackgroundVeil({this.isDark});

  // Without artwork the surface is opaque, with no gradient over it.
  final bool? isDark;

  @override
  Widget build(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final pureBlack = tokens.pureBlack && isDark == true;
    final highContrast =
        tokens.highContrast || MediaQuery.highContrastOf(context);
    final color =
        SessionDetailTheme.surfaceOf(context) ??
        AlwaysStoppedAnimation<Color?>(Theme.of(context).colorScheme.surface);
    return RepaintBoundary(
      child: CustomPaint(
        painter: _SurfacePainter(
          color,
          isDark,
          pureBlack: pureBlack,
          highContrast: highContrast,
        ),
      ),
    );
  }
}

class _SurfacePainter extends CustomPainter {
  _SurfacePainter(
    this.color,
    this.isDark, {
    required this.pureBlack,
    required this.highContrast,
  }) : super(repaint: color);

  final Animation<Color?> color;
  final bool? isDark;
  final bool pureBlack;
  final bool highContrast;

  @override
  void paint(Canvas canvas, Size size) {
    final surface = color.value!;
    final dark = isDark;
    final bounds = Offset.zero & size;
    final paint = Paint();
    if (dark == null) {
      canvas.drawRect(bounds, paint..color = surface);
      return;
    }
    final baseAlpha = pureBlack && highContrast
        ? 0.94
        : pureBlack
        ? 0.90
        : highContrast
        ? 0.88
        : (dark ? 0.76 : 0.82);
    paint.color = surface.withValues(alpha: baseAlpha);
    canvas.drawRect(bounds, paint);
    paint.color = Colors.white;
    paint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        surface.withValues(
          alpha: pureBlack || highContrast ? 0.24 : (dark ? 0.32 : 0.22),
        ),
        Colors.transparent,
        surface.withValues(
          alpha: pureBlack || highContrast ? 0.36 : (dark ? 0.48 : 0.36),
        ),
      ],
      stops: const [0.0, 0.45, 1.0],
    ).createShader(bounds);
    canvas.drawRect(bounds, paint);
  }

  @override
  bool shouldRepaint(_SurfacePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.isDark != isDark ||
      oldDelegate.pureBlack != pureBlack ||
      oldDelegate.highContrast != highContrast;
}
