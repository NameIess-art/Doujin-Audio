import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:doujin_audio/core/platform/windows_desktop_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/windows_desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = WindowsDesktopService(channel: channel);

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'reports each registration result including a conflicting shortcut',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getHotkeyStatus');
        return {
          'toggle': true,
          'previous': false,
          'next': true,
          'showWindow': true,
        };
      });
      expect(await service.getHotkeyStatus(), {
        'toggle': true,
        'previous': false,
        'next': true,
        'showWindow': true,
      });
    },
  );

  test(
    'does not present missing native results as successful registration',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      await expectLater(service.getHotkeyStatus(), throwsFormatException);
    },
  );

  test(
    'reverts floating mode when the runner rejects the transition',
    () async {
      final desktop = WindowsDesktopService(channel: channel);
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'setFloatingPlayer');
        expect(call.arguments, {
          'enabled': true,
          'width': 320,
          'collapsedHeight': 56,
          'expandedHeight': 184,
          'maxHeight': 320,
          'expandedRadius': 22,
        });
        expect(desktop.floatingPlayer.value, isTrue);
        throw PlatformException(code: 'desktop_error');
      });
      await expectLater(
        desktop.setFloatingPlayer(true),
        throwsA(isA<PlatformException>()),
      );
      expect(desktop.floatingPlayer.value, isFalse);
    },
  );

  test(
    'syncs caption visibility, system menu command, and native maximize button state',
    () async {
      final calls = <MethodCall>[];
      final desktop = WindowsDesktopService(channel: channel);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      await desktop.attach((_) async {});
      await desktop.setCaptionVisible(true);
      await desktop.runWindowCommand(WindowsWindowCommand.systemMenu);
      expect(
        calls.any(
          (c) =>
              c.method == 'setCaptionVisible' &&
              (c.arguments as Map)['visible'] == true,
        ),
        isTrue,
      );
      expect(
        calls.any(
          (c) =>
              c.method == 'windowCommand' &&
              (c.arguments as Map)['command'] == 'systemMenu',
        ),
        isTrue,
      );

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('captionButtonState', 'hovered'),
        ),
        (_) {},
      );
      expect(desktop.maximizeButtonState.value, 'hovered');
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('captionButtonState', 'pressed'),
        ),
        (_) {},
      );
      expect(desktop.maximizeButtonState.value, 'pressed');
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('floatingPlayer', true)),
        (_) {},
      );
      expect(desktop.maximizeButtonState.value, 'normal');
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('windowResizing', true)),
        (_) {},
      );
      expect(desktop.windowResizing.value, isTrue);
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('windowResizing', false)),
        (_) {},
      );
      expect(desktop.windowResizing.value, isFalse);
    },
  );

  test('distinguishes failed enumeration from a successful empty list', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'enumeration_failed');
    });
    expect(await service.tryListAudioOutputs(), isNull);
    await expectLater(service.listAudioOutputs(), throwsStateError);
    messenger.setMockMethodCallHandler(channel, (_) async => {
      'ok': true,
      'value': <Object>[],
    });
    expect(await service.tryListAudioOutputs(), isEmpty);
  });

  testWidgets('output enumeration times out after three seconds', (tester) async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      await Future<void>.delayed(const Duration(seconds: 4));
      return {'ok': true, 'value': <Object>[]};
    });
    final result = service.tryListAudioOutputs();
    await tester.pump(const Duration(seconds: 3));
    expect(await result, isNull);
    await tester.pump(const Duration(seconds: 1));
  });

  test('decodes active Windows audio output devices with wasapi prefix', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listAudioOutputs');
      return {
        'ok': true,
        'value': [
          {
            'id': '{headset-guid}',
            'name': 'USB Headphones',
            'isHeadphone': true,
            'isDefault': true,
          },
          {
            'id': 'wasapi/{speaker-guid}',
            'name': 'Desk Speakers',
            'isHeadphone': false,
            'isDefault': false,
          },
        ],
      };
    });
    expect(await service.listAudioOutputs(), const [
      WindowsAudioOutputDevice(
        id: 'wasapi/{headset-guid}',
        name: 'USB Headphones',
        isHeadphone: true,
        isDefault: true,
      ),
      WindowsAudioOutputDevice(
        id: 'wasapi/{speaker-guid}',
        name: 'Desk Speakers',
        isHeadphone: false,
        isDefault: false,
      ),
    ]);
  });
}
