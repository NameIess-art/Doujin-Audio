import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../errors/native_result.dart';
import '../logging/app_log_service.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';

enum _TaskbarCoverFormat { invalid, wicNative, flutterDecode }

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

  static const _taskbarWidth = 320;
  static const _taskbarHeight = 240;

  final PlatformMethodClient _client;
  final bool? _isWindowsOverride;
  final Duration _timeout;
  String? _sentTaskbarCoverPath;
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
    final candidatePaths = _taskbarCoverCandidates(payload);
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
    }
    return result;
  }

  Future<void> _resolveTaskbarCover(List<String> paths, int revision) async {
    String? coverPath;
    Uint8List? decodedCover;
    for (final path in paths) {
      if (path == _sentTaskbarCoverPath) {
        coverPath = path;
        break;
      }
      final format = await _probeTaskbarCoverFormat(
        path,
      ).timeout(_timeout, onTimeout: () => _TaskbarCoverFormat.invalid);
      if (revision != _syncRevision) return;
      if (format == _TaskbarCoverFormat.wicNative) {
        coverPath = path;
        break;
      }
      if (format == _TaskbarCoverFormat.flutterDecode) {
        final rgba = await _decodeTaskbarCoverRgba(
          path,
        ).timeout(_timeout, onTimeout: () => null);
        if (revision != _syncRevision) return;
        if (rgba != null) {
          coverPath = path;
          decodedCover = rgba;
          break;
        }
      }
    }
    final payload = _latestTaskbarPayload;
    if (revision != _syncRevision || payload == null) return;
    if (coverPath != _sentTaskbarCoverPath) {
      final result = await _invoke(
        NotificationsMethod.syncUnifiedPlaybackNotifications,
        arguments: coverPath == null
            ? <String, dynamic>{
                ...payload,
                'taskbarCover': null,
                'taskbarCoverPath': null,
              }
            : decodedCover != null
            ? <String, dynamic>{
                ...payload,
                'taskbarCover': decodedCover,
                'taskbarCoverKey': coverPath,
              }
            : <String, dynamic>{
                ...payload,
                'taskbarCoverPath': coverPath,
                'taskbarCoverKey': coverPath,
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
  }

  Future<NativeResult<void>> clearUnifiedPlaybackNotifications() {
    _syncRevision++;
    _latestTaskbarPayload = null;
    _sentTaskbarCoverPath = null;
    _taskbarCoverCandidatesInUse = null;
    _coverUpdate = null;
    return _invoke(
      NotificationsMethod.clearUnifiedPlaybackNotifications,
      timeoutMessage: 'Notification clear timed out.',
    );
  }

  /// Always prefers currently playing works (focused playing session first, then
  /// any other playing session); when nothing is playing, falls back to the
  /// temporary session in the playlist.
  static List<String> _taskbarCoverCandidates(Map<String, dynamic> payload) {
    final items = payload['items'];
    if (items is! List<Object?>) return const <String>[];
    String? focusedPlayingCover;
    final playingCovers = <String>[];
    final temporaryCovers = <String>[];
    for (final item in items.whereType<Map<Object?, Object?>>()) {
      final path = item['artPath'];
      if (path is! String || path.isEmpty) continue;
      if (item['playing'] == true) {
        if (item['id'] == payload['mainSessionId']) {
          focusedPlayingCover = path;
        } else {
          playingCovers.add(path);
        }
      }
      if (item['isTemporary'] == true) {
        temporaryCovers.add(path);
      }
    }
    return <String>{
      ?focusedPlayingCover,
      ...playingCovers,
      ...temporaryCovers,
    }.toList(growable: false);
  }

  /// Probes image magic bytes with a 12-byte read. Formats built into stock
  /// Windows WIC (PNG/JPEG/GIF/BMP) are sent by path so the runner decodes them
  /// off the Flutter raster pipeline; WebP/AVIF fall back to Flutter decoding so
  /// stock Windows installs without optional WIC Store codecs still render them.
  static Future<_TaskbarCoverFormat> _probeTaskbarCoverFormat(
    String path,
  ) async {
    try {
      final file = File(path);
      if (!await file.exists()) return _TaskbarCoverFormat.invalid;
      final header = <int>[];
      await for (final chunk in file.openRead(0, 12)) {
        header.addAll(chunk);
        if (header.length >= 12) break;
      }
      if (header.length < 2) return _TaskbarCoverFormat.invalid;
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
        return _TaskbarCoverFormat.wicNative;
      }
      // JPEG: FF D8 FF
      if (header.length >= 3 &&
          header[0] == 0xFF &&
          header[1] == 0xD8 &&
          header[2] == 0xFF) {
        return _TaskbarCoverFormat.wicNative;
      }
      // GIF: GIF87a / GIF89a
      if (header.length >= 6 &&
          header[0] == 0x47 &&
          header[1] == 0x49 &&
          header[2] == 0x46 &&
          header[3] == 0x38 &&
          (header[4] == 0x37 || header[4] == 0x39) &&
          header[5] == 0x61) {
        return _TaskbarCoverFormat.wicNative;
      }
      // BMP: BM
      if (header[0] == 0x42 && header[1] == 0x4D) {
        return _TaskbarCoverFormat.wicNative;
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
        return _TaskbarCoverFormat.flutterDecode;
      }
      // AVIF: ....ftypavif / ....ftypavis
      if (header.length >= 12 &&
          header[4] == 0x66 &&
          header[5] == 0x74 &&
          header[6] == 0x79 &&
          header[7] == 0x70 &&
          header[8] == 0x61 &&
          header[9] == 0x76 &&
          header[10] == 0x69 &&
          (header[11] == 0x66 || header[11] == 0x73)) {
        return _TaskbarCoverFormat.flutterDecode;
      }
      return _TaskbarCoverFormat.invalid;
    } on Exception catch (error) {
      AppLogService.warning('taskbar_cover_probe_failed', error: error);
      return _TaskbarCoverFormat.invalid;
    }
  }

  static Future<Uint8List?> _decodeTaskbarCoverRgba(String path) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        await File(path).readAsBytes(),
      );
      final ui.Image source;
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          final width = descriptor.width;
          final height = descriptor.height;
          if (width <= 0 || height <= 0) return null;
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
      try {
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
        final src = ui.Rect.fromLTWH(
          (width - cropWidth) / 2,
          (height - cropHeight) / 2,
          cropWidth,
          cropHeight,
        );
        const dst = ui.Rect.fromLTWH(0, 0, 320, 240);
        canvas.drawColor(const ui.Color(0xff000000), ui.BlendMode.src);
        canvas.drawImageRect(
          source,
          src,
          dst,
          ui.Paint()..filterQuality = ui.FilterQuality.medium,
        );
        final picture = recorder.endRecording();
        try {
          final rendered = await picture.toImage(_taskbarWidth, _taskbarHeight);
          try {
            final data = await rendered.toByteData();
            return data?.buffer.asUint8List();
          } finally {
            rendered.dispose();
          }
        } finally {
          picture.dispose();
        }
      } finally {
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
