import '../domain/asmr_tag_interest.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/media/dlsite_metadata.dart';
import '../domain/asmr_models.dart';
import '../domain/asmr_media_sources.dart';
import 'asmr_request_cancellation.dart';

export 'asmr_request_cancellation.dart';

typedef AsmrWorkEdition = ({String code, String label, int asmrOneId});
typedef AsmrPlaylist = ({String id, String name});
typedef AsmrWorkInfo = ({AsmrWork work, List<AsmrWorkEdition> editions});

class AsmrApiService {
  AsmrApiService({HttpClient? httpClient, Uri? baseUri})
    : _httpClient = httpClient ?? HttpClient() {
    try {
      _httpClient.connectionTimeout = _requestTimeout;
    } catch (_) {
      // Test doubles and platform clients may not expose socket settings.
    }
    if (baseUri != null) {
      _candidateDomains = [baseUri.toString(), ...asmrApiDomains];
    } else {
      _candidateDomains = List.of(asmrApiDomains);
    }
  }

  final HttpClient _httpClient;
  late final List<String> _candidateDomains;
  int _currentDomainIndex = 0;
  bool _closed = false;
  AsmrApiException? _lastServerError;

  bool get isClosed => _closed;
  AsmrApiException? get lastServerError => _lastServerError;

  void setPreferredDomain(String domain) {
    if (!asmrApiDomains.contains(domain)) {
      throw ArgumentError.value(domain, 'domain');
    }
    _candidateDomains.remove(domain);
    _candidateDomains.insert(0, domain);
    _currentDomainIndex = 0;
  }

  void close({bool force = true}) {
    if (_closed) return;
    _closed = true;
    _httpClient.close(force: force);
  }

  static bool isOfficialMediaUrl(String? value) {
    final host = Uri.tryParse(value?.trim() ?? '')?.host.toLowerCase() ?? '';
    return isAsmrApiHost(host) ||
        host == 'kiko-play-niptan.one' ||
        host.endsWith('.kiko-play-niptan.one');
  }

  static List<String> mediaStreamUrlsForHash(String hash) =>
      _mediaUrlsForHash(hash, operation: 'stream');

  static List<String> mediaDownloadUrlsForHash(String hash) =>
      _mediaUrlsForHash(hash, operation: 'download');

  static List<String> _mediaUrlsForHash(
    String hash, {
    required String operation,
  }) {
    final segments = hash
        .trim()
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty ||
        segments.any((segment) => segment == '.' || segment == '..')) {
      return const <String>[];
    }
    return asmrApiDomains
        .map(
          (domain) => Uri.parse(domain)
              .replace(
                pathSegments: <String>['api', 'media', operation, ...segments],
              )
              .toString(),
        )
        .toList(growable: false);
  }

  static const String _acceptLanguage = 'zh-CN,zh;q=0.9,en;q=0.8';
  static const Duration _requestTimeout = Duration(seconds: 15);
  static const Duration _mediaProbeTimeout = Duration(seconds: 4);

  /// The public tag directory is an unpaginated array; reject partial envelopes.
  Future<List<AsmrTag>> fetchTagCatalog() =>
      _fetchInterestCatalog('/api/tags/');

  /// The public voice actor directory uses UUIDs and is also an unpaginated array.
  Future<List<AsmrTag>> fetchVoiceActorCatalog() =>
      _fetchInterestCatalog('/api/vas/');

  Future<List<AsmrTag>> fetchCircleCatalog() =>
      _fetchInterestCatalog('/api/circles/');

  Future<List<AsmrTag>> _fetchInterestCatalog(String path) async {
    final response = await _send(
      method: 'GET',
      path: path,
      decodeResponse: _decodeInterestCatalog,
    );
    if (response is FormatException) throw response;
    if (response is List<AsmrTag>) return response;
    throw const FormatException('Expected complete ASMR interest directory');
  }

  Future<AsmrAuthSession> login({
    required String name,
    required String password,
  }) async {
    final response = await _sendJsonRequest(
      method: 'POST',
      path: '/api/auth/me',
      body: <String, Object?>{'name': name, 'password': password},
    );
    final token = (response['token'] as String?) ?? '';
    final user = response['user'] as Map<String, dynamic>? ?? response;
    final userName =
        (user['name'] as String?) ??
        (user['username'] as String?) ??
        (user['userName'] as String?) ??
        name;
    if (token.trim().isEmpty) {
      throw const HttpException('ASMR login response did not include a token.');
    }
    return AsmrAuthSession(token: token, userName: userName);
  }

  Future<AsmrAuthSession?> checkSession(String token) async {
    final response = await _sendJsonRequest(
      method: 'GET',
      path: '/api/auth/me',
      token: token,
    );
    final user = response['user'] as Map<String, dynamic>? ?? response;
    final loggedIn = user['loggedIn'] as bool? ?? token.trim().isNotEmpty;
    if (!loggedIn) {
      return null;
    }
    final userName =
        (user['name'] as String?) ??
        (user['username'] as String?) ??
        (user['userName'] as String?) ??
        '';
    final newToken = (response['token'] as String?)?.trim();
    return AsmrAuthSession(
      token: (newToken != null && newToken.isNotEmpty) ? newToken : token,
      userName: userName,
    );
  }

  Future<List<AsmrReviewRecord>> fetchReviews({
    required String token,
    String? filter,
    int page = 1,
    String order = 'updated_at',
    String sort = 'desc',
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    final query = <String, String>{
      'order': order,
      'sort': sort,
      'page': '$page',
    };
    if (filter != null && filter.isNotEmpty) {
      query['filter'] = filter;
    }
    final response = await _send(
      method: 'GET',
      path: '/api/review',
      token: token,
      queryParameters: query,
      decodeResponse: _reviewDecoder(language),
      cancellationToken: cancellationToken,
    );
    if (response is List<AsmrReviewRecord>) return response;
    throw const HttpException('Unexpected API response.');
  }

  Future<bool> isWorkCollected(
    int workId, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    if (workId <= 0) return false;
    try {
      await _send(
        method: 'GET',
        path: '/api/workInfo/$workId',
        decodeBody: false,
        cancellationToken: cancellationToken,
      );
      return true;
    } on AsmrApiException catch (error) {
      if (error.statusCode == HttpStatus.notFound) {
        return false;
      }
      rethrow;
    }
  }

  Future<AsmrWorkInfo> fetchWorkInfo(
    int workId, {
    String? token,
    required AsmrContentLanguage language,
  }) async {
    final response = await _send(
      method: 'GET',
      path: '/api/workInfo/$workId',
      token: token,
      decodeResponse: _workInfoDecoder(language),
    );
    if (response is AsmrWorkInfo) return response;
    throw const FormatException('Invalid ASMR.ONE work information');
  }

  Future<void> putReviewProgress({
    required int workId,
    required String progress,
    required String token,
  }) async {
    await _send(
      method: 'PUT',
      path: '/api/review',
      token: token,
      // Kikoeru defaults starOnly=true unless starOnly=false is sent, which
      // fails with HTTP 500 when rating is omitted on progress-only updates.
      queryParameters: const <String, String>{
        'starOnly': 'false',
        'progressOnly': 'true',
      },
      body: <String, Object?>{'work_id': workId, 'progress': progress},
      decodeBody: false,
      failoverOnJsonServerError: false,
    );
  }

  Future<void> putReview({
    required int workId,
    required String token,
    WorkListenStatus? progress,
    int? userRating,
    String? reviewText,
    bool progressOnly = false,
    bool starOnly = false,
  }) async {
    if (progressOnly) {
      if (progress != null) {
        await putReviewProgress(
          workId: workId,
          progress: progress.wireValue,
          token: token,
        );
      }
      return;
    }
    final query = <String, String>{'starOnly': starOnly ? 'true' : 'false'};
    await _send(
      method: 'PUT',
      path: '/api/review',
      token: token,
      queryParameters: query,
      body: <String, Object?>{
        'work_id': workId,
        if (!starOnly) 'progress': progress?.wireValue,
        'rating': userRating,
        if (!starOnly) 'review_text': reviewText ?? '',
      },
      decodeBody: false,
      failoverOnJsonServerError: false,
    );
  }

  Future<void> deleteReview({
    required int workId,
    required String token,
  }) async {
    await _send(
      method: 'DELETE',
      path: '/api/review',
      token: token,
      queryParameters: <String, String>{'work_id': '$workId'},
      decodeBody: false,
      failoverOnJsonServerError: false,
    );
  }

  static const int _inlineDecodeThresholdBytes = 16 * 1024;

  Future<AsmrWorkPage> fetchWorks({
    required String order,
    required String sort,
    int page = 1,
    int pageSize = 40,
    String? token,
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
    Duration? attemptTimeout,
  }) => requestWorks(
    order: order,
    sort: sort,
    page: page,
    pageSize: pageSize,
    token: token,
    language: language,
    cancellationToken: cancellationToken,
    attemptTimeout: attemptTimeout,
  );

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
  }) => requestWorks(
    keyword: keyword,
    order: order,
    sort: sort,
    page: page,
    pageSize: pageSize,
    token: token,
    language: language,
    cancellationToken: cancellationToken,
    attemptTimeout: attemptTimeout,
  );

  Future<AsmrWorkPage> requestWorks({
    String? keyword,
    bool hasSubtitle = false,
    required String order,
    String sort = 'desc',
    int page = 1,
    int pageSize = 40,
    String? token,
    AsmrContentLanguage language = AsmrContentLanguage.zh,
    AsmrRequestCancellationToken? cancellationToken,
    Duration? attemptTimeout,
  }) async {
    if (sort != 'asc' && sort != 'desc') {
      throw ArgumentError.value(sort, 'sort');
    }
    final parameters = <String, Object>{
      'order': order,
      'sort': sort,
      'page': page,
      'pageSize': pageSize,
      'subtitle': hasSubtitle ? 1 : 0,
    };
    final response = await _send(
      method: keyword == null ? 'GET' : 'POST',
      path: keyword == null ? '/api/works' : '/api/search/',
      queryParameters: keyword == null
          ? parameters.map((k, v) => MapEntry(k, '$v'))
          : null,
      body: keyword == null
          ? null
          : {
              ...parameters,
              'keyword': keyword,
              'includeTranslationWorks': true,
            },
      token: token,
      decodeResponse: _workPageDecoder(language),
      cancellationToken: cancellationToken,
      attemptTimeout: attemptTimeout,
    );
    if (response is AsmrWorkPage) return response;
    throw const HttpException('Unexpected API response.');
  }

  Future<List<AsmrPlaylist>> fetchPlaylists({required String token}) =>
      _readPlaylistPages(token, null, (row) {
        final id = row['id']?.toString().trim();
        final name = (row['name'] ?? row['title'])?.toString().trim();
        if (id == null || id.isEmpty || name == null || name.isEmpty) {
          throw const FormatException('Invalid playlist');
        }
        return (id: id, name: name);
      }, (playlist) => playlist.id);

  Future<List<AsmrWork>> fetchPlaylistWorks({
    required String token,
    required String id,
    required AsmrContentLanguage language,
  }) {
    if (id.trim().isEmpty) throw ArgumentError('Missing playlist ID');
    return _readPlaylistPages(token, id, (row) {
      final work = AsmrWork.fromJson(row, language: language);
      if (work.id <= 0) throw const FormatException('Invalid playlist work');
      return work;
    }, (work) => work.workKey);
  }

  Future<List<T>> _readPlaylistPages<T>(
    String token,
    String? id,
    T Function(Map<String, dynamic>) decode,
    String Function(T) key,
  ) async {
    if (token.trim().isEmpty) throw StateError('Sign-in required');
    final items = <String, T>{};
    const size = 100;
    var received = 0;
    for (var page = 1; ; page++) {
      final result = await _send(
        method: 'GET',
        token: token.trim(),
        path: id == null
            ? '/api/playlist/get-playlists'
            : '/api/playlist/get-playlist-works',
        queryParameters: {
          if (id == null) 'filterBy': 'all' else 'id': id,
          'page': '$page',
          'pageSize': '$size',
        },
      );
      final rows = result is Map
          ? result[id == null ? 'playlists' : 'works']
          : result;
      if (rows is! List) {
        throw const FormatException('Invalid playlist response');
      }
      final pagination = result is Map ? result['pagination'] : null;
      final total = pagination is Map
          ? int.tryParse('${pagination['totalCount']}')
          : null;
      final before = items.length;
      for (final row in rows) {
        if (row is! Map<String, dynamic>) {
          throw const FormatException('Invalid playlist row');
        }
        final item = decode(row);
        items[key(item)] = item;
      }
      received += rows.length;
      if (rows.isNotEmpty && items.length == before) {
        throw const FormatException('Incomplete playlist page');
      }
      final complete = total == null
          ? rows.length < size || result is List
          : items.length >= total || (rows.length < size && received >= total);
      if (complete) {
        break;
      }
      if (rows.isEmpty) {
        throw const FormatException('Incomplete playlist page');
      }
    }
    return items.values.toList(growable: false);
  }

  Future<List<AsmrTrackFile>> fetchTrackTree(
    int workId, {
    String? token,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    final response = await _send(
      method: 'GET',
      path: '/api/tracks/$workId',
      token: token,
      decodeResponse: _decodeTrackTree,
      cancellationToken: cancellationToken,
    );
    if (response is List<AsmrTrackFile>) return response;
    throw const HttpException('Unexpected API response list.');
  }

  /// Check a media response before fixing a work to one catalog's queue. Never
  /// forward account authorization to a media host or consume the full file.
  Future<void> verifyMediaStream(
    String url, {
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final elapsed = Stopwatch()..start();
    Duration remainingTimeout() {
      final left = _mediaProbeTimeout - elapsed.elapsed;
      return left > Duration.zero ? left : Duration.zero;
    }

    HttpClientRequest? request;
    StreamSubscription<List<int>>? subscription;
    var retired = false;
    var completedNormally = false;
    final removeListener = cancellationToken?.addListener(() {
      request?.abort(const AsmrRequestCancelled());
      unawaited(subscription?.cancel());
    });
    try {
      final opening = _httpClient.getUrl(Uri.parse(url)).then((value) {
        if (retired || cancellationToken?.isCancelled == true) {
          value.abort();
          throw const AsmrRequestCancelled();
        }
        return request = value;
      });
      request = await (cancellationToken?.waitFor(opening) ?? opening).timeout(
        remainingTimeout(),
      );
      request!.headers.set(HttpHeaders.rangeHeader, 'bytes=0-15');
      final closing = request!.close();
      final response = await (cancellationToken?.waitFor(closing) ?? closing)
          .timeout(remainingTimeout());
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          response.headers.contentType?.mimeType == 'text/html') {
        await response.listen(null).cancel();
        throw AsmrApiException(
          'Media is unavailable (${response.statusCode}).',
          statusCode: response.statusCode,
          uri: Uri.parse(url),
          source: AsmrCatalogSource.asmrOne,
        );
      }
      final received = Completer<void>();
      subscription = response.listen(
        (chunk) {
          if (chunk.isNotEmpty && !received.isCompleted) received.complete();
        },
        onDone: () {
          if (!received.isCompleted) {
            received.completeError(
              const HttpException('Empty media response.'),
            );
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!received.isCompleted) received.completeError(error, stack);
        },
        cancelOnError: true,
      );
      await (cancellationToken?.waitFor(received.future) ?? received.future)
          .timeout(remainingTimeout());
      completedNormally = true;
    } finally {
      retired = true;
      removeListener?.call();
      if (!completedNormally) {
        request?.abort();
      }
      await subscription?.cancel();
    }
  }

  Future<Map<String, dynamic>> _sendJsonRequest({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    String? token,
    Object? body,
    AsmrRequestCancellationToken? cancellationToken,
  }) async {
    final response = await _send(
      method: method,
      path: path,
      queryParameters: queryParameters,
      token: token,
      body: body,
      cancellationToken: cancellationToken,
    );
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw const HttpException('Unexpected API response.');
  }

  Future<Object?> _send({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    String? token,
    Object? body,
    bool decodeBody = true,
    bool failoverOnJsonServerError = true,
    ComputeCallback<TransferableTypedData, Object?> decodeResponse =
        _decodeJsonPayload,
    AsmrRequestCancellationToken? cancellationToken,
    Duration? attemptTimeout,
  }) async {
    final effectiveTimeout = attemptTimeout ?? _requestTimeout;
    final domains = List<String>.of(_candidateDomains, growable: false);
    final startDomainIndex = domains.isEmpty
        ? 0
        : _currentDomainIndex % domains.length;
    int attempt = 0;
    Object? lastError;
    StackTrace? lastStackTrace;

    while (attempt < domains.length) {
      cancellationToken?.throwIfCancelled();
      final domainIndex = (startDomainIndex + attempt) % domains.length;
      final domain = domains[domainIndex];
      final baseUri = Uri.parse(domain);
      final uri = baseUri.replace(path: path, queryParameters: queryParameters);

      void Function()? removeAbortListener;
      HttpClientRequest? openedRequest;
      var attemptRetired = false;
      var responseConsumed = false;
      var jsonServerError = false;
      try {
        final opening = _httpClient.openUrl(method, uri).then((request) {
          // openUrl may finish after the caller has already been cancelled.
          if (cancellationToken?.isCancelled ?? false) {
            request.abort(const AsmrRequestCancelled());
            throw const AsmrRequestCancelled();
          }
          if (attemptRetired) {
            request.abort();
            throw const HttpException('ASMR API request attempt has ended.');
          }
          openedRequest = request;
          return request;
        });
        final request = await (cancellationToken?.waitFor(opening) ?? opening)
            .timeout(effectiveTimeout);
        removeAbortListener = cancellationToken?.addListener(
          () => request.abort(const AsmrRequestCancelled()),
        );
        cancellationToken?.throwIfCancelled();
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        request.headers.set(HttpHeaders.acceptLanguageHeader, _acceptLanguage);
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        if (token != null && token.isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        if (body != null) {
          request.add(utf8.encode(json.encode(body)));
        }
        final closing = request.close().then((response) {
          if (cancellationToken?.isCancelled ?? false) {
            unawaited(response.listen(null).cancel());
            throw const AsmrRequestCancelled();
          }
          return response;
        });
        final response = await (cancellationToken?.waitFor(closing) ?? closing)
            .timeout(effectiveTimeout);
        final responseBytes = await _readResponseBytes(
          response,
          cancellationToken,
        );
        responseConsumed = true;
        cancellationToken?.throwIfCancelled();
        if (response.statusCode >= 500 && response.statusCode <= 599) {
          jsonServerError =
              !failoverOnJsonServerError &&
              response.statusCode == HttpStatus.internalServerError &&
              response.headers.contentType?.mimeType == 'application/json';
          final serverError = AsmrApiException(
            'ASMR API server error (${response.statusCode}).',
            statusCode: response.statusCode,
            uri: uri,
            source: AsmrCatalogSource.asmrOne,
          );
          _lastServerError = serverError;
          throw serverError;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw AsmrApiException(
            'ASMR API request failed (${response.statusCode}).',
            statusCode: response.statusCode,
            uri: uri,
            source: AsmrCatalogSource.asmrOne,
          );
        }

        _lastServerError = null;
        final activeIndex = _candidateDomains.indexOf(domain);
        if (activeIndex >= 0) {
          _currentDomainIndex = activeIndex;
        }

        if (!decodeBody || responseBytes.isEmpty) {
          return null;
        }
        final transferable = TransferableTypedData.fromList(<Uint8List>[
          responseBytes,
        ]);
        if (responseBytes.length < _inlineDecodeThresholdBytes) {
          return decodeResponse(transferable);
        }
        // Responses can arrive during a later navigation or dock animation.
        // Transfer raw bytes off the UI isolate so UTF-8 decoding and JSON
        // parsing both happen off-thread without copying large strings.
        final decoding = compute(decodeResponse, transferable);
        return await (cancellationToken?.waitFor(decoding) ?? decoding);
      } catch (error, stackTrace) {
        cancellationToken?.throwIfCancelled();
        if (error is AsmrRequestCancelled) rethrow;
        // Retain an HTTP server response across mirror failover so a trailing
        // unreachable fallback domain does not mask a real 5xx origin outage.
        if (lastError == null ||
            error is AsmrApiException ||
            lastError is! AsmrApiException) {
          lastError = error;
          lastStackTrace = stackTrace;
        }
        if (error is AsmrApiException && error.statusCode < 500) {
          rethrow;
        }
        // Express returns 500 application/json when a review write references a
        // work_id absent from the shared PostgreSQL t_work table; retrying the
        // remaining mirrors hits the same database and multiplies sync latency.
        if (error is AsmrApiException && jsonServerError) {
          rethrow;
        }
        // Model field errors are not endpoint failures; do not retry a domain
        // when a valid response contains an invalid field.
        if (error is Error) rethrow;
      } finally {
        // A timeout also retires this attempt; it must not keep a socket alive
        // after failover has moved on and detached its cancellation listener.
        attemptRetired = true;
        removeAbortListener?.call();
        if (!responseConsumed) {
          openedRequest?.abort();
        }
      }
      attempt++;
    }

    if (lastError != null) {
      Error.throwWithStackTrace(
        lastError,
        lastStackTrace ?? StackTrace.current,
      );
    }
    throw const HttpException('All ASMR API candidates failed.');
  }

  Future<Uint8List> _readResponseBytes(
    HttpClientResponse response,
    AsmrRequestCancellationToken? cancellationToken,
  ) async {
    final builder = BytesBuilder(copy: false);
    final completed = Completer<Uint8List>();
    final subscription = response.listen(
      builder.add,
      onError: (Object error, StackTrace stackTrace) {
        if (!completed.isCompleted) {
          completed.completeError(error, stackTrace);
        }
      },
      onDone: () {
        if (!completed.isCompleted) completed.complete(builder.takeBytes());
      },
      cancelOnError: true,
    );
    // HttpClientRequest.abort no longer affects an already received response;
    // cancel its body subscription too to stop downloading stale response data.
    final removeListener = cancellationToken?.addListener(() {
      unawaited(subscription.cancel());
      if (!completed.isCompleted) {
        completed.completeError(const AsmrRequestCancelled());
      }
    });
    try {
      return await completed.future.timeout(const Duration(seconds: 30));
    } finally {
      removeListener?.call();
      await subscription.cancel();
    }
  }
}

Object? _decodeJsonPayload(TransferableTypedData data) =>
    jsonDecode(utf8.decode(data.materialize().asUint8List()));

// These top-level factories capture only the language, never the service's
// HttpClient, so the complete model conversion can run in the decode isolate.
ComputeCallback<TransferableTypedData, Object?> _workPageDecoder(
  AsmrContentLanguage language,
) {
  return (data) {
    final response = _decodeJsonPayload(data);
    if (response is! Map<String, dynamic>) return response;
    return AsmrWorkPage.fromJson(response, language: language);
  };
}

ComputeCallback<TransferableTypedData, Object?> _workInfoDecoder(
  AsmrContentLanguage language,
) {
  return (data) {
    final json = _decodeJsonPayload(data);
    if (json is! Map<String, dynamic>) return null;
    final work = AsmrWork.fromJson(json, language: language);
    if (work.id <= 0) return null;

    final declared = readDlsiteLanguageEditions(json['language_editions']);
    final translation = json['translation_info'];
    final ownLanguage = translation is Map<Object?, Object?>
        ? translation['lang']
        : null;
    final ownLabel =
        declared
            .where((entry) => entry.rjCode == work.rjCode)
            .firstOrNull
            ?.label ??
        declared
            .where((entry) => entry.language == ownLanguage)
            .firstOrNull
            ?.label ??
        (ownLanguage is String && ownLanguage.trim().isNotEmpty
            ? ownLanguage.trim()
            : null);
    final editions = <AsmrWorkEdition>[
      if (ownLabel != null && work.workCode.isNotEmpty)
        (code: work.workCode, label: ownLabel, asmrOneId: work.id),
    ];
    final seen = {work.workCode};
    // Storefront editions include products that are outside the playable catalog.
    final siblings = json['other_language_editions_in_db'];
    if (siblings is List) {
      for (final item in siblings.whereType<Map<Object?, Object?>>()) {
        final id = item['id'];
        final code = normalizeAsmrWorkCode(item['source_id']?.toString() ?? '');
        final label = item['lang']?.toString().trim() ?? '';
        if (id is! int ||
            id <= 0 ||
            code.isEmpty ||
            label.isEmpty ||
            !seen.add(code)) {
          continue;
        }
        editions.add((code: code, label: label, asmrOneId: id));
      }
    }
    return (work: work, editions: editions);
  };
}

ComputeCallback<TransferableTypedData, Object?> _reviewDecoder(
  AsmrContentLanguage language,
) {
  return (data) {
    final response = _decodeJsonPayload(data);
    if (response is! Map<String, dynamic>) return response;
    final rawWorks = response['works'];
    if (rawWorks is! List<dynamic>) return response;
    final records = <AsmrReviewRecord>[];
    for (final item in rawWorks) {
      if (item is! Map<String, dynamic>) return response;
      final record = AsmrReviewRecord.fromJson(item, language: language);
      if (record.work.id <= 0) return response;
      records.add(record);
    }
    return records;
  };
}

Object? _decodeTrackTree(TransferableTypedData data) {
  final response = _decodeJsonPayload(data);
  // Keep shape validation at the caller, outside endpoint failover.
  if (response is! List<dynamic>) return response;
  return sortRemoteMediaTreeNaturally(
    response.whereType<Map<String, dynamic>>().map(AsmrTrackFile.fromJson),
  );
}

class AsmrApiException extends HttpException {
  const AsmrApiException(
    super.message, {
    required this.statusCode,
    super.uri,
    this.source,
  });

  final int statusCode;
  final AsmrCatalogSource? source;

  bool get isAuthenticationFailure =>
      statusCode == HttpStatus.unauthorized ||
      statusCode == HttpStatus.forbidden ||
      statusCode == 419;

  bool get isServerError => statusCode >= 500 && statusCode <= 599;

  static bool isAuthenticationError(Object error) =>
      error is AsmrApiException && error.isAuthenticationFailure;

  static bool isServerUnavailable(Object? error) =>
      error is AsmrApiException && error.isServerError;
}

Object _decodeInterestCatalog(TransferableTypedData data) {
  final response = _decodeJsonPayload(data);
  if (response is! List || response.isEmpty) {
    return const FormatException('Expected complete ASMR interest directory');
  }
  try {
    return response
        .map((raw) {
          final json = Map<String, dynamic>.from(raw as Map);
          final rawId = json['id'];
          if (rawId is! num && (rawId is! String || rawId.trim().isEmpty)) {
            throw const FormatException('Directory entry is missing an ID');
          }
          final id = rawId is num ? rawId.toInt() : rawId;
          final aliases = <String>{};
          void collect(Object? value) {
            if (value is String && value.trim().isNotEmpty) {
              aliases.add(value.trim());
            }
            if (value is Map) {
              collect(value['name']);
              for (final language in [
                'zh-cn',
                'zh-tw',
                'zh',
                'en-us',
                'en',
                'ja-jp',
                'ja',
              ]) {
                collect(value[language]);
              }
            }
          }

          collect(json);
          collect(json['i18n']);
          if (aliases.isEmpty) {
            throw const FormatException('Tag is missing a name');
          }
          return AsmrTag(
            key: 'online:$id',
            onlineId: id is int ? id : null,
            name: json['name'] as String? ?? aliases.first,
            aliases: aliases,
          );
        })
        .toList(growable: false);
  } on FormatException catch (error) {
    // Model validation belongs outside endpoint failover; the server replied.
    return error;
  }
}
