import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../../core/app_language.dart';
import '../../../core/async/request_cancellation.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/dlsite_metadata.dart';
import '../../../core/logging/app_log_service.dart';
import 'library_metadata_source.dart';
import '../../../core/platform/file_cache_platform_gateway.dart';
import '../../../core/media/path_matcher.dart';

enum DlsiteMetadataFailureKind { request, notFound, invalidQuery }

class DlsiteMetadataException implements Exception {
  const DlsiteMetadataException(
    this.message, {
    this.isNetworkFailure = false,
    this.kind = DlsiteMetadataFailureKind.request,
  });

  final String message;
  final bool isNetworkFailure;
  final DlsiteMetadataFailureKind kind;

  bool get isNotFound => kind == DlsiteMetadataFailureKind.notFound;

  @override
  String toString() => message;
}

class DlsiteMetadataCancelledException extends DlsiteMetadataException {
  const DlsiteMetadataCancelledException() : super('DLsite request cancelled');
}

/// Lightweight cancellation token for DLsite lookups. Supports both explicit
/// passing via [DlsiteMetadataService.fetchByRjCodeCancellable] and Zone-scoped
/// propagation via [runScoped] so callers behind [LibraryMetadataSource] can
/// still abort in-flight probes without changing the interface signature.
final class DlsiteRequestCancellation extends RequestCancellation {
  DlsiteRequestCancellation() : super(const DlsiteMetadataCancelledException());

  static final Object _zoneKey = Object();

  static DlsiteRequestCancellation? get current =>
      Zone.current[_zoneKey] as DlsiteRequestCancellation?;

  static T runScoped<T>(
    DlsiteRequestCancellation cancellation,
    T Function() body,
  ) => runZoned(body, zoneValues: <Object?, Object?>{_zoneKey: cancellation});
}

typedef _DlsiteCacheEntry = ({
  DlsiteMetadata? metadata,
  DlsiteMetadataException? error,
  DateTime expiresAt,
});

class DlsiteMetadataService implements LibraryMetadataSource {
  DlsiteMetadataService({
    HttpClient? httpClient,
    FileCachePlatformGateway? fileCacheGateway,
    Duration requestTimeout = const Duration(seconds: 8),
    DateTime Function()? now,
  }) : _httpClient = httpClient ?? HttpClient(),
       _fileCacheGateway =
           fileCacheGateway ?? FileCachePlatformGateway.instance,
       _requestTimeout = requestTimeout,
       _now = now ?? DateTime.now {
    try {
      _httpClient.connectionTimeout = requestTimeout;
    } catch (_) {
      // Test doubles and platform clients may not expose socket settings.
    }
  }

  static const int _maxRequestAttempts = 2;
  static const int _maxCoverBytes = 5 * 1024 * 1024;
  static const int _siteProbeConcurrency = 3;
  static const int _metadataCacheMaxEntries = 128;
  static const Duration _positiveCacheTtl = Duration(minutes: 15);
  static const Duration _negativeCacheTtl = Duration(minutes: 2);
  static const List<String> _productSites = <String>[
    'maniax',
    'home',
    'girls',
    'bl',
    'books',
    'pro',
  ];

  final HttpClient _httpClient;
  final FileCachePlatformGateway _fileCacheGateway;
  final Duration _requestTimeout;
  final DateTime Function() _now;
  final LinkedHashMap<(String, AppLanguage), _DlsiteCacheEntry> _metadataCache =
      LinkedHashMap<(String, AppLanguage), _DlsiteCacheEntry>();

  void clearCache() => _metadataCache.clear();

  @override
  Future<DlsiteMetadata> fetchByRjCode(
    String rjCode, {
    AppLanguage language = AppLanguage.ja,
  }) => fetchByRjCodeCancellable(
    rjCode,
    language: language,
    cancellation: DlsiteRequestCancellation.current,
  );

  Future<DlsiteMetadata> fetchByRjCodeCancellable(
    String rjCode, {
    AppLanguage language = AppLanguage.ja,
    DlsiteRequestCancellation? cancellation,
    bool forceRefresh = false,
  }) async {
    cancellation?.throwIfCancelled();
    final normalized =
        AudioDetail.parseWorkCode(rjCode) ??
        AudioDetail.findRjCodeInText(rjCode);
    if (normalized == null) {
      throw const DlsiteMetadataException(
        'Invalid DLsite work code',
        kind: DlsiteMetadataFailureKind.invalidQuery,
      );
    }

    final cacheKey = (normalized, language);
    if (forceRefresh) {
      _metadataCache.remove(cacheKey);
    } else {
      final cached = _readCache(cacheKey);
      if (cached != null) {
        if (cached.metadata != null) return cached.metadata!;
        if (cached.error != null) throw cached.error!;
      }
    }

    final languages = <AppLanguage>[
      language,
      if (language != AppLanguage.ja) AppLanguage.ja,
    ];
    final primarySite = AudioDetail.dlsiteSite(normalized);
    final secondarySites = _productSites
        .where((site) => site != primarySite)
        .toList();
    Object? lastError;

    for (final candidateLanguage in languages) {
      cancellation?.throwIfCancelled();
      // Probe the likely storefront first, then race
      // the remaining sites with bounded concurrency.
      try {
        final primaryResult = await _probeProductJsonSite(
          primarySite,
          normalized,
          language: candidateLanguage,
          cancellation: cancellation,
        );
        if (primaryResult != null) {
          _writeCachePositive(cacheKey, primaryResult);
          return primaryResult;
        }
      } on DlsiteMetadataCancelledException {
        rethrow;
      } on DlsiteMetadataException catch (error) {
        lastError = error;
        if (error.isNetworkFailure) rethrow;
      } catch (error) {
        lastError = error;
      }

      final secondaryJson = await _raceSites<DlsiteMetadata>(
        secondarySites,
        (site, siteCancel) => _probeProductJsonSite(
          site,
          normalized,
          language: candidateLanguage,
          cancellation: siteCancel,
        ),
        parentCancellation: cancellation,
      );
      if (secondaryJson.value != null) {
        _writeCachePositive(cacheKey, secondaryJson.value!);
        return secondaryJson.value!;
      }
      if (secondaryJson.networkFailure != null) {
        throw secondaryJson.networkFailure!;
      }
      lastError = secondaryJson.lastError ?? lastError;

      // HTML fallback: probe the likely storefront first, then race remaining sites.
      try {
        final primaryHtml = await _probeProductHtmlSite(
          primarySite,
          normalized,
          language: candidateLanguage,
          cancellation: cancellation,
        );
        if (primaryHtml != null) {
          _writeCachePositive(cacheKey, primaryHtml);
          return primaryHtml;
        }
      } on DlsiteMetadataCancelledException {
        rethrow;
      } on DlsiteMetadataException catch (error) {
        lastError = error;
        if (error.isNetworkFailure) rethrow;
      } catch (error) {
        lastError = error;
      }

      final secondaryHtml = await _raceSites<DlsiteMetadata>(
        secondarySites,
        (site, siteCancel) => _probeProductHtmlSite(
          site,
          normalized,
          language: candidateLanguage,
          cancellation: siteCancel,
        ),
        parentCancellation: cancellation,
      );
      if (secondaryHtml.value != null) {
        _writeCachePositive(cacheKey, secondaryHtml.value!);
        return secondaryHtml.value!;
      }
      if (secondaryHtml.networkFailure != null) {
        throw secondaryHtml.networkFailure!;
      }
      lastError = secondaryHtml.lastError ?? lastError;
    }

    if (lastError is DlsiteMetadataException) {
      if (lastError.isNotFound) {
        _writeCacheNegative(cacheKey, lastError);
      }
      throw lastError;
    }
    const notFound = DlsiteMetadataException(
      'No DLsite metadata found',
      kind: DlsiteMetadataFailureKind.notFound,
    );
    _writeCacheNegative(cacheKey, notFound);
    throw notFound;
  }

  _DlsiteCacheEntry? _readCache((String, AppLanguage) key) {
    final entry = _metadataCache.remove(key);
    if (entry == null) return null;
    if (!_now().isBefore(entry.expiresAt)) return null;
    _metadataCache[key] = entry;
    return entry;
  }

  void _writeCachePositive((String, AppLanguage) key, DlsiteMetadata metadata) {
    _writeCacheEntry(key, (
      metadata: metadata,
      error: null,
      expiresAt: _now().add(_positiveCacheTtl),
    ));
  }

  void _writeCacheNegative(
    (String, AppLanguage) key,
    DlsiteMetadataException error,
  ) {
    _writeCacheEntry(key, (
      metadata: null,
      error: error,
      expiresAt: _now().add(_negativeCacheTtl),
    ));
  }

  void _writeCacheEntry((String, AppLanguage) key, _DlsiteCacheEntry entry) {
    _metadataCache.remove(key);
    _metadataCache[key] = entry;
    while (_metadataCache.length > _metadataCacheMaxEntries) {
      _metadataCache.remove(_metadataCache.keys.first);
    }
  }

  Future<DlsiteMetadata?> _probeProductJsonSite(
    String site,
    String normalized, {
    required AppLanguage language,
    DlsiteRequestCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final uri = Uri.https('www.dlsite.com', '/$site/api/=/product.json', {
      'workno': normalized,
      'locale': switch (language) {
        AppLanguage.zh => 'zh_CN',
        AppLanguage.ja => 'ja_JP',
        AppLanguage.en => 'en_US',
      },
    });
    final metadata = await _fetchProductMetadata(
      uri,
      language: language,
      cancellation: cancellation,
    );
    if (metadata.circleName.trim().isEmpty ||
        metadata.voiceActors.isEmpty ||
        metadata.tags.isEmpty ||
        metadata.releaseDate == null ||
        metadata.coverUrl == null ||
        metadata.rating == null) {
      try {
        final html = await _get(
          Uri.https(
            'www.dlsite.com',
            '/$site/work/=/product_id/$normalized.html',
          ),
          language: language,
          cancellation: cancellation,
        );
        final page = await _decodeProductHtmlAsync(
          html,
          fallbackRjCode: normalized,
          cancellation: cancellation,
        );
        if (page != null) return metadata.fillMissingFrom(page);
      } on DlsiteMetadataCancelledException {
        rethrow;
      } on DlsiteMetadataException {
        // A blocked product page must not discard usable JSON metadata.
      }
    }
    return metadata;
  }

  Future<DlsiteMetadata?> _probeProductHtmlSite(
    String site,
    String normalized, {
    required AppLanguage language,
    DlsiteRequestCancellation? cancellation,
  }) async {
    cancellation?.throwIfCancelled();
    final uri = Uri.https(
      'www.dlsite.com',
      '/$site/work/=/product_id/$normalized.html',
    );
    final html = await _get(
      uri,
      language: language,
      cancellation: cancellation,
    );
    final metadata = await _decodeProductHtmlAsync(
      html,
      fallbackRjCode: normalized,
      cancellation: cancellation,
    );
    if (metadata != null &&
        metadata.rjCode.isNotEmpty &&
        metadata.workTitle.isNotEmpty) {
      return metadata;
    }
    return null;
  }

  Future<({T? value, DlsiteMetadataException? networkFailure, Object? lastError})>
  _raceSites<T>(
    List<String> sites,
    Future<T?> Function(String site, DlsiteRequestCancellation cancellation)
    probe, {
    DlsiteRequestCancellation? parentCancellation,
  }) async {
    if (sites.isEmpty) {
      return (value: null, networkFailure: null, lastError: null);
    }
    parentCancellation?.throwIfCancelled();
    final childCancellation = DlsiteRequestCancellation();
    final removeParent = parentCancellation?.addListener(
      childCancellation.cancel,
    );
    var nextIndex = 0;
    T? winner;
    DlsiteMetadataException? networkFailure;
    Object? lastError;

    Future<void> worker() async {
      while (!childCancellation.isCancelled) {
        if (nextIndex >= sites.length) return;
        final site = sites[nextIndex++];
        try {
          final result = await probe(site, childCancellation);
          if (result != null && winner == null) {
            winner = result;
            childCancellation.cancel();
            return;
          }
        } on DlsiteMetadataCancelledException {
          return;
        } on DlsiteMetadataException catch (error) {
          lastError = error;
          if (error.isNetworkFailure) {
            networkFailure ??= error;
          }
        } catch (error) {
          lastError = error;
        }
      }
    }

    try {
      final workerCount = sites.length < _siteProbeConcurrency
          ? sites.length
          : _siteProbeConcurrency;
      await Future.wait(List<Future<void>>.generate(workerCount, (_) => worker()));
      parentCancellation?.throwIfCancelled();
      return (
        value: winner,
        networkFailure: winner == null ? networkFailure : null,
        lastError: lastError,
      );
    } finally {
      removeParent?.call();
      childCancellation.cancel();
    }
  }

  @override
  Future<List<DlsiteMetadata>> searchByTitleCandidates(
    Iterable<String> titles, {
    int limit = 10,
    AppLanguage language = AppLanguage.ja,
  }) async {
    final titleList = titles.toList(growable: false);
    final queries = buildDlsiteTitleSearchQueries(titleList);
    final keywords = titleList
        .expand(extractDlsiteTitleKeywords)
        .map((keyword) => keyword.toLowerCase())
        .toSet();
    final resultsByRjCode = <String, _ScoredDlsiteMetadata>{};

    for (final title in titleList) {
      final rjCode = AudioDetail.findRjCodeInText(title);
      if (rjCode == null || resultsByRjCode.containsKey(rjCode)) continue;
      try {
        final metadata = await fetchByRjCode(rjCode, language: language);
        resultsByRjCode[rjCode] = _ScoredDlsiteMetadata(
          metadata,
          keywords.length + 100,
        );
      } on DlsiteMetadataException catch (error) {
        if (error.isNetworkFailure) rethrow;
      } catch (_) {
        // Fall through to title search if an embedded RJ code is stale.
      }
    }

    for (final query in queries) {
      final rjCodes = await _searchProductIdsByTitle(query, language: language);
      for (final rjCode in rjCodes) {
        if (resultsByRjCode.containsKey(rjCode)) continue;
        try {
          final metadata = await fetchByRjCode(rjCode, language: language);
          var score = scoreDlsiteMetadataTitleMatch(metadata, keywords);
          if (score == 0 && language != AppLanguage.ja) {
            // Local folder names can match the original title even when the
            // requested metadata has a translated title.
            final original = await fetchByRjCode(rjCode);
            score = scoreDlsiteMetadataTitleMatch(original, keywords);
          }
          if (score <= 0) continue;
          resultsByRjCode[rjCode] = _ScoredDlsiteMetadata(metadata, score);
        } on DlsiteMetadataException catch (error) {
          if (error.isNetworkFailure) rethrow;
        } catch (_) {
          // Search results can contain products unavailable through the JSON
          // endpoint; keep later candidates usable.
        }
      }
    }

    if (resultsByRjCode.isEmpty) {
      throw const DlsiteMetadataException(
        'No DLsite metadata found',
        kind: DlsiteMetadataFailureKind.notFound,
      );
    }
    final results = resultsByRjCode.values.toList()
      ..sort((a, b) {
        final scoreOrder = b.score.compareTo(a.score);
        if (scoreOrder != 0) return scoreOrder;
        return a.metadata.rjCode.compareTo(b.metadata.rjCode);
      });
    return List.unmodifiable(
      results.take(limit).map((result) => result.metadata),
    );
  }

  Future<List<String>> _searchProductIdsByTitle(
    String query, {
    required AppLanguage language,
  }) async {
    for (final site in _productSites) {
      final suggestUri = Uri.https('www.dlsite.com', '/suggest/', {
        'term': query,
        'site': site,
        'time': DateTime.now().millisecondsSinceEpoch.toString(),
        'touch': '0',
      });
      try {
        final response = await _get(suggestUri, language: language);
        final rjCodes = extractDlsiteProductIdsFromSuggestResponse(response);
        if (rjCodes.isNotEmpty) return rjCodes;
      } on DlsiteMetadataException catch (error) {
        if (error.isNetworkFailure) rethrow;
      } catch (_) {
        // Keep title search resilient when DLsite changes or blocks one endpoint.
      }
    }

    final encodedTitle = Uri.encodeComponent(query);
    for (final site in _productSites) {
      final searchUri = Uri.parse(
        'https://www.dlsite.com/$site/fsr/=/keyword/$encodedTitle',
      );
      try {
        final response = await _get(searchUri, language: language);
        final rjCodes = extractDlsiteProductIdsFromSearchHtml(response);
        if (rjCodes.isNotEmpty) return rjCodes;
      } on DlsiteMetadataException catch (error) {
        if (error.isNetworkFailure) rethrow;
      } catch (_) {
        // Ignore malformed optional search candidates and try the next source.
      }
    }
    return const <String>[];
  }

  static final Map<String, Future<void>> _coverCommitLocks =
      <String, Future<void>>{};

  static String _coverCommitLockKey(String filePath) {
    var normalized = filePath;
    if (normalized.startsWith(r'\\?\UNC\')) {
      normalized = r'\\' + normalized.substring(8);
    } else if (normalized.startsWith(r'\\?\')) {
      normalized = normalized.substring(4);
    }
    normalized = path.normalize(path.absolute(normalized));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static Future<T> _withCoverCommitLock<T>(
    String destinationPath,
    Future<T> Function() action,
  ) async {
    final key = _coverCommitLockKey(destinationPath);
    final previous = _coverCommitLocks[key] ?? Future<void>.value();
    final gate = Completer<void>();
    final tail = previous.then((_) => gate.future);
    _coverCommitLocks[key] = tail;
    try {
      await previous;
      return await action();
    } finally {
      gate.complete();
      if (identical(_coverCommitLocks[key], tail)) {
        unawaited(_coverCommitLocks.remove(key));
      }
    }
  }

  Future<CoverImageReference> downloadCover({
    required String coverUrl,
    required String folderPath,
    required String rjCode,
    String? fileName,
    AppLanguage language = AppLanguage.ja,
  }) async {
    final uri = Uri.parse(coverUrl);
    final extension = _coverExtension(uri);
    final resolvedFileName =
        fileName ?? 'dlsite_${rjCode.toUpperCase()}_cover$extension';
    final request = await _httpClient.getUrl(uri).timeout(_requestTimeout);
    _applyHeaders(request, language);
    final response = await request.close().timeout(_requestTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await _discardResponse(response);
      throw DlsiteMetadataException(
        'Cover download failed: ${response.statusCode}',
      );
    }
    if (response.contentLength > _maxCoverBytes) {
      await _discardResponse(response);
      throw const DlsiteMetadataException('Cover response is too large');
    }

    if (PathMatcher.isContentUri(folderPath)) {
      final bytes = BytesBuilder(copy: false);
      try {
        await for (final chunk in response.timeout(_requestTimeout)) {
          if (bytes.length + chunk.length > _maxCoverBytes) {
            throw const DlsiteMetadataException('Cover response is too large');
          }
          bytes.add(chunk);
        }
      } on TimeoutException {
        throw const DlsiteMetadataException(
          'Cover download timed out',
          isNetworkFailure: true,
        );
      }
      final mimeType =
          response.headers.contentType?.mimeType ?? _coverMimeType(extension);
      final savedCover = await _fileCacheGateway.writeFileBytesToFolder(
        folder: folderPath,
        name: resolvedFileName,
        bytes: bytes.takeBytes(),
        mimeType: mimeType,
      );
      if (savedCover == null) {
        throw const DlsiteMetadataException('Content cover save failed');
      }
      return savedCover;
    }

    final destination = File(path.join(folderPath, resolvedFileName));
    await destination.parent.create(recursive: true);
    // Keep the previous cover readable until the whole response is saved. A
    // sibling temporary directory also isolates simultaneous cover downloads.
    final temporary = await destination.parent.createTemp('.dlsite_cover_');
    final partial = File(path.join(temporary.path, resolvedFileName));
    var received = 0;
    var preserveBackup = false;
    try {
      final sink = partial.openWrite();
      try {
        await for (final chunk in response.timeout(_requestTimeout)) {
          received += chunk.length;
          if (received > _maxCoverBytes) {
            throw const DlsiteMetadataException('Cover response is too large');
          }
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      final backup = File(path.join(temporary.path, '.$resolvedFileName.backup'));
      await _withCoverCommitLock(destination.path, () async {
        var hasBackup = false;
        try {
          if (await destination.exists()) {
            await destination.rename(backup.path);
            hasBackup = true;
          }
          await partial.rename(destination.path);
          if (hasBackup && await backup.exists()) {
            try {
              await backup.delete();
            } catch (error, stackTrace) {
              AppLogService.warning(
                'dlsite_cover_backup_cleanup_failed',
                error: error,
                stackTrace: stackTrace,
              );
            }
          }
        } catch (error, stackTrace) {
          if (hasBackup && await backup.exists()) {
            var reservedRestore = false;
            try {
              await destination.create(exclusive: true);
              reservedRestore = true;
              await backup.rename(destination.path);
            } catch (restoreError, restoreStackTrace) {
              if (reservedRestore) {
                try {
                  if (await destination.exists()) await destination.delete();
                } catch (cleanupError, cleanupStack) {
                  AppLogService.warning(
                    'dlsite_cover_restore_cleanup_failed',
                    error: cleanupError,
                    stackTrace: cleanupStack,
                  );
                }
              }
              preserveBackup = true;
              AppLogService.warning(
                'dlsite_cover_backup_restore_failed backup=${backup.path}',
                error: restoreError,
                stackTrace: restoreStackTrace,
              );
            }
          }
          Error.throwWithStackTrace(error, stackTrace);
        }
      });
      return CoverImageReference(
        displayPath: destination.path,
        sourcePath: destination.path,
      );
    } on TimeoutException {
      throw const DlsiteMetadataException(
        'Cover download timed out',
        isNetworkFailure: true,
      );
    } finally {
      if (preserveBackup) {
        try {
          if (await partial.exists()) await partial.delete();
        } catch (error, stackTrace) {
          AppLogService.warning(
            'dlsite_cover_partial_cleanup_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      } else {
        try {
          await temporary.delete(recursive: true);
        } catch (error, stackTrace) {
          AppLogService.warning(
            'dlsite_cover_temporary_cleanup_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    }
  }

  Future<void> _discardResponse(HttpClientResponse response) async {
    try {
      await response.listen(null).cancel();
    } catch (_) {
      // Best-effort socket cleanup before throwing.
    }
  }

  Future<String> _get(
    Uri uri, {
    required AppLanguage language,
    DlsiteRequestCancellation? cancellation,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt < _maxRequestAttempts; attempt += 1) {
      cancellation?.throwIfCancelled();
      HttpClientRequest? openedRequest;
      StreamSubscription<List<int>>? subscription;
      var attemptRetired = false;
      var responseConsumed = false;
      final removeAbortListener = cancellation?.addListener(() {
        openedRequest?.abort(const DlsiteMetadataCancelledException());
        unawaited(subscription?.cancel());
      });
      try {
        final opening = _httpClient.getUrl(uri).then((request) {
          if (cancellation?.isCancelled == true) {
            request.abort(const DlsiteMetadataCancelledException());
            throw const DlsiteMetadataCancelledException();
          }
          if (attemptRetired) {
            request.abort();
            throw const DlsiteMetadataException('DLsite request attempt ended');
          }
          openedRequest = request;
          return request;
        });
        final request = await (cancellation?.waitFor(opening) ?? opening)
            .timeout(_requestTimeout);
        cancellation?.throwIfCancelled();
        _applyHeaders(request, language);
        final closing = request.close().then((response) {
          if (cancellation?.isCancelled == true) {
            unawaited(_discardResponse(response));
            throw const DlsiteMetadataCancelledException();
          }
          if (attemptRetired) {
            unawaited(_discardResponse(response));
            throw const DlsiteMetadataException('DLsite request attempt ended');
          }
          return response;
        });
        final response = await (cancellation?.waitFor(closing) ?? closing)
            .timeout(_requestTimeout);
        if (response.statusCode >= 200 && response.statusCode < 300) {
          final builder = BytesBuilder(copy: false);
          final completed = Completer<Uint8List>();
          subscription = response.listen(
            builder.add,
            onError: (Object error, StackTrace stackTrace) {
              if (!completed.isCompleted) {
                completed.completeError(error, stackTrace);
              }
            },
            onDone: () {
              if (!completed.isCompleted) {
                completed.complete(builder.takeBytes());
              }
            },
            cancelOnError: true,
          );
          final bytes =
              await (cancellation?.waitFor(completed.future) ??
                      completed.future)
                  .timeout(_requestTimeout);
          responseConsumed = true;
          cancellation?.throwIfCancelled();
          return utf8.decode(bytes, allowMalformed: true);
        }
        await _discardResponse(response);
        responseConsumed = true;
        final error = DlsiteMetadataException(
          'DLsite request failed: ${response.statusCode}',
        );
        if (!_shouldRetryStatus(response.statusCode) ||
            attempt == _maxRequestAttempts - 1) {
          throw error;
        }
        lastError = error;
      } on DlsiteMetadataCancelledException {
        rethrow;
      } on TimeoutException {
        cancellation?.throwIfCancelled();
        const error = DlsiteMetadataException(
          'DLsite request timed out',
          isNetworkFailure: true,
        );
        if (attempt == _maxRequestAttempts - 1) throw error;
        lastError = error;
      } on IOException catch (error) {
        cancellation?.throwIfCancelled();
        final networkError = DlsiteMetadataException(
          'DLsite request failed: $error',
          isNetworkFailure: true,
        );
        if (attempt == _maxRequestAttempts - 1) throw networkError;
        lastError = networkError;
      } finally {
        attemptRetired = true;
        removeAbortListener?.call();
        if (!responseConsumed) {
          openedRequest?.abort();
        }
        await subscription?.cancel();
      }
      final delay = Duration(milliseconds: 250 * (attempt + 1));
      if (cancellation != null) {
        await cancellation.delay(delay);
      } else {
        await Future<void>.delayed(delay);
      }
    }
    if (lastError is DlsiteMetadataException) throw lastError;
    throw const DlsiteMetadataException('DLsite request failed');
  }

  Future<DlsiteMetadata> _fetchProductMetadata(
    Uri uri, {
    required AppLanguage language,
    DlsiteRequestCancellation? cancellation,
  }) async {
    final response = await _get(
      uri,
      language: language,
      cancellation: cancellation,
    );
    final decoding = compute(_computeDecodeDlsiteProductJson, response);
    final metadata = await (cancellation?.waitFor(decoding) ?? decoding);
    if (metadata == null) {
      throw const DlsiteMetadataException(
        'No DLsite metadata found',
        kind: DlsiteMetadataFailureKind.notFound,
      );
    }
    if (metadata.rjCode.isEmpty || metadata.workTitle.isEmpty) {
      throw const DlsiteMetadataException('Incomplete DLsite metadata');
    }
    return metadata;
  }

  Future<DlsiteMetadata?> _decodeProductHtmlAsync(
    String html, {
    required String fallbackRjCode,
    DlsiteRequestCancellation? cancellation,
  }) async {
    final decoding = compute(_computeDecodeDlsiteProductHtml, (
      html: html,
      fallbackRjCode: fallbackRjCode,
    ));
    final metadata = await (cancellation?.waitFor(decoding) ?? decoding);
    if (metadata != null && metadata.dlsiteRegionRestricted) {
      AppLogService.warning(
        'dlsite_metadata_region_restricted rj=${metadata.rjCode}',
      );
    }
    return metadata;
  }

  bool _shouldRetryStatus(int statusCode) {
    return statusCode == HttpStatus.requestTimeout ||
        statusCode == HttpStatus.tooManyRequests ||
        statusCode == HttpStatus.internalServerError ||
        statusCode == HttpStatus.badGateway ||
        statusCode == HttpStatus.serviceUnavailable ||
        statusCode == HttpStatus.gatewayTimeout;
  }

  void _applyHeaders(HttpClientRequest request, AppLanguage language) {
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    );
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/json,text/javascript,text/html,text/*,*/*',
    );
    request.headers.set(
      HttpHeaders.acceptLanguageHeader,
      dlsiteAcceptLanguageForLanguage(language),
    );
    request.headers.set(
      HttpHeaders.cookieHeader,
      'adultchecked=1; __dlsite_com_share_adultchecked=1; '
      'locale=${dlsiteLocaleForLanguage(language)}',
    );
    request.headers.set(HttpHeaders.refererHeader, 'https://www.dlsite.com/');
    request.headers.set('X-Requested-With', 'XMLHttpRequest');
  }

  String _coverExtension(Uri uri) {
    final extension = path.extension(uri.path).toLowerCase();
    if (const <String>{'.jpg', '.jpeg', '.png', '.webp'}.contains(extension)) {
      return extension;
    }
    return '.jpg';
  }

  String _coverMimeType(String extension) {
    return switch (extension.toLowerCase()) {
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.jpeg' => 'image/jpeg',
      '.jpg' => 'image/jpeg',
      _ => 'image/jpeg',
    };
  }
}

DlsiteMetadata? _computeDecodeDlsiteProductJson(String response) {
  final product = decodeDlsiteProductJsonResponse(response);
  if (product == null) return null;
  return DlsiteMetadata.fromProductJson(product);
}

DlsiteMetadata? _computeDecodeDlsiteProductHtml(
  ({String html, String fallbackRjCode}) input,
) => decodeDlsiteProductHtml(input.html, fallbackRjCode: input.fallbackRjCode);

Map<String, dynamic>? decodeDlsiteProductJsonResponse(String response) {
  final decoded = json.decode(response);
  final product = _firstDlsiteProductObject(decoded);
  return product?.cast<String, dynamic>();
}

DlsiteMetadata? decodeDlsiteProductHtml(
  String html, {
  required String fallbackRjCode,
}) {
  final rjCode =
      AudioDetail.findRjCodeInText(fallbackRjCode) ??
      AudioDetail.findRjCodeInText(html) ??
      fallbackRjCode.toUpperCase();
  final title =
      _htmlCapture(
        html,
        RegExp(
          r'<h1[^>]*id=["'
          ']work_name["'
          '][^>]*>(.*?)</h1>',
          caseSensitive: false,
          dotAll: true,
        ),
      ) ??
      _htmlMetaContent(
        html,
        'og:title',
      )?.replaceFirst(RegExp(r'\s*\[[^\]]+\]\s*\|\s*DLsite.*$'), '') ??
      _htmlAttribute(html, 'data-product-name');
  if (title == null || title.isEmpty) return null;
  final regionRestricted =
      RegExp(
        r'''class=["'][^"']*\berror_box_work\b''',
        caseSensitive: false,
      ).hasMatch(html) &&
      RegExp(
        r'国家[・·/／、]区域|國家[・·/／、]地區|country\s*(?:/|or|and)?\s*region|国(?:または|や|・|/)?地域|お住まいの地域',
        caseSensitive: false,
      ).hasMatch(_htmlText(html) ?? '');

  final ogTitle = _htmlMetaContent(html, 'og:title');
  final ogCircleMatch = ogTitle == null
      ? null
      : RegExp(r'^.*\[([^\]]+)\]\s*\|\s*DLsite.*$').firstMatch(ogTitle);
  final ogCircleName = ogCircleMatch?.group(1)?.trim();
  final circleName =
      _htmlAttribute(html, 'data-maker-name') ??
      _htmlCapture(
        html,
        RegExp(
          r"""class=["']maker_name["'][\s\S]*?<a[^>]*>(.*?)</a>""",
          caseSensitive: false,
          dotAll: true,
        ),
      ) ??
      (ogCircleName != null && ogCircleName.isNotEmpty ? ogCircleName : null);
  final coverUrl = _normalizeDlsiteUrl(_htmlMetaContent(html, 'og:image'));
  final rows = <String, String>{};
  for (final row in RegExp(
    r'<tr\b[^>]*>\s*<th\b[^>]*>(.*?)</th>\s*<td\b[^>]*>(.*?)</td>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html)) {
    final label = _htmlText(row.group(1)!);
    if (label != null) rows[label.toLowerCase()] = row.group(2)!;
  }
  String? cell(List<String> labels) {
    for (final label in labels) {
      final value = rows[label];
      if (value != null) return value;
    }
    return null;
  }

  final releaseCell = cell(['販売日', '发售日', '發售日', 'release date']);
  final dateParts =
      RegExp(
        r'/year/(\d{4})/mon/(\d{1,2})/day/(\d{1,2})',
      ).firstMatch(releaseCell ?? '') ??
      RegExp(
        r'(\d{4})[年/-](\d{1,2})[月/-](\d{1,2})',
      ).firstMatch(_htmlText(releaseCell ?? '') ?? '');
  final releaseDate = dateParts == null
      ? null
      : DateTime.tryParse(
          '${dateParts.group(1)}-${dateParts.group(2)!.padLeft(2, '0')}-${dateParts.group(3)!.padLeft(2, '0')}',
        );
  final rating = double.tryParse(_htmlMetaContent(html, 'ratingValue') ?? '');

  return DlsiteMetadata(
    rjCode: rjCode,
    workTitle: title,
    circleName: circleName ?? '',
    voiceActors: _htmlLinkedNames(
      cell(['声優', '声优', '聲優', 'voice actor', 'voice actors']),
    ),
    tags: _htmlLinkedNames(cell(['ジャンル', '分类', '分類', 'genre', 'genres'])),
    releaseDate: releaseDate,
    rating: rating != null && rating > 0 && rating <= 5 ? rating : null,
    coverUrl: coverUrl,
    dlsiteRegionRestricted: regionRestricted,
  );
}

String? _htmlMetaContent(String html, String property) {
  final keyPattern = RegExp(
    '(?:^|\\s)(?:property|name|itemprop)\\s*=\\s*(["\\\'])${RegExp.escape(property)}\\1',
    caseSensitive: false,
  );
  final contentPattern = RegExp(
    r'''(?:^|\s)content\s*=\s*(["'])(.*?)\1''',
    caseSensitive: false,
    dotAll: true,
  );
  for (final tagMatch in RegExp(
    r'<meta\b([^>]*)>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(html)) {
    final attrs = tagMatch.group(1)!;
    if (!keyPattern.hasMatch(attrs)) continue;
    final contentMatch = contentPattern.firstMatch(attrs);
    if (contentMatch == null) continue;
    final text = _htmlText(contentMatch.group(2)!, decodeTags: false);
    if (text != null) return text;
  }
  return null;
}

String? _htmlAttribute(String html, String attributeName) {
  return _htmlCapture(
    html,
    RegExp(
      '${RegExp.escape(attributeName)}=["\\\']([^"\\\']*)["\\\']',
      caseSensitive: false,
      dotAll: true,
    ),
    decodeTags: false,
  );
}

String? _htmlCapture(String html, RegExp pattern, {bool decodeTags = true}) {
  final raw = pattern.firstMatch(html)?.group(1);
  if (raw == null) return null;
  return _htmlText(raw, decodeTags: decodeTags);
}

List<String> _htmlLinkedNames(String? html) => AudioDetail.normalizeList(
  RegExp(r'<a\b[^>]*>(.*?)</a>', caseSensitive: false, dotAll: true)
      .allMatches(html ?? '')
      .map((match) => _htmlText(match.group(1)!))
      .whereType<String>(),
);

String? _htmlText(String raw, {bool decodeTags = true}) {
  final withoutTags = decodeTags
      ? raw.replaceAll(RegExp(r'<[^>]+>'), ' ')
      : raw;
  final decoded = _decodeHtmlEntities(
    withoutTags.replaceAll(RegExp(r'\s+'), ' ').trim(),
  );
  return decoded.isEmpty ? null : decoded;
}

String _decodeHtmlEntities(String value) {
  return value
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');
}

String? _normalizeDlsiteUrl(String? rawUrl) {
  if (rawUrl == null || rawUrl.isEmpty) return null;
  if (rawUrl.startsWith('//')) return 'https:$rawUrl';
  if (rawUrl.startsWith('/')) return 'https://www.dlsite.com$rawUrl';
  return rawUrl;
}

Map<Object?, Object?>? _firstDlsiteProductObject(Object? decoded) {
  if (decoded is List<Object?>) {
    return decoded.whereType<Map<Object?, Object?>>().firstOrNull;
  }
  if (decoded is Map<Object?, Object?>) {
    final map = decoded;
    if (_looksLikeDlsiteProduct(map)) return map;
    for (final key in const <String>['work', 'works', 'products', 'result']) {
      final nested = _firstDlsiteProductObject(map[key]);
      if (nested != null) return nested;
    }
    for (final value in map.values) {
      final nested = _firstDlsiteProductObject(value);
      if (nested != null) return nested;
    }
  }
  return null;
}

bool _looksLikeDlsiteProduct(Map<Object?, Object?> value) {
  return value.containsKey('workno') ||
      value.containsKey('product_id') ||
      value.containsKey('work_name') ||
      value.containsKey('product_name');
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    if (!iterator.moveNext()) return null;
    return iterator.current;
  }
}

String dlsiteLocaleForLanguage(AppLanguage language) {
  return switch (language) {
    AppLanguage.zh => 'zh-cn',
    AppLanguage.ja => 'ja-jp',
    AppLanguage.en => 'en-us',
  };
}

String dlsiteAcceptLanguageForLanguage(AppLanguage language) {
  return switch (language) {
    AppLanguage.zh => 'zh-CN,zh;q=0.9,ja-JP;q=0.8,en;q=0.7',
    AppLanguage.ja => 'ja-JP,ja;q=0.9,zh-CN;q=0.8,en;q=0.7',
    AppLanguage.en => 'en-US,en;q=0.9,ja-JP;q=0.8,zh-CN;q=0.7',
  };
}

List<String> extractDlsiteProductIdsFromSearchHtml(String html) {
  final seen = <String>{};
  final results = <String>[];
  final pattern = RegExp(
    r'product_id/((?:RJ|VJ|BJ)\d{6,})(?![A-Za-z0-9])',
    caseSensitive: false,
  );
  for (final match in pattern.allMatches(html)) {
    final rjCode = match.group(1)?.toUpperCase();
    if (rjCode == null || !seen.add(rjCode)) continue;
    results.add(rjCode);
  }
  return List.unmodifiable(results);
}

List<String> extractDlsiteProductIdsFromSuggestResponse(String response) {
  final jsonText = _unwrapJsonp(response.trim());
  final decoded = json.decode(jsonText);
  if (decoded is! Map) return const <String>[];

  final seen = <String>{};
  final results = <String>[];
  void addWorkNo(Object? value) {
    if (value is! String) return;
    final rjCode = AudioDetail.findRjCodeInText(value);
    if (rjCode == null || !seen.add(rjCode)) return;
    results.add(rjCode);
  }

  final work = decoded['work'];
  if (work is List) {
    for (final item in work) {
      if (item is Map) addWorkNo(item['workno']);
    }
  }

  final maker = decoded['maker'];
  if (maker is List) {
    for (final item in maker) {
      if (item is Map) addWorkNo(item['workno']);
    }
  }

  return List.unmodifiable(results);
}

String _unwrapJsonp(String value) {
  final match = RegExp(
    r'^[A-Za-z_$][\w$.]*\s*\(([\s\S]*)\)\s*;?\s*$',
  ).firstMatch(value);
  if (match != null) {
    return match.group(1)!.trim();
  }
  return value;
}

List<String> buildDlsiteTitleSearchQueries(
  Iterable<String> titles, {
  int maxQueries = 24,
}) {
  final seen = <String>{};
  final queries = <String>[];

  void addQuery(String value) {
    final query = _normalizeSearchTitle(value);
    if (query.isEmpty || !seen.add(query.toLowerCase())) return;
    queries.add(query);
  }

  for (final title in titles) {
    addQuery(title);
    final keywords = extractDlsiteTitleKeywords(title);
    for (var index = 0; index < keywords.length - 2; index += 1) {
      addQuery(
        '${keywords[index]} ${keywords[index + 1]} ${keywords[index + 2]}',
      );
    }
    for (var index = 0; index < keywords.length - 1; index += 1) {
      addQuery('${keywords[index]} ${keywords[index + 1]}');
    }
    for (final keyword in keywords) {
      addQuery(keyword);
    }
    if (queries.length >= maxQueries) break;
  }

  return List.unmodifiable(queries.take(maxQueries));
}

List<String> extractDlsiteTitleKeywords(String value) {
  final normalized = _normalizeSearchTitle(value).toLowerCase();
  if (normalized.isEmpty) return const <String>[];

  final seen = <String>{};
  final keywords = <String>[];
  for (final part in normalized.split(RegExp(r'\s+'))) {
    final keyword = part.trim();
    if (keyword.isEmpty || _isWeakSearchKeyword(keyword)) continue;
    for (final expanded in _expandJapaneseTitleKeyword(keyword)) {
      if (seen.add(expanded)) keywords.add(expanded);
    }
    if (seen.add(keyword)) keywords.add(keyword);
  }
  return List.unmodifiable(keywords);
}

int scoreDlsiteMetadataTitleMatch(
  DlsiteMetadata metadata,
  Iterable<String> keywords,
) {
  final haystack = _normalizeSearchTitle(
    <String>[
      metadata.rjCode,
      metadata.workTitle,
      metadata.circleName,
      ...metadata.voiceActors,
      ...metadata.tags,
    ].join(' '),
  ).toLowerCase();

  var score = 0;
  for (final keyword in keywords.toSet()) {
    if (haystack.contains(keyword.toLowerCase())) score += 1;
  }
  return score;
}

String _normalizeSearchTitle(String value) {
  return value
      .replaceAll(RegExp(r'\.[A-Za-z0-9]{1,8}$'), '')
      .replaceAll(RegExp(r'[\[\]【】「」『』（）()]+'), ' ')
      .replaceAll(RegExp(r'[_\-.\\/+,，、:：;；!！?？]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

bool _isWeakSearchKeyword(String keyword) {
  if (RegExp(r'^rj\d+$').hasMatch(keyword)) return true;
  if (RegExp(r'^\d+$').hasMatch(keyword)) return true;
  if (RegExp(r'^[a-z]$').hasMatch(keyword)) return true;
  return keyword.runes.length < 2;
}

Iterable<String> _expandJapaneseTitleKeyword(String keyword) sync* {
  if (keyword.runes.length < 6) return;

  const meaningfulTerms = <String>[
    '優しい耳舐め専門店',
    '耳舐め専門店',
    '意地悪な足コキ専門店',
    '足コキ専門店',
    '耳舐め',
    '耳なめ',
    '耳かき',
    '足コキ',
    '手コキ',
    'フェラ',
    'パイズリ',
    '専門店',
    '合体',
    '意地悪',
    '優しい',
    '甘やか',
    '叱られ',
    '頭どろどろ',
    'どろどろ',
    '催眠',
    '癒し',
    'ASMR',
  ];
  final lowerKeyword = keyword.toLowerCase();
  for (final term in meaningfulTerms) {
    final normalizedTerm = term.toLowerCase();
    if (lowerKeyword.contains(normalizedTerm)) yield normalizedTerm;
  }

  final compacted = keyword
      .replaceAll('専門店と', '専門店 ')
      .replaceAll('専門店が', '専門店 ')
      .replaceAll('意地悪な', '意地悪 ')
      .replaceAll('優しい', '優しい ')
      .replaceAll('が', ' ')
      .replaceAll('と', ' ')
      .replaceAll('しちゃった', ' ')
      .replaceAll('されながら', ' ')
      .replaceAll('ながら', ' ')
      .replaceAll('られて', ' ')
      .replaceAll('れて', ' ')
      .replaceAll('になって', ' ')
      .replaceAll('なって', ' ')
      .replaceAll('して', ' ')
      .replaceAll('した', ' ')
      .replaceAll('する', ' ')
      .replaceAll('いいよ', ' ');
  for (final chunk in compacted.split(RegExp(r'\s+'))) {
    final value = chunk.trim();
    if (value.isEmpty || value == keyword || _isWeakSearchKeyword(value)) {
      continue;
    }
    yield value;
  }
}

class _ScoredDlsiteMetadata {
  const _ScoredDlsiteMetadata(this.metadata, this.score);

  final DlsiteMetadata metadata;
  final int score;
}
