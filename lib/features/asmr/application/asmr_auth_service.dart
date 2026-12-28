import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/asmr_models.dart';
import '../../../core/logging/app_log_service.dart';
import 'asmr_api_service.dart';

abstract class AsmrTokenStore {
  Future<String?> readToken();
  Future<void> writeToken(String token);
  Future<void> clearToken();

  Future<Map<String, String>?> readCredentials();
  Future<void> writeCredentials(String name, String password);
  Future<void> clearCredentials();
}

class AsmrAccountBackupSnapshot {
  const AsmrAccountBackupSnapshot({
    this.token,
    this.name,
    this.password,
    required this.createdAt,
  });

  final String? token;
  final String? name;
  final String? password;
  final DateTime createdAt;

  bool get hasCredentials =>
      name != null && name!.isNotEmpty && password != null;

  Map<String, Object?> toJson() => <String, Object?>{
    'token': token,
    'name': name,
    'password': password,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  factory AsmrAccountBackupSnapshot.fromJson(Map<String, Object?> json) {
    if (!json.keys.toSet().containsAll(const <String>{
      'token',
      'name',
      'password',
      'createdAt',
    })) {
      throw const FormatException('invalid_account_backup');
    }
    final createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? '');
    if (createdAt == null) {
      throw const FormatException('invalid_account_backup');
    }
    String? optionalString(String key) {
      final value = json[key];
      if (value == null) return null;
      if (value is! String) {
        throw const FormatException('invalid_account_backup');
      }
      return value;
    }

    final snapshot = AsmrAccountBackupSnapshot(
      token: optionalString('token'),
      name: optionalString('name'),
      password: optionalString('password'),
      createdAt: createdAt,
    );
    if ((snapshot.name == null) != (snapshot.password == null)) {
      throw const FormatException('invalid_account_backup');
    }
    return snapshot;
  }
}

typedef _AsmrAccountRecord = ({String? token, String? name, String? password});

const _emptyAccount = (token: null, name: null, password: null);

class _StoredAsmrAccountChanged implements Exception {
  const _StoredAsmrAccountChanged();

  @override
  String toString() => 'Stored ASMR account changed during session recovery.';
}

class SecureAsmrTokenStore implements AsmrTokenStore {
  SecureAsmrTokenStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _tokenKey = 'asmr_one_jwt_token_v1';
  static const String _nameKey = 'asmr_one_name_v1';
  static const String _passKey = 'asmr_one_pass_v1';
  static const String _accountKey = 'asmr_one_account_v2';
  static Future<void> _storageTail = Future<void>.value();

  final FlutterSecureStorage _storage;

  // Authentication and backup access the same secure storage through
  // separate instances. Serialize their reads and read-modify-writes.
  static Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _storageTail.then((_) => action());
    _storageTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<_AsmrAccountRecord> _readAccount() async {
    final record = await _storage.read(key: _accountKey);
    if (record == null) {
      final token = await _storage.read(key: _tokenKey);
      final name = await _storage.read(key: _nameKey);
      final password = await _storage.read(key: _passKey);
      final hasCredentials =
          name != null && name.isNotEmpty && password != null;
      return (
        token: token,
        name: hasCredentials ? name : null,
        password: hasCredentials ? password : null,
      );
    }
    try {
      if (jsonDecode(record) case {
        'token': String? token,
        'name': String? name,
        'password': String? password,
      } when (name == null) == (password == null)) {
        return (token: token, name: name, password: password);
      }
    } on FormatException {
      // A JSON parsing error may include the input record.
    }
    throw const FormatException('Invalid stored ASMR account.');
  }

  Future<void> _writeAccount(_AsmrAccountRecord account) async {
    // Keep the empty record after logout so that leftover legacy keys can
    // never bring back a previously signed-in account.
    await _storage.write(
      key: _accountKey,
      value: jsonEncode({
        'token': account.token,
        'name': account.name,
        'password': account.password,
      }),
    );
    for (final key in [_tokenKey, _nameKey, _passKey]) {
      try {
        await _storage.delete(key: key);
      } catch (_) {
        // The new record is already committed. Report cleanup separately.
        AppLogService.warning('asmr_legacy_account_cleanup_failed');
      }
    }
  }

  Future<bool> _replaceAccount(
    _AsmrAccountRecord account, {
    _AsmrAccountRecord? expected,
  }) => _serialize(() async {
    if (expected != null) {
      final current = await _readAccount();
      if (current != expected) return false;
      if (current == account) return true;
    }
    await _writeAccount(account);
    return true;
  });

  Future<AsmrAccountBackupSnapshot> exportBackupSnapshot() =>
      _serialize(() async {
        final account = await _readAccount();
        return AsmrAccountBackupSnapshot(
          token: account.token,
          name: account.name,
          password: account.password,
          createdAt: DateTime.now().toUtc(),
        );
      });

  Future<void> replaceFromBackup(AsmrAccountBackupSnapshot snapshot) async {
    await _replaceAccount((
      token: snapshot.token?.isNotEmpty == true ? snapshot.token : null,
      name: snapshot.hasCredentials ? snapshot.name : null,
      password: snapshot.hasCredentials ? snapshot.password : null,
    ));
  }

  Future<void> restoreSnapshotForRollback(AsmrAccountBackupSnapshot snapshot) =>
      replaceFromBackup(snapshot);

  @override
  Future<String?> readToken() =>
      _serialize(() async => (await _readAccount()).token);

  @override
  Future<void> writeToken(String token) => _updateToken(token);

  @override
  Future<void> clearToken() => _updateToken(null);

  Future<void> _updateToken(String? token) => _serialize(() async {
    final current = await _readAccount();
    await _writeAccount((
      token: token,
      name: current.name,
      password: current.password,
    ));
  });

  @override
  Future<Map<String, String>?> readCredentials() => _serialize(() async {
    final (:name, :password, token: _) = await _readAccount();
    if (name != null && name.isNotEmpty && password != null) {
      return {'name': name, 'password': password};
    }
    return null;
  });

  @override
  Future<void> writeCredentials(String name, String password) =>
      name.isEmpty ? clearCredentials() : _updateCredentials(name, password);

  @override
  Future<void> clearCredentials() => _updateCredentials(null, null);

  Future<void> _updateCredentials(String? name, String? password) =>
      _serialize(() async {
        final current = await _readAccount();
        await _writeAccount((
          token: current.token,
          name: name,
          password: password,
        ));
      });
}

class AsmrAuthService {
  AsmrAuthService({
    required AsmrApiService apiService,
    AsmrTokenStore? tokenStore,
  }) : _apiService = apiService,
       _tokenStore = tokenStore ?? SecureAsmrTokenStore();

  final AsmrApiService _apiService;
  final AsmrTokenStore _tokenStore;
  int _generation = 0;
  Future<void> _storageTail = Future<void>.value();
  Future<void> _restoreTail = Future<void>.value();

  Future<bool> _commit(int generation, Future<bool> Function() write) {
    final committed = _storageTail.then((_) async {
      if (generation != _generation) return false;
      final saved = await write();
      if (generation != _generation) return false;
      if (!saved) throw const _StoredAsmrAccountChanged();
      return true;
    });
    // Serialize storage only: a slow recovery request must not block logout.
    _storageTail = committed.then<void>((_) {}, onError: (Object _) {});
    return committed;
  }

  Future<_AsmrAccountRecord> _readAccount() async {
    final store = _tokenStore;
    if (store is SecureAsmrTokenStore) {
      return SecureAsmrTokenStore._serialize(store._readAccount);
    }
    final token = await store.readToken();
    final credentials = await store.readCredentials();
    return (
      token: token,
      name: credentials?['name'],
      password: credentials?['password'],
    );
  }

  Future<bool> _saveAccount(
    int generation,
    _AsmrAccountRecord account, {
    _AsmrAccountRecord? expected,
  }) => _commit(generation, () async {
    final store = _tokenStore;
    if (store is SecureAsmrTokenStore) {
      // An account may have been replaced by backup while HTTP was pending.
      return store._replaceAccount(account, expected: expected);
    }
    final (:token, :name, :password) = account;
    if (expected == null || expected.token != token) {
      if (token == null) {
        await store.clearToken();
      } else {
        await store.writeToken(token);
      }
    }
    if (expected == null ||
        expected.name != name ||
        expected.password != password) {
      if (name == null || password == null) {
        await store.clearCredentials();
      } else {
        await store.writeCredentials(name, password);
      }
    }
    return true;
  });

  Future<AsmrAuthSession?> restoreSession() =>
      _runRestore(allowCachedFallbackOnNetworkError: true);

  Future<AsmrAuthSession?> refreshSession({AsmrAuthSession? expected}) =>
      _runRestore(allowCachedFallbackOnNetworkError: false, expected: expected);

  Future<AsmrAuthSession?> _runRestore({
    required bool allowCachedFallbackOnNetworkError,
    AsmrAuthSession? expected,
  }) {
    final generation = _generation;
    final task = _restoreTail.then((_) async {
      if (generation != _generation) return null;
      try {
        return await _restoreSession(
          generation,
          allowCachedFallbackOnNetworkError: allowCachedFallbackOnNetworkError,
          expected: expected,
        );
      } on _StoredAsmrAccountChanged {
        // Sync treats a missing refreshed session as expired and signs out.
        if (!allowCachedFallbackOnNetworkError) rethrow;
        return null;
      }
    });
    _restoreTail = task.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return task;
  }

  Future<AsmrAuthSession?> _restoreSession(
    int generation, {
    required bool allowCachedFallbackOnNetworkError,
    required AsmrAuthSession? expected,
  }) async {
    await _storageTail;
    final account = await _readAccount();
    if (generation != _generation) return null;
    final (:token, :name, :password) = account;
    if (expected != null &&
        token != expected.token &&
        !(token == null && name == expected.userName)) {
      throw const _StoredAsmrAccountChanged();
    }
    if (token == null || token.trim().isEmpty) {
      return _restoreWithStoredCredentials(
        generation,
        account,
        clearCredentialsOnAuthFailure: !allowCachedFallbackOnNetworkError,
        rethrowTransientError: !allowCachedFallbackOnNetworkError,
      );
    }
    final credentialsOnly = (token: null, name: name, password: password);
    final storedName = name != null && name.trim().isNotEmpty ? name : null;
    try {
      final hasCachedFallback =
          allowCachedFallbackOnNetworkError && storedName != null;
      final checking = _apiService.checkSession(token);
      final session = await (hasCachedFallback
          ? checking.timeout(const Duration(seconds: 8))
          : checking);
      if (generation != _generation) return null;
      if (session == null || !session.isValid) {
        if (!await _saveAccount(
          generation,
          credentialsOnly,
          expected: account,
        )) {
          return null;
        }
        return _restoreWithStoredCredentials(
          generation,
          credentialsOnly,
          clearCredentialsOnAuthFailure: !allowCachedFallbackOnNetworkError,
          rethrowTransientError: !allowCachedFallbackOnNetworkError,
        );
      }
      if (!await _saveAccount(generation, (
        token: session.token,
        name: name,
        password: password,
      ), expected: account)) {
        return null;
      }
      return _withStoredAccountName(session, storedName);
    } on _StoredAsmrAccountChanged {
      rethrow;
    } catch (error, stackTrace) {
      if (generation != _generation) return null;
      if (AsmrApiException.isAuthenticationError(error)) {
        if (!await _saveAccount(
          generation,
          credentialsOnly,
          expected: account,
        )) {
          return null;
        }
        return _restoreWithStoredCredentials(
          generation,
          credentialsOnly,
          clearCredentialsOnAuthFailure: true,
          rethrowTransientError: !allowCachedFallbackOnNetworkError,
        );
      }
      if (!allowCachedFallbackOnNetworkError) {
        if (name != null && password != null) {
          return _restoreWithStoredCredentials(
            generation,
            account,
            clearCredentialsOnAuthFailure: true,
            rethrowTransientError: true,
          );
        }
        Error.throwWithStackTrace(error, stackTrace);
      }
      AppLogService.warning(
        'asmr_session_restore_failed_using_cached_token',
        error: error,
        stackTrace: stackTrace,
      );
      if (storedName == null ||
          !await _saveAccount(generation, account, expected: account)) {
        return null;
      }
      return AsmrAuthSession(token: token, userName: storedName);
    }
  }

  Future<AsmrAuthSession?> _restoreWithStoredCredentials(
    int generation,
    _AsmrAccountRecord account, {
    bool clearCredentialsOnAuthFailure = false,
    bool rethrowTransientError = false,
  }) async {
    final (:token, :name, :password) = account;
    if (name == null || password == null || generation != _generation) {
      return null;
    }
    try {
      final session = await _apiService.login(name: name, password: password);
      if (!await _saveAccount(generation, (
        token: session.token,
        name: name,
        password: password,
      ), expected: account)) {
        return null;
      }
      return _withStoredAccountName(session, name);
    } on _StoredAsmrAccountChanged {
      rethrow;
    } catch (error, stackTrace) {
      if (generation != _generation) return null;
      AppLogService.error(
        'asmr_auto_login_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (AsmrApiException.isAuthenticationError(error)) {
        if (clearCredentialsOnAuthFailure) {
          await _saveAccount(generation, (
            token: token,
            name: null,
            password: null,
          ), expected: account);
        }
        return null;
      }
      if (rethrowTransientError) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      return null;
    }
  }

  static AsmrAuthSession _withStoredAccountName(
    AsmrAuthSession session,
    String? name,
  ) {
    if (session.userName.trim().isNotEmpty) {
      return session;
    }
    return AsmrAuthSession(
      token: session.token,
      userName: name != null && name.trim().isNotEmpty ? name : '',
    );
  }

  Future<AsmrAuthSession> login(String name, String password) async {
    final generation = ++_generation;
    final session = await _apiService.login(name: name, password: password);
    final saved = await _saveAccount(generation, (
      token: session.token,
      name: name,
      password: password,
    ));
    if (!saved) {
      throw const _StoredAsmrAccountChanged();
    }
    return session;
  }

  Future<void> logout() async {
    final generation = ++_generation;
    await _saveAccount(generation, _emptyAccount);
  }
}
