import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const kBothPlatforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.windows,
});

const kAndroidPlatform = TargetPlatformVariant({TargetPlatform.android});
const kWindowsPlatform = TargetPlatformVariant({TargetPlatform.windows});

void setTestViewport(WidgetTester tester, Size size, {double dpr = 1.0}) {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = size * dpr;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void mockMethodChannel(
  MethodChannel channel,
  Future<Object?>? Function(MethodCall call) handler,
) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, handler);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

Future<Directory> createTempTestDir([String prefix = 'audio_player_test_']) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

Future<HttpServer> startTestHttpServer(
  FutureOr<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) => unawaited(Future.sync(() => handler(request))));
  addTearDown(() => server.close(force: true));
  return server;
}
