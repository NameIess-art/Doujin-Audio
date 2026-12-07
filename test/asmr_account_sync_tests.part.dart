part of 'asmr_one_settings_test.dart';

void registerAsmrAccountSyncTests({
  required Future<void> Function([Map<String, Object> values]) resetPrefs,
  required AsmrPreferencesStore Function() preferencesStore,
}) {
  late AsmrPreferencesStore preferences;
  setUp(() => preferences = preferencesStore());

  Future<void> stageFavoriteForAlice(AsmrApiService api, AsmrWork work) async {
    final service = AsmrAccountSyncService(
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      apiService: api,
      preferencesStore: preferences,
    );
    await service.initialize();
    await service.login('alice', 'password');
    await service.toggleFavorite(work);
  }

  test(
    'legacy Japanese ASMR favorites and history stay local across sync and logout',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final service = AsmrAccountSyncService(
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        apiService: api,
        preferencesStore: preferences,
      );
      await service.initialize();
      const pageUrl = 'https://japaneseasmr.com/work/1';
      final jp = AsmrWork.fromJson(const {
        'id': 1,
        'title': 'Local Japanese ASMR',
        'sourceId': 'RJ000001',
        'sourceType': 'jp-asmr',
        'sourceUrl': pageUrl,
        'resources': [
          {
            'source': 'asmrOne',
            'id': 1,
            'code': 'RJ000001',
            'pageUrl': pageUrl,
          },
        ],
      });
      await service.toggleFavorite(jp);
      await service.recordHistory(jp);
      expect(service.snapshot.pendingOperations, isEmpty);
      await service.login('alice', 'password');
      final result = await service.synchronize(
        language: AsmrContentLanguage.zh,
        cancellationToken: AsmrRequestCancellationToken(),
      );
      expect(result.succeeded, isTrue);
      expect(result.snapshot.favoriteIds, contains(jp.workKey));
      expect(result.snapshot.historyWorks.single.workKey, jp.workKey);
      expect(api.reviewPuts, isEmpty);
      await service.logout();
      final reloaded = await service.initialize();
      expect(reloaded.favoriteIds, contains(jp.workKey));
      expect(
        reloaded.historyWorks.single.resources.single.source,
        AsmrCatalogSource.japaneseAsmr,
      );
      expect(reloaded.pendingOperations, isEmpty);
    },
  );

  test('ASMR auth service stores restores and clears token', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final tokenStore = _MemoryAsmrTokenStore();
    final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);

    final session = await auth.login('alice', 'password');

    expect(session.token, 'token-alice');
    expect(tokenStore.token, 'token-alice');
    expect((await auth.restoreSession())?.userName, 'alice');

    await auth.logout();

    expect(tokenStore.token, isNull);
    expect(await auth.restoreSession(), isNull);
  });

  for (final fail in [false, true]) {
    for (final switchAccount in [false, true]) {
      test(
        'old authentication recovery cannot mutate storage after '
        '${switchAccount ? "account switch" : "logout"} (failure: $fail)',
        () async {
          await resetPrefs();
          final api = _FakeAsmrApiService();
          addTearDown(api.close);
          final tokenStore = _MemoryAsmrTokenStore();
          final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
          final service = AsmrAccountSyncService(
            authService: auth,
            apiService: api,
            preferencesStore: preferences,
          );
          await service.login('alice', 'password');
          final started = Completer<void>();
          final release = Completer<void>();
          api.beforeLogin = (name) async {
            if (name != 'alice') return;
            started.complete();
            await release.future;
            if (fail) throw const AsmrApiException('expired', statusCode: 401);
          };
          api.fetchReviewAuthFailuresRemaining = 1;
          api.checkSessionAuthFailuresRemaining = 1;
          final cancellation = AsmrRequestCancellationToken();
          final sync = service.synchronize(
            language: AsmrContentLanguage.zh,
            cancellationToken: cancellation,
          );
          final cancelled = expectLater(
            sync,
            throwsA(isA<AsmrRequestCancelled>()),
          );
          await started.future;
          cancellation.cancel();
          // Logout and a new login finish while recovery's HTTP request is pending.
          await service.logout();
          if (switchAccount) await service.login('bob', 'new-password');
          release.complete();
          await cancelled;
          expect(tokenStore.token, switchAccount ? 'token-bob' : null);
          expect(tokenStore.credentials?['name'], switchAccount ? 'bob' : null);
          expect(
            service.snapshot.session?.userName,
            switchAccount ? 'bob' : null,
          );
        },
      );
    }
  }

  test(
    'old session validation cannot clear a newly logged in account',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      await auth.login('alice', 'password');
      final started = Completer<void>();
      final release = Completer<void>();
      api.beforeCheckSession = (_) async {
        started.complete();
        await release.future;
        throw const AsmrApiException('expired', statusCode: 401);
      };
      final restore = auth.restoreSession();
      await started.future;
      await auth.login('bob', 'new-password');
      release.complete();
      expect(await restore, isNull);
      expect(tokenStore.token, 'token-bob');
      expect(tokenStore.credentials?['name'], 'bob');
    },
  );

  for (final failWrite in [false, true]) {
    test(
      'account switch drains an already-started recovery write (failure: $failWrite)',
      () async {
        await resetPrefs();
        final api = _FakeAsmrApiService();
        addTearDown(api.close);
        final store = _MemoryAsmrTokenStore();
        final auth = AsmrAuthService(apiService: api, tokenStore: store);
        await auth.login('alice', 'password');
        api.checkSessionAuthFailuresRemaining = 1;
        api.loginTokenOverride = 'recovered-alice';
        final started = Completer<void>();
        final release = Completer<void>();
        store.beforeWriteToken = (token) async {
          if (token != 'recovered-alice') return;
          started.complete();
          await release.future;
          if (failWrite) throw const FileSystemException('write failed');
        };
        final recovery = auth.restoreSession();
        await started.future;
        var switched = false;
        final switchAccount = () async {
          await auth.logout();
          api.loginTokenOverride = null;
          await auth.login('bob', 'new-password');
          switched = true;
        }();
        await Future<void>.delayed(Duration.zero);
        expect(switched, isFalse);
        release.complete();
        expect(await recovery, isNull);
        await switchAccount;
        expect(store.token, 'token-bob');
        expect(store.credentials?['name'], 'bob');
      },
    );
  }

  test(
    'ASMR auth restore uses saved account name when session check omits it',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService(emptyCheckSessionUserName: true);
      final tokenStore = _MemoryAsmrTokenStore();
      await tokenStore.writeToken('cached-token');
      await tokenStore.writeCredentials('alice', 'password');
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);

      final session = await auth.restoreSession();

      expect(session?.token, 'cached-token');
      expect(session?.userName, 'alice');
      expect(tokenStore.token, 'cached-token');
    },
  );

  test(
    'ASMR auth provider emits completed state when first watched after restore',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService(emptyCheckSessionUserName: true);
      final tokenStore = _MemoryAsmrTokenStore();
      await tokenStore.writeToken('cached-token');
      await tokenStore.writeCredentials('alice', 'password');
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.zh);
      await controller.restoreAsmrAccountSession();
      expect(controller.authViewState.isRestoring, isFalse);
      expect(controller.authViewState.isLoggedIn, isTrue);
      expect(controller.authViewState.userName, 'alice');

      final container = ProviderContainer(
        overrides: [
          asmrLibraryControllerProvider.overrideWithValue(controller),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(asmrAuthStateProvider, (_, _) {});
      addTearDown(subscription.close);

      final state = await container
          .read(asmrAuthStateProvider.future)
          .timeout(const Duration(milliseconds: 200));

      expect(state, isNotNull);
      expect(state!.isRestoring, isFalse);
      expect(state.isLoggedIn, isTrue);
      expect(state.userName, 'alice');
    },
  );

  test(
    'ASMR persisted state reload waits for updated secure account state',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService(emptyCheckSessionUserName: true);
      final tokenStore = _MemoryAsmrTokenStore();
      await tokenStore.writeToken('current-token');
      await tokenStore.writeCredentials('current-user', 'current-password');
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      addTearDown(controller.dispose);
      await controller.initialize(defaultLanguage: AsmrContentLanguage.zh);
      await controller.restoreAsmrAccountSession();
      expect(controller.authViewState.userName, 'current-user');

      await tokenStore.writeToken('updated-token');
      await tokenStore.writeCredentials('updated-user', 'updated-password');

      await controller.reloadPersistedState();

      expect(controller.authViewState.isRestoring, isFalse);
      expect(controller.authViewState.isLoggedIn, isTrue);
      expect(controller.authViewState.userName, 'updated-user');
    },
  );

  test(
    'ASMR account sync maps favorites to marked review progress and retries',
    () async {
      await resetPrefs();
      final local = _work(id: 71, title: 'Local Favorite');
      final remote = _work(id: 72, title: 'Remote Favorite');
      final api = _FakeAsmrApiService(
        remoteReviewRecords: <AsmrReviewRecord>[
          AsmrReviewRecord(
            work: remote,
            progress: 'marked',
            updatedAt: DateTime(2026, 5),
          ),
        ],
        failPutReviewCount: 1,
      );
      await stageFavoriteForAlice(api, local);
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.loginAsmrAccount('alice', 'password');

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
      expect(controller.syncViewState.pendingCount, 1);
      expect(
        controller.worksFor(AsmrCategoryType.favorites).map((work) => work.id),
        <int>[71],
      );
      expect(api.calls.where((call) => call.startsWith('fetch:')), isEmpty);

      await controller.syncAsmrAccount(force: true);

      expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      expect(controller.syncViewState.pendingCount, 0);
      expect(api.reviewPuts, <String>['71:marked']);
      expect(
        controller.worksFor(AsmrCategoryType.favorites).map((work) => work.id),
        containsAll(<int>[71, 72]),
      );
    },
  );

  test(
    'ASMR account sync removes remote marked progress when unfavorited',
    () async {
      await resetPrefs();
      final work = _work(id: 82, title: 'Marked Favorite');
      await preferences.saveFavoriteWorks(<AsmrWork>[work]);
      final api = _FakeAsmrApiService(
        remoteReviewRecords: <AsmrReviewRecord>[
          AsmrReviewRecord(
            work: work,
            progress: 'marked',
            updatedAt: DateTime(2026, 5),
          ),
        ],
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.loginAsmrAccount('alice', 'password');
      await controller.toggleFavorite(work.copyWith(isFavorite: true));
      await controller.syncAsmrAccount();

      expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      expect(controller.syncViewState.pendingCount, 0);
      expect(api.deletedReviewWorkIds, <int>[82]);
      expect(controller.worksFor(AsmrCategoryType.favorites), isEmpty);
    },
  );

  for (final workIsCollected in [false, true]) {
    test('ASMR sync handles a rejected upload for a '
        '${workIsCollected ? 'collected' : 'missing'} work', () async {
      await resetPrefs();
      final local = _work(id: 71, title: 'Local favorite');
      final remote = _work(id: 72, title: 'Remote favorite');
      const uploadError = AsmrApiException(
        'ASMR API server error (500).',
        statusCode: HttpStatus.internalServerError,
      );
      final api = _AsmrWorkLookupApi(
        workIsCollected: workIsCollected,
        remoteReviewRecords: [
          AsmrReviewRecord(work: remote, progress: 'marked', updatedAt: null),
        ],
      )..onPutReviewWithToken = (_, _, _) async => throw uploadError;
      await stageFavoriteForAlice(api, local);
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        persistenceRepository: _FakeTestPersistenceRepository([]),
      );
      addTearDown(controller.dispose);
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');

      expect(api.workLookups, [71]);
      final favorites = await preferences.loadFavoriteWorks();
      final pending = await preferences.loadSyncOperations();
      if (workIsCollected) {
        expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
        expect(controller.syncViewState.lastError, same(uploadError));
        expect(pending.single.workId, 71);
        expect(pending.single.retryCount, 1);
        expect(favorites.map((work) => work.id), [71]);
      } else {
        expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
        expect(controller.syncViewState.lastSyncAt, isNotNull);
        expect(pending, isEmpty);
        expect(favorites.map((work) => work.id), unorderedEquals([71, 72]));
      }
    });
  }

  for (final progress in <String?>[
    'listened',
    'replay',
    'postponed',
    'marked',
    null,
  ]) {
    test('unfavoriting history preserves remote progress $progress', () async {
      await resetPrefs();
      final work = _work(id: 182, title: 'Previously played favorite');
      final api = _FakeAsmrApiService(
        remoteReviewRecords: [
          if (progress != null)
            AsmrReviewRecord(
              work: work,
              progress: progress,
              updatedAt: DateTime(2026, 5),
            ),
        ],
      );
      addTearDown(api.close);
      final service = AsmrAccountSyncService(
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        apiService: api,
        preferencesStore: preferences,
      );
      await service.initialize();
      await service.login('alice', 'password');
      await service.toggleFavorite(work);
      await service.recordHistory(work);
      await service.toggleFavorite(work);

      final result = await service.synchronize(
        language: AsmrContentLanguage.en,
        cancellationToken: AsmrRequestCancellationToken(),
      );

      expect(result.succeeded, isTrue);
      expect(result.snapshot.pendingOperations, isEmpty);
      expect(result.snapshot.favoriteWorks, isEmpty);
      expect(api.deletedReviewWorkIds, progress == 'marked' ? [182] : isEmpty);
      if (progress == 'marked' || progress == null) {
        expect(api.reviewPuts, contains('182:listening'));
      } else {
        expect(api.reviewPuts, isEmpty);
        expect(result.snapshot.remoteProgressByWorkId[182], progress);
      }
    });
  }

  test(
    'ASMR account sync keeps marked favorites from history downgrade',
    () async {
      await resetPrefs();
      final work = _work(id: 83, title: 'Marked Favorite');
      final api = _FakeAsmrApiService(
        remoteReviewRecords: <AsmrReviewRecord>[
          AsmrReviewRecord(
            work: work,
            progress: 'marked',
            updatedAt: DateTime(2026, 5),
          ),
        ],
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      await controller.loginAsmrAccount('alice', 'password');
      await controller.recordHistory(work);
      await controller.syncAsmrAccount(force: true);

      expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      expect(controller.syncViewState.pendingCount, 0);
      expect(api.reviewPuts.where((call) => call == '83:listening'), isEmpty);
    },
  );

  test(
    'favorite metadata remains authoritative in history after reload',
    () async {
      await resetPrefs();
      final service = AsmrAccountSyncService(
        authService: AsmrAuthService(
          apiService: _FakeAsmrApiService(),
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        apiService: _FakeAsmrApiService(),
        preferencesStore: preferences,
      );
      await service.initialize();
      final history = _work(id: 84, title: 'History metadata');
      final favorite = _work(id: 84, title: 'Favorite metadata');

      await service.recordHistory(history);
      await service.toggleFavorite(favorite);

      final reloaded = AsmrAccountSyncService(
        authService: AsmrAuthService(
          apiService: _FakeAsmrApiService(),
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        apiService: _FakeAsmrApiService(),
        preferencesStore: preferences,
      );
      final snapshot = await reloaded.initialize();
      expect(snapshot.favoriteWorks.single.title, 'Favorite metadata');
      expect(snapshot.historyWorks.single.title, 'Favorite metadata');
      expect(snapshot.favoriteWorks.single.isFavorite, isTrue);
      expect(snapshot.historyWorks.single.isFavorite, isTrue);
    },
  );

  test(
    'failed account state write leaves the in-memory snapshot unchanged',
    () async {
      await resetPrefs();
      final failingPreferences = _FailingAsmrPreferencesStore(
        repository: TestPersistenceRepository(),
      );
      final service = AsmrAccountSyncService(
        authService: AsmrAuthService(
          apiService: _FakeAsmrApiService(),
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        apiService: _FakeAsmrApiService(),
        preferencesStore: failingPreferences,
      );
      await service.initialize();

      await expectLater(
        service.toggleFavorite(_work(id: 85, title: 'Rejected favorite')),
        throwsA(isA<FileSystemException>()),
      );

      expect(service.snapshot.favoriteWorks, isEmpty);
      expect(service.snapshot.historyWorks, isEmpty);
      expect(service.snapshot.pendingOperations, isEmpty);

      await expectLater(
        service.recordHistory(_work(id: 86, title: 'Rejected history')),
        throwsA(isA<FileSystemException>()),
      );
      expect(service.snapshot.favoriteWorks, isEmpty);
      expect(service.snapshot.historyWorks, isEmpty);
      expect(service.snapshot.pendingOperations, isEmpty);
    },
  );

  test(
    'batch favorites persist and publish once while preserving history and outbox',
    () async {
      await resetPrefs();
      final countingPreferences = _CountingFavoritePreferences(
        repository: TestPersistenceRepository(),
      );
      final works = [
        for (var id = 1; id <= 1000; id++) _work(id: id, title: 'Saved $id'),
      ];
      await countingPreferences.saveFavoriteWorks(works);
      await countingPreferences.saveHistoryState(
        work: works.first,
        historyWorkKeys: [works.first.workKey],
        operation: AsmrSyncOperation(
          type: AsmrSyncOperationType.historyListening,
          workId: works.first.id,
          sourceId: works.first.sourceId,
          createdAt: DateTime.utc(2026),
        ),
      );
      final controller = createTestAsmrController(
        preferencesStore: countingPreferences,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
        apiService: _FakeAsmrApiService(),
      );
      await controller.initializeForVisiblePage();
      final before = controller.worksFor(AsmrCategoryType.favorites);
      var publications = 0;
      controller.addListener(() => publications++);
      await controller.setFavorites([
        works[0],
        works[1],
        works[1],
        _work(id: 2000, title: 'Not a favorite'),
      ], favorite: false);
      expect(countingPreferences.favoriteBatches, [
        [1, 2],
      ]);
      expect(countingPreferences.fullAccountWrites, 0);
      expect(publications, 1);
      expect(
        controller.worksFor(AsmrCategoryType.favorites).first,
        same(before[2]),
      );
      final history = controller.worksFor(AsmrCategoryType.history).single;
      expect(history.title, 'Saved 1');
      expect(history.isFavorite, isFalse);
      final operations = await countingPreferences.loadSyncOperations();
      expect(
        operations.where((item) => item.workId == 1).map((item) => item.type),
        [
          AsmrSyncOperationType.historyListening,
          AsmrSyncOperationType.favoriteRemove,
        ],
      );
      expect(
        operations.where((item) => item.workId == 2).single.type,
        AsmrSyncOperationType.favoriteRemove,
      );
      await controller.setFavorites([works[0], works[1]], favorite: false);
      expect(countingPreferences.favoriteBatches, hasLength(1));
      expect(publications, 1);

      await controller.setFavorites([works[0], works[1]], favorite: true);
      expect(countingPreferences.favoriteBatches, [
        [1, 2],
        [1, 2],
      ]);
      expect(publications, 2);
      expect(
        controller
            .worksFor(AsmrCategoryType.favorites)
            .take(3)
            .map((work) => work.id),
        [2, 1, 3],
      );
      expect(
        controller.worksFor(AsmrCategoryType.history).single.isFavorite,
        isTrue,
      );
      expect(
        (await countingPreferences.loadFavoriteWorks()).map((work) => work.id),
        controller.worksFor(AsmrCategoryType.favorites).map((work) => work.id),
      );

      final restored = controller.worksFor(AsmrCategoryType.favorites);
      final restoredHistory = controller.worksFor(AsmrCategoryType.history);
      countingPreferences.rejectFavoriteWrite = true;
      final additions = [
        _work(id: 2001, title: 'First addition'),
        _work(id: 2002, title: 'Second addition'),
      ];
      await expectLater(
        controller.setFavorites(additions, favorite: true),
        throwsA(isA<FileSystemException>()),
      );
      expect(controller.worksFor(AsmrCategoryType.favorites), same(restored));
      expect(publications, 2);
      countingPreferences.rejectFavoriteWrite = false;
      await controller.setFavorites(additions, favorite: true);
      expect(publications, 3);
      expect(
        controller.worksFor(AsmrCategoryType.history),
        same(restoredHistory),
      );
      expect(
        controller
            .worksFor(AsmrCategoryType.favorites)
            .take(2)
            .map((work) => work.id),
        [2002, 2001],
      );
      expect(countingPreferences.fullAccountWrites, 0);
    },
  );

  test(
    'single favorite toggle uses the account snapshot before its controller publication',
    () async {
      final work = _work(id: 2003, title: 'Account snapshot');
      for (final controllerFavorite in [false, true]) {
        await resetPrefs();
        if (controllerFavorite) await preferences.saveFavoriteWorks([work]);
        final services = createTestAsmrServices(
          preferencesStore: preferences,
          persistenceRepository: _FakeTestPersistenceRepository(const []),
          apiService: _FakeAsmrApiService(),
        );
        final controller = AsmrLibraryController(
          preferencesStore: services.preferencesStore,
          remoteCatalogService: services.remoteCatalogService,
          accountSyncService: services.accountSyncService,
        );
        addTearDown(controller.dispose);
        await controller.initializeForVisiblePage();
        // Sync can update the authoritative snapshot before publishing its result.
        await services.accountSyncService.setFavorites([
          work,
        ], favorite: !controllerFavorite);
        expect(controller.isFavorite(work.workKey), controllerFavorite);
        expect(
          services.accountSyncService.snapshot.favoriteIds.contains(
            work.workKey,
          ),
          !controllerFavorite,
        );
        await controller.toggleFavorite(work);
        expect(
          services.accountSyncService.snapshot.favoriteIds.contains(
            work.workKey,
          ),
          controllerFavorite,
        );
        expect(controller.isFavorite(work.workKey), controllerFavorite);
        expect(
          (await preferences.loadFavoriteWorks()).isNotEmpty,
          controllerFavorite,
        );
        expect(
          (await preferences.loadSyncOperations()).single.type,
          controllerFavorite
              ? AsmrSyncOperationType.favoriteAdd
              : AsmrSyncOperationType.favoriteRemove,
        );
      }
    },
  );

  test(
    'recording history retains favorite and unchanged work identities',
    () async {
      await resetPrefs();
      await preferences.saveFavoriteWorks([
        for (var id = 1; id <= 1000; id++) _work(id: id, title: 'Favorite $id'),
      ]);
      await preferences.saveHistoryWorks([
        for (var id = 1001; id <= 1060; id++)
          _work(id: id, title: 'History $id'),
      ]);
      final service = AsmrAccountSyncService(
        authService: AsmrAuthService(
          apiService: _FakeAsmrApiService(),
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        apiService: _FakeAsmrApiService(),
        preferencesStore: preferences,
      );
      final before = await service.initialize();
      final after = await service.recordHistory(
        _work(id: 1000, title: 'Stale title'),
      );
      expect(after.favoriteWorks, same(before.favoriteWorks));
      expect(after.favoriteWorks.last, same(before.favoriteWorks.last));
      expect(after.historyWorks.first, same(before.favoriteWorks.last));
      expect(after.historyWorks[1], same(before.historyWorks.first));
      expect(after.historyWorks, hasLength(60));
      expect(after.historyWorks.map((item) => item.id), [
        1000,
        ...List.generate(59, (index) => 1001 + index),
      ]);
      final reloaded = await preferences.loadHistoryWorks();
      expect(reloaded.first.title, 'Favorite 1000');
      expect(
        reloaded.map((item) => item.id),
        after.historyWorks.map((item) => item.id),
      );
    },
  );

  test(
    'ASMR account sync refreshes expired token with saved credentials',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');

      final loginCountBefore = api.loginCount;
      api.fetchReviewAuthFailuresRemaining = 1;
      api.checkSessionAuthFailuresRemaining = 1;
      await controller.syncAsmrAccount(force: true);

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.asmrAccountName, 'alice');
      expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      expect(api.loginCount, loginCountBefore + 1);
      expect(tokenStore.token, 'token-alice');
    },
  );

  test(
    'ASMR account sync logs out when expired token cannot be recovered',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');

      api.fetchReviewAuthFailuresRemaining = 1;
      api.checkSessionAuthFailuresRemaining = 1;
      api.loginFailureStatusCode = HttpStatus.forbidden;
      await controller.syncAsmrAccount(force: true);

      expect(controller.isAsmrAccountLoggedIn, isFalse);
      expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
      expect(controller.syncViewState.lastError, isA<AsmrApiException>());
      expect(tokenStore.token, isNull);
      expect(await tokenStore.readCredentials(), isNull);
    },
  );

  test(
    '401 sync recovery preserves credentials on transient login failure',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');

      api.fetchReviewAuthFailuresRemaining = 1;
      api.checkSessionAuthFailuresRemaining = 1;
      api.beforeLogin = (_) async => throw const SocketException('offline');
      await controller.syncAsmrAccount(force: true);

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
      expect(controller.syncViewState.lastError, isA<SocketException>());
      expect(await tokenStore.readCredentials(), <String, String>{
        'name': 'alice',
        'password': 'password',
      });

      api.beforeLogin = null;
      api.loginTokenOverride = 'token-alice-recovered';
      api.fetchReviewAuthFailuresRemaining = 1;
      await controller.syncAsmrAccount(force: true);

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      expect(tokenStore.token, 'token-alice-recovered');
    },
  );

  test(
    '401 sync recovery does not reuse expired token on transient checkSession error',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');

      final loginCountBefore = api.loginCount;
      api.fetchReviewAuthFailuresRemaining = 1;
      api.beforeCheckSession = (_) async =>
          throw const SocketException('checkSession offline');
      api.loginTokenOverride = 'token-alice-fresh';
      await controller.syncAsmrAccount(force: true);

      expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      expect(api.loginCount, loginCountBefore + 1);
      expect(tokenStore.token, 'token-alice-fresh');

      api.fetchReviewAuthFailuresRemaining = 1;
      api.beforeLogin = (_) async =>
          throw const SocketException('login offline');
      await controller.syncAsmrAccount(force: true);

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
      expect(controller.syncViewState.lastError, isA<SocketException>());
      expect(await tokenStore.readCredentials(), <String, String>{
        'name': 'alice',
        'password': 'password',
      });
    },
  );

  test(
    'concurrent restoreSession calls serialize without racing token writes',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      await auth.login('alice', 'password');

      final started = Completer<void>();
      final release = Completer<void>();
      var checkCalls = 0;
      api.checkSessionAuthFailuresRemaining = 1;
      api.loginTokenOverride = 'token-alice-serialized';
      api.beforeCheckSession = (_) async {
        checkCalls++;
        if (checkCalls == 1) {
          started.complete();
          await release.future;
        }
      };

      final first = auth.restoreSession();
      await started.future;
      final second = auth.restoreSession();
      release.complete();

      final sessions = await Future.wait<AsmrAuthSession?>([first, second]);
      expect(sessions[0]?.token, 'token-alice-serialized');
      expect(sessions[1]?.token, 'token-alice-serialized');
      expect(api.loginCount, 2);
      expect(tokenStore.token, 'token-alice-serialized');
    },
  );

  test('ASMR sync pushes local changes before pulling remote state', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    await stageFavoriteForAlice(api, _work(id: 91, title: 'Local Favorite'));
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.loginAsmrAccount('alice', 'password');

    final putIndex = api.calls.indexOf('put:91:marked');
    final pullIndex = api.calls.indexWhere((call) => call.startsWith('fetch:'));
    expect(putIndex, greaterThanOrEqualTo(0));
    expect(pullIndex, greaterThan(putIndex));
    expect(controller.syncViewState.pendingCount, 0);
    expect(
      controller.worksFor(AsmrCategoryType.favorites).map((work) => work.id),
      contains(91),
    );
  });

  test('ASMR history preflight never downgrades a remote favorite', () async {
    await resetPrefs();
    final work = _work(id: 92, title: 'Remote Favorite');
    final api = _FakeAsmrApiService(
      remoteReviewRecords: <AsmrReviewRecord>[
        AsmrReviewRecord(
          work: work,
          progress: 'marked',
          updatedAt: DateTime(2026, 6),
        ),
      ],
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.recordHistory(work);

    await controller.loginAsmrAccount('alice', 'password');

    expect(api.reviewPuts, isNot(contains('92:listening')));
    expect(api.calls.first, 'fetch:all:1');
    expect(controller.syncViewState.pendingCount, 0);
  });

  test('ASMR remote favorites and history are sorted newest first', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(
      remoteReviewRecords: <AsmrReviewRecord>[
        AsmrReviewRecord(
          work: _work(id: 93, title: 'Older Favorite'),
          progress: 'marked',
          updatedAt: DateTime(2026, 5),
        ),
        AsmrReviewRecord(
          work: _work(id: 94, title: 'Newer Favorite'),
          progress: 'marked',
          updatedAt: DateTime(2026, 6),
        ),
        AsmrReviewRecord(
          work: _work(id: 95, title: 'Older History'),
          progress: 'listening',
          updatedAt: DateTime(2026, 4),
        ),
        AsmrReviewRecord(
          work: _work(id: 96, title: 'Newer History'),
          progress: 'listening',
          updatedAt: DateTime(2026, 6, 2),
        ),
      ],
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

    await controller.loginAsmrAccount('alice', 'password');

    expect(
      controller.worksFor(AsmrCategoryType.favorites).map((work) => work.id),
      <int>[94, 93],
    );
    expect(
      controller.worksFor(AsmrCategoryType.history).map((work) => work.id),
      <int>[96, 95],
    );
  });

  test('ASMR manual refresh synchronizes before loading category', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.loginAsmrAccount('alice', 'password');
    api.calls.clear();

    await controller.refreshCategoryWithSync(AsmrCategoryType.release);

    final pullIndex = api.calls.indexWhere((call) => call.startsWith('fetch:'));
    final categoryIndex = api.calls.indexOf('works:release:desc:1');
    expect(pullIndex, greaterThanOrEqualTo(0));
    expect(categoryIndex, greaterThan(pullIndex));
  });

  test('ASMR sync failure only marks the requested category', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.loginAsmrAccount('alice', 'password');
    api.fetchReviewAuthFailuresRemaining = 1;
    api.checkSessionAuthFailuresRemaining = 1;
    api.loginFailureStatusCode = HttpStatus.forbidden;

    await controller.refreshCategoryWithSync(AsmrCategoryType.release);

    expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
    expect(
      controller.categoryViewState(AsmrCategoryType.release).operationError,
      same(controller.syncViewState.lastError),
    );
    expect(
      controller.categoryViewState(AsmrCategoryType.sales).operationError,
      isNull,
    );
  });

  test(
    'ASMR initialize restores account without blocking category load',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      await tokenStore.writeToken('cached-token');
      await tokenStore.writeCredentials('alice', 'password');
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );

      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);

      expect(controller.initialized, isTrue);
      expect(api.calls, isEmpty);

      await controller.refreshCategory(AsmrCategoryType.release);

      expect(api.calls, <String>['works:release:desc:1']);
      await controller.restoreAsmrAccountSession();
      expect(controller.isAsmrAccountLoggedIn, isTrue);
    },
  );

  test('ASMR sync drains changes added while a batch is running', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    await stageFavoriteForAlice(api, _work(id: 97, title: 'Favorite'));
    late final AsmrLibraryController controller;
    controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    api.onPutReview = (_, _) async {
      await controller.recordHistory(_work(id: 98, title: 'History'));
    };

    await controller.loginAsmrAccount('alice', 'password');

    expect(api.reviewPuts, containsAll(<String>['97:marked', '98:listening']));
    expect(controller.syncViewState.pendingCount, 0);
    expect(
      controller.worksFor(AsmrCategoryType.history).map((work) => work.id),
      contains(98),
    );
  });

  for (final history in [false, true]) {
    test(
      'sync completion drains ${history ? 'history' : 'favorites'} queued during the timestamp write',
      () async {
        await resetPrefs();
        final blockingPreferences = _LastSyncFailurePreferences(
          repository: TestPersistenceRepository(),
        )..failBlockedWrite = false;
        final api = _FakeAsmrApiService();
        final controller = createTestAsmrController(
          preferencesStore: blockingPreferences,
          persistenceRepository: _FakeTestPersistenceRepository(const []),
          apiService: api,
          authService: AsmrAuthService(
            apiService: api,
            tokenStore: _MemoryAsmrTokenStore(),
          ),
        );
        await controller.initialize();
        await controller.loginAsmrAccount('alice', 'password');
        blockingPreferences.blockWrite = true;
        final sync = controller.syncAsmrAccount();
        await blockingPreferences.writeStarted.future;
        final work = _work(id: 407, title: 'Queued during completion');
        if (history) {
          await controller.recordHistory(work);
        } else {
          await controller.toggleFavorite(work);
        }
        expect(api.reviewPuts, isEmpty);
        expect(controller.syncViewState.pendingCount, 1);
        blockingPreferences.releaseWrite.complete();
        await sync.timeout(const Duration(seconds: 2));
        expect(api.reviewPuts, ['407:${history ? 'listening' : 'marked'}']);
        expect(controller.syncViewState.pendingCount, 0);
        expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      },
    );
  }

  for (final history in [false, true]) {
    test(
      'recovered token sync drains ${history ? 'history' : 'favorites'} queued during the timestamp write',
      () async {
        await resetPrefs();
        final blockingPreferences = _LastSyncFailurePreferences(
          repository: TestPersistenceRepository(),
        )..failBlockedWrite = false;
        final api = _FakeAsmrApiService();
        final tokenStore = _MemoryAsmrTokenStore();
        final services = createTestAsmrServices(
          preferencesStore: blockingPreferences,
          persistenceRepository: _FakeTestPersistenceRepository(const []),
          apiService: api,
          authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        );
        final controller = AsmrLibraryController(
          preferencesStore: services.preferencesStore,
          remoteCatalogService: services.remoteCatalogService,
          accountSyncService: services.accountSyncService,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        await controller.loginAsmrAccount('alice', 'password');
        api.loginTokenOverride = 'token-alice-renewed';
        api.fetchReviewAuthFailuresRemaining = 1;
        api.checkSessionAuthFailuresRemaining = 1;
        blockingPreferences.blockWrite = true;
        final sync = controller.syncAsmrAccount();
        await blockingPreferences.writeStarted.future;
        expect(tokenStore.token, 'token-alice-renewed');
        final work = _work(id: 410, title: 'Queued after token recovery');
        // Exercise the shared outbox while the controller still owns the old
        // request key; the successful sync must apply and continue the new one.
        if (history) {
          await services.accountSyncService.recordHistory(work);
        } else {
          await services.accountSyncService.toggleFavorite(work);
        }
        expect(controller.syncAsmrAccount(), same(sync));
        expect(api.reviewPuts, isEmpty);
        blockingPreferences.releaseWrite.complete();
        await sync.timeout(const Duration(seconds: 2));
        expect(api.reviewPuts, ['410:${history ? 'listening' : 'marked'}']);
        expect(api.reviewPutTokens, ['token-alice-renewed']);
        expect(controller.syncViewState.pendingCount, 0);
        expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
      },
    );
  }

  test(
    'failed sync completion retains new operations without retrying',
    () async {
      await resetPrefs();
      final blockingPreferences = _LastSyncFailurePreferences(
        repository: TestPersistenceRepository(),
      );
      final api = _FakeAsmrApiService();
      final controller = createTestAsmrController(
        preferencesStore: blockingPreferences,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
      );
      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'password');
      blockingPreferences.blockWrite = true;
      final sync = controller.syncAsmrAccount();
      await blockingPreferences.writeStarted.future;
      await controller.toggleFavorite(_work(id: 408, title: 'Pending retry'));
      final calls = api.calls.length;
      blockingPreferences.releaseWrite.complete();
      await sync.timeout(const Duration(seconds: 2));
      expect(api.reviewPuts, isEmpty);
      expect(api.calls.length, calls);
      expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
      expect(controller.syncViewState.pendingCount, 1);
    },
  );

  test(
    'logout cancels all pending account reads without requesting another page',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
      );
      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'password');
      api.calls.clear();
      api.reviewCancellationTokens.clear();
      final started = Completer<void>();
      final release = Completer<void>();
      api.beforeFetchReviews = () async {
        if (!started.isCompleted) started.complete();
        await release.future;
      };
      final sync = controller.syncAsmrAccount();
      await started.future;
      await controller.logoutAsmrAccount();
      await sync.timeout(const Duration(seconds: 2));
      expect(api.reviewCancellationTokens, hasLength(1));
      expect(
        api.reviewCancellationTokens.every((token) => token!.isCancelled),
        isTrue,
      );
      expect(api.calls.every((call) => call.endsWith(':1')), isTrue);
      expect(controller.syncViewState.phase, AsmrSyncPhase.idle);
      release.complete();
    },
  );

  test(
    'failed persistent logout preserves the active account and permits retry',
    () async {
      await resetPrefs();
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
        apiService: api,
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
      );
      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'password');
      tokenStore.failClearToken = true;
      await expectLater(
        controller.logoutAsmrAccount(),
        throwsA(isA<FileSystemException>()),
      );
      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.asmrAccountName, 'alice');
      tokenStore.failClearToken = false;
      await controller.logoutAsmrAccount();
      expect(controller.isAsmrAccountLoggedIn, isFalse);
    },
  );

  test('ASMR local timestamps keep new favorites and history first', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService(
      remoteReviewRecords: <AsmrReviewRecord>[
        AsmrReviewRecord(
          work: _work(id: 99, title: 'Older Remote Favorite'),
          progress: 'marked',
          updatedAt: DateTime(2026, 6),
        ),
        AsmrReviewRecord(
          work: _work(id: 100, title: 'Older Remote History'),
          progress: 'listening',
          updatedAt: DateTime(2026, 6),
        ),
      ],
    );
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.toggleFavorite(_work(id: 101, title: 'Local Favorite'));
    await controller.recordHistory(_work(id: 102, title: 'Local History'));
    await controller.loginAsmrAccount('alice', 'password');

    await controller.syncAsmrAccount(force: true);

    expect(controller.worksFor(AsmrCategoryType.favorites).first.id, 101);
    expect(controller.worksFor(AsmrCategoryType.history).first.id, 102);
  });

  test('ASMR sync fills missing cover fields on a stored favorite', () async {
    await resetPrefs();
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    addTearDown(controller.dispose);
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.toggleFavorite(_work(id: 105, title: 'Stored favorite'));
    await controller.loginAsmrAccount('alice', 'password');
    api.remoteReviewRecords.add(
      AsmrReviewRecord.fromJson(const {
        'id': 105,
        'sourceId': 'RJ105',
        'title': 'Remote favorite',
        'progress': 'marked',
        'thumbnailCoverUrl': 'https://cover/favorite-thumb.jpg',
        'mainCoverUrl': 'https://cover/favorite-main.jpg',
      }),
    );

    await controller.syncAsmrAccount(force: true);

    final favorite = controller.worksFor(AsmrCategoryType.favorites).single;
    expect(favorite.isFavorite, isTrue);
    expect(favorite.thumbnailUrl, 'https://cover/favorite-thumb.jpg');
    expect(favorite.mainCoverUrl, 'https://cover/favorite-main.jpg');
  });

  test(
    'ASMR sync keeps local favorite first when remote timestamp lags',
    () async {
      await resetPrefs();
      final remoteFavorite = _work(id: 103, title: 'Remote Favorite');
      final localFavorite = _work(id: 104, title: 'Fresh Local Favorite');
      final api = _FakeAsmrApiService(
        remoteReviewRecords: <AsmrReviewRecord>[
          AsmrReviewRecord(
            work: remoteFavorite,
            progress: 'marked',
            updatedAt: DateTime(2026, 6),
          ),
        ],
      );
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');
      await controller.toggleFavorite(localFavorite);
      await controller.syncAsmrAccount(force: true);

      api.remoteReviewRecords
        ..clear()
        ..addAll(<AsmrReviewRecord>[
          AsmrReviewRecord(
            work: remoteFavorite,
            progress: 'marked',
            updatedAt: DateTime(2026, 7),
          ),
          AsmrReviewRecord(
            work: localFavorite,
            progress: 'marked',
            updatedAt: DateTime(2026, 5),
          ),
        ]);

      await controller.syncAsmrAccount(force: true);

      expect(controller.worksFor(AsmrCategoryType.favorites).first.id, 104);
    },
  );

  test('ASMR sync keeps local history when remote pull is stale', () async {
    await resetPrefs();
    final remoteHistory = <AsmrReviewRecord>[
      for (var index = 0; index < 60; index++)
        AsmrReviewRecord(
          work: _work(id: 200 + index, title: 'Remote History $index'),
          progress: 'listening',
          updatedAt: DateTime(2026, 7).subtract(Duration(minutes: index)),
        ),
    ];
    final localHistory = _work(id: 300, title: 'Fresh Local History');
    final api = _FakeAsmrApiService(remoteReviewRecords: remoteHistory);
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.loginAsmrAccount('alice', 'password');
    await controller.recordHistory(localHistory);
    await controller.syncAsmrAccount(force: true);

    api.remoteReviewRecords
      ..clear()
      ..addAll(remoteHistory);

    await controller.syncAsmrAccount(force: true);

    final historyIds = controller
        .worksFor(AsmrCategoryType.history)
        .map((work) => work.id)
        .toList(growable: false);
    expect(historyIds.first, 300);
    expect(historyIds, contains(300));
    expect(historyIds, hasLength(60));
  });

  test(
    'concurrent favorite and history mutations do not lose updates',
    () async {
      await resetPrefs();
      final controller = createTestAsmrController(
        preferencesStore: preferences,
        apiService: _FakeAsmrApiService(),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      final favorite = _work(id: 401, title: 'Favorite');

      await Future.wait<void>(<Future<void>>[
        controller.toggleFavorite(favorite),
        controller.toggleFavorite(favorite),
      ]);
      expect(controller.worksFor(AsmrCategoryType.favorites), isEmpty);

      await Future.wait<void>(<Future<void>>[
        controller.recordHistory(_work(id: 402, title: 'First')),
        controller.recordHistory(_work(id: 403, title: 'Second')),
      ]);
      expect(
        controller.worksFor(AsmrCategoryType.history).map((work) => work.id),
        containsAll(<int>[402, 403]),
      );
    },
  );

  test(
    'logout waits for a favorite mutation and remains authoritative',
    () async {
      await resetPrefs();
      final blockingPreferences = _BlockingAsmrPreferencesStore(
        repository: TestPersistenceRepository(),
      );
      final api = _FakeAsmrApiService();
      final tokenStore = _MemoryAsmrTokenStore();
      final service = AsmrAccountSyncService(
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        apiService: api,
        preferencesStore: blockingPreferences,
      );
      await service.initialize();
      await service.login('alice', 'password');

      final favorite = _work(id: 404, title: 'Queued favorite');
      final favoriteFuture = service.toggleFavorite(favorite);
      await blockingPreferences.saveStarted.future;
      var logoutCompleted = false;
      final logoutFuture = service.logout().then((snapshot) {
        logoutCompleted = true;
        return snapshot;
      });
      await Future<void>.delayed(Duration.zero);

      expect(logoutCompleted, isFalse);
      blockingPreferences.releaseSave.complete();
      await favoriteFuture;
      final snapshot = await logoutFuture;

      expect(snapshot.session, isNull);
      expect(snapshot.favoriteIds, contains(favorite.workKey));
      expect(tokenStore.token, isNull);
    },
  );

  test(
    'auth epoch suppresses stale favorite completion and old-token sync',
    () async {
      await resetPrefs();
      final blockingPreferences = _BlockingAsmrPreferencesStore(
        repository: TestPersistenceRepository(),
      );
      final api = _FakeAsmrApiService();
      final controller = createTestAsmrController(
        preferencesStore: blockingPreferences,
        apiService: api,
        authService: AsmrAuthService(
          apiService: api,
          tokenStore: _MemoryAsmrTokenStore(),
        ),
        persistenceRepository: _FakeTestPersistenceRepository(
          const <MusicTrack>[],
        ),
      );
      await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
      await controller.loginAsmrAccount('alice', 'password');
      api.reviewPutTokens.clear();

      final favoriteFuture = controller.toggleFavorite(
        _work(id: 405, title: 'Stale favorite'),
      );
      await blockingPreferences.saveStarted.future;
      final logoutFuture = controller.logoutAsmrAccount();
      blockingPreferences.releaseSave.complete();
      await Future.wait<void>(<Future<void>>[favoriteFuture, logoutFuture]);
      await Future<void>.delayed(Duration.zero);

      expect(controller.isAsmrAccountLoggedIn, isFalse);
      expect(api.reviewPutTokens, isEmpty);
    },
  );

  test('a new account does not reuse an old account sync task', () async {
    await resetPrefs();
    final oldSyncStarted = Completer<void>();
    final releaseOldSync = Completer<void>();
    final api = _FakeAsmrApiService();
    api.onPutReviewWithToken = (workId, progress, token) async {
      if (token == 'token-alice') {
        if (!oldSyncStarted.isCompleted) oldSyncStarted.complete();
        await releaseOldSync.future;
      }
    };
    final controller = createTestAsmrController(
      preferencesStore: preferences,
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
      persistenceRepository: _FakeTestPersistenceRepository(
        const <MusicTrack>[],
      ),
    );
    await controller.initialize(defaultLanguage: AsmrContentLanguage.en);
    await controller.loginAsmrAccount('alice', 'password');
    await controller.toggleFavorite(_work(id: 406, title: 'Account'));
    await oldSyncStarted.future;

    await controller.logoutAsmrAccount();
    await controller.loginAsmrAccount('bob', 'password');
    expect(api.reviewPutTokens, ['token-alice']);
    await controller.toggleFavorite(_work(id: 407, title: 'New account'));
    await controller.syncAsmrAccount(force: true);
    expect(api.reviewPutTokens, ['token-alice', 'token-bob']);
    expect(api.calls, contains('put:407:marked'));
    expect(controller.asmrAccountName, 'bob');

    releaseOldSync.complete();
    await Future<void>.delayed(Duration.zero);
    expect(controller.asmrAccountName, 'bob');
    expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
  });

  test('last sync write failure permits retry and logout', () async {
    await resetPrefs();
    final failingPreferences = _LastSyncFailurePreferences(
      repository: TestPersistenceRepository(),
    );
    final api = _FakeAsmrApiService();
    final controller = createTestAsmrController(
      preferencesStore: failingPreferences,
      persistenceRepository: _FakeTestPersistenceRepository(const []),
      apiService: api,
      authService: AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      ),
    );
    await controller.initialize();
    await controller.loginAsmrAccount('alice', 'password');
    failingPreferences.rejectWrite = true;
    await controller.syncAsmrAccount(force: true);
    expect(controller.syncViewState.phase, AsmrSyncPhase.failed);
    expect(controller.syncViewState.lastError, isA<FileSystemException>());
    failingPreferences.rejectWrite = false;
    await controller.syncAsmrAccount(force: true);
    expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
    failingPreferences.rejectWrite = true;
    await controller.syncAsmrAccount(force: true);
    await controller.logoutAsmrAccount();
    expect(controller.isAsmrAccountLoggedIn, isFalse);
    expect(controller.syncViewState.phase, AsmrSyncPhase.idle);
  });

  for (final failWrite in [false, true]) {
    test(
      'late sync write ${failWrite ? 'failure' : 'success'} cannot resume the old account sync',
      () async {
        await resetPrefs();
        final failingPreferences = _LastSyncFailurePreferences(
          repository: TestPersistenceRepository(),
        )..failBlockedWrite = failWrite;
        final api = _FakeAsmrApiService();
        final controller = createTestAsmrController(
          preferencesStore: failingPreferences,
          persistenceRepository: _FakeTestPersistenceRepository(const []),
          apiService: api,
          authService: AsmrAuthService(
            apiService: api,
            tokenStore: _MemoryAsmrTokenStore(),
          ),
        );
        await controller.initialize();
        await controller.loginAsmrAccount('alice', 'password');
        failingPreferences.blockWrite = true;
        final oldSync = controller.syncAsmrAccount(force: true);
        await failingPreferences.writeStarted.future;
        await controller.toggleFavorite(
          _work(id: 409, title: 'Account transition'),
        );
        await controller.logoutAsmrAccount();
        await controller.loginAsmrAccount('bob', 'password');
        final calls = api.calls.length;
        failingPreferences.releaseWrite.complete();
        await oldSync;
        expect(api.calls.length, calls);
        expect(api.reviewPutTokens, isEmpty);
        expect(controller.asmrAccountName, 'bob');
        expect(controller.syncViewState.phase, AsmrSyncPhase.succeeded);
        expect(controller.syncViewState.lastError, isNull);
      },
    );
  }

  test(
    'background sync debounces consecutive interactions and pushes without full 5-list pull',
    () async {
      await resetPrefs();
      var clock = DateTime.utc(2026, 11, 22, 12);
      final api = _FakeAsmrApiService();
      final auth = AsmrAuthService(
        apiService: api,
        tokenStore: _MemoryAsmrTokenStore(),
      );
      final syncService = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: preferences,
        now: () => clock,
      );
      final services = createTestAsmrServices(
        preferencesStore: preferences,
        persistenceRepository: _FakeTestPersistenceRepository(const []),
        apiService: api,
        authService: auth,
      );
      final controller = AsmrLibraryController(
        preferencesStore: preferences,
        remoteCatalogService: services.remoteCatalogService,
        accountSyncService: syncService,
        backgroundSyncDebounce: const Duration(milliseconds: 60),
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'password');
      api.calls.clear();
      api.reviewPuts.clear();

      // Rapid favorite mutations coalesce into one debounced uplink-only sync.
      await controller.toggleFavorite(_work(id: 501, title: 'First'));
      await controller.toggleFavorite(_work(id: 502, title: 'Second'));
      expect(api.calls, isEmpty);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(api.reviewPuts, containsAll(['501:marked', '502:marked']));
      expect(api.calls.where((call) => call.startsWith('fetch:')), isEmpty);
      expect(syncService.snapshot.remoteProgressByWorkId[501], 'marked');
      expect(syncService.snapshot.remoteProgressByWorkId[502], 'marked');

      // Unfavoriting removes remote progress without a full pull.
      api.calls.clear();
      await controller.toggleFavorite(_work(id: 501, title: 'First'));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(api.deletedReviewWorkIds, contains(501));
      expect(api.calls.where((call) => call.startsWith('fetch:')), isEmpty);
      expect(syncService.snapshot.remoteProgressByWorkId[501], isNull);

      // Manual force sync immediately pulls all reviews without filtering.
      api.calls.clear();
      await controller.syncAsmrAccount(force: true);
      expect(api.calls.where((call) => call.startsWith('fetch:')), [
        'fetch:all:1',
      ]);

      // After cooldown expires, a background sync performs a full pull again.
      api.calls.clear();
      clock = clock.add(const Duration(minutes: 6));
      await controller.recordHistory(_work(id: 503, title: 'After Cooldown'));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(api.reviewPuts, contains('503:listening'));
      expect(api.calls.where((call) => call.startsWith('fetch:')), isNotEmpty);
    },
  );
}

class _AsmrWorkLookupApi extends _FakeAsmrApiService {
  _AsmrWorkLookupApi({
    required this.workIsCollected,
    required super.remoteReviewRecords,
  });

  final bool workIsCollected;
  final workLookups = <int>[];

  @override
  Future<bool> isWorkCollected(
    int workId, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    workLookups.add(workId);
    return workIsCollected;
  }
}

class _CountingFavoritePreferences extends AsmrPreferencesStore {
  _CountingFavoritePreferences({required super.repository});
  final favoriteBatches = <List<int>>[];
  int fullAccountWrites = 0;
  bool rejectFavoriteWrite = false;
  @override
  Future<void> saveFavoriteState({
    required List<AsmrWork> works,
    required bool favorite,
    required List<AsmrSyncOperation> operations,
    String accountKey = '',
  }) async {
    favoriteBatches.add(works.map((work) => work.id).toList(growable: false));
    if (rejectFavoriteWrite) {
      throw const FileSystemException('batch favorite write failure');
    }
    await super.saveFavoriteState(
      works: works,
      favorite: favorite,
      operations: operations,
      accountKey: accountKey,
    );
  }

  @override
  Future<void> saveAccountSyncState({
    required List<AsmrWork> favoriteWorks,
    required List<AsmrWork> historyWorks,
    List<AsmrWork> reviewedWorks = const <AsmrWork>[],
    required List<AsmrSyncOperation> operations,
    String accountKey = '',
  }) {
    fullAccountWrites++;
    return super.saveAccountSyncState(
      favoriteWorks: favoriteWorks,
      historyWorks: historyWorks,
      reviewedWorks: reviewedWorks,
      operations: operations,
      accountKey: accountKey,
    );
  }
}

class _LastSyncFailurePreferences extends AsmrPreferencesStore {
  _LastSyncFailurePreferences({required super.repository});
  bool rejectWrite = false;
  bool blockWrite = false;
  bool failBlockedWrite = true;
  final writeStarted = Completer<void>();
  final releaseWrite = Completer<void>();

  @override
  Future<void> saveLastSyncAt(
    DateTime value, {
    required String accountKey,
  }) async {
    if (blockWrite) {
      blockWrite = false;
      writeStarted.complete();
      await releaseWrite.future;
      if (failBlockedWrite) {
        throw const FileSystemException('late last sync write failure');
      }
    }
    if (rejectWrite) throw const FileSystemException('last sync write failure');
    await super.saveLastSyncAt(value, accountKey: accountKey);
  }
}
