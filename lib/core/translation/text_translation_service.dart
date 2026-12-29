import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, compute;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../app_language.dart';
import '../cache/app_cache_service.dart';
import '../logging/app_log_service.dart';
import '../persistence/json_document_store.dart';
import 'translation_service_settings.dart';

export 'translation_service_settings.dart';

const textTranslationBatchMaxCharacters = 4000;
const textTranslationBatchMaxItems = 50;
const textTranslationLlmBatchMaxCharacters = 1800;
const textTranslationLlmBatchMaxItems = 20;
const textTranslationCacheDirectoryName = 'page_translations';

enum TextTranslationFailure {
  unavailable,
  invalidResponse,
  rateLimited,
  unusualTraffic,
  unauthorized,
  misconfigured,
}

class CustomTranslationTestOutcome {
  const CustomTranslationTestOutcome({
    this.sampleTranslation,
    this.elapsedMilliseconds,
    this.failure,
  });

  final String? sampleTranslation;
  final int? elapsedMilliseconds;
  final TextTranslationFailure? failure;

  bool get isSuccess => failure == null && sampleTranslation != null;
}

typedef _TranslationConfiguration = ({
  TranslationServiceSettings settings,
  String? apiKey,
  String prompt,
});

class TextTranslationRequest {
  _TranslationConfiguration? _configuration;
  bool _cancelled = false;
  final Set<void Function()> _pendingCancellations = {};
  void Function()? _abort;
  void Function()? _onCancel;

  bool get cancelled => _cancelled;

  @visibleForTesting
  int get pendingOperationCount => _pendingCancellations.length;

  void cancel() {
    if (cancelled) return;
    _cancelled = true;
    final pending = _pendingCancellations.toList(growable: false);
    _pendingCancellations.clear();
    for (final cancel in pending) {
      cancel();
    }
    _abort?.call();
    _onCancel?.call();
  }

  Future<T> _active<T>(Future<T> future) async {
    if (cancelled) throw const _TranslationCancelled();
    final result = Completer<T>();
    void cancel() {
      if (!result.isCompleted) {
        result.completeError(const _TranslationCancelled());
      }
    }

    _pendingCancellations.add(cancel);
    // Observe late errors after cancellation, but release the cancellation
    // listener on completion so a live page cannot retain old result snapshots.
    unawaited(
      future.then<void>(
        (value) {
          if (!result.isCompleted) result.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (!result.isCompleted) result.completeError(error, stack);
        },
      ),
    );
    try {
      return await result.future;
    } finally {
      _pendingCancellations.remove(cancel);
    }
  }
}

class TextTranslationResult {
  TextTranslationResult({
    Map<String, String> translations = const {},
    this.failure,
  }) : translations = Map.unmodifiable(translations);

  final Map<String, String> translations;
  final TextTranslationFailure? failure;
}

typedef _TranslationKey = (String, String, String, String);

class TextTranslationService {
  TextTranslationService({
    HttpClient Function()? clientFactory,
    Uri? endpoint,
    JsonDocumentStore? documentStore,
    Future<Directory> Function()? temporaryDirectory,
    DateTime Function()? now,
    Duration requestInterval = const Duration(milliseconds: 250),
    Duration requestTimeout = const Duration(seconds: 20),
    Duration llmRequestTimeout = const Duration(seconds: 90),
    Duration diskWriteDebounce = const Duration(seconds: 3),
    int memoryCapacity = 2000,
    int diskCapacity = 10000,
    TranslationServiceSettings initialSettings =
        const TranslationServiceSettings(),
    String? initialApiKey,
  }) : assert(memoryCapacity > 0),
       assert(diskCapacity >= memoryCapacity),
       _clientFactory = clientFactory ?? (() => HttpClient()),
       _endpoint =
           endpoint ?? Uri.https('translate.googleapis.com', '/translate_a/t'),
       _documentStore = documentStore,
       _cacheStoreIdentity = documentStore,
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _now = now ?? DateTime.now,
       _requestInterval = requestInterval,
       _requestTimeout = requestTimeout,
       _llmRequestTimeout = llmRequestTimeout,
       _diskWriteDebounce = diskWriteDebounce,
       _memoryCapacity = memoryCapacity,
       _diskCapacity = diskCapacity,
       _settings = initialSettings,
       _apiKey = _normalizeSecret(initialApiKey);

  final HttpClient Function() _clientFactory;
  final Uri _endpoint;
  JsonDocumentStore? _documentStore;
  final JsonDocumentStore? _cacheStoreIdentity;
  final Future<Directory> Function() _temporaryDirectory;
  final DateTime Function() _now;
  final Duration _requestInterval;
  final Duration _requestTimeout;
  final Duration _llmRequestTimeout;
  final Duration _diskWriteDebounce;
  final int _memoryCapacity;
  final int _diskCapacity;
  TranslationServiceSettings _settings;
  String? _apiKey;
  AppLanguage _promptLanguage = AppLanguage.zh;
  final ValueNotifier<int> _configurationRevision = ValueNotifier<int>(0);
  final _requestRevision = ValueNotifier<int>(0);
  final _memory = <_TranslationKey, String>{};
  final _recentlyAccessed = <_TranslationKey, String>{};
  final _pendingDiskAdditions = <_TranslationKey, String>{};
  final _requests = <TextTranslationRequest>{};
  final _backendSignatures = <TextTranslationScene, String>{};
  // Pages and subtitle jobs share the same file even when they own different
  // service instances. Serialize read/modify/write and clearing as one operation.
  static Future<void> _diskTail = Future<void>.value();
  static final _cacheUsers = <TextTranslationService>{};
  static bool _cacheClearHookRegistered = false;

  static void _ensureCacheClearHookRegistered() {
    if (_cacheClearHookRegistered) return;
    _cacheClearHookRegistered = true;
    AppCacheService.addTemporaryCacheClearListener(() {
      for (final user in _cacheUsers.toList(growable: false)) {
        if (identical(user._temporaryDirectory, getTemporaryDirectory)) {
          user._cancelCacheRequests();
        }
      }
    });
  }
  HttpClient? _httpClient;
  Timer? _diskSaveTimer;
  ({String path, JsonDocumentStore? store})? _cacheKey;
  Future<Map<_TranslationKey, String>>? _diskEntries;
  Map<_TranslationKey, String>? _loadedDiskEntries;
  String? _diskRevision;
  Future<void> _googleOperations = Future<void>.value();
  Future<void> _llmOperations = Future<void>.value();
  Future<JsonDocumentLocation?>? _location;
  DateTime? _lastGoogleRequestAt;
  DateTime? _lastLlmRequestAt;
  DateTime? _cooldownUntil;
  TextTranslationFailure? _cooldownFailure;
  DateTime? _llmCooldownUntil;
  TextTranslationFailure? _llmCooldownFailure;
  bool _disposed = false;
  int _cacheEpoch = 0;

  static String? _normalizeSecret(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  JsonDocumentStore get _store => _documentStore ??= DefaultJsonDocumentStore();

  ValueListenable<int> get configurationRevision => _configurationRevision;

  ValueListenable<int> get requestRevision => _requestRevision;

  int maxCharactersFor(TextTranslationScene scene) =>
      _characterLimit(usesCustomBackendFor(scene));

  TranslationServiceSettings get settings => _settings;

  _TranslationConfiguration get _configuration => (
    settings: _settings,
    apiKey: _apiKey,
    prompt: _settings.effectivePromptWithGlossary(_promptLanguage),
  );

  bool usesCustomBackendFor(TextTranslationScene scene) =>
      _settings.usesCustomFor(scene);

  String backendSignatureFor(TextTranslationScene scene) =>
      _backendSignatures[scene] ??= _settings.backendSignatureFor(
        scene,
        prompt: _configuration.prompt,
      );

  void setPromptLanguage(AppLanguage language) {
    if (_disposed || _promptLanguage == language) return;
    final previousPrompt = _configuration.prompt;
    _promptLanguage = language;
    _backendSignatures.clear();
    if (_settings.provider == TranslationProviderKind.openAiCompatible &&
        previousPrompt != _configuration.prompt) {
      _notifyConfigurationChanged();
    }
  }

  void configure(TranslationServiceSettings settings, [String? apiKey]) {
    final normalizedKey = _normalizeSecret(apiKey);
    if (_settings == settings && _apiKey == normalizedKey) return;
    _settings = settings;
    _apiKey = normalizedKey;
    _backendSignatures.clear();
    _notifyConfigurationChanged();
  }

  void _notifyConfigurationChanged() {
    _backendSignatures.clear();
    _llmCooldownUntil = null;
    _llmCooldownFailure = null;
    if (!_disposed) {
      _configurationRevision.value++;
      _requestRevision.value++;
    }
  }

  TextTranslationRequest newRequest({bool pinConfiguration = false}) {
    final request = TextTranslationRequest();
    if (pinConfiguration) {
      request._configuration = _configuration;
    }
    request._onCancel = () => _requests.remove(request);
    if (_disposed) {
      request.cancel();
    } else {
      _requests.add(request);
    }
    return request;
  }

  String? cached(String text, String target, {String source = 'auto'}) =>
      _cachedInternal(text, target, source: source, scene: TextTranslationScene.browse);

  int segmentLimitForScene(TextTranslationScene scene) =>
      _settings.usesCustomFor(scene)
      ? textTranslationLlmBatchMaxCharacters
      : textTranslationBatchMaxCharacters;

  Future<Map<String, String>> lookupCachedInScene(
    Iterable<String> texts,
    String target, {
    String source = 'auto',
    TextTranslationScene scene = TextTranslationScene.browse,
  }) async {
    final normalizedTarget = target.trim();
    if (normalizedTarget.isEmpty) return const {};
    final backend = backendSignatureFor(scene);
    final result = <String, String>{};
    final missing = <String>[];
    for (final text in texts) {
      if (!canTranslateText(text)) continue;
      final mem = _memory[(backend, text, source, normalizedTarget)];
      if (mem != null) {
        result[text] = mem;
      } else {
        missing.add(text);
      }
    }
    if (missing.isEmpty) return result;
    final disk = await _loadDisk();
    for (final text in missing) {
      final hit = disk[(backend, text, source, normalizedTarget)];
      if (hit != null) {
        result[text] = hit;
        _remember((backend, text, source, normalizedTarget), hit);
      }
    }
    return result;
  }

  String? cachedInScene(
    String text,
    String target, {
    String source = 'auto',
    TextTranslationScene scene = TextTranslationScene.browse,
  }) {
    if (runtimeType != TextTranslationService) {
      return cached(text, target, source: source);
    }
    return _cachedInternal(text, target, source: source, scene: scene);
  }

  String? _cachedInternal(
    String text,
    String target, {
    required String source,
    required TextTranslationScene scene,
    String? backend,
  }) {
    final key = (backend ?? backendSignatureFor(scene), text, source, target);
    final value = _memory.remove(key);
    if (value != null) {
      _memory[key] = value;
      _recentlyAccessed.remove(key);
      _recentlyAccessed[key] = value;
      while (_recentlyAccessed.length > _memoryCapacity) {
        _recentlyAccessed.remove(_recentlyAccessed.keys.first);
      }
    }
    return value;
  }

  Future<TextTranslationResult> translate(
    List<String> texts, {
    required String target,
    required TextTranslationRequest request,
    String source = 'auto',
  }) => _enqueueTranslate(
    texts,
    target: target,
    source: source,
    scene: TextTranslationScene.browse,
    contextBefore: const <String>[],
    request: request,
  );

  Future<TextTranslationResult> translateInScene(
    List<String> texts, {
    required String target,
    required TextTranslationRequest request,
    String source = 'auto',
    TextTranslationScene scene = TextTranslationScene.browse,
    List<String> contextBefore = const <String>[],
  }) {
    if (runtimeType != TextTranslationService) {
      return translate(texts, target: target, source: source, request: request);
    }
    return _enqueueTranslate(
      texts,
      target: target,
      source: source,
      scene: scene,
      contextBefore: contextBefore,
      request: request,
    );
  }

  Future<TextTranslationResult> _enqueueTranslate(
    List<String> texts, {
    required String target,
    required String source,
    required TextTranslationScene scene,
    required List<String> contextBefore,
    required TextTranslationRequest request,
  }) async {
    if (_disposed || request.cancelled) return TextTranslationResult();
    final configuration = request._configuration ?? _configuration;
    final activeSettings = configuration.settings;
    final useCustom = activeSettings.usesCustomFor(scene);
    final backend = request._configuration == null
        ? backendSignatureFor(scene)
        : activeSettings.backendSignatureFor(
            scene,
            prompt: configuration.prompt,
          );
    if ((!useCustom || activeSettings.isCustomReady) &&
        texts.every((text) => text.length <= _characterLimit(useCustom))) {
      final unique = texts.where(canTranslateText).toSet();
      if (unique.isEmpty) return TextTranslationResult();
      final cached = <String, String>{};
      var allHit = true;
      for (final text in unique) {
        final value = _cachedInternal(
          text,
          target,
          source: source,
          scene: scene,
          backend: backend,
        );
        if (value == null) {
          allHit = false;
          break;
        }
        cached[text] = value;
      }
      if (allHit) {
        return TextTranslationResult(translations: cached);
      }
    }
    final queue = useCustom ? _llmOperations : _googleOperations;
    final task = queue.then(
      (_) => _translate(
        texts,
        target: target,
        source: source,
        scene: scene,
        contextBefore: contextBefore,
        request: request,
      ),
    );
    // A failed caller must not poison the queue for later page requests.
    final tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    if (useCustom) {
      _llmOperations = tail;
    } else {
      _googleOperations = tail;
    }
    try {
      return await request._active(task);
    } on _TranslationCancelled {
      return TextTranslationResult();
    }
  }

  Future<TextTranslationResult> _translate(
    List<String> texts, {
    required String target,
    required String source,
    required TextTranslationScene scene,
    required List<String> contextBefore,
    required TextTranslationRequest request,
  }) async {
    final result = <String, String>{};
    final additions = <_TranslationKey, String>{};
    final epoch = _cacheEpoch;
    final configuration = request._configuration ?? _configuration;
    final activeSettings = configuration.settings;
    final useCustom = activeSettings.usesCustomFor(scene);
    final backend = request._configuration == null
        ? backendSignatureFor(scene)
        : activeSettings.backendSignatureFor(
            scene,
            prompt: configuration.prompt,
          );
    try {
      if (request.cancelled || _disposed) return TextTranslationResult();
      if (useCustom && !activeSettings.isCustomReady) {
        return TextTranslationResult(
          failure: TextTranslationFailure.misconfigured,
        );
      }
      final limit = _characterLimit(useCustom);
      if (texts.any((text) => text.length > limit)) {
        final parts = {
          for (final text in texts)
            text: text.length > limit
                ? textTranslationSegments(text, maxCharacters: limit)
                : [text],
        };
        final translated = await _translate(
          parts.values.expand((segments) => segments).toList(),
          target: target,
          source: source,
          scene: scene,
          contextBefore: contextBefore,
          request: request,
        );
        for (final entry in parts.entries) {
          final sources = entry.value.where(canTranslateText);
          if (sources.isNotEmpty &&
              sources.every(translated.translations.containsKey)) {
            result[entry.key] = entry.value
                .map((part) => translated.translations[part] ?? part)
                .join();
          }
        }
        return TextTranslationResult(
          translations: result,
          failure: translated.failure,
        );
      }
      final unique = texts.where(canTranslateText).toSet();
      for (final text in unique) {
        final value = _cachedInternal(
          text,
          target,
          source: source,
          scene: scene,
          backend: backend,
        );
        if (value != null) result[text] = value;
      }
      if (result.length == unique.length) {
        return TextTranslationResult(translations: result);
      }
      final entries = await request._active(_readDisk());
      for (final text in unique.where((text) => !result.containsKey(text))) {
        final key = (backend, text, source, target);
        final value = entries.remove(key);
        if (value == null) continue;
        entries[key] = value;
        _remember(key, value);
        result[text] = value;
      }
      final missing = unique
          .where((text) => !result.containsKey(text))
          .toList();
      final batches = textTranslationBatches(
        missing,
        maxItems: useCustom
            ? textTranslationLlmBatchMaxItems
            : textTranslationBatchMaxItems,
        maxCharacters: limit,
      );
      var rollingContext = contextBefore
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      if (rollingContext.length > 4) {
        rollingContext = rollingContext.sublist(rollingContext.length - 4);
      }
      for (final batch in batches) {
        final llmInCooldown =
            useCustom &&
            configuration == _configuration &&
            _llmCooldownUntil != null &&
            _now().isBefore(_llmCooldownUntil!);
        final googleInCooldown =
            _cooldownUntil != null && _now().isBefore(_cooldownUntil!);
        final routeDirectlyToGoogle =
            llmInCooldown &&
            configuration.settings.fallbackToGoogleOnLlmFailure &&
            !googleInCooldown;
        if (!useCustom && googleInCooldown) {
          return TextTranslationResult(
            translations: result,
            failure: _cooldownFailure,
          );
        }
        if (llmInCooldown && !routeDirectlyToGoogle) {
          return TextTranslationResult(
            translations: result,
            failure: configuration.settings.fallbackToGoogleOnLlmFailure
                ? _cooldownFailure
                : _llmCooldownFailure,
          );
        }
        final usingGoogleNow = !useCustom || routeDirectlyToGoogle;
        final last = usingGoogleNow ? _lastGoogleRequestAt : _lastLlmRequestAt;
        if (last != null) {
          final delay = _requestInterval - _now().difference(last);
          if (delay > Duration.zero) {
            await request._active(Future<void>.delayed(delay));
          }
        }
        final List<({String text, String backend})> translated;
        if (usingGoogleNow) {
          final googleTexts = await _fetchGoogle(
            batch,
            source,
            target,
            request,
          );
          translated = [
            for (final t in googleTexts) (text: t, backend: 'google'),
          ];
        } else {
          translated = await _fetchOpenAiWithFallback(
            batch,
            source,
            target,
            request,
            llmBackend: backend,
            contextBefore: rollingContext,
            configuration: configuration,
          );
        }
        for (var index = 0; index < batch.length; index++) {
          final item = translated[index];
          final key = (item.backend, batch[index], source, target);
          result[batch[index]] = item.text;
          _remember(key, item.text);
          entries.remove(key);
          entries[key] = item.text;
          additions[key] = item.text;
        }
        if (useCustom) {
          rollingContext = [
            ...rollingContext,
            ...batch.map((line) => line.trim()).where((line) => line.isNotEmpty),
          ];
          if (rollingContext.length > 4) {
            rollingContext = rollingContext.sublist(rollingContext.length - 4);
          }
        }
        while (entries.length > _diskCapacity) {
          entries.remove(entries.keys.first);
        }
      }
      return TextTranslationResult(translations: result);
    } on _TranslationCancelled {
      return TextTranslationResult(translations: result);
    } on _TranslationError catch (error) {
      return TextTranslationResult(
        translations: result,
        failure: error.failure,
      );
    } on IOException {
      return TextTranslationResult(
        translations: result,
        failure: TextTranslationFailure.unavailable,
      );
    } on TimeoutException {
      return TextTranslationResult(
        translations: result,
        failure: TextTranslationFailure.unavailable,
      );
    } finally {
      if (additions.isNotEmpty && epoch == _cacheEpoch) {
        _saveDisk(additions);
      }
    }
  }

  Future<List<String>> fetchAvailableModels({
    required String apiBaseUrl,
    String? apiKey,
    bool useSavedApiKeyIfEmpty = false,
  }) async {
    if (_disposed) return const <String>[];
    final modelsUri = TranslationServiceSettings.resolveModelsUri(apiBaseUrl);
    if (modelsUri == null) {
      throw TextTranslationFailure.misconfigured;
    }
    final normalizedKey =
        _normalizeSecret(apiKey) ?? (useSavedApiKeyIfEmpty ? _apiKey : null);
    try {
      final (status, body) = await _getJson(
        modelsUri,
        apiKey: normalizedKey,
        timeout: _requestTimeout,
      );
      if (status == HttpStatus.unauthorized || status == HttpStatus.forbidden) {
        throw TextTranslationFailure.unauthorized;
      }
      if (status == HttpStatus.ok) {
        final parsed = _parseModelList(body);
        if (parsed.isNotEmpty) return parsed;
      }
      if (status == HttpStatus.notFound) {
        final tagsUri = TranslationServiceSettings.resolveOllamaTagsUri(
          apiBaseUrl,
        );
        if (tagsUri != null && tagsUri != modelsUri) {
          final (ollamaStatus, ollamaBody) = await _getJson(
            tagsUri,
            apiKey: normalizedKey,
            timeout: _requestTimeout,
          );
          if (ollamaStatus == HttpStatus.ok) {
            return _parseModelList(ollamaBody);
          }
        }
      }
      throw TextTranslationFailure.unavailable;
    } on TextTranslationFailure {
      rethrow;
    } on FormatException {
      throw TextTranslationFailure.invalidResponse;
    } on IOException {
      throw TextTranslationFailure.unavailable;
    } on TimeoutException {
      throw TextTranslationFailure.unavailable;
    }
  }

  Future<CustomTranslationTestOutcome> testCustomConfiguration({
    required TranslationServiceSettings settings,
    String? apiKey,
    bool useSavedApiKeyIfEmpty = false,
    String target = 'zh-CN',
  }) async {
    if (_disposed) {
      return const CustomTranslationTestOutcome(
        failure: TextTranslationFailure.unavailable,
      );
    }
    final candidate = settings.copyWith(
      provider: TranslationProviderKind.openAiCompatible,
    );
    if (!candidate.isCustomReady) {
      return const CustomTranslationTestOutcome(
        failure: TextTranslationFailure.misconfigured,
      );
    }
    final resolvedKey =
        _normalizeSecret(apiKey) ?? (useSavedApiKeyIfEmpty ? _apiKey : null);
    final request = newRequest();
    final stopwatch = Stopwatch()..start();
    try {
      final translated = await _fetchOpenAiCompatible(
        const <String>['お疲れ様でした。今日もゆっくり休んでね。'],
        'ja',
        target,
        request,
        contextBefore: const <String>[],
        configuration: (
          settings: candidate,
          apiKey: resolvedKey,
          prompt: candidate.effectivePromptWithGlossary(_promptLanguage),
        ),
        recordCooldown: false,
      );
      stopwatch.stop();
      return CustomTranslationTestOutcome(
        sampleTranslation: translated.single,
        elapsedMilliseconds: stopwatch.elapsedMilliseconds,
      );
    } on _TranslationError catch (error) {
      return CustomTranslationTestOutcome(failure: error.failure);
    } on IOException {
      return const CustomTranslationTestOutcome(
        failure: TextTranslationFailure.unavailable,
      );
    } on TimeoutException {
      return const CustomTranslationTestOutcome(
        failure: TextTranslationFailure.unavailable,
      );
    } finally {
      request.cancel();
    }
  }

  Future<(int, String)> _getJson(
    Uri uri, {
    required String? apiKey,
    required Duration timeout,
  }) async {
    final client = _ensureClient();
    HttpClientRequest? pendingRequest;
    try {
      pendingRequest = await client.getUrl(uri).timeout(timeout);
      pendingRequest.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (apiKey != null && apiKey.isNotEmpty) {
        pendingRequest.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $apiKey',
        );
      }
      final response = await pendingRequest.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      return (response.statusCode, body);
    } finally {
      pendingRequest?.abort();
    }
  }

  HttpClient _ensureClient() {
    final existing = _httpClient;
    if (existing != null) return existing;
    final client = _clientFactory();
    client.connectionTimeout = _requestTimeout;
    return _httpClient = client;
  }

  Future<({HttpClientResponse response, String body})> _postAbortable(
    Uri uri, {
    required TextTranslationRequest request,
    required Duration responseTimeout,
    required void Function(HttpClientRequest req) prepare,
    bool recordLastRequestAt = true,
    bool isLlm = false,
  }) async {
    if (request.cancelled || _disposed) throw const _TranslationCancelled();
    final client = _ensureClient();
    HttpClientRequest? pendingRequest;
    StreamSubscription<String>? responseSubscription;
    var aborted = false;
    var responseCompleted = false;
    request._abort = () {
      aborted = true;
      pendingRequest?.abort(const _TranslationCancelled());
      unawaited(responseSubscription?.cancel());
    };
    try {
      final pending = await request._active(
        client
            .postUrl(uri)
            .then((req) {
              if (aborted || request.cancelled || _disposed) {
                req.abort(const _TranslationCancelled());
                throw const _TranslationCancelled();
              }
              return pendingRequest = req;
            })
            .timeout(_requestTimeout),
      );
      prepare(pending);
      final response = await request._active(
        pending.close().timeout(responseTimeout),
      );
      final body = await _readResponseBody(
        response,
        request: request,
        timeout: responseTimeout,
        onSubscription: (sub) => responseSubscription = sub,
      );
      responseCompleted = true;
      if (request.cancelled) throw const _TranslationCancelled();
      return (response: response, body: body);
    } finally {
      aborted = true;
      if (recordLastRequestAt) {
        if (isLlm) {
          _lastLlmRequestAt = _now();
        } else {
          _lastGoogleRequestAt = _now();
        }
      }
      request._abort = null;
      await responseSubscription?.cancel();
      if (!responseCompleted) {
        pendingRequest?.abort();
      }
    }
  }

  Future<List<String>> _fetchGoogle(
    List<String> texts,
    String source,
    String target,
    TextTranslationRequest request,
  ) async {
    final uri = _endpoint.replace(
      queryParameters: {
        'client': 'dict-chrome-ex',
        'sl': source,
        'tl': target,
      },
    );
    final (:response, :body) = await _postAbortable(
      uri,
      request: request,
      responseTimeout: _requestTimeout,
      prepare: (pending) {
        pending.followRedirects = false;
        pending.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
          charset: 'utf-8',
        );
        pending.write(
          texts.map((text) => 'q=${Uri.encodeQueryComponent(text)}').join('&'),
        );
      },
    );
    final unusual =
        response.statusCode != HttpStatus.ok &&
        body.toLowerCase().contains('unusual traffic');
    if (unusual || response.statusCode == 429 || response.statusCode == 403) {
      final failure = unusual
          ? TextTranslationFailure.unusualTraffic
          : TextTranslationFailure.rateLimited;
      final delay = _resolveCooldownDelay(
        response,
        minimum: Duration(minutes: unusual ? 5 : 1),
      );
      _cooldownUntil = _now().add(delay);
      _cooldownFailure = failure;
      throw _TranslationError(failure);
    }
    if (response.statusCode != HttpStatus.ok) {
      throw const _TranslationError(TextTranslationFailure.unavailable);
    }
    return _parseGoogle(body, texts.length);
  }

  Future<List<({String text, String backend})>> _fetchOpenAiWithFallback(
    List<String> texts,
    String source,
    String target,
    TextTranslationRequest request, {
    required String llmBackend,
    required List<String> contextBefore,
    required _TranslationConfiguration configuration,
  }) async {
    Future<List<({String text, String backend})>> fallbackToGoogle(
      Object reason,
    ) async {
      if (_cooldownUntil != null && _now().isBefore(_cooldownUntil!)) {
        throw _TranslationError(
          _cooldownFailure ?? TextTranslationFailure.rateLimited,
        );
      }
      AppLogService.warning('llm_translation_fallback_to_google reason=$reason');
      final googleTexts = await _fetchGoogle(texts, source, target, request);
      return [for (final t in googleTexts) (text: t, backend: 'google')];
    }

    try {
      final llmTexts = await _fetchOpenAiCompatible(
        texts,
        source,
        target,
        request,
        contextBefore: contextBefore,
        configuration: configuration,
      );
      return [for (final t in llmTexts) (text: t, backend: llmBackend)];
    } on _TranslationError catch (error) {
      if (error.failure == TextTranslationFailure.invalidResponse &&
          texts.length > 1) {
        final mid = texts.length ~/ 2;
        final left = texts.sublist(0, mid);
        final right = texts.sublist(mid);
        final leftTranslated = await _fetchOpenAiWithFallback(
          left,
          source,
          target,
          request,
          llmBackend: llmBackend,
          contextBefore: contextBefore,
          configuration: configuration,
        );
        final rightContext = [
          ...contextBefore,
          ...left.map((line) => line.trim()).where((line) => line.isNotEmpty),
        ];
        final trimmedRightContext = rightContext.length > 4
            ? rightContext.sublist(rightContext.length - 4)
            : rightContext;
        final rightTranslated = await _fetchOpenAiWithFallback(
          right,
          source,
          target,
          request,
          llmBackend: llmBackend,
          contextBefore: trimmedRightContext,
          configuration: configuration,
        );
        return [...leftTranslated, ...rightTranslated];
      }
      if (configuration.settings.fallbackToGoogleOnLlmFailure &&
          error.failure != TextTranslationFailure.unauthorized &&
          error.failure != TextTranslationFailure.misconfigured) {
        return fallbackToGoogle(error.failure);
      }
      rethrow;
    } on IOException catch (error) {
      if (configuration.settings.fallbackToGoogleOnLlmFailure) {
        return fallbackToGoogle(error.runtimeType);
      }
      rethrow;
    } on TimeoutException catch (error) {
      if (configuration.settings.fallbackToGoogleOnLlmFailure) {
        return fallbackToGoogle(error.runtimeType);
      }
      rethrow;
    }
  }

  Future<List<String>> _fetchOpenAiCompatible(
    List<String> texts,
    String source,
    String target,
    TextTranslationRequest request, {
    required List<String> contextBefore,
    required _TranslationConfiguration configuration,
    bool recordCooldown = true,
  }) async {
    if (request.cancelled || _disposed) throw const _TranslationCancelled();
    final (:settings, :apiKey, :prompt) = configuration;
    final uri = TranslationServiceSettings.resolveChatCompletionsUri(
      settings.apiBaseUrl,
    );
    final modelName = settings.model.trim();
    if (uri == null || modelName.isEmpty) {
      throw const _TranslationError(TextTranslationFailure.misconfigured);
    }
    final targetLabel = _languageLabel(target);
    final sourceLabel = source == 'auto'
        ? 'auto-detected source language'
        : _languageLabel(source);
    final systemPrompt =
        '$prompt\n\n'
        'Strict output protocol:\n'
        '- Source language: $sourceLabel\n'
        '- Target language: $targetLabel\n'
        '- Input is a JSON object with "items" (mapping string indices "0".."${texts.length - 1}" to source texts) '
        'and optional "context" (preceding lines for reference only; do NOT include "context" in output).\n'
        '- Output ONLY a valid JSON object with the exact same keys "0".."${texts.length - 1}" '
        'mapped to their translated strings in $targetLabel. Never merge, split, omit, or add keys.';
    final userPayload = <String, Object>{
      if (contextBefore.isNotEmpty) 'context': contextBefore,
      'items': <String, String>{
        for (var i = 0; i < texts.length; i++) '$i': texts[i],
      },
    };
    final (:response, :body) = await _postAbortable(
      uri,
      request: request,
      responseTimeout: _llmRequestTimeout,
      recordLastRequestAt: recordCooldown,
      isLlm: true,
      prepare: (pending) {
        pending.headers.contentType = ContentType(
          'application',
          'json',
          charset: 'utf-8',
        );
        pending.headers.set(HttpHeaders.acceptHeader, 'application/json');
        if (apiKey != null && apiKey.isNotEmpty) {
          pending.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $apiKey',
          );
        }
        pending.add(
          utf8.encode(
            jsonEncode(<String, Object>{
              'model': modelName,
              'temperature': 0.3,
              'stream': false,
              'messages': <Map<String, String>>[
                {'role': 'system', 'content': systemPrompt},
                {'role': 'user', 'content': jsonEncode(userPayload)},
              ],
            }),
          ),
        );
      },
    );
    if (response.statusCode == HttpStatus.unauthorized ||
        response.statusCode == HttpStatus.forbidden) {
      throw const _TranslationError(TextTranslationFailure.unauthorized);
    }
    if (response.statusCode == HttpStatus.tooManyRequests) {
      if (recordCooldown && configuration == _configuration) {
        final delay = _resolveCooldownDelay(
          response,
          minimum: const Duration(seconds: 15),
        );
        _llmCooldownUntil = _now().add(delay);
        _llmCooldownFailure = TextTranslationFailure.rateLimited;
      }
      throw const _TranslationError(TextTranslationFailure.rateLimited);
    }
    if (response.statusCode != HttpStatus.ok) {
      throw const _TranslationError(TextTranslationFailure.unavailable);
    }
    return _parseOpenAiTranslations(body, texts.length);
  }

  Future<String> _readResponseBody(
    HttpClientResponse response, {
    required TextTranslationRequest request,
    required Duration timeout,
    required void Function(StreamSubscription<String>) onSubscription,
  }) async {
    final bodyBuffer = StringBuffer();
    final bodyCompleter = Completer<String>();
    final subscription = utf8.decoder
        .bind(response)
        .listen(
          bodyBuffer.write,
          onError: (Object error, StackTrace stack) {
            if (bodyCompleter.isCompleted) return;
            if (error is FormatException) {
              bodyCompleter.completeError(
                const _TranslationError(TextTranslationFailure.invalidResponse),
                stack,
              );
            } else {
              bodyCompleter.completeError(error, stack);
            }
          },
          onDone: () {
            if (!bodyCompleter.isCompleted) {
              bodyCompleter.complete(bodyBuffer.toString());
            }
          },
          cancelOnError: true,
        );
    onSubscription(subscription);
    try {
      return await request._active(bodyCompleter.future.timeout(timeout));
    } finally {
      await subscription.cancel();
    }
  }

  Duration _resolveCooldownDelay(
    HttpClientResponse response, {
    required Duration minimum,
  }) {
    var delay = minimum;
    final retry = response.headers.value(HttpHeaders.retryAfterHeader);
    final seconds = int.tryParse(retry ?? '');
    Duration? requested;
    if (seconds != null) {
      requested = Duration(seconds: seconds);
    } else if (retry != null) {
      try {
        requested = HttpDate.parse(retry).difference(_now());
      } on FormatException {
        // Invalid Retry-After values do not shorten the minimum cooldown.
      }
    }
    if (requested != null && requested > delay) delay = requested;
    return delay;
  }

  void _remember(_TranslationKey key, String value) {
    _memory.remove(key);
    _memory[key] = value;
    while (_memory.length > _memoryCapacity) {
      _memory.remove(_memory.keys.first);
    }
  }

  Future<JsonDocumentLocation?> _cacheLocation() => _location ??= (() async {
    try {
      final root = await _temporaryDirectory();
      final location = JsonDocumentLocation.folderChild(
        folder: path.join(root.path, textTranslationCacheDirectoryName),
        name: 'cache.json',
      );
      _cacheKey = (path: location.lockKey, store: _cacheStoreIdentity);
      if (!_disposed) {
        _ensureCacheClearHookRegistered();
        _cacheUsers.add(this);
      }
      return location;
    } on Object {
      AppLogService.warning('page_translation_cache_directory_unavailable');
      return null;
    }
  })();

  static Future<T> _serializeDisk<T>(Future<T> Function() operation) {
    final task = _diskTail.then((_) => operation());
    _diskTail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  Future<Map<_TranslationKey, String>> _readDisk() =>
      _diskEntries ??= _loadDisk();

  bool get _useSqliteDiskCache => _cacheStoreIdentity == null;

  Future<Map<_TranslationKey, String>> _loadDisk() async {
    try {
      final location = await _cacheLocation();
      if (location == null) return {};
      if (_useSqliteDiskCache) {
        final dbPath = path.join(location.basePath, 'cache.sqlite');
        final legacyJsonPath = path.join(location.basePath, 'cache.json');
        final capacity = _diskCapacity;
        final nowMs = _now().millisecondsSinceEpoch;
        final decoded = await _serializeDisk(() {
          Map<_TranslationKey, String> run() => _loadTranslationCacheSqlite(
            dbPath: dbPath,
            legacyJsonPath: legacyJsonPath,
            capacity: capacity,
            nowMs: nowMs,
          );
          final shouldOffload =
              IOOverrides.current == null &&
              !Platform.environment.containsKey('FLUTTER_TEST');
          return shouldOffload
              ? Isolate.run(run)
              : Future<Map<_TranslationKey, String>>.value(run());
        });
        _loadedDiskEntries = decoded;
        _diskRevision = null;
        return decoded;
      }
      final snapshot = await _serializeDisk(() => _store.read(location));
      final bytes = snapshot.snapshot?.bytes;
      final capacity = _diskCapacity;
      final decoded = await compute(_decodeTranslationCache, (bytes, capacity));
      _loadedDiskEntries = decoded;
      _diskRevision = snapshot.snapshot?.revision;
      return decoded;
    } on Object {
      AppLogService.warning('page_translation_cache_read_failed');
      return {};
    }
  }

  void _saveDisk(Map<_TranslationKey, String> additions) {
    for (final entry in additions.entries) {
      _pendingDiskAdditions.remove(entry.key);
      _pendingDiskAdditions[entry.key] = entry.value;
    }
    if (_diskWriteDebounce <= Duration.zero) {
      _flushDiskAdditions();
      return;
    }
    _diskSaveTimer?.cancel();
    _diskSaveTimer = Timer(_diskWriteDebounce, _flushDiskAdditions);
  }

  void _flushDiskAdditions() {
    _diskSaveTimer?.cancel();
    _diskSaveTimer = null;
    if (_pendingDiskAdditions.isEmpty) return;
    final changes = <_TranslationKey, String>{};
    for (final entry in _recentlyAccessed.entries) {
      if (_memory.containsKey(entry.key)) {
        changes[entry.key] = entry.value;
      }
    }
    _recentlyAccessed.clear();
    for (final entry in _pendingDiskAdditions.entries) {
      changes.remove(entry.key);
      changes[entry.key] = entry.value;
    }
    _pendingDiskAdditions.clear();
    final epoch = _cacheEpoch;
    unawaited(
      _serializeDisk(() async {
        try {
          if (epoch != _cacheEpoch) return;
          final location = await _cacheLocation();
          if (location == null || epoch != _cacheEpoch) return;
          final capacity = _diskCapacity;
          if (_useSqliteDiskCache) {
            final dbPath = path.join(location.basePath, 'cache.sqlite');
            final nowMs = _now().millisecondsSinceEpoch;
            void run() => _upsertTranslationCacheSqlite(
              dbPath: dbPath,
              changes: changes,
              capacity: capacity,
              nowMs: nowMs,
            );
            if (IOOverrides.current == null && changes.length > 64) {
              await Isolate.run(run);
            } else {
              run();
            }
            if (epoch != _cacheEpoch) return;
            final loaded = _loadedDiskEntries;
            if (loaded != null) {
              for (final entry in changes.entries) {
                loaded.remove(entry.key);
                loaded[entry.key] = entry.value;
              }
              while (loaded.length > capacity) {
                loaded.remove(loaded.keys.first);
              }
            }
            _syncPeerCaches(changes);
            return;
          }
          final loaded = _loadedDiskEntries;
          final expectedRevision = _diskRevision;
          final canEncodeDirectly =
              loaded != null &&
              expectedRevision != null &&
              _cacheUsers.where((peer) => peer._cacheKey == _cacheKey).length <=
                  1;
          if (canEncodeDirectly) {
            for (final entry in changes.entries) {
              loaded.remove(entry.key);
              loaded[entry.key] = entry.value;
            }
            while (loaded.length > capacity) {
              loaded.remove(loaded.keys.first);
            }
            final bytes = await compute(
              _encodeTranslationCache,
              Map<_TranslationKey, String>.of(loaded),
            );
            if (epoch != _cacheEpoch) return;
            final written = await _store.write(
              location: location,
              bytes: bytes,
              mode: JsonDocumentWriteMode.replaceIfRevision,
              expectedRevision: expectedRevision,
            );
            if (written.committed) {
              _diskRevision = written.revision;
              _syncPeerCaches(changes);
              return;
            }
            _diskRevision = null;
          }
          final previous = await _store.read(location);
          if (previous.status == JsonDocumentReadStatus.unreadable) return;
          final snapshot = previous.snapshot;
          final previousBytes = snapshot?.bytes;
          final bytes = await compute(_mergeTranslationCache, (
            previousBytes,
            changes,
            capacity,
          ));
          if (epoch != _cacheEpoch) return;
          final written = await _store.write(
            location: location,
            bytes: bytes,
            mode: snapshot == null
                ? JsonDocumentWriteMode.createIfAbsent
                : JsonDocumentWriteMode.replaceIfRevision,
            expectedRevision: snapshot?.revision,
          );
          if (!written.committed) {
            _diskRevision = null;
            AppLogService.warning('page_translation_cache_write_failed');
          } else {
            _diskRevision = written.revision;
            _syncPeerCaches(changes);
          }
        } on Object {
          // Cache I/O must not discard a successfully translated batch.
          AppLogService.warning('page_translation_cache_write_failed');
        }
      }),
    );
  }

  void _syncPeerCaches(Map<_TranslationKey, String> changes) {
    for (final peer in _cacheUsers) {
      if (peer._cacheKey != _cacheKey || identical(peer, this)) continue;
      final peerDiskFuture = peer._diskEntries;
      if (peerDiskFuture != null) {
        unawaited(
          peerDiskFuture.then((entries) {
            if (peer._disposed ||
                !identical(peer._diskEntries, peerDiskFuture)) {
              return;
            }
            for (final entry in changes.entries) {
              entries.remove(entry.key);
              entries[entry.key] = entry.value;
            }
            while (entries.length > peer._diskCapacity) {
              entries.remove(entries.keys.first);
            }
          }),
        );
      }
      for (final entry in changes.entries) {
        if (peer._memory.containsKey(entry.key)) {
          peer._remember(entry.key, entry.value);
        }
      }
    }
  }

  void _invalidatePeerCaches({bool clearing = false}) {
    for (final peer in _cacheUsers) {
      if (peer._cacheKey != _cacheKey || identical(peer, this)) continue;
      peer._diskEntries = null;
      peer._memory.clear();
      if (clearing) peer._cancelCacheRequests();
    }
  }

  void _cancelCacheRequests() {
    _cacheEpoch++;
    _diskSaveTimer?.cancel();
    _diskSaveTimer = null;
    _pendingDiskAdditions.clear();
    _recentlyAccessed.clear();
    _diskEntries = null;
    _loadedDiskEntries = null;
    _diskRevision = null;
    _memory.clear();
    for (final request in _requests.toList()) {
      request.cancel();
    }
    if (!_disposed) _requestRevision.value++;
  }

  Future<void> clearCache() {
    _cancelCacheRequests();
    final clearing = (() async {
      final location = await _cacheLocation();
      if (location == null) return;
      _invalidatePeerCaches(clearing: true);
      await _serializeDisk(() async {
        if (_useSqliteDiskCache) {
          final dbPath = path.join(location.basePath, 'cache.sqlite');
          final legacyJson = File(path.join(location.basePath, 'cache.json'));
          for (final suffix in const ['', '-wal', '-shm', '-journal']) {
            final file = File('$dbPath$suffix');
            if (await file.exists()) {
              try {
                await file.delete();
              } on FileSystemException {
                // Best-effort clear on temporary translation cache.
              }
            }
          }
          if (await legacyJson.exists()) {
            try {
              await legacyJson.delete();
            } on FileSystemException {
              // Ignore legacy file cleanup failure.
            }
          }
          return;
        }
        final snapshot = (await _store.read(location)).snapshot;
        if (snapshot != null) {
          await _store.delete(
            location: location,
            expectedRevision: snapshot.revision,
          );
        }
      });
    })();
    final tail = Future.wait([
      _googleOperations,
      _llmOperations,
      clearing,
    ]).then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _googleOperations = tail;
    _llmOperations = tail;
    return clearing;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _flushDiskAdditions();
    for (final request in _requests.toList()) {
      request.cancel();
    }
    _httpClient?.close(force: true);
    _httpClient = null;
    _memory.clear();
    _recentlyAccessed.clear();
    _diskEntries = null;
    _loadedDiskEntries = null;
    _diskRevision = null;
    _cacheUsers.remove(this);
    _configurationRevision.dispose();
    _requestRevision.dispose();
  }
}

String _languageLabel(String code) => switch (code) {
  'zh' || 'zh-CN' => 'Simplified Chinese (简体中文)',
  'zh-TW' || 'zh-HK' => 'Traditional Chinese (繁體中文)',
  'en' => 'English',
  'ja' => 'Japanese (日本語)',
  _ => code,
};

List<String> _parseModelList(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) throw const FormatException('Invalid models payload');
  final seen = <String>{};
  final models = <String>[];
  final data = decoded['data'] ?? decoded['models'];
  if (data is! List) return models;
  for (final item in data) {
    if (item is Map) {
      final raw = (item['id'] ?? item['name'])?.toString().trim() ?? '';
      if (raw.isNotEmpty && seen.add(raw)) {
        models.add(raw);
      }
    } else if (item is String && item.trim().isNotEmpty) {
      final raw = item.trim();
      if (seen.add(raw)) models.add(raw);
    }
  }
  return models;
}

final RegExp _thinkingBlockPattern = RegExp(
  r'<think>[\s\S]*?(?:</think>|$)',
  caseSensitive: false,
);
final RegExp _codeFencePattern = RegExp(
  r'^```(?:json)?\s*([\s\S]*?)\s*```$',
  caseSensitive: false,
);

List<String> _parseOpenAiTranslations(String body, int count) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw const FormatException();
    final choices = decoded['choices'];
    String? rawContent;
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is Map) {
        final message = first['message'];
        if (message is Map) {
          final content = message['content'];
          if (content is String) {
            rawContent = content;
          } else if (content is List) {
            rawContent = content
                .whereType<Map<Object?, Object?>>()
                .map((part) => part['text']?.toString() ?? '')
                .join();
          }
        }
      }
    }
    if (rawContent == null || rawContent.trim().isEmpty) {
      throw const FormatException();
    }
    var cleaned = rawContent.replaceAll(_thinkingBlockPattern, '').trim();
    final fenced = _codeFencePattern.firstMatch(cleaned);
    if (fenced != null) {
      cleaned = fenced.group(1)!.trim();
    }
    final openBrace = cleaned.indexOf('{');
    final closeBrace = cleaned.lastIndexOf('}');
    if (openBrace < 0 || closeBrace <= openBrace) {
      throw const FormatException();
    }
    var parsed = jsonDecode(cleaned.substring(openBrace, closeBrace + 1));
    if (parsed is! Map) throw const FormatException();
    if (parsed['items'] is Map && !parsed.containsKey('0')) {
      parsed = parsed['items'] as Map;
    }
    final results = <String>[];
    for (var i = 0; i < count; i++) {
      final value = parsed['$i'];
      if (value is! String || value.trim().isEmpty) {
        throw const FormatException();
      }
      results.add(value.trim());
    }
    return results;
  } on FormatException {
    throw const _TranslationError(TextTranslationFailure.invalidResponse);
  }
}

Map<_TranslationKey, String> _decodeTranslationCache(
  (Uint8List?, int) request,
) {
  final (bytes, capacity) = request;
  final entries = <_TranslationKey, String>{};
  if (bytes == null) return entries;
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map || decoded['version'] != 2) return entries;
  final rows = decoded['entries'];
  if (rows is! List) return entries;
  for (final row in rows) {
    if (row is! List ||
        (row.length != 4 && row.length != 5) ||
        !row.every((value) => value is String)) {
      continue;
    }
    final original = row[2] as String;
    final translated = row[3] as String;
    final backend = row.length == 5 ? row[4] as String : 'google';
    if (backend.isNotEmpty &&
        canTranslateText(original) &&
        translated.trim().isNotEmpty) {
      entries[(backend, original, row[1] as String, row[0] as String)] =
          translated;
    }
  }
  while (entries.length > capacity) {
    entries.remove(entries.keys.first);
  }
  return entries;
}

Uint8List _mergeTranslationCache(
  (Uint8List?, Map<_TranslationKey, String>, int) request,
) {
  final (previous, changes, capacity) = request;
  Map<_TranslationKey, String> entries;
  try {
    entries = _decodeTranslationCache((previous, capacity));
  } on FormatException {
    entries = {};
  }
  for (final entry in changes.entries) {
    entries.remove(entry.key);
    entries[entry.key] = entry.value;
  }
  while (entries.length > capacity) {
    entries.remove(entries.keys.first);
  }
  return _encodeTranslationCache(entries);
}

Uint8List _encodeTranslationCache(Map<_TranslationKey, String> entries) {
  return Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'version': 2,
        'entries': [
          for (final entry in entries.entries)
            if (entry.key.$1 == 'google')
              [entry.key.$4, entry.key.$3, entry.key.$2, entry.value]
            else
              [
                entry.key.$4,
                entry.key.$3,
                entry.key.$2,
                entry.value,
                entry.key.$1,
              ],
        ],
      }),
    ),
  );
}

int _characterLimit(bool custom) => custom
    ? textTranslationLlmBatchMaxCharacters
    : textTranslationBatchMaxCharacters;

Iterable<String> _chunks(String text, int limit) sync* {
  if (limit < 1) throw ArgumentError.value(limit, 'maxCharacters');
  var start = 0;
  while (start < text.length) {
    var end = (start + limit).clamp(0, text.length);
    if (end < text.length &&
        text.codeUnitAt(end - 1) >= 0xD800 &&
        text.codeUnitAt(end - 1) <= 0xDBFF &&
        text.codeUnitAt(end) >= 0xDC00 &&
        text.codeUnitAt(end) <= 0xDFFF) {
      end--;
      if (end == start) throw ArgumentError.value(limit, 'maxCharacters');
    }
    yield text.substring(start, end);
    start = end;
  }
}

List<List<String>> textTranslationBatches(
  List<String> texts, {
  int maxItems = textTranslationBatchMaxItems,
  int maxCharacters = textTranslationBatchMaxCharacters,
}) {
  final batches = <List<String>>[];
  var current = <String>[];
  var characters = 0;
  final parts = texts.expand(
    (text) => text.length <= maxCharacters ? [text] : _chunks(text, maxCharacters),
  );
  for (final text in parts) {
    if (current.isNotEmpty &&
        (current.length == maxItems ||
            characters + text.length > maxCharacters)) {
      batches.add(current);
      current = [];
      characters = 0;
    }
    current.add(text);
    characters += text.length;
  }
  if (current.isNotEmpty) batches.add(current);
  return batches;
}

/// Keep line boundaries and surrounding whitespace out of translation requests.
List<String> textTranslationSegments(
  String text, {
  int maxCharacters = textTranslationBatchMaxCharacters,
}) {
  final segments = <String>[];
  for (final line in RegExp(r'[^\r\n]+|[\r\n]+').allMatches(text)) {
    final value = line.group(0)!;
    for (final part in _chunks(value, maxCharacters)) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) {
        segments.add(part);
      } else {
        final offset = part.indexOf(trimmed);
        if (offset > 0) segments.add(part.substring(0, offset));
        segments.add(trimmed);
        if (offset + trimmed.length < part.length) {
          segments.add(part.substring(offset + trimmed.length));
        }
      }
    }
  }
  return segments;
}

final _fileSuffix = RegExp(
  r'\.(wav|mp3|flac|m4a|aac|ogg|opus|wma|aiff|mp4|mkv|webm|avi|mov|m4v|3gp|jpg|jpeg|png|webp|gif|bmp|txt|md|srt|vtt|lrc|ass|ssa|pdf|zip|rar|7z)$',
  caseSensitive: false,
);
final _workNumber = RegExp(r'^(RJ|BJ|VJ)\d+$', caseSensitive: false);
final _letters = RegExp(r'\p{L}', unicode: true);

({String source, String suffix}) textTranslationText(
  String text, {
  bool fileName = false,
}) {
  final suffix = fileName ? _fileSuffix.firstMatch(text)?.group(0) ?? '' : '';
  return (
    source: text.substring(0, text.length - suffix.length),
    suffix: suffix,
  );
}

bool canTranslateText(String text) =>
    text.trim().isNotEmpty &&
    text.length <= textTranslationBatchMaxCharacters &&
    _letters.hasMatch(text) &&
    !_workNumber.hasMatch(text.trim());

List<String> _parseGoogle(String body, int count) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! List || decoded.length != count) {
      throw const FormatException();
    }
    return decoded.map<String>((item) {
      if (item is List) {
        if (item.length != 2 || item[1] is! String) {
          throw const FormatException();
        }
        item = item[0];
      }
      if (item is! String || item.trim().isEmpty) throw const FormatException();
      return item;
    }).toList();
  } on FormatException {
    throw const _TranslationError(TextTranslationFailure.invalidResponse);
  }
}

class _TranslationCancelled implements Exception {
  const _TranslationCancelled();
}

class _TranslationError implements Exception {
  const _TranslationError(this.failure);
  final TextTranslationFailure failure;
}

sqlite.Database _openTranslationCacheDb(String dbPath) {
  final parent = Directory(path.dirname(dbPath));
  if (!parent.existsSync()) parent.createSync(recursive: true);
  final db = sqlite.sqlite3.open(dbPath);
  db.execute('PRAGMA busy_timeout = 5000');
  db.execute('PRAGMA journal_mode = WAL');
  db.execute('PRAGMA synchronous = NORMAL');
  db.execute('PRAGMA temp_store = MEMORY');
  db.execute('''
    CREATE TABLE IF NOT EXISTS translation_cache (
      provider TEXT NOT NULL,
      model TEXT NOT NULL,
      target_lang TEXT NOT NULL,
      source_text TEXT NOT NULL,
      translated_text TEXT NOT NULL,
      updated_at_ms INTEGER NOT NULL,
      PRIMARY KEY (provider, model, target_lang, source_text)
    )
  ''');
  db.execute('''
    CREATE INDEX IF NOT EXISTS idx_translation_cache_updated
      ON translation_cache (updated_at_ms ASC)
  ''');
  return db;
}

void _deleteCorruptTranslationDb(String dbPath) {
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final file = File('$dbPath$suffix');
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } on FileSystemException {
        // Ignore cleanup failure for corrupted cache artifacts.
      }
    }
  }
}

Map<_TranslationKey, String> _loadTranslationCacheSqlite({
  required String dbPath,
  required String legacyJsonPath,
  required int capacity,
  required int nowMs,
}) {
  sqlite.Database db;
  try {
    db = _openTranslationCacheDb(dbPath);
  } on sqlite.SqliteException {
    _deleteCorruptTranslationDb(dbPath);
    db = _openTranslationCacheDb(dbPath);
  }
  try {
    final legacyFile = File(legacyJsonPath);
    if (legacyFile.existsSync()) {
      try {
        final legacyBytes = legacyFile.readAsBytesSync();
        final migrated = _decodeTranslationCache((legacyBytes, capacity));
        if (migrated.isNotEmpty) {
          db.execute('BEGIN IMMEDIATE');
          try {
            final stmt = db.prepare(
              'INSERT OR REPLACE INTO translation_cache '
              '(provider, model, target_lang, source_text, translated_text, updated_at_ms) '
              'VALUES (?, ?, ?, ?, ?, ?)',
            );
            var order = nowMs - migrated.length;
            try {
              for (final entry in migrated.entries) {
                stmt.execute([
                  entry.key.$1,
                  entry.key.$2,
                  entry.key.$3,
                  entry.key.$4,
                  entry.value,
                  order++,
                ]);
              }
            } finally {
              stmt.close();
            }
            db.execute('COMMIT');
          } catch (_) {
            try {
              db.execute('ROLLBACK');
            } catch (_) {
              // SQLite may have already rolled back on certain errors.
            }
            rethrow;
          }
        }
      } catch (_) {
        // Corrupt legacy JSON is discarded safely during migration.
      }
      try {
        legacyFile.deleteSync();
      } on FileSystemException {
        // Ignore cleanup failure for retired legacy JSON cache.
      }
    }

    final rows = db.select(
      'SELECT provider, model, target_lang, source_text, translated_text '
      'FROM translation_cache ORDER BY updated_at_ms DESC LIMIT ?',
      [capacity],
    );
    final entries = <_TranslationKey, String>{};
    // Insert oldest-first so LinkedHashMap LRU order matches `_decodeTranslationCache`.
    for (var i = rows.length - 1; i >= 0; i--) {
      final row = rows[i];
      entries[(
        row['provider'] as String,
        row['model'] as String,
        row['target_lang'] as String,
        row['source_text'] as String,
      )] = row['translated_text'] as String;
    }
    return entries;
  } finally {
    db.close();
  }
}

void _upsertTranslationCacheSqlite({
  required String dbPath,
  required Map<_TranslationKey, String> changes,
  required int capacity,
  required int nowMs,
}) {
  if (changes.isEmpty) return;
  sqlite.Database db;
  try {
    db = _openTranslationCacheDb(dbPath);
  } on sqlite.SqliteException {
    _deleteCorruptTranslationDb(dbPath);
    db = _openTranslationCacheDb(dbPath);
  }
  try {
    db.execute('BEGIN IMMEDIATE');
    try {
      final stmt = db.prepare(
        'INSERT OR REPLACE INTO translation_cache '
        '(provider, model, target_lang, source_text, translated_text, updated_at_ms) '
        'VALUES (?, ?, ?, ?, ?, ?)',
      );
      var seq = nowMs;
      try {
        for (final entry in changes.entries) {
          stmt.execute([
            entry.key.$1,
            entry.key.$2,
            entry.key.$3,
            entry.key.$4,
            entry.value,
            seq++,
          ]);
        }
      } finally {
        stmt.close();
      }
      final count =
          (db.select('SELECT COUNT(*) AS c FROM translation_cache').single['c']
                  as num?)
              ?.toInt() ??
          0;
      if (count > capacity) {
        final overflow = count - capacity;
        db.execute(
          'DELETE FROM translation_cache WHERE rowid IN ('
          '  SELECT rowid FROM translation_cache ORDER BY updated_at_ms ASC LIMIT ?'
          ')',
          [overflow],
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {
        // SQLite may have already rolled back on certain errors.
      }
      rethrow;
    }
  } finally {
    db.close();
  }
}
