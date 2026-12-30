import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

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

  final rin = {
    ...person,
    'name': 'みたかりん',
    'infobox': [
      {
        'key': '别名',
        'value': [
          {'v': 'RIN MITAKA = 向日葵そよ = のはらゆうか = 高梨はなみ'},
          {'k': '罗马字', 'v': 'Mitaka Rin'},
        ],
      },
      {'key': '出生地', 'value': '大分县'},
    ],
  };
  test('matches complete Bangumi aliases only for voice actors', () {
    for (final alias in ['高梨はなみ', ' 向日葵そよ ', 'rin mitaka', 'Mitaka Rin']) {
      expect(VoiceAvatarService.match(alias, [rin]), Uri.parse(url));
    }
    for (final invalid in ['高梨', '大分县', '罗马字', '']) {
      expect(VoiceAvatarService.match(invalid, [rin]), isNull);
    }
    expect(
      VoiceAvatarService.match('高梨はなみ', [
        {
          ...rin,
          'career': ['artist'],
        },
      ]),
      isNull,
    );
  });

  test('prefers primary names and rejects shared aliases', () {
    const other = {
      ...person,
      'infobox': [
        {'key': '別名', 'value': '別人＝高梨はなみ'},
      ],
    };
    expect(
      () => VoiceAvatarService.match('高梨はなみ', [rin, other]),
      throwsFormatException,
    );
    expect(
      VoiceAvatarService.match('みもりあいの', [
        {
          ...rin,
          'infobox': [
            {'key': '别名', 'value': 'みもりあいの'},
          ],
          'images': null,
        },
        person,
      ]),
      Uri.parse(url),
    );
  });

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

  test('only unique VTuber channels with a trusted portrait match', () {
    const card =
        '<div class="td_module_16 td_module_wrap">'
        '<img class=entry-thumb data-img-url="https://yt3.ggpht.com/ytc/test=s800-c-k">'
        '<h2><a href="https://www.vtuberranking.com/channel/UCSFaf99eT5T4wNN1O2Z3NZg">'
        ' れいきら! </a></h2></div>';
    Uri? lookup(String cards) => VoiceAvatarService.matchVtuber(
      'れいきら',
      '<html><input name="word">$cards</html>',
    );
    expect(lookup(card).toString(), 'https://yt3.ggpht.com/ytc/test=s100-c-k');
    expect(lookup(card.replaceFirst('れいきら!', 'れいきら！')), isNotNull);
    expect(lookup(card.replaceFirst('れいきら!', 'れいきら切り抜き')), isNull);
    expect(lookup(card.replaceFirst('yt3.ggpht.com', 'example.org')), isNull);
    expect(lookup(card + card.replaceFirst('UCSF', 'UCXX')), isNull);
    expect(lookup(''), isNull);
    expect(
      () => VoiceAvatarService.matchVtuber('れいきら', '<html>'),
      throwsFormatException,
    );
  });

  test('Bangumi aliases precede cached VTuber fallback', () async {
    final calls = <String>[];
    final service = VoiceAvatarService(
      directory: () async => root,
      fetch: (name) async {
        calls.add('bgm $name');
        return name == 'alias' ? png : null;
      },
      fetchVtuber: (name) async {
        calls.add('vt $name');
        return png;
      },
    );
    expect(await service.load('name', ['alias']), png);
    expect(calls, ['bgm name', 'bgm alias']);
    expect(await service.load('name'), png);
    expect(await service.load('name'), png);
    expect(calls, ['bgm name', 'bgm alias', 'vt name']);
  });

  test(
    'cache-only probes never fetch and can read a fallback portrait',
    () async {
      var calls = 0;
      final service = VoiceAvatarService(
        directory: () async => root,
        fetch: (_) async {
          calls++;
          return null;
        },
        fetchVtuber: (_) async {
          calls++;
          return png;
        },
      );
      expect(await service.lookup('a', ['alias'], cacheOnly: true), isNull);
      expect(calls, 0);
      expect(await service.load('a'), png);
      expect(await service.lookup('a', [], cacheOnly: true), png);
      expect(calls, 2);
    },
  );

  if (const bool.fromEnvironment('LIVE_VOICE_AVATAR')) {
    test(
      'れいきら downloads a decodable VTuber portrait after a Bangumi miss',
      () async {
        final service = VoiceAvatarService(directory: () async => root);
        final bytes = await service.load('れいきら');
        expect(bytes, isNotNull);
        final codec = await ui.instantiateImageCodec(bytes!);
        addTearDown(codec.dispose);
        final frame = await codec.getNextFrame();
        addTearDown(frame.image.dispose);
        expect(frame.image.width, 100);
        expect(frame.image.height, 100);
        expect(
          root
              .listSync(recursive: true)
              .whereType<File>()
              .map((f) => f.lengthSync()),
          unorderedEquals([1, bytes.length]),
        );
        expect(await service.load('れいきら'), bytes);
      },
    );
    test('public person lookup downloads a verified portrait', () async {
      final service = VoiceAvatarService(directory: () async => root);
      final bytes = await service.load('みもりあいの');
      expect(bytes, isNotNull);
      expect(bytes!.length, greaterThan(100));
      final alias = await service.load('高梨はなみ');
      expect(alias, isNotNull);
      expect(alias, await service.load('みたかりん'));
    });
  }

  test(
    'rechecks old zero-byte misses without expiring valid portraits',
    () async {
      final service = VoiceAvatarService(
        directory: () async => root,
        fetch: (_) async => null,
      );
      await service.load('高梨はなみ');
      final file = root.listSync(recursive: true).whereType<File>().single;
      await file.writeAsBytes([]);
      final upgraded = VoiceAvatarService(
        directory: () async => root,
        fetch: (_) async => png,
      );
      expect(await upgraded.load('高梨はなみ'), png);
      expect(await service.load('高梨はなみ'), png);
    },
  );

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
