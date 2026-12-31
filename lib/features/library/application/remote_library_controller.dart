import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/cover_image_format.dart';
import '../../../core/media/cross_platform_media_identity.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/playback_media_reference.dart';
import '../../../core/media/remote_media_file.dart';
import '../../../core/network/remote_source_headers.dart';
import '../../../core/network/webdav_client.dart';
import '../../../core/persistence/app_preferences.dart';
import '../../data_support/application/cross_platform_sync_service.dart';
import '../../data_support/domain/cross_platform_sync_models.dart';
import '../../player/application/playback_session_launcher.dart';
import '../../player/domain/playback_mode.dart';
import '../domain/remote_media_source.dart';
import 'lan_discovery_service.dart';
import 'lan_media_server_service.dart';
import 'lan_pairing.dart';
import 'library_facade.dart' show AudioDetailRenameException;
import 'webdav_media_source_adapter.dart';

part 'remote_library_pairing.dart';

typedef _LanInfo = ({
  String? serverId,
  String name,
  bool allowSync,
  bool allowEdit,
  bool allowMetadataEdit,
  bool pairing,
  bool openPairing,
  bool authRequired,
});

const String _lanSyncEnabledKey = 'remote_lan_sync_enabled_v1';
const String _remoteSourcesPrefKey = 'remote_media_sources_v1';
String _remoteSourceSecretKey(String id) => 'remote_media_source_secret_v1_$id';

enum RemoteWorkPlayOutcome { started, empty, superseded, failed }

class RemoteLibraryController extends ChangeNotifier {
  RemoteLibraryController({
    required CrossPlatformSyncService syncService,
    PlaybackSessionLauncher? playbackLauncher,
    SyncSecretRead? readSecret,
    SyncSecretWrite? writeSecret,
    RemoteSourceHeaderRegistry? headerRegistry,
    HttpClient Function()? httpClientFactory,
    WebDavClient Function({
      required Uri baseUri,
      String? username,
      String? password,
    })?
    webDavClientFactory,
    Future<Directory> Function()? supportDirectoryProvider,
    DateTime Function()? clock,
    String Function()? localLanServerId,
    LanMediaServerService? lanServer,
    Future<List<LanDiscoveredServer>> Function() discoverPeers =
        LanDiscoveryClient.discover,
  }) : _syncService = syncService,
       _playbackLauncher = playbackLauncher,
       _readSecret = readSecret ?? _defaultSecretRead,
       _writeSecret = writeSecret ?? _defaultSecretWrite,
       _headerRegistry = headerRegistry ?? RemoteSourceHeaderRegistry.instance,
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _webDavClientFactory = webDavClientFactory ?? _defaultWebDavFactory,
       _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       _clock = clock ?? DateTime.now,
       _lanServer = lanServer,
       _discoverPeers = discoverPeers,
       _localLanServerId = lanServer == null
           ? localLanServerId
           : (() => lanServer.serverId) {
    _workChanges = _syncService.workStatesChanged.listen((_) {
      unawaited(_refreshSyncedWorks());
    });
    if (lanServer != null) {
      lanServer.pairing
        ..accept = _acceptPeer
        ..savedSecret = _savedPairSecret;
      lanServer.addListener(_sharingChanged);
    }
  }

  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static Future<String?> _defaultSecretRead(String key) =>
      _secureStorage.read(key: key);
  static Future<void> _defaultSecretWrite(String key, String? value) =>
      value == null || value.isEmpty
      ? _secureStorage.delete(key: key)
      : _secureStorage.write(key: key, value: value);
  static WebDavClient _defaultWebDavFactory({
    required Uri baseUri,
    String? username,
    String? password,
  }) => WebDavClient(baseUri: baseUri, username: username, password: password);

  final CrossPlatformSyncService _syncService;
  late final StreamSubscription<void> _workChanges;
  int _workRevision = 0;
  final PlaybackSessionLauncher? _playbackLauncher;
  final SyncSecretRead _readSecret;
  final SyncSecretWrite _writeSecret;
  final RemoteSourceHeaderRegistry _headerRegistry;
  final HttpClient Function() _httpClientFactory;
  final WebDavClient Function({
    required Uri baseUri,
    String? username,
    String? password,
  })
  _webDavClientFactory;
  final Future<Directory> Function() _supportDirectoryProvider;
  final DateTime Function() _clock;
  final String Function()? _localLanServerId;
  final LanMediaServerService? _lanServer;
  final Future<List<LanDiscoveredServer>> Function() _discoverPeers;
  Timer? _peerTimer;
  Timer? _collectionSyncTimer;
  Future<void>? _peerCheck;
  final _syncExchanges = <String, Future<CrossPlatformSyncSummary>>{};
  static const WebDavMediaSourceAdapter _webDavAdapter =
      WebDavMediaSourceAdapter();

  final List<RemoteMediaSource> _sources = <RemoteMediaSource>[];
  Future<void> _sourceMutationTail = Future<void>.value();
  final _removedSourceIds = <String>{};
  final _catalogRevisions = <String, int>{};
  final _pinRevisions = <String, int>{};
  final _sourcePinTails = <String, Future<void>>{};
  final Set<String> _pendingSourceRemovals = <String>{};
  List<RemoteMediaSource> _sourcesView = const <RemoteMediaSource>[];
  final Map<String, String> _secretsBySourceId = <String, String>{};
  final Set<String> _secretReadFailedSourceIds = <String>{};
  final Map<String, List<RemoteLibraryWork>> _worksBySourceId =
      <String, List<RemoteLibraryWork>>{};
  final Map<String, bool> _loadingBySourceId = <String, bool>{};
  final Map<String, Object?> _errorBySourceId = <String, Object?>{};
  final Map<String, bool> _reachabilityBySourceId = <String, bool>{};
  final Map<String, DateTime> _successfulProbes = <String, DateTime>{};
  final Map<String, Future<bool>> _inFlightProbes = <String, Future<bool>>{};
  final Map<String, Future<List<RemoteLibraryWork>>> _inFlightRefreshes =
      <String, Future<List<RemoteLibraryWork>>>{};
  final Map<String, WebDavClient> _webDavCatalogClients = {};
  final _webDavSidecars = <String, Map<String, WebDavSidecar>>{};
  final _catalogCacheWrites = <String, Future<void>>{};
  final _workDirectories = <String, _RemoteWorkDirectories>{};
  final Map<String, MusicTrack> _activeRemoteTracksByUrl =
      <String, MusicTrack>{};

  String? _selectedSourceId;
  bool _credentialsLoaded = false;
  bool _initialized = false;
  bool _disposed = false;
  Future<void>? _credentialsFuture;
  Future<void>? _initFuture;
  int _directPlayEpoch = 0;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_workChanges.cancel());
    _peerTimer?.cancel();
    _collectionSyncTimer?.cancel();
    _lanServer?.removeListener(_sharingChanged);
    _lanServer?.pairing.accept = null;
    _lanServer?.pairing.savedSecret = null;
    for (final client in _webDavCatalogClients.values) {
      client.close(force: true);
    }
    _webDavCatalogClients.clear();
    _webDavSidecars.clear();
    for (final directories in _workDirectories.values) {
      directories.close();
    }
    _workDirectories.clear();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  List<RemoteMediaSource> get sources => _sourcesView;

  void _refreshSourcesView() {
    _sourcesView = List<RemoteMediaSource>.unmodifiable(
      _sources.where((source) => !_pendingSourceRemovals.contains(source.id)),
    );
  }

  String? get selectedSourceId => selectedSource?.id;
  RemoteMediaSource? get selectedSource =>
      _selectedSourceId == null ? null : sourceById(_selectedSourceId!);

  MusicTrack? resolveTrackByPath(String trackPath) =>
      _activeRemoteTracksByUrl[trackPath];

  RemoteMediaSource? sourceById(String id) {
    for (final source in _sourcesView) {
      if (source.id == id) return source;
    }
    return null;
  }

  List<RemoteLibraryWork> worksFor(String sourceId) =>
      _worksBySourceId[sourceId] ?? const <RemoteLibraryWork>[];

  bool isLoading(String sourceId) => _loadingBySourceId[sourceId] == true;

  bool hasLoadedCatalog(String sourceId) =>
      _worksBySourceId.containsKey(sourceId);

  Object? errorFor(String sourceId) => _errorBySourceId[sourceId];

  bool? sourceReachability(String sourceId) =>
      _reachabilityBySourceId[sourceId];

  bool isSourceOffline(String sourceId) =>
      _reachabilityBySourceId[sourceId] == false;

  bool canEnterSource(String sourceId) =>
      _reachabilityBySourceId[sourceId] == true;

  List<RemoteMediaFile>? cachedTreeFor(RemoteLibraryWork work) =>
      _existingWorkDirectories(work)?.tree;

  List<RemoteMediaFile>? cachedWebDavDirectory(
    RemoteLibraryWork work,
    String path,
  ) => _existingWorkDirectories(work)?.directories[path]?.entries;

  _RemoteWorkDirectories? _existingWorkDirectories(RemoteLibraryWork work) {
    final cached = _workDirectories[work.uniqueKey];
    return cached?.uri == work.directoryUri ? cached : null;
  }

  Future<void> ensureCredentialsLoaded() {
    if ((_credentialsLoaded && _secretReadFailedSourceIds.isEmpty) ||
        _disposed) {
      return Future<void>.value();
    }
    final existing = _credentialsFuture;
    if (existing != null) return existing;
    late final Future<void> task;
    task = _loadCredentialsInternal()
        .whenComplete(() {
          if (identical(_credentialsFuture, task) &&
              _secretReadFailedSourceIds.isNotEmpty) {
            _credentialsFuture = null;
          }
        })
        .onError((error, stackTrace) {
          if (identical(_credentialsFuture, task)) _credentialsFuture = null;
          Error.throwWithStackTrace(error!, stackTrace);
        });
    return _credentialsFuture = task;
  }

  Future<void> _loadCredentialsInternal() async {
    if (!_credentialsLoaded) {
      if (_lanServer == null) {
        _lanSyncEnabled =
            await AppPreferences.getBool(_lanSyncEnabledKey) ?? false;
      }
      final raw = await AppPreferences.getString(_remoteSourcesPrefKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            final loadedIds = <String>{for (final s in _sources) s.id};
            for (final item in decoded.whereType<Map<Object?, Object?>>()) {
              final source = RemoteMediaSource.fromJson(
                Map<String, Object?>.from(item),
              );
              if (source.id.isNotEmpty &&
                  source.baseUrl.isNotEmpty &&
                  loadedIds.add(source.id)) {
                _sources.add(source);
              }
            }
            _refreshSourcesView();
          }
        } on Object catch (error, stack) {
          AppLogService.warning(
            'remote_media_sources_decode_failed',
            error: error,
            stackTrace: stack,
          );
        }
      }
    }

    final sourcesNeedingSecrets = [
      for (final source in _sources)
        if (source.secretConfigured && !_secretsBySourceId.containsKey(source.id))
          source,
    ];
    if (sourcesNeedingSecrets.isNotEmpty) {
      final results = await Future.wait<({String? value, bool failed})>([
        for (final source in sourcesNeedingSecrets)
          _readSecret(_remoteSourceSecretKey(source.id))
              .then<({String? value, bool failed})>(
                (value) => (value: value, failed: false),
              )
              .catchError((Object error, StackTrace stack) {
                AppLogService.warning(
                  'remote_media_source_secret_read_failed id=${source.id}',
                  error: error,
                  stackTrace: stack,
                );
                return (value: null, failed: true);
              }),
      ]);
      for (var i = 0; i < sourcesNeedingSecrets.length; i++) {
        final sourceId = sourcesNeedingSecrets[i].id;
        final result = results[i];
        if (result.failed) {
          _secretReadFailedSourceIds.add(sourceId);
        } else {
          _secretReadFailedSourceIds.remove(sourceId);
          final secret = result.value;
          if (secret != null && secret.isNotEmpty) {
            _secretsBySourceId[sourceId] = secret;
          }
        }
      }
    }
    _syncHeaderRules();
    _credentialsLoaded = true;
  }

  Future<void> initialize() {
    if (_initialized) return Future<void>.value();
    final existing = _initFuture;
    if (existing != null) return existing;
    late final Future<void> task;
    task = _initializeInternal().onError((error, stackTrace) {
      if (identical(_initFuture, task)) _initFuture = null;
      Error.throwWithStackTrace(error!, stackTrace);
    });
    return _initFuture = task;
  }

  Future<void> _initializeInternal() async {
    if (_initialized) return;
    await ensureCredentialsLoaded();
    await _lanServer?.initialize();
    for (final source in _sources) {
      await _loadCachedWorksFromDisk(source.id);
    }
    _syncHeaderRules();
    _initialized = true;
    notifyListeners();
    if (_sources.isNotEmpty) {
      unawaited(probeAllSourcesConnection());
      _schedulePeers(immediate: true);
    }
  }

  Future<bool> probeSourceConnection(
    String sourceId, {
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    await initialize();
    final existing = _inFlightProbes[sourceId];
    if (existing != null) return existing;
    final source = sourceById(sourceId);
    if (source == null) return false;
    final lastSuccess = _successfulProbes[sourceId];
    if (lastSuccess != null &&
        _clock().difference(lastSuccess) < const Duration(seconds: 5)) {
      return true;
    }
    final future = _runSourceProbe(source, timeout);
    _inFlightProbes[sourceId] = future;
    try {
      final ok = await future;
      if (identical(_inFlightProbes[sourceId], future) &&
          sourceById(sourceId) != null) {
        final previous = _reachabilityBySourceId[sourceId];
        _reachabilityBySourceId[sourceId] = ok;
        if (ok) _successfulProbes[sourceId] = _clock();
        if (previous != ok) notifyListeners();
        if (ok && previous == false && _pairKey(source) != null) {
          unawaited(_restoreConnectedPeer(sourceId));
        }
      }
      return ok;
    } finally {
      if (identical(_inFlightProbes[sourceId], future)) {
        unawaited(_inFlightProbes.remove(sourceId));
      }
    }
  }

  bool isPaired(RemoteMediaSource source) => _pairKey(source) != null;

  Iterable<RemoteLibraryWork> get connectedLanWorks sync* {
    for (final source in sources) {
      if (source.isLan && canEnterSource(source.id)) {
        yield* worksFor(source.id);
      }
    }
  }

  Future<void> checkPairedDevices({bool sync = false}) =>
      _peerCheck ??= _checkPeers(sync).whenComplete(() {
        _peerCheck = null;
      });

  Future<void> checkLanCatalogs({bool refresh = false}) async {
    await initialize();
    if (_disposed) return;
    await Future.wait(
      sources.where((s) => s.isLan).map((source) async {
        final id = source.id;
        final connected = canEnterSource(id);
        if (!await probeSourceConnection(id) || _disposed) return;
        if (refresh || !connected || !hasLoadedCatalog(id)) {
          try {
            await refreshSource(id);
          } on Object {
            // refreshSource records the failure and marks the source offline.
          }
        }
      }),
    );
  }

  Future<void> probeAllSourcesConnection({
    Duration timeout = const Duration(milliseconds: 2500),
  }) async {
    await initialize();
    if (_sources.isEmpty) return;
    await Future.wait<bool>(
      _sources
          .toList(growable: false)
          .map((s) => probeSourceConnection(s.id, timeout: timeout)),
    );
  }

  WebDavClient _createWebDavClient(RemoteMediaSource source) =>
      source.allowInsecureTls &&
          identical(_webDavClientFactory, _defaultWebDavFactory)
      ? WebDavClient(
          baseUri: Uri.parse(source.baseUrl),
          username: source.username,
          password: _secretsBySourceId[source.id],
          allowInsecureTls: true,
        )
      : _webDavClientFactory(
          baseUri: Uri.parse(source.baseUrl),
          username: source.username,
          password: _secretsBySourceId[source.id],
        );

  Future<T> _withWebDavClient<T>(
    RemoteMediaSource source,
    Future<T> Function(WebDavClient client) action, {
    bool forceClose = false,
  }) async {
    final client = _createWebDavClient(source);
    try {
      return await action(client);
    } finally {
      client.close(force: forceClose);
    }
  }

  Future<bool> _runSourceProbe(
    RemoteMediaSource source,
    Duration timeout,
  ) async {
    try {
      if (source.isLan) {
        final key = _pairKey(source);
        if (key != null) {
          final info = await _probeLanServerInfo(
            Uri.parse(source.baseUrl),
            key: key,
            expectedId: source.lanServerId,
          ).timeout(timeout);
          if (info == null ||
              (info.authRequired && _lanToken(source) == null)) {
            return false;
          }
          await _updatePeerPermissions(source, info);
          return true;
        }
        final status = await _probeLanAccess(
          Uri.parse(source.baseUrl),
          _lanToken(source),
          timeout,
        );
        return status >= 200 && status < 300;
      }
      return await _withWebDavClient(source, (client) async {
        await client.testConnection().timeout(timeout);
        return true;
      }, forceClose: true);
    } on Object {
      return false;
    }
  }

  Future<int> _probeLanAccess(
    Uri baseUri,
    String? secret,
    Duration timeout,
  ) async {
    final client = _httpClientFactory()..connectionTimeout = timeout;
    final uri = _resolveLanPath(baseUri, '/api/v1/works');
    Future<int> probe(String method) async {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      if (secret != null && secret.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${secret.trim()}',
        );
      }
      final response = await request.close();
      await response.listen(null).cancel();
      return response.statusCode;
    }

    try {
      return await (() async {
        final status = await probe('HEAD');
        // Older LAN servers only support GET. Cancel after reading the status.
        if (status == HttpStatus.notFound ||
            status == HttpStatus.methodNotAllowed ||
            status == HttpStatus.notImplemented) {
          return probe('GET');
        }
        return status;
      })().timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }

  void selectSource(String? sourceId) {
    if (sourceId != null && sourceById(sourceId) == null) return;
    if (_selectedSourceId == sourceId) return;
    _selectedSourceId = sourceId;
    notifyListeners();
  }

  Future<void> testConnection({
    required RemoteMediaSourceType type,
    required String baseUrl,
    String username = '',
    String? secret,
    String? existingSourceId,
    bool allowInsecureTls = false,
  }) async {
    await initialize();
    final effectiveSecret = (secret != null && secret.isNotEmpty)
        ? secret
        : (existingSourceId == null ? null : _credentialFor(existingSourceId));
    final baseUri = _normalizeSourceBaseUri(baseUrl, type);

    if (type == RemoteMediaSourceType.webDav) {
      final client =
          allowInsecureTls &&
              identical(_webDavClientFactory, _defaultWebDavFactory)
          ? WebDavClient(
              baseUri: baseUri,
              username: username.trim(),
              password: effectiveSecret,
              allowInsecureTls: true,
            )
          : _webDavClientFactory(
              baseUri: baseUri,
              username: username.trim(),
              password: effectiveSecret,
            );
      try {
        await client.testConnection();
      } finally {
        client.close();
      }
      return;
    }

    final existing = existingSourceId == null
        ? null
        : sourceById(existingSourceId);
    if (existing != null &&
        (secret == null || secret.isEmpty) &&
        _pairKey(existing) != null) {
      final info = await _probeLanServerInfo(
        baseUri,
        key: _pairKey(existing),
        expectedId: existing.lanServerId,
      );
      if (info == null) throw const HttpException('lan_pair_failed');
    }
    final status = await _probeLanAccess(
      baseUri,
      effectiveSecret,
      const Duration(seconds: 12),
    );
    if (status == HttpStatus.unauthorized || status == HttpStatus.forbidden) {
      throw const HttpException('remote_source_unauthorized');
    }
    if (status < 200 || status >= 300) {
      throw HttpException('remote_source_http_$status');
    }
  }

  Future<List<LanDiscoveredServer>> discoverLanSources({
    Future<List<LanDiscoveredServer>> Function() discover =
        LanDiscoveryClient.discover,
  }) async {
    await ensureCredentialsLoaded();
    final found = await discover();
    final localId = _localLanServerId?.call();
    final seen = <String>{
      if (localId != null && localId.isNotEmpty) localId,
      for (final source in _sources) ?source.lanServerId,
    };
    final addedEndpoints = {
      for (final source in _sources)
        if (source.isLan)
          if (Uri.tryParse(source.baseUrl) case final uri?)
            _sourceEndpoint(uri),
    };
    return [
      for (final server in found)
        if (!addedEndpoints.contains(
              _sourceEndpoint(Uri.parse(server.baseUrl)),
            ) &&
            seen.add(server.serverId))
          server,
    ];
  }

  Future<RemoteMediaSource> addOrUpdateSource({
    String? id,
    required RemoteMediaSourceType type,
    required String name,
    required String baseUrl,
    String username = '',
    String? secret,
    bool clearSecret = false,
    bool? allowInsecureTls,
    List<String>? extraRootPaths,
  }) async {
    await initialize();
    final baseUri = _normalizeSourceBaseUri(baseUrl, type);
    return _queueSourceMutation(
      () => _saveSource(
        id: id,
        type: type,
        name: name,
        baseUri: baseUri,
        username: username.trim(),
        secret: secret,
        clearSecret: clearSecret,
        allowInsecureTls: allowInsecureTls,
        extraRootPaths: extraRootPaths,
      ),
    );
  }

  Future<T> _queueSourceMutation<T>(Future<T> Function() save) async {
    final previousSave = _sourceMutationTail;
    final finished = Completer<void>();
    _sourceMutationTail = finished.future;
    await previousSave;
    try {
      if (_disposed) throw StateError('Remote library closed');
      return await save();
    } finally {
      // Keep the temporary proof available until both secure writes finish.
      _lanServer?.pairing.pending.clear();
      finished.complete();
    }
  }

  Future<RemoteMediaSource> _saveSource({
    required String? id,
    required RemoteMediaSourceType type,
    required String name,
    required Uri baseUri,
    required String username,
    required String? secret,
    required bool clearSecret,
    bool? allowInsecureTls,
    List<String>? extraRootPaths,
    _LanInfo? verifiedPeer,
    _LanInfo? pairingCandidate,
  }) async {
    final sourceId = (id != null && id.isNotEmpty) ? id : _generateId();
    final original = sourceById(sourceId);
    bool isCurrent() =>
        !_disposed &&
        !_removedSourceIds.contains(sourceId) &&
        !_pendingSourceRemovals.contains(sourceId) &&
        sourceById(sourceId)?.createdAtMs == original?.createdAtMs;
    if (!isCurrent()) throw StateError('Source removed');
    final endpoint = _sourceEndpoint(baseUri);
    final matchingType = _sources
        .where((source) => source.id != sourceId && source.type == type)
        .toList(growable: false);
    if (matchingType.any(
      (source) =>
          _hasSourceEndpoint(source, endpoint) &&
          (source.isLan || source.username.trim() == username),
    )) {
      throw RemoteMediaSourceConflict.duplicate;
    }

    final info =
        verifiedPeer ??
        pairingCandidate ??
        (type == RemoteMediaSourceType.windowsLan
            ? await _probeLanServerInfo(baseUri)
            : null);
    final serverId = info?.serverId;
    if (serverId != null) {
      if (serverId == _localLanServerId?.call()) {
        throw RemoteMediaSourceConflict.localServer;
      }
      if (matchingType.any((source) => source.lanServerId == serverId)) {
        throw RemoteMediaSourceConflict.duplicate;
      }
      // Older saved sources may only have an address until they are reached.
      final legacyServers = await Future.wait([
        for (final source in matchingType)
          if (source.lanServerId == null)
            if (Uri.tryParse(source.baseUrl) case final uri?)
              _probeLanServerInfo(uri),
      ]);
      if (legacyServers.any((server) => server?.serverId == serverId)) {
        throw RemoteMediaSourceConflict.duplicate;
      }
    }

    final previousSecret = _secretsBySourceId[sourceId];
    final pin = (secret ?? previousSecret)?.trim();
    final oldSource = sourceById(sourceId);
    if (verifiedPeer == null &&
        !clearSecret &&
        secret == null &&
        oldSource != null &&
        _pairKey(oldSource) != null &&
        (!_hasSourceEndpoint(oldSource, endpoint) ||
            serverId != oldSource.lanServerId)) {
      final proof = await _probeLanServerInfo(
        baseUri,
        key: _pairKey(oldSource),
        expectedId: oldSource.lanServerId,
      );
      if (proof == null) throw const HttpException('lan_pair_failed');
    }
    if (verifiedPeer == null &&
        !clearSecret &&
        info?.pairing == true &&
        serverId != null &&
        _lanServer?.isRunning == true &&
        (secret != null || oldSource == null || _pairKey(oldSource) == null)) {
      if (pin != null && RegExp(r'^[0-9]{6}$').hasMatch(pin)) {
        secret = await _pairWith(baseUri, serverId, pin);
      } else if (pin == null &&
          info!.openPairing &&
          !_lanServer!.settings.requireAccessCode) {
        secret = await _pairWith(baseUri, serverId, null);
      } else if (info!.authRequired || pin != null) {
        throw const HttpException('remote_source_unauthorized');
      }
    }
    if (!isCurrent()) throw StateError('Source changed during pairing');
    final secretReadUnresolved = _secretReadFailedSourceIds.contains(sourceId);
    final String? effectiveSecret;
    var secretWritten = false;
    if (clearSecret) {
      effectiveSecret = null;
      await _writeSecret(_remoteSourceSecretKey(sourceId), null);
      secretWritten = true;
      _secretReadFailedSourceIds.remove(sourceId);
    } else if (secret != null && secret.isNotEmpty) {
      effectiveSecret = secret.trim();
      await _writeSecret(_remoteSourceSecretKey(sourceId), effectiveSecret);
      secretWritten = true;
      _secretReadFailedSourceIds.remove(sourceId);
    } else {
      effectiveSecret = previousSecret;
    }

    if (!isCurrent()) {
      if (secretWritten) {
        await _writeSecret(_remoteSourceSecretKey(sourceId), previousSecret);
        if (secretReadUnresolved) _secretReadFailedSourceIds.add(sourceId);
      }
      throw StateError('Source changed during credential update');
    }
    final existingIndex = _sources.indexWhere((s) => s.id == sourceId);
    final existing = existingIndex >= 0 ? _sources[existingIndex] : null;
    final preserveUnreadableSecret =
        !clearSecret &&
        (secret == null || secret.isEmpty) &&
        secretReadUnresolved &&
        (existing?.secretConfigured ?? false);
    final sameEndpoint =
        existing != null && _hasSourceEndpoint(existing, endpoint);
    final saved = RemoteMediaSource(
      id: sourceId,
      type: type,
      name: name.trim().isNotEmpty ? name.trim() : baseUri.host,
      baseUrl: baseUri.toString(),
      username: username,
      lanServerId: serverId ?? (sameEndpoint ? existing.lanServerId : null),
      secretConfigured:
          preserveUnreadableSecret ||
          (effectiveSecret != null && effectiveSecret.isNotEmpty),
      allowSync: type == RemoteMediaSourceType.webDav
          ? sameEndpoint &&
                existing.isWebDav &&
                existing.username == username &&
                existing.allowSync
          : info?.allowSync ??
                (sameEndpoint && existing.isLan && existing.allowSync),
      allowEdit: info?.allowEdit ?? existing?.allowEdit ?? true,
      allowMetadataEdit:
          info?.allowMetadataEdit ??
          (sameEndpoint && existing.allowMetadataEdit),
      allowInsecureTls: type == RemoteMediaSourceType.webDav
          ? (allowInsecureTls ?? existing?.allowInsecureTls ?? false)
          : false,
      extraRootPaths: type == RemoteMediaSourceType.webDav
          ? (extraRootPaths ?? existing?.extraRootPaths ?? const <String>[])
          : const <String>[],
      pinnedWorkIds: existing?.pinnedWorkIds ?? const <String>[],
      excludedWorkIds: existing?.excludedWorkIds ?? const <String>[],
      createdAtMs:
          existing?.createdAtMs ?? DateTime.now().millisecondsSinceEpoch,
    );

    if (effectiveSecret == null) {
      _secretsBySourceId.remove(sourceId);
    } else {
      _secretsBySourceId[sourceId] = effectiveSecret;
    }
    _successfulProbes.remove(sourceId);
    unawaited(_inFlightProbes.remove(sourceId));

    final connectionChanged =
        existing != null &&
        (existing.type != saved.type ||
            existing.baseUrl != saved.baseUrl ||
            existing.username != saved.username ||
            existing.allowInsecureTls != saved.allowInsecureTls ||
            !listEquals(existing.extraRootPaths, saved.extraRootPaths) ||
            previousSecret != effectiveSecret);
    if (existingIndex >= 0) {
      _sources[existingIndex] = saved;
    } else {
      _sources.add(saved);
    }
    if (!await _persistSources()) {
      if (existing == null) {
        _sources.remove(saved);
      } else {
        _sources[existingIndex] = existing;
      }
      if (previousSecret == null) {
        _secretsBySourceId.remove(sourceId);
      } else {
        _secretsBySourceId[sourceId] = previousSecret;
      }
      if (secretWritten && (!secretReadUnresolved || previousSecret != null)) {
        await _writeSecret(_remoteSourceSecretKey(sourceId), previousSecret);
      } else if (secretReadUnresolved) {
        _secretReadFailedSourceIds.add(sourceId);
      }
      throw StateError('Could not save remote media sources');
    }
    final cacheDeletion = connectionChanged
        ? _invalidateCatalog(sourceId)
        : null;
    _refreshSourcesView();
    if (cacheDeletion != null) await cacheDeletion;
    _syncHeaderRules();
    notifyListeners();
    _schedulePeers();
    if (verifiedPeer == null &&
        saved.isLan &&
        LanPairing.keyOf(effectiveSecret) != null) {
      unawaited(_syncConnectedPeer(saved));
    }
    // Saving display settings does not invalidate an already loaded catalog.
    // A loose-file root derives its title from the source name.
    final catalog = worksFor(sourceId);
    if (saved.isWebDav &&
        !connectionChanged &&
        catalog.isNotEmpty &&
        errorFor(sourceId) == null &&
        !(catalog.length == 1 &&
            catalog.single.directoryUri == saved.baseUrl)) {
      unawaited(probeSourceConnection(sourceId));
      return saved;
    }
    unawaited(
      refreshSource(saved.id).catchError((_) => const <RemoteLibraryWork>[]),
    );
    return saved;
  }

  bool stageSourceRemoval(String sourceId) {
    if (sourceById(sourceId) == null) return false;
    _pendingSourceRemovals.add(sourceId);
    _refreshSourcesView();
    notifyListeners();
    return true;
  }

  void cancelSourceRemoval(String sourceId) {
    if (!_pendingSourceRemovals.remove(sourceId)) return;
    _refreshSourcesView();
    notifyListeners();
  }

  Future<void> removeSource(String sourceId) async {
    await initialize();
    await _queueSourceMutation(() => _removeSource(sourceId));
  }

  Future<void> _removeSource(String sourceId) async {
    final index = _sources.indexWhere((source) => source.id == sourceId);
    if (index < 0) return;
    final source = _sources.removeAt(index);
    _refreshSourcesView();
    try {
      if (!await _persistSources()) {
        throw StateError('Could not save remote media sources');
      }
      await _writeSecret(_remoteSourceSecretKey(sourceId), null);
    } catch (_) {
      _sources.insert(min(index, _sources.length), source);
      _refreshSourcesView();
      await _persistSources();
      rethrow;
    }
    _removedSourceIds.add(sourceId);
    _pendingSourceRemovals.remove(sourceId);
    _secretsBySourceId.remove(sourceId);
    _secretReadFailedSourceIds.remove(sourceId);
    _schedulePeers();
    _successfulProbes.remove(sourceId);
    unawaited(_inFlightProbes.remove(sourceId));
    final cacheDeletion = _invalidateCatalog(sourceId);
    if (_selectedSourceId == sourceId) {
      _selectedSourceId = null;
    }
    await cacheDeletion;
    _syncHeaderRules();
    notifyListeners();
  }

  Future<void> _invalidateCatalog(String sourceId) {
    unawaited(_inFlightRefreshes.remove(sourceId));
    _webDavCatalogClients.remove(sourceId)?.close(force: true);
    _webDavSidecars.remove(sourceId);
    _catalogRevisions.remove(sourceId);
    _pinRevisions.remove(sourceId);
    _worksBySourceId.remove(sourceId);
    _loadingBySourceId.remove(sourceId);
    _errorBySourceId.remove(sourceId);
    _reachabilityBySourceId.remove(sourceId);
    _invalidateWorkDirectoriesForSource(sourceId);
    return _queueCatalogCacheChange(sourceId, (file) async {
      if (await file.exists()) await file.delete();
    });
  }

  Future<List<RemoteLibraryWork>> refreshSource(String sourceId) async {
    await initialize();
    final existing = _inFlightRefreshes[sourceId];
    if (existing != null) return existing;
    final source = sourceById(sourceId);
    if (source == null) return const <RemoteLibraryWork>[];
    final result = Completer<List<RemoteLibraryWork>>();
    final future = result.future;
    _inFlightRefreshes[sourceId] = future;
    bool isCurrent() =>
        !_disposed && identical(_inFlightRefreshes[sourceId], future);
    result.complete(_runRefreshSource(source, isCurrent));
    try {
      return await future;
    } finally {
      if (identical(_inFlightRefreshes[sourceId], future)) {
        unawaited(_inFlightRefreshes.remove(sourceId));
      }
    }
  }

  Future<List<RemoteLibraryWork>> _runRefreshSource(
    RemoteMediaSource source,
    bool Function() isCurrent,
  ) async {
    final sourceId = source.id;
    _loadingBySourceId[sourceId] = true;
    _errorBySourceId.remove(sourceId);
    notifyListeners();

    try {
      final original = _worksBySourceId[sourceId];
      final revision = _catalogRevisions[sourceId];
      final pinRevision = _pinRevisions[sourceId];
      List<RemoteLibraryWork> works;
      List<RemoteLibraryWork>? provisional;
      if (source.isLan) {
        works = await _fetchLanWorks(source, isCurrent);
      } else {
        final client = _createWebDavClient(source);
        _webDavCatalogClients[sourceId] = client;
        Timer? progressNotifyTimer;
        var hasPendingNotify = false;
        void scheduleProgressNotify() {
          hasPendingNotify = true;
          progressNotifyTimer ??= Timer(
            const Duration(milliseconds: 180),
            () {
              progressNotifyTimer = null;
              if (!hasPendingNotify || !isCurrent()) return;
              hasPendingNotify = false;
              notifyListeners();
            },
          );
        }

        try {
          works = await _webDavAdapter.fetchWorks(
            source: source,
            client: client,
            cachedWorks: worksFor(sourceId),
            sidecars: _webDavSidecars.putIfAbsent(sourceId, () => {}),
            indexedAtMs: _clock().millisecondsSinceEpoch,
            isActive: isCurrent,
            onDirectory: (directory) {
              if (!isCurrent()) return;
              final latestSource = sourceById(sourceId);
              if (latestSource == null) return;
              provisional = directory;
              final current = worksFor(sourceId);
              final merged = _mergeCatalog(
                latestSource,
                directory,
                baseline: original ?? const [],
                current: current,
              );
              if (!_worksBySourceId.containsKey(sourceId) ||
                  !_sameWorks(current, merged)) {
                _worksBySourceId[sourceId] = merged;
                _reachabilityBySourceId[sourceId] = true;
                scheduleProgressNotify();
              }
            },
          );
          if (!isCurrent()) return worksFor(sourceId);
        } finally {
          progressNotifyTimer?.cancel();
          if (hasPendingNotify && isCurrent()) {
            hasPendingNotify = false;
            notifyListeners();
          }
          if (identical(_webDavCatalogClients[sourceId], client)) {
            _webDavCatalogClients.remove(sourceId);
          }
          client.close();
        }
      }
      if (!isCurrent()) return worksFor(sourceId);
      final fetched = works;
      works = await _overlayLocalSyncWorkStates(works);
      if (!isCurrent()) return worksFor(sourceId);
      final current = worksFor(sourceId);
      if (source.isLan && revision != _catalogRevisions[sourceId]) {
        final latest = sourceById(sourceId);
        if (latest == null) return current;
        works = _mergeCatalog(
          latest,
          works,
          baseline: original ?? const [],
          current: current,
          beforeOverlay: fetched,
          useSourcePins: pinRevision != _pinRevisions[sourceId],
        );
      } else if (provisional case final directory?) {
        final latestSource = sourceById(sourceId);
        if (latestSource == null) return current;
        works = _mergeCatalog(
          latestSource,
          works,
          baseline: directory,
          current: current,
          beforeOverlay: fetched,
        );
      }
      if (!_worksBySourceId.containsKey(sourceId) ||
          !_sameWorks(current, works)) {
        _worksBySourceId[sourceId] = works;
      }
      _reachabilityBySourceId[sourceId] = true;
      _successfulProbes[sourceId] = _clock();
      _invalidateWorkDirectoriesForSource(sourceId, idleOnly: true);
      if (!identical(original, _worksBySourceId[sourceId])) {
        await _saveCachedWorksToDisk(sourceId, worksFor(sourceId));
      }
      return worksFor(sourceId);
    } catch (error, stack) {
      if (!isCurrent()) return worksFor(sourceId);
      _errorBySourceId[sourceId] = error;
      _reachabilityBySourceId[sourceId] = false;
      _successfulProbes.remove(sourceId);
      AppLogService.warning(
        'remote_source_refresh_failed',
        error: error,
        stackTrace: stack,
      );
      rethrow;
    } finally {
      if (isCurrent()) {
        _loadingBySourceId[sourceId] = false;
        notifyListeners();
      }
    }
  }

  static List<RemoteLibraryWork> _mergeCatalog(
    RemoteMediaSource source,
    List<RemoteLibraryWork> incoming, {
    required List<RemoteLibraryWork> baseline,
    required List<RemoteLibraryWork> current,
    List<RemoteLibraryWork>? beforeOverlay,
    bool useSourcePins = true,
  }) {
    final before = {for (final work in baseline) work.workId: work};
    final latest = identical(baseline, current)
        ? before
        : {for (final work in current) work.workId: work};
    final pinned = source.pinnedWorkIds.toSet();
    final excluded = source.excludedWorkIds.toSet();
    final merged = <String, RemoteLibraryWork>{};
    // The adapter already orders both snapshots. Only a local title edit,
    // duplicate replacement or concurrent insertion can change that order.
    var reorder = false;
    for (final (index, work) in incoming.indexed) {
      final id = work.workId;
      if (excluded.contains(id)) continue;
      final previous = before[id];
      final local = latest[id];
      // A concurrent folder rename removes the old ID and creates a new one.
      if (previous != null && local == null) continue;
      final resolved = _mergeCatalogWork(
        work,
        previous,
        local,
        useSourcePins ? pinned.contains(id) : work.isPinned,
      );
      if (resolved.title != (beforeOverlay ?? incoming)[index].title ||
          merged.containsKey(id)) {
        reorder = true;
      }
      merged[id] = resolved;
    }
    if (!identical(before, latest)) {
      for (final local in current) {
        final id = local.workId;
        if (!excluded.contains(id) &&
            !before.containsKey(id) &&
            !merged.containsKey(id)) {
          merged[id] = local;
          reorder = true;
        }
      }
    }
    final result = merged.values.toList();
    if (reorder) result.sort((a, b) => compareNatural(a.title, b.title));
    return result;
  }

  static RemoteLibraryWork _mergeCatalogWork(
    RemoteLibraryWork incoming,
    RemoteLibraryWork? baseline,
    RemoteLibraryWork? local,
    bool isPinned,
  ) {
    var work = incoming;
    if (local != null) {
      // The sidecar read can finish after a local edit. Compare each version
      // independently so a review, pin, or discovery keeps hydrated details.
      if (local.detailUpdatedAtMs != baseline?.detailUpdatedAtMs &&
          local.detailUpdatedAtMs >= work.detailUpdatedAtMs &&
          local.detailUpdatedAtMs > 0) {
        work = work.copyWith(
          rjCode: local.rjCode,
          title: local.title,
          circleName: local.circleName,
          voiceActors: local.voiceActors,
          tags: local.tags,
          releaseDateMs: local.releaseDateMs,
          durationMs: local.durationMs,
          salesCount: local.salesCount,
          rating: local.rating,
          coverUrl: local.coverUrl,
          detailUpdatedAtMs: local.detailUpdatedAtMs,
          updatedAtMs: max(work.updatedAtMs, local.updatedAtMs),
        );
      }
      if (local.reviewUpdatedAtMs != baseline?.reviewUpdatedAtMs &&
          local.reviewUpdatedAtMs >= work.reviewUpdatedAtMs &&
          local.reviewUpdatedAtMs > 0) {
        work = work.copyWith(
          listenStatus: local.listenStatus,
          userRating: local.userRating,
          reviewText: local.reviewText,
          hasReviewNote: local.hasReviewNote,
          reviewUpdatedAtMs: local.reviewUpdatedAtMs,
        );
      }
    }
    final coverUrl = work.coverUrl ?? local?.coverUrl;
    final hasSubtitle = work.hasSubtitle || local?.hasSubtitle == true;
    if (work.isPinned == isPinned &&
        work.coverUrl == coverUrl &&
        work.hasSubtitle == hasSubtitle) {
      return work;
    }
    return work.copyWith(
      isPinned: isPinned,
      coverUrl: coverUrl,
      hasSubtitle: hasSubtitle,
    );
  }

  static bool _sameWorks(
    List<RemoteLibraryWork> left,
    List<RemoteLibraryWork> right,
  ) {
    if (identical(left, right)) return true;
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!left[index].hasSameContent(right[index])) return false;
    }
    return true;
  }

  void _invalidateWorkDirectoriesForSource(
    String sourceId, {
    bool idleOnly = false,
  }) {
    _workDirectories.removeWhere((key, directories) {
      if (!key.startsWith('$sourceId::')) return false;
      if (idleOnly && directories.isLoading) {
        return false;
      }
      directories.close();
      return true;
    });
  }

  (RemoteMediaSource, RemoteLibraryWork, _RemoteWorkDirectories)
  _prepareWorkDirectories(RemoteLibraryWork work, {bool forceRefresh = false}) {
    final source = sourceById(work.sourceId);
    if (source == null || _disposed) {
      throw StateError('Remote media source ${work.sourceId} does not exist');
    }
    final known = workByUniqueKey(work.uniqueKey);
    final current = known ?? work;
    if (source.excludedWorkIds.contains(current.workId)) {
      throw StateError('Remote work has been removed');
    }
    final cached = _workDirectories[current.uniqueKey];
    if (cached?.uri != current.directoryUri ||
        (forceRefresh && cached?.isLoading != true)) {
      _workDirectories.remove(current.uniqueKey)?.close();
    }
    final cache = _workDirectories.putIfAbsent(
      current.uniqueKey,
      () => _RemoteWorkDirectories(current.directoryUri),
    );
    cache.seenInCatalog |= known != null;
    return (source, current, cache);
  }

  void _requireCurrentWork(
    RemoteLibraryWork work,
    _RemoteWorkDirectories cache,
  ) {
    final latest = workByUniqueKey(work.uniqueKey);
    if (_disposed ||
        !identical(_workDirectories[work.uniqueKey], cache) ||
        sourceById(work.sourceId)?.excludedWorkIds.contains(work.workId) !=
            false ||
        (latest == null && cache.seenInCatalog) ||
        (latest != null && latest.directoryUri != work.directoryUri)) {
      throw StateError('Remote work changed while loading its files');
    }
  }

  Future<List<RemoteMediaFile>> loadWebDavWorkDirectory(
    RemoteLibraryWork work,
    String path, {
    bool forceRefresh = false,
  }) async {
    await initialize();
    final (source, current, cache) = _prepareWorkDirectories(
      work,
      forceRefresh: forceRefresh,
    );
    if (!source.isWebDav) throw StateError('Not a WebDAV media source');
    final directory = await _loadWebDavDirectory(source, current, cache, path);
    _requireCurrentWork(current, cache);
    if (_updateCachedWorkMetadata(
      current,
      coverUrl: path.isEmpty ? directory.discoveredCoverUrl : null,
      hasSubtitle: directory.hasSubtitle,
    )) {
      notifyListeners();
    }
    return directory.entries;
  }

  Future<WebDavWorkDirectory> _loadWebDavDirectory(
    RemoteMediaSource source,
    RemoteLibraryWork work,
    _RemoteWorkDirectories cache,
    String path,
  ) async {
    _requireCurrentWork(work, cache);
    final cached = cache.directories[path];
    if (cached != null) return cached;
    final pending = cache.pendingDirectories[path];
    if (pending != null) return pending;
    final client = _createWebDavClient(source);
    cache.clients.add(client);
    final operation = _webDavAdapter
        .fetchWorkDirectory(work: work, client: client, relativePath: path)
        .then((directory) {
          _requireCurrentWork(work, cache);
          cache.directories[path] = directory;
          return directory;
        })
        .whenComplete(() {
          cache.pendingDirectories.remove(path);
          if (cache.clients.remove(client)) client.close();
        });
    cache.pendingDirectories[path] = operation;
    return operation;
  }

  Future<List<RemoteMediaFile>> ensureWorkTree(
    RemoteLibraryWork work, {
    bool forceRefresh = false,
  }) async {
    await initialize();
    final (source, current, cache) = _prepareWorkDirectories(
      work,
      forceRefresh: forceRefresh,
    );
    final cached = cache.tree;
    if (cached != null) return cached;
    final pending = cache.pendingTree;
    if (pending != null) return pending;
    return cache.pendingTree = _loadCompleteWorkTree(
      source,
      current,
      cache,
    ).whenComplete(() => cache.pendingTree = null);
  }

  Future<List<RemoteMediaFile>> _loadCompleteWorkTree(
    RemoteMediaSource source,
    RemoteLibraryWork work,
    _RemoteWorkDirectories cache,
  ) async {
    if (source.isLan) {
      final tree = await _fetchLanWorkTree(source, work);
      _requireCurrentWork(work, cache);
      return cache.tree = tree;
    }
    final loaded = await _webDavAdapter.fetchWorkTree(
      (path) => _loadWebDavDirectory(source, work, cache, path),
    );
    _requireCurrentWork(work, cache);
    final tree = cache.tree = loaded.entries;
    if (_updateCachedWorkMetadata(
      work,
      coverUrl: loaded.discoveredCoverUrl,
      hasSubtitle: loaded.hasSubtitle,
    )) {
      notifyListeners();
    }
    return tree;
  }

  bool _lanSyncEnabled = false;
  bool get lanSyncEnabled => _lanServer?.settings.allowSync ?? _lanSyncEnabled;

  bool canCollectRemoteWork(RemoteLibraryWork work) {
    final source = sourceById(work.sourceId);
    if (source == null || !canEnterSource(source.id)) return false;
    if (source.isWebDav) return true;
    return source.isLan &&
        source.allowSync &&
        lanSyncEnabled &&
        work.collectionId?.startsWith('local:') == true;
  }

  void scheduleCollectionSync() {
    _collectionSyncTimer?.cancel();
    if (_disposed || !lanSyncEnabled) return;
    _collectionSyncTimer = Timer(const Duration(milliseconds: 300), () {
      for (final source in sources) {
        if (source.isLan && source.allowSync && canEnterSource(source.id)) {
          unawaited(_syncCollectionChange(source));
        }
      }
    });
  }

  Future<void> _syncCollectionChange(RemoteMediaSource source) async {
    try {
      // An exchange already in flight may have taken its snapshot before the edit.
      await _syncExchanges[source.id];
      if (_disposed ||
          !lanSyncEnabled ||
          !canEnterSource(source.id) ||
          sourceById(source.id)?.baseUrl != source.baseUrl) {
        return;
      }
      await syncWithLanSource(source.id);
    } on Object catch (error) {
      AppLogService.warning('lan_collection_sync_failed', error: error);
    }
  }

  Future<void> setLanSyncEnabled(bool enabled) async {
    await ensureCredentialsLoaded();
    if (_lanServer case final server?) {
      await server.initialize();
      await server.updateSettings(server.settings.copyWith(allowSync: enabled));
      return;
    }
    if (!await AppPreferences.setBool(_lanSyncEnabledKey, enabled)) {
      throw StateError('Failed to save LAN sync preference');
    }
    _lanSyncEnabled = enabled;
    notifyListeners();
  }

  Future<CrossPlatformSyncSummary> syncWithLanSource(String sourceId) async {
    await initialize();
    final source = sourceById(sourceId);
    if (source == null || !source.isLan) {
      throw StateError('Not a LAN media source');
    }
    if (!lanSyncEnabled || !source.allowSync) {
      throw StateError('LAN sync is disabled');
    }
    return _syncExchanges.putIfAbsent(sourceId, () async {
      try {
        final address = Uri.parse(source.baseUrl);
        final key = _pairKey(source);
        if (key != null) {
          final info = await _probeLanServerInfo(
            address,
            key: key,
            expectedId: source.lanServerId,
          );
          if (info == null ||
              !info.allowSync ||
              !lanSyncEnabled ||
              _disposed ||
              sourceById(sourceId)?.baseUrl != source.baseUrl ||
              _pairKey(source) != key) {
            throw StateError('LAN sync peer unavailable');
          }
        }
        return await _syncService.syncWithLanServer(
          serverBaseUri: address,
          sourceId: source.id,
          bearerToken: _lanToken(source),
        );
      } finally {
        unawaited(_syncExchanges.remove(sourceId));
      }
    });
  }

  Future<List<SyncChannelResult>> syncNow() async {
    await ensureCredentialsLoaded();
    await _syncService.initialize();
    if (_disposed) return const [];
    return _syncService.syncNow(
      lanSources: {
        if (lanSyncEnabled)
          for (final source in sources)
            if (source.isLan && source.allowSync)
              source.id: () => syncWithLanSource(source.id),
      },
      webDav: webDavSyncEnabled,
      resolveSources: usesLegacyWebDavSync ? null : _webDavSyncSources,
    );
  }

  Future<CrossPlatformSyncSummary?> syncWithWebDavSources() async {
    await ensureCredentialsLoaded();
    return _syncService.syncWithWebDav(
      resolveSources: usesLegacyWebDavSync ? null : _webDavSyncSources,
    );
  }

  bool get webDavSyncEnabled => _syncService.webDavSettings.autoSyncEnabled;

  bool get usesLegacyWebDavSync =>
      _syncService.webDavSettings.hasLegacyEndpoint &&
      !sources.any((source) => source.isWebDav);

  bool get canEnableWebDavSync =>
      usesLegacyWebDavSync ||
      sources.any((source) => source.isWebDav && source.allowSync);

  Future<void> setWebDavSourceSync(
    RemoteMediaSource source,
    bool enabled,
  ) async {
    await initialize();
    await _queueSourceMutation(() async {
      final current = sourceById(source.id);
      if (current == null ||
          !current.isWebDav ||
          current.baseUrl != source.baseUrl ||
          current.username != source.username) {
        throw StateError('WebDAV source changed');
      }
      if (current.allowSync == enabled) return;
      final index = _sources.indexOf(current);
      final next = current.copyWith(allowSync: enabled);
      _sources[index] = next;
      try {
        if (!await _persistSources()) {
          throw StateError('Could not save WebDAV sync permission');
        }
      } catch (_) {
        if (_sources.contains(next)) _sources[_sources.indexOf(next)] = current;
        rethrow;
      }
      _refreshSourcesView();
      notifyListeners();
    });
    if (enabled && webDavSyncEnabled) {
      unawaited(
        _syncService.maybeAutoSyncInBackground(
          minInterval: Duration.zero,
          resolveSources: usesLegacyWebDavSync ? null : _webDavSyncSources,
        ),
      );
    }
  }

  Future<void> setWebDavSyncEnabled(bool enabled) async {
    await ensureCredentialsLoaded();
    await _syncService.initialize();
    if (enabled && !canEnableWebDavSync) {
      throw StateError('No WebDAV sync source');
    }
    await _syncService.setWebDavSyncEnabled(enabled);
    notifyListeners();
    if (enabled) {
      unawaited(
        _syncService.maybeAutoSyncInBackground(
          minInterval: Duration.zero,
          resolveSources: usesLegacyWebDavSync ? null : _webDavSyncSources,
        ),
      );
    }
  }

  Iterable<WebDavSyncSource> _webDavSyncSources() sync* {
    if (_disposed) return;
    for (final source in sources) {
      if (!source.isWebDav || !source.allowSync) continue;
      final baseUri = Uri.tryParse(source.baseUrl);
      if (baseUri == null || baseUri.host.isEmpty) continue;
      yield (
        id: source.id,
        baseUri: baseUri,
        username: source.username,
        password: _secretsBySourceId[source.id],
        allowInsecureTls: source.allowInsecureTls,
      );
    }
  }

  Future<void> maybeAutoSyncInBackground() async {
    await ensureCredentialsLoaded();
    if (_initialized && !_disposed && sources.any(isPaired)) {
      unawaited(checkPairedDevices(sync: true));
    }
    await _syncService.maybeAutoSyncInBackground(
      resolveSources: usesLegacyWebDavSync ? null : _webDavSyncSources,
    );
  }

  /// Exchanges sync data with the LAN source or configured WebDAV media sources,
  /// then refreshes the selected remote work catalog.
  Future<List<RemoteLibraryWork>> pullRefreshAndSync(
    String sourceId, {
    ValueChanged<CrossPlatformSyncSummary>? onSyncSummary,
    VoidCallback? onSyncFailed,
  }) async {
    await initialize();
    final source = sourceById(sourceId);
    if (source == null) return const <RemoteLibraryWork>[];

    if (source.isLan) {
      if (lanSyncEnabled && source.allowSync) {
        try {
          final summary = await syncWithLanSource(source.id);
          onSyncSummary?.call(summary);
        } on HttpException catch (error) {
          if (error.message.contains('unauthorized')) rethrow;
          onSyncFailed?.call();
          AppLogService.warning('remote_lan_pull_sync_skipped', error: error);
        } on Object catch (error) {
          onSyncFailed?.call();
          AppLogService.warning('remote_lan_pull_sync_failed', error: error);
        }
      }
    } else {
      await _syncService.initialize();
      if (webDavSyncEnabled && source.allowSync) {
        try {
          final summary = await syncWithWebDavSources();
          if (summary != null) onSyncSummary?.call(summary);
        } on Object catch (error) {
          onSyncFailed?.call();
          // Read-only WebDAV shares may forbid MKCOL/PUT; still allow catalog refresh.
          AppLogService.warning(
            'remote_webdav_pull_sync_skipped',
            error: error,
          );
        }
      }
    }

    return refreshSource(source.id);
  }

  /// Triggered in parallel when pulling to refresh the Local Library so progress
  /// and statuses sync silently with configured LAN/WebDAV peers when reachable.
  Future<void> syncAllConfiguredInBackground() async {
    await initialize();
    await _syncService.initialize();
    if (webDavSyncEnabled) {
      try {
        await syncWithWebDavSources();
      } on Object catch (error) {
        AppLogService.warning(
          'local_refresh_webdav_sync_skipped',
          error: error,
        );
      }
    }
    for (final source in _sources) {
      if (!lanSyncEnabled || !source.isLan || !source.allowSync) continue;
      try {
        await syncWithLanSource(source.id);
      } on Object {
        // Offline LAN hosts are expected when away from home Wi-Fi.
      }
    }
  }

  RemoteLibraryWork? workByUniqueKey(String uniqueKey) {
    final sep = uniqueKey.indexOf('::');
    if (sep <= 0) return null;
    final sourceId = uniqueKey.substring(0, sep);
    final workId = uniqueKey.substring(sep + 2);
    final list = _worksBySourceId[sourceId];
    if (list == null) return null;
    for (final w in list) {
      if (w.workId == workId) return w;
    }
    return null;
  }

  RemoteLibraryWork? resolveHistoryWork(MusicTrack track, String? rjCode) {
    final original = resolveWorkForTrack(track);
    final validOriginal = original != null &&
        sourceById(original.sourceId) != null &&
        (rjCode == null ||
            CrossPlatformMediaIdentity.normalizeRjCode(original.rjCode) == rjCode);
    if (rjCode == null) return validOriginal ? original : null;
    if (validOriginal &&
        !isSourceOffline(original.sourceId) &&
        workByUniqueKey(original.uniqueKey) != null) {
      return original;
    }
    RemoteLibraryWork? offline;
    for (final source in sources) {
      for (final work in worksFor(source.id)) {
        if (CrossPlatformMediaIdentity.normalizeRjCode(work.rjCode) != rjCode) {
          continue;
        }
        if (!isSourceOffline(source.id)) return work;
        offline ??= work;
        break;
      }
    }
    return offline ?? (validOriginal ? original : null);
  }

  RemoteLibraryWork? resolveWorkForTrack(MusicTrack track) {
    if (!track.isRemoteSource) return null;
    final meta = track.remoteMetadata;
    var workKey = meta?['workKey']?.toString().trim() ?? '';
    if (workKey.isEmpty && track.groupKey.startsWith('remote-work:')) {
      workKey = track.groupKey.substring('remote-work:'.length);
    }
    var sourceId = meta?['remoteSourceId']?.toString().trim() ?? '';
    var workId = meta?['remoteWorkId']?.toString().trim() ?? '';
    final sep = workKey.indexOf('::');
    if (sep > 0) {
      if (sourceId.isEmpty) sourceId = workKey.substring(0, sep);
      if (workId.isEmpty) workId = workKey.substring(sep + 2);
    }
    if (sourceId.isEmpty || workId.isEmpty) return null;
    final existing = workByUniqueKey('$sourceId::$workId');
    if (existing != null) return existing;
    return RemoteLibraryWork(
      sourceId: sourceId,
      workId: workId,
      rjCode: meta?['rjCode']?.toString() ?? '',
      title: track.groupTitle.trim().isNotEmpty
          ? track.groupTitle.trim()
          : track.displayName,
      folderName: meta?['folderName']?.toString() ?? '',
      circleName: meta?['circleName']?.toString() ?? '',
      voiceActors: (meta?['voiceActors'] as List? ?? const [])
          .whereType<String>()
          .toList(growable: false),
      tags: (meta?['tags'] as List? ?? track.tags).whereType<String>().toList(
        growable: false,
      ),
      hasSubtitle: meta?['hasSubtitle'] == true,
      coverUrl: track.remoteCoverUrl,
      directoryUri: meta?['directoryUri']?.toString(),
    );
  }

  Future<int> launchBatchWorksQueue(List<RemoteLibraryWork> works) async {
    final launcher = _playbackLauncher;
    if (launcher == null || works.isEmpty) return 0;
    var added = 0;
    for (final work in works) {
      try {
        final tracks = await loadPlayableTracks(work);
        if (tracks.isEmpty) continue;
        final ok = await launcher.launchQueue(
          tracks,
          autoPlay: false,
          loopMode: tracks.length > 1
              ? SessionLoopMode.folderSequential
              : SessionLoopMode.single,
        );
        if (ok) added++;
      } on Object catch (error, stack) {
        AppLogService.warning(
          'remote_batch_add_queue_failed',
          error: error,
          stackTrace: stack,
        );
      }
    }
    return added;
  }

  Future<RemoteMediaSource> _requireEditableSource(
    String sourceId, {
    bool metadataOnly = false,
  }) async {
    await initialize();
    final source = sourceById(sourceId);
    if (source == null) throw StateError('Remote media source not found');
    if (!(metadataOnly ? source.canEditMetadata : source.allowEdit)) {
      throw const HttpException('remote_source_edit_disabled');
    }
    return source;
  }

  Future<RemoteLibraryWork> _sendLanWorkMutation(
    RemoteMediaSource source,
    RemoteLibraryWork work,
    String method,
    String endpoint,
    Map<String, Object?> payload,
  ) async {
    final baseUri = Uri.parse(source.baseUrl);
    final json = await _sendLanJson(
      source,
      method,
      _resolveLanPath(
        baseUri,
        '/api/v1/works/${Uri.encodeComponent(work.workId)}/$endpoint',
      ),
      payload,
    );
    final rawMap = json['work'];
    if (rawMap is! Map) throw const FormatException('invalid_lan_response');
    return _lanWorkFromMap(source, baseUri, Map<String, Object?>.from(rawMap));
  }

  Future<RemoteLibraryWork> saveWorkDetail(
    RemoteLibraryWork work, {
    required DlsiteMetadata metadata,
    String? newFolderName,
    bool saveCover = false,
    bool preserveDuration = false,
  }) async {
    final source = await _requireEditableSource(
      work.sourceId,
      metadataOnly: newFolderName == null || newFolderName.trim().isEmpty,
    );

    Uint8List? downloadedCoverBytes;
    var coverExt = 'jpg';
    if (saveCover) {
      final url = metadata.coverUrl?.trim() ?? '';
      final fetched = url.isEmpty ? null : await _tryDownloadCoverBytes(url);
      if (fetched == null) throw const HttpException('cover_download_failed');
      downloadedCoverBytes = fetched;
      if (source.isLan) {
        final mime = await validatedRemoteCoverMime(fetched);
        if (mime == null) throw const HttpException('cover_download_failed');
        coverExt = extensionForCoverMimeType(mime);
      }
    }

    late final RemoteLibraryWork updatedWork;
    try {
      updatedWork = source.isLan
          ? await _sendLanWorkMutation(source, work, 'PUT', 'detail', {
              if (newFolderName != null && newFolderName.trim().isNotEmpty)
                'newFolderName': newFolderName.trim(),
              'rjCode': metadata.rjCode.trim(),
              'title': metadata.workTitle.trim(),
              'circleName': metadata.circleName.trim(),
              'voiceActors': AudioDetail.normalizeList(metadata.voiceActors),
              'tags': AudioDetail.normalizeList(metadata.tags),
              'releaseDateMs': metadata.releaseDate?.millisecondsSinceEpoch,
              'durationMs': metadata.duration?.inMilliseconds,
              if (metadata.salesCount != null)
                'salesCount': metadata.salesCount,
              'rating': metadata.rating,
              'preserveDuration': preserveDuration,
              if (downloadedCoverBytes != null) ...<String, Object?>{
                'coverBytesBase64': base64Encode(downloadedCoverBytes),
                'coverExtension': coverExt,
              },
            })
          : await _withWebDavClient(
              source,
              (client) => _webDavAdapter.saveWorkDetail(
                work: work,
                client: client,
                metadata: metadata,
                newFolderName: newFolderName,
                coverBytes: downloadedCoverBytes,
                preserveDuration: preserveDuration,
              ),
            );
    } catch (_) {
      if (newFolderName?.trim().isNotEmpty == true) {
        await _refreshAfterFailedRename(source.id);
      }
      rethrow;
    }

    if (await _replaceCachedWork(work, updatedWork)) {
      await _mirrorWorkToSyncLedger(
        updatedWork,
        detailEdited: true,
        isStillCurrent: () => _isCachedWorkCurrent(updatedWork),
      );
    }
    return updatedWork;
  }

  Future<RemoteLibraryWork> saveWorkReview(
    RemoteLibraryWork work, {
    required WorkListenStatus? listenStatus,
    required int? userRating,
    required String reviewText,
  }) async {
    final source = await _requireEditableSource(work.sourceId);

    final updatedWork = source.isLan
        ? await _sendLanWorkMutation(source, work, 'PUT', 'review', {
            'listenStatus': listenStatus?.wireValue,
            'userRating': userRating,
            'reviewText': reviewText.trim(),
          })
        : await _withWebDavClient(
            source,
            (client) => _webDavAdapter.saveWorkReview(
              work: work,
              client: client,
              listenStatus: listenStatus,
              userRating: userRating,
              reviewText: reviewText,
            ),
          );

    if (await _replaceCachedWork(work, updatedWork)) {
      await _mirrorWorkToSyncLedger(
        updatedWork,
        reviewEdited: true,
        isStillCurrent: () => _isCachedWorkCurrent(updatedWork),
      );
    }
    return updatedWork;
  }

  Future<void> _refreshAfterFailedRename(String sourceId) async {
    if (_disposed) return;
    _webDavSidecars.remove(sourceId);
    unawaited(_inFlightRefreshes.remove(sourceId));
    try {
      await refreshSource(sourceId);
    } catch (error, stack) {
      AppLogService.warning(
        'remote_rename_refresh_failed',
        error: error,
        stackTrace: stack,
      );
    }
  }

  Future<void> renameWorkEntry(
    RemoteLibraryWork work, {
    required String relativePath,
    required String newName,
    required bool isDirectory,
    required bool isMedia,
  }) async {
    final source = await _requireEditableSource(work.sourceId);

    try {
      if (source.isLan) {
        await _sendLanJson(
          source,
          'POST',
          _resolveLanPath(
            Uri.parse(source.baseUrl),
            '/api/v1/works/${Uri.encodeComponent(work.workId)}/entry-rename',
          ),
          <String, Object?>{
            'relativePath': relativePath,
            'newName': newName.trim(),
            'isDirectory': isDirectory,
            'isMedia': isMedia,
          },
        );
      } else {
        final updated = await _withWebDavClient(
          source,
          (client) => _webDavAdapter.renameWorkEntry(
            work: work,
            client: client,
            relativePath: relativePath,
            newName: newName,
            isDirectory: isDirectory,
          ),
        );
        if (work.coverUrl != updated.coverUrl ||
            work.detailUpdatedAtMs != updated.detailUpdatedAtMs) {
          await _replaceCachedWork(work, updated);
        }
      }
    } catch (_) {
      await _refreshAfterFailedRename(source.id);
      rethrow;
    } finally {
      _workDirectories.remove(work.uniqueKey)?.close();
    }
  }

  Future<RemoteLibraryWork> setWorkCoverFromEntry(
    RemoteLibraryWork work, {
    required String relativeImagePath,
  }) async {
    final source = await _requireEditableSource(work.sourceId);

    final updatedWork = source.isLan
        ? await _sendLanWorkMutation(source, work, 'POST', 'cover', {
            'relativePath': relativeImagePath,
          })
        : await _withWebDavClient(
            source,
            (client) => _webDavAdapter.setWorkCoverFromRelativePath(
              work: work,
              client: client,
              relativeImagePath: relativeImagePath,
            ),
          );
    await _replaceCachedWork(work, updatedWork);
    return updatedWork;
  }

  Future<void> toggleWorksPinned(String sourceId, List<String> workIds) async {
    final selectedIds = workIds.toSet();
    if (selectedIds.isEmpty) return;
    await initialize();
    final source = sourceById(sourceId);
    if (_disposed || source == null) return;
    final secret = _secretsBySourceId[sourceId];

    RemoteMediaSource? currentSource() {
      final latest = sourceById(sourceId);
      if (_disposed ||
          latest == null ||
          latest.createdAtMs != source.createdAtMs ||
          latest.type != source.type ||
          latest.baseUrl != source.baseUrl ||
          latest.username != source.username ||
          latest.allowEdit != source.allowEdit ||
          _secretsBySourceId[sourceId] != secret) {
        return null;
      }
      return latest;
    }

    // LAN replies replace the full pin set, so requests for a source must
    // finish in the same order they were issued.
    final previous = _sourcePinTails[sourceId];
    final finished = Completer<void>();
    _sourcePinTails[sourceId] = finished.future;
    try {
      if (previous != null) await previous;
      final current = currentSource();
      if (current == null) return;
      await _toggleWorksPinned(current, selectedIds, currentSource);
    } finally {
      if (identical(_sourcePinTails[sourceId], finished.future)) {
        unawaited(_sourcePinTails.remove(sourceId));
      }
      finished.complete();
    }
  }

  void _publishCatalogEdit(
    String sourceId,
    List<RemoteLibraryWork> works, {
    bool pinsChanged = false,
  }) {
    _worksBySourceId[sourceId] = works;
    final revision = (_catalogRevisions[sourceId] ?? 0) + 1;
    _catalogRevisions[sourceId] = revision;
    if (pinsChanged) _pinRevisions[sourceId] = revision;
  }

  Future<void> _toggleWorksPinned(
    RemoteMediaSource source,
    Set<String> selectedIds,
    RemoteMediaSource? Function() currentSource,
  ) async {
    final sourceId = source.id;
    final currentList =
        _worksBySourceId[sourceId] ?? const <RemoteLibraryWork>[];
    if (!currentList.any((work) => selectedIds.contains(work.workId))) return;

    Set<String> nextPinnedIds;
    if (source.isLan && source.allowEdit) {
      final baseUri = Uri.parse(source.baseUrl);
      final json = await _sendLanJson(
        source,
        'POST',
        _resolveLanPath(baseUri, '/api/v1/works/pin'),
        <String, Object?>{'workIds': selectedIds.toList(growable: false)},
      );
      nextPinnedIds = (json['pinnedWorkIds'] as List? ?? const [])
          .map((e) => e.toString())
          .toSet();
    } else {
      nextPinnedIds = source.pinnedWorkIds.toSet();
      final allPinned = selectedIds.every(nextPinnedIds.contains);
      if (allPinned) {
        nextPinnedIds.removeAll(selectedIds);
      } else {
        nextPinnedIds.addAll(selectedIds);
      }
    }

    final latest = currentSource();
    if (latest == null) return;
    final sourceIndex = _sources.indexWhere((item) => item.id == sourceId);
    _sources[sourceIndex] = latest.copyWith(
      pinnedWorkIds: nextPinnedIds.toList(growable: false),
    );
    _refreshSourcesView();
    final persistence = _persistSources();

    final updatedWorks = worksFor(sourceId)
        .map((w) => w.copyWith(isPinned: nextPinnedIds.contains(w.workId)))
        .toList(growable: false);
    _publishCatalogEdit(sourceId, updatedWorks, pinsChanged: true);
    await Future.wait([
      persistence,
      _saveCachedWorksToDisk(sourceId, updatedWorks),
    ]);
    notifyListeners();
  }

  Future<void> commitRemoveWorks(String sourceId, List<String> workIds) async {
    if (workIds.isEmpty) return;
    await initialize();
    final srcIdx = _sources.indexWhere((s) => s.id == sourceId);
    if (srcIdx < 0) return;
    final source = _sources[srcIdx];

    if (source.isLan) {
      if (!source.allowEdit) {
        throw const HttpException('remote_source_edit_disabled');
      }
      final baseUri = Uri.parse(source.baseUrl);
      await _sendLanJson(
        source,
        'POST',
        _resolveLanPath(baseUri, '/api/v1/works/remove'),
        <String, Object?>{'workIds': workIds},
      );
      final latest = sourceById(sourceId);
      if (latest == null ||
          latest.createdAtMs != source.createdAtMs ||
          latest.baseUrl != source.baseUrl ||
          !latest.isLan) {
        return;
      }
    } else {
      final excluded = <String>{...source.excludedWorkIds, ...workIds};
      _sources[srcIdx] = source.copyWith(
        excludedWorkIds: excluded.toList(growable: false),
      );
      _refreshSourcesView();
      await _persistSources();
    }

    final removeSet = workIds.toSet();
    final currentList = _worksBySourceId[sourceId];
    if (currentList != null) {
      final nextList = currentList
          .where((w) => !removeSet.contains(w.workId))
          .toList(growable: false);
      _publishCatalogEdit(sourceId, nextList);
      await _saveCachedWorksToDisk(sourceId, nextList);
    }
    for (final id in removeSet) {
      _workDirectories.remove('$sourceId::$id')?.close();
    }
    notifyListeners();
  }

  PlaybackSessionLauncher get _requirePlaybackLauncher =>
      _playbackLauncher ?? (throw StateError('Playback launcher unavailable'));

  int get directPlayEpoch => _directPlayEpoch;
  RemoteWorkPlayOutcome _lastPlayWorkOutcome = RemoteWorkPlayOutcome.empty;
  RemoteWorkPlayOutcome get lastPlayWorkOutcome => _lastPlayWorkOutcome;

  Future<bool> playWork(RemoteLibraryWork work) async {
    final launcher = _requirePlaybackLauncher;
    final epoch = ++_directPlayEpoch;
    var emptyTracks = false;
    final started = await launcher.playDirect(
      loadPlayableTracks(work).then((tracks) {
        if (epoch != _directPlayEpoch) return const <MusicTrack>[];
        if (tracks.isEmpty) emptyTracks = true;
        return tracks;
      }),
    );
    if (started) {
      _lastPlayWorkOutcome = RemoteWorkPlayOutcome.started;
      return true;
    }
    if (epoch != _directPlayEpoch) {
      _lastPlayWorkOutcome = RemoteWorkPlayOutcome.superseded;
      return false;
    }
    _lastPlayWorkOutcome = emptyTracks
        ? RemoteWorkPlayOutcome.empty
        : RemoteWorkPlayOutcome.failed;
    return false;
  }

  Future<bool> playTrack(RemoteLibraryWork work, RemoteMediaFile target) async {
    final launcher = _requirePlaybackLauncher;
    final epoch = ++_directPlayEpoch;
    final pending = loadPlayableTracks(work, startAt: target).then((tracks) {
      return epoch == _directPlayEpoch ? tracks : const <MusicTrack>[];
    });
    return launcher.playDirect(pending);
  }

  Future<bool> addTrackToPlaylist(
    RemoteLibraryWork work,
    RemoteMediaFile target,
  ) async {
    final launcher = _requirePlaybackLauncher;
    final tracks = await loadPlayableTracks(work, startAt: target);
    if (tracks.isEmpty) return false;
    return launcher.addTrackToPlaylist(tracks.first, workTracks: tracks);
  }

  Future<void> launchWorkQueue(RemoteLibraryWork work) async {
    final launcher = _requirePlaybackLauncher;
    final tracks = await loadPlayableTracks(work);
    if (tracks.isEmpty) return;
    await launcher.launchQueue(
      tracks,
      autoPlay: true,
      loopMode: tracks.length > 1
          ? SessionLoopMode.folderSequential
          : SessionLoopMode.single,
    );
  }

  Stream<void> get playbackTimesChanged => _syncService.playbackTimesChanged;

  Future<Map<String, int>> loadLatestPlaybackTimes(
    Iterable<RemoteLibraryWork> works,
  ) async {
    final keys = {
      for (final work in works) work.uniqueKey: _playbackWorkKey(work),
    };
    final times = await _syncService.loadLatestWorkPlaybackTimes([
      ...keys.values,
      for (final entry in keys.entries)
        if (entry.value.startsWith('work:')) 'asmr-key:${entry.key}',
    ]);
    final result = <String, int>{};
    for (final entry in keys.entries) {
      final timestamp = max(
        times[entry.value] ?? 0,
        times['asmr-key:${entry.key}'] ?? 0,
      );
      if (timestamp > 0) result[entry.key] = timestamp;
    }
    return result;
  }

  String _playbackWorkKey(RemoteLibraryWork work) {
    final rj = CrossPlatformMediaIdentity.normalizeRjCode(work.rjCode);
    if (rj != null) return 'rj:$rj';
    final source = sourceById(work.sourceId);
    final isWebDav = source?.isWebDav ?? (work.directoryUri != null);
    return CrossPlatformMediaIdentity.resolveRemoteWorkKey(
      rjCode: work.rjCode,
      folderName: work.folderName,
      title: work.title,
      workId: isWebDav
          ? WebDavMediaSourceAdapter.syncWorkId(
              work.workId,
              source?.username ?? '',
            )
          : work.workId,
      isWebDav: isWebDav,
    );
  }

  Future<List<MusicTrack>> loadPlayableTracks(
    RemoteLibraryWork work, {
    RemoteMediaFile? startAt,
  }) async {
    final tree = await ensureWorkTree(work);
    final mediaFiles = <RemoteMediaFile>[];
    final subtitleByStem = <String, RemoteMediaFile>{};
    final allSubtitlesInFolder = <String, List<RemoteMediaFile>>{};
    final scripts = <Map<String, String>>[];

    void collect(List<RemoteMediaFile> nodes, String folderKey) {
      for (final node in nodes) {
        if (node.isFolder) {
          collect(node.children, node.relativePath);
          continue;
        }
        final scriptUrl = node.streamUrl ?? node.downloadUrl;
        if (scriptUrl != null &&
            const {
              '.txt',
              '.md',
            }.contains(path.extension(node.title).toLowerCase())) {
          scripts.add({
            'url': PlaybackMediaReference.bindRemoteSource(
              scriptUrl,
              work.sourceId,
            ),
            'name': node.title,
            'path': node.relativePath,
          });
        }
        if (node.isSubtitle) {
          subtitleByStem.putIfAbsent(node.stemKey, () => node);
          allSubtitlesInFolder
              .putIfAbsent(folderKey, () => <RemoteMediaFile>[])
              .add(node);
          continue;
        }
        if (node.isAudio || node.isVideo) {
          mediaFiles.add(node);
        }
      }
    }

    collect(tree, '');
    if (mediaFiles.isEmpty) return const <MusicTrack>[];

    var ordered = mediaFiles;
    if (startAt != null) {
      final idx = mediaFiles.indexWhere(
        (f) => f.relativePath == startAt.relativePath || f.hash == startAt.hash,
      );
      if (idx > 0) {
        ordered = <RemoteMediaFile>[
          ...mediaFiles.sublist(idx),
          ...mediaFiles.sublist(0, idx),
        ];
      }
    }

    final workSyncKey = _playbackWorkKey(work);
    final syncedByPath = await _syncService.findSyncedTrackStates(
      workKey: workSyncKey,
      legacyWorkKey: workSyncKey.startsWith('work:')
          ? 'asmr-key:${work.uniqueKey}'
          : null,
      relativePaths: ordered.map((file) => file.relativePath),
    );

    final built = <MusicTrack>[];
    for (final file in ordered) {
      final streamUrl = file.streamUrl ?? file.downloadUrl ?? '';
      if (streamUrl.isEmpty) continue;

      final pairedSub = _matchSubtitleForMedia(
        file,
        subtitleByStem,
        allSubtitlesInFolder,
      );
      final folderKey = path.posix.dirname(file.relativePath);
      final siblingSubs =
          allSubtitlesInFolder[folderKey == '.' ? '' : folderKey] ??
          const <RemoteMediaFile>[];

      final synced = syncedByPath[file.relativePath];
      final lastPlayedAtMs = synced?.lastPlayedAtMs ?? 0;

      final metadata = <String, Object?>{
        'remoteSourceId': work.sourceId,
        'remoteWorkId': work.workId,
        'workKey': work.uniqueKey,
        'syncWorkKey': workSyncKey,
        'rjCode': work.rjCode,
        'folderName': work.folderName,
        'hasSubtitle': work.hasSubtitle,
        if (work.directoryUri != null && work.directoryUri!.isNotEmpty)
          'directoryUri': work.directoryUri,
        'sourceId': work.rjCode.isNotEmpty ? work.rjCode : work.workId,
        'circleName': work.circleName,
        'voiceActors': work.voiceActors,
        'tags': work.tags,
        'trackRelativePath': file.relativePath,
        'playbackUrls': <String>[streamUrl],
        if (pairedSub?.streamUrl != null) ...<String, Object?>{
          'subtitleUrl': PlaybackMediaReference.bindRemoteSource(
            pairedSub!.streamUrl!,
            work.sourceId,
          ),
          'subtitleTitle': pairedSub.title,
        },
        if (scripts.isNotEmpty) 'availableScripts': scripts,
        if (siblingSubs.isNotEmpty)
          'availableSubtitles': [
            for (final sub in siblingSubs)
              if (sub.streamUrl != null)
                <String, String>{
                  'url': PlaybackMediaReference.bindRemoteSource(
                    sub.streamUrl!,
                    work.sourceId,
                  ),
                  'name': sub.title,
                  'path': sub.relativePath,
                },
          ],
      };

      final track = MusicTrack(
        path: PlaybackMediaReference.bindRemoteSource(streamUrl, work.sourceId),
        displayName: path.posix.basenameWithoutExtension(file.title),
        groupKey: 'remote-work:${work.uniqueKey}',
        groupTitle: work.title,
        groupSubtitle: work.rjCode.isNotEmpty ? work.rjCode : work.circleName,
        isSingle: false,
        isVideo: file.isVideo,
        lastPlayedPosition: Duration(milliseconds: synced?.positionMs ?? 0),
        lastPlayedAt: lastPlayedAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(lastPlayedAtMs)
            : null,
        isFavorite: synced?.isFavorite ?? false,
        tags: work.tags,
        remoteCoverUrl: work.coverUrl == null
            ? null
            : PlaybackMediaReference.bindRemoteSource(
                work.coverUrl!,
                work.sourceId,
              ),
        remoteMetadataKind: MusicTrack.remoteMetadataKindRemoteSource,
        remoteMetadata: metadata,
        duration: file.duration,
        fileSizeBytes: file.size > 0 ? file.size : null,
      );
      _activeRemoteTracksByUrl[track.path] = track;
      built.add(track);
    }
    return built;
  }

  RemoteMediaFile? _matchSubtitleForMedia(
    RemoteMediaFile media,
    Map<String, RemoteMediaFile> subtitleByStem,
    Map<String, List<RemoteMediaFile>> subtitlesInFolder,
  ) {
    final direct = subtitleByStem[media.stemKey];
    if (direct != null) return direct;
    final dir = path.posix.dirname(media.relativePath);
    final candidates = subtitlesInFolder[dir == '.' ? '' : dir];
    if (candidates == null) return null;
    final mediaBaseLower = path.posix
        .basenameWithoutExtension(media.title)
        .toLowerCase();
    for (final sub in candidates) {
      final subBaseLower = path.posix
          .basenameWithoutExtension(sub.title)
          .toLowerCase();
      if (subBaseLower == mediaBaseLower ||
          subBaseLower.startsWith('$mediaBaseLower.')) {
        return sub;
      }
    }
    return null;
  }

  Future<List<RemoteLibraryWork>> _fetchLanWorks(
    RemoteMediaSource source,
    bool Function() isCurrent,
  ) async {
    final baseUri = Uri.parse(source.baseUrl);
    final bytes = await _getLanBytes(
      source,
      _resolveLanPath(baseUri, '/api/v1/works'),
    );
    if (!isCurrent()) return const <RemoteLibraryWork>[];
    final payload = (bytes: bytes, source: source, baseUri: baseUri);
    final works = bytes.length >= 128 * 1024
        ? await compute(_decodeLanWorks, payload)
        : _decodeLanWorks(payload);
    if (!isCurrent()) return const <RemoteLibraryWork>[];
    final info = await _probeLanServerInfo(
      baseUri,
      key: _pairKey(source),
      expectedId: _pairKey(source) == null ? null : source.lanServerId,
    );
    if (!isCurrent()) return const <RemoteLibraryWork>[];
    if (_pairKey(source) != null && info == null) {
      throw const HttpException('lan_peer_identity_changed');
    }
    if (info != null) {
      final idx = _sources.indexWhere(
        (s) => s.id == source.id && s.baseUrl == source.baseUrl,
      );
      final current = idx < 0 ? null : _sources[idx];
      if (current != null &&
          (info.allowSync != current.allowSync ||
              info.allowEdit != current.allowEdit ||
              info.allowMetadataEdit != current.allowMetadataEdit ||
              (info.serverId != null &&
                  info.serverId != current.lanServerId))) {
        _sources[idx] = current.copyWith(
          allowSync: info.allowSync,
          allowEdit: info.allowEdit,
          allowMetadataEdit: info.allowMetadataEdit,
          lanServerId: info.serverId,
        );
        _refreshSourcesView();
        await _persistSources();
      }
    }
    return works;
  }

  static List<RemoteLibraryWork> _decodeLanWorks(
    ({Uint8List bytes, RemoteMediaSource source, Uri baseUri}) payload,
  ) {
    final rawWorks = _decodeLanJson(payload.bytes)['works'];
    if (rawWorks is! List) return const <RemoteLibraryWork>[];
    final pinned = payload.source.pinnedWorkIds.toSet();
    final works = <RemoteLibraryWork>[];
    for (final item in rawWorks.whereType<Map<Object?, Object?>>()) {
      works.add(
        _lanWorkFromMap(
          payload.source,
          payload.baseUri,
          Map<String, Object?>.from(item),
          pinned: pinned,
        ),
      );
    }
    return works;
  }

  static RemoteLibraryWork _lanWorkFromMap(
    RemoteMediaSource source,
    Uri baseUri,
    Map<String, Object?> map, {
    Set<String>? pinned,
  }) {
    final coverPath = map['coverPath']?.toString();
    final detailUpdatedAtMs = (map['detailUpdatedAtMs'] as num?)?.toInt() ?? 0;
    String? resolvedCover;
    if (coverPath != null && coverPath.isNotEmpty) {
      final uri = _resolveLanPath(baseUri, coverPath);
      // The server keeps the same cover path when artwork is replaced.
      resolvedCover = detailUpdatedAtMs > 0
          ? uri.replace(queryParameters: {'v': '$detailUpdatedAtMs'}).toString()
          : uri.toString();
    }
    final workId = map['workId']?.toString() ?? '';
    final serverPinned = map['isPinned'] == true;
    final clientPinned =
        pinned?.contains(workId) ?? source.pinnedWorkIds.contains(workId);
    return RemoteLibraryWork(
      sourceId: source.id,
      workId: workId,
      collectionId: map['collectionId'] as String?,
      rjCode: map['rjCode']?.toString() ?? '',
      title: map['title']?.toString() ?? '',
      folderName: map['folderName']?.toString() ?? '',
      circleName: map['circleName']?.toString() ?? '',
      voiceActors: (map['voiceActors'] as List? ?? const [])
          .whereType<String>()
          .toList(growable: false),
      tags: (map['tags'] as List? ?? const []).whereType<String>().toList(
        growable: false,
      ),
      releaseDateMs: (map['releaseDateMs'] as num?)?.toInt(),
      addedAtMs: (map['addedAtMs'] as num?)?.toInt(),
      lastPlayedAtMs: (map['lastPlayedAtMs'] as num?)?.toInt(),
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      trackCount: (map['trackCount'] as num?)?.toInt() ?? 0,
      salesCount: (map['salesCount'] as num?)?.toInt(),
      rating: (map['rating'] as num?)?.toDouble(),
      listenStatus: map['listenStatus']?.toString(),
      userRating: (map['userRating'] as num?)?.toInt(),
      reviewText: map['reviewText']?.toString() ?? '',
      hasReviewNote: map['hasReviewNote'] == true,
      reviewUpdatedAtMs: (map['reviewUpdatedAtMs'] as num?)?.toInt() ?? 0,
      detailUpdatedAtMs: detailUpdatedAtMs,
      isPinned: serverPinned || (!source.allowEdit && clientPinned),
      hasSubtitle: map['hasSubtitle'] == true,
      coverUrl: resolvedCover,
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  Future<List<RemoteMediaFile>> _fetchLanWorkTree(
    RemoteMediaSource source,
    RemoteLibraryWork work,
  ) async {
    final baseUri = Uri.parse(source.baseUrl);
    final json = await _getLanJson(
      source,
      _resolveLanPath(
        baseUri,
        '/api/v1/works/${Uri.encodeComponent(work.workId)}/tree',
      ),
    );
    final rawTree = json['tree'];
    if (rawTree is! List) return const <RemoteMediaFile>[];

    RemoteMediaFile mapNode(Map<String, dynamic> node, String parentPath) {
      final title = node['title']?.toString() ?? '';
      final relPath = parentPath.isEmpty ? title : '$parentPath/$title';
      final rawStream = node['mediaStreamUrl']?.toString();
      final resolvedUrl = rawStream == null || rawStream.isEmpty
          ? null
          : _resolveLanPath(baseUri, rawStream).toString();
      final children = (node['children'] as List? ?? const [])
          .whereType<Map<Object?, Object?>>()
          .map((c) => mapNode(Map<String, dynamic>.from(c), relPath))
          .toList(growable: false);
      final durationSec = (node['duration'] as num?)?.toDouble() ?? 0;
      return RemoteMediaFile(
        hash: node['hash']?.toString() ?? relPath,
        title: title,
        type: node['type']?.toString() ?? 'file',
        streamUrl: resolvedUrl,
        downloadUrl: resolvedUrl,
        lowQualityUrl: null,
        duration: Duration(milliseconds: (durationSec * 1000).round()),
        size: (node['size'] as num?)?.toInt() ?? 0,
        children: children,
        workId: 0,
        workTitle: work.title,
        sourceId: work.rjCode,
        relativePath: relPath,
        workKey: work.uniqueKey,
      );
    }

    return rawTree
        .whereType<Map<Object?, Object?>>()
        .map((m) => mapNode(Map<String, dynamic>.from(m), ''))
        .toList(growable: false);
  }

  Future<Map<String, Object?>> _getLanJson(
    RemoteMediaSource source,
    Uri uri,
  ) async {
    final bytes = await _getLanBytes(source, uri);
    return bytes.length >= 128 * 1024
        ? compute(_decodeLanJson, bytes)
        : _decodeLanJson(bytes);
  }

  static Map<String, Object?> _decodeLanJson(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) throw const FormatException('invalid_lan_response');
    return Map<String, Object?>.from(decoded);
  }

  Future<Uint8List> _getLanBytes(RemoteMediaSource source, Uri uri) async {
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 12));
      request.followRedirects = false;
      final token = _lanToken(source);
      if (token != null && token.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode == HttpStatus.unauthorized ||
          response.statusCode == HttpStatus.forbidden) {
        await response.listen(null).cancel();
        throw const HttpException('remote_source_unauthorized');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.listen(null).cancel();
        throw HttpException('remote_source_http_${response.statusCode}');
      }
      final body = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 20))) {
        body.add(chunk);
      }
      return body.takeBytes();
    } finally {
      client.close();
    }
  }

  Future<Map<String, Object?>> _sendLanJson(
    RemoteMediaSource source,
    String method,
    Uri uri,
    Map<String, Object?> payload,
  ) async {
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client
          .openUrl(method, uri)
          .timeout(const Duration(seconds: 12));
      request.followRedirects = false;
      final token = _lanToken(source);
      if (token != null && token.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      final encoded = utf8.encode(jsonEncode(payload));
      request.contentLength = encoded.length;
      request.add(encoded);

      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      final bodyText = await response
          .timeout(const Duration(seconds: 20))
          .transform(utf8.decoder)
          .join();
      Map<String, Object?>? decodedMap;
      if (bodyText.isNotEmpty) {
        try {
          final parsed = jsonDecode(bodyText);
          if (parsed is Map) decodedMap = Map<String, Object?>.from(parsed);
        } on Object {
          decodedMap = null;
        }
      }

      if (response.statusCode == HttpStatus.unauthorized) {
        throw const HttpException('remote_source_unauthorized');
      }
      if (response.statusCode == HttpStatus.forbidden) {
        final code = decodedMap?['error']?.toString() ?? '';
        if (code == 'edit_disabled') {
          throw const HttpException('remote_source_edit_disabled');
        }
        throw const HttpException('remote_source_unauthorized');
      }
      if (response.statusCode == HttpStatus.conflict) {
        final reason = decodedMap?['error']?.toString() ?? 'renameFailed';
        throw AudioDetailRenameException(reason);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('remote_source_http_${response.statusCode}');
      }
      return decodedMap ?? const <String, Object?>{};
    } finally {
      client.close();
    }
  }

  Future<_LanInfo?> _probeLanServerInfo(
    Uri baseUri, {
    String? key,
    String? expectedId,
  }) async {
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final challenge = key == null ? null : LanPairing.randomKey();
      final endpoint = _resolveLanPath(baseUri, '/api/v1/info');
      final req = await client
          .getUrl(
            challenge == null
                ? endpoint
                : endpoint.replace(
                    queryParameters: {
                      'peer': _lanServer!.serverId,
                      'challenge': challenge,
                    },
                  ),
          )
          .timeout(const Duration(seconds: 5));
      req.followRedirects = false;
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.listen(null).cancel();
        return null;
      }
      final decoded = jsonDecode(
        await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 5)),
      );
      if (decoded is! Map) return null;
      final serverId = decoded['serverId']?.toString().trim();
      if (expectedId != null && serverId != expectedId) return null;
      if (key != null &&
          (serverId == null ||
              decoded['proof'] !=
                  LanPairing.proof(key, serverId, challenge!))) {
        return null;
      }
      return (
        pairing: decoded['pairing'] == true,
        openPairing:
            decoded['openPairing'] == true && decoded['authRequired'] == false,
        authRequired: decoded['authRequired'] == true,
        name: decoded['name']?.toString().trim() ?? '',
        serverId: serverId == null || serverId.isEmpty ? null : serverId,
        allowSync: decoded['allowSync'] == true,
        allowEdit: decoded['allowEdit'] != false,
        allowMetadataEdit: decoded['allowMetadataEdit'] == true,
      );
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _refreshSyncedWorks() async {
    final revision = ++_workRevision;
    for (final id in _worksBySourceId.keys.toList()) {
      try {
        while (!_disposed && revision == _workRevision) {
          final current = worksFor(id);
          if (current.isEmpty) break;
          final next = await _overlayLocalSyncWorkStates(current);
          if (_disposed || revision != _workRevision) return;
          if (!identical(current, worksFor(id))) continue;
          if (!identical(current, next)) {
            _publishCatalogEdit(id, next);
            notifyListeners();
            await _saveCachedWorksToDisk(id, next);
          }
          break;
        }
      } on Object catch (error, stackTrace) {
        AppLogService.warning(
          'remote_sync_overlay_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<List<RemoteLibraryWork>> _overlayLocalSyncWorkStates(
    List<RemoteLibraryWork> works,
  ) async {
    if (works.isEmpty) return works;
    final workKeys = {
      for (final work in works)
        if (CrossPlatformMediaIdentity.normalizeRjCode(work.rjCode)
            case final rj?)
          work.workId: 'rj:$rj',
    };
    if (workKeys.isEmpty) return works;
    final revision = _workRevision;
    final syncedStates = await _syncService.findSyncedWorkStates(
      workKeys.values,
    );
    if (!_disposed && revision != _workRevision) {
      return _overlayLocalSyncWorkStates(works);
    }
    List<RemoteLibraryWork>? out;
    for (final (index, w) in works.indexed) {
      final synced = syncedStates[workKeys[w.workId]];
      if (synced == null) continue;
      final takeDetail = synced.detailUpdatedAtMs > w.detailUpdatedAtMs;
      final takeReview = synced.reviewUpdatedAtMs > w.reviewUpdatedAtMs;
      if (!takeDetail && !takeReview) continue;
      out ??= List.of(works);
      out[index] = w.copyWith(
        title: takeDetail && synced.workTitle.isNotEmpty
            ? synced.workTitle
            : w.title,
        circleName: takeDetail && synced.circleName.isNotEmpty
            ? synced.circleName
            : w.circleName,
        voiceActors: takeDetail && synced.voiceActors.isNotEmpty
            ? synced.voiceActors
            : w.voiceActors,
        tags: takeDetail && synced.tags.isNotEmpty ? synced.tags : w.tags,
        releaseDateMs: takeDetail
            ? (synced.releaseDateMs ?? w.releaseDateMs)
            : w.releaseDateMs,
        salesCount: takeDetail
            ? (synced.salesCount ?? w.salesCount)
            : w.salesCount,
        rating: takeDetail ? (synced.rating ?? w.rating) : w.rating,
        detailUpdatedAtMs: takeDetail
            ? synced.detailUpdatedAtMs
            : w.detailUpdatedAtMs,
        listenStatus: takeReview ? synced.listenStatus : w.listenStatus,
        userRating: takeReview ? synced.userRating : w.userRating,
        reviewText: takeReview ? synced.reviewText : w.reviewText,
        hasReviewNote: takeReview
            ? synced.reviewText.trim().isNotEmpty
            : w.hasReviewNote,
        reviewUpdatedAtMs: takeReview
            ? synced.reviewUpdatedAtMs
            : w.reviewUpdatedAtMs,
      );
    }
    return out ?? works;
  }

  Future<bool> _replaceCachedWork(
    RemoteLibraryWork previous,
    RemoteLibraryWork updated,
  ) async {
    _webDavSidecars[previous.sourceId]?.remove(previous.workId);
    final sourceExists = _sources.any((s) => s.id == previous.sourceId);
    if (!sourceExists) return false;
    final list = _worksBySourceId[previous.sourceId];
    if (list == null) return false;
    final idx = list.indexWhere((w) => w.workId == previous.workId);
    if (idx < 0) return false;
    final next = List<RemoteLibraryWork>.of(list);
    next[idx] = updated;
    _publishCatalogEdit(previous.sourceId, next);
    await _saveCachedWorksToDisk(previous.sourceId, next);
    if (previous.workId != updated.workId) {
      final old = _workDirectories.remove(previous.uniqueKey);
      old?.close();
      if (old?.tree != null && previous.directoryUri == updated.directoryUri) {
        _workDirectories[updated.uniqueKey] = _RemoteWorkDirectories(
          updated.directoryUri,
        )..tree = old!.tree;
      }
      final srcIdx = _sources.indexWhere((s) => s.id == previous.sourceId);
      if (srcIdx >= 0 &&
          _sources[srcIdx].pinnedWorkIds.contains(previous.workId)) {
        final nextPins = <String>[
          for (final p in _sources[srcIdx].pinnedWorkIds)
            p == previous.workId ? updated.workId : p,
        ];
        _sources[srcIdx] = _sources[srcIdx].copyWith(pinnedWorkIds: nextPins);
        _refreshSourcesView();
        await _persistSources();
      }
    }
    notifyListeners();
    return _isCachedWorkCurrent(updated);
  }

  bool _isCachedWorkCurrent(RemoteLibraryWork work) {
    if (_disposed) return false;
    if (!_sources.any((s) => s.id == work.sourceId)) return false;
    final currentList = _worksBySourceId[work.sourceId];
    if (currentList == null) return false;
    final current = currentList
        .where((w) => w.workId == work.workId)
        .firstOrNull;
    if (current == null) return false;
    // Compare edited metadata/review fields rather than object identity so
    // unrelated pin toggles (which recreate list entries via copyWith) do not
    // suppress legitimate sync-ledger updates, while removals and newer edits
    // still invalidate stale mutations.
    return current.title == work.title &&
        current.rjCode == work.rjCode &&
        current.circleName == work.circleName &&
        current.listenStatus == work.listenStatus &&
        current.userRating == work.userRating &&
        current.reviewText == work.reviewText &&
        current.reviewUpdatedAtMs == work.reviewUpdatedAtMs &&
        listEquals(current.tags, work.tags) &&
        listEquals(current.voiceActors, work.voiceActors);
  }

  Future<void> _mirrorWorkToSyncLedger(
    RemoteLibraryWork work, {
    bool detailEdited = false,
    bool reviewEdited = false,
    bool Function()? isStillCurrent,
  }) async {
    final rj = CrossPlatformMediaIdentity.normalizeRjCode(work.rjCode);
    if (rj == null) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final existing = await _syncService.findSyncedWorkState('rj:$rj');
    if (isStillCurrent != null && !isStillCurrent()) return;
    await _syncService.upsertSyncedWorkState(
      SyncWorkStateEntry(
        workKey: 'rj:$rj',
        rjCode: rj,
        workTitle: work.title,
        circleName: work.circleName,
        voiceActors: work.voiceActors,
        tags: work.tags,
        releaseDateMs: work.releaseDateMs,
        salesCount: work.salesCount,
        rating: work.rating,
        detailUpdatedAtMs: detailEdited
            ? nowMs
            : (work.detailUpdatedAtMs > 0
                  ? work.detailUpdatedAtMs
                  : (existing?.detailUpdatedAtMs ?? 0)),
        listenStatus: work.listenStatus,
        userRating: work.userRating,
        reviewText: work.reviewText,
        reviewUpdatedAtMs: reviewEdited
            ? nowMs
            : (work.reviewUpdatedAtMs > 0
                  ? work.reviewUpdatedAtMs
                  : (existing?.reviewUpdatedAtMs ?? 0)),
      ),
    );
  }

  Future<Uint8List?> _tryDownloadCoverBytes(
    String coverUrl,
  ) async {
    final uri = Uri.tryParse(coverUrl);
    if (uri == null || !uri.hasScheme) return null;
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 12));
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.listen(null).cancel();
        return null;
      }
      const maxBytes = 20 * 1024 * 1024;
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in resp.timeout(const Duration(seconds: 20))) {
        total += chunk.length;
        if (total > maxBytes) return null;
        builder.add(chunk);
      }
      return builder.takeBytes();
    } on Object {
      return null;
    } finally {
      client.close();
    }
  }

  bool _updateCachedWorkMetadata(
    RemoteLibraryWork work, {
    required String? coverUrl,
    required bool hasSubtitle,
  }) {
    final list = _worksBySourceId[work.sourceId];
    if (list == null) return false;
    final idx = list.indexWhere((w) => w.workId == work.workId);
    if (idx < 0) return false;
    final latest = list[idx];
    final nextCover = latest.coverUrl ?? coverUrl;
    final nextSubtitle = latest.hasSubtitle || hasSubtitle;
    if (latest.coverUrl == nextCover && latest.hasSubtitle == nextSubtitle) {
      return false;
    }
    final updated = List<RemoteLibraryWork>.of(list);
    updated[idx] = latest.copyWith(
      coverUrl: nextCover,
      hasSubtitle: nextSubtitle,
    );
    _publishCatalogEdit(work.sourceId, updated);
    unawaited(_saveCachedWorksToDisk(work.sourceId, updated));
    return true;
  }

  void _syncHeaderRules() {
    final rules = <RemoteSourceHeaderRule>[];
    for (final source in _sources) {
      final uri = Uri.tryParse(source.baseUrl);
      if (uri == null || uri.host.isEmpty) continue;
      final secret = _credentialFor(source.id);
      if (source.isLan) {
        if (secret != null && secret.isNotEmpty) {
          rules.add(
            RemoteSourceHeaderRule.bearerToken(
              id: source.id,
              baseUri: uri,
              token: secret,
            ),
          );
        }
      } else if (source.username.isNotEmpty ||
          (secret != null && secret.isNotEmpty)) {
        rules.add(
          RemoteSourceHeaderRule.basicAuth(
            id: source.id,
            baseUri: uri,
            username: source.username,
            password: secret ?? '',
          ),
        );
      }
    }
    _headerRegistry.replaceAll(rules);
  }

  Future<bool> _persistSources() => AppPreferences.setString(
    _remoteSourcesPrefKey,
    jsonEncode(_sources.map((s) => s.toJson()).toList(growable: false)),
  );

  Future<File> _catalogCacheFile(String sourceId) async {
    final support = await _supportDirectoryProvider();
    final dir = Directory(path.join(support.path, 'remote_source_catalogs'));
    await dir.create(recursive: true);
    return File(path.join(dir.path, '$sourceId.json'));
  }

  Future<void> _loadCachedWorksFromDisk(String sourceId) async {
    try {
      final file = await _catalogCacheFile(sourceId);
      final contents = IOOverrides.current == null
          ? await compute(_readCatalogCache, file.path)
          : await _readCatalogCache(file.path);
      if (contents == null || _disposed) return;
      final works = await _overlayLocalSyncWorkStates(contents);
      if (!_disposed) _worksBySourceId[sourceId] = works;
    } on Object {
      // Ignore corrupt cache files.
    }
  }

  Future<void> _saveCachedWorksToDisk(
    String sourceId,
    List<RemoteLibraryWork> works,
  ) => _queueCatalogCacheChange(sourceId, (file) async {
    if (!identical(_worksBySourceId[sourceId], works)) return;
    final payload = (path: file.path, works: works);
    if (IOOverrides.current == null) {
      await compute(_writeCatalogCache, payload);
    } else {
      await _writeCatalogCache(payload);
    }
  });

  static Future<List<RemoteLibraryWork>?> _readCatalogCache(
    String filePath,
  ) async {
    final file = File(filePath);
    if (!await file.exists()) return null;
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! List) return null;
    return decoded
        .whereType<Map<Object?, Object?>>()
        .map((m) => RemoteLibraryWork.fromJson(Map<String, Object?>.from(m)))
        .toList(growable: false);
  }

  static Future<void> _writeCatalogCache(
    ({String path, List<RemoteLibraryWork> works}) payload,
  ) async {
    await File(payload.path).writeAsString(
      jsonEncode(payload.works.map((w) => w.toJson()).toList(growable: false)),
      flush: true,
    );
  }

  Future<void> _queueCatalogCacheChange(
    String sourceId,
    Future<void> Function(File file) update,
  ) async {
    // A source edit or removal must clear the cache after earlier writes finish.
    final previous = _catalogCacheWrites[sourceId] ?? Future<void>.value();
    final task = previous.then((_) async {
      try {
        await update(await _catalogCacheFile(sourceId));
      } on Object {
        // Disk caching is best-effort.
      }
    });
    _catalogCacheWrites[sourceId] = task;
    try {
      await task;
    } finally {
      if (identical(_catalogCacheWrites[sourceId], task)) {
        unawaited(_catalogCacheWrites.remove(sourceId));
      }
    }
  }

  static Uri _normalizeSourceBaseUri(
    String rawInput,
    RemoteMediaSourceType type,
  ) {
    var text = rawInput.trim();
    if (text.isEmpty) throw const FormatException('invalid_remote_url');
    if (!text.contains('://')) {
      text = 'http://$text';
    }
    var parsed = Uri.tryParse(text);
    if (parsed == null ||
        !const {'http', 'https'}.contains(parsed.scheme.toLowerCase()) ||
        parsed.host.isEmpty) {
      throw const FormatException('invalid_remote_url');
    }
    if (type == RemoteMediaSourceType.windowsLan && !parsed.hasPort) {
      parsed = parsed.replace(port: LanServerSettings.defaultHttpPort);
    }
    if (type == RemoteMediaSourceType.webDav) {
      return WebDavClient.normalizeDirectoryUri(parsed);
    }
    final cleanPath = parsed.path.endsWith('/') && parsed.path.length > 1
        ? parsed.path.substring(0, parsed.path.length - 1)
        : parsed.path;
    return parsed.replace(path: cleanPath);
  }

  static Uri _sourceEndpoint(Uri uri) {
    final normalized = uri.normalizePath().removeFragment();
    return normalized.replace(
      path: normalized.path.replaceFirst(RegExp(r'/+$'), ''),
    );
  }

  static bool _hasSourceEndpoint(RemoteMediaSource source, Uri endpoint) {
    final uri = Uri.tryParse(source.baseUrl);
    return uri != null && _sourceEndpoint(uri) == endpoint;
  }

  static Uri _resolveLanPath(Uri baseUri, String apiPath) {
    final prefix = baseUri.path == '/' ? '' : baseUri.path;
    return baseUri.replace(path: '$prefix$apiPath');
  }

  static String _generateId() {
    final rng = Random.secure();
    return List<int>.generate(
      12,
      (_) => rng.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

final class _RemoteWorkDirectories {
  _RemoteWorkDirectories(this.uri);

  final String? uri;
  final directories = <String, WebDavWorkDirectory>{};
  final pendingDirectories = <String, Future<WebDavWorkDirectory>>{};
  final clients = <WebDavClient>{};
  List<RemoteMediaFile>? tree;
  Future<List<RemoteMediaFile>>? pendingTree;
  bool seenInCatalog = false;

  bool get isLoading => pendingTree != null || pendingDirectories.isNotEmpty;

  void close() {
    for (final client in clients) {
      client.close(force: true);
    }
    clients.clear();
  }
}
