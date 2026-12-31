import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as path;

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/cover_image_format.dart';
import '../../../core/media/media_file_support.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/natural_sort.dart';
import '../../../core/media/path_display.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/platform/network_platform_service.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/media/subtitle_parser.dart'
    show supportedSubtitleExtensions;
import '../../../core/persistence/app_preferences.dart';
import '../../data_support/application/cross_platform_sync_service.dart';
import '../../work_collection/domain/collection_store.dart';
import '../domain/remote_media_source.dart';
import 'cover_artwork_source_resolver.dart' show folderCoverImageExtensions;
import 'lan_discovery_service.dart';
import 'lan_pairing.dart';
import 'lan_upload_transfer.dart';
import 'library_facade.dart';

const String _lanServerSettingsPrefKey = 'windows_lan_server_settings_v1';
const String _lanServerIdPrefKey = 'windows_lan_server_id_v1';
const String _lanServerAccessCodeSecretKey =
    'windows_lan_server_access_code_v1';

const Set<String> _imageExtensions = <String>{
  ...folderCoverImageExtensions,
  '.avif',
  '.heic',
  '.heif',
};

const Set<String> _textExtensions = <String>{'.md', '.markdown', '.pdf'};

class LanMediaServerService extends ChangeNotifier {
  LanMediaServerService({
    required LibraryFacade library,
    required CrossPlatformSyncService syncService,
    Set<String> Function()? readPinnedPaths,
    Future<void> Function(List<String> paths)? togglePinnedPaths,
    Future<void> Function(String oldPath, String newPath)? onPathRenamed,
    SyncSecretRead? readSecret,
    SyncSecretWrite? writeSecret,
    InternetAddress? bindAddress,
    Future<HttpServer> Function(InternetAddress, int)? bindServer,
    this.uploadIdleTimeout = const Duration(seconds: 30),
    this.uploadDeadline = const Duration(minutes: 30),
    bool enableDiscovery = true,
    bool allowNonWindowsForTest = false,
    String? serverName,
    FileCachePlatformGateway? documents,
    CollectionStore? collectionStore,
  }) : _collectionStore = collectionStore,
       _documents = documents ?? FileCachePlatformGateway.instance,
       _library = library,
       _syncService = syncService,
       _readPinnedPaths = readPinnedPaths,
       _togglePinnedPaths = togglePinnedPaths,
       _onPathRenamed = onPathRenamed,
       _readSecret = readSecret ?? _defaultSecretRead,
       _writeSecret = writeSecret ?? _defaultSecretWrite,
       _bindServer = bindServer ?? HttpServer.bind,
       _bindAddress = bindAddress ?? InternetAddress.anyIPv4,
       _enableDiscovery = enableDiscovery,
       _allowNonWindowsForTest = allowNonWindowsForTest,
       _serverName = serverName ?? _safeHostname();

  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static Future<String?> _defaultSecretRead(String key) =>
      _secureStorage.read(key: key);
  static Future<void> _defaultSecretWrite(String key, String? value) =>
      value == null || value.isEmpty
      ? _secureStorage.delete(key: key)
      : _secureStorage.write(key: key, value: value);

  final CollectionStore? _collectionStore;
  StreamSubscription<void>? _collectionChanges;
  final FileCachePlatformGateway _documents;
  final LibraryFacade _library;
  final CrossPlatformSyncService _syncService;
  final Set<String> Function()? _readPinnedPaths;
  final Future<void> Function(List<String> paths)? _togglePinnedPaths;
  final Future<void> Function(String oldPath, String newPath)? _onPathRenamed;
  final SyncSecretRead _readSecret;
  final SyncSecretWrite _writeSecret;
  final InternetAddress _bindAddress;
  final Future<HttpServer> Function(InternetAddress, int) _bindServer;
  final Duration uploadIdleTimeout;
  final Duration uploadDeadline;
  final _uploads = <LanUploadTransfer, Future<void>>{};
  Future<void> _transitionTail = Future.value();
  int _generation = 0;
  final bool _enableDiscovery;
  final bool _allowNonWindowsForTest;
  final String _serverName;

  LanServerSettings _settings = const LanServerSettings();
  String _serverId = '';
  String _accessCode = '';
  List<String> _localAddresses = const <String>[];
  HttpServer? _httpServer;
  LanDiscoveryResponder? _discoveryResponder;
  bool _initialized = false;
  bool _disposed = false;

  static const int _maxRegisteredFileIds = 50000;
  static const int _maxMissingFileIdEntries = 256;
  static const Duration _missingFileIdTtl = Duration(seconds: 30);

  final _tracksByWork = <String, List<MusicTrack>>{};
  (int, int)? _indexedRevision;
  final Map<String, String> _groupKeyByWorkId = <String, String>{};
  final LinkedHashMap<String, String> _filePathByFileId =
      LinkedHashMap<String, String>();
  final Map<String, Duration> _trackDurationByPath = <String, Duration>{};
  final LinkedHashMap<String, DateTime> _missingFileIdLookups =
      LinkedHashMap<String, DateTime>();
  final Map<String, Future<String?>> _inFlightFileRecoveries =
      <String, Future<String?>>{};
  final Map<String, Future<void>> _inFlightUploads = <String, Future<void>>{};
  final Set<String> _fallbackPinnedNormalizedPaths = <String>{};
  ({
    (int, int, int, int) revision,
    Set<String> pinned,
    Future<Uint8List> bytes,
  })?
  _workCatalog;

  final pairing = LanPairing();
  LanServerSettings get settings => _settings;
  String get accessCode => _accessCode;
  String get serverName => _serverName;
  String get serverId => _serverId;
  bool get isRunning => _httpServer != null;
  int? get boundPort => _httpServer?.port;
  List<String> get localAddresses => _localAddresses;

  bool get isSupportedPlatform =>
      _allowNonWindowsForTest ||
      (!kIsWeb && (Platform.isWindows || Platform.isAndroid));

  Future<void> _transition(Future<void> Function() action) {
    final result = _transitionTail.then((_) => action());
    _transitionTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> initialize() {
    final generation = _generation;
    return _transition(() => _initialize(generation));
  }

  Future<void> _initialize(int generation) async {
    if (_initialized || _disposed) return;
    if (!isSupportedPlatform) {
      _initialized = true;
      return;
    }
    _serverId = (await AppPreferences.getString(_lanServerIdPrefKey)) ?? '';
    if (_serverId.isEmpty) {
      _serverId = _generateRandomHex(16);
      await AppPreferences.setString(_lanServerIdPrefKey, _serverId);
    }
    final rawSettings = await AppPreferences.getString(
      _lanServerSettingsPrefKey,
    );
    if (rawSettings != null && rawSettings.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawSettings);
        if (decoded is Map) {
          _settings = LanServerSettings.fromJson(
            Map<String, Object?>.from(decoded),
          );
        }
      } on Object catch (error, stack) {
        AppLogService.warning(
          'lan_server_settings_decode_failed',
          error: error,
          stackTrace: stack,
        );
      }
    }
    _settings = _platformSettings(_settings);
    _accessCode = (await _readSecret(_lanServerAccessCodeSecretKey)) ?? '';
    if (_accessCode.isEmpty) {
      _accessCode = _generateSixDigitPin();
      await _writeSecret(_lanServerAccessCodeSecretKey, _accessCode);
    }
    _localAddresses = await LanDiscoveryClient.listLocalLanIpv4Addresses();
    _initialized = true;
    if (_disposed) return;
    if (_settings.enabled) {
      try {
        await _startServer(generation);
      } on Object {
        // A busy port or blocked foreground start must not prevent app startup.
        _settings = _settings.copyWith(enabled: false);
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<String> regenerateAccessCode() async {
    await initialize();
    final nextCode = _generateSixDigitPin();
    await _writeSecret(_lanServerAccessCodeSecretKey, nextCode);
    _accessCode = nextCode;
    notifyListeners();
    return nextCode;
  }

  LanServerSettings _platformSettings(LanServerSettings settings) {
    if (Platform.isAndroid) return settings.copyWith(allowRemoteEdit: false);
    return _allowNonWindowsForTest
        ? settings
        : settings.copyWith(allowRemoteMetadataEdit: false);
  }

  Future<void> updateSettings(LanServerSettings next) async {
    if (!isSupportedPlatform || _disposed) return;
    if (next.port < 1024 && next.port != 0 || next.port > 65535) {
      throw const FormatException('invalid_lan_port');
    }
    final generation = ++_generation;
    await _transition(() async {
      await _initialize(generation);
      if (!_disposed) await _applySettings(next, generation);
    });
  }

  Future<void> _applySettings(LanServerSettings next, int generation) async {
    final previousSettings = _settings;
    final portChanged = next.port != _settings.port;
    final enabledChanged = next.enabled != _settings.enabled;
    final effective = _platformSettings(next);
    if (!await AppPreferences.setString(
      _lanServerSettingsPrefKey,
      jsonEncode(effective.toJson()),
    )) {
      throw StateError('Unable to save LAN settings');
    }
    if (_disposed) return;
    if (next.allowSync != _settings.allowSync) _workCatalog = null;
    _settings = effective;

    if (!_settings.enabled) {
      await _stopServer(force: false);
    } else if (enabledChanged || portChanged || _httpServer == null) {
      await _stopServer(force: false);
      try {
        await _startServer(generation);
      } on Object {
        if (previousSettings.enabled && portChanged) {
          _settings = previousSettings;
          await AppPreferences.setString(
            _lanServerSettingsPrefKey,
            jsonEncode(_settings.toJson()),
          );
          try {
            await _startServer(generation);
          } on Object {
            _settings = previousSettings.copyWith(enabled: false);
            await AppPreferences.setString(
              _lanServerSettingsPrefKey,
              jsonEncode(_settings.toJson()),
            );
          }
        } else {
          _settings = effective.copyWith(enabled: false);
          await AppPreferences.setString(
            _lanServerSettingsPrefKey,
            jsonEncode(_settings.toJson()),
          );
        }
        if (!_disposed) notifyListeners();
        rethrow;
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> stopForShutdown({bool fastShutdown = false}) async {
    _disposed = true;
    ++_generation;
    await _transition(() => _stopServer(force: fastShutdown));
  }

  @override
  void dispose() {
    unawaited(stopForShutdown(fastShutdown: true));
    super.dispose();
  }

  Future<void> _startServer(int generation) async {
    if (_disposed || generation != _generation || _httpServer != null) return;
    try {
      _localAddresses = await LanDiscoveryClient.listLocalLanIpv4Addresses();
      await _recoverPendingReplacement();
      if (_disposed || generation != _generation) return;
      final server = await _bindServer(_bindAddress, _settings.port);
      if (_disposed || generation != _generation || !_settings.enabled) {
        await server.close(force: true);
        return;
      }
      server.idleTimeout = const Duration(seconds: 30);
      _httpServer = server;
      _collectionChanges = _collectionStore?.changes.listen(
        (_) => _workCatalog = null,
      );
      if (Platform.isAndroid) {
        await NetworkPlatformService().setLanSharing(true);
        if (_httpServer != server) return;
      }
      server.listen(
        (request) {
          unawaited(_handleRequest(request));
        },
        onError: (Object error, StackTrace stack) {
          AppLogService.warning(
            'lan_media_server_stream_error',
            error: error,
            stackTrace: stack,
          );
        },
      );
      if (_enableDiscovery) {
        final responder = LanDiscoveryResponder(
          serverInfoBuilder: () => <String, Object?>{
            'serverId': _serverId,
            'name': _serverName,
            'port': server.port,
            'authRequired': _settings.requireAccessCode,
            'allowSync': _settings.allowSync,
            'allowEdit': _settings.allowRemoteEdit,
          },
        );
        try {
          await responder.start();
          if (_httpServer == server) {
            _discoveryResponder = responder;
          } else {
            responder.stop();
          }
        } on Object catch (error, stack) {
          AppLogService.warning(
            'lan_discovery_responder_bind_failed',
            error: error,
            stackTrace: stack,
          );
        }
      }
    } on Object catch (error, stack) {
      await _stopServer(force: true);
      AppLogService.error(
        'lan_media_server_start_failed',
        error: error,
        stackTrace: stack,
      );
      rethrow;
    }
  }

  Future<void> _stopServer({required bool force}) async {
    await _collectionChanges?.cancel();
    _collectionChanges = null;
    _discoveryResponder?.stop();
    _discoveryResponder = null;
    _tracksByWork.clear();
    _groupKeyByWorkId.clear();
    _filePathByFileId.clear();
    _trackDurationByPath.clear();
    _missingFileIdLookups.clear();
    _inFlightFileRecoveries.clear();
    _indexedRevision = null;
    final server = _httpServer;
    _httpServer = null;
    _workCatalog = null;
    if (server != null) {
      try {
        final pending = Map.of(_uploads);
        for (final upload in pending.keys) {
          upload.cancel();
        }
        await Future.wait([
          server.close(force: force || Platform.isAndroid),
          ...pending.values,
        ]);
      } on Object {
        // Ignore socket teardown races during shutdown.
      }
      if (Platform.isAndroid) {
        await NetworkPlatformService().setLanSharing(false);
      }
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    try {
      final segments = request.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (segments.length >= 3 &&
          segments[0] == 'api' &&
          segments[1] == 'v1' &&
          segments[2] == 'info' &&
          request.method == 'GET') {
        _writeJson(response, HttpStatus.ok, <String, Object?>{
          'serverId': _serverId,
          'name': _serverName,
          'port': _httpServer?.port ?? _settings.port,
          'authRequired': _settings.requireAccessCode,
          'allowSync': _settings.allowSync,
          'allowEdit': _settings.allowRemoteEdit,
          'allowMetadataEdit': _settings.allowRemoteMetadataEdit,
          'pairing': pairing.accept != null,
          'openPairing': pairing.accept != null && !_settings.requireAccessCode,
          'proof': ?pairing.answer(_serverId, request.uri.queryParameters),
          'protocolVersion': 1,
        });
        return;
      }

      if (request.method == 'POST' && request.uri.path == '/api/v1/pair') {
        await _handlePair(request);
        return;
      }

      if (_settings.requireAccessCode && !_isAuthorized(request)) {
        response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Bearer realm="DoujinAudioLAN"',
        );
        _writeError(response, HttpStatus.unauthorized, 'unauthorized');
        return;
      }

      if (segments.length >= 3 && segments[0] == 'api' && segments[1] == 'v1') {
        final resource = segments[2];
        final method = request.method;
        if (resource == 'works') {
          if (segments.length == 3) {
            if (method == 'HEAD') {
              response.statusCode = HttpStatus.noContent;
              await response.close();
              return;
            }
            if (method == 'GET') {
              await _handleListWorks(request);
              return;
            }
          } else if (segments.length == 5) {
            final workId = segments[3];
            final action = segments[4];
            if (action == 'tree' && method == 'GET') {
              await _handleWorkTree(request, workId);
              return;
            }
            if (action == 'detail' && method == 'PUT') {
              await _handleUpdateWorkDetail(request, workId);
              return;
            }
            if (action == 'review' && method == 'PUT') {
              await _handleUpdateWorkReview(request, workId);
              return;
            }
            if (action == 'entry-rename' && method == 'POST') {
              await _handleRenameWorkEntry(request, workId);
              return;
            }
            if (action == 'cover' && method == 'POST') {
              await _handleSetWorkCover(request, workId);
              return;
            }
          } else if (segments.length == 4 && method == 'POST') {
            if (segments[3] == 'pin') {
              await _handleTogglePinWorks(request);
              return;
            }
            if (segments[3] == 'remove') {
              await _handleRemoveWorks(request);
              return;
            }
            if (segments[3] == 'upload') {
              if (_disposed || _httpServer == null) {
                _writeError(
                  response,
                  HttpStatus.serviceUnavailable,
                  'server_stopping',
                );
                return;
              }
              response.deadline = uploadDeadline + const Duration(seconds: 2);
              final upload = LanUploadTransfer(
                idleTimeout: uploadIdleTimeout,
                deadline: uploadDeadline,
              );
              final done = Completer<void>();
              _uploads[upload] = done.future;
              try {
                await _handleUploadWorkFile(request, upload);
              } finally {
                try {
                  await upload.dispose();
                } finally {
                  unawaited(_uploads.remove(upload));
                  done.complete();
                }
              }
              return;
            }
          }
        } else if (resource == 'covers' &&
            segments.length == 4 &&
            (method == 'GET' || method == 'HEAD')) {
          await _handleCover(request, segments[3]);
          return;
        } else if (resource == 'stream' &&
            (segments.length == 4 || segments.length == 5) &&
            (method == 'GET' || method == 'HEAD')) {
          await _handleStreamFile(request, segments[3]);
          return;
        } else if (resource == 'sync' &&
            segments.length == 4 &&
            segments[3] == 'exchange' &&
            method == 'POST') {
          await _handleSyncExchange(request);
          return;
        }
      }

      _writeError(response, HttpStatus.notFound, 'not_found');
    } on Object catch (error, stack) {
      AppLogService.warning(
        'lan_media_server_request_failed',
        error: error,
        stackTrace: stack,
      );
      try {
        _writeError(response, HttpStatus.internalServerError, 'internal_error');
      } on Object {
        // Response headers may have already been flushed mid-stream.
        try {
          await response.close();
        } on Object {
          // Ignore secondary socket close failure after client disconnect.
        }
      }
    }
  }

  Set<String> _currentPinnedNormalizedPaths() {
    final external = _readPinnedPaths?.call();
    if (external != null) {
      return external.map(PathMatcher.normalize).toSet();
    }
    return _fallbackPinnedNormalizedPaths;
  }

  Future<Map<String, Object?>?> _serializeWork(
    String groupKey, {
    required String workId,
    Set<String>? pinnedPaths,
    Map<String, String> bindings = const {},
    VoidCallback? onDetailUnavailable,
  }) async {
    final tracks = _workTracks(groupKey);
    if (tracks.isEmpty) return null;
    final firstTrack = tracks.first;
    if (firstTrack.isRemoteMedia) return null;

    final target = _detailTargetForTrack(firstTrack, groupKey);
    var detail = _library.resolvedAudioDetail(target);
    if (detail == null) {
      try {
        detail = (await _library.loadAudioDetail(target)).detail;
      } on Object {
        detail = null;
        onDetailUnavailable?.call();
      }
    }

    final rjCode =
        AudioDetail.findRjCodeInText(detail?.rjCode ?? '') ??
        AudioDetail.findRjCodeInText(firstTrack.groupSubtitle) ??
        AudioDetail.findRjCodeInText(firstTrack.groupTitle) ??
        AudioDetail.findRjCodeInText(groupKey) ??
        '';
    final title = (detail?.workTitle.trim().isNotEmpty == true)
        ? detail!.workTitle.trim()
        : (!firstTrack.isSingle || firstTrack.groupTitle.trim().isEmpty
              ? PathDisplay.folderName(groupKey)
              : firstTrack.groupTitle.trim());
    final circle = detail?.circleName.trim() ?? '';
    final totalDurationMs =
        detail?.duration != null && detail!.duration! > Duration.zero
        ? detail.duration!.inMilliseconds
        : tracks.fold<int>(0, (sum, t) => sum + t.duration.inMilliseconds);

    int? addedAtMs;
    int? lastPlayedAtMs;
    for (final t in tracks) {
      final scannedAt = t.scannedAt?.millisecondsSinceEpoch;
      final playedAt = t.lastPlayedAt?.millisecondsSinceEpoch;
      if (scannedAt != null && (addedAtMs == null || scannedAt < addedAtMs)) {
        addedAtMs = scannedAt;
      }
      if (playedAt != null &&
          (lastPlayedAtMs == null || playedAt > lastPlayedAtMs)) {
        lastPlayedAtMs = playedAt;
      }
      if (t.duration > Duration.zero) {
        _trackDurationByPath[PathMatcher.normalize(t.path)] = t.duration;
      }
    }

    final hasCover =
        !firstTrack.isSingle ||
        (detail?.cardCoverPath?.trim().isNotEmpty == true) ||
        (firstTrack.manualCoverPath?.trim().isNotEmpty == true) ||
        (firstTrack.coverCachePath?.trim().isNotEmpty == true) ||
        _tryResolvedCoverForTrack(firstTrack) != null;

    final pinnedSet = pinnedPaths ?? _currentPinnedNormalizedPaths();
    final checkPath = firstTrack.isSingle ? firstTrack.path : groupKey;
    final isPinned = pinnedSet.contains(PathMatcher.normalize(checkPath));
    final reviewText = detail?.reviewText ?? '';

    return <String, Object?>{
      'workId': workId,
      if (_settings.allowSync)
        'collectionId':
            bindings[collectionTargetKey(target)] ?? 'local:lan:$workId',
      'rjCode': rjCode,
      'title': title,
      'folderName': PathDisplay.folderName(checkPath),
      'circleName': circle,
      'voiceActors': detail?.voiceActors ?? const <String>[],
      'tags': detail?.tags.isNotEmpty == true ? detail!.tags : firstTrack.tags,
      if (detail?.releaseDate != null)
        'releaseDateMs': detail!.releaseDate!.millisecondsSinceEpoch,
      'addedAtMs': ?addedAtMs,
      'lastPlayedAtMs': ?lastPlayedAtMs,
      'durationMs': totalDurationMs,
      'trackCount': tracks.length,
      if (detail?.salesCount != null) 'salesCount': detail!.salesCount,
      if (detail?.rating != null) 'rating': detail!.rating,
      if (detail?.listenStatus != null)
        'listenStatus': detail!.listenStatus!.wireValue,
      if (detail?.userRating != null) 'userRating': detail!.userRating,
      if (reviewText.trim().isNotEmpty) ...<String, Object?>{
        'reviewText': reviewText,
        'hasReviewNote': true,
      },
      'reviewUpdatedAtMs': detail?.reviewUpdatedAt?.millisecondsSinceEpoch ?? 0,
      'detailUpdatedAtMs': detail?.updatedAt?.millisecondsSinceEpoch ?? 0,
      if (isPinned) 'isPinned': true,
      'hasSubtitle': tracks.any(
        (t) => t.lyricsPath != null && t.lyricsPath!.trim().isNotEmpty,
      ),
      if (hasCover) 'coverPath': '/api/v1/covers/$workId',
      'updatedAtMs': detail?.updatedAt?.millisecondsSinceEpoch ?? 0,
    };
  }

  Future<void> _handleListWorks(HttpRequest request) async {
    final revision = (
      _library.contentRevision,
      _library.detailCacheService.revision,
      _library.coverGeneration,
      _library.playbackTimeRevision,
    );
    final pinned = _currentPinnedNormalizedPaths();
    final catalog = _workCatalog;
    final future =
        catalog != null &&
            catalog.revision == revision &&
            setEquals(catalog.pinned, pinned)
        ? catalog.bytes
        : _buildWorkCatalog(revision, pinned);
    final bytes = await future;
    _writeJsonBytes(request.response, HttpStatus.ok, bytes);
  }

  Future<Uint8List> _buildWorkCatalog(
    (int, int, int, int) revision,
    Set<String> pinned,
  ) {
    final pinnedSnapshot = Set<String>.unmodifiable(pinned);
    var incomplete = false;
    late final Future<Uint8List> bytes;
    bytes =
        _serializeWorkCatalog(
          pinned: pinnedSnapshot,
          onDetailUnavailable: () => incomplete = true,
        ).then(
          (value) {
            if (incomplete && identical(_workCatalog?.bytes, bytes)) {
              _workCatalog = null;
            }
            return value;
          },
          onError: (Object error, StackTrace stack) {
            if (identical(_workCatalog?.bytes, bytes)) _workCatalog = null;
            Error.throwWithStackTrace(error, stack);
          },
        );
    _workCatalog = (revision: revision, pinned: pinnedSnapshot, bytes: bytes);
    return bytes;
  }

  Future<Uint8List> _serializeWorkCatalog({
    required Set<String> pinned,
    required VoidCallback onDetailUnavailable,
  }) async {
    final works = <Map<String, Object?>>[];
    final bindings = await _collectionBindings();
    _populateWorkIndex();
    final worksById = _groupKeyByWorkId.entries.toList(growable: false);
    const batchSize = 32;
    for (var start = 0; start < worksById.length; start += batchSize) {
      final end = min(start + batchSize, worksById.length);
      final slice = worksById.getRange(start, end).toList(growable: false);
      final coldTargets = <AudioDetailTarget>[];
      for (final entry in slice) {
        final tracks = _workTracks(entry.value);
        if (tracks.isEmpty || tracks.first.isRemoteMedia) continue;
        final target = _detailTargetForTrack(tracks.first, entry.value);
        if (_library.resolvedAudioDetail(target) == null) {
          coldTargets.add(target);
        }
      }
      if (coldTargets.length > 1) {
        try {
          await _library.detailCacheService.loadMany(coldTargets);
        } on Object {
          // Individual work serialization still falls back gracefully.
        }
      }
      final batch = await Future.wait(
        slice.map(
          (entry) => _serializeWork(
            entry.value,
            workId: entry.key,
            pinnedPaths: pinned,
            bindings: bindings,
            onDetailUnavailable: onDetailUnavailable,
          ),
        ),
      );
      works.addAll(batch.nonNulls);
      if (end < worksById.length) await Future<void>.delayed(Duration.zero);
    }

    final body = <String, Object?>{'works': works};
    return works.length >= batchSize
        ? compute(_encodeJson, body)
        : _encodeJson(body);
  }

  Future<Map<String, String>> _collectionBindings() async {
    if (!_settings.allowSync || _collectionStore == null) return const {};
    return _collectionStore.readBindingIds();
  }

  static AudioDetailTarget _detailTargetForTrack(
    MusicTrack firstTrack,
    String groupKey,
  ) => firstTrack.isSingle
      ? AudioDetailTarget.singleAudioFile(firstTrack.path)
      : AudioDetailTarget.libraryRootFolder(groupKey);

  bool _ensureEditEnabled(HttpResponse response, {bool metadataOnly = false}) {
    if (_settings.allowRemoteEdit ||
        (metadataOnly && _settings.allowRemoteMetadataEdit)) {
      return true;
    }
    _writeError(response, HttpStatus.forbidden, 'edit_disabled');
    return false;
  }

  Future<Uint8List?> _readCappedBody(
    HttpRequest request, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    if (request.contentLength > maxBytes) {
      _writeError(
        request.response,
        HttpStatus.requestEntityTooLarge,
        'payload_too_large',
      );
      return null;
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in request.timeout(timeout)) {
      total += chunk.length;
      if (total > maxBytes) {
        _writeError(
          request.response,
          HttpStatus.requestEntityTooLarge,
          'payload_too_large',
        );
        return null;
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<Map<String, Object?>?> _readJsonBody(
    HttpRequest request, {
    int maxBytes = 8 * 1024 * 1024,
  }) async {
    final bytes = await _readCappedBody(
      request,
      maxBytes: maxBytes,
      timeout: const Duration(seconds: 20),
    );
    if (bytes == null) return null;
    final rawText = utf8.decode(bytes);
    if (rawText.trim().isEmpty) return const <String, Object?>{};
    final decoded = jsonDecode(rawText);
    if (decoded is! Map) {
      _writeError(request.response, HttpStatus.badRequest, 'invalid_json');
      return null;
    }
    return Map<String, Object?>.from(decoded);
  }

  String? _resolveActiveGroupKey(String workId) {
    _ensureWorkIndex();
    return _groupKeyByWorkId[workId];
  }

  Future<
    ({Map<String, Object?> body, String groupKey, AudioDetailTarget? target})?
  >
  _prepareWorkMutation(
    HttpRequest request,
    String workId, {
    int maxBytes = 8 * 1024 * 1024,
    bool requireTarget = false,
    bool metadataOnly = false,
  }) async {
    if (!_ensureEditEnabled(request.response, metadataOnly: metadataOnly)) {
      return null;
    }
    final body = await _readJsonBody(request, maxBytes: maxBytes);
    if (body == null) return null;
    final groupKey = _resolveActiveGroupKey(workId);
    if (groupKey == null) {
      _writeError(request.response, HttpStatus.notFound, 'work_not_found');
      return null;
    }
    if (!requireTarget) {
      return (body: body, groupKey: groupKey, target: null);
    }
    final tracks = _workTracks(groupKey);
    if (tracks.isEmpty) {
      _writeError(request.response, HttpStatus.notFound, 'work_empty');
      return null;
    }
    return (
      body: body,
      groupKey: groupKey,
      target: _detailTargetForTrack(tracks.first, groupKey),
    );
  }

  String? _resolveValidatedRelativePath(
    HttpResponse response,
    String groupKey,
    Map<String, Object?> body, {
    bool forbidRoot = false,
    bool requireImageExtension = false,
  }) {
    final relRaw = body['relativePath']?.toString().trim() ?? '';
    final relSegments = relRaw
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (relSegments.isEmpty || relSegments.any((s) => s == '.' || s == '..')) {
      _writeError(response, HttpStatus.badRequest, 'invalid_argument');
      return null;
    }
    final resolved = PathMatcher.normalize(
      path.joinAll(<String>[groupKey, ...relSegments]),
    );
    if (!PathMatcher.isWithinOrEqual(resolved, groupKey) ||
        (forbidRoot && PathMatcher.equalsNormalized(resolved, groupKey)) ||
        !_library.isActiveAllowedFileSystemPath(resolved) ||
        (requireImageExtension &&
            !_imageExtensions.contains(
              path.extension(resolved).toLowerCase(),
            ))) {
      _writeError(response, HttpStatus.forbidden, 'forbidden_path');
      return null;
    }
    return resolved;
  }

  Future<List<String>?> _readMutationWorkIds(HttpRequest request) async {
    if (!_ensureEditEnabled(request.response)) return null;
    final body = await _readJsonBody(request);
    if (body == null) return null;
    final workIds = _tryParseNonEmptyStrings(body['workIds']);
    if (workIds == null || workIds.isEmpty) {
      _writeError(request.response, HttpStatus.badRequest, 'invalid_argument');
      return null;
    }
    return workIds;
  }

  Future<void> _writeSerializedWork(
    HttpResponse response,
    String groupKey,
  ) async {
    _writeJson(response, HttpStatus.ok, <String, Object?>{
      'work': await _serializeWork(
        groupKey,
        workId: _idForPath('work', groupKey),
        bindings: await _collectionBindings(),
      ),
    });
  }

  Future<void> _handleUpdateWorkDetail(
    HttpRequest request,
    String workId,
  ) async {
    final prepared = await _prepareWorkMutation(
      request,
      workId,
      maxBytes: 32 * 1024 * 1024,
      requireTarget: true,
      metadataOnly: true,
    );
    if (prepared == null) return;
    final body = prepared.body;
    var groupKey = prepared.groupKey;
    var detail = (await _library.loadAudioDetail(prepared.target!)).detail;

    final newFolderName = body['newFolderName']?.toString().trim() ?? '';
    if (!_ensureEditEnabled(request.response, metadataOnly: newFolderName.isEmpty)) {
      return;
    }
    final parsedVoiceActors = body.containsKey('voiceActors')
        ? _tryParseNonEmptyStrings(body['voiceActors'])
        : null;
    final parsedTags = body.containsKey('tags')
        ? _tryParseNonEmptyStrings(body['tags'])
        : null;
    if ((body.containsKey('voiceActors') && parsedVoiceActors == null) ||
        (body.containsKey('tags') && parsedTags == null)) {
      _writeError(request.response, HttpStatus.badRequest, 'invalid_argument');
      return;
    }
    final rjCode = body['rjCode']?.toString().trim() ?? detail.rjCode;
    final workTitle = body['title']?.toString().trim() ?? detail.workTitle;
    final circleName =
        body['circleName']?.toString().trim() ?? detail.circleName;
    final voiceActors = parsedVoiceActors ?? detail.voiceActors;
    final tags = parsedTags ?? detail.tags;
    final releaseDate = body.containsKey('releaseDateMs')
        ? (body['releaseDateMs'] == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(
                  (body['releaseDateMs'] as num).toInt(),
                ))
        : detail.releaseDate;
    final duration = body.containsKey('durationMs')
        ? (body['durationMs'] == null || (body['durationMs'] as num) <= 0
              ? null
              : Duration(milliseconds: (body['durationMs'] as num).toInt()))
        : detail.duration;
    final salesCount = body.containsKey('salesCount')
        ? (body['salesCount'] as num?)?.toInt()
        : detail.salesCount;
    final rating = body.containsKey('rating')
        ? (body['rating'] as num?)?.toDouble()
        : detail.rating;
    final preserveDuration = body['preserveDuration'] == true;

    final coverBase64 = body['coverBytesBase64']?.toString() ?? '';
    Uint8List? bytes;
    String? mime;
    if (coverBase64.isNotEmpty) {
      try {
        bytes = base64Decode(coverBase64);
        mime = await validatedRemoteCoverMime(bytes);
      } on FormatException {
        mime = null;
      }
      if (mime == null || !detail.target.isLibraryRootFolder) {
        _writeError(request.response, HttpStatus.badRequest, 'invalid_cover');
        return;
      }
    }

    var renamed = false;
    var committed = false;
    final currentName = PathDisplay.fileName(
      detail.target.targetPath,
      withoutExtension: !detail.target.isLibraryRootFolder,
    );
    try {
      if (newFolderName.isNotEmpty && newFolderName != currentName) {
        try {
          final renameResult = await _library.renameAudioDetailTargetToName(
            detail,
            newFolderName,
            onRenamed: _onPathRenamed,
          );
          renamed = renameResult.renamed;
          detail = renameResult.detail;
          groupKey = PathMatcher.normalize(detail.target.targetPath);
          _populateWorkIndex();
        } on AudioDetailRenameException catch (error) {
          _writeError(request.response, HttpStatus.conflict, error.reason);
          return;
        } on FileSystemException {
          _writeError(request.response, HttpStatus.conflict, 'renameFailed');
          return;
        }
      }

      if (bytes != null && mime != null) {
        final extension = extensionForCoverMimeType(mime);
        final folder = detail.target.targetPath;
        final name = 'cover.$extension';
        final String displayPath;
        String? sourcePath;
        if (PathMatcher.isContentUri(folder)) {
          final saved = await _documents.writeFileBytesToFolder(
            folder: folder,
            name: name,
            bytes: bytes,
            mimeType: mime,
          );
          if (saved == null) {
            _writeError(
              request.response,
              HttpStatus.conflict,
              'cover_save_failed',
            );
            return;
          }
          displayPath = saved.displayPath;
          sourcePath = saved.sourcePath;
        } else {
          final file = File(path.join(folder, name));
          if (!_library.isActiveAllowedFileSystemPath(file.path)) {
            _writeError(request.response, HttpStatus.forbidden, 'invalid_path');
            return;
          }
          await file.writeAsBytes(bytes, flush: true);
          displayPath = file.path;
        }
        final savedCover = await _library.setFolderManualCover(
          folder,
          displayPath,
          sourcePath: sourcePath,
          newlySaved: true,
        );
        if (savedCover == null) {
          _writeError(
            request.response,
            HttpStatus.conflict,
            'cover_save_failed',
          );
          return;
        }
        detail = detail.copyWith(
          cardCoverPath: savedCover,
          cardCoverSelected: true,
        );
      }

      final saved = await _library.saveAudioDetail(
        detail.copyWith(
          rjCode: rjCode,
          workTitle: workTitle,
          circleName: circleName,
          voiceActors: voiceActors,
          tags: tags,
          releaseDate: releaseDate,
          duration: duration,
          salesCount: salesCount,
          rating: rating,
        ),
        preserveExistingDuration: preserveDuration,
      );
      // The catalog has committed even when the optional folder backup failed.
      committed = true;
      if (saved.documentFailed) {
        AppLogService.warning(
          'lan_detail_backup_failed',
          error: saved.documentError,
        );
      }
    } finally {
      if (renamed && !committed) {
        try {
          await _library.renameAudioDetailTargetToName(
            detail,
            currentName,
            onRenamed: _onPathRenamed,
          );
        } catch (error, stack) {
          AppLogService.error(
            'lan_detail_rename_rollback_failed',
            error: error,
            stackTrace: stack,
          );
        } finally {
          _populateWorkIndex();
        }
      }
    }
    await _writeSerializedWork(request.response, groupKey);
  }

  Future<void> _handleUpdateWorkReview(
    HttpRequest request,
    String workId,
  ) async {
    final prepared = await _prepareWorkMutation(
      request,
      workId,
      requireTarget: true,
    );
    if (prepared == null) return;
    final body = prepared.body;

    await _library.saveAudioUserReview(
      prepared.target!,
      listenStatus: WorkListenStatus.tryFromWireValue(
        body['listenStatus']?.toString(),
      ),
      userRating: (body['userRating'] as num?)?.toInt(),
      reviewText: body['reviewText']?.toString() ?? '',
    );
    await _writeSerializedWork(request.response, prepared.groupKey);
  }

  Future<void> _handleRenameWorkEntry(
    HttpRequest request,
    String workId,
  ) async {
    final prepared = await _prepareWorkMutation(request, workId);
    if (prepared == null) return;
    final body = prepared.body;
    final newName = body['newName']?.toString().trim() ?? '';
    if (newName.isEmpty) {
      _writeError(request.response, HttpStatus.badRequest, 'invalid_argument');
      return;
    }
    final entryPath = _resolveValidatedRelativePath(
      request.response,
      prepared.groupKey,
      body,
      forbidRoot: true,
    );
    if (entryPath == null) return;

    try {
      await _library.renameWorkEntryToName(
        libraryRootPath: prepared.groupKey,
        entryPath: entryPath,
        targetName: newName,
        isMedia: body['isMedia'] == true,
        isDirectory: body['isDirectory'] == true,
        onRenamed: _onPathRenamed,
      );
      _writeJson(request.response, HttpStatus.ok, const <String, Object?>{
        'ok': true,
      });
    } on AudioDetailRenameException catch (error) {
      _writeError(request.response, HttpStatus.conflict, error.reason);
    } on FileSystemException {
      _writeError(request.response, HttpStatus.conflict, 'renameFailed');
    }
  }

  Future<void> _handleSetWorkCover(HttpRequest request, String workId) async {
    final prepared = await _prepareWorkMutation(request, workId);
    if (prepared == null) return;
    final imagePath = _resolveValidatedRelativePath(
      request.response,
      prepared.groupKey,
      prepared.body,
      requireImageExtension: true,
    );
    if (imagePath == null) return;

    await _library.setFolderManualCover(prepared.groupKey, imagePath);
    await _writeSerializedWork(request.response, prepared.groupKey);
  }

  Future<void> _handleTogglePinWorks(HttpRequest request) async {
    final workIds = await _readMutationWorkIds(request);
    if (workIds == null) return;

    _ensureWorkIndex();
    final targetPaths = <String>[];
    for (final id in workIds) {
      final gk = _groupKeyByWorkId[id];
      if (gk == null) continue;
      final tracks = _workTracks(gk);
      if (tracks.isEmpty) continue;
      targetPaths.add(tracks.first.isSingle ? tracks.first.path : gk);
    }
    if (targetPaths.isNotEmpty) {
      if (_togglePinnedPaths != null) {
        await _togglePinnedPaths(targetPaths);
      } else {
        final normalizedTargets = targetPaths
            .map(PathMatcher.normalize)
            .toList();
        final allPinned = normalizedTargets.every(
          _fallbackPinnedNormalizedPaths.contains,
        );
        if (allPinned) {
          _fallbackPinnedNormalizedPaths.removeAll(normalizedTargets);
        } else {
          _fallbackPinnedNormalizedPaths.addAll(normalizedTargets);
        }
      }
    }

    final pinnedPaths = _currentPinnedNormalizedPaths();
    final pinnedWorkIds = <String>[
      for (final entry in _groupKeyByWorkId.entries)
        if (pinnedPaths.contains(PathMatcher.normalize(entry.value))) entry.key,
    ];
    _writeJson(request.response, HttpStatus.ok, <String, Object?>{
      'pinnedWorkIds': pinnedWorkIds,
    });
  }

  static const _backupSuffix = '.doujin.replace.bak';
  static const _replacementKey = 'lan_pending_replacement_v1';
  Future<void> _replacementTail = Future.value();

  // Only the short rename transaction owns the durable recovery pointer.
  // Transfers to different destinations still stream concurrently.
  Future<void> _commitUpload(
    File part,
    File destination,
    LanUploadTransfer upload,
  ) async {
    final previous = _replacementTail;
    final done = Completer<void>();
    _replacementTail = done.future;
    try {
      await previous;
      upload.checkActive();
      final exists = await destination.exists();
      upload.checkActive();
      if (!exists) {
        await part.rename(destination.path);
        return;
      }
      await _recoverPendingReplacement();
      final backup = await _allocateUniqueReplacementBackup(destination);
      final journal = jsonEncode(<String, String>{
        'destination': destination.path,
        'backup': backup.path,
        'part': part.path,
      });
      if (!await AppPreferences.setString(_replacementKey, journal)) {
        throw FileSystemException(
          'Cannot record LAN replacement',
          destination.path,
        );
      }
      try {
        upload.checkActive();
        await destination.rename(backup.path);
        await part.rename(destination.path);
      } finally {
        await _recoverReplacementTransaction(
          destination: destination,
          backup: backup,
          part: part,
        );
        await AppPreferences.remove(_replacementKey);
      }
    } finally {
      done.complete();
    }
  }

  Future<File> _allocateUniqueReplacementBackup(File destination) async {
    for (var attempt = 0; attempt < 8; attempt++) {
      final candidate = File(
        '${destination.path}.${_generateRandomHex(12)}$_backupSuffix',
      );
      if (await FileSystemEntity.type(candidate.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return candidate;
      }
    }
    throw FileSystemException(
      'Unable to allocate unique LAN replacement backup path',
      destination.path,
    );
  }

  Future<void> _recoverPendingReplacement() async {
    final pending = await AppPreferences.getString(
      _replacementKey,
      throwOnError: true,
    );
    if (pending == null || pending.isEmpty) return;
    late final File destination;
    late final File backup;
    File? part;
    if (pending.startsWith('{')) {
      final decoded = jsonDecode(pending);
      if (decoded is! Map<String, dynamic>) {
        throw FileSystemException('Invalid LAN replacement journal', pending);
      }
      final destPath = decoded['destination'];
      final backupPath = decoded['backup'];
      final partPath = decoded['part'];
      if (destPath is! String ||
          backupPath is! String ||
          (partPath != null && partPath is! String)) {
        throw FileSystemException('Invalid LAN replacement journal', pending);
      }
      destination = File(destPath);
      backup = File(backupPath);
      if (partPath is String && partPath.isNotEmpty) {
        part = File(partPath);
      }
    } else {
      // Legacy plain-path journal compatibility.
      destination = File(pending);
      backup = File('${destination.path}$_backupSuffix');
    }
    Future<void> verifySameCanonicalParent(File candidate) async {
      if (!path.isAbsolute(candidate.path) ||
          !path.equals(
            await candidate.parent.resolveSymbolicLinks(),
            destination.parent.path,
          )) {
        throw FileSystemException(
          'Invalid LAN replacement path',
          candidate.path,
        );
      }
    }

    await verifySameCanonicalParent(destination);
    await verifySameCanonicalParent(backup);
    if (part != null) await verifySameCanonicalParent(part);
    await _recoverReplacementTransaction(
      destination: destination,
      backup: backup,
      part: part,
    );
    await AppPreferences.remove(_replacementKey);
  }

  static Future<void> _recoverReplacementTransaction({
    required File destination,
    required File backup,
    File? part,
  }) async {
    if (await FileSystemEntity.type(backup.path, followLinks: false) ==
        FileSystemEntityType.file) {
      final type = await FileSystemEntity.type(
        destination.path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) {
        await backup.rename(destination.path);
      } else if (type == FileSystemEntityType.file) {
        await backup.delete();
      } else {
        throw FileSystemException(
          'Unexpected LAN replacement target',
          destination.path,
        );
      }
    }
    if (part != null &&
        await FileSystemEntity.type(part.path, followLinks: false) ==
            FileSystemEntityType.file) {
      await part.delete();
    }
  }

  Future<void> _handleUploadWorkFile(
    HttpRequest request,
    LanUploadTransfer upload,
  ) async {
    final response = request.response;
    if (!_settings.allowRemoteEdit) {
      _writeError(response, HttpStatus.forbidden, 'remote_edit_disabled');
      return;
    }
    // Never permit anonymous unauthenticated file writes even when browsing
    // access code is disabled.
    if (!_settings.requireAccessCode || !_isAuthorized(request)) {
      response.headers.set(
        HttpHeaders.wwwAuthenticateHeader,
        'Bearer realm="DoujinAudioLAN"',
      );
      _writeError(response, HttpStatus.unauthorized, 'upload_auth_required');
      return;
    }
    final rawWorkFolder =
        request.headers.value('x-work-folder')?.trim() ?? '';
    final rawRelativePath =
        request.headers.value('x-relative-path')?.trim() ?? '';
    if (rawWorkFolder.isEmpty || rawRelativePath.isEmpty) {
      _writeError(response, HttpStatus.badRequest, 'missing_upload_headers');
      return;
    }
    String decodeHeader(String value) {
      try {
        return Uri.decodeComponent(value);
      } on ArgumentError {
        return value;
      }
    }

    final workFolder = decodeHeader(rawWorkFolder);
    final relativePath = decodeHeader(rawRelativePath).replaceAll('\\', '/');
    final invalidChars = RegExp(r'[<>:"|?*\x00]');
    if (workFolder.contains('/') ||
        workFolder.contains('\\') ||
        workFolder == '.' ||
        workFolder == '..' ||
        invalidChars.hasMatch(workFolder)) {
      _writeError(response, HttpStatus.badRequest, 'invalid_work_folder');
      return;
    }
    final relSegments = relativePath
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (relSegments.isEmpty ||
        relSegments.any(
          (s) =>
              s == '.' ||
              s == '..' ||
              invalidChars.hasMatch(s) ||
              s.toLowerCase().endsWith(_backupSuffix) ||
              (Platform.isWindows && (s.endsWith('.') || s.endsWith(' '))),
        )) {
      _writeError(response, HttpStatus.badRequest, 'invalid_relative_path');
      return;
    }
    final targetRoot = _library.watchedFolders
        .where((folder) => !PathMatcher.isContentUri(folder))
        .firstOrNull;
    if (targetRoot == null || targetRoot.isEmpty) {
      _writeError(
        response,
        HttpStatus.preconditionFailed,
        'no_writable_library_root',
      );
      return;
    }
    final canonicalRoot = await Directory(targetRoot).resolveSymbolicLinks();
    final destination = path.normalize(
      path.joinAll([canonicalRoot, workFolder, ...relSegments]),
    );
    if (!path.isWithin(canonicalRoot, destination)) {
      _writeError(response, HttpStatus.badRequest, 'path_escape');
      return;
    }
    // Verify the deepest existing ancestor does not traverse out via symlinks/junctions.
    var probe = path.dirname(destination);
    while (probe.isNotEmpty && probe != path.dirname(probe)) {
      if (await FileSystemEntity.type(probe, followLinks: false) !=
          FileSystemEntityType.notFound) {
        final resolvedProbe = await Directory(probe).resolveSymbolicLinks();
        if (!PathMatcher.isWithinOrEqual(resolvedProbe, canonicalRoot)) {
          _writeError(response, HttpStatus.badRequest, 'path_escape');
          return;
        }
        break;
      }
      probe = path.dirname(probe);
    }

    if (request.contentLength > LanUploadTransfer.maxBytes) {
      _writeError(
        response,
        HttpStatus.requestEntityTooLarge,
        'upload_too_large',
      );
      return;
    }

    final lockKey = PathMatcher.equivalenceKey(destination);
    final previousLock = _inFlightUploads[lockKey];
    final releaseLock = Completer<void>();
    _inFlightUploads[lockKey] = releaseLock.future;
    try {
      if (previousLock != null) await previousLock;
      upload.checkActive();
      final destFile = File(destination);
      await destFile.parent.create(recursive: true);
      final resolvedParent = await destFile.parent.resolveSymbolicLinks();
      if (!PathMatcher.isWithinOrEqual(resolvedParent, canonicalRoot)) {
        _writeError(response, HttpStatus.badRequest, 'path_escape');
        return;
      }
      await _replacementTail;
      await _recoverPendingReplacement();
      if (await FileSystemEntity.type(destination, followLinks: false) ==
          FileSystemEntityType.link) {
        _writeError(response, HttpStatus.badRequest, 'path_escape');
        return;
      }
      upload.checkActive();
      final partFile = File('$destination.${_generateRandomHex(12)}.part');
      try {
        final sink = partFile.openWrite();
        try {
          await sink.addStream(upload.bind(request));
        } finally {
          await sink.close();
        }
        upload.checkActive();
        if (request.contentLength >= 0 &&
            upload.received != request.contentLength) {
          throw const HttpException('incomplete_upload');
        }
        await _commitUpload(partFile, destFile, upload);
      } finally {
        if (await partFile.exists()) await partFile.delete();
      }
      _workCatalog = null;
      _writeJson(response, HttpStatus.ok, <String, Object?>{
        'ok': true,
        'workFolder': workFolder,
        'relativePath': relSegments.join('/'),
        'bytes': upload.received,
      });
    } on TimeoutException {
      response.deadline = const Duration(seconds: 2);
      response.persistentConnection = false;
      _writeError(response, HttpStatus.requestTimeout, 'upload_timeout');
      await response.done;
    } on HttpException catch (error) {
      response.deadline = const Duration(seconds: 2);
      response.persistentConnection = false;
      final status = error.message == 'upload_too_large'
          ? HttpStatus.requestEntityTooLarge
          : HttpStatus.badRequest;
      _writeError(response, status, error.message);
      await response.done;
    } finally {
      if (identical(_inFlightUploads[lockKey], releaseLock.future)) {
        unawaited(_inFlightUploads.remove(lockKey));
      }
      releaseLock.complete();
    }
  }

  Future<void> _handleRemoveWorks(HttpRequest request) async {
    final workIds = await _readMutationWorkIds(request);
    if (workIds == null) return;

    _ensureWorkIndex();
    var removedCount = 0;
    for (final id in workIds) {
      final gk = _groupKeyByWorkId[id];
      if (gk == null) continue;
      final tracks = _workTracks(gk);
      if (tracks.isEmpty) continue;
      final first = tracks.first;
      final result = first.isSingle
          ? await _library.removeTrack(first.path)
          : await _library.removeFolder(gk);
      if (result != null) {
        _groupKeyByWorkId.remove(id);
        removedCount++;
      }
    }
    _writeJson(request.response, HttpStatus.ok, <String, Object?>{
      'removedCount': removedCount,
    });
  }

  Future<void> _handleWorkTree(HttpRequest request, String workId) async {
    final resolvedGroup = _resolveActiveGroupKey(workId);
    if (resolvedGroup == null) {
      _writeError(request.response, HttpStatus.notFound, 'work_not_found');
      return;
    }

    final tracks = _workTracks(resolvedGroup);
    if (tracks.isEmpty) {
      _writeError(request.response, HttpStatus.notFound, 'work_empty');
      return;
    }
    for (final t in tracks) {
      if (t.duration > Duration.zero) {
        _trackDurationByPath[PathMatcher.normalize(t.path)] = t.duration;
      }
    }

    final first = tracks.first;
    if (PathMatcher.isContentUri(first.path) ||
        PathMatcher.isContentUri(resolvedGroup)) {
      _writeJson(request.response, HttpStatus.ok, {
        'tree': _documentTree(resolvedGroup, tracks),
      });
      return;
    }
    if (first.isSingle) {
      final file = File(first.path);
      if (!_library.isActiveAllowedFileSystemPath(file.path) ||
          !await file.exists()) {
        _writeError(request.response, HttpStatus.notFound, 'file_unavailable');
        return;
      }
      final node = await _buildFileNode(file);
      _writeJson(request.response, HttpStatus.ok, <String, Object?>{
        'tree': node == null ? const <Object?>[] : <Object?>[node],
      });
      return;
    }

    final rootDir = Directory(resolvedGroup);
    if (!_library.isActiveAllowedFileSystemPath(rootDir.path) ||
        !await rootDir.exists()) {
      _writeError(request.response, HttpStatus.notFound, 'folder_unavailable');
      return;
    }

    final tree = await _enumerateDirectoryNodes(rootDir, depth: 0);
    final body = <String, Object?>{'tree': tree.nodes};
    final bytes = tree.nodeCount >= 32
        ? await compute(_encodeJson, body)
        : _encodeJson(body);
    _writeJsonBytes(request.response, HttpStatus.ok, bytes);
  }

  List<Map<String, Object?>> _documentTree(String rootPath, List<MusicTrack> tracks) {
    final root = <Map<String, Object?>>[];
    final folders = <String, List<Map<String, Object?>>>{};
    final seen = <String>{};
    for (final track in tracks) {
      if (track.isRemoteMedia) continue;
      for (final uri in [track.path, ?track.lyricsPath]) {
        if (!seen.add(uri) ||
            (!PathMatcher.isContentUri(uri) &&
                !_library.isActiveAllowedFileSystemPath(uri))) {
          continue;
        }
        final fileName = PathDisplay.fileName(uri);
        final name =
            uri == track.path &&
                !isSupportedMediaFile(fileName) &&
                track.displayName.trim().isNotEmpty
            ? track.displayName
            : fileName;
        final type = uri == track.path
            ? (track.isVideo ? 'video' : 'audio')
            : 'text';
        var nodes = root;
        final relative = path.posix.relative(
          PathDisplay.displayPathFor(uri),
          from: PathDisplay.displayPathFor(rootPath),
        );
        var prefix = '';
        if (!track.isSingle &&
            !relative.startsWith('../') &&
            !path.posix.isAbsolute(relative)) {
          final segments = path.posix.split(relative);
          for (final segment in segments.take(segments.length - 1)) {
            prefix = '$prefix/$segment';
            nodes = folders.putIfAbsent(prefix, () {
              final children = <Map<String, Object?>>[];
              nodes.add({
                'hash': _idForPath('dir', '$rootPath$prefix'),
                'title': segment,
                'type': 'folder',
                'children': children,
              });
              return children;
            });
          }
        }
        nodes.add(
          _mediaNode(
            uri,
            name,
            type,
            uri == track.path ? track.fileSizeBytes : null,
          ),
        );
      }
    }
    return root;
  }

  Future<({List<Map<String, Object?>> nodes, int nodeCount})>
  _enumerateDirectoryNodes(Directory directory, {required int depth}) async {
    const empty = (nodes: <Map<String, Object?>>[], nodeCount: 0);
    if (depth > 16) return empty;
    List<FileSystemEntity> entities;
    try {
      entities = await directory.list(followLinks: false).toList();
    } on Object {
      return empty;
    }
    entities.sort((a, b) {
      final aDir = a is Directory;
      final bDir = b is Directory;
      if (aDir != bDir) return aDir ? -1 : 1;
      return compareNatural(path.basename(a.path), path.basename(b.path));
    });

    final nodes = <Map<String, Object?>>[];
    var descendantCount = 0;
    const statBatchSize = 16;
    final pendingFiles = <Future<Map<String, Object?>?>>[];
    for (final entity in entities) {
      final entityPath = PathMatcher.normalize(entity.path);
      if (!_library.isActiveAllowedFileSystemPath(entityPath)) continue;
      final baseName = path.basename(entityPath);
      if (baseName.startsWith('.')) continue;

      if (entity is Directory) {
        final children = await _enumerateDirectoryNodes(
          entity,
          depth: depth + 1,
        );
        if (children.nodes.isEmpty) continue;
        descendantCount += children.nodeCount;
        nodes.add(<String, Object?>{
          'hash': _idForPath('dir', entityPath),
          'title': baseName,
          'type': 'folder',
          'children': children.nodes,
        });
      } else if (entity is File) {
        pendingFiles.add(_buildFileNode(entity, normalizedPath: entityPath));
        if (pendingFiles.length == statBatchSize) {
          nodes.addAll((await Future.wait(pendingFiles)).nonNulls);
          pendingFiles.clear();
        }
      }
    }
    if (pendingFiles.isNotEmpty) {
      nodes.addAll((await Future.wait(pendingFiles)).nonNulls);
    }
    return (nodes: nodes, nodeCount: nodes.length + descendantCount);
  }

  Future<Map<String, Object?>?> _buildFileNode(
    File file, {
    String? normalizedPath,
  }) async {
    normalizedPath ??= PathMatcher.normalize(file.path);
    final fileName = path.basename(normalizedPath);
    final ext = path.extension(fileName).toLowerCase();

    final String? nodeType;
    if (isVideoMediaFile(normalizedPath)) {
      nodeType = 'video';
    } else if (isSupportedMediaFile(normalizedPath)) {
      nodeType = 'audio';
    } else if (supportedSubtitleExtensions.contains(ext) ||
        _textExtensions.contains(ext)) {
      nodeType = ext == '.pdf' ? 'pdf' : 'text';
    } else if (_imageExtensions.contains(ext)) {
      nodeType = 'image';
    } else {
      nodeType = null;
    }
    if (nodeType == null) return null;

    FileStat stat;
    try {
      // The file can change between library scans. Report its current size.
      stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
    } on Object {
      return null;
    }

    if (!_library.isActiveAllowedFileSystemPath(normalizedPath)) return null;
    return _mediaNode(normalizedPath, fileName, nodeType, stat.size);
  }

  Map<String, Object?> _mediaNode(
    String normalizedPath,
    String fileName,
    String nodeType,
    int? size,
  ) {
    final fileId = _registerAllowedFile(normalizedPath);
    final streamPath =
        '/api/v1/stream/$fileId/${Uri.encodeComponent(fileName)}';
    final duration = _trackDurationByPath[normalizedPath] ?? Duration.zero;
    return <String, Object?>{
      'hash': fileId,
      'title': fileName,
      'type': nodeType,
      'mediaStreamUrl': streamPath,
      'mediaDownloadUrl': streamPath,
      'duration': duration.inMilliseconds / 1000.0,
      'size': ?size,
      'children': const <Object?>[],
    };
  }

  Future<void> _writeNotFound(HttpResponse response) async {
    response.statusCode = HttpStatus.notFound;
    await response.close();
  }

  Future<void> _serveExistingFileOrNotFound(
    HttpRequest request,
    String filePath,
  ) async {
    final file = File(filePath);
    if (_library.watchedFolders.any((root) => path.isWithin(root, filePath))) {
      await _replacementTail;
      if (!_inFlightUploads.containsKey(PathMatcher.equivalenceKey(filePath))) {
        await _recoverPendingReplacement();
      }
    }
    if (!await file.exists()) {
      await _writeNotFound(request.response);
      return;
    }
    await _serveFileWithRange(request, file);
  }

  void _registerIfAllowed(String rawPath) {
    final normalized = PathMatcher.normalize(rawPath);
    if (PathMatcher.isContentUri(normalized) ||
        _library.isActiveAllowedFileSystemPath(normalized)) {
      _registerAllowedFile(normalized);
    }
  }

  static List<String>? _tryParseNonEmptyStrings(Object? raw) {
    if (raw == null) return const <String>[];
    if (raw is! List) return null;
    return raw
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
  }

  Future<void> _handleCover(HttpRequest request, String workId) async {
    final groupKey = _resolveActiveGroupKey(workId);
    if (groupKey == null) {
      await _writeNotFound(request.response);
      return;
    }
    final tracks = _workTracks(groupKey);
    final first = tracks.firstOrNull;
    String? coverPath;
    try {
      if (first != null && first.isSingle) {
        coverPath =
            _library.resolvedCoverPathForTrack(first) ??
            await _library.coverPathFutureForTrack(first);
      } else {
        final card = _library.resolvedPreparedWork(
          AudioDetailTarget.libraryRootFolder(groupKey),
        );
        for (final candidate in [card?.thumbnailPath, card?.coverPath]) {
          if (candidate != null && await File(candidate).exists()) {
            coverPath = candidate;
            break;
          }
        }
        coverPath ??= _library.resolvedCoverPathForFolder(groupKey) ??
            await _library.coverPathFutureForFolder(groupKey);
      }
    } on Object {
      // Fall back to direct filesystem cover lookup if artwork cache is not ready yet.
      coverPath = null;
    }
    if ((coverPath == null || coverPath.isEmpty) &&
        (first == null || !first.isSingle)) {
      coverPath = await _findDirectFolderCover(groupKey);
    }
    if (first != null &&
        coverPath != null &&
        PathMatcher.isContentUri(coverPath)) {
      await _serveDocument(request, coverPath);
      return;
    }
    if (coverPath == null ||
        coverPath.isEmpty ||
        PathMatcher.isRemoteUri(coverPath) ||
        PathMatcher.isContentUri(coverPath)) {
      await _writeNotFound(request.response);
      return;
    }
    await _serveExistingFileOrNotFound(request, coverPath);
  }

  Future<void> _handleStreamFile(HttpRequest request, String fileId) async {
    var filePath = _filePathByFileId[fileId];
    filePath ??= await _recoverAllowedFileById(fileId);
    if (filePath != null &&
        PathMatcher.isContentUri(filePath) &&
        (_library.trackByPath(filePath)?.isRemoteMedia == false ||
            _library.library.any(
              (t) => !t.isRemoteMedia && t.lyricsPath == filePath,
            ))) {
      await _serveDocument(request, filePath);
      return;
    }
    if (filePath == null || !_library.isActiveAllowedFileSystemPath(filePath)) {
      await _writeNotFound(request.response);
      return;
    }
    await _serveExistingFileOrNotFound(request, filePath);
  }

  Future<String?> _recoverAllowedFileById(String fileId) {
    final now = DateTime.now();
    final missedAt = _missingFileIdLookups[fileId];
    if (missedAt != null) {
      if (now.difference(missedAt) < _missingFileIdTtl) {
        return Future<String?>.value();
      }
      _missingFileIdLookups.remove(fileId);
    }
    final existing = _inFlightFileRecoveries[fileId];
    if (existing != null) return existing;
    late final Future<String?> recovery;
    recovery = _runRecoverAllowedFileById(fileId).whenComplete(() {
      if (identical(_inFlightFileRecoveries[fileId], recovery)) {
        _inFlightFileRecoveries.remove(fileId);
      }
    });
    _inFlightFileRecoveries[fileId] = recovery;
    return recovery;
  }

  Future<String?> _runRecoverAllowedFileById(String fileId) async {
    for (final track in _library.library) {
      if (track.isRemoteMedia) continue;
      _registerIfAllowed(track.path);
      final lyricsPath = track.lyricsPath?.trim();
      if (lyricsPath != null && lyricsPath.isNotEmpty) {
        _registerIfAllowed(lyricsPath);
      }
      final hit = _filePathByFileId[fileId];
      if (hit != null) return hit;
    }

    _ensureWorkIndex();
    for (final groupKey in _tracksByWork.keys.toList()) {
      final tracks = _workTracks(groupKey);
      if (tracks.isEmpty || tracks.first.isRemoteMedia) continue;
      final first = tracks.first;
      if (first.isSingle) continue;
      final rootDir = Directory(groupKey);
      if (!_library.isActiveAllowedFileSystemPath(rootDir.path) ||
          !await rootDir.exists()) {
        continue;
      }
      await _enumerateDirectoryNodes(rootDir, depth: 0);
      final hit = _filePathByFileId[fileId];
      if (hit != null) return hit;
    }
    final hit = _filePathByFileId[fileId];
    if (hit == null) {
      _missingFileIdLookups.remove(fileId);
      _missingFileIdLookups[fileId] = DateTime.now();
      while (_missingFileIdLookups.length > _maxMissingFileIdEntries) {
        _missingFileIdLookups.remove(_missingFileIdLookups.keys.first);
      }
    }
    return hit;
  }

  Future<void> _serveDocument(HttpRequest request, String uri) =>
      _documents.withLanDocument(
        uri,
        (length, read) =>
            _serveRange(request, PathDisplay.fileName(uri), length, read),
      );

  Future<void> _serveFileWithRange(HttpRequest request, File file) async {
    final stat = await file.stat();
    final headers = request.response.headers;
    headers.set(
      HttpHeaders.etagHeader,
      '"${stat.size.toRadixString(16)}-${stat.modified.millisecondsSinceEpoch.toRadixString(16)}"',
    );
    headers.set(
      HttpHeaders.lastModifiedHeader,
      HttpDate.format(stat.modified.toUtc()),
    );
    await _serveRange(request, file.path, stat.size, file.openRead);
  }

  Future<void> _serveRange(
    HttpRequest request,
    String name,
    int totalLength,
    Stream<List<int>> Function(int, int) read,
  ) async {
    final response = request.response;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      lookupMimeType(name) ?? 'application/octet-stream',
    );
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader == null || !rangeHeader.startsWith('bytes=')) {
      response.statusCode = HttpStatus.ok;
      response.contentLength = totalLength;
      if (request.method == 'HEAD' || totalLength == 0) {
        await response.close();
        return;
      }
      await response.addStream(read(0, totalLength));
      await response.close();
      return;
    }

    final parsedRange = _parseByteRange(rangeHeader, totalLength);
    if (parsedRange == null) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */$totalLength',
      );
      await response.close();
      return;
    }

    final (start, endInclusive) = parsedRange;
    final sliceLength = endInclusive - start + 1;
    response.statusCode = HttpStatus.partialContent;
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$endInclusive/$totalLength',
    );
    response.contentLength = sliceLength;
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    await response.addStream(read(start, endInclusive + 1));
    await response.close();
  }

  Future<void> _handlePair(HttpRequest request) async {
    final accept = pairing.accept;
    final address = request.connectionInfo?.remoteAddress;
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    final public = auth == null && !_settings.requireAccessCode;
    if (accept == null || address == null ||
        (!public && (_accessCode.isEmpty ||
            !_constantTimeEquals(auth ?? '', 'Bearer $_accessCode')))) {
      _writeError(request.response, HttpStatus.unauthorized, 'unauthorized');
      return;
    }
    final body = await _readJsonBody(request, maxBytes: 1024);
    if (body == null) return;
    final id = body['serverId'];
    final port = body['port'];
    final key = body['key'];
    if (id is! String || id == _serverId || key is! String ||
        !LanPairing.validOffer(id, key) || port is! int || port < 1 ||
        port > 65535 || body['recipient'] != _serverId) {
      _writeError(request.response, HttpStatus.badRequest, 'invalid_pair');
      return;
    }
    final peer = Uri(scheme: 'http', host: address.address, port: port);
    if (!await accept(peer, id, key, public)) {
      _writeError(request.response, HttpStatus.conflict, 'pair_unreachable');
      return;
    }
    _writeJson(request.response, HttpStatus.ok, {'serverId': _serverId});
  }

  Future<void> _handleSyncExchange(HttpRequest request) async {
    if (!_settings.allowSync) {
      _writeError(request.response, HttpStatus.forbidden, 'sync_disabled');
      return;
    }
    final bodyBytes = await _readCappedBody(
      request,
      maxBytes: 32 * 1024 * 1024,
      timeout: const Duration(seconds: 25),
    );
    if (bodyBytes == null) return;
    final responseBytes = await _syncService.exchangeSyncBytes(bodyBytes);
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream')
      ..contentLength = responseBytes.length
      ..add(responseBytes);
    await request.response.close();
  }

  void _ensureWorkIndex() {
    if (_indexedRevision != (_library.structureRevision, _library.contentRevision)) {
      _populateWorkIndex();
    }
  }

  List<MusicTrack> _workTracks(String root) {
    _ensureWorkIndex();
    return _tracksByWork[root] ?? const [];
  }

  void _populateWorkIndex() {
    _tracksByWork.clear();
    _groupKeyByWorkId.clear();
    _missingFileIdLookups.clear();
    _trackDurationByPath.clear();
    // Scanner groups describe audio directories. One local work can span
    // multiple discs, formats and bonus folders under the same root.
    for (final group in _library.activeGroupKeys) {
      String? folderRoot;
      for (final track in _library.tracksInGroup(group)) {
        if (track.isRemoteMedia) continue;
        final root = track.isSingle
            ? PathMatcher.normalize(track.path)
            : (folderRoot ??= PathMatcher.normalize(
                _library.audioDetailTargetForTrack(track).targetPath,
              ));
        (_tracksByWork[root] ??= []).add(track);
      }
    }
    for (final root in _tracksByWork.keys) {
      _groupKeyByWorkId[_idForPath('work', root)] = root;
    }
    _indexedRevision = (_library.structureRevision, _library.contentRevision);
  }

  String _registerAllowedFile(String normalizedFilePath) {
    final fileId = _idForPath('file', normalizedFilePath);
    _filePathByFileId.remove(fileId);
    _filePathByFileId[fileId] = normalizedFilePath;
    _missingFileIdLookups.remove(fileId);
    while (_filePathByFileId.length > _maxRegisteredFileIds) {
      _filePathByFileId.remove(_filePathByFileId.keys.first);
    }
    return fileId;
  }

  String? collectionIdForTarget(AudioDetailTarget target) {
    if (_serverId.isEmpty) return null;
    final root = PathMatcher.normalize(target.targetPath);
    return "local:lan:${_idForPath('work', root)}";
  }

  String _idForPath(String namespace, String value) {
    final digest = sha256.convert(
      utf8.encode('$_serverId:$namespace:${PathMatcher.equivalenceKey(value)}'),
    );
    return digest.toString().substring(0, 24);
  }

  bool _isAuthorized(HttpRequest request) {
    if (_accessCode.isEmpty) return false;
    final auth = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (!auth.startsWith('Bearer ')) return false;
    final candidate = auth.substring('Bearer '.length).trim();
    final paired = pairing.expectedToken(_serverId, candidate);
    return _constantTimeEquals(candidate, paired ?? _accessCode);
  }

  String? _tryResolvedCoverForTrack(MusicTrack track) {
    try {
      return _library.resolvedCoverPathForTrack(track);
    } on Object {
      return null;
    }
  }

  Future<String?> _findDirectFolderCover(String folderPath) async {
    if (!_library.isActiveAllowedFileSystemPath(folderPath)) return null;
    final dir = Directory(folderPath);
    if (!await dir.exists()) return null;
    final images = <File>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File &&
            _imageExtensions.contains(
              path.extension(entity.path).toLowerCase(),
            ) &&
            _library.isActiveAllowedFileSystemPath(entity.path)) {
          images.add(entity);
        }
      }
    } on Object {
      return null;
    }
    if (images.isEmpty) return null;
    images.sort(
      (a, b) => compareNatural(path.basename(a.path), path.basename(b.path)),
    );
    for (final preferred in const <String>[
      'cover',
      'folder',
      'main',
      'jacket',
      'samune',
    ]) {
      for (final img in images) {
        final stem = path.basenameWithoutExtension(img.path).toLowerCase();
        if (stem == preferred || stem.contains(preferred)) {
          return img.path;
        }
      }
    }
    return images.first.path;
  }

  static (int, int)? _parseByteRange(String header, int totalLength) {
    if (totalLength <= 0) return null;
    final spec = header.substring('bytes='.length).split(',').first.trim();
    final dash = spec.indexOf('-');
    if (dash < 0) return null;
    final left = spec.substring(0, dash).trim();
    final right = spec.substring(dash + 1).trim();
    if (left.isEmpty) {
      final suffix = int.tryParse(right);
      if (suffix == null || suffix <= 0) return null;
      final start = suffix >= totalLength ? 0 : totalLength - suffix;
      return (start, totalLength - 1);
    }
    final start = int.tryParse(left);
    if (start == null || start < 0 || start >= totalLength) return null;
    if (right.isEmpty) return (start, totalLength - 1);
    final end = int.tryParse(right);
    if (end == null || end < start) return null;
    return (start, end >= totalLength ? totalLength - 1 : end);
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    var diff = aBytes.length ^ bBytes.length;
    final count = aBytes.length < bBytes.length ? aBytes.length : bBytes.length;
    for (var i = 0; i < count; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  static void _writeError(
    HttpResponse response,
    int statusCode,
    String error,
  ) => _writeJson(response, statusCode, <String, Object?>{'error': error});

  static void _writeJson(
    HttpResponse response,
    int statusCode,
    Map<String, Object?> body,
  ) => _writeJsonBytes(response, statusCode, _encodeJson(body));

  static Uint8List _encodeJson(Map<String, Object?> body) =>
      utf8.encode(jsonEncode(body));

  static void _writeJsonBytes(
    HttpResponse response,
    int statusCode,
    Uint8List encoded,
  ) {
    response
      ..statusCode = statusCode
      ..headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      )
      ..contentLength = encoded.length
      ..add(encoded);
    unawaited(response.close());
  }

  static String _generateSixDigitPin() {
    final rng = Random.secure();
    return (100000 + rng.nextInt(900000)).toString();
  }

  static String _generateRandomHex(int bytesLength) {
    final rng = Random.secure();
    return List<int>.generate(
      bytesLength,
      (_) => rng.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _safeHostname() {
    try {
      final host = Platform.localHostname.trim();
      if (Platform.isAndroid && (host.isEmpty || host.toLowerCase() == 'localhost')) {
        return 'Android';
      }
      return host;
    } on Object {
      return Platform.isAndroid ? 'Android' : 'Windows PC';
    }
  }
}
