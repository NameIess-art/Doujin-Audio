import 'dart:async';

import 'package:doujin_audio/features/asmr/application/asmr_api_service.dart';
import 'package:doujin_audio/features/asmr/application/asmr_auth_service.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _tokenKey = 'asmr_one_jwt_token_v1';
const _nameKey = 'asmr_one_name_v1';
const _passKey = 'asmr_one_pass_v1';

void main() {
  test('reads existing ASMR values from secure storage', () async {
    final secureValues = <String, String>{
      _tokenKey: 'secure-token',
      _nameKey: 'secure-user',
      _passKey: 'secure-password',
    };
    FlutterSecureStorage.setMockInitialValues(secureValues);

    final store = SecureAsmrTokenStore();

    expect(await store.readToken(), 'secure-token');
    expect(await store.readCredentials(), <String, String>{
      'name': 'secure-user',
      'password': 'secure-password',
    });
    expect(secureValues.keys.toSet(), {_tokenKey, _nameKey, _passKey});
  });

  test('concurrent single-field writes preserve both fields', () async {
    final secureValues = <String, String>{};
    FlutterSecureStorage.setMockInitialValues(secureValues);
    final store = SecureAsmrTokenStore();
    final secondStore = SecureAsmrTokenStore();

    await Future.wait([
      store.writeToken('new-token'),
      secondStore.writeCredentials('new-user', 'new-password'),
    ]);

    expect(await store.readToken(), 'new-token');
    expect(await store.readCredentials(), <String, String>{
      'name': 'new-user',
      'password': 'new-password',
    });
  });

  test('account backup snapshot round-trips credentials and token', () async {
    FlutterSecureStorage.setMockInitialValues(<String, String>{
      _tokenKey: 'backup-token',
      _nameKey: 'backup-user',
      _passKey: 'backup-password',
    });
    final store = SecureAsmrTokenStore();

    final snapshot = await store.exportBackupSnapshot();
    await store.clearToken();
    await store.clearCredentials();
    await store.replaceFromBackup(snapshot);

    expect(await store.readToken(), 'backup-token');
    expect(await store.readCredentials(), <String, String>{
      'name': 'backup-user',
      'password': 'backup-password',
    });
    expect(snapshot.toJson()['password'], 'backup-password');
  });

  test('account backup snapshot string does not expose credentials', () {
    final snapshot = AsmrAccountBackupSnapshot(
      token: 'secret-token',
      name: 'secret-name',
      password: 'secret-password',
      createdAt: DateTime.utc(2026),
    );

    final description = snapshot.toString();
    expect(description, isNot(contains('secret-token')));
    expect(description, isNot(contains('secret-name')));
    expect(description, isNot(contains('secret-password')));
  });

  test('account backup snapshot rejects missing credential fields', () {
    expect(
      () => AsmrAccountBackupSnapshot.fromJson(<String, Object?>{
        'name': null,
        'password': null,
        'createdAt': DateTime.utc(2026, 8, 8).toIso8601String(),
      }),
      throwsFormatException,
    );
  });

  test(
    'logout removes legacy values and remains signed out after restart',
    () async {
      final secureValues = <String, String>{
        _tokenKey: 'secure-token',
        _nameKey: 'secure-user',
        _passKey: 'secure-password',
      };
      FlutterSecureStorage.setMockInitialValues(secureValues);
      final api = _AccountApi();
      addTearDown(api.close);
      await AsmrAuthService(apiService: api).logout();

      expect(
        secureValues.keys.toSet().intersection({_tokenKey, _nameKey, _passKey}),
        isEmpty,
      );
      expect(await AsmrAuthService(apiService: api).restoreSession(), isNull);
    },
  );

  test('logout stays committed when legacy cleanup fails', () async {
    final storage = _ThrowingSecureStorage()..failDeletes = true;
    storage.values.addAll({
      _tokenKey: 'token-alice',
      _nameKey: 'alice',
      _passKey: 'old-password',
    });
    final api = _AccountApi();
    addTearDown(api.close);
    AsmrAuthService open() => AsmrAuthService(
      apiService: api,
      tokenStore: SecureAsmrTokenStore(storage: storage),
    );

    await open().logout();

    expect(storage.values[_tokenKey], 'token-alice');
    expect(await open().restoreSession(), isNull);
  });

  test(
    'failed login and logout preserve the previous persistent account',
    () async {
      final storage = _ThrowingSecureStorage();
      final api = _AccountApi();
      addTearDown(api.close);
      AsmrAuthService open() => AsmrAuthService(
        apiService: api,
        tokenStore: SecureAsmrTokenStore(storage: storage),
      );
      await open().login('alice', 'old-password');
      final previous = Map<String, String>.of(storage.values);
      storage.failWrites = true;

      final auth = open();
      await expectLater(auth.login('bob', 'new-password'), throwsStateError);
      await expectLater(auth.logout(), throwsStateError);

      expect(storage.values, previous);
      final reopened = await open().restoreSession();
      expect(reopened?.token, 'token-alice');
      expect(reopened?.userName, 'alice');
      final store = SecureAsmrTokenStore(storage: storage);
      expect(await store.readCredentials(), {
        'name': 'alice',
        'password': 'old-password',
      });
    },
  );

  test('a stale token refresh cannot overwrite an imported account', () async {
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    final started = Completer<void>();
    final response = Completer<AsmrAuthSession?>();
    final api = _AccountApi(
      onCheck: (_) {
        started.complete();
        return response.future;
      },
    );
    addTearDown(api.close);
    final auth = AsmrAuthService(apiService: api);
    await auth.login('alice', 'old-password');
    final refresh = auth.refreshSession();
    final failedRefresh = expectLater(
      refresh,
      throwsA(
        predicate<Object>(
          (error) =>
              error.toString() ==
              'Stored ASMR account changed during session recovery.',
        ),
      ),
    );
    await started.future;
    final store = SecureAsmrTokenStore();
    await store.replaceFromBackup(
      AsmrAccountBackupSnapshot(
        token: 'token-bob',
        name: 'bob',
        password: 'new-password',
        createdAt: DateTime.utc(2026),
      ),
    );
    response.complete(
      const AsmrAuthSession(token: 'refreshed-token-alice', userName: 'alice'),
    );

    await failedRefresh;
    final imported = await SecureAsmrTokenStore().exportBackupSnapshot();
    expect(imported.token, 'token-bob');
    expect(imported.name, 'bob');
    expect(imported.password, 'new-password');
  });

  test('secure storage write failure is surfaced', () async {
    final store = SecureAsmrTokenStore(
      storage: _ThrowingSecureStorage(failWrites: true),
    );

    await expectLater(store.writeToken('token'), throwsA(isA<StateError>()));
  });

  test('secure storage read failure is surfaced', () async {
    final store = SecureAsmrTokenStore(
      storage: _ThrowingSecureStorage(failReads: true),
    );

    await expectLater(store.readToken(), throwsA(isA<StateError>()));
  });
}

class _ThrowingSecureStorage extends FlutterSecureStorage {
  _ThrowingSecureStorage({this.failReads = false, this.failWrites = false});

  final values = <String, String>{};
  final bool failReads;
  bool failWrites;
  bool failDeletes = false;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failReads) throw StateError('secure read failed');
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failWrites) throw StateError('secure write failed');
    values[key] = value!;
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failDeletes) throw StateError('secure delete failed');
    values.remove(key);
  }
}

class _AccountApi extends AsmrApiService {
  _AccountApi({this.onCheck});

  final Future<AsmrAuthSession?> Function(String)? onCheck;

  @override
  Future<AsmrAuthSession> login({
    required String name,
    required String password,
  }) async => AsmrAuthSession(token: 'token-$name', userName: name);

  @override
  Future<AsmrAuthSession?> checkSession(String token) async {
    final check = onCheck;
    if (check != null) return check(token);
    return AsmrAuthSession(token: token, userName: '');
  }
}
