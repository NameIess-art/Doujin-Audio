import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../errors/native_result.dart';
import '../logging/app_log_service.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';

typedef _TaskbarCover = ({String path, int? trackKey});

class NotificationsPlatformService {
  NotificationsPlatformService({
    MethodChannel? channel,
    @visibleForTesting bool? isWindowsOverride,
    Duration timeout = const Duration(seconds: 5),
  }) : _client = PlatformMethodClient(
         channel ?? const MethodChannel(NotificationsChannel.name),
       ),
       _isWindowsOverride = isWindowsOverride,
       _timeout = timeout;

  final PlatformMethodClient _client;
  final bool? _isWindowsOverride;
  final Duration _timeout;
  String? _sentTaskbarCoverPath;
  int? _sentTaskbarTrackKey;
  List<String>? _taskbarCoverCandidatesInUse;
  Future<void>? _coverUpdate;

  @visibleForTesting
  Future<void>? get pendingCoverUpdate => _coverUpdate;
  Map<String, dynamic>? _latestTaskbarPayload;
  int _syncRevision = 0;

  bool get _isWindows =>
      _isWindowsOverride ?? defaultTargetPlatform == TargetPlatform.windows;

  Future<NativeResult<void>> syncUnifiedPlaybackNotifications(
    Map<String, dynamic> payload,
  ) async {
    if (!_isWindows) return const NativeSuccess<void>();
    final candidates = _taskbarCoverCandidates(payload);
    final candidatePaths = candidates.keys.toList(growable: false);
    final changed = !listEquals(candidatePaths, _taskbarCoverCandidatesInUse);
    final revision = changed ? ++_syncRevision : _syncRevision;
    _latestTaskbarPayload = payload;
    _taskbarCoverCandidatesInUse = candidatePaths;
    final result = await _invoke(
      NotificationsMethod.syncUnifiedPlaybackNotifications,
      arguments: payload,
      timeoutMessage: 'Notification sync timed out.',
    );
    if (revision != _syncRevision) return result;
    if (changed && !result.isOk) {
      _taskbarCoverCandidatesInUse = null;
    } else if (changed) {
      // The facade serializes control updates. Never keep its lane occupied
      // while reading artwork from a slow drive.
      _coverUpdate = _resolveTaskbarCover(candidatePaths, revision);
    } else if (result.isOk) {
      _sentTaskbarTrackKey = candidates[_sentTaskbarCoverPath];
    }
    return result;
  }

  Future<void> _resolveTaskbarCover(List<String> paths, int revision) async {
    String? coverPath;
    for (final path in paths) {
      if (path == _sentTaskbarCoverPath) {
        coverPath = path;
        break;
      }
      final valid = await _isValidTaskbarCoverFile(
        path,
      ).timeout(_timeout, onTimeout: () => false);
      if (revision != _syncRevision) return;
      if (valid) {
        coverPath = path;
        break;
      }
    }
    final payload = _latestTaskbarPayload;
    if (revision != _syncRevision || payload == null) return;
    if (coverPath != _sentTaskbarCoverPath) {
      final result = await _invoke(
        NotificationsMethod.syncUnifiedPlaybackNotifications,
        arguments: coverPath != null
            ? <String, dynamic>{
                ...payload,
                'taskbarCoverPath': coverPath,
                'taskbarCoverKey': coverPath,
              }
            : <String, dynamic>{
                ...payload,
                'taskbarCover': null,
                'taskbarCoverPath': null,
              },
        timeoutMessage: 'Notification sync timed out.',
      );
      if (revision != _syncRevision) return;
      if (!result.isOk) {
        _taskbarCoverCandidatesInUse = null;
        return;
      }
      _sentTaskbarCoverPath = coverPath;
    }
    _sentTaskbarTrackKey = _taskbarCoverCandidates(
      _latestTaskbarPayload!,
    )[coverPath];
  }

  Future<NativeResult<void>> clearUnifiedPlaybackNotifications() {
    _syncRevision++;
    _latestTaskbarPayload = null;
    _sentTaskbarCoverPath = null;
    _sentTaskbarTrackKey = null;
    _taskbarCoverCandidatesInUse = null;
    _coverUpdate = null;
    return _invoke(
      NotificationsMethod.clearUnifiedPlaybackNotifications,
      timeoutMessage: 'Notification clear timed out.',
    );
  }

  Map<String, int?> _taskbarCoverCandidates(Map<String, dynamic> payload) {
    final items = payload['items'];
    if (items is! List<Object?>) return const {};
    _TaskbarCover? focusedPlayingCover;
    _TaskbarCover? retainedCover;
    final playingCovers = <_TaskbarCover>[];
    final recentCovers = <({_TaskbarCover cover, int order})>[];
    final temporaryCovers = <_TaskbarCover>[];
    for (final item in items.whereType<Map<Object?, Object?>>()) {
      final path = item['artPath'];
      if (path is! String || path.isEmpty) continue;
      final isAudio = item['isVideo'] != true;
      final trackKey = item['taskbarTrackKey'];
      final order = item['taskbarPlaybackOrder'];
      final cover = (
        path: path,
        trackKey: isAudio && trackKey is int ? trackKey : null,
      );
      if (isAudio && item['playing'] == true) {
        if (item['id'] == payload['mainSessionId']) {
          focusedPlayingCover = cover;
        } else {
          playingCovers.add(cover);
        }
      } else if (cover.trackKey != null && order is int) {
        if (cover.trackKey == _sentTaskbarTrackKey) {
          retainedCover = cover;
        } else {
          recentCovers.add((cover: cover, order: order));
        }
      }
      if (item['isTemporary'] == true) temporaryCovers.add(cover);
    }
    recentCovers.sort((a, b) => b.order.compareTo(a.order));
    final candidates = <String, int?>{};
    for (final cover in [
      ?focusedPlayingCover,
      ...playingCovers,
      ?retainedCover,
      for (final recent in recentCovers) recent.cover,
      ...temporaryCovers,
    ]) {
      candidates.putIfAbsent(cover.path, () => cover.trackKey);
    }
    return candidates;
  }

  /// Validates image magic bytes with a 12-byte read so invalid covers fall
  /// through without flushing Flutter's GPU raster pipeline or transferring
  /// 307 KB of RGBA pixels over the platform channel; the Windows runner
  /// decodes, crops, and scales the path asynchronously via WIC.
  static Future<bool> _isValidTaskbarCoverFile(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return false;
      final header = <int>[];
      await for (final chunk in file.openRead(0, 12)) {
        header.addAll(chunk);
        if (header.length >= 12) break;
      }
      if (header.length < 2) return false;
      // PNG: 89 50 4E 47 0D 0A 1A 0A
      if (header.length >= 8 &&
          header[0] == 0x89 &&
          header[1] == 0x50 &&
          header[2] == 0x4E &&
          header[3] == 0x47 &&
          header[4] == 0x0D &&
          header[5] == 0x0A &&
          header[6] == 0x1A &&
          header[7] == 0x0A) {
        return true;
      }
      // JPEG: FF D8 FF
      if (header.length >= 3 &&
          header[0] == 0xFF &&
          header[1] == 0xD8 &&
          header[2] == 0xFF) {
        return true;
      }
      // GIF: GIF87a / GIF89a
      if (header.length >= 6 &&
          header[0] == 0x47 &&
          header[1] == 0x49 &&
          header[2] == 0x46 &&
          header[3] == 0x38 &&
          (header[4] == 0x37 || header[4] == 0x39) &&
          header[5] == 0x61) {
        return true;
      }
      // BMP: BM
      if (header[0] == 0x42 && header[1] == 0x4D) {
        return true;
      }
      // WebP: RIFF....WEBP
      if (header.length >= 12 &&
          header[0] == 0x52 &&
          header[1] == 0x49 &&
          header[2] == 0x46 &&
          header[3] == 0x46 &&
          header[8] == 0x57 &&
          header[9] == 0x45 &&
          header[10] == 0x42 &&
          header[11] == 0x50) {
        return true;
      }
      return false;
    } on Exception catch (error) {
      AppLogService.warning('taskbar_cover_probe_failed', error: error);
      return false;
    }
  }

  Future<NativeResult<void>> _invoke(
    String method, {
    Map<String, dynamic>? arguments,
    required String timeoutMessage,
  }) async {
    if (!_isWindows) return const NativeSuccess<void>();
    final result = await _client
        .invoke<void>(method, arguments: arguments, decode: (_) {})
        .timeout(
          _timeout,
          onTimeout: () => NativeFailure<void>(
            timeoutMessage,
            code: NativeErrorCode.platformError,
          ),
        );
    if (result case NativeFailure<void>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'notifications_platform_method_failed method=$method code=$code',
        error: <String, Object?>{'message': message, 'details': details},
      );
    }
    return result;
  }
}
