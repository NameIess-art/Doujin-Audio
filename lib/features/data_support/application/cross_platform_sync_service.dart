import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/cross_platform_media_identity.dart';
import '../../../core/media/music_track.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/network/webdav_client.dart';
import '../../../core/persistence/app_preferences.dart';
import '../../asmr/application/asmr_preferences.dart';
import '../../asmr/domain/asmr_tag_interest.dart';
import '../domain/cross_platform_sync_models.dart';

typedef SyncSecretRead = Future<String?> Function(String key);
typedef SyncSecretWrite = Future<void> Function(String key, String? value);
typedef WebDavSyncSource = ({
  String id,
  Uri baseUri,
  String username,
  String? password,
  bool allowInsecureTls,
});
typedef SyncAppliedCallback =
    Future<void> Function(
      Set<String> updatedTrackPaths,
      bool interestsChanged, {
      Set<(String, String)> updatedDetailTargets,
    });

enum _SyncOperation { local, lan, webDav }

const String _webDavSyncConfigPrefKey = 'cross_platform_webdav_sync_v1';
const String _webDavPeerStatePrefKey = 'cross_platform_webdav_peers_v1';
const String _webDavPublishedPrefKey = 'cross_platform_webdav_published_v1';
const String _webDavSyncPasswordSecretKey =
    'cross_platform_webdav_sync_password_v1';

final _syncInterestSettingKeys = <String>[
  for (final entry in AsmrPreferencesStore.interestCatalogKeys.entries) ...[
    entry.key,
    entry.value,
  ],
];

const int _maxCompressedSyncBytes = 32 * 1024 * 1024;
const int _maxExpandedSyncBytes = 96 * 1024 * 1024;
// Base64 emits four characters per group of up to three bytes. The remaining
// bytes cover the fixed JSON keys, format marker, and SHA-256 hex digest.
const int _maxExpandedSyncEnvelopeBytes =
    ((_maxExpandedSyncBytes + 2) ~/ 3) * 4 + 256;

enum SyncChannel { lan, webDav }

class SyncChannelResult {
  SyncChannelResult(
    this.channel,
    this.finishedAt,
    Iterable<CrossPlatformSyncSummary> summaries,
    Iterable<String> failedSources,
  ) : summaries = List.unmodifiable(summaries),
      failedSources = Set.unmodifiable(failedSources);

  final SyncChannel channel;
  final DateTime finishedAt;
  final List<CrossPlatformSyncSummary> summaries;
  // Only IDs are exposed to the UI. Transport errors may contain credentials.
  final Set<String> failedSources;

  int get mergedCount => summaries.fold(
    0,
    (total, s) =>
        total +
        s.trackStatesMerged +
        s.listeningDaysUpdated +
        s.timeSegmentsMerged +
        s.collectionsMerged +
        s.workStatesMerged +
        s.presetsMerged,
  );
}

class CrossPlatformSyncService extends ChangeNotifier {
  CrossPlatformSyncService({
    CrossPlatformSyncRepository? repository,
    Future<void> Function()? beforeExport,
    SyncAppliedCallback? onSyncApplied,
    List<Map<String, Object?>> Function()? readCustomEqPresets,
    Future<int> Function(List<Map<String, Object?>> incoming)?
    mergeCustomEqPresets,
    Future<void> Function()? onSubtitleOffsetsMerged,
    SyncSecretRead? readSecret,
    WebDavClient Function({
      required Uri baseUri,
      String? username,
      String? password,
    })?
    webDavClientFactory,
    HttpClient Function()? httpClientFactory,
    DateTime Function()? clock,
    String? platformName,
    String? deviceName,
  }) : _repository = repository ?? const NoopCrossPlatformSyncRepository(),
       _beforeExport = beforeExport,
       _onSyncApplied = onSyncApplied,
       _readCustomEqPresets = readCustomEqPresets,
       _mergeCustomEqPresets = mergeCustomEqPresets,
       _onSubtitleOffsetsMerged = onSubtitleOffsetsMerged,
       _readSecret = readSecret ?? _defaultSecretRead,
       _webDavClientFactory = webDavClientFactory ?? _defaultWebDavFactory,
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _clock = clock ?? DateTime.now,
       _platformName = platformName ?? Platform.operatingSystem,
       _deviceName = deviceName ?? _safeLocalHostname();

  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  static Future<String?> _defaultSecretRead(String key) =>
      _secureStorage.read(key: key);
  static WebDavClient _defaultWebDavFactory({
    required Uri baseUri,
    String? username,
    String? password,
  }) => WebDavClient(baseUri: baseUri, username: username, password: password);

  final CrossPlatformSyncRepository _repository;
  final _playbackTimesChanged = StreamController<void>.broadcast();
  final _timeSegmentsChanged = StreamController<void>.broadcast();
  final _workStatesChanged = StreamController<void>.broadcast();
  final Future<void> Function()? _beforeExport;
  final SyncAppliedCallback? _onSyncApplied;
  final List<Map<String, Object?>> Function()? _readCustomEqPresets;
  final Future<int> Function(List<Map<String, Object?>> incoming)?
  _mergeCustomEqPresets;
  final Future<void> Function()? _onSubtitleOffsetsMerged;
  final SyncSecretRead _readSecret;
  final WebDavClient Function({
    required Uri baseUri,
    String? username,
    String? password,
  })
  _webDavClientFactory;
  final HttpClient Function() _httpClientFactory;
  final DateTime Function() _clock;
  final String _platformName;
  final String _deviceName;

  WebDavSyncSettings _webDavSettings = const WebDavSyncSettings();
  Future<void>? _initialization;
  _SyncOperation? _operation;
  int _lanRequests = 0;
  DateTime? _lastAutoSyncAttempt;
  Future<void> _serialTail = Future<void>.value();
  (Object, String, String)? _lastWebDavSnapshot;

  WebDavSyncSettings get webDavSettings => _webDavSettings;
  SyncChannelResult? _lastLan;
  SyncChannelResult? _lastWebDav;
  SyncChannelResult? get lastLan => _lastLan;
  SyncChannelResult? get lastWebDav => _lastWebDav;
  Future<List<SyncChannelResult>>? _manualSync;
  bool get isSyncing =>
      _manualSync != null || _operation != null || _lanRequests > 0;
  bool get isLanSyncing => _lanRequests > 0 || _operation == _SyncOperation.lan;
  bool get isWebDavSyncing => _operation == _SyncOperation.webDav;
  Stream<void> get playbackTimesChanged => _playbackTimesChanged.stream;
  Stream<void> get timeSegmentsChanged => _timeSegmentsChanged.stream;
  Stream<void> get workStatesChanged => _workStatesChanged.stream;

  @override
  void dispose() {
    unawaited(_playbackTimesChanged.close());
    unawaited(_timeSegmentsChanged.close());
    unawaited(_workStatesChanged.close());
    super.dispose();
  }

  Future<void> initialize() => _initialization ??= _loadWebDavSettings();

  Future<void> _loadWebDavSettings() async {
    final raw = await AppPreferences.getString(_webDavSyncConfigPrefKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _webDavSettings = WebDavSyncSettings.fromJson(
            Map<String, Object?>.from(decoded),
          );
        }
      } on Object catch (error, stack) {
        AppLogService.warning(
          'webdav_sync_settings_load_failed',
          error: error,
          stackTrace: stack,
        );
      }
    }
    if (!_playbackTimesChanged.isClosed) notifyListeners();
  }

  Future<void> setWebDavSyncEnabled(bool enabled) => _runSerialized(() async {
    await initialize();
    final next = _webDavSettings.copyWith(autoSyncEnabled: enabled);
    final saved = await AppPreferences.setString(
      _webDavSyncConfigPrefKey,
      jsonEncode(next.toJson()),
    );
    if (!saved) throw StateError('Could not save WebDAV sync settings');
    _webDavSettings = next;
  });

  Future<Uint8List> exportSyncBytes() =>
      _runSerialized(() => _exportBytesUnlocked());

  Future<CrossPlatformSyncSummary> importSyncBytes(Uint8List bytes) =>
      _runSerialized(() => _applyBundleUnlocked(bytes: bytes));

  Future<CrossPlatformSyncSummary> applySyncBundle(
    CrossPlatformSyncBundle bundle,
  ) => _runSerialized(() => _applyBundleUnlocked(bundle: bundle));

  Future<List<SyncChannelResult>> syncNow({
    Map<String, Future<CrossPlatformSyncSummary> Function()> lanSources =
        const {},
    bool webDav = false,
    Iterable<WebDavSyncSource> Function()? resolveSources,
  }) {
    final active = _manualSync;
    if (active != null) return active;
    final task =
        Future.microtask(() async {
          final results = <SyncChannelResult>[];
          if (lanSources.isNotEmpty) {
            final summaries = <CrossPlatformSyncSummary>[];
            final failed = <String>[];
            for (final entry in lanSources.entries) {
              if (_playbackTimesChanged.isClosed) break;
              try {
                summaries.add(await entry.value());
              } catch (error, stack) {
                failed.add(entry.key);
                AppLogService.warning(
                  'lan_manual_sync_failed',
                  error: error,
                  stackTrace: stack,
                );
              }
            }
            results.add(
              _lastLan = SyncChannelResult(
                SyncChannel.lan,
                _clock(),
                summaries,
                failed,
              ),
            );
          }
          if (webDav && !_playbackTimesChanged.isClosed) {
            final previous = _lastWebDav;
            try {
              await syncWithWebDav(resolveSources: resolveSources);
            } catch (error, stack) {
              AppLogService.warning(
                'webdav_manual_sync_failed',
                error: error,
                stackTrace: stack,
              );
            }
            if (_lastWebDav != previous) results.add(_lastWebDav!);
          }
          return results;
        }).whenComplete(() {
          _manualSync = null;
          if (!_playbackTimesChanged.isClosed) notifyListeners();
        });
    _manualSync = task;
    if (!_playbackTimesChanged.isClosed) notifyListeners();
    return task;
  }

  /// Merge the peer bundle before returning the updated local snapshot.
  Future<Uint8List> exchangeSyncBytes(Uint8List peerBytes) =>
      _runSerialized(() async {
        try {
          final summary = await _applyBundleUnlocked(bytes: peerBytes);
          final bytes = await _exportBytesUnlocked();
          _lastLan = SyncChannelResult(SyncChannel.lan, _clock(), [
            summary,
          ], const []);
          return bytes;
        } catch (_) {
          _lastLan = SyncChannelResult(
            SyncChannel.lan,
            _clock(),
            const [],
            const [''],
          );
          rethrow;
        }
      }, operation: _SyncOperation.lan);

  Future<CrossPlatformSyncSummary> syncWithLanServer({
    required Uri serverBaseUri,
    String sourceId = '',
    String? bearerToken,
  }) async {
    // A peer may initiate its own exchange while this request is in flight.
    // Serialize database work only, or each device waits on the other's queue.
    _lanRequests++;
    try {
      final localBytes = await exportSyncBytes();
      final incoming = await _exchangeLanPayload(
        serverBaseUri,
        bearerToken,
        localBytes,
      );
      if (_playbackTimesChanged.isClosed) {
        throw StateError('Sync service closed');
      }
      final summary = await importSyncBytes(incoming);
      _lastLan = SyncChannelResult(SyncChannel.lan, _clock(), [
        summary,
      ], const []);
      return summary;
    } catch (_) {
      _lastLan = SyncChannelResult(SyncChannel.lan, _clock(), const [], [
        sourceId,
      ]);
      rethrow;
    } finally {
      _lanRequests--;
      if (_lanRequests == 0 && !_playbackTimesChanged.isClosed) {
        notifyListeners();
      }
    }
  }

  Future<Uint8List> _exchangeLanPayload(
    Uri serverBaseUri,
    String? bearerToken,
    Uint8List localBytes,
  ) async {
    final endpoint = serverBaseUri.replace(
      path:
          '${serverBaseUri.path.endsWith('/') ? serverBaseUri.path.substring(0, serverBaseUri.path.length - 1) : serverBaseUri.path}/api/v1/sync/exchange',
    );
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client
          .postUrl(endpoint)
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      if (bearerToken != null && bearerToken.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${bearerToken.trim()}',
        );
      }
      request.contentLength = localBytes.length;
      request.add(localBytes);
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      if (response.statusCode == HttpStatus.unauthorized ||
          response.statusCode == HttpStatus.forbidden) {
        await response.listen(null).cancel();
        throw const HttpException('lan_sync_unauthorized');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.listen(null).cancel();
        throw HttpException('lan_sync_failed_${response.statusCode}');
      }
      final builder = BytesBuilder();
      var total = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 25))) {
        total += chunk.length;
        if (total > _maxCompressedSyncBytes) {
          throw const FormatException('sync_file_too_large');
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close();
    }
  }

  Future<CrossPlatformSyncSummary?> syncWithWebDav({
    Iterable<WebDavSyncSource> Function()? resolveSources,
  }) => _runSerialized(() async {
    final failed = <String>{};
    try {
      await initialize();
      final summary = await _syncWebDavSources(resolveSources, failed);
      if (summary != null) {
        _lastWebDav = SyncChannelResult(SyncChannel.webDav, _clock(), [
          summary,
        ], failed);
      }
      return summary;
    } catch (_) {
      _lastWebDav = SyncChannelResult(
        SyncChannel.webDav,
        _clock(),
        const [],
        failed.isEmpty ? const [''] : failed,
      );
      rethrow;
    }
  }, operation: _SyncOperation.webDav);

  Future<CrossPlatformSyncSummary?> _syncWebDavSources(
    Iterable<WebDavSyncSource> Function()? resolveSources,
    Set<String> failed,
  ) async {
    final settings = _webDavSettings;
    if (!settings.autoSyncEnabled) return null;
    final sources = <WebDavSyncSource>[...?resolveSources?.call()];
    if (resolveSources == null && settings.hasLegacyEndpoint) {
      sources.add((
        id: '',
        baseUri: _parseWebDavUri(settings.url),
        username: settings.username,
        password: settings.passwordConfigured
            ? await _readSecret(_webDavSyncPasswordSecretKey)
            : null,
        allowInsecureTls: false,
      ));
    }
    if (sources.isEmpty) return null;

    final localDeviceId = await _repository.ensureDeviceId(_generateUuidV4);
    final peerMarkers = await _loadMarkers(_webDavPeerStatePrefKey);
    final published = await _loadMarkers(_webDavPublishedPrefKey);
    final updatedMarkers = <String, String>{};
    final changes = _SyncChanges();
    final clients = <WebDavClient>[];
    final ready =
        <
          ({
            String sourceId,
            WebDavClient client,
            Uri fileUri,
            String destination,
            bool verified,
          })
        >[];
    try {
      try {
        for (final source in sources) {
          final username = source.username.trim();
          final client = identical(_webDavClientFactory, _defaultWebDavFactory)
              ? WebDavClient(
                  baseUri: source.baseUri,
                  username: username,
                  password: source.password,
                  allowInsecureTls: source.allowInsecureTls,
                )
              : _webDavClientFactory(
                  baseUri: source.baseUri,
                  username: username,
                  password: source.password,
                );
          clients.add(client);
          final devicesPath = source.id.isEmpty ? 'devices' : '.dasync/devices';
          final devicesDir = client.resolveRelativePath(
            devicesPath,
            isDirectory: true,
          );
          final List<WebDavEntry> entries;
          try {
            await client.ensureDirectory(devicesDir);
            entries = await client.listDirectory(devicesDir);
          } on Exception catch (error, stack) {
            failed.add(source.id);
            changes.failures++;
            AppLogService.warning(
              'webdav_sync_source_read_failed',
              error: error,
              stackTrace: stack,
            );
            continue;
          }

          final ownFileName = '$localDeviceId.dasync';
          final fileUri = client.resolveRelativePath(
            '$devicesPath/$ownFileName',
          );
          final destination = _webDavAccountScope(fileUri, username);
          final own = entries
              .where((e) => !e.isDirectory && e.name == ownFileName)
              .firstOrNull;
          var current = false;
          if (own != null && own.contentLength != 0) {
            try {
              current = await _verifyPublication(
                client,
                fileUri,
                own,
                destination,
                published,
              );
            } on Exception catch (error, stack) {
              if (error is! WebDavException || !error.isNotFound) {
                AppLogService.warning(
                  'webdav_sync_verification_failed',
                  error: error,
                  stackTrace: stack,
                );
                failed.add(source.id);
                changes.failures++;
                continue;
              }
            }
          }
          ready.add((
            sourceId: source.id,
            client: client,
            fileUri: fileUri,
            destination: destination,
            verified: current,
          ));
          final scope = _webDavAccountScope(devicesDir, username);
          final prefix = source.id.isEmpty ? '' : '${source.id}::';

          // Allow one decoded peer and its database working set at a time,
          // even when the same sync checks several independent sources.
          for (final entry in entries) {
            if (entry.isDirectory ||
                !entry.name.endsWith('.dasync') ||
                entry.name == ownFileName ||
                entry.name == '.dasync') {
              continue;
            }
            final peerId = entry.name.substring(
              0,
              entry.name.length - '.dasync'.length,
            );
            final markerKey = '$prefix$peerId';
            final version = _entryVersionMarker(entry);
            final marker = version == null ? null : '$scope:$version';
            if (marker != null &&
                (updatedMarkers[markerKey] ?? peerMarkers[markerKey]) ==
                    marker) {
              continue;
            }

            final Uint8List bytes;
            final _PreparedSyncBundle prepared;
            try {
              bytes = await client.getBytes(
                entry.uri,
                maxBytes: _maxCompressedSyncBytes,
              );
              prepared = await _prepareIncoming(
                localDeviceId: localDeviceId,
                bytes: bytes,
              );
            } catch (error, stack) {
              // Malformed payload fields can throw TypeError during preparation.
              if (error is! Exception && error is! TypeError) rethrow;
              failed.add(source.id);
              changes.failures++;
              AppLogService.warning(
                'webdav_sync_peer_read_failed',
                error: error,
                stackTrace: stack,
              );
              continue;
            }
            await _commitIncoming(
              prepared,
              changes,
              reprepare: () =>
                  _prepareIncoming(localDeviceId: localDeviceId, bytes: bytes),
            );
            if (marker != null) updatedMarkers[markerKey] = marker;
          }
        }
      } finally {
        // Only mark committed peers. If a later commit fails, the previous
        // results still reach observers and the failed peer remains retryable.
        await _notifySyncApplied(changes);
        if (updatedMarkers.isNotEmpty) {
          peerMarkers.addAll(updatedMarkers);
          await AppPreferences.setString(
            _webDavPeerStatePrefKey,
            jsonEncode(peerMarkers),
          );
        }
      }
      if (ready.isEmpty) throw const HttpException('webdav_sync_failed');

      await _beforeExport?.call();
      final extras = await _loadPortableSyncExtras();
      final extrasDigest = _computePortableExtrasDigest(
        extras.customEqPresets,
        extras.subtitleOffsetsMs,
      );
      final lastSnapshot = _lastWebDavSnapshot;
      final allAtLastSnapshot =
          lastSnapshot != null &&
          lastSnapshot.$2 == extrasDigest &&
          ready.every(
            (remote) =>
                remote.verified &&
                published[remote.destination] == lastSnapshot.$3,
          );
      final (revision, snapshot) = await _repository.exportSnapshot(
        generateDeviceId: _generateUuidV4,
        interestSettingKeys: _syncInterestSettingKeys,
        skipIfRevision: allAtLastSnapshot ? lastSnapshot.$1 : null,
      );
      var publishedOrCurrent = snapshot == null;
      if (snapshot != null) {
        final knownDigests = <String?>{
          for (final remote in ready)
            if (remote.verified) published[remote.destination] else null,
        };
        final (digest, bytes) = await _encodeExport(
          snapshot,
          publishedDigests: knownDigests,
          preloadedExtras: extras,
        );
        _lastWebDavSnapshot = revision == null
            ? null
            : (revision, extrasDigest, digest);
        final visited = <String>{};
        var publicationChanged = false;
        String? proof;
        for (final remote in ready) {
          if (visited.contains(remote.destination)) continue;
          if (remote.verified && published[remote.destination] == digest) {
            visited.add(remote.destination);
            publishedOrCurrent = true;
            continue;
          }
          var uploaded = false;
          try {
            await remote.client.putBytesAtomic(remote.fileUri, bytes!);
            uploaded = true;
          } on Exception catch (error, stack) {
            failed.add(remote.sourceId);
            changes.failures++;
            AppLogService.warning(
              'webdav_sync_source_write_failed',
              error: error,
              stackTrace: stack,
            );
          }
          if (uploaded) {
            visited.add(remote.destination);
            published[remote.destination] = digest;
            proof ??= await _publicationProof(bytes!);
            published['bytes:${remote.destination}'] = proof;
            published.remove('version:${remote.destination}');
            publicationChanged = true;
            publishedOrCurrent = true;
          } else if (!remote.verified) {
            published.remove('bytes:${remote.destination}');
            published.remove('version:${remote.destination}');
            publicationChanged =
                published.remove(remote.destination) != null ||
                publicationChanged;
          }
        }
        if (publicationChanged) {
          await AppPreferences.setString(
            _webDavPublishedPrefKey,
            jsonEncode(published),
          );
        }
      }

      if (!publishedOrCurrent && changes.peersMerged == 0) {
        throw const HttpException('webdav_sync_failed');
      }
      if (changes.failures > 0) return changes.summary;
      _webDavSettings = settings.copyWith(
        lastSyncedAtMs: _clock().millisecondsSinceEpoch,
      );
      await AppPreferences.setString(
        _webDavSyncConfigPrefKey,
        jsonEncode(_webDavSettings.toJson()),
      );
      return changes.summary;
    } finally {
      for (final client in clients) {
        client.close();
      }
    }
  }

  static String _webDavAccountScope(Uri uri, String username) => sha256
      .convert(
        utf8.encode(jsonEncode([uri.removeFragment().toString(), username])),
      )
      .toString();

  /// Best-effort background WebDAV sync for startup and app backgrounding.
  Future<void> maybeAutoSyncInBackground({
    Duration minInterval = const Duration(minutes: 2),
    Iterable<WebDavSyncSource> Function()? resolveSources,
  }) async {
    await initialize();
    if (!_webDavSettings.autoSyncEnabled) return;
    final now = _clock();
    if (_lastAutoSyncAttempt != null &&
        now.difference(_lastAutoSyncAttempt!) < minInterval) {
      return;
    }
    _lastAutoSyncAttempt = now;
    try {
      await syncWithWebDav(resolveSources: resolveSources);
    } on Object catch (error, stackTrace) {
      AppLogService.warning(
        'cross_platform_auto_sync_failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<SyncTrackStateEntry?> findSyncedTrackState({
    required String workKey,
    required String relativePath,
  }) => _repository.findSyncedTrackState(
    workKey: workKey,
    relativePath: relativePath,
  );

  Future<SyncWorkStateEntry?> findSyncedWorkState(String workKey) =>
      _repository.findSyncedWorkState(workKey);

  Future<Map<String, SyncTrackStateEntry>> findSyncedTrackStates({
    required String workKey,
    required Iterable<String> relativePaths,
    String? legacyWorkKey,
  }) => _repository.findSyncedTrackStates(
    workKey: workKey,
    relativePaths: relativePaths,
    legacyWorkKey: legacyWorkKey,
  );

  Future<Map<String, SyncWorkStateEntry>> findSyncedWorkStates(
    Iterable<String> workKeys,
  ) => _repository.findSyncedWorkStates(workKeys);

  Future<Map<String, int>> loadLatestWorkPlaybackTimes(
    Iterable<String> workKeys,
  ) => _repository.loadLatestWorkPlaybackTimes(workKeys);

  Future<void> saveRemoteTrackProgress(
    MusicTrack track, {
    required Duration position,
    required DateTime playedAt,
  }) => saveRemoteTrackProgressBatch([
    (track: track, position: position, playedAt: playedAt),
  ]);

  Future<void> saveRemoteTrackProgressBatch(
    Iterable<({MusicTrack track, Duration position, DateTime playedAt})>
    entries,
  ) async {
    final batch =
        <
          ({
            String workKey,
            String relativePath,
            int positionMs,
            int playedAtMs,
          })
        >[];
    for (final entry in entries) {
      if (!entry.track.isRemoteMedia) continue;
      final identity = CrossPlatformMediaIdentity.fromTrack(entry.track);
      if (identity == null) continue;
      batch.add((
        workKey: identity.workKey,
        relativePath: identity.relativePath,
        positionMs: max(0, entry.position.inMilliseconds),
        playedAtMs: entry.playedAt.millisecondsSinceEpoch,
      ));
    }
    if (batch.isEmpty) return;
    await _repository.saveRemoteTrackProgressBatch(batch);
    _notifyPlaybackTimesChanged();
  }

  Future<void> upsertSyncedWorkState(SyncWorkStateEntry entry) async {
    final updatedTargets = await _repository.upsertSyncedWorkState(entry);
    if (!_workStatesChanged.isClosed) _workStatesChanged.add(null);
    if (_onSyncApplied != null && updatedTargets.isNotEmpty) {
      await _onSyncApplied(
        const <String>{},
        false,
        updatedDetailTargets: updatedTargets,
      );
    }
  }

  static Uint8List encodeSyncBundle(CrossPlatformSyncBundle bundle) =>
      _encodePayload(bundle.toPayloadJson());

  static Uint8List _encodePayload(Map<String, Object?> payload) {
    final payloadBytes = JsonUtf8Encoder().convert(payload);
    if (payloadBytes.length > _maxExpandedSyncBytes) {
      throw const FormatException('sync_file_too_large');
    }
    final digest = sha256.convert(payloadBytes).toString();
    final envelope = JsonUtf8Encoder().convert(<String, Object?>{
      'format': CrossPlatformSyncBundle.formatMagic,
      'sha256': digest,
      'payload': base64.encode(payloadBytes),
    });
    final compressed = gzip.encode(envelope);
    if (compressed.length > _maxCompressedSyncBytes) {
      throw const FormatException('sync_file_too_large');
    }
    return Uint8List.fromList(compressed);
  }

  static CrossPlatformSyncBundle decodeSyncBytes(Uint8List rawBytes) {
    if (rawBytes.isEmpty) throw const FormatException('invalid_sync_format');
    if (rawBytes.length > _maxCompressedSyncBytes) {
      throw const FormatException('sync_file_too_large');
    }
    List<int> decodedEnvelopeBytes;
    if (rawBytes.length >= 2 && rawBytes[0] == 0x1f && rawBytes[1] == 0x8b) {
      decodedEnvelopeBytes = _decompressGzipLimited(
        rawBytes,
        maxBytes: _maxExpandedSyncEnvelopeBytes,
      );
    } else {
      decodedEnvelopeBytes = rawBytes;
    }
    final dynamic envelopeRaw = jsonDecode(utf8.decode(decodedEnvelopeBytes));
    if (envelopeRaw is! Map) {
      throw const FormatException('invalid_sync_format');
    }
    final envelope = Map<String, Object?>.from(envelopeRaw);
    if (envelope.containsKey('payload') && envelope['payload'] is String) {
      final payloadBytes = base64.decode(envelope['payload']! as String);
      if (payloadBytes.length > _maxExpandedSyncBytes) {
        throw const FormatException('sync_file_too_large');
      }
      final expectedSha = envelope['sha256']?.toString() ?? '';
      final actualSha = sha256.convert(payloadBytes).toString();
      if (expectedSha.isEmpty || expectedSha != actualSha) {
        throw const FormatException('sync_checksum_mismatch');
      }
      final payloadJson = jsonDecode(utf8.decode(payloadBytes));
      if (payloadJson is! Map) {
        throw const FormatException('invalid_sync_payload');
      }
      return CrossPlatformSyncBundle.fromPayloadJson(
        Map<String, Object?>.from(payloadJson),
      );
    }
    if (decodedEnvelopeBytes.length > _maxExpandedSyncBytes) {
      throw const FormatException('sync_file_too_large');
    }
    return CrossPlatformSyncBundle.fromPayloadJson(envelope);
  }

  Future<T> _runSerialized<T>(
    Future<T> Function() action, {
    _SyncOperation operation = _SyncOperation.local,
  }) {
    final completer = Completer<T>();
    _serialTail = _serialTail.then((_) async {
      if (_playbackTimesChanged.isClosed) {
        completer.completeError(StateError('Sync service closed'));
        return;
      }
      _operation = operation;
      notifyListeners();
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        _operation = null;
        if (!_playbackTimesChanged.isClosed) notifyListeners();
      }
    });
    return completer.future;
  }

  static Map<String, Map<String, Object?>> buildPortableInterestsJson({
    required String deviceId,
    required Map<String, String?> interestSettings,
  }) {
    final interestsJson = <String, Map<String, Object?>>{};
    for (final entry in AsmrPreferencesStore.interestCatalogKeys.entries) {
      final prefRaw = interestSettings[entry.key];
      if (prefRaw == null || prefRaw.isEmpty) continue;
      final catRaw = interestSettings[entry.value];
      final prefs = AsmrTagPreferences.fromJson(
        jsonDecode(prefRaw) as Map<String, dynamic>,
        catalog: catRaw == null
            ? null
            : jsonDecode(catRaw) as Map<String, dynamic>,
        storedCatalogKey: entry.value,
      );
      prefs.snapshotDeviceLearned(deviceId);
      interestsJson[entry.key] = prefs.toJson();
    }
    return interestsJson;
  }

  Future<Uint8List> _exportBytesUnlocked() async {
    await _beforeExport?.call();
    final (_, snapshot) = await _repository.exportSnapshot(
      generateDeviceId: _generateUuidV4,
      interestSettingKeys: _syncInterestSettingKeys,
    );
    final (_, bytes) = await _encodeExport(snapshot!);
    return bytes!;
  }

  static bool _isPortableSubtitleOffsetKey(String key) =>
      key.startsWith('asmr:') ||
      key.startsWith('http://') ||
      key.startsWith('https://');

  static String _computePortableExtrasDigest(
    List<Map<String, Object?>> customEqPresets,
    Map<String, int> subtitleOffsetsMs,
  ) {
    final sortedPresets = [
      for (final preset in customEqPresets) Map<String, Object?>.of(preset),
    ]..sort((a, b) => (a['id']?.toString() ?? '').compareTo(b['id']?.toString() ?? ''));
    final payload = <String, Object?>{
      'customEqPresets': sortedPresets,
      'subtitleOffsetsMs': subtitleOffsetsMs,
    };
    return sha256
        .convert(JsonUtf8Encoder().convert(_orderedJson(payload)))
        .toString();
  }

  Future<
    ({
      List<Map<String, Object?>> customEqPresets,
      Map<String, int> subtitleOffsetsMs,
    })
  >
  _loadPortableSyncExtras() async {
    final presets = <Map<String, Object?>>[];
    if (_readCustomEqPresets != null) {
      for (final item in _readCustomEqPresets()) {
        if ((item['id']?.toString() ?? '').isNotEmpty) {
          presets.add(Map<String, Object?>.from(item));
        }
      }
    } else {
      final rawPlayback = await AppPreferences.readJson<Map<String, Object?>>(
        'playback_settings_v1',
        (raw) => raw is Map ? Map<String, Object?>.from(raw) : const {},
      );
      final rawPresets = rawPlayback?['customEqPresets'];
      if (rawPresets is List) {
        for (final item in rawPresets.whereType<Map<Object?, Object?>>()) {
          final map = Map<String, Object?>.from(item);
          if ((map['id']?.toString() ?? '').isNotEmpty) {
            presets.add(map);
          }
        }
      }
    }
    final offsets = <String, int>{};
    final rawOffsets = await AppPreferences.getStringList(
      'subtitle_track_offsets',
    );
    if (rawOffsets != null) {
      for (final item in rawOffsets) {
        final idx = item.lastIndexOf('|');
        if (idx <= 0) continue;
        final rawKey = item.substring(0, idx);
        final ms = int.tryParse(item.substring(idx + 1));
        if (ms != null && ms != 0 && _isPortableSubtitleOffsetKey(rawKey)) {
          offsets[rawKey] = ms;
        }
      }
    }
    return (customEqPresets: presets, subtitleOffsetsMs: offsets);
  }

  Future<int> _mergePortableSyncExtras({
    required List<Map<String, Object?>> incomingPresets,
    required Map<String, int> incomingOffsets,
  }) async {
    var mergedPresets = 0;
    if (incomingPresets.isNotEmpty) {
      if (_mergeCustomEqPresets != null) {
        mergedPresets = await _mergeCustomEqPresets(incomingPresets);
      } else {
        final localPlayback =
            await AppPreferences.readJson<Map<String, Object?>>(
              'playback_settings_v1',
              (raw) => raw is Map
                  ? Map<String, Object?>.from(raw)
                  : <String, Object?>{},
            ) ??
            <String, Object?>{};
        final byId = <String, Map<String, Object?>>{};
        final existingList = localPlayback['customEqPresets'];
        if (existingList is List) {
          for (final item in existingList.whereType<Map<Object?, Object?>>()) {
            final map = Map<String, Object?>.from(item);
            final id = map['id']?.toString() ?? '';
            if (id.isNotEmpty) byId[id] = map;
          }
        }
        var changed = false;
        for (final preset in incomingPresets) {
          final id = preset['id']?.toString() ?? '';
          if (id.isEmpty) continue;
          if (!byId.containsKey(id)) {
            byId[id] = preset;
            mergedPresets++;
            changed = true;
          }
        }
        if (changed) {
          final next = Map<String, Object?>.of(localPlayback)
            ..['customEqPresets'] = byId.values.toList(growable: false);
          await AppPreferences.writeJson('playback_settings_v1', next);
        }
      }
    }
    if (incomingOffsets.isNotEmpty) {
      final existingList =
          await AppPreferences.getStringList('subtitle_track_offsets') ??
          const <String>[];
      final nextList = List<String>.of(existingList);
      final existingKeys = <String>{};
      for (final item in existingList) {
        final idx = item.lastIndexOf('|');
        if (idx > 0) {
          final rawKey = item.substring(0, idx);
          existingKeys.add(rawKey);
          existingKeys.add(PathMatcher.equivalenceKey(rawKey));
        }
      }
      var changed = false;
      for (final entry in incomingOffsets.entries) {
        if (entry.value == 0 || !_isPortableSubtitleOffsetKey(entry.key)) {
          continue;
        }
        final eqKey = PathMatcher.equivalenceKey(entry.key);
        if (!existingKeys.contains(entry.key) && !existingKeys.contains(eqKey)) {
          nextList.add('${entry.key}|${entry.value}');
          existingKeys.add(entry.key);
          existingKeys.add(eqKey);
          changed = true;
        }
      }
      if (changed) {
        await AppPreferences.setStringList('subtitle_track_offsets', nextList);
        await _onSubtitleOffsetsMerged?.call();
      }
    }
    return mergedPresets;
  }

  Future<(String, Uint8List?)> _encodeExport(
    CrossPlatformSyncSnapshot snapshot, {
    Set<String?>? publishedDigests,
    ({
      List<Map<String, Object?>> customEqPresets,
      Map<String, int> subtitleOffsetsMs,
    })?
    preloadedExtras,
  }) async {
    final extras = preloadedExtras ?? await _loadPortableSyncExtras();
    return compute(_encodeExportInWorker, (
      snapshot: snapshot,
      deviceName: _deviceName,
      platform: _platformName,
      exportedAt: _clock(),
      publishedDigests: publishedDigests,
      customEqPresets: extras.customEqPresets,
      subtitleOffsetsMs: extras.subtitleOffsetsMs,
    ), debugLabel: 'encode_sync_bundle');
  }

  static (String, Uint8List?) _encodeExportInWorker(
    ({
      CrossPlatformSyncSnapshot snapshot,
      String deviceName,
      String platform,
      DateTime exportedAt,
      Set<String?>? publishedDigests,
      List<Map<String, Object?>> customEqPresets,
      Map<String, int> subtitleOffsetsMs,
    })
    request,
  ) {
    final snapshot = request.snapshot;
    final bundle = CrossPlatformSyncBundle(
      formatVersion: CrossPlatformSyncBundle.currentFormatVersion,
      deviceId: snapshot.deviceId,
      deviceName: request.deviceName,
      platform: request.platform,
      exportedAt: request.exportedAt,
      tracks: snapshot.tracks,
      deviceDayLedger: snapshot.deviceDayLedger,
      deviceWorkDayLedger: snapshot.deviceWorkDayLedger,
      history: snapshot.history,
      deletedHistory: snapshot.deletedHistory,
      timeSegments: snapshot.timeSegments,
      deletedTimeSegments: snapshot.deletedTimeSegments,
      interests: buildPortableInterestsJson(
        deviceId: snapshot.deviceId,
        interestSettings: snapshot.interestSettings,
      ),
      collections: snapshot.collections,
      workStates: snapshot.workStates,
      customEqPresets: request.customEqPresets,
      subtitleOffsetsMs: request.subtitleOffsetsMs,
    );
    final payload = bundle.toPayloadJson();
    final publishedDigests = request.publishedDigests;
    if (publishedDigests == null) return ('', _encodePayload(payload));

    final exportedAt = payload.remove('exportedAt');
    // The snapshot collections are keyed by identity. Database row order can
    // change independently of the data, such as after VACUUM or row replacement.
    for (final (field, keys) in const [
      ('tracks', ['workKey', 'relativePath']),
      ('history', ['workKey']),
      ('timeSegments', ['id']),
      ('collections', ['kind', 'id']),
      ('workStates', ['workKey']),
      ('customEqPresets', ['id']),
    ]) {
      final entries = payload[field] as List<Map<String, Object?>>?;
      entries?.sort((a, b) {
        for (final key in keys) {
          final comparison = (a[key]?.toString() ?? '').compareTo(
            b[key]?.toString() ?? '',
          );
          if (comparison != 0) return comparison;
        }
        return 0;
      });
    }
    late final Digest digest;
    final digestOutput = ChunkedConversionSink<Digest>.withCallback(
      (values) => digest = values.single,
    );
    final encoder = JsonUtf8Encoder().startChunkedConversion(
      sha256.startChunkedConversion(digestOutput),
    );
    encoder.add(_orderedJson(payload));
    encoder.close();
    final fingerprint = digest.toString();
    if (publishedDigests.length == 1 &&
        publishedDigests.contains(fingerprint)) {
      return (fingerprint, null);
    }
    payload['exportedAt'] = exportedAt;
    return (fingerprint, _encodePayload(payload));
  }

  static Object? _orderedJson(Object? value) => switch (value) {
    Map<String, Object?> map => {
      for (final key in (map.keys.toList()..sort()))
        key: _orderedJson(map[key]),
    },
    List<Object?> list => [for (final item in list) _orderedJson(item)],
    _ => value,
  };

  Future<CrossPlatformSyncSummary> _applyBundleUnlocked({
    CrossPlatformSyncBundle? bundle,
    Uint8List? bytes,
  }) async {
    final changes = _SyncChanges();
    final localDeviceId = await _repository.ensureDeviceId(_generateUuidV4);
    Future<_PreparedSyncBundle> prepare() => _prepareIncoming(
      localDeviceId: localDeviceId,
      bundle: bundle,
      bytes: bytes,
    );
    await _commitIncoming(await prepare(), changes, reprepare: prepare);
    await _notifySyncApplied(changes);
    return changes.summary;
  }

  Future<_PreparedSyncBundle> _prepareIncoming({
    required String localDeviceId,
    CrossPlatformSyncBundle? bundle,
    Uint8List? bytes,
  }) async => compute(_prepareIncomingInWorker, (
    bundle: bundle,
    bytes: bytes,
    localDeviceId: localDeviceId,
    currentInterests: await _repository.loadInterestSettings(
      _syncInterestSettingKeys,
    ),
  ), debugLabel: 'prepare_sync_bundle');

  static _PreparedSyncBundle _prepareIncomingInWorker(
    ({
      CrossPlatformSyncBundle? bundle,
      Uint8List? bytes,
      String localDeviceId,
      Map<String, String?> currentInterests,
    })
    request,
  ) {
    final bundle = request.bundle ?? decodeSyncBytes(request.bytes!);
    final localDeviceId = request.localDeviceId;
    final currentInterests = request.currentInterests;
    final mergedSettingsToWrite = <String, String?>{};
    final expectedInterests = <String, String?>{};

    for (final catEntry in AsmrPreferencesStore.interestCatalogKeys.entries) {
      final prefKey = catEntry.key;
      final catalogKey = catEntry.value;
      final peerInterestJson = bundle.interests[prefKey];
      if (peerInterestJson == null) continue;
      final localRaw = currentInterests[prefKey];
      final localCatRaw = currentInterests[catalogKey];
      expectedInterests[prefKey] = localRaw;
      expectedInterests[catalogKey] = localCatRaw;
      final localPrefs = localRaw == null || localRaw.isEmpty
          ? AsmrTagPreferences()
          : AsmrTagPreferences.fromJson(
              jsonDecode(localRaw) as Map<String, dynamic>,
              catalog: localCatRaw == null
                  ? null
                  : jsonDecode(localCatRaw) as Map<String, dynamic>,
              storedCatalogKey: catalogKey,
            );

      final peerPrefs = AsmrTagPreferences.fromJson(
        Map<String, dynamic>.from(peerInterestJson),
      );
      final peerDeviceLearned = peerPrefs.snapshotDeviceLearned(
        bundle.deviceId,
      );
      final didChange = localPrefs.mergeCrossPlatformSync(
        localDeviceId: localDeviceId,
        incomingTags: peerPrefs.tags.values,
        peerManualInterests: peerPrefs.manualInterests,
        peerExcluded: peerPrefs.excluded,
        peerSelectionUpdatedAt: peerPrefs.selectionUpdatedAt,
        peerUpdatedAtMs: peerPrefs.updatedAtMs,
        peerDeviceLearned: peerDeviceLearned,
        peerLastLearnedAt: peerPrefs.lastLearnedAt,
      );
      if (didChange) {
        mergedSettingsToWrite[prefKey] = jsonEncode(
          localPrefs.toPreferenceJson(),
        );
        mergedSettingsToWrite[catalogKey] = jsonEncode(
          localPrefs.toCatalogJson(),
        );
      }
    }

    // Legacy or external bundles can repeat identities within a single file.
    final tracksByKey = <String, SyncTrackStateEntry>{};
    final historyByWork = <String, SyncHistoryWorkEntry>{};
    final deletedHistory = <String, int>{};
    final segmentsById = <String, SyncTimeSegmentEntry>{};
    final deletedSegments = <String, int>{};
    final workStatesByKey = <String, SyncWorkStateEntry>{};

    for (final w in bundle.workStates) {
      final prev = workStatesByKey[w.workKey];
      if (prev == null) {
        workStatesByKey[w.workKey] = w;
      } else {
        final takeDetail = w.detailUpdatedAtMs > prev.detailUpdatedAtMs;
        final takeReview = w.reviewUpdatedAtMs > prev.reviewUpdatedAtMs;
        if (takeDetail || takeReview) {
          workStatesByKey[w.workKey] = SyncWorkStateEntry(
            workKey: w.workKey,
            rjCode: w.rjCode.isNotEmpty ? w.rjCode : prev.rjCode,
            workTitle: takeDetail ? w.workTitle : prev.workTitle,
            circleName: takeDetail ? w.circleName : prev.circleName,
            voiceActors: takeDetail ? w.voiceActors : prev.voiceActors,
            tags: takeDetail ? w.tags : prev.tags,
            releaseDateMs: takeDetail ? w.releaseDateMs : prev.releaseDateMs,
            salesCount: takeDetail ? w.salesCount : prev.salesCount,
            rating: takeDetail ? w.rating : prev.rating,
            detailUpdatedAtMs: takeDetail
                ? w.detailUpdatedAtMs
                : prev.detailUpdatedAtMs,
            listenStatus: takeReview ? w.listenStatus : prev.listenStatus,
            userRating: takeReview ? w.userRating : prev.userRating,
            reviewText: takeReview ? w.reviewText : prev.reviewText,
            reviewUpdatedAtMs: takeReview
                ? w.reviewUpdatedAtMs
                : prev.reviewUpdatedAtMs,
          );
        }
      }
    }
    for (final t in bundle.tracks) {
      final identity = CrossPlatformMediaIdentity.fromWorkAndRelativePath(
        workKey: t.workKey,
        relativePath: t.relativePath,
      );
      if (identity == null) continue;
      final key = identity.syncKey;
      final prev = tracksByKey[key];
      if (prev == null) {
        tracksByKey[key] = t;
        continue;
      }
      final takeProgress = t.progressVersion > prev.progressVersion;
      final takeFavorite =
          t.favoriteUpdatedAtMs > prev.favoriteUpdatedAtMs ||
          (t.favoriteUpdatedAtMs == prev.favoriteUpdatedAtMs &&
              t.isFavorite != prev.isFavorite &&
              (t.favoriteUpdatedAtMs > 0 ? !t.isFavorite : t.isFavorite));
      tracksByKey[key] = SyncTrackStateEntry(
        workKey: identity.workKey,
        relativePath: identity.relativePath,
        positionMs: takeProgress ? t.positionMs : prev.positionMs,
        progressUpdatedAtMs: takeProgress
            ? t.progressUpdatedAtMs
            : prev.progressUpdatedAtMs,
        lastPlayedAtMs: (t.lastPlayedAtMs ?? 0) > (prev.lastPlayedAtMs ?? 0)
            ? t.lastPlayedAtMs
            : prev.lastPlayedAtMs,
        isFavorite: takeFavorite ? t.isFavorite : prev.isFavorite,
        favoriteUpdatedAtMs: max(
          t.favoriteUpdatedAtMs,
          prev.favoriteUpdatedAtMs,
        ),
        updatedAtMs: max(t.updatedAtMs, prev.updatedAtMs),
      );
    }
    for (final h in bundle.history) {
      final prev = historyByWork[h.workKey];
      if (prev == null || h.stateUpdatedAtMs > prev.stateUpdatedAtMs) {
        historyByWork[h.workKey] = h;
      }
    }
    for (final entry in bundle.deletedHistory.entries) {
      if (entry.value > (deletedHistory[entry.key] ?? 0)) {
        deletedHistory[entry.key] = entry.value;
      }
    }
    for (final s in bundle.timeSegments) {
      final prev = segmentsById[s.id];
      if (prev == null || s.updatedAtMs > prev.updatedAtMs) {
        segmentsById[s.id] = s;
      }
    }
    for (final del in bundle.deletedTimeSegments.entries) {
      if (del.value > (deletedSegments[del.key] ?? -1)) {
        deletedSegments[del.key] = del.value;
      }
    }

    return (
      tracks: tracksByKey.values.toList(growable: false),
      dayLedgers: bundle.deviceDayLedger,
      workDayLedgers: bundle.deviceWorkDayLedger,
      history: historyByWork.values.toList(growable: false),
      deletedHistory: deletedHistory,
      timeSegments: segmentsById.values.toList(growable: false),
      deletedTimeSegments: deletedSegments,
      interestSettings: mergedSettingsToWrite,
      expectedInterests: expectedInterests,
      collections: bundle.collections,
      workStates: workStatesByKey.values.toList(growable: false),
      customEqPresets: bundle.customEqPresets,
      subtitleOffsetsMs: bundle.subtitleOffsetsMs,
    );
  }

  Future<void> _commitIncoming(
    _PreparedSyncBundle prepared,
    _SyncChanges changes, {
    required Future<_PreparedSyncBundle> Function() reprepare,
  }) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final dbResult = await _repository.applyMergedSnapshot(
        generateDeviceId: _generateUuidV4,
        incomingTracks: prepared.tracks,
        incomingDeviceDayLedger: prepared.dayLedgers,
        incomingDeviceWorkDayLedger: prepared.workDayLedgers,
        incomingHistory: prepared.history,
        incomingDeletedHistory: prepared.deletedHistory,
        incomingTimeSegments: prepared.timeSegments,
        incomingDeletedTimeSegments: prepared.deletedTimeSegments,
        mergedInterestSettings: prepared.interestSettings,
        expectedInterestSettings: prepared.expectedInterests.isEmpty
            ? null
            : prepared.expectedInterests,
        incomingCollections: prepared.collections,
        incomingWorkStates: prepared.workStates,
      );
      if (dbResult != null) {
        final mergedPresets = await _mergePortableSyncExtras(
          incomingPresets: prepared.customEqPresets,
          incomingOffsets: prepared.subtitleOffsetsMs,
        );
        changes.add(
          dbResult,
          interestsChanged: prepared.interestSettings.isNotEmpty,
          presetsMerged: mergedPresets,
        );
        return;
      }
      // A local edit committed while the peer snapshot was being prepared.
      if (attempt < 2) prepared = await reprepare();
    }
    throw StateError('Interest settings changed during sync');
  }

  void _notifyPlaybackTimesChanged() {
    if (!_playbackTimesChanged.isClosed) _playbackTimesChanged.add(null);
  }

  Future<void> _notifySyncApplied(_SyncChanges changes) async {
    if (changes.timeSegmentsMerged > 0 && !_timeSegmentsChanged.isClosed) {
      _timeSegmentsChanged.add(null);
    }
    if (changes.workStatesMerged > 0 && !_workStatesChanged.isClosed) {
      _workStatesChanged.add(null);
    }
    if (changes.trackStatesMerged > 0) _notifyPlaybackTimesChanged();
    if (_onSyncApplied != null && changes.needsNotification) {
      await _onSyncApplied(
        changes.updatedTrackPaths,
        changes.interestsChanged,
        updatedDetailTargets: changes.updatedDetailTargets,
      );
    }
  }

  static Uri _parseWebDavUri(String rawUrl) {
    final trimmed = rawUrl.trim();
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !const {'http', 'https'}.contains(parsed.scheme.toLowerCase()) ||
        parsed.host.isEmpty) {
      throw const FormatException('invalid_webdav_url');
    }
    return WebDavClient.normalizeDirectoryUri(parsed);
  }

  static Future<Map<String, String>> _loadMarkers(String key) async {
    final raw = await AppPreferences.getString(key);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } on Object {
      // Rebuild the cache from the server if local markers are corrupt.
    }
    return <String, String>{};
  }

  // The local snapshot digest ignores volatile export fields. Verify the
  // uploaded bytes separately before trusting an observed remote version.
  static Future<bool> _verifyPublication(
    WebDavClient client,
    Uri uri,
    WebDavEntry entry,
    String destination,
    Map<String, String> published,
  ) async {
    final proof = published['bytes:$destination'];
    if (proof == null ||
        (entry.contentLength != null &&
            !proof.startsWith('${entry.contentLength}:'))) {
      return false;
    }
    final etag = entry.etag;
    final marker = etag == null || etag.isEmpty || etag.startsWith('W/')
        ? null
        : jsonEncode([etag, entry.contentLength]);
    if (marker != null && published['version:$destination'] == marker) {
      return true;
    }
    final bytes = await client.getBytes(uri, maxBytes: _maxCompressedSyncBytes);
    if (proof != await _publicationProof(bytes)) return false;
    if (marker != null) {
      published['version:$destination'] = marker;
      await AppPreferences.setString(
        _webDavPublishedPrefKey,
        jsonEncode(published),
      );
    }
    return true;
  }

  static Future<String> _publicationProof(Uint8List bytes) async =>
      bytes.length < 256 * 1024
      ? _digestBytes(bytes)
      : compute(_digestBytes, bytes);

  static String _digestBytes(Uint8List bytes) =>
      '${bytes.length}:${sha256.convert(bytes)}';

  static String? _entryVersionMarker(WebDavEntry entry) {
    if (entry.etag != null && entry.etag!.isNotEmpty) return 'e:${entry.etag}';
    if (entry.lastModified != null) {
      return 'm:${entry.lastModified!.millisecondsSinceEpoch}:${entry.contentLength ?? -1}';
    }
    return null;
  }

  static List<int> _decompressGzipLimited(
    Uint8List bytes, {
    required int maxBytes,
  }) {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    final sink = ByteConversionSink.withCallback((chunks) {
      builder.add(chunks);
    });
    final decoder = gzip.decoder.startChunkedConversion(
      _CountingByteSink(sink, (added) {
        total += added;
        if (total > maxBytes) {
          throw const FormatException('sync_file_too_large');
        }
      }),
    );
    decoder.add(bytes);
    decoder.close();
    return builder.takeBytes();
  }

  static String _generateUuidV4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  static String _safeLocalHostname() {
    try {
      return Platform.localHostname;
    } on Object {
      return Platform.operatingSystem;
    }
  }
}

typedef _PreparedSyncBundle = ({
  List<SyncTrackStateEntry> tracks,
  Map<String, Map<String, int>> dayLedgers,
  Map<String, Map<String, Map<String, int>>> workDayLedgers,
  List<SyncHistoryWorkEntry> history,
  Map<String, int> deletedHistory,
  List<SyncTimeSegmentEntry> timeSegments,
  Map<String, int> deletedTimeSegments,
  Map<String, String?> interestSettings,
  Map<String, String?> expectedInterests,
  List<SyncCollectionEntry> collections,
  List<SyncWorkStateEntry> workStates,
  List<Map<String, Object?>> customEqPresets,
  Map<String, int> subtitleOffsetsMs,
});

class _SyncChanges {
  final updatedTrackPaths = <String>{};
  final updatedDetailTargets = <(String, String)>{};
  var peersMerged = 0;
  var trackStatesMerged = 0;
  var listeningDaysUpdated = 0;
  var timeSegmentsMerged = 0;
  var collectionsMerged = 0;
  var workStatesMerged = 0;
  var presetsMerged = 0;
  var interestsChanged = false;
  var historyChanged = false;
  var failures = 0;

  void add(
    CrossPlatformSyncApplyOutcome outcome, {
    required bool interestsChanged,
    int presetsMerged = 0,
  }) {
    peersMerged++;
    updatedTrackPaths.addAll(outcome.updatedTrackPaths);
    updatedDetailTargets.addAll(outcome.updatedDetailTargets);
    trackStatesMerged += outcome.trackStatesMerged;
    listeningDaysUpdated += outcome.listeningDaysUpdated;
    timeSegmentsMerged += outcome.timeSegmentsMerged;
    collectionsMerged += outcome.collectionsMerged;
    workStatesMerged += outcome.workStatesMerged;
    this.presetsMerged += presetsMerged;
    this.interestsChanged = this.interestsChanged || interestsChanged;
    historyChanged = historyChanged || outcome.historyChanged;
  }

  bool get needsNotification =>
      collectionsMerged > 0 ||
      updatedTrackPaths.isNotEmpty ||
      updatedDetailTargets.isNotEmpty ||
      listeningDaysUpdated > 0 ||
      timeSegmentsMerged > 0 ||
      interestsChanged ||
      historyChanged ||
      presetsMerged > 0;

  CrossPlatformSyncSummary get summary => CrossPlatformSyncSummary(
    trackStatesMerged: trackStatesMerged,
    listeningDaysUpdated: listeningDaysUpdated,
    timeSegmentsMerged: timeSegmentsMerged,
    interestsChanged: interestsChanged,
    peersMerged: peersMerged,
    historyChanged: historyChanged,
    failures: failures,
    collectionsMerged: collectionsMerged,
    workStatesMerged: workStatesMerged,
    presetsMerged: presetsMerged,
  );
}

class _CountingByteSink extends ByteConversionSinkBase {
  _CountingByteSink(this._inner, this._onCount);

  final ByteConversionSink _inner;
  final void Function(int) _onCount;

  @override
  void add(List<int> chunk) {
    _onCount(chunk.length);
    _inner.add(chunk);
  }

  @override
  void close() => _inner.close();
}
