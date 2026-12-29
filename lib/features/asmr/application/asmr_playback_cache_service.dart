import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/media/music_track.dart';
import '../../../core/cache/app_cache_service.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/path_matcher.dart';
import '../../player/domain/playback_track_cache.dart';
import '../domain/asmr_media_sources.dart';
import '../../../core/media/playback_media_reference.dart';
import 'asmr_download_media_transfer.dart';
import 'asmr_request_cancellation.dart';

class AsmrPlaybackCacheService
    implements PlaybackTrackCache, PlaybackCacheReader {
  AsmrPlaybackCacheService({
    HttpClient Function()? httpClientFactory,
    Future<Directory> Function()? temporaryDirectory,
    this.requestTimeout = const Duration(seconds: 15),
    this.downloadIdleTimeout = const Duration(seconds: 30),
    AsmrHlsAudioTransfer? hlsAudioTransfer,
  }) : _httpClientFactory = httpClientFactory,
       _hlsAudioTransfer = hlsAudioTransfer ?? AsmrHlsAudioTransfer(),
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory;

  static const String cacheDirectoryName = 'asmr_playback_cache';
  static final RegExp _safeExtensionPattern = RegExp(r'^\.[A-Za-z0-9]+$');

  final HttpClient Function()? _httpClientFactory;
  HttpClient? _sharedHttpClient;
  final AsmrHlsAudioTransfer _hlsAudioTransfer;
  final Future<Directory> Function() _temporaryDirectory;
  final Duration requestTimeout;
  final Duration downloadIdleTimeout;
  final Map<String, _PlaybackCacheTransfer> _inFlight = {};
  final Map<String, _PlaybackCacheTransfer> _owners = {};
  final Queue<_PlaybackCacheTransfer> _waitingTransfers = Queue();
  Set<String>? _knownCachedFiles;
  Future<Set<String>>? _knownCachedFilesFuture;
  int _knownCachedEvictionGen = -1;
  int _activeTransfers = 0;
  bool _disposed = false;

  /// Fast O(1) lookup against the lazily scanned disk index for an already
  /// cached local playback file (across mirror-independent canonical keys and
  /// legacy v2 URL-hash keys).
  @override
  Future<String?> findCachedTrackPath(
    MusicTrack track, {
    String? playedPath,
  }) async {
    if (_disposed) return null;
    if (!const {'asmr.one', 'jp-asmr'}.contains(track.remoteMetadataKind)) {
      return null;
    }
    final source = _cacheableSource(track, playedPath: playedPath);
    if (source == null) return null;
    final root = await _cacheRoot();
    final known = await _ensureKnownCachedFiles(root);
    final canonicalName = _fileNameFor(source, track);
    final legacyName = _legacyV2FileNameFor(source, track);
    final candidateName = known.contains(canonicalName)
        ? canonicalName
        : (legacyName != canonicalName && known.contains(legacyName))
        ? legacyName
        : null;
    if (candidateName == null) return null;
    final file = File(path.join(root.path, candidateName));
    final expectedBytes = _expectedBytes(track, source);
    try {
      if (await file.exists()) {
        final length = await file.length();
        if (length > 0 && (expectedBytes == null || length == expectedBytes)) {
          await validateAsmrAudioFile(file);
          return file.path;
        }
      }
    } on FormatException {
      // Treat truncated or corrupt cache entries as a cache miss.
    } on FileSystemException {
      // Treat concurrent eviction or unreadable files as a cache miss.
    }
    known.remove(candidateName);
    return null;
  }

  Future<Set<String>> _ensureKnownCachedFiles(Directory root) {
    final currentGen = AppCacheService.evictionGeneration;
    if (_knownCachedFiles != null && _knownCachedEvictionGen == currentGen) {
      return Future<Set<String>>.value(_knownCachedFiles!);
    }
    final pending = _knownCachedFilesFuture;
    if (pending != null && _knownCachedEvictionGen == currentGen) {
      return pending;
    }
    _knownCachedEvictionGen = currentGen;
    final load = (() async {
      final names = <String>{};
      try {
        if (await root.exists()) {
          await for (final entity in root.list(followLinks: false)) {
            if (entity is File && !entity.path.endsWith('.part')) {
              names.add(path.basename(entity.path));
            }
          }
        }
      } on FileSystemException {
        // Ignore transient directory listing failures.
      }
      if (_knownCachedEvictionGen == currentGen) {
        _knownCachedFiles = names;
      }
      return names;
    })();
    _knownCachedFilesFuture = load;
    return load.whenComplete(() {
      if (identical(_knownCachedFilesFuture, load)) {
        _knownCachedFilesFuture = null;
      }
    });
  }

  @override
  Future<String?> cacheTrack(
    MusicTrack track, {
    String? playedPath,
    String? ownerId,
  }) async {
    try {
      if (_disposed) return null;
      if (!track.isRemoteMedia) {
        if (ownerId != null) releaseOwner(ownerId);
        return null;
      }
      final source = _cacheableSource(track, playedPath: playedPath);
      if (source == null) {
        if (ownerId != null) releaseOwner(ownerId);
        return null;
      }
      final key = _fileNameFor(source, track);
      final legacyKey = _legacyV2FileNameFor(source, track);
      final previous = _inFlight[key];
      if (ownerId != null && !identical(_owners[ownerId], previous)) {
        releaseOwner(ownerId);
      }
      final transfer = previous != null && !previous.cancelled
          ? previous
          : _PlaybackCacheTransfer();
      if (ownerId == null) {
        transfer.unowned = true;
      } else {
        transfer.owners.add(ownerId);
        _owners[ownerId] = transfer;
      }
      if (identical(transfer, previous)) return transfer.result;

      // A replacement for the same file must wait for cancelled .part cleanup.
      final pendingCleanup = previous?.result;
      _inFlight[key] = transfer;
      transfer.result = () async {
        try {
          await pendingCleanup;
          if (transfer.cancelled) return null;
          final root = await _cacheRoot();
          if (transfer.cancelled) return null;
          return await _cacheTarget(
            transfer: transfer,
            root: root,
            target: File(path.join(root.path, key)),
            legacyV2Target: legacyKey == key
                ? null
                : File(path.join(root.path, legacyKey)),
            source: source,
            expectedBytes: _expectedBytes(track, source),
          );
        } catch (error, stackTrace) {
          if (!transfer.cancelled) _logFailure(error, stackTrace);
          return null;
        } finally {
          if (identical(_inFlight[key], transfer)) _inFlight.remove(key);
          for (final owner in transfer.owners) {
            if (identical(_owners[owner], transfer)) _owners.remove(owner);
          }
        }
      }();
      return transfer.result;
    } catch (error, stackTrace) {
      if (ownerId != null) releaseOwner(ownerId);
      _logFailure(error, stackTrace);
      return null;
    }
  }

  @override
  void releaseOwner(String ownerId) {
    final transfer = _owners.remove(ownerId);
    if (transfer == null) return;
    transfer.owners.remove(ownerId);
    if (transfer.owners.isEmpty && !transfer.unowned) _cancel(transfer);
  }

  void _cancel(_PlaybackCacheTransfer transfer) {
    transfer.cancelled = true;
    transfer.cancellationToken.cancel();
    final waiting = transfer.waiting;
    if (waiting != null && _waitingTransfers.remove(transfer)) {
      transfer.waiting = null;
      waiting.complete(false);
    }
    transfer.cancelStream?.call();
    try {
      transfer.request?.abort();
    } catch (_) {
      // Some injected test requests do not implement abort.
    }
    transfer.ownedClient?.close(force: true);
  }

  Future<String?> _cacheTarget({
    required _PlaybackCacheTransfer transfer,
    required Directory root,
    required File target,
    File? legacyV2Target,
    required String source,
    required int? expectedBytes,
  }) async {
    final temp = File('${target.path}.part');
    final lease = AppCacheService.protectPaths(<String>[
      temp.path,
      target.path,
      if (legacyV2Target != null) legacyV2Target.path,
    ]);
    try {
      final reference = PlaybackMediaReference.parse(source);
      if (transfer.cancelled) return null;
      await root.create(recursive: true);
      final legacyV1 = File(
        path.join(root.path, path.basename(target.path).substring(3)),
      );
      await _deleteBestEffort(legacyV1);
      if (await target.exists()) {
        final length = await target.length();
        if (length > 0 && (expectedBytes == null || length == expectedBytes)) {
          try {
            await validateAsmrAudioFile(target);
            await target.setLastModified(DateTime.now());
            _knownCachedFiles?.add(path.basename(target.path));
            return target.path;
          } on FormatException {
            // Older cache entries may contain a CDN error page.
          }
        }
        await target.delete();
      }
      if (legacyV2Target != null && await legacyV2Target.exists()) {
        final length = await legacyV2Target.length();
        if (length > 0 && (expectedBytes == null || length == expectedBytes)) {
          try {
            await validateAsmrAudioFile(legacyV2Target);
            await legacyV2Target.rename(target.path);
            await target.setLastModified(DateTime.now());
            _knownCachedFiles?.remove(path.basename(legacyV2Target.path));
            _knownCachedFiles?.add(path.basename(target.path));
            return target.path;
          } on FormatException {
            await _deleteBestEffort(legacyV2Target);
          } on FileSystemException {
            // Fall through to fresh download if rename races.
          }
        } else {
          await _deleteBestEffort(legacyV2Target);
        }
      }

      if (await temp.exists()) {
        await temp.delete();
      }
      if (reference.isHls) {
        if (!await _acquireTransfer(transfer)) return null;
        try {
          await _hlsAudioTransfer.save(
            reference: reference,
            output: temp,
            cancellationToken: transfer.cancellationToken,
            isCancelled: () => transfer.cancelled,
          );
        } finally {
          _releaseTransfer();
        }
      } else {
        await _download(transfer, source, temp, expectedBytes: expectedBytes);
        if (transfer.cancelled) return null;
        await validateAsmrAudioFile(temp);
      }
      if (transfer.cancelled) return null;
      final length = await temp.length();
      if (length <= 0 || (expectedBytes != null && length != expectedBytes)) {
        throw const HttpException('ASMR playback cache length mismatch.');
      }
      if (transfer.cancelled) return null;
      await temp.rename(target.path);
      _knownCachedFiles?.add(path.basename(target.path));
      AppCacheService.scheduleEnforce();
      return target.path;
    } catch (error, stackTrace) {
      if (!transfer.cancelled) _logFailure(error, stackTrace);
      return null;
    } finally {
      await _deleteBestEffort(temp);
      lease.release();
    }
  }

  static Future<void> _deleteBestEffort(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Locked or already-removed cache temp files are cleaned on next sweep.
    }
  }

  static String? _cacheableSource(MusicTrack track, {String? playedPath}) {
    if (PathMatcher.isRemoteUri(track.path)) {
      final reference = PlaybackMediaReference.parse(track.path);
      // A native player can report the transport URI without its chapter
      // fragment. Caching must keep the track's logical chapter identity.
      if (reference.isHls && reference.isChapter) return track.path;
    }
    final candidates = <String>[
      ?playedPath,
      track.path,
      ..._playbackUrls(track),
    ];
    for (final candidate in candidates) {
      final value = candidate.trim();
      if (PathMatcher.isRemoteUri(value)) return value;
    }
    return null;
  }

  static Iterable<String> _playbackUrls(MusicTrack track) sync* {
    final raw = track.remoteMetadata?['playbackUrls'];
    if (raw is! List) return;
    for (final value in raw.whereType<String>()) {
      yield value;
    }
  }

  static int? _expectedBytes(MusicTrack track, String source) {
    if (PlaybackMediaReference.parse(source).isHls) return null;
    final size = track.fileSizeBytes;
    if (size == null || size <= 0) return null;
    final raw = track.remoteMetadata?['fullQualityPlaybackUrls'];
    if (raw is! List) return null;
    final uri = Uri.tryParse(source);
    for (final candidate in raw.whereType<String>()) {
      if (candidate == source) return size;
      final original = Uri.tryParse(candidate);
      if (uri != null &&
          original != null &&
          isAsmrApiHost(uri.host) &&
          isAsmrApiHost(original.host) &&
          uri.path == original.path &&
          uri.query == original.query) {
        return size;
      }
    }
    return null;
  }

  Future<Directory> _cacheRoot() async {
    final temp = await _temporaryDirectory();
    return Directory(path.join(temp.path, cacheDirectoryName));
  }

  static String _fileNameFor(String source, MusicTrack track) {
    final canonical = _canonicalCacheKey(source, track);
    final hash = sha1.convert(utf8.encode(canonical)).toString();
    final reference = PlaybackMediaReference.parse(source);
    final extension = reference.isHls
        ? '.m4a'
        : _extensionFor(source, track.displayName);
    return 'v3-$hash$extension';
  }

  static String _legacyV2FileNameFor(String source, MusicTrack track) {
    final hash = sha1.convert(utf8.encode(source)).toString();
    final reference = PlaybackMediaReference.parse(source);
    final extension = reference.isHls
        ? '.m4a'
        : _extensionFor(source, track.displayName);
    return 'v2-$hash$extension';
  }

  /// Builds a mirror-independent canonical cache key so switching between
  /// ASMR.ONE mirrors (asmr.one / asmr-100 / asmr-200 / asmr-300) hits the
  /// same local cached audio file instead of re-downloading.
  static String _canonicalCacheKey(String source, MusicTrack track) {
    if (track.isRemoteSource) return source;
    final reference = PlaybackMediaReference.parse(source);
    final fragmentSuffix = reference.isChapter
        ? '#${reference.startMs}-${reference.endMs ?? ''}'
        : '';
    final uri = Uri.tryParse(reference.streamUrl);
    if (uri != null && isAsmrApiHost(uri.host)) {
      final normalizedPath = uri.path.trim();
      if (normalizedPath.isNotEmpty) {
        return 'asmr-mirror:$normalizedPath$fragmentSuffix';
      }
    }
    final metadata = track.remoteMetadata;
    if (metadata != null) {
      final workId = (metadata['workId'] ?? metadata['id'])?.toString().trim();
      final relPath =
          (metadata['relativePath'] ?? metadata['hash'] ?? metadata['mediaPath'])
              ?.toString()
              .trim();
      if (workId != null &&
          workId.isNotEmpty &&
          relPath != null &&
          relPath.isNotEmpty) {
        final qualityTag = reference.isHls ? 'hls' : 'direct';
        return 'asmr-work:$workId/$qualityTag/${relPath.replaceAll('\\', '/')}$fragmentSuffix';
      }
    }
    return source;
  }

  static String _extensionFor(String source, String displayName) {
    final uri = Uri.tryParse(source);
    final uriExtension = uri == null ? '' : path.extension(uri.path);
    if (_isSafeExtension(uriExtension)) return uriExtension.toLowerCase();
    final nameExtension = path.extension(displayName);
    return _isSafeExtension(nameExtension) ? nameExtension.toLowerCase() : '';
  }

  static bool _isSafeExtension(String value) {
    return value.length > 1 &&
        value.length <= 10 &&
        _safeExtensionPattern.hasMatch(value);
  }

  HttpClient _httpClientForDownload() {
    final factory = _httpClientFactory;
    if (factory != null) {
      final client = factory();
      client.autoUncompress = false;
      try {
        client.connectionTimeout = requestTimeout;
      } catch (_) {
        // Some injected clients do not expose socket options.
      }
      return client;
    }
    final existing = _sharedHttpClient;
    if (existing != null) return existing;
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = requestTimeout;
    return _sharedHttpClient = client;
  }

  Future<void> _download(
    _PlaybackCacheTransfer transfer,
    String source,
    File target, {
    required int? expectedBytes,
  }) async {
    if (!await _acquireTransfer(transfer)) return;
    final ownsClient = _httpClientFactory != null;
    HttpClient? client;
    HttpClientRequest? request;
    IOSink? sink;
    StreamSubscription<List<int>>? subscription;
    try {
      if (transfer.cancelled) return;
      client = _httpClientForDownload();
      if (ownsClient) transfer.ownedClient = client;
      final uri = Uri.parse(source);
      request = await client.getUrl(uri).timeout(requestTimeout);
      transfer.request = request;
      if (transfer.cancelled) {
        request.abort();
        return;
      }
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      for (final header
          in PlaybackMediaReference.requestHeadersForUri(uri).entries) {
        request.headers.set(header.key, header.value);
      }
      final response = await request.close().timeout(requestTimeout);
      if (transfer.cancelled) {
        await response.listen(null).cancel();
        return;
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.listen(null).cancel();
        throw HttpException(
          'Unexpected ASMR playback cache status ${response.statusCode}',
          uri: uri,
        );
      }
      final mime = response.headers
          .value(HttpHeaders.contentTypeHeader)
          ?.split(';')
          .first
          .trim()
          .toLowerCase();
      if (mime == 'text/html' ||
          mime == 'application/json' ||
          mime == 'application/xml' ||
          mime?.endsWith('+json') == true) {
        await response.listen(null).cancel();
        throw const HttpException('Unexpected playback cache document.');
      }
      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (encoding != null && encoding.toLowerCase() != 'identity') {
        await response.listen(null).cancel();
        throw const HttpException('Unsupported ASMR playback cache encoding.');
      }
      final responseBytes = response.contentLength;
      if (expectedBytes != null &&
          responseBytes >= 0 &&
          responseBytes != expectedBytes) {
        await response.listen(null).cancel();
        throw const HttpException(
          'ASMR playback cache response length mismatch.',
        );
      }
      var receivedBytes = 0;
      sink = target.openWrite();
      final controller = StreamController<List<int>>(sync: true);
      void cancelStreamWithError(Object error) {
        final active = subscription;
        subscription = null;
        if (active != null) unawaited(active.cancel());
        if (!controller.isClosed) {
          controller.addError(error);
          unawaited(controller.close());
        }
      }

      const writeBufferBytes = 128 * 1024;
      final chunkBuffer = BytesBuilder(copy: false);
      void flushChunkBuffer() {
        if (chunkBuffer.isNotEmpty && !controller.isClosed) {
          controller.add(chunkBuffer.takeBytes());
        }
      }

      controller
        ..onListen = () {
          if (transfer.cancelled) {
            cancelStreamWithError(StateError('ASMR playback cache cancelled.'));
            return;
          }
          subscription = response
              .timeout(downloadIdleTimeout)
              .listen(
                (chunk) {
                  if (transfer.cancelled) {
                    chunkBuffer.clear();
                    cancelStreamWithError(
                      StateError('ASMR playback cache cancelled.'),
                    );
                    return;
                  }
                  receivedBytes += chunk.length;
                  if ((responseBytes >= 0 && receivedBytes > responseBytes) ||
                      (expectedBytes != null &&
                          receivedBytes > expectedBytes)) {
                    chunkBuffer.clear();
                    cancelStreamWithError(
                      const HttpException(
                        'ASMR playback cache exceeded expected length.',
                      ),
                    );
                    return;
                  }
                  if (chunkBuffer.isEmpty && chunk.length >= writeBufferBytes) {
                    controller.add(chunk);
                  } else {
                    chunkBuffer.add(chunk);
                    if (chunkBuffer.length >= writeBufferBytes) {
                      flushChunkBuffer();
                    }
                  }
                },
                onError: (Object error, StackTrace stackTrace) {
                  chunkBuffer.clear();
                  if (!controller.isClosed) {
                    controller.addError(error, stackTrace);
                    unawaited(controller.close());
                  }
                },
                onDone: () {
                  flushChunkBuffer();
                  if (!controller.isClosed) {
                    unawaited(controller.close());
                  }
                },
                cancelOnError: true,
              );
        }
        ..onPause = () {
          subscription?.pause();
        }
        ..onResume = () {
          subscription?.resume();
        }
        ..onCancel = () {
          final active = subscription;
          subscription = null;
          return active?.cancel();
        };
      transfer.cancelStream = () => cancelStreamWithError(
        StateError('ASMR playback cache cancelled.'),
      );
      await sink.addStream(controller.stream);
      await sink.flush();
      if (receivedBytes == 0 ||
          (responseBytes >= 0 && receivedBytes != responseBytes) ||
          (expectedBytes != null && receivedBytes != expectedBytes)) {
        throw const HttpException('ASMR playback cache incomplete response.');
      }
    } catch (error) {
      try {
        request?.abort(error);
      } catch (_) {
        // Some injected test requests do not implement abort.
      }
      rethrow;
    } finally {
      try {
        await subscription?.cancel();
        subscription = null;
        await sink?.close();
      } finally {
        if (ownsClient) {
          client?.close(force: true);
        }
        transfer.ownedClient = null;
        transfer.request = null;
        transfer.cancelStream = null;
        _releaseTransfer();
      }
    }
  }

  Future<bool> _acquireTransfer(_PlaybackCacheTransfer transfer) {
    if (transfer.cancelled) return Future<bool>.value(false);
    if (_activeTransfers < 2) {
      _activeTransfers++;
      return Future<bool>.value(true);
    }
    final waiting = Completer<bool>();
    transfer.waiting = waiting;
    _waitingTransfers.addLast(transfer);
    return waiting.future;
  }

  void _releaseTransfer() {
    if (_waitingTransfers.isNotEmpty && !_disposed) {
      final next = _waitingTransfers.removeFirst();
      final waiting = next.waiting!;
      next.waiting = null;
      waiting.complete(true);
    } else {
      _activeTransfers--;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final transfers = _inFlight.values.toList(growable: false);
    for (final transfer in transfers) {
      _cancel(transfer);
    }
    _sharedHttpClient?.close(force: true);
    _sharedHttpClient = null;
    await Future.wait(transfers.map((transfer) => transfer.result));
    _owners.clear();
    _inFlight.clear();
  }

  static void _logFailure(Object error, StackTrace stackTrace) {
    AppLogService.error(
      'asmr_playback_cache_failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

final class _PlaybackCacheTransfer {
  final Set<String> owners = {};
  final AsmrRequestCancellationToken cancellationToken =
      AsmrRequestCancellationToken();
  bool unowned = false;
  bool cancelled = false;
  late final Future<String?> result;
  Completer<bool>? waiting;
  HttpClient? ownedClient;
  HttpClientRequest? request;
  void Function()? cancelStream;
}
