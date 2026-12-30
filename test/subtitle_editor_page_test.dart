import 'support/app_runtime_test_fixture.dart' show pumpAndSettleWithAsync;
import 'support/test_helpers.dart';
import 'dart:async';
import 'dart:io';

import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/core/widgets/app_edit_panel.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/features/player/application/playback_subtitle_service.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:doujin_audio/features/player/presentation/playlist/subtitle_editor_page.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/core/widgets/swipe_reveal_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

Finder get _saveButton => find.byKey(const ValueKey('subtitle_save_button'));

class _RecordingSubtitleService extends PlaybackSubtitleService {
  _RecordingSubtitleService(List<SubtitleCue> initial, {Duration? offset})
    : super(
        initialOffsets: offset == null ? null : {'/music/test.mp3': offset},
        trackResolver: (_) => null,
        subtitleLoader: (_, _) async =>
            SubtitleTrack(sourcePath: 'original.srt', cues: initial),
      );

  List<SubtitleCue>? saved;
  bool failSave = false;
  Completer<void>? saveGate;

  @override
  Future<SubtitleTrack> saveEditedSubtitle(
    String trackPath,
    List<SubtitleCue> cues, {
    SubtitleTrack? source,
  }) async {
    await saveGate?.future;
    if (failSave) throw StateError('Save failed');
    saved = List.of(cues);
    return SubtitleTrack(sourcePath: 'edited.srt', cues: cues);
  }
}

Future<void> _showEditor(
  WidgetTester tester,
  PlaybackSubtitleService service, {
  bool normalPageTextScale = false,
  bool pushedRoute = false,
}) async {
  const trackPath = '/music/test.mp3';
  final language = AppLanguageProvider();
  await tester.runAsync(() => language.setLanguage(AppLanguage.zh));
  await tester.runAsync(() => service.load(trackPath));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appLanguageProviderInstanceProvider.overrideWithValue(language),
        playbackSubtitleServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => pushedRoute
              ? Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const SubtitleEditorPage(trackPath: trackPath),
                      ),
                    ),
                    child: const Text('Open editor'),
                  ),
                )
              : normalPageTextScale
              ? MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.noScaling),
                  child: const SubtitleEditorPage(trackPath: trackPath),
                )
              : const SubtitleEditorPage(trackPath: trackPath),
        ),
      ),
    ),
  );
  if (pushedRoute) {
    await tester.tap(find.text('Open editor'));
  }
  await tester.pumpAndSettle();
}

Future<void> _editFirstText(WidgetTester tester, String text) async {
  await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), text);
  await tester.pumpAndSettle();
}

Future<void> _tapInputSave(WidgetTester tester) async {
  final editor = tester.element(find.byType(SubtitleEditorPage));
  final language = ProviderScope.containerOf(
    editor,
  ).read(appLanguageProviderInstanceProvider);
  final save = find.descendant(
    of: find.byType(AppEditPanelForm),
    matching: find.widgetWithText(FilledButton, language.tr('save')),
  );
  await tester.pumpAndSettle();
  await tester.ensureVisible(save);
  await tester.pump();
  expect(save.hitTestable(), findsOneWidget);
  await tester.tap(save);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('narrow editor keeps the title and offset action accessible', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _RecordingSubtitleService(
      const [
        SubtitleCue(start: Duration.zero, end: Duration(seconds: 2), text: 'A'),
      ],
      offset: const Duration(milliseconds: 500),
    );
    await _showEditor(tester, service);
    final title = tester.renderObject<RenderParagraph>(find.text('编辑字幕'));
    expect(title.didExceedMaxLines, isFalse);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('将当前偏移永久写入时间轴'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion jumps to appended and invalid cues', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final service = _RecordingSubtitleService(
      List.generate(
        30,
        (i) => SubtitleCue(
          start: Duration(seconds: i),
          end: Duration(seconds: i + 1),
          text: 'Line $i',
        ),
      ),
    );
    await _showEditor(tester, service);
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    await tester.tap(find.byKey(const ValueKey('subtitle_add_button')));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    controller.jumpTo(0);
    await tester.pump();
    await tester.tap(_saveButton);
    expect(controller.offset, greaterThan(0));
    await tester.pumpAndSettle();
  });

  testWidgets('text-only subtitle edits can save an overlapping timeline', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final service = _RecordingSubtitleService(const [
      SubtitleCue(
        start: Duration(seconds: 1),
        end: Duration(seconds: 4),
        text: 'First row',
      ),
      SubtitleCue(
        start: Duration(seconds: 3),
        end: Duration(seconds: 6),
        text: 'Second row',
      ),
    ]);
    await _showEditor(tester, service);
    await _editFirstText(tester, 'Edited first row');

    await tester.tap(_saveButton);
    await tester.pumpAndSettle();

    expect(service.saved!.first.text, 'Edited first row');
    expect(service.saved!.first.end, const Duration(seconds: 4));
    expect(service.saved!.last.start, const Duration(seconds: 3));
  });

  const initialCue = SubtitleCue(
    start: Duration(seconds: 1),
    end: Duration(seconds: 3),
    text: 'Original',
  );

  testWidgets(
    'slow save freezes edits and blocks system back until persisted',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [initialCue]);
      await _showEditor(tester, service, pushedRoute: true);
      await _editFirstText(tester, 'Saved');
      final card = tester.widget<SwipeRevealCard>(find.byType(SwipeRevealCard));
      service.saveGate = Completer<void>();
      await tester.tap(_saveButton);
      await tester.pump();
      expect(
        tester.widget<SwipeRevealCard>(find.byType(SwipeRevealCard)).enabled,
        isFalse,
      );
      expect(
        tester
            .widget<InkWell>(find.byKey(const ValueKey('subtitle_text_0')))
            .onTap,
        isNull,
      );
      expect(
        tester
            .widget<InkWell>(find.byKey(const ValueKey('subtitle_time_0')))
            .onTap,
        isNull,
      );
      card.onRemove();
      card.onLeadingAction!();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(SubtitleEditorPage), findsOneWidget);
      expect(find.byType(SwipeRevealCard), findsOneWidget);
      service.saveGate!.complete();
      await tester.pumpAndSettle();
      expect(service.saved!.single.text, 'Saved');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleEditorPage), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets('one tap focuses the inline field and reverting clears dirty state', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final service = _RecordingSubtitleService(const [initialCue]);
    await _showEditor(tester, service);
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('Updated');
    await tester.pump();
    expect(tester.widget<HeaderFloatingActionPill>(_saveButton).onTap, isNotNull);
    tester.testTextInput.enterText('Original');
    await tester.pump();
    expect(tester.widget<HeaderFloatingActionPill>(_saveButton).onTap, isNull);
    expect(find.byType(AppEditPanelForm), findsNothing);
  });

  testWidgets(
    'inline edits switch highlight and undo one typing session at a time',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        initialCue,
        SubtitleCue(start: Duration(seconds: 4), end: Duration(seconds: 5), text: 'Second'),
      ]);
      await _showEditor(tester, service);
      Color? color(int index) => tester.widget<Material>(
        find.byKey(ValueKey('subtitle_card_$index')),
      ).color;
      final idle = color(0);
      await _editFirstText(tester, 'Typing');
      expect(find.byType(AppEditPanelForm), findsNothing);
      expect(color(0), isNot(idle));
      final active = color(0);
      await tester.enterText(find.byType(TextField), 'First edited');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('subtitle_text_1')));
      await tester.pumpAndSettle();
      expect(color(0), idle);
      expect(color(1), active);
      await tester.enterText(find.byType(TextField), 'Second edited');
      await tester.pump();
      final undo = find.byKey(const ValueKey('subtitle_undo_button'));
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(find.text('Second'), findsOneWidget);
      expect(find.text('First edited'), findsOneWidget);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(find.text('Original'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subtitle_redo_button')));
      await tester.pumpAndSettle();
      expect(find.text('First edited'), findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'dirty back supports cancel, failed save and successful save before exit',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [initialCue]);
      await _showEditor(tester, service, pushedRoute: true);
      await _editFirstText(tester, 'Draft');
      final language = ProviderScope.containerOf(
        tester.element(find.byType(SubtitleEditorPage)),
      ).read(appLanguageProviderInstanceProvider);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(language.tr('subtitle_unsaved_title')), findsOneWidget);
      await tester.tap(find.text(language.tr('cancel')));
      await tester.pumpAndSettle();
      expect(find.text('Draft'), findsOneWidget);
      service.failSave = true;
      await tester.tap(find.byType(AppHeaderBackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleEditorPage), findsOneWidget);
      expect(find.text('Draft'), findsOneWidget);
      service.failSave = false;
      await tester.tap(find.byType(AppHeaderBackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleEditorPage), findsNothing);
      expect(service.saved!.single.text, 'Draft');
    },
    variant: kBothPlatforms,
  );

  testWidgets('incomplete draft disables exit save and can be discarded', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final service = _RecordingSubtitleService(const [initialCue]);
    await _showEditor(tester, service, pushedRoute: true);
    tester
        .widget<SwipeRevealCard>(find.byType(SwipeRevealCard))
        .onLeadingAction!();
    await tester.pumpAndSettle();
    final language = ProviderScope.containerOf(
      tester.element(find.byType(SubtitleEditorPage)),
    ).read(appLanguageProviderInstanceProvider);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text(language.tr('discard_changes')));
    await tester.pumpAndSettle();
    expect(find.byType(SubtitleEditorPage), findsNothing);
    expect(service.saved, isNull);
  });

  Finder bilingualField(String key) => find.descendant(
    of: find.byKey(ValueKey(key)),
    matching: find.byType(TextField),
  );

  testWidgets(
    'subtitle editor updates language without resetting cues',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text: 'Keep this subtitle',
        ),
      ]);
      await _showEditor(tester, service);
      final editor = find.byType(SubtitleEditorPage);
      final state = tester.state(editor);
      final pageBounds = tester.getRect(find.byType(Scaffold));
      final saveBounds = tester.getRect(_saveButton);
      expect(saveBounds.right, pageBounds.right - 16);
      expect(saveBounds.bottom, pageBounds.bottom - 16);
      expect(saveBounds.height, 46);
      expect(
        find.descendant(of: find.byType(TopPageHeader), matching: _saveButton),
        findsNothing,
      );
      final language = ProviderScope.containerOf(
        tester.element(editor),
      ).read(appLanguageProviderInstanceProvider);
      addTearDown(language.dispose);
      for (final value in [AppLanguage.en, AppLanguage.ja]) {
        await tester.runAsync(() => language.setLanguage(value));
        await tester.pumpAndSettle();
        expect(find.text(language.tr('subtitle_edit')), findsOneWidget);
        expect(
          find.descendant(
            of: _saveButton,
            matching: find.text(language.tr('save')),
          ),
          findsOneWidget,
        );
        expect(find.text('Keep this subtitle'), findsOneWidget);
        expect(tester.state(editor), same(state));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  for (final original in ['Changed original', 'Changed\noriginal\nlines']) {
    testWidgets('bilingual text edits preserve updated source $original', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text:
              'Source\nsecond source line\nTranslation\nsecond translated line',
          originalText: 'Source\nsecond source line',
        ),
      ]);
      await _showEditor(tester, service);
      expect(find.text('Translation\nsecond translated line'), findsOneWidget);
      expect(find.text('Source\nsecond source line'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('原文'), findsOneWidget);
      expect(find.text('译文'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(bilingualField('subtitle_original_text'))
            .controller
            ?.text,
        'Source\nsecond source line',
      );
      expect(
        tester
            .widget<TextField>(bilingualField('subtitle_translated_text'))
            .controller
            ?.text,
        'Translation\nsecond translated line',
      );
      await tester.enterText(
        bilingualField('subtitle_original_text'),
        original,
      );
      await tester.enterText(
        bilingualField('subtitle_translated_text'),
        'New translation\nmore translation',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subtitle_time_0')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '00:00:02.000');
      await tester.enterText(find.byType(TextField).last, '00:00:04.000');
      await _tapInputSave(tester);
      await tester.pumpAndSettle();
      await tester.tap(_saveButton);
      await tester.pump();
      final saved = service.saved!.single;
      expect(saved.text, '$original\nNew translation\nmore translation');
      expect(saved.originalText, original);
      expect(saved.start, const Duration(seconds: 2));
      expect(saved.end, const Duration(seconds: 4));
    });
  }

  testWidgets(
    'cleared translation retains source boundary and can be restored',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text: 'Source\nTranslation',
          originalText: 'Source',
        ),
      ]);
      await _showEditor(tester, service);
      await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
      await tester.pumpAndSettle();
      await tester.enterText(bilingualField('subtitle_original_text'), ' \n ');
      await tester.pumpAndSettle();
      expect(find.byType(AppEditPanelForm), findsNothing);
      expect(tester.widget<HeaderFloatingActionPill>(_saveButton).icon, Icons.error_outline_rounded);
      expect(service.saved, isNull);
      await tester.tapAt(const Offset(20, 400));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(bilingualField('subtitle_translated_text')).controller?.text,
          'Translation');
      await tester.enterText(
        bilingualField('subtitle_original_text'),
        'New source\nline',
      );
      await tester.enterText(bilingualField('subtitle_translated_text'), '');
      await tester.pumpAndSettle();
      await tester.tap(_saveButton);
      await tester.pump();
      expect(service.saved!.single.text, 'New source\nline');
      expect(service.saved!.single.originalText, 'New source\nline');

      // Let the save feedback above the first cue finish before editing again.
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
      expect(
        tester
            .widget<TextField>(bilingualField('subtitle_translated_text'))
            .controller
            ?.text,
        '',
      );
      await tester.enterText(
        bilingualField('subtitle_translated_text'),
        'Restored translation',
      );
      await tester.pumpAndSettle();
      await tester.tap(_saveButton);
      await tester.pump();
      expect(
        service.saved!.single.text,
        'New source\nline\nRestored translation',
      );
      expect(service.saved!.single.originalText, 'New source\nline');
    },
  );

  testWidgets('inline bilingual editor scrolls on a narrow screen with large text', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.binding.setSurfaceSize(const Size(320, 568));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetViewInsets);
    addTearDown(() async {
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await tester.binding.setSurfaceSize(null);
    });
    final service = _RecordingSubtitleService(const [
      SubtitleCue(
        start: Duration(seconds: 1),
        end: Duration(seconds: 3),
        text: 'Source\nTranslation',
        originalText: 'Source',
      ),
    ]);
    await _showEditor(tester, service, normalPageTextScale: true);
    await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final panel = find.byType(AppEditPanelForm);
    expect(panel, findsNothing);
    tester.view.viewInsets = FakeViewPadding(
      bottom: 260 * tester.view.devicePixelRatio,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(bilingualField('subtitle_translated_text'));
    await tester.enterText(
      bilingualField('subtitle_translated_text'),
      '  New translation\r\n \r\n  second line  \n\n',
    );
    await tester.ensureVisible(bilingualField('subtitle_original_text'));
    await tester.enterText(
      bilingualField('subtitle_original_text'),
      '  New source\r\n \r\n  second source line  \n\n',
    );
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(_saveButton);
    await tester.pump();
    expect(
      service.saved!.single.originalText,
      'New source\nsecond source line',
    );
    expect(
      service.saved!.single.text,
      'New source\nsecond source line\nNew translation\nsecond line',
    );
  });

  testWidgets('save feedback appears at the top and failure keeps the editor', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final service = _RecordingSubtitleService(const [
      SubtitleCue(
        start: Duration(seconds: 1),
        end: Duration(seconds: 3),
        text: 'Original',
      ),
    ]);
    await _showEditor(tester, service);
    await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Saved');
    await tester.pumpAndSettle();
    await tester.tap(_saveButton);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AppFeedbackSurface), findsOneWidget);
    expect(find.text('字幕已保存'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Unsaved');
    await tester.pumpAndSettle();
    service.failSave = true;
    await tester.tap(_saveButton);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('无法保存字幕，请重试。'), findsOneWidget);
    expect(find.text('Unsaved'), findsOneWidget);
    expect(find.byType(AppFeedbackSurface), findsOneWidget);
  });

  testWidgets('edits cue text and timing in the page', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    const trackPath = '/music/test.mp3';
    final service = PlaybackSubtitleService(
      trackResolver: (_) => null,
      subtitleLoader: (_, _) async => SubtitleTrack(
        sourcePath: '/music/test.srt',
        cues: const [
          SubtitleCue(
            start: Duration(seconds: 1),
            end: Duration(seconds: 3),
            text: 'Before',
          ),
        ],
      ),
    );
    await tester.runAsync(() => service.load(trackPath));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(
            AppLanguageProvider(),
          ),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: SubtitleEditorPage(trackPath: trackPath),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TopPageHeader), findsOneWidget);
    expect(find.byType(HeaderFloatingButton), findsNWidgets(4));

    await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'After');
    await tester.pumpAndSettle();

    final time = find.byKey(const ValueKey('subtitle_time_0'));
    final material = tester.widget<Material>(
      find.ancestor(of: time, matching: find.byType(Material)).first,
    );
    final shape = material.shape! as RoundedRectangleBorder;
    final radius = tester.widget<InkWell>(time).borderRadius!;
    expect(shape.borderRadius, radius);
    expect(radius.topLeft.x, inExclusiveRange(0, tester.getSize(time).height / 2));
    await tester.tap(time);
    await tester.pumpAndSettle();
    final timeFields = find.descendant(
      of: find.byType(AppEditPanelForm),
      matching: find.byType(TextField),
    );
    expect(timeFields, findsNWidgets(2));
    expect(
      tester.getTopLeft(timeFields.last).dy -
          tester.getBottomLeft(timeFields.first).dy,
      greaterThanOrEqualTo(12),
    );
    await tester.enterText(timeFields.first, '00:00:02.000');
    await tester.enterText(timeFields.last, '00:00:01.000');
    await _tapInputSave(tester);
    await tester.pump();
    expect(find.byType(AppEditPanelForm), findsOneWidget);
    expect(
      tester.widget<TextField>(timeFields.last).decoration?.errorText,
      isNotNull,
    );
    await tester.enterText(timeFields.last, '00:00:04.000');
    await _tapInputSave(tester);
    await tester.pumpAndSettle();

    expect(find.text('After'), findsOneWidget);
    expect(find.text('00:00:02.000'), findsOneWidget);
    expect(find.text('00:00:04.000'), findsOneWidget);
    expect(
      find.descendant(
        of: _saveButton,
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<HeaderFloatingActionPill>(_saveButton).onTap,
      isNotNull,
    );
  });

  testWidgets(
    'right swipe inserts a blank row that must be completed',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text: 'First',
        ),
        SubtitleCue(
          start: Duration(seconds: 5),
          end: Duration(seconds: 7),
          text: 'Second',
        ),
      ]);
      await _showEditor(tester, service);

      await tester.drag(
        find.byType(SwipeRevealCard).first,
        const Offset(170, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('在下方新增'));
      await tester.pumpAndSettle();
      expect(find.byType(SwipeRevealCard), findsNWidgets(3));
      expect(find.text('填写字幕文字'), findsOneWidget);
      expect(find.text('设置时间段'), findsOneWidget);
      expect(
        tester.widget<HeaderFloatingActionPill>(_saveButton).onTap,
        isNotNull,
      );
      expect(
        tester.widget<HeaderFloatingActionPill>(_saveButton).icon,
        Icons.error_outline_rounded,
      );
      await tester.tap(_saveButton);
      await tester.pumpAndSettle();
      final theme = Theme.of(tester.element(find.byType(SubtitleEditorPage)));
      expect(
        tester.widget<Text>(find.text('填写字幕文字')).style?.color,
        theme.colorScheme.error,
      );

      await tester.tap(find.byKey(const ValueKey('subtitle_text_1')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Inserted');
      await tester.pumpAndSettle();
      expect(
        tester.widget<HeaderFloatingActionPill>(_saveButton).onTap,
        isNotNull,
      );

      await tester.tap(find.byKey(const ValueKey('subtitle_time_1')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '00:00:03.200');
      await tester.enterText(find.byType(TextField).last, '00:00:04.800');
      await _tapInputSave(tester);
      await tester.pumpAndSettle();
      await tester.tap(_saveButton);
      await tester.pump();
      expect(service.saved?.map((cue) => cue.text), [
        'First',
        'Inserted',
        'Second',
      ]);
      expect(service.saved?[0].end, const Duration(seconds: 3));
      expect(service.saved?[1].start, const Duration(milliseconds: 3200));
      expect(service.saved?[2].start, const Duration(seconds: 5));
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'left swipe deletion shows a five-second undo countdown before saving empty subtitles',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text: 'Only line',
        ),
      ]);
      await _showEditor(tester, service);
      await tester.drag(find.byType(SwipeRevealCard), const Offset(-170, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除字幕'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('撤销 (5s)'), findsOneWidget);
      final outgoingText = find.byKey(const ValueKey('subtitle_text_0'));
      expect(outgoingText, findsOneWidget);
      expect(outgoingText.hitTestable(), findsNothing);
      await tester.tapAt(tester.getCenter(outgoingText));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsNothing);

      for (var seconds = 4; seconds >= 1; seconds--) {
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('撤销 (${seconds}s)'), findsOneWidget);
      }
      final lastSecond = find.text('撤销 (1s)').hitTestable();
      await tester.pump(const Duration(milliseconds: 900));
      expect(lastSecond, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(lastSecond, findsNothing);
      await tester.pumpAndSettle();
      expect(find.textContaining('撤销 ('), findsNothing);
      expect(find.text('所有字幕已删除，保存后当前音频将不显示字幕'), findsOneWidget);
      await tester.tap(_saveButton);
      await tester.pump();
      expect(service.saved, isEmpty);
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'Windows subtitle cue list applies the page wheel speed limit',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService([
        for (var i = 0; i < 40; i++)
          SubtitleCue(
            start: Duration(seconds: i * 2),
            end: Duration(seconds: i * 2 + 1),
            text: 'Cue $i',
          ),
      ]);
      await _showEditor(tester, service);
      final list = find.byType(ListView);
      final position = tester.widget<ListView>(list).controller!.position;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(list),
          scrollDelta: const Offset(0, 1200),
        ),
      );
      expect(position.pixels, 0);
      await tester.pump();
      final previous = position.pixels;
      await tester.pump(const Duration(milliseconds: 10));
      expect(
        position.pixels - previous,
        inExclusiveRange(0, position.physics.maxFlingVelocity / 100),
      );
      await tester.pumpAndSettle();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows right-click deletion shows a five-second countdown and can be undone',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text: 'First',
        ),
      ]);
      await _showEditor(tester, service);
      await tester.tapAt(
        tester.getCenter(find.byType(SwipeRevealCard)),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('在下方新增'), findsOneWidget);
      expect(find.text('删除字幕'), findsOneWidget);
      await tester.tap(find.text('在下方新增'));
      await tester.pumpAndSettle();
      expect(find.byType(SwipeRevealCard), findsNWidgets(2));
      await tester.tapAt(
        tester.getCenter(find.byType(SwipeRevealCard).first),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除字幕'));
      await tester.pumpAndSettle();
      expect(find.byType(SwipeRevealCard), findsOneWidget);
      expect(find.text('填写字幕文字'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      final undo = find.text('撤销 (3s)');
      expect(undo, findsOneWidget);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(find.byType(SwipeRevealCard), findsNWidgets(2));
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'P0-10: delete supports undo, add cue/add above work, flexible MM:SS and overlap validation',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 2),
          end: Duration(seconds: 4),
          text: 'First',
        ),
        SubtitleCue(
          start: Duration(seconds: 6),
          end: Duration(seconds: 8),
          text: 'Second',
        ),
      ]);
      await _showEditor(tester, service);
      final language = ProviderScope.containerOf(
        tester.element(find.byType(SubtitleEditorPage)),
      ).read(appLanguageProviderInstanceProvider);

      // Delete first cue -> Undo restores it at original index.
      tester
          .widget<SwipeRevealCard>(find.byType(SwipeRevealCard).first)
          .onRemove();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('First'), findsNothing);
      final undo = find.text('${language.tr('undo')} (5s)');
      expect(undo, findsOneWidget);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(find.byType(SwipeRevealCard), findsNWidgets(2));

      // Header add button appends a new cue.
      await tester.tap(find.byKey(const ValueKey('subtitle_add_button')));
      await tester.pumpAndSettle();
      expect(find.byType(SwipeRevealCard), findsNWidgets(3));

      // Opening time dialog on the new cue prefills start/end and accepts MM:SS.
      await tester.tap(find.byKey(const ValueKey('subtitle_time_2')));
      await tester.pumpAndSettle();
      final timeFields = find.descendant(
        of: find.byType(AppEditPanelForm),
        matching: find.byType(TextField),
      );
      expect(
        tester.widget<TextField>(timeFields.first).controller?.text,
        '00:00:08.000',
      );
      expect(
        tester.widget<TextField>(timeFields.last).controller?.text,
        '00:00:10.000',
      );
      // Invalid format reports subtitle_invalid_format on the invalid field
      // and clears immediately when edited.
      await tester.enterText(timeFields.first, 'not-a-time');
      await _tapInputSave(tester);
      await tester.pump();
      expect(
        tester.widget<TextField>(timeFields.first).decoration?.errorText,
        language.tr('subtitle_invalid_format'),
      );
      expect(
        tester.widget<TextField>(timeFields.last).decoration?.errorText,
        isNull,
      );
      // Flexible MM:SS format clears start error and succeeds.
      await tester.enterText(timeFields.first, '00:09');
      await tester.pump();
      expect(
        tester.widget<TextField>(timeFields.first).decoration?.errorText,
        isNull,
      );
      await tester.enterText(timeFields.last, '00:11.500');
      await _tapInputSave(tester);
      await tester.pumpAndSettle();
      expect(find.text('00:00:09.000'), findsOneWidget);
      expect(find.text('00:00:11.500'), findsOneWidget);

      // Setting first cue end == second cue end (00:00:08.000) is rejected with overlap error.
      await tester.tap(find.byKey(const ValueKey('subtitle_time_0')));
      await tester.pumpAndSettle();
      final firstTimeFields = find.descendant(
        of: find.byType(AppEditPanelForm),
        matching: find.byType(TextField),
      );
      await tester.enterText(firstTimeFields.last, '00:08');
      await _tapInputSave(tester);
      await tester.pump();
      expect(
        tester.widget<TextField>(firstTimeFields.last).decoration?.errorText,
        language.tr('subtitle_overlap_error'),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AppEditPanelForm),
          matching: find.text(language.tr('cancel')),
        ),
      );
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'undo after another edit keeps dirty state and undo after clean delete clears dirty state',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 2),
          end: Duration(seconds: 4),
          text: 'First',
        ),
        SubtitleCue(
          start: Duration(seconds: 6),
          end: Duration(seconds: 8),
          text: 'Second',
        ),
        SubtitleCue(
          start: Duration(seconds: 10),
          end: Duration(seconds: 12),
          text: 'Third',
        ),
      ]);
      await _showEditor(tester, service);
      final language = ProviderScope.containerOf(
        tester.element(find.byType(SubtitleEditorPage)),
      ).read(appLanguageProviderInstanceProvider);

      HeaderFloatingActionPill saveButton() =>
          tester.widget<HeaderFloatingActionPill>(_saveButton);

      // Clean delete -> immediate undo restores cue and clears dirty flag.
      expect(saveButton().onTap, isNull);
      tester
          .widget<SwipeRevealCard>(find.byType(SwipeRevealCard).first)
          .onRemove();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(saveButton().onTap, isNotNull);
      final undo = find.text('${language.tr('undo')} (5s)');
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(saveButton().onTap, isNull);

      // Clean delete -> edit remaining cue before the snackbar expires ->
      // undo restores cue while keeping dirty flag enabled.
      tester
          .widget<SwipeRevealCard>(find.byType(SwipeRevealCard).first)
          .onRemove();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey('subtitle_text_1')));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.enterText(find.byType(TextField), 'Third edited');
      await tester.pump(const Duration(milliseconds: 250));
      expect(undo, findsOneWidget);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Third edited'), findsOneWidget);
      expect(saveButton().onTap, isNotNull);

      // Save persists all cues and clears dirty flag.
      await tester.tap(_saveButton);
      await tester.pumpAndSettle();
      expect(service.saved?.map((c) => c.text).toList(), [
        'First',
        'Second',
        'Third edited',
      ]);
      expect(saveButton().onTap, isNull);
    },
  );

  testWidgets('time quick nudges and header undo/redo stack work cleanly', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final service = _RecordingSubtitleService(const [
      SubtitleCue(
        start: Duration(seconds: 1),
        end: Duration(seconds: 3),
        text: 'Initial',
      ),
    ]);
    await _showEditor(tester, service);

    // Quick-nudge +0.5s on end time updates the cue.
    await tester.tap(find.byKey(const ValueKey('subtitle_time_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('subtitle_time_end_+0.5s')));
    await tester.pump();
    await _tapInputSave(tester);
    await tester.pumpAndSettle();
    expect(find.text('00:00:03.500'), findsOneWidget);

    // Header undo restores 00:00:03.000, redo restores 00:00:03.500.
    await tester.tap(find.byKey(const ValueKey('subtitle_undo_button')));
    await tester.pumpAndSettle();
    expect(find.text('00:00:03.000'), findsOneWidget);
    expect(find.text('00:00:03.500'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('subtitle_redo_button')));
    await tester.pumpAndSettle();
    expect(find.text('00:00:03.500'), findsOneWidget);
  });

  testWidgets(
    'tapping delete snackbar undo after header undo and edit does not duplicate cue',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final service = _RecordingSubtitleService(const [
        SubtitleCue(
          start: Duration(seconds: 1),
          end: Duration(seconds: 3),
          text: 'Only cue',
        ),
      ]);
      await _showEditor(tester, service);

      // Delete cue via swipe reveal action.
      final cueFinder = find.text('Only cue');
      expect(cueFinder, findsOneWidget);
      await tester.drag(cueFinder, const Offset(-300, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Only cue'), findsNothing);

      // Restore via header Undo while the delete snackbar is still active.
      await tester.tap(find.byKey(const ValueKey('subtitle_undo_button')));
      await tester.pumpAndSettle();
      expect(find.text('Only cue'), findsOneWidget);

      // Edit the restored cue so its object identity changes.
      await tester.tap(find.byKey(const ValueKey('subtitle_time_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('subtitle_time_end_+0.5s')));
      await tester.pump();
      await _tapInputSave(tester);
      await tester.pumpAndSettle();
      expect(find.text('00:00:03.500'), findsOneWidget);

      // Tapping Undo on the still-visible snackbar must be a no-op and not duplicate.
      final snackbarUndo = find.descendant(
        of: find.byType(TextButton),
        matching: find.textContaining('撤销'),
      );
      expect(snackbarUndo, findsOneWidget);
      await tester.tap(snackbarUndo);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Only cue'), findsOneWidget);
    },
  );

  testWidgets(
    'file mode edits local subtitle directly and syncs cached playback track',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('subtitle_file_editor_test_'),
      );
      addTearDown(() async {
        if (tempDir != null && await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final audioFile = File(path.join(tempDir!.path, '01.mp3'));
      final subtitleFile = File(path.join(tempDir.path, '01.srt'));
      await tester.runAsync(() async {
        await audioFile.writeAsBytes(const <int>[0]);
        await subtitleFile.writeAsString(
          '1\n00:00:01,000 --> 00:00:03,000\nOriginal line\n',
        );
      });
      final service = PlaybackSubtitleService(trackResolver: (_) => null);
      addTearDown(service.dispose);
      final cachedBefore = await tester.runAsync(
        () => service.load(audioFile.path),
      );
      expect(cachedBefore?.cues.single.text, 'Original line');

      final language = AppLanguageProvider();
      await tester.runAsync(() => language.setLanguage(AppLanguage.zh));
      var savedCount = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appLanguageProviderInstanceProvider.overrideWithValue(language),
            playbackSubtitleServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: SubtitleEditorPage.forFile(
              subtitlePath: subtitleFile.path,
              subtitleFileName: '01.srt',
              title: '01',
              onSaved: () => savedCount++,
            ),
          ),
        ),
      );
      await pumpAndSettleWithAsync(tester);
      expect(find.text('01'), findsOneWidget);
      expect(find.text('Original line'), findsOneWidget);

      await _editFirstText(tester, 'Updated line');
      await tester.tap(_saveButton);
      await pumpAndSettleWithAsync(tester);

      expect(savedCount, 1);
      final savedOnDisk = await tester.runAsync(subtitleFile.readAsString);
      expect(savedOnDisk, contains('Updated line'));
      expect(service.trackSync(audioFile.path)?.cues.single.text, 'Updated line');
    },
  );

  testWidgets('read-only file mode displays cues without edit controls', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final tempDir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('subtitle_file_readonly_test_'),
    );
    addTearDown(() async {
      if (tempDir != null && await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final subtitleFile = File(path.join(tempDir!.path, 'remote.srt'));
    await tester.runAsync(
      () => subtitleFile.writeAsString(
        '1\n00:00:01,000 --> 00:00:03,000\nRead only cue\n',
      ),
    );
    final service = PlaybackSubtitleService(trackResolver: (_) => null);
    addTearDown(service.dispose);
    final language = AppLanguageProvider();
    await tester.runAsync(() => language.setLanguage(AppLanguage.zh));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLanguageProviderInstanceProvider.overrideWithValue(language),
          playbackSubtitleServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: SubtitleEditorPage.forFile(
            subtitlePath: subtitleFile.path,
            subtitleFileName: 'remote.srt',
            title: 'remote',
            readOnly: true,
          ),
        ),
      ),
    );
    await pumpAndSettleWithAsync(tester);

    expect(find.text('Read only cue'), findsOneWidget);
    expect(_saveButton, findsNothing);
    expect(find.byKey(const ValueKey('subtitle_add_button')), findsNothing);
    expect(find.byKey(const ValueKey('subtitle_undo_button')), findsNothing);
    expect(find.byKey(const ValueKey('subtitle_redo_button')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('subtitle_text_0')));
    await tester.pumpAndSettle();
    expect(find.byType(AppEditPanelForm), findsNothing);
  });
}
