import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:doujin_audio/core/media/voice_avatar_service.dart';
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

  test(
    'profile matching ranks exact names above decorated names and rejects ties',
    () {
      const icon =
          'https://imagegw02.twitcasting.tv/image3s/pbs.twimg.com/profile_images/1/a.jpg';
      String row(String id, String title) =>
          '<a href="/$id"><img src="$icon"></a></div>'
          '<div class="usertext"><a href="/$id"><span class="username">$title</span></a>';
      Uri? lookup(String rows) =>
          VoiceAvatarService.matchTwitcast('れいきら', '/search/text/$rows');
      final real = row('voice', 'れいきら!<wbr>🐱🎀');
      expect(lookup(real + row('other', 'れいきら👶ゲーム')), Uri.parse(icon));
      expect(lookup(real + row('other', 'れいきら🎀')), isNull);
      expect(
        lookup(real.replaceAll('imagegw02.twitcasting.tv', 'example.org')),
        isNull,
      );
      expect(lookup(row('other', 'れいきら切り抜き')), isNull);
    },
  );

  test('iikoe matches only a profile image owned by that actor', () {
    const url =
        'https://iikoe.s3.ap-northeast-1.amazonaws.com/public/profile_image/6980.jpeg';
    const page =
        '<input name="keyword"><a href="/actor_page/6980" class="iikoe_actor_link">'
        '<img class="iikoe_search_actor_image rounded-circle border" src="$url">'
        '<h1 class="search_actor_name">未想可みいろ</h1>';
    expect(VoiceAvatarService.matchIikoe('未想可みいろ', page), Uri.parse(url));
    expect(
      VoiceAvatarService.matchIikoe(
        '未想可みいろ',
        page.replaceFirst('6980.jpeg', '123.jpeg'),
      ),
      isNull,
    );
  });

  test(
    'one directory failure does not hide a working secondary source',
    () async {
      final service = VoiceAvatarService(
        directory: () async => root,
        fetch: (_) async => throw const SocketException('offline'),
        fetchVtuber: (_) async => png,
      );
      expect(await service.load('Voice'), png);
    },
  );

  test('rejects a generated monogram on a flat background', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(const ui.Color(0xff0088cc), ui.BlendMode.src);
    canvas.drawRect(
      const ui.Rect.fromLTWH(44, 30, 12, 40),
      ui.Paint()..color = const ui.Color(0xffffffff),
    );
    final picture = recorder.endRecording();
    addTearDown(picture.dispose);
    final image = await picture.toImage(100, 100);
    addTearDown(image.dispose);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    expect(
      await VoiceAvatarService.hasPortrait(bytes!.buffer.asUint8List()),
      isFalse,
    );
  });

  test('verified portraits prefer UUID and ignore generic caches', () async {
    const profile = VerifiedVoiceProfile.hazuki;
    final calls = <String>[];
    final service = VoiceAvatarService(
      directory: () async => root,
      fetch: (_) async => null,
      fetchVerified: (id) async {
        calls.add(id);
        return png;
      },
    );
    expect(
      await service.lookup(profile.name, [], asmrOneId: 'unrelated'),
      isNull,
    );
    expect(await service.lookup(profile.name, [], cacheOnly: true), isNull);
    expect(calls, isEmpty);
    expect(await service.lookup('安里', [], asmrOneId: profile.id), png);
    expect(await service.lookup(profile.name, [], cacheOnly: true), png);
    expect(await service.lookup('安里', [], cacheOnly: true), isNull);
    expect(calls, [profile.id]);
  });

  test('安里 retries a transient failure and reuses the UUID cache', () async {
    var attempts = 0;
    final service = VoiceAvatarService(
      directory: () async => root,
      fetchVerified: (id) async {
        expect(id, VerifiedVoiceProfile.anri.id);
        if (++attempts == 1) throw const HttpException('HTTP 503');
        return png;
      },
    );
    expect(await service.load('安里'), png);
    expect(await service.lookup('安里', [], cacheOnly: true), png);
    expect(attempts, 2);
  });

  test(
    'verified retries stop when scrolling starts and do not cache misses',
    () async {
      var allowed = true;
      var attempts = 0;
      final service = VoiceAvatarService(
        directory: () async => root,
        fetchVerified: (_) async {
          attempts++;
          allowed = false;
          return null;
        },
      );
      expect(await service.lookup('安里', [], canFetch: () => allowed), isNull);
      expect(attempts, 1);
      expect(await service.load('安里'), isNull);
      expect(attempts, 3);
      expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );

  test('verified pages require the correct member and image host', () {
    const html =
        '<img alt="被談聲聆 安里 配音 網配 聲演 演員" srcset="https://img.portaly.cc/a/rs:fill:16/a 16w, https://img.portaly.cc/b/rs:fill:96/b 96w, https://img.portaly.cc/c/rs:fill:128/c 128w">';
    expect(VerifiedVoiceProfile.hazuki.portrait(html), isNull);
    expect(
      VerifiedVoiceProfile.anri.portrait(html).toString(),
      'https://img.portaly.cc/b/rs:fill:96/b',
    );
    expect(
      VerifiedVoiceProfile.anri.portrait(html, alternate: true).toString(),
      'https://img.portaly.cc/c/rs:fill:128/c',
    );
    expect(
      VerifiedVoiceProfile.uzulim.portrait(
        '<meta property="og:image" content="https://yt3.googleusercontent.com.invalid/img">',
      ),
      isNull,
    );
  });

  if (const bool.fromEnvironment('LIVE_VOICE_AVATAR')) {
    test('verified ASMR.ONE portraits resolve by ID and name', () async {
      final service = VoiceAvatarService(directory: () async => root);
      final images = await Future.wait(
        VerifiedVoiceProfile.values.map((profile) async {
          final bytes = await service.lookup(
            'alias',
            [],
            asmrOneId: profile.id,
          );
          expect(bytes, isNotNull, reason: profile.name);
          expect(
            await service.lookup(profile.name, [], cacheOnly: true),
            bytes,
          );
          expect(await VoiceAvatarService.hasPortrait(bytes!), isTrue);
          return base64Encode(bytes);
        }),
      );
      expect(images.toSet(), hasLength(3));
    });

    test(
      'all six directory portraits decode and survive a cache-only lookup',
      () async {
        final service = VoiceAvatarService(directory: () async => root);
        final results = await Future.wait(
          ['れいきら', '月待にゃも', 'まこと。', '桜音のん', '伊倉える', '未想可みいろ'].map((name) async {
            final bytes = await service.load(name);
            if (bytes == null) return name;
            expect(
              await VoiceAvatarService.hasPortrait(bytes),
              isTrue,
              reason: name,
            );
            expect(await service.lookup(name, [], cacheOnly: true), bytes);
            printOnFailure('$name ${bytes.length} bytes');
            return null;
          }),
        );
        expect(results.nonNulls, isEmpty);
      },
      timeout: const Timeout(Duration(minutes: 2)),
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

  test(
    'cached portraits outrank expired misses and duplicate requests share results',
    () async {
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
      expect(calls, ['name', 'alias', 'name', 'alias']);
    },
  );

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
