import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_platform.dart';
import 'platform_channels.dart';
import 'platform_method_client.dart';

class AppLifecyclePlatformService {
  AppLifecyclePlatformService({
    MethodChannel? channel,
    @visibleForTesting bool? isAndroidOverride,
  }) : _client = PlatformMethodClient(
         channel ?? const MethodChannel(AppLifecycleChannel.name),
       ),
       _isAndroidOverride = isAndroidOverride;

  final PlatformMethodClient _client;
  final bool? _isAndroidOverride;

  bool get _isAndroid => _isAndroidOverride ?? AppPlatform.isAndroid;

  void setPlaybackDetailListener(VoidCallback? listener) {
    if (!_isAndroid) return;
    _client.channel.setMethodCallHandler(listener == null ? null : (call) async {
      if (call.method != AppLifecycleMethod.playbackDetailAvailable) {
        throw MissingPluginException();
      }
      listener();
    });
  }

  Future<String?> takePlaybackDetail() async {
    if (!_isAndroid) return null;
    final result = await _client.invoke<String?>(
      AppLifecycleMethod.takePlaybackDetail,
      decode: (value) => value as String?,
    );
    return result.valueOrNull;
  }

  Future<bool> syncWidgetCover(
    String sessionId,
    String path,
    Map<String, int>? colors,
  ) async {
    if (!_isAndroid) return false;
    final result = await _client.invoke<void>(
      AppLifecycleMethod.syncWidgetCover,
      arguments: {'sessionId': sessionId, 'path': path, 'colors': colors},
      decode: (_) {},
    );
    return result.isOk;
  }

  bool get _isWindows =>
      _isAndroidOverride == null &&
      defaultTargetPlatform == TargetPlatform.windows;

  Future<bool> terminateForPendingRestore() async {
    if (!_isAndroid && !_isWindows) {
      await SystemNavigator.pop();
      return true;
    }
    final result = await _client.invoke<void>(
      AppLifecycleMethod.terminateForPendingRestore,
      decode: (_) {},
    );
    return result.isOk;
  }

  Future<bool> syncAppTheme({
    required String preset,
    required String themeMode,
    bool pureBlack = false,
    Map<String, int>? widgetColors,
    int? lightWindowBorderColor,
    int? darkWindowBorderColor,
  }) async {
    if (!_isAndroid && !_isWindows) return true;
    final result = await _client.invoke<void>(
      AppLifecycleMethod.syncAppTheme,
      arguments: <String, Object>{
        'preset': preset,
        'themeMode': themeMode,
        'pureBlack': pureBlack,
        if (_isAndroid && widgetColors != null) 'widgetColors': widgetColors,
        'lightWindowBorderColor': ?lightWindowBorderColor,
        'darkWindowBorderColor': ?darkWindowBorderColor,
      },
      decode: (_) {},
    );
    return result.isOk;
  }

  Future<int?> getSystemAccentColor() async {
    if (!_isAndroid && !_isWindows) return null;
    final result = await _client.invoke<int?>(
      AppLifecycleMethod.getSystemAccentColor,
      decode: (raw) => raw is int ? raw : null,
    );
    return result.isOk ? result.valueOrNull : null;
  }

  Future<void> setImmersiveMode(bool enabled) async {
    if (!_isAndroid) return;
    final result = await _client.invoke<void>(
      AppLifecycleMethod.setImmersiveMode,
      arguments: {'enabled': enabled},
      decode: (_) {},
    );
    if (!result.isOk) {
      throw StateError('Could not set immersive mode: ${result.errorOrNull}');
    }
  }

  Future<bool> syncTrayMenu({
    required String open,
    required String toggle,
    required String play,
    required String pause,
    required String previous,
    required String next,
    required String exit,
  }) async {
    if (!_isWindows) return true;
    final result = await _client.invoke<void>(
      AppLifecycleMethod.syncTrayMenu,
      arguments: <String, String>{
        'open': open,
        'toggle': toggle,
        'play': play,
        'pause': pause,
        'previous': previous,
        'next': next,
        'exit': exit,
      },
      decode: (_) {},
    );
    return result.isOk;
  }
}
