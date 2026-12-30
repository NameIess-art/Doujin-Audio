import 'dart:async';

import 'asmr_download_models.dart';

final class AsmrDownloadRateController {
  AsmrDownloadRateController({
    required this.speedLimitMB,
    required AsmrDownloadTaskSnapshot? Function(String workId) readTask,
    required void Function(String workId, AsmrDownloadTaskSnapshot task)
    writeTask,
    required void Function(Set<String> changedWorkIds) onRatesChanged,
  }) : _readTask = readTask,
       _writeTask = writeTask,
       _onRatesChanged = onRatesChanged;

  final int Function()? speedLimitMB;
  final AsmrDownloadTaskSnapshot? Function(String workId) _readTask;
  final void Function(String workId, AsmrDownloadTaskSnapshot task) _writeTask;
  final void Function(Set<String> changedWorkIds) _onRatesChanged;

  final Stopwatch _clock = Stopwatch()..start();
  int _availableAt = 0;
  final Map<String, List<(int, int)>> _samples = {};
  final Map<String, int> _received = {};
  Timer? _sampling;

  // Reserve time synchronously so parallel responses share one bandwidth limit.
  FutureOr<List<int>> pace(List<int> chunk) {
    final limit = speedLimitMB?.call() ?? 0;
    if (limit <= 0) {
      _availableAt = 0;
      return chunk;
    }
    final now = _clock.elapsedMicroseconds;
    if (_availableAt < now) _availableAt = now;
    _availableAt += (chunk.length * 1000000 / (limit * 1024 * 1024)).ceil();
    return Future.delayed(
      Duration(microseconds: _availableAt - now),
      () => chunk,
    );
  }

  void recordReceivedBytes(String workId, int chunkLength) {
    if (chunkLength <= 0) return;
    if (_readTask(workId)?.status == AsmrDownloadTaskStatus.downloading) {
      _samples.putIfAbsent(workId, () => [(_clock.elapsedMilliseconds, 0)]);
      _received[workId] = (_received[workId] ?? 0) + chunkLength;
      _sampling ??= Timer.periodic(
        const Duration(milliseconds: 500),
        _sampleRates,
      );
    }
  }

  void clearWork(String workId) {
    _samples.remove(workId);
    _received.remove(workId);
    stopIfIdle();
  }

  void stopIfIdle() {
    if (_samples.isEmpty) {
      _sampling?.cancel();
      _sampling = null;
    }
  }

  void dispose() {
    _sampling?.cancel();
    _sampling = null;
    _samples.clear();
    _received.clear();
  }

  void _sampleRates(Timer timer) {
    final now = _clock.elapsedMilliseconds;
    final changed = <String>{};
    final stale = <String>[];
    for (final entry in _samples.entries) {
      final id = entry.key;
      final task = _readTask(id);
      if (task == null || task.status != AsmrDownloadTaskStatus.downloading) {
        stale.add(id);
        continue;
      }
      final samples = entry.value..add((now, _received[id]!));
      while (samples.length > 2 && now - samples[1].$1 >= 2500) {
        samples.removeAt(0);
      }
      final elapsed = now - samples.first.$1;
      if (elapsed < 250) continue;
      final rate = (samples.last.$2 - samples.first.$2) * 1000 ~/ elapsed;
      if (rate == task.bytesPerSecond) continue;
      _writeTask(id, task.copyWith(bytesPerSecond: rate));
      changed.add(id);
    }
    for (final id in stale) {
      _samples.remove(id);
      _received.remove(id);
    }
    if (changed.isNotEmpty) _onRatesChanged(changed);
    if (_samples.isEmpty) {
      timer.cancel();
      _sampling = null;
    }
  }
}
