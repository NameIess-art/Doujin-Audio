import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui show Gradient;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/media/media_file_support.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/media/path_matcher.dart';
import '../../../../core/media/playback_media_reference.dart';
import '../../../settings/presentation/settings_providers.dart';
import '../../application/audio_waveform.dart';
import '../../application/playback_session_snapshot.dart';
import '../playback_providers.dart';

final remoteWaveformSourceProvider = FutureProvider.autoDispose
    .family<
      WaveformSource?,
      ({MusicTrack? track, String path, int durationMs})
    >((ref, request) async {
      if (!PathMatcher.isRemoteUri(request.path)) {
        return localWaveformSource(request.path, request.durationMs);
      }
      final track = request.track;
      if (track == null ||
          track.isVideo ||
          isVideoMediaFile(request.path) ||
          PlaybackMediaReference.parse(request.path).isChapter) {
        return null;
      }
      final service = ref.watch(playbackSubtitleServiceProvider);
      final work = track.remoteMetadata?['workKey'];
      if (work is String) {
        final changes = service.downloadChanges
            ?.call(work)
            .listen((_) => ref.invalidateSelf());
        if (changes != null) ref.onDispose(changes.cancel);
      }
      final local = await service.findLocalAudio(track, request.path);
      return localWaveformSource(local, request.durationMs);
    });

final audioWaveformProvider = FutureProvider.autoDispose
    .family<AudioWaveformTrack?, WaveformSource>((ref, source) async {
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      final peaks = await loadAudioWaveform(source, cancelled: () => cancelled);
      return peaks == null ? null : AudioWaveformTrack(peaks);
    });

class AudioWaveformProgress extends StatelessWidget {
  const AudioWaveformProgress({
    super.key,
    required this.session,
    required this.path,
    required this.track,
    required this.child,
  });

  final PlaybackSessionSnapshot session;
  final String path;
  final MusicTrack? track;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (track?.isVideo == true ||
        isVideoMediaFile(path) ||
        isVideoMediaFile(session.currentTrackPath) ||
        (PathMatcher.isRemoteUri(session.currentTrackPath) &&
            PlaybackMediaReference.parse(session.currentTrackPath).isChapter)) {
      return child;
    }
    return StreamBuilder<Duration?>(
      stream: session.durationStream,
      initialData: session.duration,
      builder: (context, snapshot) {
        final duration = snapshot.data ?? track?.duration ?? Duration.zero;
        return Consumer(
          builder: (context, ref, _) {
            final enabled = ref.watch(
              settingsStateProvider.select(
                (s) => s.value?.audioWaveformEnabled,
              ),
            );
            // Quantize duration to 250ms buckets so minor VBR duration
            // refinements do not cancel and restart full-track decoding.
            final bucketedDurationMs = duration > Duration.zero
                ? max(250, ((duration.inMilliseconds + 125) ~/ 250) * 250)
                : 0;
            WaveformSource? source;
            if (enabled == true && bucketedDurationMs > 0) {
              if (PathMatcher.isRemoteUri(path) ||
                  PathMatcher.isRemoteUri(session.currentTrackPath)) {
                source = ref
                    .watch(
                      remoteWaveformSourceProvider((
                        track: track,
                        path: path,
                        durationMs: bucketedDurationMs,
                      )),
                    )
                    .asData
                    ?.value;
              } else {
                source = (
                  path: path,
                  durationMs: bucketedDurationMs,
                  modifiedMs: track?.modifiedAt?.millisecondsSinceEpoch,
                  size: track?.fileSizeBytes,
                );
              }
            }
            final shape = source == null
                ? null
                : ref.watch(audioWaveformProvider(source)).asData?.value;
            final sliderTheme = SliderTheme.of(context);
            return SliderTheme(
              data: shape == null
                  ? sliderTheme
                  : sliderTheme.copyWith(
                      trackShape: shape,
                      activeTrackColor:
                          sliderTheme.activeTrackColor ??
                          Theme.of(context).colorScheme.primary,
                    ),
              child: child,
            );
          },
        );
      },
    );
  }
}

class AudioWaveformTrack extends RoundedRectSliderTrackShape {
  AudioWaveformTrack(this.peaks) : assert(peaks.isNotEmpty);

  final Uint8List peaks;
  Size? _size;
  final _bars = Path();
  final _paint = Paint();
  double? _cachedShaderWidth;
  double? _cachedPlayedStop;
  double? _cachedBufferedStop;
  Color? _cachedActiveColor;
  Color? _cachedBufferedColor;
  Color? _cachedInactiveColor;
  Shader? _cachedShader;

  // Keep the geometry stable while playback and buffering move the clip edges.
  void _layout(Size size) {
    if (_size == size) return;
    _size = size;
    _bars.reset();
    final count = max(1, (size.width / 3.5).floor());
    final step = size.width / count;
    final width = min(2.5, step * .68);
    for (var i = 0; i < count; i++) {
      final start = i * peaks.length ~/ count;
      final end = max(start + 1, (i + 1) * peaks.length ~/ count);
      var peak = 0;
      for (var j = start; j < end; j++) {
        peak = max(peak, peaks[j]);
      }
      final height = 2 + (size.height - 2) * peak / 255;
      _bars.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset((i + .5) * step, 0),
            width: width,
            height: height,
          ),
          Radius.circular(width / 2),
        ),
      );
    }
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (rect.width <= 0 || parentBox.size.height < 6) return;
    final height = min(24.0, parentBox.size.height - 4);
    _layout(Size(rect.width, height));
    final rtl = textDirection == TextDirection.rtl;
    double distance(Offset point) =>
        (rtl ? rect.right - point.dx : point.dx - rect.left).clamp(
          0,
          rect.width,
        );
    final played = distance(thumbCenter);
    final buffered = max(played, distance(secondaryOffset ?? thumbCenter));
    final color =
        sliderTheme.activeTrackColor ??
        sliderTheme.thumbColor ??
        sliderTheme.valueIndicatorColor ??
        sliderTheme.inactiveTrackColor ??
        sliderTheme.disabledActiveTrackColor ??
        sliderTheme.disabledInactiveTrackColor ??
        const Color(0xFF8E8E93);
    final activeColor = isEnabled
        ? color
        : (sliderTheme.disabledActiveTrackColor ??
              color.withValues(alpha: 0.38));
    final bufferedColor = color.withValues(alpha: .48);
    final inactiveColor =
        sliderTheme.inactiveTrackColor ?? color.withValues(alpha: 0.22);
    final playedStop = (played / rect.width).clamp(0.0, 1.0);
    final bufferedStop = (buffered / rect.width).clamp(playedStop, 1.0);
    // Quantize stops to whole logical pixel increments so sub-pixel progress
    // ticks reuse the cached linear gradient shader without reallocating.
    final quantizedPlayed = (playedStop * rect.width).round() / rect.width;
    final quantizedBuffered = max(
      quantizedPlayed,
      (bufferedStop * rect.width).round() / rect.width,
    );
    if (quantizedPlayed >= 1.0) {
      _paint
        ..shader = null
        ..color = activeColor;
    } else if (quantizedBuffered <= 0.0) {
      _paint
        ..shader = null
        ..color = inactiveColor;
    } else {
      if (_cachedShader == null ||
          _cachedShaderWidth != rect.width ||
          _cachedPlayedStop != quantizedPlayed ||
          _cachedBufferedStop != quantizedBuffered ||
          _cachedActiveColor != activeColor ||
          _cachedBufferedColor != bufferedColor ||
          _cachedInactiveColor != inactiveColor) {
        final colors = <Color>[];
        final stops = <double>[];
        if (quantizedPlayed > 0.0) {
          colors
            ..add(activeColor)
            ..add(activeColor);
          stops
            ..add(0.0)
            ..add(quantizedPlayed);
        }
        if (quantizedBuffered > quantizedPlayed) {
          colors
            ..add(bufferedColor)
            ..add(bufferedColor);
          stops
            ..add(quantizedPlayed)
            ..add(quantizedBuffered);
        }
        if (quantizedBuffered < 1.0) {
          colors
            ..add(inactiveColor)
            ..add(inactiveColor);
          stops
            ..add(quantizedBuffered)
            ..add(1.0);
        }
        _cachedShaderWidth = rect.width;
        _cachedPlayedStop = quantizedPlayed;
        _cachedBufferedStop = quantizedBuffered;
        _cachedActiveColor = activeColor;
        _cachedBufferedColor = bufferedColor;
        _cachedInactiveColor = inactiveColor;
        _cachedShader = ui.Gradient.linear(
          Offset.zero,
          Offset(rect.width, 0),
          colors,
          stops,
        );
      }
      _paint.shader = _cachedShader;
    }
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(rtl ? rect.right : rect.left, rect.center.dy);
    if (rtl) canvas.scale(-1, 1);
    canvas.drawPath(_bars, _paint);
    canvas.restore();
  }
}
