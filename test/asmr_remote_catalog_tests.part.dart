part of 'asmr_one_settings_test.dart';

void registerAsmrRemoteCatalogTests({
  required Future<void> Function([Map<String, Object> values]) resetPrefs,
  required AsmrPreferencesStore Function() preferencesStore,
}) {
  late AsmrPreferencesStore preferences;
  setUp(() => preferences = preferencesStore());

  test('OR branches retain separate page positions across a retry', () async {
    final api = _ElementBranchApi();
    final japanese = _ElementBranchJapaneseApi();
    addTearDown(api.close);
    addTearDown(japanese.close);
    final service = AsmrRemoteCatalogService(
      apiService: api,
      japaneseApiService: japanese,
      persistenceRepository: _FakeTestPersistenceRepository(const []),
    );
    final cursor = AsmrCatalogCursor();
    Future<AsmrWorkPage> load(int page) => service.loadPage(
      AsmrCategoryType.release,
      searchQuery: 'Rain（Ocean）（Forest）',
      page: page,
      language: AsmrContentLanguage.zh,
      token: null,
      cursor: cursor,
    );

    final first = await load(1) as AsmrMergedWorkPage;
    expect(first.works, hasLength(40));
    expect(first.works.map((work) => work.workKey).toSet(), hasLength(40));
    expect(first.partialError?.sources, [AsmrCatalogSource.asmrOne]);
    expect(first.hasMore, isTrue);

    final second = await load(2) as AsmrMergedWorkPage;
    expect(second.works.map((work) => work.id), unorderedEquals([41, 42]));
    expect(second.partialError, isNull);
    expect(second.hasMore, isFalse);
    expect(api.searchKeywords, [
      'Rain Ocean:1',
      'Rain Forest:1',
      'Rain Ocean:2',
      'Rain Forest:1',
    ]);
    expect(japanese.requests, [
      'Rain Ocean:1',
      'Rain Forest:1',
      'Rain Ocean:2',
    ]);
  });

  test(
    'online recommendations recall all three interests and keep search constrained',
    () async {
      await resetPrefs();
      final tags = AsmrTagPreferences();
      tags.learned[tags.resolve('Sleep')] = 60;
      tags.setInterested(tags.resolve('Blocked'), true);
      tags.excluded.add('local:blocked');
      final voices = AsmrTagPreferences();
      voices.learned[voices.resolve('Mika')] = 30;
      final circles = AsmrTagPreferences();
      circles.learned[circles.resolve('Dream')] = 20;
      await preferences.saveTagPreferences(tags);
      await preferences.saveVoiceActorPreferences(voices);
      await preferences.saveCirclePreferences(circles);
      final api = _InterestRecallApi();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
        apiService: api,
      );
      await controller.ensureCategoryLoaded(AsmrCategoryType.recommendation);
      expect(api.searchKeywords.toSet(), {'sleep', 'mika', 'dream'});
      expect(
        controller
            .worksFor(AsmrCategoryType.recommendation)
            .map((work) => work.id)
            .toSet(),
        containsAll([101, 102, 103]),
      );
      expect(
        controller
            .worksFor(AsmrCategoryType.recommendation)
            .any((work) => work.id == 999),
        isFalse,
      );
      api.searchKeywords.clear();
      controller.beginSearchSession();
      await controller.ensureCategoryLoaded(
        AsmrCategoryType.recommendation,
        searchQuery: 'literal',
        searchSession: true,
      );
      expect(api.searchKeywords, hasLength(4));
      expect(api.searchKeywords, everyElement('literal'));
    },
  );

  test(
    'online interest recall is bounded and rotates secondary interests',
    () async {
      await resetPrefs();
      final api = _InterestRecallApi();
      final service = createTestAsmrServices(
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
      ).remoteCatalogService;
      service.tagWeights = () => {'tag0': 1, 'tag1': 0.5, 'tag2': 0.25};
      service.voiceActorWeights = () => {
        'voice0': 1,
        'voice1': 0.5,
        'voice2': 0.25,
      };
      service.circleWeights = () => {
        'circle0': 1,
        'circle1': 0.5,
        'circle2': 0.25,
      };
      for (final seed in [1, 2]) {
        api.searchKeywords.clear();
        api.searchWorkRequests.clear();
        await service.loadRecommendations(
          searchQuery: '',
          language: AsmrContentLanguage.zh,
          token: null,
          favoriteWorks: [],
          historyWorks: [],
          refreshSeed: seed,
        );
        expect(api.searchKeywords.toSet(), {
          for (final kind in ['tag', 'voice', 'circle']) ...[
            '${kind}0',
            '$kind$seed',
          ],
        });
        expect(api.searchWorkRequests, hasLength(6));
        expect(api.searchWorkRequests, everyElement('release:desc:1'));
      }
    },
  );

  test(
    'online interest recall keeps successful sources when one interest search fails',
    () async {
      await resetPrefs();
      final api = _InterestRecallApi(failKeyword: 'mika');
      final service = createTestAsmrServices(
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
      ).remoteCatalogService;
      service.tagWeights = () => {'sleep': 1};
      service.voiceActorWeights = () => {'mika': 1};
      final works = await service.loadRecommendations(
        searchQuery: '',
        language: AsmrContentLanguage.zh,
        token: null,
        favoriteWorks: [],
        historyWorks: [],
        refreshSeed: 1,
      );
      expect(works.first.id, 101);
      expect(api.searchKeywords, containsAll(['sleep', 'mika']));
      expect(api.fetchWorkRequests, isNotEmpty);
    },
  );

  test(
    'remote search keeps canonical query identity and joins terms only for API keywords',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
      );
      controller.beginSearchSession();
      await controller.ensureCategoryLoaded(
        AsmrCategoryType.sales,
        searchQuery: 'Sleep Induction, Voice Actor',
        searchSession: true,
      );
      expect(api.searchKeywords, ['Sleep Induction Voice Actor']);
      expect(
        controller
            .categoryViewState(
              AsmrCategoryType.sales,
              searchQuery: 'Sleep Induction, Voice Actor',
              searchSession: true,
            )
            .activeQuery,
        'Sleep Induction, Voice Actor',
      );
      controller.setSearchQuery(
        'Sleep Induction Voice Actor',
        AsmrCategoryType.sales,
      );
      expect(
        controller
            .categoryViewState(
              AsmrCategoryType.sales,
              searchQuery: 'Sleep Induction Voice Actor',
              searchSession: true,
            )
            .hasAttemptedLoad,
        isFalse,
      );
    },
  );

  test(
    'cancelled recommendations stop all candidate sources before page two',
    () async {
      await resetPrefs();
      final started = Completer<void>();
      final release = Completer<void>();
      var requests = 0;
      final api = _FakeAsmrApiService(
        largeRecommendationPool: true,
        pagedSearchWorks: true,
        beforeFetchSearchResponse: (_) async {
          if (++requests == 4) started.complete();
          await release.future;
        },
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
      );
      addTearDown(controller.dispose);
      controller.beginSearchSession();
      final pending = controller.ensureCategoryLoaded(
        AsmrCategoryType.recommendation,
        searchQuery: 'old',
        searchSession: true,
      );
      await started.future;
      controller.setSearchQuery('new', AsmrCategoryType.recommendation);
      await pending.timeout(const Duration(seconds: 1));
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(api.searchWorkRequests, hasLength(4));
      expect(api.searchWorkRequests, everyElement(endsWith(':1')));
      final state = controller.categoryViewState(
        AsmrCategoryType.recommendation,
        searchQuery: 'new',
        searchSession: true,
      );
      expect(state.works, isEmpty);
      expect(state.lastError, isNull);
      expect(state.isLoading, isFalse);
    },
  );

  test(
    'cancelled catalog retry delay does not dispatch another request',
    () async {
      final api = _FakeAsmrApiService(transientFetchFailuresRemaining: 1);
      final service = createTestAsmrServices(
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
      ).remoteCatalogService;
      final token = AsmrRequestCancellationToken();
      final cancelled = expectLater(
        service.loadPage(
          AsmrCategoryType.release,
          searchQuery: '',
          page: 1,
          language: AsmrContentLanguage.en,
          token: null,
          cancellationToken: token,
        ),
        throwsA(isA<AsmrRequestCancelled>()),
      );
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      await cancelled.timeout(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(api.fetchWorkRequests, ['release:desc:1']);
      api.close();
    },
  );

  test(
    'ASMR controller ranks recommendations from ordinary work lists',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(<MusicTrack>[
          _track(groupTitle: 'Dream Circle', tags: <String>['sleep']),
        ]),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.refreshCategory(AsmrCategoryType.recommendation);
      expect(api.fetchWorkOrders, contains('create_date:desc'));
      expect(api.fetchWorkOrders, contains('dl_count:desc'));
      expect(api.fetchWorkOrders, contains('rate_average_2dp:desc'));
      expect(api.fetchWorkOrders, contains('release:desc'));
      expect(
        controller.categoryViewState(AsmrCategoryType.recommendation).hasMore,
        isFalse,
      );
      expect(
        controller.worksFor(AsmrCategoryType.recommendation).first.title,
        'Sleep Match',
      );
    },
  );

  test('ASMR recommendation tolerates one failed candidate source', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(
      failingFetchOrders: const <String>{'release'},
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(AsmrCategoryType.recommendation);

    expect(
      controller
          .categoryViewState(AsmrCategoryType.recommendation)
          .operationError,
      isNull,
    );
    expect(
      controller
          .worksFor(AsmrCategoryType.recommendation)
          .map((work) => work.id),
      containsAll(<int>[9, 10, 11]),
    );
    expect(
      controller
          .worksFor(AsmrCategoryType.recommendation)
          .map((work) => work.id),
      isNot(contains(12)),
    );
  });

  test('ASMR review count category uses review count ordering', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(AsmrCategoryType.reviews);

    expect(api.fetchWorkOrders, contains('review_count:desc'));
    expect(
      controller.worksFor(AsmrCategoryType.reviews).map((work) => work.id),
      <int>[13],
    );
  });

  test('ASMR empty category stays loaded until invalidated', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(recommendationWorks: const <AsmrWork>[]);
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    expect(
      controller.categoryViewState(AsmrCategoryType.release).hasAttemptedLoad,
      isFalse,
    );
    expect(controller.hasLoadedCategory(AsmrCategoryType.release), isFalse);

    await controller.refreshCategory(AsmrCategoryType.release);

    expect(
      controller.categoryViewState(AsmrCategoryType.release).hasAttemptedLoad,
      isTrue,
    );
    expect(controller.hasLoadedCategory(AsmrCategoryType.release), isTrue);
    expect(controller.worksFor(AsmrCategoryType.release), isEmpty);

    controller.setPageLanguage(AppLanguage.zh);
    expect(controller.hasLoadedCategory(AsmrCategoryType.release), isFalse);
  });

  test('ASMR category retries transient handshake failures', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(transientFetchFailuresRemaining: 1);
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(AsmrCategoryType.release);

    expect(
      controller.categoryViewState(AsmrCategoryType.release).operationError,
      isNull,
    );
    expect(
      api.fetchWorkRequests.where((request) => request == 'release:desc:1'),
      hasLength(2),
    );
    expect(
      controller.worksFor(AsmrCategoryType.release).map((work) => work.id),
      <int>[12],
    );
  });

  test(
    'ASMR category refresh does not wait for slow account restore',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final auth = _BlockingAsmrAuthService();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: auth,
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );

      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await Future<void>.delayed(Duration.zero);

      expect(controller.initialized, isTrue);
      expect(auth.restoreCount, 1);
      expect(controller.isAsmrAccountLoggedIn, isFalse);
      expect(controller.authViewState.isRestoring, isTrue);

      await controller.refreshCategory(AsmrCategoryType.release);

      expect(api.fetchWorkRequests, <String>['release:desc:1']);
      expect(
        controller.worksFor(AsmrCategoryType.release).map((work) => work.id),
        <int>[12],
      );

      auth.complete(
        const AsmrAuthSession(token: 'token', userName: 'restored'),
      );
      await controller.restoreAsmrAccountSession();

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.authViewState.isRestoring, isFalse);
    },
  );

  test('ASMR refresh commits business state while interacting', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    final coordinator = UiInteractionCoordinator.instance;
    coordinator.resetForTest();
    final source = Object();
    final notifications = <bool>[];
    controller.addListener(
      () => notifications.add(
        controller.categoryViewState(AsmrCategoryType.release).isLoading,
      ),
    );

    coordinator.beginInteraction(source);
    await controller.refreshCategory(AsmrCategoryType.release);

    expect(notifications, isNotEmpty);
    expect(
      controller.worksFor(AsmrCategoryType.release).map((work) => work.id),
      <int>[12],
    );
    expect(
      controller.categoryViewState(AsmrCategoryType.release).isLoading,
      isFalse,
    );

    coordinator.finishInteractionsForTest();

    expect(notifications, isNotEmpty);
    expect(
      controller.worksFor(AsmrCategoryType.release).map((work) => work.id),
      <int>[12],
    );
    expect(
      controller.categoryViewState(AsmrCategoryType.release).isLoading,
      isFalse,
    );
    coordinator.resetForTest();
  });

  test('ASMR recommendation search uses ordinary search candidates', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(
      AsmrCategoryType.recommendation,
      searchQuery: 'sleep',
    );

    expect(api.searchKeywords, everyElement('sleep'));
    expect(
      controller
          .categoryViewState(
            AsmrCategoryType.recommendation,
            searchQuery: 'sleep',
          )
          .activeQuery,
      'sleep',
    );
    expect(
      controller
          .worksFor(AsmrCategoryType.recommendation)
          .map((work) => work.id),
      contains(21),
    );
  });

  test('ASMR recommendation refresh changes full result order', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(largeRecommendationPool: true);
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(AsmrCategoryType.recommendation);
    final firstIds = controller
        .worksFor(AsmrCategoryType.recommendation)
        .map((work) => work.id)
        .toList(growable: false);
    expect(firstIds, hasLength(320));

    await controller.refreshCategory(AsmrCategoryType.recommendation);
    final secondIds = controller
        .worksFor(AsmrCategoryType.recommendation)
        .map((work) => work.id)
        .toList(growable: false);

    expect(secondIds, hasLength(firstIds.length));
    expect(firstIds.toSet(), secondIds.toSet());
    expect(firstIds, isNot(secondIds));
  });

  test('ASMR recommendation loads extra candidate pages', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(largeRecommendationPool: true);
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(AsmrCategoryType.recommendation);

    expect(api.fetchWorkRequests, contains('create_date:desc:2'));
    expect(api.fetchWorkRequests, contains('dl_count:desc:2'));
    expect(api.fetchWorkRequests, contains('rate_average_2dp:desc:2'));
    expect(api.fetchWorkRequests, contains('release:desc:2'));
  });

  test('ASMR recommendation rotates one page within eight requests', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(
      largeRecommendationPool: true,
      recommendationPageCount: 4,
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    Set<int>? previousIds;
    for (final secondPage in [2, 3, 4, 2]) {
      final requestCount = api.fetchWorkRequests.length;
      await controller.refreshCategory(AsmrCategoryType.recommendation);
      final requests = api.fetchWorkRequests.skip(requestCount).toList();
      expect(requests, hasLength(8));
      for (final order in [
        'create_date:desc',
        'dl_count:desc',
        'rate_average_2dp:desc',
        'release:desc',
      ]) {
        expect(requests, contains('$order:1'));
        expect(requests, contains('$order:$secondPage'));
      }
      expect(
        controller.worksFor(AsmrCategoryType.recommendation),
        hasLength(320),
      );
      final ids = controller
          .worksFor(AsmrCategoryType.recommendation)
          .map((work) => work.id)
          .toSet();
      if (previousIds != null) {
        expect(ids.difference(previousIds), isNotEmpty);
      }
      previousIds = ids;
    }
  });

  test('ASMR recommendation search keeps the first two pages', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(
      largeRecommendationPool: true,
      recommendationPageCount: 4,
      pagedSearchWorks: true,
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.refreshCategory(
      AsmrCategoryType.recommendation,
      searchQuery: 'sleep',
    );
    await controller.refreshCategory(
      AsmrCategoryType.recommendation,
      searchQuery: 'sleep',
    );

    expect(api.searchWorkRequests, hasLength(16));
    expect(
      api.searchWorkRequests.every(
        (request) => request.endsWith(':1') || request.endsWith(':2'),
      ),
      isTrue,
    );
  });

  test(
    'ASMR recommendation keeps the first page if the rotating page fails',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService(
        largeRecommendationPool: true,
        recommendationPageCount: 4,
        beforeFetchWorkResponse: (request) async {
          if (request == 'create_date:desc:3') {
            throw const HttpException('Rotating page failed');
          }
        },
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.refreshCategory(AsmrCategoryType.recommendation);
      await controller.refreshCategory(AsmrCategoryType.recommendation);

      expect(api.fetchWorkRequests, contains('create_date:desc:3'));
      expect(
        controller
            .worksFor(AsmrCategoryType.recommendation)
            .map((work) => work.id),
        contains(1),
      );
      expect(
        controller.worksFor(AsmrCategoryType.recommendation),
        hasLength(280),
      );
    },
  );

  test('ASMR recommendation starts candidate sources concurrently', () async {
    await resetPrefs();
    final firstPageRequests = <String>{
      'create_date:desc:1',
      'dl_count:desc:1',
      'rate_average_2dp:desc:1',
      'release:desc:1',
    };
    final blockers = <String, Completer<void>>{};
    final allFirstPagesStarted = Completer<void>();
    final api = _FakeAsmrApiService(
      largeRecommendationPool: true,
      beforeFetchWorkResponse: (request) async {
        if (!firstPageRequests.contains(request)) {
          return;
        }
        final blocker = Completer<void>();
        blockers[request] = blocker;
        if (blockers.length == firstPageRequests.length &&
            !allFirstPagesStarted.isCompleted) {
          allFirstPagesStarted.complete();
        }
        await blocker.future;
      },
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    final refresh = controller.refreshCategory(AsmrCategoryType.recommendation);

    try {
      await allFirstPagesStarted.future.timeout(const Duration(seconds: 1));

      expect(api.fetchWorkRequests, containsAll(firstPageRequests));
      expect(api.fetchWorkRequests, isNot(contains('create_date:desc:2')));
      expect(api.fetchWorkRequests, isNot(contains('dl_count:desc:2')));
      expect(api.fetchWorkRequests, isNot(contains('rate_average_2dp:desc:2')));
      expect(api.fetchWorkRequests, isNot(contains('release:desc:2')));
    } finally {
      for (final blocker in blockers.values) {
        if (!blocker.isCompleted) {
          blocker.complete();
        }
      }
    }

    await refresh;
    expect(
      controller.categoryViewState(AsmrCategoryType.release).operationError,
      isNull,
    );
    expect(api.fetchWorkRequests, contains('create_date:desc:2'));
    expect(api.fetchWorkRequests, contains('dl_count:desc:2'));
    expect(api.fetchWorkRequests, contains('rate_average_2dp:desc:2'));
    expect(api.fetchWorkRequests, contains('release:desc:2'));
  });

  test(
    'ASMR recommendation stops candidate paging after refresh window',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService(
        largeRecommendationPool: true,
        recommendationPageCount: 20,
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.refreshCategory(AsmrCategoryType.recommendation);

      expect(api.fetchWorkRequests, contains('create_date:desc:2'));
      expect(api.fetchWorkRequests, isNot(contains('create_date:desc:3')));
      expect(api.fetchWorkRequests, isNot(contains('dl_count:desc:3')));
      expect(api.fetchWorkRequests, isNot(contains('rate_average_2dp:desc:3')));
      expect(api.fetchWorkRequests, isNot(contains('release:desc:3')));
    },
  );

  test(
    'ASMR recommendation hides favorite history and local-owned works',
    () async {
      await resetPrefs();
      final favorite = _work(
        id: 31,
        title: 'Favorite Sleep',
        tags: <String>['sleep'],
      );
      final history = _work(
        id: 32,
        title: 'History Sleep',
        tags: <String>['sleep'],
      );
      await preferences.saveAccountSyncState(
        favoriteWorks: <AsmrWork>[favorite],
        historyWorks: <AsmrWork>[history],
        operations: const <AsmrSyncOperation>[],
      );
      final api = _FakeAsmrApiService(
        recommendationWorks: <AsmrWork>[
          favorite,
          history,
          _work(id: 33, title: 'Local Sleep', tags: <String>['sleep']),
          _work(id: 34, title: 'Visible Sleep', tags: <String>['sleep']),
        ],
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        persistenceRepository: _FakeTestPersistenceRepository(<MusicTrack>[
          _track(
            groupTitle: 'Local Circle',
            groupSubtitle: 'RJ000033',
            tags: <String>['sleep'],
          ),
        ]),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.refreshCategory(AsmrCategoryType.recommendation);

      expect(
        controller
            .worksFor(AsmrCategoryType.recommendation)
            .map((work) => work.id),
        <int>[34],
      );
    },
  );

  test(
    'ASMR category view state caches local filtered works until revision changes',
    () async {
      final favorite = _work(
        id: 41,
        title: 'Sleep Favorite',
        tags: <String>['sleep'],
      );
      await resetPrefs();
      await preferences.saveAccountSyncState(
        favoriteWorks: <AsmrWork>[favorite],
        historyWorks: const <AsmrWork>[],
        operations: const <AsmrSyncOperation>[],
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.ensureCategoryLoaded(
        AsmrCategoryType.favorites,
        searchQuery: 'sleep',
      );
      final first = controller.categoryViewState(
        AsmrCategoryType.favorites,
        searchQuery: 'sleep',
      );
      final second = controller.categoryViewState(
        AsmrCategoryType.favorites,
        searchQuery: 'sleep',
      );

      expect(first, second);
      expect(identical(first.works, second.works), isTrue);
      expect(first.works.map((work) => work.id), <int>[41]);

      await controller.toggleFavorite(
        _work(id: 42, title: 'Sleep New', tags: <String>['sleep']),
      );
      await controller.ensureCategoryLoaded(
        AsmrCategoryType.favorites,
        searchQuery: 'sleep',
      );
      final third = controller.categoryViewState(
        AsmrCategoryType.favorites,
        searchQuery: 'sleep',
      );

      expect(third.revision, greaterThan(first.revision));
      expect(identical(first.works, third.works), isFalse);
      expect(third.works.map((work) => work.id), <int>[42, 41]);
    },
  );

  test(
    'ASMR category provider keeps favorite and history searches isolated',
    () async {
      final favoriteMatch = _work(id: 51, title: 'Sleep Favorite');
      final favoriteMiss = _work(id: 52, title: 'Morning Favorite');
      final historyMatch = _work(id: 53, title: 'Sleep History');
      final historyMiss = _work(id: 54, title: 'Morning History');
      await resetPrefs();
      await preferences.saveAccountSyncState(
        favoriteWorks: <AsmrWork>[favoriteMatch, favoriteMiss],
        historyWorks: <AsmrWork>[historyMatch, historyMiss],
        operations: const <AsmrSyncOperation>[],
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      addTearDown(controller.dispose);
      final container = ProviderContainer(
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      );
      addTearDown(container.dispose);

      Future<List<int>> workIds(
        AsmrCategoryType category,
        String searchQuery,
      ) async {
        await controller.ensureCategoryLoaded(
          category,
          searchQuery: searchQuery,
        );
        final request = (
          category: category,
          searchQuery: searchQuery,
          searchSession: false,
        );
        final subscription = container.listen(
          asmrCategoryStateProvider(request),
          (_, _) {},
        );
        UiInteractionCoordinator.instance.flushPendingCommitsForTest();
        final state = await container.read(
          asmrCategoryStateProvider(request).future,
        );
        subscription.close();
        return state!.works.map((work) => work.id).toList(growable: false);
      }

      expect(await workIds(AsmrCategoryType.favorites, 'sleep'), <int>[51]);
      expect(await workIds(AsmrCategoryType.history, 'sleep'), <int>[53]);
      expect(await workIds(AsmrCategoryType.favorites, ''), <int>[51, 52]);
      expect(await workIds(AsmrCategoryType.history, ''), <int>[53, 54]);
    },
  );
}

class _ElementBranchApi extends _FakeAsmrApiService {
  bool _failed = false;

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
    searchKeywords.add('$keyword:$page');
    final ocean = keyword == 'Rain Ocean';
    if (!ocean && !_failed) {
      _failed = true;
      throw AsmrApiException(
        'Failed branch',
        statusCode: 400,
        uri: Uri.parse('https://example.test/api/search'),
      );
    }
    final ids = ocean
        ? (page == 1 ? List.generate(40, (i) => i + 1) : [41])
        : [40, 42];
    return AsmrWorkPage(
      works: [for (final id in ids) _work(id: id, title: 'Work $id')],
      currentPage: page,
      pageSize: pageSize,
      totalCount: ocean ? 41 : 2,
    );
  }
}

class _ElementBranchJapaneseApi extends JapaneseAsmrApiService {
  final requests = <String>[];

  @override
  Future<AsmrWorkPage> searchWorks({
    required String keyword,
    int page = 1,
    int pageSize = 40,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    requests.add('$keyword:$page');
    final ocean = keyword == 'Rain Ocean';
    final ids = ocean
        ? (page == 1 ? List.generate(40, (i) => i + 1) : [41])
        : <int>[];
    return AsmrWorkPage(
      works: [for (final id in ids) _work(id: id, title: 'Work $id')],
      currentPage: page,
      pageSize: pageSize,
      totalCount: ocean ? 41 : 0,
    );
  }
}

class _InterestRecallApi extends _FakeAsmrApiService {
  _InterestRecallApi({this.failKeyword});
  final String? failKeyword;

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
    searchKeywords.add(keyword);
    searchWorkRequests.add('$order:$sort:$page');
    if (keyword == failKeyword) {
      throw const HttpException('Interest search failed');
    }
    return AsmrWorkPage(
      works: [
        AsmrWork.fromJson({
          ..._work(
            id: switch (keyword) {
              'sleep' => 101,
              'mika' => 102,
              'dream' => 103,
              _ => 104,
            },
            title: 'Interest match',
            tags: keyword == 'sleep' ? ['Sleep'] : [],
            circleName: keyword == 'dream' ? 'Dream' : 'Unrelated',
          ).toJson(),
          'voiceActors': keyword == 'mika' ? ['Mika'] : <String>[],
        }),
        _work(id: 999, title: 'Blocked work', tags: ['Blocked']),
      ],
      currentPage: page,
      pageSize: pageSize,
      totalCount: 2,
    );
  }
}
