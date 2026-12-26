import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../errors/native_result.dart';
import '../logging/app_log_service.dart';
import 'app_platform.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';

typedef SubtitleOverlayEntry = ({String text, String? source});

class SubtitleOverlayPlatformService {
  SubtitleOverlayPlatformService({
    MethodChannel? channel,
    @visibleForTesting bool? isAndroidOverride,
  }) : _client = PlatformMethodClient(
         channel ?? const MethodChannel(SubtitleOverlayChannel.name),
       ),
       _isAndroidOverride = isAndroidOverride;

  final PlatformMethodClient _client;
  final bool? _isAndroidOverride;

  bool get _isAndroid => _isAndroidOverride ?? AppPlatform.isAndroid;

  Future<bool> canDrawOverlays() {
    return _invokeBool(SubtitleOverlayMethod.canDrawOverlays);
  }

  Future<bool> openOverlaySettings() async {
    if (!_isAndroid) return false;
    return _invokeBool(SubtitleOverlayMethod.openOverlaySettings);
  }

  Future<bool> startOverlay() {
    return _invokeBool(SubtitleOverlayMethod.startOverlay);
  }

  Future<void> stopOverlay() {
    return _invokeBestEffort(SubtitleOverlayMethod.stopOverlay);
  }

  Future<bool> updateSubtitle(List<SubtitleOverlayEntry> entries) {
    return _invokeCommandOk(
      SubtitleOverlayMethod.updateSubtitle,
      <String, Object?>{
        'entries': [
          for (final entry in entries)
            <String, Object?>{'text': entry.text, 'source': ?entry.source},
        ],
      },
    );
  }

  Future<bool> updateStyle(Map<String, Object?> style) {
    final arguments = Map<String, Object?>.of(style);
    const ranges = <String, (double, double)>{
      'fontSize': (10, 100),
      'backgroundOpacity': (0, 1),
      'borderDepth': (0, 8),
    };
    for (final entry in ranges.entries) {
      if (!style.containsKey(entry.key)) continue;
      final value = style[entry.key];
      final (minimum, maximum) = entry.value;
      if (value is! num ||
          !value.isFinite ||
          value < minimum ||
          value > maximum) {
        throw ArgumentError.value(
          value,
          entry.key,
          'Invalid subtitle style value',
        );
      }
      arguments[entry.key] = value.toDouble();
    }
    return _invokeCommandOk(SubtitleOverlayMethod.updateStyle, arguments);
  }

  Future<bool> _invokeBool(String method) async {
    final result = await _client.invoke<bool>(
      method,
      decode: (value) => value as bool,
    );
    _logFailure(method, result);
    return result.valueOrNull ?? false;
  }

  Future<void> _invokeBestEffort(String method, [Object? arguments]) async {
    await _invokeCommandOk(method, arguments);
  }

  Future<bool> _invokeCommandOk(String method, [Object? arguments]) async {
    final result = await _client.invoke<Object?>(
      method,
      arguments: arguments,
      decode: (value) => value,
    );
    _logFailure(method, result);
    return result.isOk;
  }

  void _logFailure<T>(String method, NativeResult<T> result) {
    if (result case NativeFailure<T>(
      :final code,
      :final message,
      :final details,
    )) {
      AppLogService.warning(
        'subtitle_overlay_method_failed method=$method code=$code',
        error: <String, Object?>{'message': message, 'details': details},
      );
    }
  }
}
