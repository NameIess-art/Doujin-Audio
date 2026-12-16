import '../../core/ui/page_translation_language.dart';
import 'package:flutter/material.dart';

import '../../core/persistence/persisted_state_reloader.dart';
import '../../core/app_language.dart';
import '../../core/persistence/app_preferences.dart';

import 'app_language_en.dart';
import 'app_language_ja.dart';
import 'app_language_zh.dart';

export '../../core/app_language.dart';

enum AppLanguagePreference {
  system,
  zh,
  ja,
  en;

  AppLanguage? get explicitLanguage => switch (this) {
    AppLanguagePreference.system => null,
    AppLanguagePreference.zh => AppLanguage.zh,
    AppLanguagePreference.ja => AppLanguage.ja,
    AppLanguagePreference.en => AppLanguage.en,
  };

  static AppLanguagePreference fromLanguage(AppLanguage language) =>
      switch (language) {
        AppLanguage.zh => AppLanguagePreference.zh,
        AppLanguage.ja => AppLanguagePreference.ja,
        AppLanguage.en => AppLanguagePreference.en,
      };
}

@immutable
class AppLanguageState {
  const AppLanguageState({required this.preference, required this.language});

  factory AppLanguageState.from(AppLanguageProvider provider) {
    return AppLanguageState(
      preference: provider.preference,
      language: provider.language,
    );
  }

  final AppLanguagePreference preference;
  final AppLanguage language;

  Locale get locale => switch (language) {
    AppLanguage.zh => AppLanguageProvider.zhLocale,
    AppLanguage.ja => const Locale('ja'),
    AppLanguage.en => const Locale('en'),
  };

  @override
  bool operator ==(Object other) =>
      other is AppLanguageState &&
      other.preference == preference &&
      other.language == language;

  @override
  int get hashCode => Object.hash(preference, language);
}

class AppLanguageProvider
    with ChangeNotifier, WidgetsBindingObserver
    implements PersistedStateReloader, PageTranslationLanguage {
  static const _prefsKey = 'app_language';

  static const zhLocale = Locale.fromSubtags(
    languageCode: 'zh',
    scriptCode: 'Hans',
    countryCode: 'CN',
  );

  static const supportedLocales = [zhLocale, Locale('ja'), Locale('en')];

  AppLanguagePreference _preference = AppLanguagePreference.system;
  late AppLanguage _language;
  int _preferenceRevision = 0;
  bool _disposed = false;
  bool _synchronouslyInitialized = false;
  Future<void>? _preferenceWrites;
  late Future<void> _loadFuture;

  AppLanguageProvider() {
    WidgetsBinding.instance.addObserver(this);
    if (AppPreferences.isInitialized) {
      final raw = AppPreferences.getStringSync(_prefsKey);
      _preference = _parsePreference(raw);
      _language = _preference.explicitLanguage ?? _resolveSystemLanguage();
      _synchronouslyInitialized = true;
      _loadFuture = Future<void>.value();
    } else {
      _language = _resolveSystemLanguage();
      _loadFuture = _loadLanguage();
    }
  }

  AppLanguagePreference get preference => _preference;

  @override
  AppLanguage get language => _language;

  bool get isSynchronouslyInitialized => _synchronouslyInitialized;

  Future<void> get initialized => _loadFuture;

  Locale get locale {
    switch (_language) {
      case AppLanguage.zh:
        return zhLocale;
      case AppLanguage.ja:
        return const Locale('ja');
      case AppLanguage.en:
        return const Locale('en');
    }
  }

  String languageName(AppLanguage language) {
    switch (language) {
      case AppLanguage.zh:
        return '中文';
      case AppLanguage.ja:
        return '日本語';
      case AppLanguage.en:
        return 'English';
    }
  }

  Future<void> setLanguage(AppLanguage language) async {
    await setLanguagePreference(AppLanguagePreference.fromLanguage(language));
  }

  Future<void> setLanguagePreference(AppLanguagePreference preference) {
    final revision = ++_preferenceRevision;
    final previousWrite = _preferenceWrites;
    Future<void> persist() async {
      if (previousWrite != null) await previousWrite;
      if (_disposed || revision != _preferenceRevision) return;
      final previousValue = await AppPreferences.getString(
        _prefsKey,
        throwOnError: true,
      );
      if (_disposed || revision != _preferenceRevision) return;
      if (!await AppPreferences.setString(_prefsKey, preference.name)) {
        // SharedPreferences updates its memory cache even when disk rejects a write.
        if (previousValue == null) {
          await AppPreferences.remove(_prefsKey);
        } else {
          await AppPreferences.setString(_prefsKey, previousValue);
        }
        throw StateError('Failed to save interface language');
      }
      if (_disposed || revision != _preferenceRevision) return;
      final language = preference.explicitLanguage ?? _resolveSystemLanguage();
      if (_preference != preference || _language != language) {
        _preference = preference;
        _language = language;
        notifyListeners();
      }
    }

    final saved = persist();
    late final Future<void> tracked;
    tracked = saved
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_preferenceWrites, tracked)) {
            _preferenceWrites = null;
          }
        });
    _preferenceWrites = tracked;
    return saved;
  }

  @override
  Future<void> reloadPersistedState() async {
    final revision = ++_preferenceRevision;
    final pendingWrite = _preferenceWrites;
    final future = pendingWrite == null
        ? _loadLanguage(revision: revision)
        : () async {
            await pendingWrite;
            if (_disposed || revision != _preferenceRevision) return;
            await _loadLanguage(revision: revision);
          }();
    _loadFuture = future;
    await future;
  }

  static AppLanguagePreference _parsePreference(String? raw) =>
      AppLanguagePreference.values.firstWhere(
        (value) => value.name == raw,
        orElse: () => AppLanguagePreference.system,
      );

  Future<void> _loadLanguage({int? revision}) async {
    final targetRevision = revision ?? _preferenceRevision;
    final raw = await AppPreferences.getString(_prefsKey);
    if (_disposed || targetRevision != _preferenceRevision) return;
    final preference = _parsePreference(raw);
    final language = preference.explicitLanguage ?? _resolveSystemLanguage();
    if (_preference == preference && _language == language) return;
    _preference = preference;
    _language = language;
    notifyListeners();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (_disposed || _preference != AppLanguagePreference.system) return;
    final language = _resolveSystemLanguage(locales);
    if (_language == language) return;
    _language = language;
    notifyListeners();
  }

  AppLanguage _resolveSystemLanguage([List<Locale>? locales]) {
    final systemLocales =
        locales ?? WidgetsBinding.instance.platformDispatcher.locales;
    for (final locale in systemLocales) {
      switch (locale.languageCode.toLowerCase()) {
        case 'zh':
          return AppLanguage.zh;
        case 'ja':
          return AppLanguage.ja;
        case 'en':
          return AppLanguage.en;
      }
    }
    return AppLanguage.zh;
  }

  @override
  void dispose() {
    _disposed = true;
    _preferenceRevision++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  String tr(String key, [Map<String, Object?> params = const {}]) {
    final table =
        _localizedValues[_language] ?? _localizedValues[AppLanguage.zh]!;
    var value = table[key] ?? _localizedValues[AppLanguage.zh]![key] ?? key;
    params.forEach((k, v) {
      value = value.replaceAll('{$k}', '${v ?? ''}');
    });
    return value;
  }
}

const Map<AppLanguage, Map<String, String>> _localizedValues = {
  AppLanguage.zh: appLanguageZh,
  AppLanguage.ja: appLanguageJa,
  AppLanguage.en: appLanguageEn,
};
