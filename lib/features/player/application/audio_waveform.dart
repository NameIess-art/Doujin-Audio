import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/cache/app_cache_service.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/platform/windows_media_tools.dart';
import 'audio_decode.dart';

typedef WaveformSource = ({
  String path,
  int durationMs,
  int? modifiedMs,
  int? size,
});

/// FFmpeg measures the loudest channel in each interval, without downmixing
/// binaural recordings or writing decoded PCM to disk.
Future<Uint8List?> loadAudioWaveform(
  WaveformSource source, {
  required bool Function() cancelled,
  WindowsMediaTools? windowsTools,
}) async {
  final path = source.path;
  final document = PathMatcher.isContentUri(path);
  if (source.durationMs <= 0 ||
      cancelled() ||
      (document ? !Platform.isAndroid : !p.isAbsolute(path))) {
    return null;
  }
  try {
    final stat = document ? null : await File(path).stat();
    if (stat != null &&
        (stat.type != FileSystemEntityType.file || stat.size <= 0)) {
      return null;
    }
    final modified = stat?.modified.microsecondsSinceEpoch ?? source.modifiedMs;
    final size = stat?.size ?? source.size;
    final digest = sha256.convert(
      utf8.encode(
        jsonEncode([
          path,
          size,
          modified,
          stat?.changed.microsecondsSinceEpoch,
          source.durationMs,
        ]),
      ),
    );
    final root = Directory(
      p.join((await getTemporaryDirectory()).path, 'audio_waveforms'),
    );
    final cache = File(p.join(root.path, '$digest.peaks'));
    final lease = AppCacheService.protectPaths([root.path, path]);
    try {
      if (modified != null && await cache.exists()) {
        final length = await cache.length();
        if (length > 0 && length <= 4096) return await cache.readAsBytes();
      }
      if (cancelled()) return null;
      await root.create(recursive: true);
      final work = await root.createTemp('decode_');
      try {
        final peaks = File(p.join(work.path, 'levels.txt'));
        final escaped = peaks.path
            .replaceAll(r'\', '/')
            .replaceAll(':', r'\:')
            .replaceAll("'", r"'\\\''");
        final samples = (source.durationMs * 24 / 1024).ceil().clamp(
          32,
          240000,
        );
        final elapsed = Stopwatch()..start();
        final completed = await runAudioDecode(
          path,
          [
            '-map',
            '0:a:0',
            '-frames:a',
            '4097',
            '-af',
            "aresample=24000,asetnsamples=n=$samples:p=0,"
                "astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=Peak_level,"
                "ametadata=mode=print:key=lavfi.astats.Overall.Peak_level:file='$escaped'",
            '-f',
            'null',
            '-',
          ],
          inputArguments: [
            '-threads',
            '1',
            '-filter_threads',
            '1',
            '-protocol_whitelist',
            document ? 'saf,file' : 'file',
          ],
          windowsTools: windowsTools,
          isCancelled: () =>
              cancelled() || elapsed.elapsed > const Duration(minutes: 3),
        );
        if (!completed || cancelled() || await peaks.length() > 512 * 1024) {
          return null;
        }
        final values = parseWaveformLevels(await peaks.readAsString());
        if (values == null || cancelled()) return null;
        if (modified != null) {
          final pending = await File(
            p.join(work.path, 'pending'),
          ).writeAsBytes(values);
          await pending.rename(cache.path);
          AppCacheService.scheduleEnforce();
        }
        return values;
      } finally {
        await work.delete(recursive: true);
      }
    } finally {
      lease.release();
    }
  } catch (error) {
    if (!cancelled()) {
      AppLogService.warning('waveform_unavailable: ${error.runtimeType}');
    }
    return null;
  }
}

Uint8List? parseWaveformLevels(String metadata) {
  const prefix = 'lavfi.astats.Overall.Peak_level=';
  final levels = <double>[];
  var peak = double.negativeInfinity;
  for (final line in const LineSplitter().convert(metadata)) {
    if (!line.startsWith(prefix)) continue;
    final raw = line.substring(prefix.length);
    final db = raw == '-inf' ? double.negativeInfinity : double.tryParse(raw);
    if (db == null ||
        db.isNaN ||
        db == double.infinity ||
        levels.length >= 4096) {
      return null;
    }
    peak = max(peak, db);
    levels.add(db);
  }
  if (levels.isEmpty) return null;
  final scale = max(-42.0, peak);
  return Uint8List.fromList([
    for (final db in levels)
      (255 * pow(10, (db - scale) / 40)).round().clamp(0, 255),
  ]);
}
