import 'package:doujin_audio/app/presentation/work_page_translation_host.dart';
import 'dart:async';

import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/core/translation/text_translation_service.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/core/widgets/page_translation_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _PageTranslator extends TextTranslationService {
  _PageTranslator()
    : super(temporaryDirectory: () async => throw StateError('no disk cache'));

  final requests = <TextTranslationRequest>[];
  final pending = Completer<TextTranslationResult>();

  @override
  Future<TextTranslationResult> translate(
    List<String> texts, {
    required String target,
    required TextTranslationRequest request,
    String source = 'auto',
  }) async {
    requests.add(request);
    if (requests.length == 1) {
      return TextTranslationResult(failure: TextTranslationFailure.unauthorized);
    }
    if (requests.length == 2) return pending.future;
    return TextTranslationResult(
      translations: {for (final text in texts) text: 'translated'},
    );
  }
}

void main() {
  testWidgets('key rotation and cache clear restart active translation', (
    tester,
  ) async {
    final language = AppLanguageProvider();
    final translator = _PageTranslator();
    addTearDown(() {
      translator.dispose();
      language.dispose();
      UiInteractionCoordinator.instance.resetForTest();
    });
    const settings = TranslationServiceSettings(
      provider: TranslationProviderKind.openAiCompatible,
      apiBaseUrl: 'https://example.com/v1',
      model: 'model',
      apiKeyConfigured: true,
    );
    const scene = TextTranslationScene.script;
    translator.configure(settings, 'old-key');
    final signature = translator.backendSignatureFor(scene);
    final text = '${'音' * 1799}😀声';
    await tester.pumpWidget(
      MaterialApp(
        home: PageTranslationScope(
          translator: translator,
          language: language,
          scene: scene,
          child: Scaffold(
            body: Column(
              children: [
                const WorkPageTranslationButton(),
                WorkPageTranslationText(text, maxLines: 1),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.translate_rounded));
    await tester.pump();
    const delay = Duration(milliseconds: 200);
    await tester.pump(delay);
    expect(translator.requests, hasLength(1));
    translator.configure(settings, 'new-key');
    expect(translator.backendSignatureFor(scene), signature);
    await tester.pump(delay);
    expect(translator.requests, hasLength(2));
    await translator.clearCache();
    expect(translator.requests.last.cancelled, isTrue);
    await tester.pump(delay);
    translator.pending.complete(
      TextTranslationResult(translations: {text: 'stale'}),
    );
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(translator.requests, hasLength(3));
    expect(translator.requests.last.cancelled, isFalse);
    expect(find.text('translatedtranslated'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets(
    'WorkPageTranslationHost defers status updates during didChangeDependencies',
    (tester) async {
      final language = AppLanguageProvider();
      final translator = TextTranslationService();
      addTearDown(() {
        language.dispose();
        UiInteractionCoordinator.instance.resetForTest();
      });

      final navigatorKey = GlobalKey<NavigatorState>();
      var tickerEnabled = true;
      late StateSetter updateTicker;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            textTranslationServiceProvider.overrideWithValue(translator),
          ],
          child: StatefulBuilder(
            builder: (context, setState) {
              updateTicker = setState;
              return MaterialApp(
                navigatorKey: navigatorKey,
                home: TickerMode(
                  enabled: tickerEnabled,
                  child: const WorkPageTranslationHost(
                    child: Scaffold(
                      body: Column(
                        children: [
                          WorkPageTranslationButton(),
                          WorkPageTranslationText('音声作品'),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Trigger didChangeDependencies via route push/pop while button is mounted.
      unawaited(
        navigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('next')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Trigger didChangeDependencies via TickerMode toggle.
      updateTicker(() => tickerEnabled = false);
      await tester.pump();
      expect(tester.takeException(), isNull);

      updateTicker(() => tickerEnabled = true);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
