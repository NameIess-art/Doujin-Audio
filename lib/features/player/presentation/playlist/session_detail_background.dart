import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Image, ImageFilter, Picture, PictureRecorder;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../../app/theme/app_design_tokens.dart';
import '../../../../core/ui/cover_image_retention.dart';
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
    this.isolateLayers = true,
  });

  final bool isDark;
  final Object requestKey;
  final Future<String?> coverPathFuture;
  final String? initialCoverPath;
  final ui.Image? coverPreview;
  final ValueChanged<String>? onImageError;
  final bool isolateLayers;

  @override
  State<SessionDetailBlurredCoverBackground> createState() =>
      _SessionDetailBlurredCoverBackgroundState();
}

class _SessionDetailBlurredCoverBackgroundState
    extends State<SessionDetailBlurredCoverBackground> {
  static const double _lightBlurSigma = 18.0;
  static const double _darkBlurSigma = 30.0;

  Widget? _cachedChild;
  String? _resolvedPath;
  int _cachedPathRevision = 0;
  Object? _lastReadySourceKey;
  bool _hasDisplayedDecodedFrame = false;
  int _requestToken = 0;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialCoverPath;
    if (initial != null && initial.isNotEmpty) {
      _resolvedPath = initial;
    }
    _bindCoverPathFuture(widget.coverPathFuture);
  }

  @override
  void didUpdateWidget(
    covariant SessionDetailBlurredCoverBackground oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);
    final previewAppearedOrCleared =
        (oldWidget.coverPreview == null) != (widget.coverPreview == null);
    final requestChanged =
        oldWidget.requestKey != widget.requestKey ||
        !identical(oldWidget.coverPathFuture, widget.coverPathFuture) ||
        oldWidget.initialCoverPath != widget.initialCoverPath;
    if (requestChanged) {
      final initial = widget.initialCoverPath;
      if (initial != null && initial.isNotEmpty) {
        _resolvedPath = initial;
      }
      _bindCoverPathFuture(widget.coverPathFuture);
    }
    if (oldWidget.isDark != widget.isDark ||
        requestChanged ||
        previewAppearedOrCleared ||
        oldWidget.onImageError != widget.onImageError ||
        oldWidget.isolateLayers != widget.isolateLayers) {
      _cachedChild = null;
    }
  }

  void _bindCoverPathFuture(Future<String?> future) {
    final token = ++_requestToken;
    var bindingSynchronously = true;
    void applyResolved(String? path) {
      final normalized = path != null && path.isNotEmpty ? path : null;
      if (normalized == _resolvedPath) return;
      void assign() {
        _resolvedPath = normalized;
        if (normalized == null) {
          _hasDisplayedDecodedFrame = false;
          _lastReadySourceKey = null;
        }
        _cachedChild = null;
      }

      if (bindingSynchronously) {
        assign();
      } else if (mounted) {
        setState(assign);
      }
    }

    unawaited(
      future
          .then((path) {
            if (!mounted || token != _requestToken) return;
            applyResolved(path);
          })
          .catchError((Object _, StackTrace _) {
            if (!mounted || token != _requestToken) return;
            applyResolved(null);
          }),
    );
    bindingSynchronously = false;
  }

  Widget _buildBackground(Widget image, {Object? sourceKey}) {
    final isDark = widget.isDark;
    final surface = SessionDetailBlurredCoverSurface(
      sigma: isDark ? _darkBlurSigma : _lightBlurSigma,
      scale: isDark ? 1.12 : 1.08,
      sourceKey: sourceKey,
      child: image,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.isolateLayers)
          // Render the blur on a downsampled offscreen texture isolated in its
          // own RepaintBoundary so first-frame rasterization avoids full-screen
          // large-radius GPU blur and theme color transitions only repaint the veil.
          RepaintBoundary(
            key: const ValueKey('session_detail_blurred_cover_layer'),
            child: surface,
          )
        else
          surface,
        _SessionDetailBackgroundVeil(
          isDark: isDark,
          isolateLayer: widget.isolateLayers,
        ),
      ],
    );
  }

  Widget _buildPreview(BuildContext context) {
    final preview = widget.coverPreview;
    if (preview == null) {
      return _SessionDetailBackgroundVeil(isolateLayer: widget.isolateLayers);
    }
    // Keep preview textures in a distinct key namespace from decoded files so
    // a stale route preview can never occupy a revised cover's blur cache slot.
    return _buildBackground(
      RawImage(image: preview, fit: BoxFit.cover),
      sourceKey: ('preview', identityHashCode(preview)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activePath = _resolvedPath;
    final activeRevision = activePath == null ? 0 : coverPathRevision(activePath);
    if (_cachedPathRevision != activeRevision) {
      _cachedPathRevision = activeRevision;
      _cachedChild = null;
    }
    final requestSourceKey = activePath == null
        ? null
        : (activePath, activeRevision);
    return _cachedChild ??= Positioned.fill(
      child: IgnorePointer(
        child: activePath == null
            ? _buildPreview(context)
            : RetryingFileImage(
                path: activePath,
                onImageError: widget.onImageError,
                // Keep using the decoded flight preview until a cold background
                // request can start without competing with the route animation,
                // then retain the live blurred cover across track switches.
                deferLoadDuringInteraction: true,
                cacheWidth: 200,
                useDefaultCacheWidth: false,
                gaplessAcrossRetryKey: true,
                fit: BoxFit.cover,
                loadingBuilder: _buildPreview,
                fallbackBuilder: _buildPreview,
                resolvedFrameBuilder: (context, image, frame, synchronous) {
                  final ready = synchronous || frame != null;
                  if (ready && requestSourceKey != null) {
                    _hasDisplayedDecodedFrame = true;
                    _lastReadySourceKey = requestSourceKey;
                  }
                  if (!ready && !_hasDisplayedDecodedFrame) {
                    return _buildPreview(context);
                  }
                  return _buildBackground(
                    image,
                    sourceKey: ready
                        ? requestSourceKey
                        : (_lastReadySourceKey ?? requestSourceKey),
                  );
                },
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
  static Future<ui.Image> Function(ui.Picture picture, int width, int height)?
  debugToImageOverride;

  @visibleForTesting
  Size? get debugBlurredTextureSize => _blurredTexture == null
      ? null
      : Size(_cachedWidth.toDouble(), _cachedHeight.toDouble());

  @visibleForTesting
  Object? get debugCachedSourceKey => _cachedSourceKey;

  @visibleForTesting
  Object? get debugPendingSourceKey => _pendingSourceKey;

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
    final matchesCached = currentKey != null
        ? _cachedSourceKey == currentKey
        : (matchesCachedImage &&
              _cachedWidth == targetW &&
              _cachedHeight == targetH);
    if (_blurredTexture != null && _cachedSigma == _sigma && matchesCached) {
      if (_pendingSource != null) {
        // Cancel any in-flight blur for another track (e.g. rapid A -> B -> A)
        // so it cannot overwrite the cached texture once its toImage finishes.
        _generation++;
        _clearPending();
      }
      return;
    }

    final matchesPendingImage =
        _pendingSource != null && source.isCloneOf(_pendingSource!);
    final matchesPending = currentKey != null
        ? _pendingSourceKey == currentKey
        : (matchesPendingImage &&
              _pendingWidth == targetW &&
              _pendingHeight == targetH);
    if (_pendingSource != null && _pendingSigma == _sigma && matchesPending) {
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

    final toImageFuture =
        debugToImageOverride?.call(picture, targetW, targetH) ??
        picture.toImage(targetW, targetH);
    unawaited(
      toImageFuture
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
    // Zoom via source-rect cropping so the draw quad stays strictly inside
    // `offset & size` without an oversized scaled rect + clipRect that can
    // produce 1px bottom seams under fractional scroll offsets or rounded clips.
    final imageSize = Size(blurred.width.toDouble(), blurred.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, imageSize, size);
    final effectiveScale = math.max(1.0, _scale);
    final srcSize = Size(
      fitted.source.width / effectiveScale,
      fitted.source.height / effectiveScale,
    );
    final srcRect = Alignment.center.inscribe(srcSize, Offset.zero & imageSize);
    context.canvas.drawImageRect(
      blurred,
      srcRect,
      offset & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }
}

class _SessionDetailBackgroundVeil extends StatelessWidget {
  const _SessionDetailBackgroundVeil({this.isDark, this.isolateLayer = true});

  // Without artwork the surface is opaque, with no gradient over it.
  final bool? isDark;
  final bool isolateLayer;

  @override
  Widget build(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final pureBlack = tokens.pureBlack && isDark == true;
    final highContrast =
        tokens.highContrast || MediaQuery.highContrastOf(context);
    final color =
        SessionDetailTheme.surfaceOf(context) ??
        AlwaysStoppedAnimation<Color?>(Theme.of(context).colorScheme.surface);
    final paint = CustomPaint(
      painter: _SurfacePainter(
        color,
        isDark,
        pureBlack: pureBlack,
        highContrast: highContrast,
      ),
    );
    return isolateLayer ? RepaintBoundary(child: paint) : paint;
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
    final baseAlpha = sessionDetailVeilBaseAlpha(
      isDark: dark,
      pureBlack: pureBlack,
      highContrast: highContrast,
    );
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
