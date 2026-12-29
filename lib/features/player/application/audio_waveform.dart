import 'dart:async';
import 'dart:collection';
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

const int _maxWaveformMemoryCacheEntries = 32;
const int _maxConcurrentWaveformDecodes = 2;

final LinkedHashMap<String, Uint8List> _waveformMemoryCache =
    LinkedHashMap<String, Uint8List>();
int _activeWaveformDecodes = 0;
final Queue<Completer<void>> _waveformDecodeWaiters = Queue<Completer<void>>();

Uint8List? _readWaveformMemoryCache(String key) {
  final cached = _waveformMemoryCache.remove(key);
  if (cached != null) {
    _waveformMemoryCache[key] = cached;
  }
  return cached;
}

void _writeWaveformMemoryCache(String key, Uint8List peaks) {
  _waveformMemoryCache.remove(key);
  _waveformMemoryCache[key] = peaks;
  while (_waveformMemoryCache.length > _maxWaveformMemoryCacheEntries) {
    _waveformMemoryCache.remove(_waveformMemoryCache.keys.first);
  }
}

Future<bool> _acquireWaveformDecodeSlot(bool Function() cancelled) async {
  while (_activeWaveformDecodes >= _maxConcurrentWaveformDecodes) {
    if (cancelled()) return false;
    final waiter = Completer<void>();
    _waveformDecodeWaiters.add(waiter);
    await waiter.future;
  }
  if (cancelled()) {
    _wakeNextWaveformDecodeWaiter();
    return false;
  }
  _activeWaveformDecodes++;
  return true;
}

void _releaseWaveformDecodeSlot() {
  if (_activeWaveformDecodes > 0) _activeWaveformDecodes--;
  _wakeNextWaveformDecodeWaiter();
}

void _wakeNextWaveformDecodeWaiter() {
  while (_waveformDecodeWaiters.isNotEmpty) {
    final next = _waveformDecodeWaiters.removeFirst();
    if (!next.isCompleted) {
      next.complete();
      break;
    }
  }
}

typedef WaveformSource = ({
  String path,
  int durationMs,
  int? modifiedMs,
  int? size,
});

Future<WaveformSource?> localWaveformSource(
  String? path,
  int durationMs,
) async {
  if (path == null || !p.isAbsolute(path) || durationMs <= 0) return null;
  try {
    final file = File(path);
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || stat.size <= 0) return null;
    final handle = await file.open();
    await handle.close();
    return (
      path: path,
      durationMs: durationMs,
      modifiedMs: stat.modified.millisecondsSinceEpoch,
      size: stat.size,
    );
  } on FileSystemException {
    return null;
  }
}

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
    final canCache = modified != null || (size != null && size > 0);
    final digest = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              path,
              size,
              modified,
              stat?.changed.microsecondsSinceEpoch,
              source.durationMs,
            ]),
          ),
        )
        .toString();
    if (canCache) {
      final memoryHit = _readWaveformMemoryCache(digest);
      if (memoryHit != null) return memoryHit;
    }
    final root = Directory(
      p.join((await getTemporaryDirectory()).path, 'audio_waveforms'),
    );
    final cache = File(p.join(root.path, '$digest.peaks'));
    final lease = AppCacheService.protectPaths([root.path, path]);
    try {
      if (canCache && await cache.exists()) {
        final length = await cache.length();
        if (length > 0 && length <= 4096) {
          final bytes = await cache.readAsBytes();
          _writeWaveformMemoryCache(digest, bytes);
          return bytes;
        }
      }
      if (cancelled()) return null;
      if (!await _acquireWaveformDecodeSlot(cancelled)) return null;
      try {
        if (canCache) {
          final memoryHit = _readWaveformMemoryCache(digest);
          if (memoryHit != null) return memoryHit;
          if (await cache.exists()) {
            final length = await cache.length();
            if (length > 0 && length <= 4096) {
              final bytes = await cache.readAsBytes();
              _writeWaveformMemoryCache(digest, bytes);
              return bytes;
            }
          }
        }
        await root.create(recursive: true);
        final work = await root.createTemp('decode_');
        try {
          final peaks = File(p.join(work.path, 'levels.txt'));
          final escaped = peaks.path
              .replaceAll(r'\', '/')
              .replaceAll(':', r'\:')
              .replaceAll("'", r"'\\\''");
          // 8 kHz preserves the visual peak envelope while cutting FFmpeg
          // resampling CPU by ~3x compared to 24 kHz.
          final samples = (source.durationMs * 8 / 1024).ceil().clamp(
            16,
            80000,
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
              "aresample=8000,asetnsamples=n=$samples:p=0,"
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
          if (canCache) {
            _writeWaveformMemoryCache(digest, values);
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
        _releaseWaveformDecodeSlot();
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
