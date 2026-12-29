import 'dart:async';

import '../../../core/media/audio_detail.dart';
import '../../../core/media/music_track.dart';
import '../../../core/persistence/app_preferences.dart';
import '../domain/audio_effects.dart';

class WorkAudioEffectsPreset {
  const WorkAudioEffectsPreset({
    required this.audioEffects,
    required this.channelSwapEnabled,
    required this.speed,
    required this.updatedAtMs,
  });

  final AudioEffectsState audioEffects;
  final bool channelSwapEnabled;
  final double speed;
  final int updatedAtMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'audioEffects': audioEffects.toJson(),
    'channelSwapEnabled': channelSwapEnabled,
    'speed': speed,
    'updatedAtMs': updatedAtMs,
  };

  factory WorkAudioEffectsPreset.fromJson(Map<Object?, Object?> raw) =>
      WorkAudioEffectsPreset(
        audioEffects: AudioEffectsState.fromJson(raw['audioEffects']),
        channelSwapEnabled: raw['channelSwapEnabled'] as bool? ?? false,
        speed: (raw['speed'] as num?)?.toDouble() ?? 1.0,
        updatedAtMs: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
}

/// Lightweight per-work audio effects & speed memory stored in preferences.
class WorkAudioEffectsMemory {
  WorkAudioEffectsMemory._();

  static final WorkAudioEffectsMemory instance = WorkAudioEffectsMemory._();
  static const String _prefsKey = 'work_audio_effects_memory_v1';
  static const int _maxEntries = 200;

  Map<String, WorkAudioEffectsPreset>? _cache;
  Future<void>? _loadFuture;

  static String? workKeyForTrack(MusicTrack? track, String trackPath) {
    if (track != null) {
      final code =
          AudioDetail.findRjCodeInText(track.groupTitle) ??
          AudioDetail.findRjCodeInText(track.groupKey) ??
          AudioDetail.findRjCodeInText(track.path);
      if (code != null) return 'code:$code';
      if (track.groupKey.trim().isNotEmpty) return track.groupKey.trim();
    }
    final fromPath = AudioDetail.findRjCodeInText(trackPath);
    if (fromPath != null) return 'code:$fromPath';
    if (trackPath.trim().isEmpty) return null;
    return trackPath.trim();
  }

  Future<Map<String, WorkAudioEffectsPreset>> _ensureLoaded() async {
    if (_cache != null) return _cache!;
    _loadFuture ??= () async {
      final raw = await AppPreferences.readJson<Map<String, dynamic>>(
        _prefsKey,
        (value) => value is Map
            ? Map<String, dynamic>.from(value)
            : const <String, dynamic>{},
      );
      final map = <String, WorkAudioEffectsPreset>{};
      if (raw != null) {
        for (final entry in raw.entries) {
          final value = entry.value;
          if (value is Map) {
            map[entry.key] = WorkAudioEffectsPreset.fromJson(value);
          }
        }
      }
      _cache = map;
    }();
    await _loadFuture;
    return _cache ??= <String, WorkAudioEffectsPreset>{};
  }

  Future<WorkAudioEffectsPreset?> read(String workKey) async {
    if (workKey.isEmpty) return null;
    final map = await _ensureLoaded();
    return map[workKey];
  }

  Future<void> save(
    String workKey, {
    required AudioEffectsState audioEffects,
    required bool channelSwapEnabled,
    required double speed,
  }) async {
    if (workKey.isEmpty) return;
    final map = await _ensureLoaded();
    map[workKey] = WorkAudioEffectsPreset(
      audioEffects: audioEffects,
      channelSwapEnabled: channelSwapEnabled,
      speed: speed,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (map.length > _maxEntries) {
      final sortedKeys = map.entries.toList(growable: false)
        ..sort((a, b) => a.value.updatedAtMs.compareTo(b.value.updatedAtMs));
      final overflow = map.length - _maxEntries;
      for (var i = 0; i < overflow; i++) {
        map.remove(sortedKeys[i].key);
      }
    }
    await AppPreferences.writeJson(
      _prefsKey,
      {for (final entry in map.entries) entry.key: entry.value.toJson()},
    );
  }

  Future<void> remove(String workKey) async {
    if (workKey.isEmpty) return;
    final map = await _ensureLoaded();
    if (map.remove(workKey) == null) return;
    await AppPreferences.writeJson(
      _prefsKey,
      {for (final entry in map.entries) entry.key: entry.value.toJson()},
    );
  }
}
