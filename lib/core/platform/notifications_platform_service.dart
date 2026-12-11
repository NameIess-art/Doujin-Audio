import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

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
  List<String> _sentTaskbarCoverCandidates = const [];
  int _syncRevision = 0;
  // The Windows runner consumes a fixed-size, opaque RGBA thumbnail.
  static const _taskbarWidth = 320;
  static const _taskbarHeight = 240;

  bool get _isWindows =>
      _isWindowsOverride ?? defaultTargetPlatform == TargetPlatform.windows;

  Future<NativeResult<void>> syncUnifiedPlaybackNotifications(
    Map<String, dynamic> payload,
  ) async {
    if (!_isWindows) return const NativeSuccess<void>();
    final revision = ++_syncRevision;
    final candidates = _taskbarCoverCandidates(payload);
    final candidatePaths = candidates.keys.toList(growable: false);
    var coverPath = _sentTaskbarCoverPath;
    Uint8List? cover;
    if (!listEquals(candidatePaths, _sentTaskbarCoverCandidates)) {
      coverPath = null;
      for (final path in candidatePaths) {
        if (path == _sentTaskbarCoverPath) {
          coverPath = path;
          break;
        }
        cover = await _readTaskbarCover(
          path,
        ).timeout(_timeout, onTimeout: () => null);
        if (revision != _syncRevision) return const NativeSuccess<void>();
        if (cover != null) {
          coverPath = path;
          break;
        }
      }
    }
    final coverChanged = coverPath != _sentTaskbarCoverPath;
    final result = await _invoke(
      NotificationsMethod.syncUnifiedPlaybackNotifications,
      arguments: {
        ...payload,
        if (coverChanged) 'taskbarCover': cover,
        if (coverChanged && coverPath != null) 'taskbarCoverKey': coverPath,
      },
      timeoutMessage: 'Notification sync timed out.',
    );
    if (result.isOk && revision == _syncRevision) {
      _sentTaskbarCoverPath = coverPath;
      _sentTaskbarTrackKey = candidates[coverPath];
      _sentTaskbarCoverCandidates = candidatePaths;
    }
    return result;
  }

  Future<NativeResult<void>> clearUnifiedPlaybackNotifications() {
    _syncRevision++;
    _sentTaskbarCoverPath = null;
    _sentTaskbarTrackKey = null;
    _sentTaskbarCoverCandidates = const [];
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

  static Future<Uint8List?> _readTaskbarCover(String path) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        await File(path).readAsBytes(),
      );
      // Keep decoding on Flutter's image pipeline so taskbar artwork supports
      // the same formats as the card, including WebP on stock Windows installs.
      final ui.Image source;
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          final width = descriptor.width;
          final height = descriptor.height;
          final scale = math.min(
            1.0,
            math.min(
              1280 / math.max(width, height),
              math.max(_taskbarWidth / width, _taskbarHeight / height),
            ),
          );
          final codec = await descriptor.instantiateCodec(
            targetWidth: width >= height ? (width * scale).round() : null,
            targetHeight: height > width ? (height * scale).round() : null,
          );
          try {
            source = (await codec.getNextFrame()).image;
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final width = source.width.toDouble();
      final height = source.height.toDouble();
      final cropWidth = math.min(
        width,
        height * _taskbarWidth / _taskbarHeight,
      );
      final cropHeight = math.min(
        height,
        width * _taskbarHeight / _taskbarWidth,
      );
      canvas.drawColor(const ui.Color(0xff000000), ui.BlendMode.src);
      canvas.drawImageRect(
        source,
        ui.Rect.fromCenter(
          center: ui.Offset(width / 2, height / 2),
          width: cropWidth,
          height: cropHeight,
        ),
        ui.Rect.fromLTWH(
          0,
          0,
          _taskbarWidth.toDouble(),
          _taskbarHeight.toDouble(),
        ),
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(_taskbarWidth, _taskbarHeight);
        try {
          return (await image.toByteData())?.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
        source.dispose();
      }
    } on Exception catch (error) {
      AppLogService.warning('taskbar_cover_decode_failed', error: error);
      return null;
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
