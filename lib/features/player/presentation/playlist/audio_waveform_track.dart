import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/media/media_file_support.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/media/path_matcher.dart';
import '../../../../core/media/playback_media_reference.dart';
import '../../../settings/presentation/settings_providers.dart';
import '../../application/audio_waveform.dart';
import '../../application/playback_session_snapshot.dart';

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
              settingsStateProvider.select((s) => s.value?.audioWaveformEnabled),
            );
            final shape =
                enabled != true ||
                    duration <= Duration.zero ||
                    PathMatcher.isRemoteUri(path)
                ? null
                : ref
                      .watch(
                        audioWaveformProvider((
                          path: path,
                          durationMs: duration.inMilliseconds,
                          modifiedMs: track?.modifiedAt?.millisecondsSinceEpoch,
                          size: track?.fileSizeBytes,
                        )),
                      )
                      .asData
                      ?.value;
            return SliderTheme(
              data: SliderTheme.of(context).copyWith(trackShape: shape),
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
    final height = min(32.0, parentBox.size.height - 4);
    _layout(Size(rect.width, height));
    final rtl = textDirection == TextDirection.rtl;
    double distance(Offset point) =>
        (rtl ? rect.right - point.dx : point.dx - rect.left).clamp(
          0,
          rect.width,
        );
    final played = distance(thumbCenter);
    final buffered = max(played, distance(secondaryOffset ?? thumbCenter));
    final color = sliderTheme.activeTrackColor!;
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(rtl ? rect.right : rect.left, rect.center.dy);
    if (rtl) canvas.scale(-1, 1);
    void draw(double from, double to, Color tint) {
      if (to <= from) return;
      canvas.save();
      canvas.clipRect(
        Rect.fromLTRB(from, -height, to, height),
        doAntiAlias: false,
      );
      canvas.drawPath(_bars, Paint()..color = tint);
      canvas.restore();
    }

    draw(0, played, isEnabled ? color : sliderTheme.disabledActiveTrackColor!);
    draw(played, buffered, color.withValues(alpha: .48));
    draw(buffered, rect.width, sliderTheme.inactiveTrackColor!);
    canvas.restore();
  }
}
