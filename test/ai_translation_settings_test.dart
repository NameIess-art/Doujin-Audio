import 'dart:async';

import 'package:doujin_audio/core/app_language.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:doujin_audio/core/translation/text_translation_service.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/application/subtitle_ai_engine.dart';
import 'package:doujin_audio/features/player/application/subtitle_generation.dart';
import 'package:doujin_audio/features/player/application/subtitle_model_store.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tab.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await AppPreferences.init();
  });

  test(
    'SettingsRepository persists translation settings, secures API key, and clears cleanly',
    () async {
      String? storedSecret;
      TranslationServiceSettings? notifiedSettings;
      String? notifiedSecret;

      final repo = SettingsRepository(
        readTranslationApiKey: () async => storedSecret,
        writeTranslationApiKey: (value) async => storedSecret = value,
        onTranslationSettingsChanged: (settings, secret) {
          notifiedSettings = settings;
          notifiedSecret = secret;
        },
      );
      addTearDown(repo.dispose);

      await repo.setTranslationSettings(
        const TranslationServiceSettings(
          provider: TranslationProviderKind.openAiCompatible,
          scope: CustomTranslationScope.all,
          apiBaseUrl: ' http://127.0.0.1:11434/v1 ',
          model: ' qwen2.5:7b ',
          customPrompt: ' 自定义提示词 ',
        ),
        apiKey: ' sk-secret-123 ',
      );

      expect(storedSecret, 'sk-secret-123');
      expect(repo.translationSettings.apiKeyConfigured, isTrue);
      expect(repo.translationSettings.apiBaseUrl, 'http://127.0.0.1:11434/v1');
      expect(repo.translationSettings.model, 'qwen2.5:7b');
      expect(repo.translationSettings.customPrompt, '自定义提示词');
      expect(notifiedSettings, repo.translationSettings);
      expect(notifiedSecret, 'sk-secret-123');

      await repo.setSelectedAsrModelId(SubtitleModelStore.defaultAsrModelId);
      expect(repo.selectedAsrModelId, SubtitleModelStore.defaultAsrModelId);

      // Reload into a fresh repository and verify key resolution.
      final reloaded = SettingsRepository(
        readTranslationApiKey: () async => storedSecret,
        writeTranslationApiKey: (value) async => storedSecret = value,
        onTranslationSettingsChanged: (settings, secret) {
          notifiedSettings = settings;
          notifiedSecret = secret;
        },
      );
      addTearDown(reloaded.dispose);
      await reloaded.loadPersistedState(enforceCacheLimit: false);
      expect(
        reloaded.translationSettings.provider,
        TranslationProviderKind.openAiCompatible,
      );
      expect(reloaded.translationSettings.scope, CustomTranslationScope.all);
      expect(reloaded.translationSettings.apiKeyConfigured, isTrue);
      expect(notifiedSecret, 'sk-secret-123');

      // Clearing key while keeping local Ollama configuration succeeds.
      await reloaded.setTranslationSettings(
        reloaded.translationSettings,
        clearApiKey: true,
      );
      expect(storedSecret, isNull);
      expect(reloaded.translationSettings.apiKeyConfigured, isFalse);
    },
  );

  test('legacy built-in prompts use the current runtime language', () async {
    final fixture = AppRuntimeWidgetTestFixture();
    addTearDown(fixture.dispose);
    final language = fixture.languageProvider;
    final service = fixture.runtimeGraph.subtitles.translationService;
    const scene = TextTranslationScene.subtitle;
    final settings = TranslationServiceSettings.fromJson({
      'provider': TranslationProviderKind.openAiCompatible.name,
      'apiBaseUrl': kDefaultOllamaApiBaseUrl,
      'model': 'model',
      'customPrompt': defaultAsmrTranslationPrompt(AppLanguage.zh),
    });
    expect(settings.customPrompt, isEmpty);
    await fixture.settings.setTranslationSettings(settings);
    await language.setLanguage(AppLanguage.zh);
    final chinese = service.backendSignatureFor(scene);
    await language.setLanguage(AppLanguage.ja);
    expect(service.backendSignatureFor(scene), isNot(chinese));
    expect(fixture.settings.translationSettings.customPrompt, isEmpty);
  });

  testWidgets(
    'AI & Translation settings subpage configures LLM API and speech models',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.windows
          ? const Size(1024, 760)
          : const Size(412, 915);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

        final fakeTranslations = _StubCustomTranslationService();
        final initialAsrCheck = Completer<void>();
        final subtitles = PlaybackSubtitleService(
          trackResolver: (_) => null,
          aiEngine: SubtitleAiEngine(
            models: _TestModelStore(initialAsrCheck.future),
            translations: fakeTranslations,
          ),
        );
        addTearDown(subtitles.dispose);

        final fixture = AppRuntimeWidgetTestFixture(
          configureSettingsRepository: (repo) {
            repo.onTranslationSettingsChanged = fakeTranslations.configure;
          },
        );
        addTearDown(fixture.dispose);
        await tester.pumpWidget(
          fixture.build(const SettingsTab(), subtitleService: subtitles),
        );
        await pumpAndSettleWithAsync(tester);

        final i18n = fixture.languageProvider;
        Future<void> openTranslationSettings() async {
          final entry = find.text(i18n.tr('section_ai_models'));
          await tester.ensureVisible(entry);
          await tester.tap(entry);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
        }

        await openTranslationSettings();

        final asrTile = find.byKey(const ValueKey('manage_asr_model_tile'));
        final asrDownload = find.descendant(
          of: asrTile,
          matching: find.widgetWithText(
            FilledButton,
            i18n.tr('asmr_download_action'),
          ),
        );
        final asrChecking = find.descendant(
          of: asrTile,
          matching: find.byType(CircularProgressIndicator),
        );
        final asrDelete = find.descendant(
          of: asrTile,
          matching: find.byTooltip(i18n.tr('ai_model_delete_action')),
        );
        expect(asrChecking, findsOneWidget);
        expect(asrDownload, findsNothing);
        expect(asrDelete, findsNothing);

        initialAsrCheck.complete();
        await pumpAndSettleWithAsync(tester);
        expect(asrChecking, findsNothing);
        expect(asrDownload, findsNothing);
        expect(asrDelete, findsOneWidget);
        expect(
          find.descendant(of: asrTile, matching: find.textContaining('MiB')),
          findsOneWidget,
        );
        expect(find.text(i18n.tr('translation_provider')), findsOneWidget);

        expect(
          find.text(i18n.tr('settings_group_translation_service')),
          findsWidgets,
        );
        expect(
          find.text(i18n.tr('settings_group_speech_models')),
          findsWidgets,
        );

        expect(
          find.byKey(const ValueKey('translation_provider_tile')),
          findsOneWidget,
        );
        await tester.tap(find.text(i18n.tr('translation_provider_google')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(i18n.tr('translation_provider_custom')).last,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('translation_scope_tile')),
          findsOneWidget,
        );

        expect(
          find.byKey(const ValueKey('translation_fill_ollama_chip')),
          findsNothing,
        );
        final endpoint = find.byKey(
          const ValueKey('translation_endpoint_field'),
        );
        await tester.ensureVisible(endpoint);
        await tester.enterText(endpoint, kDefaultOllamaApiBaseUrl);
        await tester.pump();

        final fetchModels = find.byKey(
          const ValueKey('translation_fetch_models_button'),
        );
        final model = find.byKey(const ValueKey('translation_model_field'));
        void expectInlineFetch() {
          final field = tester.getRect(model);
          final button = tester.getRect(fetchModels);
          expect(button.left, greaterThan(field.right));
          expect(button.center.dy, closeTo(field.center.dy, 1));
          expect(field.width, greaterThan(button.width));
        }

        if (defaultTargetPlatform == TargetPlatform.android) {
          tester.view.physicalSize = const Size(320, 720);
          tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpAndSettle();
          expectInlineFetch();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.view.physicalSize = const Size(412, 915);
        }
        await Scrollable.ensureVisible(
          tester.element(fetchModels),
          alignment: 0.5,
        );
        await tester.pumpAndSettle();
        expectInlineFetch();
        final pendingModels = Completer<List<String>>();
        fakeTranslations.pendingModels = pendingModels.future;
        await tester.tap(fetchModels);
        await tester.pump();
        expectInlineFetch();
        await tester.ensureVisible(endpoint);
        await tester.enterText(endpoint, 'http://127.0.0.1:8080/v1');
        pendingModels.complete(const ['old-server-model']);
        await pumpAndSettleWithAsync(tester);
        expect(find.text('old-server-model'), findsNothing);

        await tester.enterText(endpoint, kDefaultOllamaApiBaseUrl);
        await tester.ensureVisible(fetchModels);
        await tester.tap(fetchModels);
        await pumpAndSettleWithAsync(tester);
        expect(find.text('qwen2.5:7b'), findsOneWidget);
        await tester.tap(find.text('qwen2.5:7b'));
        await tester.pumpAndSettle();

        final promptField = find.byKey(
          const ValueKey('translation_prompt_field'),
        );
        final defaultTemplate = find.byKey(
          const ValueKey('translation_prompt_fill_default'),
        );
        String promptText() =>
            tester.widget<TextField>(promptField).controller!.text;
        Future<void> setInterfaceLanguage(AppLanguage language) async {
          await tester.runAsync(() => i18n.setLanguage(language));
          await pumpAndSettleWithAsync(tester);
        }

        final originalLanguage = i18n.language;
        await tester.ensureVisible(defaultTemplate);
        await tester.pumpAndSettle();
        await tester.tap(defaultTemplate);
        await tester.pumpAndSettle();
        for (final language in AppLanguage.values) {
          await setInterfaceLanguage(language);
          expect(promptText(), defaultAsmrTranslationPrompt(language));
        }
        await tester.ensureVisible(promptField);
        await tester.enterText(promptField, 'My custom prompt');
        await setInterfaceLanguage(AppLanguage.ja);
        expect(promptText(), 'My custom prompt');
        await setInterfaceLanguage(originalLanguage);
        await tester.ensureVisible(defaultTemplate);
        await tester.pumpAndSettle();
        await tester.tap(defaultTemplate);
        await tester.pumpAndSettle();
        expect(promptText(), defaultAsmrTranslationPrompt(originalLanguage));

        final testButton = find.byKey(
          const ValueKey('translation_test_button'),
        );
        await tester.ensureVisible(testButton);
        expect(find.text(i18n.tr('translation_test_connection')), findsNothing);
        expect(find.byIcon(Icons.network_check_rounded), findsOneWidget);
        expect(
          tester.getTopLeft(testButton).dx,
          tester
              .getTopLeft(find.byKey(const ValueKey('translation_prompt_field')))
              .dx,
        );
        await tester.tap(testButton);
        await pumpAndSettleWithAsync(tester);
        expect(
          find.byKey(const ValueKey('translation_test_result')),
          findsOneWidget,
        );
        expect(find.textContaining('辛苦了，今天也好好休息吧。'), findsOneWidget);

        await tester.ensureVisible(model);
        await tester.enterText(model, 'another-model');
        await tester.pump();
        expect(find.byKey(const ValueKey('translation_test_result')), findsNothing);
        await tester.enterText(model, 'qwen2.5:7b');
        await tester.ensureVisible(testButton);
        final pendingTest = Completer<CustomTranslationTestOutcome>();
        fakeTranslations.pendingTest = pendingTest.future;
        await tester.tap(testButton);
        await tester.pump();
        await tester.ensureVisible(model);
        await tester.enterText(model, 'new-model');
        pendingTest.complete(
          const CustomTranslationTestOutcome(sampleTranslation: 'stale test'),
        );
        await pumpAndSettleWithAsync(tester);
        expect(find.byKey(const ValueKey('translation_test_result')), findsNothing);
        await tester.enterText(model, 'qwen2.5:7b');

        final saveButton = find.byKey(
          const ValueKey('translation_save_button'),
        );
        await tester.ensureVisible(saveButton);
        expect(
          tester.getSize(testButton).height,
          tester.getSize(saveButton).height,
        );
        await tester.tap(saveButton);
        await pumpAndSettleWithAsync(tester);

        expect(
          fixture.settings.translationSettings.provider,
          TranslationProviderKind.openAiCompatible,
        );
        expect(
          fixture.settings.translationSettings.apiBaseUrl,
          kDefaultOllamaApiBaseUrl,
        );
        expect(fixture.settings.translationSettings.model, 'qwen2.5:7b');
        expect(fixture.settings.translationSettings.customPrompt, isEmpty);
        expect(
          fakeTranslations.usesCustomBackendFor(TextTranslationScene.subtitle),
          isTrue,
        );
        expect(
          fakeTranslations.usesCustomBackendFor(TextTranslationScene.browse),
          isFalse,
        );

        await tester.ensureVisible(asrTile);
        expect(asrTile, findsOneWidget);
        expect(
          find.descendant(
            of: asrTile,
            matching: find.text(i18n.tr('asr_model_kotoba_whisper_v2_desc')),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('Kotoba-Whisper v2.0 (Q5_0)'),
          findsWidgets,
        );
        final asrSelector = find.byWidgetPredicate(
          (widget) =>
              widget is DropdownButton<String> &&
              widget.value == SubtitleModelStore.defaultAsrModelId,
        );
        final unavailableReason = subtitleGenerationUnavailableReason;
        if (unavailableReason != null) {
          // Theme platform variants do not change the native ASR host platform.
          expect(
            tester.widget<DropdownButton<String>>(asrSelector).onChanged,
            isNull,
          );
          expect(find.text(i18n.tr(unavailableReason)), findsOneWidget);
        } else {
          await Scrollable.ensureVisible(
            tester.element(asrSelector),
            alignment: 0.5,
          );
          await tester.pumpAndSettle();
          await tester.tap(asrSelector);
          await pumpAndSettleWithAsync(tester);
          const turbo = SubtitleModelStore.whisperLargeV3TurboJa;
          for (final model in const [
            turbo,
            SubtitleModelStore.whisperLargeV3Ja,
            SubtitleModelStore.kotobaWhisperFp16Ja,
            SubtitleModelStore.qwen3JaAnime,
          ]) {
            expect(find.text(i18n.tr(model.titleKey)), findsOneWidget);
          }
          await tester.tap(find.text(i18n.tr(turbo.titleKey)));
          await pumpAndSettleWithAsync(tester);
          expect(fixture.settings.selectedAsrModelId, turbo.id);
        }
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('manage_ctc_model_tile')),
            matching: find.text(
              i18n.tr('ai_model_status_not_downloaded', {'size': '366 MiB'}),
            ),
          ),
          findsOneWidget,
        );
        Future<void> closeTranslationSettings() async {
          final navigator = Navigator.of(tester.element(promptField));
          if (navigator.canPop()) {
            navigator.pop();
          } else {
            await tester.tap(find.text(i18n.tr('section_common')));
          }
          await pumpAndSettleWithAsync(tester);
          expect(promptField, findsNothing);
        }

        await closeTranslationSettings();
        final nextLanguage = originalLanguage == AppLanguage.ja
            ? AppLanguage.en
            : AppLanguage.ja;
        await setInterfaceLanguage(nextLanguage);
        await openTranslationSettings();
        await pumpAndSettleWithAsync(tester);
        expect(promptText(), defaultAsmrTranslationPrompt(nextLanguage));
        await tester.ensureVisible(promptField);
        await tester.enterText(promptField, 'Saved custom prompt');
        await tester.ensureVisible(saveButton);
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await pumpAndSettleWithAsync(tester);
        expect(
          fixture.settings.translationSettings.customPrompt,
          'Saved custom prompt',
        );
        await closeTranslationSettings();
        await openTranslationSettings();
        await pumpAndSettleWithAsync(tester);
        expect(promptText(), 'Saved custom prompt');
        expect(tester.takeException(), isNull);
      },
      variant: kBothPlatforms,
    );
}

class _StubCustomTranslationService extends TextTranslationService {
  Future<List<String>>? pendingModels;
  Future<CustomTranslationTestOutcome>? pendingTest;

  @override
  Future<List<String>> fetchAvailableModels({
    required String apiBaseUrl,
    String? apiKey,
    bool useSavedApiKeyIfEmpty = false,
  }) async {
    final pending = pendingModels;
    pendingModels = null;
    return pending ?? const <String>['qwen2.5:7b', 'deepseek-chat'];
  }

  @override
  Future<CustomTranslationTestOutcome> testCustomConfiguration({
    required TranslationServiceSettings settings,
    String? apiKey,
    bool useSavedApiKeyIfEmpty = false,
    String target = 'zh-CN',
  }) async {
    final pending = pendingTest;
    pendingTest = null;
    return pending ??
        const CustomTranslationTestOutcome(
          sampleTranslation: '辛苦了，今天也好好休息吧。',
          elapsedMilliseconds: 42,
        );
  }
}

class _TestModelStore extends SubtitleModelStore {
  _TestModelStore(this.initialAsrCheck);

  final Future<void> initialAsrCheck;

  @override
  Future<SubtitleModelStatus> status(SubtitleModelSpec spec) async {
    if (spec == SubtitleModelStore.japaneseAsr) await initialAsrCheck;
    return SubtitleModelStatus(
      ready: SubtitleModelStore.kotobaWhisperJa.bundleSpecs.contains(spec),
      bytes: spec.bytes,
      availableBytes: 4 * 1024 * 1024 * 1024,
    );
  }
}
