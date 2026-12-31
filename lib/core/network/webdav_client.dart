import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode, this.uri});

  final String message;
  final int? statusCode;
  final Uri? uri;

  bool get isUnauthorized =>
      statusCode == HttpStatus.unauthorized ||
      statusCode == HttpStatus.forbidden;

  bool get isNotFound => statusCode == HttpStatus.notFound;

  @override
  String toString() => statusCode == null
      ? 'WebDavException($message)'
      : 'WebDavException(HTTP $statusCode: $message)';
}

class WebDavEntry {
  const WebDavEntry({
    required this.uri,
    required this.name,
    required this.isDirectory,
    this.contentLength,
    this.lastModified,
    this.etag,
    this.contentType,
  });

  final Uri uri;
  final String name;
  final bool isDirectory;
  final int? contentLength;
  final DateTime? lastModified;
  final String? etag;
  final String? contentType;
}

/// Lightweight RFC 4918 WebDAV client shared by remote library browsing and
/// cross-platform sync without external XML or native dependencies.
class WebDavClient {
  WebDavClient({
    required Uri baseUri,
    String? username,
    String? password,
    String? bearerToken,
    bool allowInsecureTls = false,
    Map<String, String> extraHeaders = const <String, String>{},
    HttpClient Function()? httpClientFactory,
    Duration requestTimeout = const Duration(seconds: 20),
  }) : baseUri = normalizeDirectoryUri(baseUri),
       _username = username?.trim() ?? '',
       _password = password ?? '',
       _bearerToken = bearerToken?.trim(),
       _allowInsecureTls = allowInsecureTls,
       _authHeader = _encodeInitialAuth(username, password, bearerToken),
       _extraHeaders = Map<String, String>.unmodifiable(extraHeaders),
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _requestTimeout = requestTimeout;

  final Uri baseUri;
  final String _username;
  final String _password;
  final String? _bearerToken;
  final bool _allowInsecureTls;
  final String? _authHeader;
  final Map<String, String> _extraHeaders;
  final HttpClient Function() _httpClientFactory;
  final Duration _requestTimeout;
  HttpClient? _client;
  _DigestChallenge? _digestChallenge;
  int _digestNonceCount = 0;
  bool _closed = false;

  static const int _multistatusIsolateThresholdBytes = 32 * 1024;
  static const String _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:">'
      '<d:prop>'
      '<d:displayname/>'
      '<d:resourcetype/>'
      '<d:getcontentlength/>'
      '<d:getlastmodified/>'
      '<d:getetag/>'
      '<d:getcontenttype/>'
      '</d:prop>'
      '</d:propfind>';

  static Uri normalizeDirectoryUri(Uri uri) {
    final path = uri.path.isEmpty
        ? '/'
        : (uri.path.endsWith('/') ? uri.path : '${uri.path}/');
    return uri.replace(path: path);
  }

  static int _effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
  }

  static bool isSameOrigin(Uri a, Uri b) =>
      a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      _effectivePort(a) == _effectivePort(b);

  Uri resolveRelativePath(String relativePath, {bool isDirectory = false}) {
    final segments = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty && s != '.')
        .toList(growable: false);
    if (segments.any((s) => s == '..')) {
      throw ArgumentError.value(relativePath, 'relativePath', 'Invalid ..');
    }
    final baseSegments = baseUri.pathSegments
        .where((s) => s.isNotEmpty)
        .toList(growable: true);
    baseSegments.addAll(segments);
    final encodedPath = baseSegments.isEmpty
        ? '/'
        : '/${baseSegments.map(Uri.encodeComponent).join('/')}${isDirectory ? '/' : ''}';
    return baseUri.replace(path: encodedPath);
  }

  Future<void> testConnection() async {
    final entries = await listDirectory(
      baseUri,
      depth: 0,
      includeSelf: true,
    );
    if (entries.isEmpty) {
      throw WebDavException('Empty PROPFIND response', uri: baseUri);
    }
  }

  Future<List<WebDavEntry>> listDirectory(
    Uri directoryUri, {
    int depth = 1,
    bool includeSelf = false,
    int maxResponseBytes = 16 * 1024 * 1024,
  }) async {
    assert(depth == 0 || depth == 1);
    final target = normalizeDirectoryUri(directoryUri);
    final bodyBytes = utf8.encode(_propfindBody);
    final response = await _sendWithDigestRetry(
      'PROPFIND',
      target,
      configure: (request) {
        request.headers.set('Depth', '$depth');
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/xml; charset=utf-8',
        );
        request.contentLength = bodyBytes.length;
        request.add(bodyBytes);
      },
    );
    if (response.statusCode != 207 &&
        (response.statusCode < 200 || response.statusCode >= 300)) {
      await response.listen(null).cancel();
      throw WebDavException(
        'PROPFIND failed',
        statusCode: response.statusCode,
        uri: target,
      );
    }
    final bytes = await _readLimitedBytes(response, maxBytes: maxResponseBytes);
    return bytes.length >= _multistatusIsolateThresholdBytes
        ? Isolate.run(
            () => _decodeAndParseMultistatus(bytes, target, includeSelf),
          )
        : _decodeAndParseMultistatus(bytes, target, includeSelf);
  }

  static List<WebDavEntry> _decodeAndParseMultistatus(
    Uint8List bytes,
    Uri requestUri,
    bool includeSelf,
  ) => parseWebDavMultistatus(
    utf8.decode(bytes, allowMalformed: true),
    requestUri: requestUri,
    includeSelf: includeSelf,
  );

  Future<void> ensureDirectory(Uri directoryUri) async {
    final target = normalizeDirectoryUri(directoryUri);
    final baseSegments = baseUri.pathSegments
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final targetSegments = target.pathSegments
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (targetSegments.length <= baseSegments.length) return;

    // Optimistic leaf-first path: avoid walking ancestor segments on every
    // ensureDirectory call when the target or its parent already exists.
    if (await _exists(target)) return;
    final hasIntermediateAncestors =
        targetSegments.length > baseSegments.length + 1;
    if (await _tryMkcol(target, allowMissingParent: hasIntermediateAncestors)) {
      return;
    }

    for (
      var len = baseSegments.length + 1;
      len < targetSegments.length;
      len++
    ) {
      final currentPath =
          '/${targetSegments.take(len).map(Uri.encodeComponent).join('/')}/';
      final currentUri = baseUri.replace(path: currentPath);
      if (await _exists(currentUri)) continue;
      await _tryMkcol(currentUri);
    }
    await _tryMkcol(target);
  }

  Future<bool> _tryMkcol(Uri uri, {bool allowMissingParent = false}) async {
    final response = await _sendWithDigestRetry(
      'MKCOL',
      uri,
      configure: (request) => request.contentLength = 0,
    );
    await response.listen(null).cancel();
    // 201 Created or 405 Method Not Allowed (already created concurrently).
    if (response.statusCode == HttpStatus.created ||
        response.statusCode == HttpStatus.methodNotAllowed ||
        (response.statusCode >= 200 && response.statusCode < 300)) {
      return true;
    }
    if (allowMissingParent &&
        (response.statusCode == HttpStatus.conflict ||
            response.statusCode == HttpStatus.notFound)) {
      return false;
    }
    throw WebDavException(
      'MKCOL failed',
      statusCode: response.statusCode,
      uri: uri,
    );
  }

  Future<Uint8List> getBytes(
    Uri fileUri, {
    int maxBytes = 64 * 1024 * 1024,
  }) async {
    final response = await _sendWithDigestRetry('GET', fileUri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.listen(null).cancel();
      throw WebDavException(
        'GET failed',
        statusCode: response.statusCode,
        uri: fileUri,
      );
    }
    return _readLimitedBytes(response, maxBytes: maxBytes);
  }

  Future<Uint8List?> getBytesOrNull(
    Uri fileUri, {
    int maxBytes = 4 * 1024 * 1024,
  }) async => (await getFile(fileUri, maxBytes: maxBytes)).bytes;

  Future<({Uint8List? bytes, String? etag, bool notModified})> getFile(
    Uri fileUri, {
    required int maxBytes,
    String? ifNoneMatch,
  }) async {
    final response = await _sendWithDigestRetry(
      'GET',
      fileUri,
      configure: (request) {
        if (ifNoneMatch != null) {
          request.headers.set(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
        }
      },
    );
    if (response.statusCode == HttpStatus.notModified && ifNoneMatch != null) {
      await response.drain<void>().timeout(_requestTimeout);
      return (bytes: null, etag: ifNoneMatch, notModified: true);
    }
    if (response.statusCode == HttpStatus.notFound) {
      await response.listen(null).cancel();
      return (bytes: null, etag: null, notModified: false);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.listen(null).cancel();
      throw WebDavException(
        'GET failed',
        statusCode: response.statusCode,
        uri: fileUri,
      );
    }
    final bytes = await _readLimitedBytes(response, maxBytes: maxBytes);
    return (
      bytes: bytes,
      etag: response.headers.value(HttpHeaders.etagHeader),
      notModified: false,
    );
  }

  Future<void> moveUri({
    required Uri sourceUri,
    required Uri destinationUri,
    bool overwrite = false,
  }) async {
    final response = await _sendWithDigestRetry(
      'MOVE',
      sourceUri,
      configure: (request) {
        request.headers.set('Destination', destinationUri.toString());
        request.headers.set('Overwrite', overwrite ? 'T' : 'F');
        request.contentLength = 0;
      },
    );
    await response.listen(null).cancel();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw WebDavException(
        'MOVE failed',
        statusCode: response.statusCode,
        uri: sourceUri,
      );
    }
  }

  // Different controllers can open independent clients for the same URI.
  static final _writes = <Uri, Future<void>>{};

  Future<void> putBytesAtomic(
    Uri fileUri,
    Uint8List bytes, {
    String? expectedEtag,
    bool createOnly = false,
  }) async {
    final previous = _writes[fileUri];
    final done = Completer<void>();
    _writes[fileUri] = done.future;
    try {
      await previous;
      final random = Random.secure();
      final suffix = base64Url.encode(
        List.generate(15, (_) => random.nextInt(256)),
      );
      final tempUri = fileUri.replace(path: '${fileUri.path}.$suffix.tmp');
      await _putRaw(tempUri, bytes, createOnly: true);
      var moved = false;
      try {
        final response = await _sendWithDigestRetry(
          'MOVE',
          tempUri,
          configure: (request) {
            request.headers.set('Destination', fileUri.toString());
            request.headers.set('Overwrite', createOnly ? 'F' : 'T');
            if (expectedEtag != null) {
              request.headers.set('If', '<$fileUri> ([$expectedEtag])');
            }
            request.contentLength = 0;
          },
        );
        final status = response.statusCode;
        moved = status >= 200 && status < 300;
        await response.listen(null).cancel();
        if (moved) return;
        if (status != HttpStatus.methodNotAllowed &&
            status != HttpStatus.notImplemented) {
          throw WebDavException(
            'MOVE failed',
            statusCode: status,
            uri: fileUri,
          );
        }
        await _putRaw(
          fileUri,
          bytes,
          expectedEtag: expectedEtag,
          createOnly: createOnly,
        );
      } finally {
        if (!moved) await _deleteIgnoreNotFound(tempUri);
      }
    } finally {
      done.complete();
      if (identical(_writes[fileUri], done.future)) {
        unawaited(_writes.remove(fileUri));
      }
    }
  }

  Future<void> delete(Uri resourceUri) async {
    final response = await _sendWithDigestRetry(
      'DELETE',
      resourceUri,
      configure: (request) => request.contentLength = 0,
    );
    await response.listen(null).cancel();
    if (response.statusCode != HttpStatus.notFound &&
        (response.statusCode < 200 || response.statusCode >= 300)) {
      throw WebDavException(
        'DELETE failed',
        statusCode: response.statusCode,
        uri: resourceUri,
      );
    }
  }

  void close({bool force = false}) {
    if (_closed) return;
    _closed = true;
    _client?.close(force: force);
    _client = null;
  }

  Future<bool> _exists(Uri uri) async {
    final response = await _sendWithDigestRetry(
      'PROPFIND',
      uri,
      configure: (request) {
        request.headers.set('Depth', '0');
        request.contentLength = 0;
      },
    );
    await response.listen(null).cancel();
    if (response.statusCode == 207 ||
        (response.statusCode >= 200 && response.statusCode < 300)) {
      return true;
    }
    if (response.statusCode == HttpStatus.notFound) return false;
    throw WebDavException(
      'Existence check failed',
      statusCode: response.statusCode,
      uri: uri,
    );
  }

  Future<void> _putRaw(
    Uri uri,
    Uint8List bytes, {
    String? expectedEtag,
    bool createOnly = false,
  }) async {
    final response = await _sendWithDigestRetry(
      'PUT',
      uri,
      configure: (request) {
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/octet-stream',
        );
        if (createOnly) request.headers.set(HttpHeaders.ifNoneMatchHeader, '*');
        if (expectedEtag != null) {
          request.headers.set(HttpHeaders.ifMatchHeader, expectedEtag);
        }
        request.contentLength = bytes.length;
        request.add(bytes);
      },
    );
    await response.listen(null).cancel();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw WebDavException(
        'PUT failed',
        statusCode: response.statusCode,
        uri: uri,
      );
    }
  }

  Future<void> _deleteIgnoreNotFound(Uri uri) async {
    try {
      await delete(uri);
    } on Object {
      // Best-effort cleanup of temporary upload artifact.
    }
  }

  Future<HttpClientResponse> _sendWithDigestRetry(
    String method,
    Uri uri, {
    void Function(HttpClientRequest request)? configure,
  }) async {
    final first = await _openRequest(method, uri);
    configure?.call(first);
    final response = await first.close().timeout(_requestTimeout);
    if (response.statusCode != HttpStatus.unauthorized ||
        !isSameOrigin(uri, baseUri) ||
        _bearerToken != null && _bearerToken.isNotEmpty ||
        (_username.isEmpty && _password.isEmpty)) {
      return response;
    }
    final challenges = response.headers[HttpHeaders.wwwAuthenticateHeader];
    final parsed = _DigestChallenge.tryParse(challenges);
    if (parsed == null) return response;
    await response.listen(null).cancel();
    _digestChallenge = parsed;
    _digestNonceCount = 0;
    final retry = await _openRequest(method, uri);
    configure?.call(retry);
    return retry.close().timeout(_requestTimeout);
  }

  Future<HttpClientRequest> _openRequest(String method, Uri uri) async {
    if (_closed) throw StateError('WebDavClient is closed');
    var client = _client;
    if (client == null) {
      client = _httpClientFactory()..connectionTimeout = _requestTimeout;
      if (_allowInsecureTls) {
        final expectedHost = baseUri.host.toLowerCase();
        final expectedPort = _effectivePort(baseUri);
        client.badCertificateCallback = (cert, host, port) =>
            host.toLowerCase() == expectedHost && port == expectedPort;
      }
      _client = client;
    }
    final request = await client
        .openUrl(method, uri)
        .timeout(_requestTimeout);
    final sameOrigin = isSameOrigin(uri, baseUri);
    request.followRedirects = sameOrigin;
    if (sameOrigin) {
      for (final entry in _extraHeaders.entries) {
        request.headers.set(entry.key, entry.value);
      }
      final digest = _digestChallenge;
      if (digest != null &&
          (_bearerToken == null || _bearerToken.isEmpty) &&
          (_username.isNotEmpty || _password.isNotEmpty)) {
        final header = digest.buildHeader(
          method: method,
          uri: uri,
          username: _username,
          password: _password,
          nonceCount: ++_digestNonceCount,
        );
        request.headers.set(HttpHeaders.authorizationHeader, header);
      } else if (_authHeader != null) {
        request.headers.set(HttpHeaders.authorizationHeader, _authHeader);
      }
    }
    return request;
  }

  Future<Uint8List> _readLimitedBytes(
    HttpClientResponse response, {
    required int maxBytes,
  }) async {
    if (response.contentLength > maxBytes) {
      await response.listen(null).cancel();
      throw WebDavException('Response exceeds $maxBytes bytes');
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in response.timeout(_requestTimeout)) {
      total += chunk.length;
      if (total > maxBytes) {
        throw WebDavException('Response exceeds $maxBytes bytes');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static String? _encodeInitialAuth(
    String? username,
    String? password,
    String? bearerToken,
  ) {
    final token = bearerToken?.trim() ?? '';
    if (token.isNotEmpty) return 'Bearer $token';
    final user = username?.trim() ?? '';
    if (user.toLowerCase() == 'bearer' &&
        password != null &&
        password.trim().isNotEmpty) {
      return 'Bearer ${password.trim()}';
    }
    if (user.isEmpty && (password == null || password.isEmpty)) return null;
    return 'Basic ${base64.encode(utf8.encode('$user:${password ?? ''}'))}';
  }
}

final class _DigestChallenge {
  const _DigestChallenge({
    required this.realm,
    required this.nonce,
    this.qop,
    this.opaque,
    this.algorithm = 'MD5',
  });

  final String realm;
  final String nonce;
  final String? qop;
  final String? opaque;
  final String algorithm;

  static final RegExp _paramPattern = RegExp(
    r'([A-Za-z0-9_-]+)\s*=\s*(?:"([^"]*)"|([^,\s]+))',
  );

  static _DigestChallenge? tryParse(List<String>? headers) {
    if (headers == null || headers.isEmpty) return null;
    for (final raw in headers) {
      final trimmed = raw.trim();
      if (!trimmed.toLowerCase().startsWith('digest ')) continue;
      final params = <String, String>{};
      for (final match in _paramPattern.allMatches(trimmed.substring(7))) {
        final key = match.group(1)!.toLowerCase();
        final value = match.group(2) ?? match.group(3) ?? '';
        params[key] = value;
      }
      final realm = params['realm'];
      final nonce = params['nonce'];
      if (realm == null || nonce == null) continue;
      final rawQop = params['qop']?.trim() ?? '';
      final qopTokens = rawQop
          .split(',')
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet();
      if (qopTokens.isNotEmpty && !qopTokens.contains('auth')) continue;
      final selectedQop = qopTokens.contains('auth') ? 'auth' : null;
      final algorithm = (params['algorithm'] ?? 'MD5').toUpperCase();
      if (!const {'MD5', 'MD5-SESS', 'SHA-256', 'SHA-256-SESS'}
          .contains(algorithm)) {
        continue;
      }
      return _DigestChallenge(
        realm: realm,
        nonce: nonce,
        qop: selectedQop,
        opaque: params['opaque'],
        algorithm: algorithm,
      );
    }
    return null;
  }

  String _hash(String input) {
    final bytes = utf8.encode(input);
    if (algorithm == 'SHA-256' || algorithm == 'SHA-256-SESS') {
      return sha256.convert(bytes).toString();
    }
    return md5.convert(bytes).toString();
  }

  String buildHeader({
    required String method,
    required Uri uri,
    required String username,
    required String password,
    required int nonceCount,
  }) {
    final uriPath = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    final ha1Base = _hash('$username:$realm:$password');
    final random = Random.secure();
    final cnonce = List<int>.generate(8, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final ha1 = algorithm.endsWith('-SESS')
        ? _hash('$ha1Base:$nonce:$cnonce')
        : ha1Base;
    final ha2 = _hash('$method:$uriPath');
    final nc = nonceCount.toRadixString(16).padLeft(8, '0');
    final response = qop == 'auth'
        ? _hash('$ha1:$nonce:$nc:$cnonce:auth:$ha2')
        : _hash('$ha1:$nonce:$ha2');
    final parts = <String>[
      'username="${_escape(username)}"',
      'realm="${_escape(realm)}"',
      'nonce="${_escape(nonce)}"',
      'uri="${_escape(uriPath)}"',
      'algorithm=$algorithm',
      'response="$response"',
      if (qop != null) ...['qop=$qop', 'nc=$nc', 'cnonce="$cnonce"'],
      if (opaque != null) 'opaque="${_escape(opaque!)}"',
    ];
    return 'Digest ${parts.join(', ')}';
  }

  static String _escape(String value) =>
      value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
}

final RegExp _responseElementPattern = RegExp(
  r'<(?:[A-Za-z0-9_.-]+:)?response(?:\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?response>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _propstatElementPattern = RegExp(
  r'<(?:[A-Za-z0-9_.-]+:)?propstat(?:\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?propstat>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _collectionTagPattern = RegExp(
  r'<(?:[A-Za-z0-9_.-]+:)?collection(?:\s[^>]*)?/?>',
  caseSensitive: false,
);

final RegExp _httpStatusPattern = RegExp(r'HTTP/\d+(?:\.\d+)?\s+(\d{3})');

final RegExp _cdataPattern = RegExp(r'<!\[CDATA\[(.*?)\]\]>', dotAll: true);
final RegExp _hexEntityPattern = RegExp(r'&#x([0-9A-Fa-f]+);');
final RegExp _decimalEntityPattern = RegExp(r'&#([0-9]+);');

RegExp _buildDavTagPattern(String localName) => RegExp(
  '<(?:[A-Za-z0-9_.-]+:)?$localName(?:\\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?$localName>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _hrefTagPattern = _buildDavTagPattern('href');
final RegExp _statusTagPattern = _buildDavTagPattern('status');
final RegExp _propTagPattern = _buildDavTagPattern('prop');
final RegExp _resourceTypeTagPattern = _buildDavTagPattern('resourcetype');
final RegExp _displayNameTagPattern = _buildDavTagPattern('displayname');
final RegExp _contentLengthTagPattern = _buildDavTagPattern('getcontentlength');
final RegExp _lastModifiedTagPattern = _buildDavTagPattern('getlastmodified');
final RegExp _etagTagPattern = _buildDavTagPattern('getetag');
final RegExp _contentTypeTagPattern = _buildDavTagPattern('getcontenttype');

/// Parses RFC 4918 `<multistatus>` XML across diverse server namespace styles.
List<WebDavEntry> parseWebDavMultistatus(
  String xml, {
  required Uri requestUri,
  bool includeSelf = false,
}) {
  final normalizedSelfPath = _canonicalDecodedPath(requestUri.path);
  final entries = <WebDavEntry>[];
  for (final match in _responseElementPattern.allMatches(xml)) {
    final responseBody = match.group(1)!;
    final rawHref = _extractFirstTagText(responseBody, _hrefTagPattern)?.trim();
    if (rawHref == null || rawHref.isEmpty) continue;

    String? propXml;
    for (final propstatMatch in _propstatElementPattern.allMatches(
      responseBody,
    )) {
      final block = propstatMatch.group(1)!;
      final statusText = _extractFirstTagText(block, _statusTagPattern) ?? '';
      final statusCode = int.tryParse(
        _httpStatusPattern.firstMatch(statusText)?.group(1) ?? '',
      );
      if (statusCode == null || (statusCode >= 200 && statusCode < 300)) {
        propXml = _extractFirstTagInnerXml(block, _propTagPattern) ?? block;
        break;
      }
    }
    propXml ??=
        _extractFirstTagInnerXml(responseBody, _propTagPattern) ?? responseBody;

    final resourceTypeXml =
        _extractFirstTagInnerXml(propXml, _resourceTypeTagPattern) ?? '';
    final isCollection =
        _collectionTagPattern.hasMatch(resourceTypeXml) ||
        rawHref.endsWith('/');
    final resolvedUri = _resolveHref(requestUri, rawHref, isCollection);
    final candidatePath = _canonicalDecodedPath(resolvedUri.path);
    if (!includeSelf && candidatePath == normalizedSelfPath) {
      continue;
    }

    final decodedSegments = resolvedUri.path
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(_safeDecodeUriSegment)
        .toList(growable: false);
    final fallbackName = decodedSegments.isEmpty ? '' : decodedSegments.last;
    final displayName =
        _extractFirstTagText(propXml, _displayNameTagPattern)?.trim();
    final name = fallbackName.isNotEmpty
        ? fallbackName
        : (displayName ?? '');
    if (name.isEmpty && !includeSelf) continue;

    final rawLength =
        _extractFirstTagText(propXml, _contentLengthTagPattern)?.trim();
    final rawModified =
        _extractFirstTagText(propXml, _lastModifiedTagPattern)?.trim();
    final rawEtag = _extractFirstTagText(propXml, _etagTagPattern)?.trim();
    final rawContentType =
        _extractFirstTagText(propXml, _contentTypeTagPattern)?.trim();

    entries.add(
      WebDavEntry(
        uri: resolvedUri,
        name: name,
        isDirectory: isCollection,
        contentLength: rawLength == null ? null : int.tryParse(rawLength),
        lastModified: rawModified == null ? null : _parseWebDavDate(rawModified),
        etag: rawEtag?.isEmpty == true ? null : rawEtag,
        contentType: rawContentType?.isEmpty == true ? null : rawContentType,
      ),
    );
  }
  return entries;
}

Uri _resolveHref(Uri requestUri, String rawHref, bool isDirectory) {
  final unescaped = _unescapeXmlText(rawHref).trim();
  Uri resolved;
  final hasHttpScheme =
      unescaped.startsWith('http://') || unescaped.startsWith('https://');
  if (hasHttpScheme) {
    final schemeEnd = unescaped.indexOf('://') + 3;
    final pathStart = unescaped.indexOf('/', schemeEnd);
    final normalizedInput = pathStart < 0
        ? unescaped
        : '${unescaped.substring(0, pathStart)}${_encodeHrefPath(unescaped.substring(pathStart))}';
    resolved = Uri.parse(normalizedInput);
  } else {
    final encodedHref = _encodeHrefPath(unescaped);
    try {
      resolved = requestUri.resolve(encodedHref);
    } on FormatException {
      resolved = requestUri.resolve(unescaped);
    }
  }
  final canonicalPath = _encodeHrefPath(resolved.path);
  final normalizedPath =
      isDirectory && !canonicalPath.endsWith('/')
      ? '$canonicalPath/'
      : canonicalPath;
  return resolved.replace(
    scheme: requestUri.scheme,
    host: requestUri.host,
    port: requestUri.hasPort ? requestUri.port : null,
    path: normalizedPath,
  );
}

String _encodeHrefPath(String rawPath) {
  if (rawPath.isEmpty) return '';
  final leadingSlash = rawPath.startsWith('/');
  final trailingSlash = rawPath.length > 1 && rawPath.endsWith('/');
  final segments = rawPath
      .split('/')
      .where((s) => s.isNotEmpty)
      .map((segment) => Uri.encodeComponent(_safeDecodeUriSegment(segment)))
      .join('/');
  if (segments.isEmpty) return leadingSlash ? '/' : '';
  return '${leadingSlash ? '/' : ''}$segments${trailingSlash ? '/' : ''}';
}

String _canonicalDecodedPath(String rawPath) {
  final segments = rawPath
      .split('/')
      .where((s) => s.isNotEmpty)
      .map(_safeDecodeUriSegment)
      .toList(growable: false);
  return segments.isEmpty ? '/' : '/${segments.join('/')}';
}

String _safeDecodeUriSegment(String segment) {
  try {
    return Uri.decodeComponent(segment);
  } on ArgumentError {
    return segment;
  }
}

DateTime? _parseWebDavDate(String value) {
  try {
    return HttpDate.parse(value);
  } on Object {
    return DateTime.tryParse(value);
  }
}

String? _extractFirstTagInnerXml(String xml, RegExp pattern) =>
    pattern.firstMatch(xml)?.group(1);

String? _extractFirstTagText(String xml, RegExp pattern) {
  final inner = _extractFirstTagInnerXml(xml, pattern);
  if (inner == null) return null;
  final strippedCdata = inner.contains('<![CDATA[')
      ? inner.replaceAllMapped(_cdataPattern, (match) => match.group(1) ?? '')
      : inner;
  return _unescapeXmlText(strippedCdata);
}

String _unescapeXmlText(String input) {
  if (!input.contains('&')) return input;
  return input
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAllMapped(_hexEntityPattern, (m) {
        final code = int.tryParse(m.group(1)!, radix: 16);
        return code == null ? m.group(0)! : String.fromCharCode(code);
      })
      .replaceAllMapped(_decimalEntityPattern, (m) {
        final code = int.tryParse(m.group(1)!);
        return code == null ? m.group(0)! : String.fromCharCode(code);
      })
      .replaceAll('&amp;', '&');
}
