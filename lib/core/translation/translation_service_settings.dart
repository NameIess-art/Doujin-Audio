import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import '../app_language.dart';

enum TranslationProviderKind { google, openAiCompatible }

enum CustomTranslationScope { scriptAndSubtitles, all }

enum TextTranslationScene { browse, script, subtitle }

const kDefaultOllamaApiBaseUrl = 'http://127.0.0.1:11434/v1';

const _defaultAsmrTranslationPrompts = <AppLanguage, String>{
  AppLanguage.zh:
      '你是专业的同人音声（ASMR）与广播剧台本翻译。请将原文自然、地道地翻译为目标语言：'
      '保留角色的口语语气、情绪起伏、亲密称呼及喘息、拟声词（如耳语、亲吻、呼吸等语气词的自然表达），'
      '结合上下文统一人物人称与语境，忠实还原原意，不要添加任何解释、注释或额外说明。',
  AppLanguage.en:
      'You are a professional translator of doujin voice works (ASMR) and '
      'audio drama scripts. Translate the original naturally and idiomatically '
      'into the requested target language. Preserve each character’s speaking '
      'style, emotional shifts, intimate forms of address, breath sounds, and '
      'onomatopoeia, including whispers, kisses, and breathing. Use the context '
      'to keep pronouns, forms of address, and the setting consistent. Stay '
      'faithful to the original and add no explanations, notes, or commentary.',
  AppLanguage.ja:
      'あなたは同人音声（ASMR）やボイスドラマの台本を専門とする翻訳者です。'
      '原文を指定された訳先言語で自然な表現に訳してください。登場人物ごとの話し方や感情の変化、'
      '親しみを込めた呼び方、息遣い、ささやきやキス、呼吸などの擬音を自然に再現してください。'
      '前後の文脈を踏まえ、人称や呼称、場面設定に一貫性を持たせてください。'
      '原意に忠実に訳し、説明や注釈、補足は加えないでください。',
};

String defaultAsmrTranslationPrompt(AppLanguage language) =>
    _defaultAsmrTranslationPrompts[language]!;

String normalizeCustomTranslationPrompt(String prompt) {
  final trimmed = prompt.trim();
  // Older versions saved the unchanged Chinese template as a custom prompt.
  return _defaultAsmrTranslationPrompts.containsValue(trimmed) ? '' : trimmed;
}

@immutable
class TranslationProfilePreset {
  const TranslationProfilePreset({
    required this.id,
    required this.name,
    required this.apiBaseUrl,
    required this.model,
    this.customPrompt = '',
  });

  final String id;
  final String name;
  final String apiBaseUrl;
  final String model;
  final String customPrompt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'apiBaseUrl': apiBaseUrl,
    'model': model,
    'customPrompt': customPrompt,
  };

  factory TranslationProfilePreset.fromJson(Object? raw) {
    if (raw is! Map) {
      return const TranslationProfilePreset(
        id: '',
        name: '',
        apiBaseUrl: '',
        model: '',
      );
    }
    return TranslationProfilePreset(
      id: (raw['id'] as String? ?? '').trim(),
      name: (raw['name'] as String? ?? '').trim(),
      apiBaseUrl: (raw['apiBaseUrl'] as String? ?? '').trim(),
      model: (raw['model'] as String? ?? '').trim(),
      customPrompt: normalizeCustomTranslationPrompt(
        raw['customPrompt'] as String? ?? '',
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TranslationProfilePreset &&
      other.id == id &&
      other.name == name &&
      other.apiBaseUrl == apiBaseUrl &&
      other.model == model &&
      other.customPrompt == customPrompt;

  @override
  int get hashCode => Object.hash(id, name, apiBaseUrl, model, customPrompt);
}

const List<TranslationProfilePreset> kBuiltInTranslationProfileTemplates =
    <TranslationProfilePreset>[
      TranslationProfilePreset(
        id: 'template_ollama',
        name: 'Ollama (Local)',
        apiBaseUrl: kDefaultOllamaApiBaseUrl,
        model: 'qwen2.5:7b',
      ),
      TranslationProfilePreset(
        id: 'template_deepseek',
        name: 'DeepSeek',
        apiBaseUrl: 'https://api.deepseek.com/v1',
        model: 'deepseek-chat',
      ),
      TranslationProfilePreset(
        id: 'template_openai',
        name: 'OpenAI',
        apiBaseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o-mini',
      ),
      TranslationProfilePreset(
        id: 'template_gemini',
        name: 'Gemini (OpenAI)',
        apiBaseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
        model: 'gemini-2.5-flash',
      ),
    ];

@immutable
class TranslationServiceSettings {
  const TranslationServiceSettings({
    this.provider = TranslationProviderKind.google,
    this.scope = CustomTranslationScope.scriptAndSubtitles,
    this.apiBaseUrl = '',
    this.model = '',
    this.apiKeyConfigured = false,
    this.customPrompt = '',
    this.glossary = '',
    this.fallbackToGoogleOnLlmFailure = false,
    this.savedProfiles = const <TranslationProfilePreset>[],
  });

  final TranslationProviderKind provider;
  final CustomTranslationScope scope;
  final String apiBaseUrl;
  final String model;
  final bool apiKeyConfigured;
  final String customPrompt;
  final String glossary;
  final bool fallbackToGoogleOnLlmFailure;
  final List<TranslationProfilePreset> savedProfiles;

  String effectivePrompt(AppLanguage language) {
    final custom = normalizeCustomTranslationPrompt(customPrompt);
    return custom.isEmpty ? defaultAsmrTranslationPrompt(language) : custom;
  }

  String effectivePromptWithGlossary(AppLanguage language) {
    final base = effectivePrompt(language);
    final trimmedGlossary = glossary.trim();
    if (trimmedGlossary.isEmpty) return base;
    return '$base\n\nGlossary (preserve exact translations for matching terms):\n$trimmedGlossary';
  }

  bool get isCustomReady =>
      provider == TranslationProviderKind.openAiCompatible &&
      resolveChatCompletionsUri(apiBaseUrl) != null &&
      model.trim().isNotEmpty;

  bool usesCustomFor(TextTranslationScene scene) =>
      provider == TranslationProviderKind.openAiCompatible &&
      (scope == CustomTranslationScope.all ||
          scene != TextTranslationScene.browse);

  String backendSignatureFor(
    TextTranslationScene scene, {
    required String prompt,
  }) {
    if (!usesCustomFor(scene)) return 'google';
    final endpoint =
        resolveChatCompletionsUri(apiBaseUrl)?.toString() ?? apiBaseUrl.trim();
    final digest = sha256
        .convert(
          utf8.encode(jsonEncode([endpoint, model.trim(), prompt])),
        )
        .toString()
        .substring(0, 16);
    return 'llm:$digest';
  }

  static final RegExp _whitespacePattern = RegExp(r'\s');

  static Uri? _parseValidHttpBase(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || trimmed.contains(_whitespacePattern)) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      return null;
    }
    return uri;
  }

  static String _trimTrailingSlashes(String rawPath) {
    var result = rawPath;
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  static Uri? resolveChatCompletionsUri(String rawUrl) {
    final uri = _parseValidHttpBase(rawUrl);
    if (uri == null) return null;
    final cleanPath = _trimTrailingSlashes(uri.path);
    if (cleanPath.endsWith('/chat/completions')) {
      return uri.replace(path: cleanPath);
    }
    if (cleanPath.isEmpty ||
        cleanPath == '/api/chat' ||
        cleanPath == '/api/generate') {
      return uri.replace(path: '/v1/chat/completions');
    }
    return uri.replace(path: '$cleanPath/chat/completions');
  }

  static Uri? resolveModelsUri(String rawUrl) {
    final uri = _parseValidHttpBase(rawUrl);
    if (uri == null) return null;
    final cleanPath = _trimTrailingSlashes(uri.path);
    if (cleanPath.endsWith('/chat/completions')) {
      final prefix = cleanPath.substring(
        0,
        cleanPath.length - '/chat/completions'.length,
      );
      return uri.replace(path: '${prefix.isEmpty ? '/v1' : prefix}/models');
    }
    if (cleanPath.endsWith('/models')) {
      return uri.replace(path: cleanPath);
    }
    if (cleanPath.isEmpty ||
        cleanPath == '/api/chat' ||
        cleanPath == '/api/generate') {
      return uri.replace(path: '/v1/models');
    }
    return uri.replace(path: '$cleanPath/models');
  }

  static Uri? resolveOllamaTagsUri(String rawUrl) {
    final uri = _parseValidHttpBase(rawUrl);
    if (uri == null) return null;
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '/api/tags',
    );
  }

  void validate() {
    if (provider == TranslationProviderKind.google) return;
    if (resolveChatCompletionsUri(apiBaseUrl) == null) {
      throw const FormatException('Invalid translation API endpoint URL');
    }
    if (model.trim().isEmpty) {
      throw const FormatException('Translation model name is required');
    }
  }

  TranslationServiceSettings copyWith({
    TranslationProviderKind? provider,
    CustomTranslationScope? scope,
    String? apiBaseUrl,
    String? model,
    bool? apiKeyConfigured,
    String? customPrompt,
    String? glossary,
    bool? fallbackToGoogleOnLlmFailure,
    List<TranslationProfilePreset>? savedProfiles,
  }) => TranslationServiceSettings(
    provider: provider ?? this.provider,
    scope: scope ?? this.scope,
    apiBaseUrl: apiBaseUrl ?? this.apiBaseUrl,
    model: model ?? this.model,
    apiKeyConfigured: apiKeyConfigured ?? this.apiKeyConfigured,
    customPrompt: customPrompt ?? this.customPrompt,
    glossary: glossary ?? this.glossary,
    fallbackToGoogleOnLlmFailure:
        fallbackToGoogleOnLlmFailure ?? this.fallbackToGoogleOnLlmFailure,
    savedProfiles: savedProfiles ?? this.savedProfiles,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'provider': provider.name,
    'scope': scope.name,
    'apiBaseUrl': apiBaseUrl,
    'model': model,
    'apiKeyConfigured': apiKeyConfigured,
    'customPrompt': customPrompt,
    if (glossary.trim().isNotEmpty) 'glossary': glossary.trim(),
    if (fallbackToGoogleOnLlmFailure) 'fallbackToGoogleOnLlmFailure': true,
    if (savedProfiles.isNotEmpty)
      'savedProfiles': savedProfiles
          .map((profile) => profile.toJson())
          .toList(growable: false),
  };

  factory TranslationServiceSettings.fromJson(Object? value) {
    if (value is! Map) return const TranslationServiceSettings();
    final rawProfiles = value['savedProfiles'];
    final profiles = rawProfiles is List
        ? rawProfiles
              .map(TranslationProfilePreset.fromJson)
              .where(
                (profile) =>
                    profile.id.isNotEmpty &&
                    profile.name.isNotEmpty &&
                    profile.apiBaseUrl.isNotEmpty,
              )
              .toList(growable: false)
        : const <TranslationProfilePreset>[];
    return TranslationServiceSettings(
      provider:
          TranslationProviderKind.values
              .where((item) => item.name == value['provider'])
              .firstOrNull ??
          TranslationProviderKind.google,
      scope:
          CustomTranslationScope.values
              .where((item) => item.name == value['scope'])
              .firstOrNull ??
          CustomTranslationScope.scriptAndSubtitles,
      apiBaseUrl: (value['apiBaseUrl'] as String? ?? '').trim(),
      model: (value['model'] as String? ?? '').trim(),
      apiKeyConfigured: value['apiKeyConfigured'] as bool? ?? false,
      customPrompt: normalizeCustomTranslationPrompt(
        value['customPrompt'] as String? ?? '',
      ),
      glossary: (value['glossary'] as String? ?? '').trim(),
      fallbackToGoogleOnLlmFailure:
          value['fallbackToGoogleOnLlmFailure'] as bool? ?? false,
      savedProfiles: List<TranslationProfilePreset>.unmodifiable(profiles),
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is! TranslationServiceSettings ||
        other.provider != provider ||
        other.scope != scope ||
        other.apiBaseUrl != apiBaseUrl ||
        other.model != model ||
        other.apiKeyConfigured != apiKeyConfigured ||
        other.customPrompt != customPrompt ||
        other.glossary != glossary ||
        other.fallbackToGoogleOnLlmFailure != fallbackToGoogleOnLlmFailure ||
        other.savedProfiles.length != savedProfiles.length) {
      return false;
    }
    for (var i = 0; i < savedProfiles.length; i++) {
      if (other.savedProfiles[i] != savedProfiles[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    provider,
    scope,
    apiBaseUrl,
    model,
    apiKeyConfigured,
    customPrompt,
    glossary,
    fallbackToGoogleOnLlmFailure,
    Object.hashAll(savedProfiles),
  );
}
