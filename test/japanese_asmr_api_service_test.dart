import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/persistence/app_database.dart';
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_category_catalog.dart';
import 'package:doujin_audio/features/asmr/application/asmr_remote_catalog_service.dart';
import 'package:doujin_audio/features/asmr/application/japanese_asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_metadata_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_work_content_mapping.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/infrastructure/sqlite/sqlite_asmr_repository.dart';

void main() {
  test(
    'Japanese search uses its own identity and maps indexed work metadata',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        expect(request.uri.path, '/api/jp-asmr/search');
        expect(request.uri.queryParameters['q'], 'sleep');
        expect(request.uri.queryParameters['offset'], '40');
        expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
        expect(
          request.headers.value('X-Listen-Together-Device-Fingerprint'),
          isNull,
        );
        expect(
          request.headers.value(HttpHeaders.userAgentHeader),
          startsWith('DoujinAudio/'),
        );
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'items': [
              {
                'workId': 42,
                'rj': 'UN42',
                'title': 'Sleep',
                'circle': 'Circle',
                'cvs': ['Voice'],
                'tags': ['sleep'],
                'pageUrl': 'https://japaneseasmr.com/42/',
                'mainCoverUrl': 'https://pic.weeabo0.xyz/UN42_img_main.jpg',
                'publishedAt': '2026-10-20T08:00:00+08:00',
              },
            ],
            'total': 41,
          }),
        );
        await request.response.close();
      });
      final api = JapaneseAsmrApiService(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/'),
      );
      addTearDown(api.close);
      final result = await api.searchWorks(keyword: 'sleep', page: 2);
      final work = result.works.single;
      expect(work.workKey, 'code:UN42');
      expect(work.rjCode, isEmpty);
      expect(work.voiceActors, ['Voice']);
      expect(work.createDate, isNotNull);
      expect(
        work.preferredCoverUrl,
        'https://pic.weeabo0.xyz/UN42_img_main.jpg',
      );
      expect(work.preferredResource.source, AsmrCatalogSource.japaneseAsmr);
      expect(result.hasMore, isFalse);
    },
  );

  test(
    'Japanese tree exposes wrapper children and preserves chapter identities',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'trackTree': [
              {
                'type': 'folder',
                'title': 'japaneseasmr.com',
                'children': [
                  for (var i = 0; i < 2; i++)
                    {
                      'type': 'audio',
                      'title': 'track$i.m4a',
                      'duration': 10,
                      'streamUrl':
                          'https://v.weeab0o.xyz/a.m3u8#eara-chapter=${i * 10000},${(i + 1) * 10000}&file=track$i.m4a',
                    },
                ],
              },
            ],
          }),
        );
        await request.response.close();
      });
      final api = JapaneseAsmrApiService(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/'),
      );
      addTearDown(api.close);
      final work = _work(42, japanese: true);
      final tracks = await api.fetchTrackTree(work);
      expect(tracks.map((node) => node.title), ['track0.m4a', 'track1.m4a']);
      expect(tracks.first.relativePath, 'japaneseasmr.com/track0.m4a');
      expect(tracks.map((node) => node.streamUrl).toSet(), hasLength(2));
      expect(tracks.every((node) => node.workKey == work.workKey), isTrue);
      expect(tracks.every((node) => node.isAudio), isTrue);
    },
  );

  test('a cancelled request aborts while a response body is pending', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final opened = Completer<void>();
    server.listen((request) async {
      request.response.write('{');
      await request.response.flush();
      opened.complete();
    });
    final api = JapaneseAsmrApiService(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}/'),
    );
    addTearDown(api.close);
    final token = AsmrRequestCancellationToken();
    final pending = api.searchWorks(keyword: '', cancellationToken: token);
    final assertion = expectLater(
      pending,
      throwsA(isA<AsmrRequestCancelled>()),
    );
    await opened.future;
    token.cancel();
    await assertion;
  });

  test(
    'merged pagination retains each source buffer and keeps remote IDs isolated',
    () async {
      final one = _OneApi({
        1: [for (var i = 1; i <= 40; i++) _work(i)],
      });
      final jp = _JapaneseApi({
        1: [
          for (var i = 1; i <= 40; i++) _work(i, japanese: true, code: 'UN$i'),
        ],
      });
      final catalog = _catalog(one, jp);
      final cursor = AsmrCatalogCursor();
      final first = await _page(catalog, 1, cursor);
      final second = await _page(catalog, 2, cursor);
      expect(first.works, hasLength(40));
      expect(second.works, hasLength(40));
      expect(first.totalCount, 80);
      expect(second.totalCount, 80);
      expect(first.works.first.id, second.works.first.id);
      expect(first.works.first.workKey, isNot(second.works.first.workKey));
      expect(jp.calls, [1]);
      expect(second.hasMore, isFalse);
    },
  );

  test(
    'same-code works are merged once and resources survive duplicate pages',
    () async {
      final one = _OneApi({
        1: [_work(7)],
      });
      final jp = _JapaneseApi({
        1: [_work(999, japanese: true, code: 'RJ000007')],
      });
      final page = await _page(_catalog(one, jp), 1, AsmrCatalogCursor());
      expect(page.works, hasLength(1));
      expect(page.totalCount, 2);
      expect(page.works.single.resources, hasLength(2));
      expect(
        page.works.single.preferredResource.source,
        AsmrCatalogSource.asmrOne,
      );
    },
  );

  test(
    'a failed source preserves successful results and its retry position',
    () async {
      final one = _OneApi({
        1: [_work(1)],
      });
      final jp = _JapaneseApi({
        1: [_work(2, japanese: true)],
      })..failure = true;
      final catalog = _catalog(one, jp);
      final cursor = AsmrCatalogCursor();
      final first = await _page(catalog, 1, cursor) as AsmrMergedWorkPage;
      expect(first.works, hasLength(1));
      expect(first.partialError?.sources, [AsmrCatalogSource.japaneseAsmr]);
      expect(first.hasMore, isTrue);
      expect(first.sourceTotalCount, 1);
      jp.failure = false;
      final second = await _page(catalog, 2, cursor);
      expect(second.works.single.workCode, 'RJ000002');
      expect((second as AsmrMergedWorkPage).sourceTotalCount, 2);
      expect(jp.calls, [1, 1]);
    },
  );

  test(
    'category publishes source totals without extending deduplicated paging',
    () async {
      final service = _catalog(
        _OneApi({
          1: [for (var i = 1; i <= 40; i++) _work(i)],
        }),
        _JapaneseApi({
          1: [for (var i = 1; i <= 40; i++) _work(i, japanese: true)],
        }),
      );
      const context = (
        authEpoch: 0,
        token: null,
        contentEpoch: 0,
        language: AsmrContentLanguage.zh,
        scope: 'combined-totals',
      );
      final catalog = AsmrCategoryCatalog(
        remoteCatalogService: service,
        onChanged: () {},
        isContextCurrent: (_) => true,
        currentContext: () => context,
        localWorks: (_) => const [],
        favoriteIds: () => const {},
      );
      for (final category in [
        AsmrCategoryType.collected,
        AsmrCategoryType.release,
        AsmrCategoryType.recommendation,
      ]) {
        await catalog.refresh(category, searchQuery: '', context: context);
        final state = catalog.viewState(category);
        expect(state.totalCount, 80, reason: category.name);
        expect(state.hasCombinedTotalCount, isTrue);
        expect(state.works, hasLength(40));
        expect(state.hasMore, isFalse);
        expect(catalog.totalCount(category), 80);
      }
    },
  );

  test(
    'metric rankings do not request unsupported Japanese rankings',
    () async {
      final one = _OneApi({
        1: [_work(1)],
      });
      final jp = _JapaneseApi({});
      final result = await _catalog(one, jp).loadPage(
        AsmrCategoryType.rating,
        searchQuery: '',
        page: 1,
        language: AsmrContentLanguage.zh,
        token: null,
      );
      expect(result.works, hasLength(1));
      expect(jp.calls, isEmpty);
    },
  );

  test(
    'duplicate-only source pages advance without dropping later works',
    () async {
      final one = _OneApi({
        1: [for (var i = 1; i <= 40; i++) _work(i)],
      });
      final jp = _JapaneseApi({
        1: [for (var i = 1; i <= 40; i++) _work(i, japanese: true)],
        2: [for (var i = 1; i <= 40; i++) _work(i, japanese: true)],
        3: [_work(99, japanese: true)],
      });
      final service = _catalog(one, jp);
      final cursor = AsmrCatalogCursor();
      await _page(service, 1, cursor);
      final second = await _page(service, 2, cursor) as AsmrMergedWorkPage;
      expect(second.works.single.workCode, 'RJ000099');
      expect(second.resourceUpdates, hasLength(40));
      expect(second.hasMore, isFalse);
      expect(jp.calls, [1, 2, 3]);
    },
  );

  for (final changesMembership in [false, true]) {
    test('source updates preserve excluded paging only when membership stays '
        'the same (changed: $changesMembership)', () async {
      final service = _catalog(
        _OneApi({
          1: [for (var id = 1; id <= 40; id++) _work(id)],
        }),
        _JapaneseApi({
          1: [
            _work(2, japanese: true),
            for (var id = 41; id < 80; id++) _work(id, japanese: true),
          ],
          2: [_work(4, japanese: true), _work(80, japanese: true)],
        }),
      );
      const category = AsmrCategoryType.collected;
      const context = (
        authEpoch: 0,
        token: null,
        contentEpoch: 0,
        language: AsmrContentLanguage.zh,
        scope: 'resource-update-paging',
      );
      final checked = <int>[];
      final catalog = AsmrCategoryCatalog(
        remoteCatalogService: service,
        onChanged: () {},
        isContextCurrent: (_) => true,
        currentContext: () => context,
        localWorks: (_) => const [],
        favoriteIds: () => const {},
        hasExclusions: () => true,
        isWorkAllowed: (work) {
          checked.add(work.id);
          return work.id.isEven &&
              (!changesMembership ||
                  work.id > 40 ||
                  work.resourceFor(AsmrCatalogSource.japaneseAsmr) == null);
        },
      );
      await catalog.refresh(category, searchQuery: '', context: context);
      final first = catalog.viewState(category);
      final original = first.works.singleWhere((work) => work.id == 4);
      expect(original.resourceFor(AsmrCatalogSource.japaneseAsmr), isNull);
      checked.clear();

      await catalog.loadMore(category, searchQuery: '', context: context);
      final next = catalog.viewState(category);
      final resourceUpdate = next.works.where((work) => work.id == 4);
      expect(next.works.last.id, 80);
      if (changesMembership) {
        expect(next.appendedTo, isNull);
        expect(resourceUpdate, isEmpty);
      } else {
        expect(next.appendedTo, (
          token: first.paginationToken,
          length: first.works.length,
        ));
        expect(next.works.first, same(first.works.first));
        expect(
          resourceUpdate.single.resourceFor(AsmrCatalogSource.japaneseAsmr)?.id,
          4,
        );
        expect(checked.where((id) => id <= 40), [4, 4]);
      }
    });
  }

  test(
    'release pagination refills uneven source buffers before choosing the next page',
    () async {
      AsmrWork dated(int id, int day, {bool japanese = false}) =>
          AsmrWork.fromJson({
            ..._work(
              id,
              japanese: japanese,
              code: japanese ? 'UN$id' : null,
            ).toJson(),
            'releaseDate': DateTime(
              2020,
            ).add(Duration(days: day)).toIso8601String(),
          });
      final oneWorks = [for (var i = 0; i < 80; i++) dated(i + 1, 100 - i)];
      final jpWorks = [
        dated(999, 110, japanese: true),
        for (var i = 0; i < 39; i++) dated(i + 101, 60 - i, japanese: true),
      ];
      final service = _catalog(
        _OneApi({1: oneWorks.take(40).toList(), 2: oneWorks.skip(40).toList()}),
        _JapaneseApi({1: jpWorks}),
      );
      final cursor = AsmrCatalogCursor();
      Future<AsmrWorkPage> page(int number) => service.loadPage(
        AsmrCategoryType.release,
        searchQuery: '',
        page: number,
        language: AsmrContentLanguage.zh,
        token: null,
        cursor: cursor,
      );
      final first = await page(1);
      final second = await page(2);
      final expected = [...oneWorks, ...jpWorks]
        ..sort((a, b) {
          final date = b.releaseDate!.compareTo(a.releaseDate!);
          return date != 0 ? date : a.workKey.compareTo(b.workKey);
        });
      expect(
        [...first.works, ...second.works].map((work) => work.workKey),
        expected.take(80).map((work) => work.workKey),
      );
    },
  );

  test('cancelled aggregation does not consume either source cursor', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final jp =
        _JapaneseApi({
            1: [_work(2, japanese: true)],
          })
          ..beforeResponse = () async {
            if (!entered.isCompleted) entered.complete();
            await release.future;
          };
    final catalog = _catalog(
      _OneApi({
        1: [_work(1)],
      }),
      jp,
    );
    final cursor = AsmrCatalogCursor();
    final token = AsmrRequestCancellationToken();
    final pending = catalog.loadPage(
      AsmrCategoryType.collected,
      searchQuery: '',
      page: 1,
      language: AsmrContentLanguage.zh,
      token: null,
      cursor: cursor,
      cancellationToken: token,
    );
    final assertion = expectLater(
      pending,
      throwsA(isA<AsmrRequestCancelled>()),
    );
    await entered.future;
    token.cancel();
    release.complete();
    await assertion;
    jp.beforeResponse = null;
    final retried = await _page(catalog, 1, cursor);
    expect(retried.works.map((work) => work.workCode), [
      'RJ000001',
      'RJ000002',
    ]);
    expect(jp.calls, [1, 1]);
  });

  test(
    'recommendations retain merged pending pages without invented total counts',
    () async {
      final one = _OneApi({
        1: [for (var i = 1; i <= 40; i++) _work(i)],
      });
      final jp = _JapaneseApi({
        1: [for (var i = 41; i <= 80; i++) _work(i, japanese: true)],
      });
      final ranked = await _catalog(one, jp).loadRecommendations(
        searchQuery: '',
        language: AsmrContentLanguage.zh,
        token: null,
        favoriteWorks: [],
        historyWorks: [],
        refreshSeed: 3,
      );
      expect(ranked.map((work) => work.workKey).toSet(), hasLength(80));
      expect(jp.calls, [1]);
    },
  );

  test(
    'recommendation categories share source pages only within each refresh',
    () async {
      final one = _OneApi({});
      final jp = _JapaneseApi({
        1: [for (var i = 1; i <= 40; i++) _work(i, japanese: true)],
        2: [for (var i = 41; i <= 80; i++) _work(i, japanese: true)],
      });
      final service = _catalog(one, jp);
      for (var seed = 1; seed <= 2; seed++) {
        final ranked = await service.loadRecommendations(
          searchQuery: ' sleep ',
          language: AsmrContentLanguage.zh,
          token: null,
          favoriteWorks: [],
          historyWorks: [],
          refreshSeed: seed,
        );
        expect(ranked.map((work) => work.workKey).toSet(), hasLength(80));
        expect(jp.calls, [
          for (var i = 0; i < seed; i++) ...[1, 2],
        ]);
        expect(
          jp.queries.every((query) => query.$1 == 'sleep' && query.$3 == 40),
          isTrue,
        );
      }
    },
  );

  test(
    'cancelled shared recommendation pages cannot poison the next refresh',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final jp =
          _JapaneseApi({
              1: [_work(1, japanese: true)],
            })
            ..beforeResponse = () async {
              if (!started.isCompleted) started.complete();
              await release.future;
            };
      final service = _catalog(_OneApi({}), jp);
      final token = AsmrRequestCancellationToken();
      final cancelled = expectLater(
        service.loadRecommendations(
          searchQuery: '',
          language: AsmrContentLanguage.zh,
          token: null,
          favoriteWorks: [],
          historyWorks: [],
          refreshSeed: 1,
          cancellationToken: token,
        ),
        throwsA(isA<AsmrRequestCancelled>()),
      );
      await started.future;
      token.cancel();
      await cancelled;
      jp.beforeResponse = null;
      final ranked = await service.loadRecommendations(
        searchQuery: '',
        language: AsmrContentLanguage.zh,
        token: null,
        favoriteWorks: [],
        historyWorks: [],
        refreshSeed: 2,
      );
      release.complete();
      expect(ranked.map((work) => work.workKey), [
        _work(1, japanese: true).workKey,
      ]);
      expect(jp.calls, [1, 1]);
    },
  );

  test(
    'unavailable ONE media switches the entire directory before queue creation',
    () async {
      final one = _OneApi({})..mediaError = const HttpException('Unavailable');
      final jp = _JapaneseApi({});
      final service = _catalog(one, jp);
      final work = _work(
        1,
      ).mergedWith(_work(10, japanese: true, code: 'RJ000001'));
      final tree = await service.loadTrackTree(work, token: 'one-token');
      expect(tree.single.streamUrl, contains('eara-chapter='));
      expect(one.mediaProbes, 1);
      expect(jp.treeCalls, 1);
    },
  );

  test(
    'reachable ONE media retains its directory and does not load Japanese tracks',
    () async {
      final one = _OneApi({});
      final jp = _JapaneseApi({});
      final tree = await _catalog(one, jp).loadTrackTree(_work(1), token: null);
      expect(tree.single.streamUrl, 'https://media.example/one.m4a');
      expect(one.mediaProbes, 1);
      expect(jp.treeCalls, 0);
    },
  );

  test(
    'HLS playback candidates exclude original chapter downloads and keep stable work groups',
    () {
      final work = _work(1);
      final node = AsmrTrackFile.fromJson(const {
        'type': 'audio',
        'title': 'chapter.m4a',
        'mediaStreamUrl':
            'https://v.weeab0o.xyz/a.m3u8#eara-chapter=10000,20000',
        'mediaDownloadUrl': 'https://ts.buzzheavier.com/d/original',
        'work': {'id': 1, 'source_id': 'RJ000001'},
      });
      final track = flattenAsmrPlayableTracks(work, [node]).single;
      expect(track.remoteMetadataKind, 'jp-asmr');
      expect(track.groupKey, 'asmr-work-code:RJ000001');
      expect(track.remoteMetadata!['playbackUrls'], [node.streamUrl]);
      expect(
        track.remoteMetadata!['mediaReference'],
        containsPair('startMs', 10000),
      );
    },
  );

  test('metadata services keep ONE and Japanese sources separate', () async {
    final oneWork = _work(1);
    final jpWork = _work(999, japanese: true, code: 'RJ000001');
    final one = _OneApi({
      1: [oneWork],
    });
    final jp = _JapaneseApi({
      1: [jpWork, _work(2, japanese: true)],
    });
    addTearDown(one.close);
    addTearDown(jp.close);
    final service = AsmrMetadataService(apiService: one);
    final japanese = AsmrMetadataService.japanese(apiService: jp);
    final oneMatch = await service.fetchByRjCode('RJ000001');
    expect(oneMatch.workTitle, oneWork.title);
    expect(jp.calls, isEmpty);
    final japaneseMatch = await japanese.fetchByRjCode('RJ000001');
    expect(japaneseMatch.workTitle, jpWork.title);
    final onlyJapanese = await japanese.fetchByRjCode('RJ000002');
    expect(onlyJapanese.rjCode, 'RJ000002');
  });

  test('download lookup falls back only when ONE has no exact RJ match', () async {
    final oneWork = _work(1);
    final japaneseOnly = _work(8, japanese: true, code: 'RJ01741028');
    final one = _OneApi({1: [oneWork]});
    final japanese = _JapaneseApi({1: [_work(2, japanese: true), japaneseOnly]});
    final catalog = _catalog(one, japanese);
    Future<AsmrWork?> find(String code) => catalog.findWorkByRjCode(
      code,
      language: AsmrContentLanguage.ja,
      token: null,
    );

    expect(await find('invalid'), isNull);
    expect(await find('rj000001'), same(oneWork));
    expect(japanese.queries, isEmpty);
    expect(await find('RJ999999'), isNull);
    expect(await find('rj01741028'), same(japaneseOnly));
    expect(japanese.queries.last.$1, 'RJ01741028');
    one.searchError = const FormatException('ONE unavailable');
    expect(await find('RJ01741028'), same(japaneseOnly));
  });

  test(
    'secondary Japanese catalog cools down after consecutive timeouts and skips retries',
    () async {
      var now = DateTime(2026, 1, 1, 12);
      final one = _OneApi({
        1: [_work(1)],
      });
      final jp = _JapaneseApi({
        1: [_work(2, japanese: true)],
      })..beforeResponse = () => Completer<void>().future;
      addTearDown(one.close);
      addTearDown(jp.close);
      final service = AsmrRemoteCatalogService(
        apiService: one,
        japaneseApiService: jp,
        persistenceRepository: _EmptyRepository(),
        now: () => now,
        secondaryJapaneseTimeout: const Duration(milliseconds: 20),
      );

      final first =
          await _page(service, 1, AsmrCatalogCursor()) as AsmrMergedWorkPage;
      expect(first.works.map((w) => w.id), [1]);
      expect(first.partialError?.sources, [AsmrCatalogSource.japaneseAsmr]);
      expect(jp.calls, [1]);

      final second =
          await _page(service, 1, AsmrCatalogCursor()) as AsmrMergedWorkPage;
      expect(second.partialError?.sources, [AsmrCatalogSource.japaneseAsmr]);
      expect(jp.calls, [1, 1]);

      // Third call within 60 s cooldown must skip Japanese API immediately.
      jp.beforeResponse = null;
      final cooled =
          await _page(service, 1, AsmrCatalogCursor()) as AsmrMergedWorkPage;
      expect(cooled.works.map((w) => w.id), [1]);
      expect(cooled.partialError?.sources, [AsmrCatalogSource.japaneseAsmr]);
      expect(jp.calls, [1, 1]);

      // After 60 s cooldown expires, Japanese API is queried again.
      now = now.add(const Duration(seconds: 61));
      final recovered =
          await _page(service, 1, AsmrCatalogCursor()) as AsmrMergedWorkPage;
      expect(recovered.partialError, isNull);
      expect(recovered.works, hasLength(2));
      expect(jp.calls, [1, 1, 1]);
    },
  );

  test(
    'recommendation interest recall skips secondary Japanese fan-out',
    () async {
      final one = _OneApi({
        1: [_work(1)],
      });
      final jp = _JapaneseApi({
        1: [_work(2, japanese: true)],
      });
      final service = _catalog(one, jp);
      service.tagWeights = () => {'sleep': 1.0, 'whisper': 0.8};
      service.voiceActorWeights = () => {'va_a': 1.0};
      service.circleWeights = () => {'circle_a': 1.0};
      await service.loadRecommendations(
        searchQuery: '',
        language: AsmrContentLanguage.zh,
        token: null,
        favoriteWorks: const [],
        historyWorks: const [],
        refreshSeed: 1,
      );
      expect(jp.queries.every((q) => q.$1.isEmpty), isTrue);
      expect(jp.calls, [1]);
    },
  );

  test(
    'unavailable ASMR.ONE times out fast, cools down across paging/recommendations/tracks, and preserves Japanese ASMR',
    () async {
      var now = DateTime(2026, 1, 1, 12);
      final one = _OneApi({
        1: [_work(1)],
      })..beforeFetch = () => Completer<void>().future;
      final jp = _JapaneseApi({
        1: [for (var i = 1; i <= 40; i++) _work(100 + i, japanese: true)],
        2: [_work(141, japanese: true)],
      });
      addTearDown(one.close);
      addTearDown(jp.close);
      final service = AsmrRemoteCatalogService(
        apiService: one,
        japaneseApiService: jp,
        persistenceRepository: _EmptyRepository(),
        now: () => now,
        secondaryOneTimeout: const Duration(milliseconds: 25),
      );
      service.tagWeights = () => {'sleep': 1.0};

      final cursor = AsmrCatalogCursor();
      final first = await _page(service, 1, cursor) as AsmrMergedWorkPage;
      expect(first.works, hasLength(40));
      expect(first.sourceTotalCount, 41);
      expect(first.partialError?.sources, [AsmrCatalogSource.asmrOne]);
      expect(
        first.partialError?.causes[AsmrCatalogSource.asmrOne],
        isA<TimeoutException>(),
      );
      expect(one.fetchCalls, 1);

      // Paging while ASMR.ONE is cooling down skips ASMR.ONE immediately.
      final second = await _page(service, 2, cursor) as AsmrMergedWorkPage;
      expect(second.works.map((w) => w.workCode), ['RJ000141']);
      expect(second.sourceTotalCount, 41);
      expect(second.partialError?.sources, [AsmrCatalogSource.asmrOne]);
      expect(one.fetchCalls, 1);

      // Recommendations skip dead ASMR.ONE and recall interest tags from Japanese ASMR.
      AsmrPartialCatalogException? recPartialError;
      int? recTotalCount;
      final ranked = await service.loadRecommendations(
        searchQuery: '',
        language: AsmrContentLanguage.zh,
        token: null,
        favoriteWorks: const [],
        historyWorks: const [],
        refreshSeed: 1,
        onPartialError: (error) => recPartialError = error,
        onSourceTotalCount: (count) => recTotalCount = count,
      );
      expect(ranked, isNotEmpty);
      expect(recTotalCount, 41);
      expect(recPartialError?.sources, [AsmrCatalogSource.asmrOne]);
      expect(one.fetchCalls, 1);
      expect(jp.queries.any((q) => q.$1 == 'sleep'), isTrue);

      // Dual-source work track tree prefers Japanese ASMR while ASMR.ONE is cooling down.
      one.treeError = const AsmrApiException(
        'Server error',
        statusCode: 502,
        source: AsmrCatalogSource.asmrOne,
      );
      final dualWork = _work(
        10,
      ).mergedWith(_work(10, japanese: true, code: 'RJ000010'));
      final tree = await service.loadTrackTree(dualWork, token: null);
      expect(tree.single.streamUrl, contains('eara-chapter='));
      expect(one.treeCalls, 0);
      expect(jp.treeCalls, 1);

      // Manual refresh clears ASMR.ONE cooldown and probes ASMR.ONE again.
      one.beforeFetch = null;
      service.clearOneCatalogCooldown();
      final recovered =
          await _page(service, 1, AsmrCatalogCursor()) as AsmrMergedWorkPage;
      expect(recovered.partialError, isNull);
      expect(recovered.works, hasLength(40));
      expect(recovered.works.first.workCode, 'RJ000001');
      expect(one.fetchCalls, 2);
    },
  );
}

AsmrRemoteCatalogService _catalog(_OneApi one, _JapaneseApi jp) {
  addTearDown(one.close);
  addTearDown(jp.close);
  return AsmrRemoteCatalogService(
    apiService: one,
    japaneseApiService: jp,
    persistenceRepository: _EmptyRepository(),
  );
}

Future<AsmrWorkPage> _page(
  AsmrRemoteCatalogService service,
  int page,
  AsmrCatalogCursor cursor,
) => service.loadPage(
  AsmrCategoryType.collected,
  searchQuery: '',
  page: page,
  language: AsmrContentLanguage.zh,
  token: null,
  cursor: cursor,
);

AsmrWork _work(int id, {bool japanese = false, String? code}) {
  final workCode = code ?? 'RJ${id.toString().padLeft(6, '0')}';
  return AsmrWork.fromJson({
    'id': id,
    'title': 'Work $id',
    'sourceId': workCode,
    'createDate': japanese ? '2025-01-01' : '2026-01-01',
    'resources': [
      AsmrWorkResource(
        source: japanese
            ? AsmrCatalogSource.japaneseAsmr
            : AsmrCatalogSource.asmrOne,
        id: id,
        code: workCode,
        pageUrl: '',
      ).toJson(),
    ],
  });
}

class _OneApi extends AsmrApiService {
  _OneApi(this.pages);
  final Map<int, List<AsmrWork>> pages;
  Object? mediaError;
  Object? searchError;
  Object? treeError;
  Future<void> Function()? beforeFetch;
  int mediaProbes = 0;
  int fetchCalls = 0;
  int treeCalls = 0;
  @override
  Future<void> verifyMediaStream(
    String url, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    mediaProbes++;
    if (mediaError != null) throw mediaError!;
  }

  @override
  Future<List<AsmrTrackFile>> fetchTrackTree(
    int workId, {
    String? token,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    treeCalls++;
    if (treeError case final error?) throw error;
    return [
      AsmrTrackFile.fromJson(const {
        'type': 'audio',
        'title': 'one.m4a',
        'mediaStreamUrl': 'https://media.example/one.m4a',
      }),
    ];
  }
  @override
  Future<AsmrWorkPage> searchWorks({
    required String keyword,
    required String order,
    required String sort,
    int page = 1,
    int pageSize = 40,
    String? token,
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
    Duration? attemptTimeout,
  }) async {
    if (searchError case final error?) throw error;
    return fetchWorks(
      page: page,
      pageSize: pageSize,
      token: token,
      language: language,
      cancellationToken: cancellationToken,
    );
  }
  @override
  Future<AsmrWorkPage> fetchWorks({
    String order = 'release',
    String sort = 'desc',
    int page = 1,
    int pageSize = 40,
    String? token,
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
    Duration? attemptTimeout,
  }) async {
    fetchCalls++;
    await beforeFetch?.call();
    return AsmrWorkPage(
      works: pages[page] ?? const [],
      currentPage: page,
      pageSize: pageSize,
      totalCount: pages.values.fold(0, (sum, works) => sum + works.length),
    );
  }
}

class _JapaneseApi extends JapaneseAsmrApiService {
  _JapaneseApi(this.pages);
  final Map<int, List<AsmrWork>> pages;
  final List<int> calls = [];
  final List<(String, int, int)> queries = [];
  bool failure = false;
  Future<void> Function()? beforeResponse;
  int treeCalls = 0;
  @override
  Future<List<AsmrTrackFile>> fetchTrackTree(
    AsmrWork work, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    treeCalls++;
    return [
      AsmrTrackFile.fromJson(const {
        'type': 'audio',
        'title': 'japanese.m4a',
        'mediaStreamUrl': 'https://v.weeab0o.xyz/a.m3u8#eara-chapter=0,1000',
      }),
    ];
  }

  @override
  Future<AsmrWorkPage> searchWorks({
    required String keyword,
    int page = 1,
    int pageSize = 40,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    calls.add(page);
    queries.add((keyword, page, pageSize));
    await beforeResponse?.call();
    if (failure) throw const FormatException('Unavailable');
    return AsmrWorkPage(
      works: pages[page] ?? const [],
      currentPage: page,
      pageSize: pageSize,
      totalCount: pages.values.fold(0, (sum, works) => sum + works.length),
    );
  }
}

class _EmptyRepository extends SqliteAsmrRepository {
  _EmptyRepository() : super(database: AppDatabase.instance);
  @override
  Future<List<MusicTrack>> loadTracksForRecommendations() async => [];
}
