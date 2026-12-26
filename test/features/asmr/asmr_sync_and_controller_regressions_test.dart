import 'dart:async';

import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/features/asmr/application/asmr_account_sync_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_auth_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_category_catalog.dart';
import 'package:doujin_audio/features/asmr/application/asmr_library_controller.dart';
import 'package:doujin_audio/features/asmr/application/asmr_preferences.dart';
import 'package:doujin_audio/features/asmr/application/asmr_remote_catalog_service.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_persistence_repository.dart';
import 'package:flutter_test/flutter_test.dart';

AsmrWork _work(int id, {String? title}) => AsmrWork(
  id: id,
  title: title ?? 'Work $id',
  circleName: 'Circle',
  sourceId: 'RJ${id.toString().padLeft(6, '0')}',
  sourceType: 'asmr-one',
  sourceUrl: '',
  coverUrl: '',
  thumbnailUrl: '',
  mainCoverUrl: '',
  releaseDate: null,
  createDate: null,
  duration: Duration.zero,
  dlCount: 0,
  reviewCount: 0,
  rating: 0,
  voiceActors: const <String>[],
  tags: const <String>[],
);

class _MemoryAsmrTokenStore implements AsmrTokenStore {
  String? token;
  Map<String, String>? credentials;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<void> writeToken(String value) async {
    token = value;
  }

  @override
  Future<void> clearToken() async {
    token = null;
  }

  @override
  Future<Map<String, String>?> readCredentials() async => credentials;

  @override
  Future<void> writeCredentials(String name, String password) async {
    credentials = {'name': name, 'password': password};
  }

  @override
  Future<void> clearCredentials() async {
    credentials = null;
  }
}

class _InMemoryAsmrRepository implements AsmrPersistenceRepository {
  List<String> visibleCategories = const <String>[];
  final Map<String, String> settings = <String, String>{};
  final Map<String, List<AsmrWork>> workLists = <String, List<AsmrWork>>{
    'favorites': <AsmrWork>[],
    'reviewed': <AsmrWork>[],
    'history': <AsmrWork>[],
  };
  final _operationsByAccount = <String, List<AsmrSyncOperation>>{};
  final _historyByAccount = <String, List<int>>{};

  Completer<void>? loadVisibleGate;
  Completer<void>? saveFavoriteGate;
  Completer<void>? saveFavoriteEntered;

  @override
  Future<List<String>> loadVisibleCategoryNames() async {
    final gate = loadVisibleGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    return List<String>.of(visibleCategories);
  }

  @override
  Future<void> saveVisibleCategoryNames(List<String> categories) async {
    visibleCategories = List<String>.of(categories);
  }

  @override
  Future<String?> loadSetting(String key) async => settings[key];

  @override
  Future<Map<String, String?>> loadSettings(List<String> keys) async => {
    for (final key in keys) key: settings[key],
  };

  @override
  Future<void> saveSetting(String key, String? value) async {
    if (value == null) {
      settings.remove(key);
    } else {
      settings[key] = value;
    }
  }

  @override
  Future<void> saveSettings(Map<String, String> values) async {
    settings.addAll(values);
  }

  @override
  Future<List<AsmrWork>> loadWorkList(String listType) async =>
      List<AsmrWork>.of(workLists[listType] ?? const <AsmrWork>[]);

  @override
  Future<void> saveWorkList(String listType, List<AsmrWork> works) async {
    workLists[listType] = List<AsmrWork>.of(works);
  }

  @override
  Future<List<AsmrSyncOperation>> loadSyncOperations({
    String? accountKey,
  }) async => accountKey == null
      ? _operationsByAccount.values.expand((operations) => operations).toList()
      : List.of(_operationsByAccount[accountKey] ?? const []);

  @override
  Future<void> saveSyncOperations(
    List<AsmrSyncOperation> value, {
    String accountKey = '',
  }) async {
    _operationsByAccount[accountKey] = List<AsmrSyncOperation>.of(value);
  }

  @override
  Future<void> saveHistoryState({
    required AsmrWork work,
    required List<String> historyWorkKeys,
    AsmrSyncOperation? operation,
    String accountKey = '',
  }) async {
    final current = workLists['history'] ?? const <AsmrWork>[];
    final byKey = {for (final item in current) item.workKey: item};
    byKey[work.workKey] = work;
    workLists['history'] = [for (final key in historyWorkKeys) ?byKey[key]];
    if (operation != null) {
      if (accountKey.isNotEmpty) {
        _historyByAccount[accountKey] = [
          operation.workId,
          ...(_historyByAccount[accountKey] ?? const [])
              .where((id) => id != operation.workId)
              .take(59),
        ];
      }
      _operationsByAccount[accountKey] = [
        ...(_operationsByAccount[accountKey] ?? const <AsmrSyncOperation>[])
            .where(
              (item) =>
                  !(item.workId == operation.workId &&
                      item.type == operation.type),
            ),
        operation,
      ];
    }
  }

  @override
  Future<List<int>> loadAccountHistory(String accountKey) async =>
      List.of(_historyByAccount[accountKey] ?? const []);

  @override
  Future<void> saveFavoriteState({
    required List<AsmrWork> works,
    required bool favorite,
    required List<AsmrSyncOperation> operations,
    String accountKey = '',
  }) async {
    if (saveFavoriteEntered != null && !saveFavoriteEntered!.isCompleted) {
      saveFavoriteEntered!.complete();
    }
    final gate = saveFavoriteGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    final changedKeys = {for (final w in works) w.workKey};
    final current = workLists['favorites'] ?? const <AsmrWork>[];
    workLists['favorites'] = [
      if (favorite) ...works.reversed,
      ...current.where((w) => !changedKeys.contains(w.workKey)),
    ];
    final changedIds = {for (final op in operations) op.workId};
    _operationsByAccount[accountKey] = [
      ...(_operationsByAccount[accountKey] ?? const <AsmrSyncOperation>[])
          .where(
            (op) =>
                !changedIds.contains(op.workId) ||
                (op.type != AsmrSyncOperationType.favoriteAdd &&
                    op.type != AsmrSyncOperationType.favoriteRemove),
          ),
      ...operations,
    ];
  }

  @override
  Future<void> saveReviewState({
    required AsmrWork work,
    required bool favorite,
    required bool reviewed,
    AsmrSyncOperation? operation,
    String accountKey = '',
  }) async {
    final currentFavorites = workLists['favorites'] ?? const <AsmrWork>[];
    workLists['favorites'] = [
      if (favorite) work,
      ...currentFavorites.where((item) => item.workKey != work.workKey),
    ];
    final currentReviewed = workLists['reviewed'] ?? const <AsmrWork>[];
    workLists['reviewed'] = [
      if (reviewed) work,
      ...currentReviewed.where((item) => item.workKey != work.workKey),
    ];
    if (operation != null) {
      _operationsByAccount[accountKey] = [
        ...(_operationsByAccount[accountKey] ?? const <AsmrSyncOperation>[])
            .where((item) => item.workId != operation.workId),
        operation,
      ];
    }
  }

  @override
  Future<void> saveAccountSyncState({
    required List<AsmrWork> favoriteWorks,
    required List<AsmrWork> historyWorks,
    required List<AsmrSyncOperation> operations,
    List<AsmrWork> reviewedWorks = const <AsmrWork>[],
    String accountKey = '',
  }) async {
    workLists['favorites'] = List<AsmrWork>.of(favoriteWorks);
    workLists['reviewed'] = List<AsmrWork>.of(reviewedWorks);
    workLists['history'] = List<AsmrWork>.of(historyWorks);
    _operationsByAccount[accountKey] = List<AsmrSyncOperation>.of(operations);
  }

  @override
  Future<List<MusicTrack>> loadTracksForRecommendations() async =>
      const <MusicTrack>[];

  @override
  Future<void> clearForTest() async {
    visibleCategories = const <String>[];
    settings.clear();
    workLists['favorites'] = <AsmrWork>[];
    workLists['reviewed'] = <AsmrWork>[];
    workLists['history'] = <AsmrWork>[];
    _operationsByAccount.clear();
    _historyByAccount.clear();
  }
}

class _FakeAsmrApiService extends AsmrApiService {
  _FakeAsmrApiService();

  final Map<String, List<AsmrReviewRecord>> reviewsByFilter = {};
  final List<(int workId, String progress, String token)> putCalls = [];
  final List<(String name, String password)> loginCalls = [];
  Completer<void>? fetchReviewsEntered;
  Completer<void>? fetchReviewsGate;
  Completer<void>? verifyTokenGate;
  Completer<void>? verifyTokenEntered;
  String? authFailureToken;
  Object? checkSessionError;
  Object? loginError;
  Object? putReviewError;
  bool workCollected = true;
  bool repeatFirstReviewPage = false;
  bool returnEmptyCheckSessionUserName = false;
  int verifyCalls = 0;

  @override
  Future<AsmrAuthSession> login({
    required String name,
    required String password,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    loginCalls.add((name, password));
    if (loginError != null) throw loginError!;
    return AsmrAuthSession(token: 'token-$name', userName: name);
  }

  @override
  Future<AsmrAuthSession?> checkSession(String token) async {
    verifyCalls++;
    if (verifyTokenEntered != null && !verifyTokenEntered!.isCompleted) {
      verifyTokenEntered!.complete();
    }
    final gate = verifyTokenGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    if (checkSessionError != null) {
      throw checkSessionError!;
    }
    if (token == authFailureToken) {
      throw const AsmrApiException('Unauthorized', statusCode: 401);
    }
    final user = returnEmptyCheckSessionUserName
        ? ''
        : (token.startsWith('token-') ? token.substring(6) : 'user');
    return AsmrAuthSession(token: token, userName: user);
  }

  @override
  Future<List<AsmrReviewRecord>> fetchReviews({
    required String token,
    String? filter,
    int page = 1,
    String order = 'updated_at',
    String sort = 'desc',
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    if (fetchReviewsEntered != null && !fetchReviewsEntered!.isCompleted) {
      fetchReviewsEntered!.complete();
    }
    final gate = fetchReviewsGate;
    if (gate != null && !gate.isCompleted) {
      await cancellationToken?.waitFor(gate.future);
    }
    cancellationToken?.throwIfCancelled();
    if (token == authFailureToken) {
      throw const AsmrApiException('Unauthorized', statusCode: 401);
    }
    if (page > 1 && !repeatFirstReviewPage) return const <AsmrReviewRecord>[];
    return filter == null
        ? reviewsByFilter.values.expand((records) => records).toList()
        : reviewsByFilter[filter] ?? const <AsmrReviewRecord>[];
  }

  @override
  Future<bool> isWorkCollected(
    int workId, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async => workCollected;

  @override
  Future<void> putReviewProgress({
    required int workId,
    required String progress,
    required String token,
  }) async {
    if (token == authFailureToken) {
      throw const AsmrApiException('Unauthorized', statusCode: 401);
    }
    if (putReviewError != null) throw putReviewError!;
    putCalls.add((workId, progress, token));
  }

  @override
  Future<void> deleteReview({
    required int workId,
    required String token,
  }) async {}
}

void main() {
  test(
    'account changes and restart restore only the signed-in outbox',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      AsmrAccountSyncService create() => AsmrAccountSyncService(
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        apiService: api,
        preferencesStore: prefs,
      );
      Future<void> sync(AsmrAccountSyncService service) async {
        final result = await service.synchronize(
          language: AsmrContentLanguage.en,
          cancellationToken: AsmrRequestCancellationToken(),
        );
        expect(result.succeeded, isTrue);
      }

      final first = create();
      await first.initialize();
      await first.toggleFavorite(_work(11));
      await first.login('alice', 'secret');
      await first.toggleFavorite(_work(21));
      await first.recordHistory(_work(31));
      await first.logout();
      await first.login('bob', 'secret');
      await first.recordHistory(_work(21));
      await first.toggleFavorite(_work(41));

      final restarted = create();
      await restarted.initialize();
      expect(restarted.snapshot.pendingOperations.map((op) => op.workId), [11]);
      await restarted.restoreSession();
      expect(restarted.snapshot.session?.userName, 'bob');
      await sync(restarted);
      expect(api.putCalls, [
        (21, 'listening', 'token-bob'),
        (41, 'marked', 'token-bob'),
      ]);
      final bobSyncedAt = restarted.snapshot.lastSyncAt;

      api.putCalls.clear();
      await restarted.login('alice', 'secret');
      expect(restarted.snapshot.lastSyncAt, isNull);
      await sync(restarted);
      expect(api.putCalls, [
        (21, 'marked', 'token-alice'),
        (31, 'listening', 'token-alice'),
      ]);

      await restarted.login('bob', 'secret');
      expect(restarted.snapshot.lastSyncAt, bobSyncedAt);
      expect(restarted.snapshot.favoriteIds, contains(_work(11).workKey));
      expect((await prefs.loadSyncOperations()).single.workId, 11);
    },
  );

  test(
    'unfavorite after restart uses only the signed-in play history',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      AsmrAccountSyncService create() => AsmrAccountSyncService(
        authService: AsmrAuthService(apiService: api, tokenStore: tokenStore),
        apiService: api,
        preferencesStore: prefs,
      );
      Future<void> sync(AsmrAccountSyncService service) async {
        final result = await service.synchronize(
          language: AsmrContentLanguage.en,
          cancellationToken: AsmrRequestCancellationToken(),
        );
        expect(result.succeeded, isTrue);
      }

      final work = _work(77);
      api.reviewsByFilter['marked'] = [
        AsmrReviewRecord(
          work: work,
          progress: 'marked',
          updatedAt: DateTime.utc(2026),
        ),
      ];
      final first = create();
      await first.initialize();
      await first.login('alice', 'secret');
      await first.recordHistory(work);
      await sync(first);
      expect(api.putCalls, isEmpty);

      final restarted = create();
      await restarted.initialize();
      await restarted.restoreSession();
      await restarted.setFavorites([work], favorite: false);
      await sync(restarted);
      expect(api.putCalls, [(77, 'listening', 'token-alice')]);

      api.putCalls.clear();
      await restarted.login('bob', 'secret');
      await sync(restarted);
      await restarted.setFavorites([work], favorite: false);
      await sync(restarted);
      expect(api.putCalls, isEmpty);
    },
  );

  test(
    '#29 concurrent favorite write does not clobber remoteProgressByWorkId from synchronize preflight',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );

      await sync.initialize();
      await sync.login('alice', 'secret');
      final protectedWork = _work(10);
      final otherWork = _work(20);
      await sync.recordHistory(protectedWork);

      // Server reports work 10 is already 'listened' (protected).
      api.reviewsByFilter['listened'] = [
        AsmrReviewRecord(
          work: protectedWork,
          progress: 'listened',
          updatedAt: DateTime(2026),
        ),
      ];

      // Block saveFavoriteState while synchronize() runs _preflightProtectedProgress().
      repo.saveFavoriteEntered = Completer<void>();
      repo.saveFavoriteGate = Completer<void>();
      final favFuture = sync.toggleFavorite(otherWork);
      await repo.saveFavoriteEntered!.future;

      final syncFuture = sync.synchronize(
        language: AsmrContentLanguage.zh,
        cancellationToken: AsmrRequestCancellationToken(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      repo.saveFavoriteGate!.complete();

      await favFuture;
      final result = await syncFuture;
      expect(result.succeeded, isTrue);
      // Protected work 10 must NOT have been downgraded to 'listening'.
      expect(
        api.putCalls.where((call) => call.$1 == 10 && call.$2 == 'listening'),
        isEmpty,
      );
      expect(result.snapshot.favoriteIds, contains(otherWork.workKey));
      expect(result.snapshot.remoteProgressByWorkId[10], 'listened');
    },
  );

  test(
    '#29 auth-failure logout in synchronize does not race with concurrent favorite write',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );

      await sync.initialize();
      await sync.login('alice', 'secret');
      // Force token to fail auth on both review fetch and refresh.
      api.authFailureToken = 'token-alice';
      await tokenStore.clearCredentials();

      repo.saveFavoriteEntered = Completer<void>();
      repo.saveFavoriteGate = Completer<void>();
      final favFuture = sync.toggleFavorite(_work(30));
      await repo.saveFavoriteEntered!.future;

      final syncFuture = sync.synchronize(
        language: AsmrContentLanguage.zh,
        cancellationToken: AsmrRequestCancellationToken(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      repo.saveFavoriteGate!.complete();

      await favFuture;
      final result = await syncFuture;
      expect(result.succeeded, isFalse);
      // Session must remain cleared (not resurrected by concurrent favorite write)
      // and the favorite must remain committed.
      expect(sync.snapshot.session, isNull);
      expect(sync.snapshot.favoriteIds, contains(_work(30).workKey));
    },
  );

  test(
    '#30 favorite and history mutations remain visible when auth restore advances _authEpoch',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore()..token = 'token-alice';
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );
      final controller = AsmrLibraryController(
        preferencesStore: prefs,
        remoteCatalogService: AsmrRemoteCatalogService(
          apiService: api,
          persistenceRepository: repo,
        ),
        accountSyncService: sync,
        backgroundSyncDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      api.verifyTokenEntered = Completer<void>();
      api.verifyTokenGate = Completer<void>();
      await controller.initialize();
      await api.verifyTokenEntered!.future;

      // Queue favorite + history while restoreSession() holds _mutationTail.
      final work1 = _work(101);
      final work2 = _work(102);
      final favFuture = controller.toggleFavorite(work1);
      final historyFuture = controller.recordHistory(work2);

      // Complete restoreSession(), which advances _authEpoch before fav/history finish.
      api.verifyTokenGate!.complete();
      await Future.wait([favFuture, historyFuture]);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.isFavorite(work1.workKey), isTrue);
      expect(
        controller
            .categoryViewState(AsmrCategoryType.history)
            .works
            .map((work) => work.workKey),
        contains(work2.workKey),
      );
    },
  );

  test(
    '#30 concurrent logout during favorite write does not resurrect session',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );
      final controller = AsmrLibraryController(
        preferencesStore: prefs,
        remoteCatalogService: AsmrRemoteCatalogService(
          apiService: api,
          persistenceRepository: repo,
        ),
        accountSyncService: sync,
        backgroundSyncDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'secret');

      repo.saveFavoriteEntered = Completer<void>();
      repo.saveFavoriteGate = Completer<void>();
      final work = _work(201);
      final favFuture = controller.toggleFavorite(work);
      await repo.saveFavoriteEntered!.future;

      final logoutFuture = controller.logoutAsmrAccount();
      repo.saveFavoriteGate!.complete();
      await Future.wait([favFuture, logoutFuture]);

      expect(controller.isAsmrAccountLoggedIn, isFalse);
      expect(controller.isFavorite(work.workKey), isTrue);
    },
  );

  test(
    '#56 reloadPersistedState cancels active sync, supersedes in-flight initialize, and forces session restore',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );
      final controller = AsmrLibraryController(
        preferencesStore: prefs,
        remoteCatalogService: AsmrRemoteCatalogService(
          apiService: api,
          persistenceRepository: repo,
        ),
        accountSyncService: sync,
        backgroundSyncDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'secret');
      expect(controller.asmrAccountName, 'alice');

      // Start an in-flight sync that hangs on fetchReviews.
      api.fetchReviewsEntered = Completer<void>();
      api.fetchReviewsGate = Completer<void>();
      final staleSync = controller.syncAsmrAccount(force: true);
      await api.fetchReviewsEntered!.future;

      // Simulate restored backup replacing stored token and favorites.
      tokenStore.token = 'token-bob';
      repo.workLists['favorites'] = [_work(5601, title: 'Restored Favorite')];

      await controller.reloadPersistedState();
      await staleSync;

      expect(controller.isAsmrAccountLoggedIn, isTrue);
      expect(controller.asmrAccountName, 'bob');
      expect(controller.isFavorite(_work(5601).workKey), isTrue);
    },
  );

  test(
    '#56 reloadPersistedState supersedes an already in-flight initialize',
    () async {
      final repo = _InMemoryAsmrRepository();
      repo.workLists['favorites'] = [_work(1, title: 'Old Favorite')];
      repo.loadVisibleGate = Completer<void>();

      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore()..token = 'token-restored';
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );
      final controller = AsmrLibraryController(
        preferencesStore: prefs,
        remoteCatalogService: AsmrRemoteCatalogService(
          apiService: api,
          persistenceRepository: repo,
        ),
        accountSyncService: sync,
        backgroundSyncDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      // Begin initial load that blocks on loadVisibleCategoryNames.
      final initialInit = controller.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Update backing store as if a backup restore replaced disk state, then reload.
      repo.workLists['favorites'] = [_work(2, title: 'New Favorite')];
      final reloadFuture = controller.reloadPersistedState();
      repo.loadVisibleGate!.complete();

      await Future.wait([initialInit, reloadFuture]);

      expect(controller.isFavorite(_work(1).workKey), isFalse);
      expect(controller.isFavorite(_work(2).workKey), isTrue);
      expect(controller.asmrAccountName, 'restored');
    },
  );

  test(
    'H22 AsmrCategoryCatalog.loadMore does not self-deadlock with refresh when works is null',
    () async {
      final repo = _InMemoryAsmrRepository();
      final api = _FakeAsmrApiService();
      addTearDown(api.close);

      const context = (
        authEpoch: 0,
        token: null,
        contentEpoch: 0,
        language: AsmrContentLanguage.zh,
        scope: 'h22',
      );
      var callCount = 0;
      final firstGate = Completer<void>();
      final secondEntered = Completer<void>();
      final secondGate = Completer<void>();

      final remote = _FakeRemoteCatalogService(
        apiService: api,
        persistenceRepository: repo,
        onLoadPage: (page) async {
          callCount++;
          if (callCount == 1) {
            await firstGate.future;
            throw StateError('transient failure 1');
          }
          if (!secondEntered.isCompleted) secondEntered.complete();
          await secondGate.future;
          return AsmrWorkPage(
            works: [_work(2201, title: 'Loaded Work')],
            currentPage: page,
            pageSize: 20,
            totalCount: 1,
          );
        },
      );

      final catalog = AsmrCategoryCatalog(
        remoteCatalogService: remote,
        onChanged: () {},
        isContextCurrent: (_) => true,
        currentContext: () => context,
        localWorks: (_) => const <AsmrWork>[],
        favoriteIds: () => const <String>{},
      );

      final initialRefresh = catalog.refresh(
        AsmrCategoryType.release,
        searchQuery: '',
        context: context,
      );
      final pendingLoadMore = catalog.loadMore(
        AsmrCategoryType.release,
        searchQuery: '',
        context: context,
      );

      firstGate.complete();
      await initialRefresh.timeout(const Duration(seconds: 3));
      await secondEntered.future.timeout(const Duration(seconds: 3));

      final concurrentRefresh = catalog.refresh(
        AsmrCategoryType.release,
        searchQuery: '',
        context: context,
      );

      secondGate.complete();
      await Future.wait([
        pendingLoadMore,
        concurrentRefresh,
      ]).timeout(const Duration(seconds: 3));

      expect(callCount, 2);
      expect(catalog.worksFor(AsmrCategoryType.release).map((w) => w.id), [
        2201,
      ]);
    },
  );

  test(
    'ASMR login, session restore, and cache scope preserve leading and trailing spaces in usernames',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );
      final controller = AsmrLibraryController(
        preferencesStore: prefs,
        remoteCatalogService: AsmrRemoteCatalogService(
          apiService: api,
          persistenceRepository: repo,
        ),
        accountSyncService: sync,
        backgroundSyncDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'secret');
      final trimmedScope = controller.browseCacheScope;

      await controller.loginAsmrAccount(' alice ', 'secret');

      expect(api.loginCalls.last, (' alice ', 'secret'));
      expect(tokenStore.credentials, {'name': ' alice ', 'password': 'secret'});
      expect(controller.asmrAccountName, ' alice ');
      expect(controller.authViewState.userName, ' alice ');
      expect(controller.browseCacheScope, isNot(trimmedScope));

      // Normal session restore preserves whitespace in userName.
      expect((await auth.restoreSession())?.userName, ' alice ');

      // Fallback to stored credentials when checkSession omits userName.
      api.returnEmptyCheckSessionUserName = true;
      expect((await auth.restoreSession())?.userName, ' alice ');
      api.returnEmptyCheckSessionUserName = false;

      // Offline cached-token fallback preserves whitespace in stored name.
      api.checkSessionError = StateError('network unavailable');
      expect((await auth.restoreSession())?.userName, ' alice ');
      api.checkSessionError = null;

      // Expired token auto-relogin sends exact stored username.
      api.authFailureToken = tokenStore.token;
      final relogged = await auth.restoreSession();
      expect(relogged?.userName, ' alice ');
      expect(api.loginCalls.last, (' alice ', 'secret'));
    },
  );

  test(
    'failed re-login restores previous authenticated session in controller',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );
      final controller = AsmrLibraryController(
        preferencesStore: prefs,
        remoteCatalogService: AsmrRemoteCatalogService(
          apiService: api,
          persistenceRepository: repo,
        ),
        accountSyncService: sync,
        backgroundSyncDebounce: Duration.zero,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.loginAsmrAccount('alice', 'secret');
      expect(controller.asmrAccountName, 'alice');

      api.loginError = const AsmrApiException('Bad credentials', statusCode: 401);
      await expectLater(
        controller.loginAsmrAccount('bob', 'wrong'),
        throwsA(isA<AsmrApiException>()),
      );

      expect(controller.asmrAccountName, 'alice');
      expect(controller.authViewState.userName, 'alice');
      expect(sync.snapshot.session?.userName, 'alice');
    },
  );

  test(
    'HTTP 422 on existing work preserves pending sync operation and pagination stall aborts sync',
    () async {
      final repo = _InMemoryAsmrRepository();
      final prefs = AsmrPreferencesStore(repository: repo);
      final api = _FakeAsmrApiService();
      addTearDown(api.close);
      final tokenStore = _MemoryAsmrTokenStore();
      final auth = AsmrAuthService(apiService: api, tokenStore: tokenStore);
      final sync = AsmrAccountSyncService(
        authService: auth,
        apiService: api,
        preferencesStore: prefs,
      );

      await sync.initialize();
      await sync.login('alice', 'secret');
      final work = _work(4201);
      await sync.toggleFavorite(work);
      expect(sync.snapshot.pendingOperations, hasLength(1));

      // HTTP 422 while work still exists must retain the pending operation.
      api.putReviewError = const AsmrApiException(
        'Validation failed',
        statusCode: 422,
      );
      api.workCollected = true;
      final failed = await sync.synchronize(
        language: AsmrContentLanguage.zh,
        cancellationToken: AsmrRequestCancellationToken(),
      );
      expect(failed.succeeded, isFalse);
      expect(sync.snapshot.pendingOperations, hasLength(1));

      // Repeated page 1 forever must terminate with failure rather than looping.
      api.putReviewError = null;
      api.reviewsByFilter['marked'] = [
        AsmrReviewRecord(
          work: work,
          progress: 'marked',
          updatedAt: DateTime.utc(2026),
        ),
      ];
      api.repeatFirstReviewPage = true;
      final stalled = await sync.synchronize(
        language: AsmrContentLanguage.zh,
        cancellationToken: AsmrRequestCancellationToken(),
      );
      expect(stalled.succeeded, isFalse);
    },
  );
}

class _FakeRemoteCatalogService extends AsmrRemoteCatalogService {
  _FakeRemoteCatalogService({
    required super.apiService,
    required super.persistenceRepository,
    required this.onLoadPage,
  });

  final Future<AsmrWorkPage> Function(int page) onLoadPage;

  @override
  Future<AsmrWorkPage> loadPage(
    AsmrCategoryType category, {
    required String searchQuery,
    required int page,
    required AsmrContentLanguage language,
    required String? token,
    AsmrRequestCancellationToken? cancellationToken,
    AsmrCatalogCursor? cursor,
    bool includeJapanese = true,
    bool useSecondaryOneTimeout = false,
  }) => onLoadPage(page);
}
