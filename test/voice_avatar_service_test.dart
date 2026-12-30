import 'dart:convert';
import 'dart:io';

import 'package:doujin_audio/features/asmr/application/voice_avatar_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const url = 'https://lain.bgm.tv/r/100/pic/crt/l/37/6e/58066_prsn_1WIAB.jpg';
  const person = {
    'name': 'みもりあいの',
    'career': ['seiyu'],
    'images': {'small': url},
  };
  test(
    'only unique exact voice actor matches with a portrait are accepted',
    () {
      expect(VoiceAvatarService.match(' みもりあいの ', [person]), Uri.parse(url));
      expect(VoiceAvatarService.match('みもり', [person]), isNull);
      expect(
        VoiceAvatarService.match('みもりあいの', [
          {
            ...person,
            'career': ['artist'],
          },
        ]),
        isNull,
      );
      expect(
        VoiceAvatarService.match('みもりあいの', [
          {
            ...person,
            'images': {'small': 'https://example.org/pic/crt/image.jpg'},
          },
        ]),
        isNull,
      );
      expect(
        () => VoiceAvatarService.match('みもりあいの', [person, person]),
        throwsFormatException,
      );
    },
  );

  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('voice_avatar_test');
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  if (const bool.fromEnvironment('LIVE_VOICE_AVATAR')) {
    test('public person lookup downloads a verified portrait', () async {
      final service = VoiceAvatarService(directory: () async => root);
      final bytes = await service.load('みもりあいの');
      expect(bytes, isNotNull);
      expect(bytes!.length, greaterThan(100));
    });
  }

  test('deduplicates lookups and expires misses before portraits', () async {
    final calls = <String>[];
    final service = VoiceAvatarService(
      directory: () async => root,
      fetch: (name) async {
        calls.add(name);
        return name == 'alias' ? png : null;
      },
    );
    Future<void> check() async {
      expect(await service.load('name', ['name', 'alias']), png);
    }

    await Future.wait([check(), check()]);
    await check();
    expect(calls, ['name', 'alias']);
    for (final days in [2, 31]) {
      for (final file in root.listSync(recursive: true).whereType<File>()) {
        await file.setLastModified(
          DateTime.now().subtract(Duration(days: days)),
        );
      }
      await check();
    }
    expect(calls, ['name', 'alias', 'name', 'name', 'alias']);
  });

  test(
    'temporary errors allow retry and network concurrency stays bounded',
    () async {
      var active = 0;
      var peak = 0;
      var failed = false;
      final service = VoiceAvatarService(
        directory: () async => root,
        fetch: (name) async {
          if (!failed) {
            failed = true;
            throw const SocketException('offline');
          }
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          active--;
          return png;
        },
      );
      expect(await service.load('0'), isNull);
      final results = await Future.wait(
        List.generate(10, (i) => service.load(i.toString())),
      );
      expect(results, everyElement(equals(png)));
      expect(peak, lessThanOrEqualTo(3));
    },
  );
}
