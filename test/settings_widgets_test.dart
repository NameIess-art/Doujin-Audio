import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:doujin_audio/core/platform/platform_channels.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'support/runtime_test_models.dart';
import 'package:doujin_audio/core/ui/ui_operation_service.dart';
import 'package:doujin_audio/core/widgets/mobile_overlay_inset.dart';
import 'package:doujin_audio/core/widgets/app_bottom_sheet.dart';
import 'package:doujin_audio/core/widgets/app_buttons.dart';
import 'package:doujin_audio/core/widgets/app_dialog.dart';
import 'package:doujin_audio/core/widgets/app_entry_ink_well.dart';
import 'package:doujin_audio/core/widgets/app_transitions.dart';
import 'package:doujin_audio/core/widgets/unified_dropdown.dart';
import 'package:doujin_audio/core/widgets/subtitle_window_visual.dart';
import 'package:doujin_audio/app/state/subtitle_settings_provider.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:doujin_audio/features/settings/application/settings_command_controller.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_manager.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_providers.dart';
import 'package:doujin_audio/features/settings/presentation/settings_preview_panel.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tab.dart';
import 'package:doujin_audio/features/settings/presentation/settings_tile_theme.dart';
import 'package:doujin_audio/features/settings/presentation/subtitle_rgb_controls.dart';
import 'package:doujin_audio/features/settings/presentation/subtitle_window_preview_card.dart';
import 'package:doujin_audio/features/settings/presentation/subtitle_window_settings_sheet.dart';
import 'package:doujin_audio/features/settings/presentation/asmr_download_folder_name_settings_sheet.dart';
import 'package:doujin_audio/features/data_support/application/storage_usage_service.dart';
import 'package:doujin_audio/features/data_support/application/cross_platform_sync_service.dart';
import 'package:doujin_audio/features/library/application/lan_media_server_service.dart';
import 'package:doujin_audio/features/library/application/remote_library_controller.dart';
import 'package:doujin_audio/features/library/domain/remote_media_source.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/settings/presentation/settings_providers.dart';
import 'package:doujin_audio/core/network/webdav_client.dart';
import 'package:doujin_audio/features/settings/presentation/about_page.dart';
import 'package:doujin_audio/core/widgets/top_page_header.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/theme_provider.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/presentation/app_settings_group_card.dart';
import 'package:doujin_audio/core/widgets/app_feedback.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

const _settingsCardShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(AppRadius.card)),
);

final _windowsStorage = dataSupportStorageUsageServiceProvider.overrideWithValue(
  StorageUsageService(
    fileCacheGateway: FileCachePlatformGateway(isWindows: () => true),
    libraryTracks: () => const [],
    cacheBytes: () async => 12 * 1024 * 1024,
  ),
);

AppRuntimeWidgetTestFixture _settingsFixture() {
  final harness = AppRuntimeWidgetTestFixture();
  addTearDown(harness.dispose);
  return harness;
}

Future<AppRuntimeWidgetTestFixture> _pumpSettings(WidgetTester tester) async {
  final harness = _settingsFixture();
  await tester.pumpWidget(harness.build(const SettingsTab()));
  await tester.pump();
  return harness;
}

Future<void> _openSubtitleSettings(WidgetTester tester, AppLanguageProvider i18n) async {
  await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

  final subtitleSettings = find.widgetWithText(ListTile, i18n.tr('subtitle_window_settings'));
  await tester.ensureVisible(subtitleSettings);
  await tester.pumpAndSettle();
  await _tapAndSettle(tester, subtitleSettings);
}

Future<void> _tapAndSettle(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _byKey(String key) => find.byKey(ValueKey<String>(key));

void main() {
  AppRuntimeTestFixture.initialize(inMemoryDatabase: true);

  setUp(() {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
  });

  testWidgets(
    'download directory selection blocks row and duplicate commands',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      final manager = _DeferredDestinationDownloadManager();
      addTearDown(fixture.dispose);
      addTearDown(manager.dispose);
      await tester.pumpWidget(
        fixture.build(
          const SettingsTab(),
          overrides: [asmrDownloadManagerProvider.overrideWithValue(manager)],
        ),
      );
      await tester.pumpAndSettle();
      final i18n = fixture.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_asmr_download')));
      final row = find.ancestor(
        of: find.text(i18n.tr('asmr_download_path_setting')),
        matching: find.byType(ListTile),
      );
      final rowInk = find.ancestor(of: row, matching: find.byType(AppEntryInkWell));
      final choose = tester.widget<AppEntryInkWell>(rowInk).onTap!;
      choose();
      choose();
      expect(manager.pickCalls, 1);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<AppEntryInkWell>(rowInk).onTap, isNull);
      expect(tester.widget<ListTile>(row).enabled, isFalse);
      expect(find.descendant(of: row, matching: find.byType(IconButton)), findsNothing);
      expect(
        find.descendant(of: row, matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      manager.destination.complete(null);
      await tester.pumpAndSettle();
      expect(tester.widget<AppEntryInkWell>(rowInk).onTap, isNotNull);
      expect(tester.widget<ListTile>(row).enabled, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'cache clearing failure reports an error and allows retry',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(
        fixture.build(
          const SettingsTab(),
          overrides: [
            settingsCommandControllerProvider.overrideWithValue(
              SettingsCommandController(
                settings: fixture.settingsRepository,
                playback: fixture.playback,
                clearApplicationCacheFiles: () async => throw StateError('cache unavailable'),
              ),
            ),
            dataSupportStorageUsageServiceProvider.overrideWithValue(
              StorageUsageService(
                fileCacheGateway: _UnavailableStorageGateway(),
                libraryTracks: () => const [],
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final i18n = fixture.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_data_storage')));
      final clear = find.text(i18n.tr('clear_app_cache'));
      await tester.ensureVisible(clear);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, clear);
      await _tapAndSettle(tester, clear.last);
      expect(find.text(i18n.tr('operation_failed_retry')), findsOneWidget);
      expect(find.text(i18n.tr('retry')), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(
        fixture.uiOperationService.operationFor(UiOperationScope.settingsCache).hasError,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kAndroidPlatform,
  );

  testWidgets(
    'settings display rows immediately without skeletons and retain category scroll',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.build(const SettingsTab()));
      final i18n = fixture.languageProvider;
      expect(find.byType(TopPageHeader), findsOneWidget);
      expect(find.text(i18n.tr('section_common')), findsOneWidget);
      await tester.pumpAndSettle();
      final homeController = tester.widget<ListView>(find.byType(ListView)).controller!;
      await tester.tap(find.text(i18n.tr('section_common')));
      await tester.pump();
      expect(find.text(i18n.tr('interface_language'), skipOffstage: false), findsOneWidget);
      await tester.pump();
      expect(find.text(i18n.tr('section_common')), findsWidgets);
      expect(find.text(i18n.tr('interface_language')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text(i18n.tr('interface_language')), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text(i18n.tr('interface_language')), findsOneWidget);
      final list = find.byType(ListView);
      final controller = tester.widget<ListView>(list).controller!;
      await tester.drag(list, const Offset(0, -180));
      await tester.pumpAndSettle();
      final offset = controller.offset;
      expect(offset, greaterThan(0));
      final context = tester.element(find.byType(TopPageHeader));
      final navigator = Navigator.of(context);
      unawaited(
        navigator.push(
          buildAppPageRoute<void>(
            context: context,
            child: const Scaffold(body: Text('Cover settings')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(tester.widget<ListView>(find.byType(ListView)).controller, same(controller));
      expect(controller.offset, offset);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(tester.widget<ListView>(find.byType(ListView)).controller, same(homeController));
      expect(find.text(i18n.tr('section_common')), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'settings main title scrolls away with the categories',
    (tester) async {
      setTestViewport(tester, const Size(450, 360));
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.build(const SettingsTab()));
      await tester.pumpAndSettle();

      final list = find.byType(ListView);
      final controller = tester.widget<ListView>(list).controller!;
      final capsule = find.byType(HeaderTopCapsule);
      final capsuleTop = tester.getTopLeft(capsule).dy;
      controller.jumpTo(24);
      await tester.pump();
      expect(tester.getTopLeft(capsule).dy, inExclusiveRange(capsuleTop - 24, capsuleTop));

      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(capsule.hitTestable(), findsNothing);
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(capsule).dy, capsuleTop);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'Windows scrollbar starts below the page header',
    (tester) async {
      final fixture = AppRuntimeWidgetTestFixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.build(const SettingsTab()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      void expectTrackBelowHeader() {
        final headerBottom = tester.getBottomLeft(find.byType(TopPageHeader)).dy;
        final paints = find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint &&
              widget.foregroundPainter is ScrollbarPainter,
        );
        expect(paints, findsWidgets);
        for (final element in paints.evaluate()) {
          final painter =
              (element.widget as CustomPaint).foregroundPainter!
                  as ScrollbarPainter;
          final top = tester.getTopLeft(find.byWidget(element.widget)).dy;
          expect(
            top + painter.padding.resolve(TextDirection.ltr).top,
            greaterThanOrEqualTo(headerBottom),
          );
        }
      }

      expectTrackBelowHeader();
      await _tapAndSettle(tester, find.text(fixture.languageProvider.tr('section_common')));
      expectTrackBelowHeader();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows shows cache controls and hides mobile settings',
    (tester) async {
      final harness = _settingsFixture();
      await tester.pumpWidget(
        harness.build(const SettingsTab(), overrides: [_windowsStorage]),
      );
      await tester.pumpAndSettle();
      final i18n = harness.languageProvider;
      for (final entry in {
        'section_common': ['haptic_feedback_enabled'],
        'section_playback': ['audio_focus_strategy', 'transient_audio_focus_loss_behavior'],
        'section_data_storage': <String>[],
        'settings_group_updates': ['settings_group_permissions'],
      }.entries) {
        await tester.ensureVisible(find.text(i18n.tr(entry.key)));
        await _tapAndSettle(tester, find.text(i18n.tr(entry.key)));
        if (entry.key == 'section_data_storage') {
          expect(_byKey('data-support-storage-usage'), findsOneWidget);
          expect(
            find.text(i18n.tr('storage_usage_cache_total', {'size': '12 MB'})),
            findsOneWidget,
          );
          for (final key in [
            'settings_group_cache',
            'max_cache_size',
            'cache_limit_auto',
            'clear_app_cache',
          ]) {
            expect(find.text(i18n.tr(key)), findsWidgets);
          }
        }
        for (final key in entry.value) {
          expect(find.text(i18n.tr(key)), findsNothing);
        }
        Navigator.of(tester.element(find.byType(TopPageHeader))).pop();
        await tester.pumpAndSettle();
      }
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows output enumeration failure preserves the selection and allows refresh',
    (tester) async {
      const channel = MethodChannel(WindowsDesktopChannel.name);
      final messenger = tester.binding.defaultBinaryMessenger;
      var failed = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'listAudioOutputs') return null;
        return failed
            ? {'ok': false, 'code': 'platform_error', 'message': 'CoreAudio'}
            : {'ok': true, 'value': <Object>[]};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final harness = _settingsFixture();
      await harness.settingsRepository.setWindowsAudioOutputDeviceId('wasapi/dac');
      await tester.pumpWidget(harness.build(const SettingsTab(), overrides: [_windowsStorage]));
      await tester.pumpAndSettle();
      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_playback')));
      final tile = _byKey('windows_audio_output_device_tile');
      await Scrollable.ensureVisible(tester.element(tile), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(find.text(i18n.tr('windows_audio_output_error')), findsOneWidget);
      await _tapAndSettle(tester, tile);
      expect(find.text(i18n.tr('windows_audio_output_error')), findsWidgets);
      expect(find.text(i18n.tr('windows_audio_output_empty')), findsNothing);
      expect(find.text(i18n.tr('windows_audio_output_unavailable')), findsNothing);
      failed = false;
      await _tapAndSettle(tester, find.text(i18n.tr('windows_audio_output_refresh')));
      expect(find.text(i18n.tr('windows_audio_output_empty')), findsOneWidget);
      expect(find.text(i18n.tr('windows_audio_output_error')), findsNothing);
      expect(harness.settingsRepository.windowsAudioOutputDeviceId, 'wasapi/dac');
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'closing Windows playback settings cancels a pending device deadline',
    (tester) async {
      final harness = _settingsFixture();
      final pending = Completer<List<WindowsAudioOutputDevice>>();
      await tester.pumpWidget(harness.build(const SettingsTab(), overrides: [
        _windowsStorage,
        windowsAudioOutputsProvider.overrideWith((_) => pending.future),
      ]));
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, find.text(harness.languageProvider.tr('section_playback')));
      expect(_byKey('windows_audio_output_device_tile'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows playback settings expose audio output picker, cache, and reconnect',
    (tester) async {
      const devices = [
        WindowsAudioOutputDevice(
          id: 'wasapi/{dac-1}',
          name: 'USB DAC Headphones',
          isHeadphone: true,
          isDefault: true,
        ),
        WindowsAudioOutputDevice(
          id: 'wasapi/{spk-2}',
          name: 'Studio Monitors',
          isHeadphone: false,
          isDefault: false,
        ),
      ];
      final harness = _settingsFixture();
      await tester.pumpWidget(
        harness.build(
          const SettingsTab(),
          overrides: [
            _windowsStorage,
            windowsAudioOutputsProvider.overrideWith((_) async => devices),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_playback')));

      // Online playback cache toggle is visible on Windows.
      expect(find.text(i18n.tr('asmr_playback_cache')), findsOneWidget);

      // Headphone reconnect toggle is visible and saves on Windows.
      final reconnect = _byKey('resume_on_headphone_reconnect_switch');
      await Scrollable.ensureVisible(tester.element(reconnect), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(reconnect).value, isFalse);
      await _tapAndSettle(tester, reconnect);
      expect(harness.settingsRepository.resumeOnHeadphoneReconnect, isTrue);

      // Audio output device picker lists devices and persists selection.
      final outputTile = _byKey('windows_audio_output_device_tile');
      await Scrollable.ensureVisible(tester.element(outputTile), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(
        find.text(i18n.tr('windows_audio_output_system_default')),
        findsOneWidget,
      );
      await _tapAndSettle(tester, outputTile);
      expect(find.text('USB DAC Headphones'), findsOneWidget);
      expect(find.text('Studio Monitors'), findsOneWidget);
      await _tapAndSettle(
        tester,
        _byKey('windows_audio_output_wasapi/{dac-1}'),
      );
      expect(
        harness.settingsRepository.windowsAudioOutputDeviceId,
        'wasapi/{dac-1}',
      );
      expect(find.text('USB DAC Headphones'), findsOneWidget);
    },
    variant: kWindowsPlatform,
  );

  testWidgets('settings opens categorized secondary pages', (tester) async {
    final harness = await _pumpSettings(tester);

    final i18n = harness.languageProvider;
    for (final key in [
      'section_common',
      'section_appearance',
      'section_playback',
      'section_asmr_download',
      'section_data_storage',
      'section_updates_permissions',
      'about',
    ]) {
      expect(find.text(i18n.tr(key)), findsOneWidget);
      expect(find.text(i18n.tr('${key}_subtitle')), findsOneWidget);
    }

    expect(find.text(i18n.tr('section_language')), findsNothing);
    final rootList = tester.widget<ListView>(find.byType(ListView).first);
    expect(
      tester.widget<TopPageHeader>(find.byType(TopPageHeader)).collapseController,
      same(rootList.controller),
    );
    expect((rootList.padding! as EdgeInsets).bottom, greaterThanOrEqualTo(AppSpacing.sm));
    await _tapAndSettle(tester, find.text(i18n.tr('section_common')));
    expect(find.text(i18n.tr('language')), findsAtLeastNWidgets(1));
    expect(find.text(i18n.tr('interface_language')), findsOneWidget);
    expect(find.text(i18n.tr('follow_system')), findsOneWidget);
    expect(find.text(i18n.tr('dlsite_metadata_language')), findsOneWidget);
    expect(find.text(i18n.tr('asmr_page_language')), findsOneWidget);
    expect(find.text(i18n.tr('follow_interface_language')), findsAtLeastNWidgets(1));
    final categoryHeader = find.byType(TopPageHeader);
    final categoryHeaderWidget = tester.widget<TopPageHeader>(categoryHeader);
    expect(
      find.descendant(of: categoryHeader, matching: find.byType(BackdropFilter)),
      findsNothing,
    );
    expect(categoryHeaderWidget.padding, AppPageHeaderMetrics.padding);
    final firstLanguageTile = find.widgetWithText(ListTile, i18n.tr('interface_language'));
    final categoryHeaderRect = tester.getRect(categoryHeader);
    expect(categoryHeaderRect.height, greaterThan(0));
    expect(tester.getTopLeft(firstLanguageTile).dy, greaterThan(categoryHeaderRect.bottom));
    final languageIcon = tester.widget<Icon>(
      find.descendant(of: firstLanguageTile, matching: find.byIcon(Icons.language_rounded)),
    );
    expect(languageIcon.size, 30);
    final languageTileHeight = tester.getSize(firstLanguageTile).height;
    expect(languageTileHeight, 64);
    final languageTileContext = tester.element(firstLanguageTile);
    final languageTileTheme = ListTileTheme.of(languageTileContext);
    expect(languageIcon.color, Theme.of(languageTileContext).colorScheme.primary);
    expect(languageTileTheme.minTileHeight, 64);
    expect(languageTileTheme.titleTextStyle?.fontSize, closeTo(16, 0.001));
    expect(languageTileTheme.subtitleTextStyle?.fontSize, closeTo(13, 0.001));
    expect(Theme.of(languageTileContext).textTheme.titleMedium?.fontSize, closeTo(16, 0.001));
    expect(
      tester.getTopLeft(firstLanguageTile).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(categoryHeader).dy),
    );
    final dlsiteLanguageTile = find.widgetWithText(ListTile, i18n.tr('dlsite_metadata_language'));
    final asmrLanguageTile = find.widgetWithText(ListTile, i18n.tr('asmr_page_language'));
    expect(tester.getSize(dlsiteLanguageTile).height, 64);
    expect(tester.getSize(asmrLanguageTile).height, 64);
    final firstLanguageCard = find.ancestor(of: firstLanguageTile, matching: find.byType(Card));
    final dlsiteLanguageCard = find.ancestor(of: dlsiteLanguageTile, matching: find.byType(Card));
    expect(
      tester.getTopLeft(dlsiteLanguageCard).dy -
          tester.getBottomLeft(firstLanguageCard).dy,
      closeTo(AppSpacing.xxs, 0.001),
    );
    final pageDisplayPill = _byKey('settings_section_pill_common_1');
    expect(pageDisplayPill, findsOneWidget);
    expect(
      find.descendant(
        of: pageDisplayPill,
        matching: find.text(i18n.tr('settings_group_page_display')),
      ),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(pageDisplayPill).dy,
      greaterThan(tester.getTopLeft(firstLanguageCard).dy),
    );
    expect(_byKey('settings_show_asmr_one_switch'), findsOneWidget);
    expect(find.text(i18n.tr('startup_page')), findsOneWidget);
    expect(find.byIcon(Icons.screen_lock_portrait_rounded), findsNothing);
    expect(find.text('允许添加相同作品'), findsNothing);
    expect(find.byIcon(Icons.copy_all_rounded), findsNothing);
    expect(find.text(i18n.tr('reduce_animations')), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, i18n.tr('reduce_animations')),
          ).subtitle,
      isNull,
    );
    final hapticFeedbackTile = find.widgetWithText(
      SwitchListTile,
      i18n.tr('haptic_feedback_enabled'),
    );
    expect(hapticFeedbackTile, findsOneWidget);
    expect(tester.widget<SwitchListTile>(hapticFeedbackTile).value, isTrue);
    await tester.ensureVisible(hapticFeedbackTile);
    await tester.pumpAndSettle();
    await tester.tap(hapticFeedbackTile);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(hapticFeedbackTile).value, isFalse);
    expect(harness.settingsRepository.hapticFeedbackEnabled, isFalse);
    expect(AppInteractionFeedback.hapticFeedbackEnabled, isFalse);
    await tester.tap(hapticFeedbackTile);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(hapticFeedbackTile).value, isTrue);
    expect(harness.settingsRepository.hapticFeedbackEnabled, isTrue);
    expect(AppInteractionFeedback.hapticFeedbackEnabled, isTrue);
    await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));

    await _tapAndSettle(tester, find.text(i18n.tr('section_playback')));
    expect(_byKey('smart_listen_status_switch'), findsNothing);
    expect(_byKey('auto_postpone_stale_listening_switch'), findsNothing);
    final allowVideoPlaybackTile = _byKey('allow_video_playback_switch');
    expect(allowVideoPlaybackTile, findsOneWidget);
    expect(tester.widget<SwitchListTile>(allowVideoPlaybackTile).value, isTrue);
    await tester.ensureVisible(allowVideoPlaybackTile);
    await tester.tap(allowVideoPlaybackTile);
    await tester.pump();
    expect(harness.settingsRepository.allowVideoPlayback, isFalse);
    expect(tester.widget<SwitchListTile>(allowVideoPlaybackTile).value, isFalse);
    mockMethodChannel(nativePlaybackChannel, (call) async {
      expect(call.method, 'setPlaybackBehavior');
      expect(call.arguments, containsPair('privatePlayback', true));
      return {'ok': true};
    });
    final privacy = _byKey('private_playback_switch');
    expect(tester.widget<SwitchListTile>(privacy).value, isFalse);
    await _tapAndSettle(tester, privacy);
    expect(harness.settingsRepository.privatePlayback, isTrue);
    expect(tester.widget<SwitchListTile>(privacy).value, isTrue);
    final headphones = _byKey('headphones_only_switch');
    expect(tester.widget<SwitchListTile>(headphones).value, isFalse);
    expect(tester.widget<SwitchListTile>(headphones).subtitle, isNull);
    await Scrollable.ensureVisible(tester.element(headphones), alignment: 0.5);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, headphones);
    expect(harness.settingsRepository.headphonesOnly, isTrue);
    final disconnect = find.byType(UnifiedDropdownButton<AudioDeviceDisconnectBehavior>);
    expect(tester.widget<UnifiedDropdownButton<AudioDeviceDisconnectBehavior>>(disconnect)
        .onChanged, isNull);
    expect(find.text(i18n.tr('audio_device_disconnect_behavior')), findsOneWidget);
    expect(find.text(i18n.tr('audio_focus_strategy')), findsOneWidget);
    expect(find.text(i18n.tr('transient_audio_focus_loss_behavior')), findsOneWidget);
    expect(find.text(i18n.tr('interruption_resume_behavior')), findsOneWidget);
    await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));

    final updatesCategory = find.text(i18n.tr('section_updates_permissions'));
    await tester.ensureVisible(updatesCategory);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, updatesCategory);
    final backgroundRunTile = find.text(i18n.tr('allow_background_run'));
    expect(backgroundRunTile, findsOneWidget);
    expect(find.ancestor(of: backgroundRunTile, matching: find.byType(Card)), findsOneWidget);
    expect(find.text(i18n.tr('install_permission_title')), findsOneWidget);
    expect(find.text(i18n.tr('check_updates')), findsOneWidget);
    expect(find.textContaining(i18n.tr('current_version_label', {'version': ''})), findsOneWidget);
    await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));

    final aboutCategory = find.text(i18n.tr('about'));
    await tester.ensureVisible(aboutCategory);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, aboutCategory);
    expect(find.byType(AboutPage), findsOneWidget);
    final aboutHeaderRect = tester.getRect(find.byType(TopPageHeader));
    expect(aboutHeaderRect.height, greaterThan(0));
    final aboutTitle = find.text(i18n.tr('app_title'));
    final firstAboutCardFinder = find.ancestor(of: aboutTitle, matching: find.byType(Card)).first;
    final firstAboutCard = tester.widget<Card>(firstAboutCardFinder);
    expect(
      firstAboutCard.color,
      Theme.of(tester.element(aboutTitle)).colorScheme.surfaceContainerLow,
    );
    expect(firstAboutCard.shape, _settingsCardShape);
    expect(
      CardTheme.of(tester.element(aboutTitle)).color,
      Theme.of(tester.element(aboutTitle)).colorScheme.surfaceContainerLow,
    );
    expect(tester.getTopLeft(firstAboutCardFinder).dy, greaterThan(aboutHeaderRect.bottom));
  });

  testWidgets(
    'settings category headers become sticky floating pills',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final i18n = (await _pumpSettings(tester)).languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));
      expect(find.text(i18n.tr('settings_group_page_display')), findsNothing);

      final categoryHeader = find.byType(TopPageHeader);
      final startupPill = _byKey('settings_section_pill_appearance_0');
      expect(startupPill, findsOneWidget);
      final startupSurface = find.descendant(
        of: startupPill,
        matching: find.byType(HeaderFloatingSurface),
      );
      expect(startupSurface, findsOneWidget);
      // Width is determined by text length rather than stretching to full width
      expect(tester.getSize(startupSurface).width, lessThan(300));
      // Centered within compactContentMaxWidth (720) on an 800-wide surface.
      expect(tester.getTopLeft(startupSurface).dx, equals(40.0));
      final initialAppearanceGap =
          tester.getTopLeft(startupPill).dy -
          tester.getRect(categoryHeader).bottom;
      expect(initialAppearanceGap, closeTo(8.0, 0.5));

      final categoryList = find.byType(ListView).last;
      final controller = tester.widget<ListView>(categoryList).controller!;
      final pinnedTop = tester.getRect(categoryHeader).bottom + 8;
      bool painted(Finder title) {
        var node = tester.renderObject(title);
        while (!node.isRepaintBoundary) {
          node = node.parent!;
        }
        return tester.layers.contains(node.debugLayer);
      }

      controller.jumpTo(100);
      await tester.pump();
      expect(painted(startupPill), isTrue);
      expect(tester.getTopLeft(startupPill).dy, closeTo(pinnedTop, 0.5));
      expect(find.text(i18n.tr('settings_group_theme_layout')), findsOneWidget);

      final coverPill = _byKey('settings_section_pill_appearance_1');
      final coverSlot = _byKey('settings_section_slot_appearance_1');
      controller.jumpTo(controller.offset + tester.getTopLeft(coverSlot).dy - pinnedTop - 20);
      await tester.pump();
      expect(painted(coverPill), isTrue);
      expect(tester.getTopLeft(coverPill).dy, closeTo(pinnedTop + 20, 0.5));
      final contentColumn = find.descendant(of: categoryList, matching: find.byType(Column)).first;
      final content = tester.widget<Column>(contentColumn);
      for (final distance in [4.0, 6.0]) {
        final previousTop = tester.getTopLeft(coverPill).dy;
        controller.jumpTo(controller.offset + distance);
        await tester.pump();
        expect(tester.getTopLeft(coverPill).dy, closeTo(previousTop - distance, 0.5));
        expect(
          tester.getBottomLeft(startupPill).dy,
          closeTo(tester.getTopLeft(coverPill).dy - AppSpacing.xs, 0.5),
        );
        expect(tester.widget<Column>(contentColumn), same(content));
      }

      controller.jumpTo(controller.offset + 80);
      await tester.pump();
      expect(painted(startupPill), isFalse);
      expect(painted(coverPill), isTrue);
      expect(tester.getTopLeft(coverPill).dy, closeTo(pinnedTop, 0.5));

      controller.jumpTo(controller.offset - 80);
      await tester.pump();
      expect(painted(startupPill), isTrue);
      expect(
        tester.getBottomLeft(startupPill).dy,
        closeTo(tester.getTopLeft(coverPill).dy - AppSpacing.xs, 0.5),
      );
      expect(tester.getTopLeft(coverPill).dy, closeTo(pinnedTop + 10, 0.5));

      controller.jumpTo(0);
      await tester.pump();
      expect(painted(startupPill), isTrue);
      expect(tester.getTopLeft(startupPill).dy, closeTo(pinnedTop, 0.5));

      final pills = find.byWidgetPredicate((widget) {
        final key = widget.key;
        return key is ValueKey<String> &&
            key.value.startsWith('settings_section_pill_appearance_');
      });
      await tester.fling(categoryList, const Offset(0, -170), 4000);
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final visibleRects = [
          for (var index = 0; index < pills.evaluate().length; index++)
            if (painted(pills.at(index))) tester.getRect(pills.at(index)),
        ];
        expect(visibleRects, isNotEmpty);
        // Only the outgoing pinned pill may translate above pinnedTop while
        // being smoothly pushed up by the incoming section pill.
        expect(
          visibleRects.skip(1).map((rect) => rect.top),
          everyElement(greaterThanOrEqualTo(pinnedTop - 0.5)),
        );
        for (var i = 0; i + 1 < visibleRects.length; i++) {
          expect(
            visibleRects[i].bottom,
            lessThanOrEqualTo(visibleRects[i + 1].top - AppSpacing.xs + 0.5),
          );
        }
        expect(
          visibleRects.where((rect) => (rect.top - pinnedTop).abs() <= 0.1),
          hasLength(lessThanOrEqualTo(1)),
        );
      }
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));

      // Check main settings page content gap
      final mainSettingsHeader = find.byType(TopPageHeader);
      final firstMainCard = find
          .ancestor(of: find.text(i18n.tr('section_common')), matching: find.byType(Card)).first;
      final mainPageGap =
          tester.getTopLeft(firstMainCard).dy -
          tester.getRect(mainSettingsHeader).bottom;
      expect(mainPageGap, closeTo(8.0, 0.5));

      expect(find.text(i18n.tr('section_language')), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'data storage category places storage overview above embedded support actions',
    (tester) async {
      final harness = _settingsFixture();
      await tester.pumpWidget(
        harness.build(
          const SettingsTab(),
          overrides: [
            dataSupportStorageUsageServiceProvider.overrideWithValue(
              StorageUsageService(
                fileCacheGateway: _UnavailableStorageGateway(),
                libraryTracks: () => const [],
              ),
            ),
          ],
        ),
      );
      await tester.pump();

      final i18n = harness.languageProvider;
      final category = find.text(i18n.tr('section_data_storage'));
      await tester.ensureVisible(category);
      await _tapAndSettle(tester, category);

      final storage = _byKey('data-support-storage-unavailable');
      final exportBackup = _byKey('data-support-export-backup');
      final restoreBackup = _byKey('data-support-restore-backup');
      final exportDiagnostics = _byKey('data-support-export-diagnostics');
      final privacySummary = _byKey('data-support-privacy-summary');
      expect(storage, findsOneWidget);
      expect(exportBackup, findsOneWidget);
      expect(restoreBackup, findsOneWidget);
      expect(exportDiagnostics, findsOneWidget);
      expect(privacySummary, findsOneWidget);
      expect(tester.getTopLeft(storage).dy, lessThan(tester.getTopLeft(exportBackup).dy));
      final exportCard = find.ancestor(of: exportBackup, matching: find.byType(Card));
      expect(exportCard, findsOneWidget);
      final restoreCard = find.ancestor(of: restoreBackup, matching: find.byType(Card));
      expect(restoreCard, findsOneWidget);
      expect(
        tester.getTopLeft(restoreCard).dy - tester.getBottomLeft(exportCard).dy,
        closeTo(AppSpacing.xxs, 0.001),
      );
    },
  );

  testWidgets(
    'WebDAV sync only publishes to checked sources and stops when disabled',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.windows
          ? const Size(1024, 760)
          : const Size(360, 770);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final harness = _settingsFixture();
      final syncAttempts = <(Uri, String?, String?)>[];
      final uploaded = <Uri>[];
      final secrets = <String, String>{};
      // Source saves await a queue seeded by the constructor. Keep that queue
      // in the same real async zone as the file I/O used to configure sources.
      final (syncService, remoteLibrary) = (await tester.runAsync(() async {
        final temp = await createTempTestDir('webdav_sync_settings_');
        final syncService = CrossPlatformSyncService(
          webDavClientFactory: ({required baseUri, username, password}) {
            syncAttempts.add((baseUri, username, password));
            return _SettingsWebDavClient(baseUri: baseUri, onUpload: uploaded.add);
          },
        );
        final remoteLibrary = RemoteLibraryController(
          syncService: syncService,
          supportDirectoryProvider: () async => temp,
          readSecret: (key) async => secrets[key],
          writeSecret: (key, value) async {
            if (value != null) secrets[key] = value;
          },
          webDavClientFactory: ({required baseUri, username, password}) =>
              _SettingsWebDavClient(baseUri: baseUri),
        );
        await AppPreferences.init();
        await syncService.initialize();
        await remoteLibrary.initialize();
        return (syncService, remoteLibrary);
      }))!;
      await tester.pumpWidget(
        harness.build(
          const SettingsTab(),
          overrides: [
            crossPlatformSyncServiceProvider.overrideWith((_) => syncService),
            remoteLibraryControllerProvider.overrideWith((_) => remoteLibrary),
          ],
        ),
      );
      await tester.pumpAndSettle();

      final i18n = harness.languageProvider;
      final category = find.text(i18n.tr('section_data_storage'));
      await tester.ensureVisible(category);
      await tester.tap(category);
      await pumpAndSettleWithAsync(tester);
      final lanToggle = _byKey('data-support-lan-sync');
      await tester.ensureVisible(lanToggle);
      expect(tester.widget<SwitchListTile>(lanToggle).value, isFalse);
      for (final enabled in [true, false]) {
        await tester.tap(lanToggle);
        await pumpAndSettleWithAsync(tester);
        expect(tester.widget<SwitchListTile>(lanToggle).value, enabled);
        expect(remoteLibrary.lanSyncEnabled, enabled);
      }
      final toggle = _byKey('data-support-webdav-sync');
      SwitchListTile syncTile() => tester.widget<SwitchListTile>(toggle);
      await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(syncTile().value, isFalse);
      expect(syncTile().onChanged, isNull);
      late RemoteMediaSource source;
      await tester.runAsync(() async {
        source = await remoteLibrary.addOrUpdateSource(
          type: RemoteMediaSourceType.webDav,
          name: 'NAS',
          baseUrl: 'https://dav.example.test/library/',
          username: 'listener',
          secret: 'media-source-password',
        );
        await remoteLibrary.refreshSource(source.id);
        final second = await remoteLibrary.addOrUpdateSource(
          type: RemoteMediaSourceType.webDav,
          name: 'Second NAS',
          baseUrl: 'https://other.example.test/shared/',
          username: 'second-user',
          secret: 'second-source-password',
        );
        await remoteLibrary.refreshSource(second.id);
      });
      await tester.pumpAndSettle();
      expect(syncTile().onChanged, isNull);
      final permission = find.byKey(ValueKey('webdav-sync-source-${source.id}'));
      await tester.ensureVisible(permission);
      expect(tester.widget<CheckboxListTile>(permission).value, isFalse);
      await tester.tap(permission);
      await pumpAndSettleWithAsync(tester);
      expect(tester.widget<CheckboxListTile>(permission).value, isTrue);
      expect(syncAttempts, isEmpty);
      expect(syncTile().onChanged, isNotNull);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await pumpAndSettleWithAsync(tester);
      expect(syncTile().value, isTrue);
      expect(find.byType(AppDialog), findsNothing);
      expect(syncService.webDavSettings.url, isEmpty);
      expect(
        syncAttempts,
        unorderedEquals([
          (
            Uri.parse('https://dav.example.test/library/'),
            'listener',
            'media-source-password',
          ),
        ]),
      );
      final firstUpload = Uri.parse(
        'https://dav.example.test/library/.dasync/devices/noop-device.dasync',
      );
      expect(uploaded, [firstUpload]);

      await tester.tap(toggle);
      await pumpAndSettleWithAsync(tester);
      expect(syncTile().value, isFalse);
      expect(secrets.values, unorderedEquals(['media-source-password', 'second-source-password']));
      syncAttempts.clear();
      uploaded.clear();
      await tester.runAsync(() async {
        await remoteLibrary.pullRefreshAndSync(source.id);
        await remoteLibrary.syncAllConfiguredInBackground();
        await remoteLibrary.maybeAutoSyncInBackground();
      });
      expect(syncAttempts, isEmpty);
      expect(uploaded, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 30)),
    variant: kBothPlatforms,
  );

  testWidgets(
    'ASMR download preset uses a draggable Android sheet and a Windows dialog',
    (tester) async {
      final android = defaultTargetPlatform == TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = android
          ? const Size(360, 640)
          : const Size(960, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final i18n = (await _pumpSettings(tester)).languageProvider;
      final category = find.text(i18n.tr('section_asmr_download'));
      await tester.ensureVisible(category);
      await _tapAndSettle(tester, category);
      final tile = find.widgetWithText(
        ListTile,
        i18n.tr('asmr_download_preset'),
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, tile);
      expect(find.byType(AppDialog), android ? findsNothing : findsOneWidget);
      expect(
        find.byType(AppBottomSheetHeader),
        android ? findsOneWidget : findsNothing,
      );
      void expectTwoRows() {
        final chips = find.byType(FilterChip);
        expect(chips, findsNWidgets(8));
        final rects = List.generate(8, (i) => tester.getRect(chips.at(i)));
        for (var i = 0; i < 4; i++) {
          expect(rects[i].top, rects.first.top);
          expect(rects[i + 4].top, rects[4].top);
          expect(rects[i + 4].left, rects[i].left);
          expect(rects[i].width, closeTo(rects.first.width, 0.01));
          expect(rects[i].bottom, lessThanOrEqualTo(rects[i + 4].top));
          if (i > 0) expect(rects[i].left, greaterThan(rects[i - 1].right));
        }
      }

      expectTwoRows();
      final compact = find.text(i18n.tr('asmr_preset_compact'));
      await _tapAndSettle(tester, compact);
      if (android) {
        tester.view.physicalSize = const Size(320, 640);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expectTwoRows();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        tester.view.physicalSize = const Size(360, 640);
        await tester.pumpAndSettle();
        await tester.fling(
          find.byType(AppBottomSheetHeader),
          const Offset(0, 420),
          1200,
        );
        await tester.pumpAndSettle();
      } else {
        await _tapAndSettle(tester, find.text(i18n.tr('cancel')));
      }
      expect(find.byType(AppBottomSheetActions), findsNothing);
      expect(find.descendant(of: tile, matching: compact), findsNothing);
      await _tapAndSettle(tester, tile);
      await _tapAndSettle(tester, compact);
      await _tapAndSettle(tester, find.text(i18n.tr('confirm')));
      expect(find.descendant(of: tile, matching: compact), findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'ASMR download settings expose metadata and folder name choices',
    (tester) async {
      final i18n = (await _pumpSettings(tester)).languageProvider;
      final category = find.text(i18n.tr('section_asmr_download'));
      await tester.ensureVisible(category);
      await _tapAndSettle(tester, category);

      final metadataTile = find.widgetWithText(
        SwitchListTile,
        i18n.tr('asmr_download_save_metadata_setting'),
      );
      expect(metadataTile, findsOneWidget);
      expect(tester.widget<SwitchListTile>(metadataTile).value, isTrue);
      final coverTile = find.widgetWithText(SwitchListTile, i18n.tr('asmr_download_save_cover'));
      expect(coverTile, findsOneWidget);
      final coverListTile = tester.widget<SwitchListTile>(coverTile);
      expect(coverListTile.value, isTrue);
      expect(coverListTile.title, isA<Text>());
      expect(coverListTile.subtitle, isNull);

      final retryTile = find.widgetWithText(ListTile, i18n.tr('asmr_download_retry_count'));
      final threadTile = find.widgetWithText(ListTile, i18n.tr('asmr_download_thread_count'));
      expect(retryTile, findsOneWidget);
      expect(
        find.descendant(of: retryTile, matching: find.text(i18n.tr('asmr_download_retry_count'))),
        findsOneWidget,
      );
      expect(tester.widget<ListTile>(retryTile).subtitle, isNull);
      expect(threadTile, findsOneWidget);
      expect(
        find.descendant(of: threadTile, matching: find.text(i18n.tr('asmr_download_thread_count'))),
        findsOneWidget,
      );
      expect(tester.widget<ListTile>(threadTile).subtitle, isNull);
      expect(find.text(i18n.tr('asmr_download_thread_count')), findsOneWidget);

      final retryDropdown = find.descendant(
        of: retryTile,
        matching: find.byType(UnifiedDropdownButton<int>),
      );
      final threadDropdown = find.descendant(
        of: threadTile,
        matching: find.byType(UnifiedDropdownButton<int>),
      );
      expect(retryDropdown, findsOneWidget);
      expect(threadDropdown, findsOneWidget);
      expect(tester.getSize(retryDropdown).width, greaterThan(0));
      expect(
        tester.getSize(retryDropdown).width,
        greaterThan(tester.getSize(threadDropdown).width),
      );
      expect(find.text(i18n.tr('asmr_download_folder_name_setting')), findsOneWidget);
      expect(find.text(i18n.tr('asmr_download_folder_field_work_title')), findsOneWidget);
      final folderNameTile = find.widgetWithText(
        ListTile,
        i18n.tr('asmr_download_folder_name_setting'),
      );
      expect(folderNameTile, findsOneWidget);
      final folderNameTileTheme = ListTileTheme.of(tester.element(folderNameTile));
      expect(folderNameTileTheme.titleAlignment, ListTileTitleAlignment.center);
      expect(tester.widget<ListTile>(folderNameTile).subtitle, isNull);
      final folderNameTitleRect = tester.getRect(
        find.text(i18n.tr('asmr_download_folder_name_setting')),
      );
      final folderNameSubtitleRect = tester.getRect(
        find.text(i18n.tr('asmr_download_folder_field_work_title')),
      );
      expect(
        (folderNameTitleRect.top + folderNameSubtitleRect.bottom) / 2,
        closeTo(tester.getRect(folderNameTile).center.dy, 1),
      );

      final folderNameSetting = find.text(i18n.tr('asmr_download_folder_name_setting'));
      await tester.ensureVisible(folderNameSetting);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, folderNameSetting);
      expect(find.text(i18n.tr('asmr_download_folder_name_hint')), findsOneWidget);
      expect(_byKey('asmr_download_folder_name_preview'), findsOneWidget);
      final headerIcon = _byKey('asmr_download_folder_name_header_icon');
      expect(headerIcon, findsOneWidget);
      expect(tester.widget<Icon>(headerIcon).size, 22);
      expect(tester.widget<Icon>(headerIcon).icon, Icons.drive_file_rename_outline_rounded);
      expect(find.byType(CheckboxListTile), findsNWidgets(4));
      expect(find.byType(AppBottomSheetHeader), findsOneWidget);
      for (final tile in tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile),
      )) {
        expect(tile.controlAffinity, ListTileControlAffinity.leading);
        expect(tile.checkboxShape, isA<CircleBorder>());
        expect(tile.dense, isNull);
        expect(tile.visualDensity, const VisualDensity(vertical: -1));
      }
      final optionInkWells = tester.widgetList<InkWell>(
        find.descendant(of: find.byType(CheckboxListTile), matching: find.byType(InkWell)),
      );
      expect(optionInkWells, hasLength(4));
      for (final ink in optionInkWells) {
        final shape = ink.customBorder! as RoundedRectangleBorder;
        final radius = shape.borderRadius.resolve(TextDirection.ltr);
        expect(radius.topLeft, radius.topRight);
        expect(radius.topLeft, radius.bottomLeft);
        expect(radius.topLeft, radius.bottomRight);
      }

      final workTitleCheckbox = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, i18n.tr('asmr_download_folder_field_work_title')),
      );
      expect(workTitleCheckbox.value, isTrue);
      expect(workTitleCheckbox.onChanged, isNull);

      await tester.tap(
        find.widgetWithText(CheckboxListTile, i18n.tr('asmr_download_folder_field_rj_code')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, i18n.tr('asmr_download_folder_field_rj_code')),
            ).value,
        isTrue,
      );
      expect(find.text(i18n.tr('done')), findsNothing);
      expect(_byKey('asmr_download_folder_name_cancel'), findsOneWidget);
      expect(_byKey('asmr_download_folder_name_confirm'), findsOneWidget);
      await _tapAndSettle(tester, _byKey('asmr_download_folder_name_confirm'));
    },
  );

  testWidgets('setting row icons share one horizontal center', (tester) async {
    final i18n = (await _pumpSettings(tester)).languageProvider;
    final asmrCategory = find.text(i18n.tr('section_asmr_download'));
    await tester.ensureVisible(asmrCategory);
    await _tapAndSettle(tester, asmrCategory);

    _expectIconCentersAligned(tester, const [
      Icons.folder_rounded,
      Icons.rule_folder_rounded,
      Icons.description_outlined,
      Icons.drive_file_rename_outline_rounded,
    ]);

    await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));

    final updatesCategory = find.text(i18n.tr('section_updates_permissions'));
    await tester.ensureVisible(updatesCategory);
    await _tapAndSettle(tester, updatesCategory);

    _expectIconCentersAligned(tester, const [
      Icons.battery_saver_rounded,
      Icons.system_update_alt_rounded,
      Icons.update_rounded,
    ]);
  });

  testWidgets(
    'folder name drawer swipes closed without saving draft choices',
    (tester) async {
      final harness = _settingsFixture();
      final original = harness.settingsRepository.asmrDownloadFolderNameFields.toList();
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pumpAndSettle();
      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_asmr_download')));
      final entry = find.text(i18n.tr('asmr_download_folder_name_setting'));
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, entry);
      final rjCode = find.widgetWithText(
        CheckboxListTile,
        i18n.tr('asmr_download_folder_field_rj_code'),
      );
      await _tapAndSettle(tester, rjCode);
      expect(tester.widget<CheckboxListTile>(rjCode).value, isTrue);
      if (defaultTargetPlatform == TargetPlatform.windows) {
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byKey(AppBottomSheet.dialogSurfaceKey), findsOneWidget);
        expect(_byKey('app_bottom_sheet_close_button'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
      } else {
        final bounds = tester.getRect(find.byType(BottomSheet));
        await tester.dragFrom(Offset(bounds.center.dx, bounds.top + 24), Offset(0, bounds.height));
      }
      await tester.pumpAndSettle();
      expect(find.byType(AsmrDownloadFolderNameSettingsSheet), findsNothing);
      expect(harness.settingsRepository.asmrDownloadFolderNameFields, original);
      expect(entry, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'ASMR folder name reorder keeps its shape and tap identity',
    (tester) async {
      final settingsRepository = _DeferredFolderNameSettingsRepository();
      final harness = AppRuntimeWidgetTestFixture(providedSettingsRepository: settingsRepository);
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pump();

      final i18n = harness.languageProvider;
      final asmrCategory = find.text(i18n.tr('section_asmr_download'));
      await tester.ensureVisible(asmrCategory);
      await _tapAndSettle(tester, asmrCategory);
      final folderNameSetting = find.text(i18n.tr('asmr_download_folder_name_setting'));
      await tester.ensureVisible(folderNameSetting);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, folderNameSetting);

      final workTitle = i18n.tr('asmr_download_folder_field_work_title');
      final rjCode = i18n.tr('asmr_download_folder_field_rj_code');

      final workTile = find.widgetWithText(CheckboxListTile, workTitle);
      final workHandle = find.descendant(
        of: workTile,
        matching: find.byType(ReorderableDragStartListener),
      );
      final handleIcon = find.descendant(
        of: workHandle,
        matching: find.byIcon(Icons.drag_handle_rounded),
      );
      expect(
        tester.getRect(workTile).right - tester.getRect(handleIcon).right,
        greaterThanOrEqualTo(12),
      );
      final optionShape = tester.widget<CheckboxListTile>(workTile).shape;
      final drag = await tester.startGesture(
        tester.getCenter(workHandle),
        kind: defaultTargetPlatform == TargetPlatform.windows
            ? PointerDeviceKind.mouse
            : PointerDeviceKind.touch,
      );
      await drag.moveBy(const Offset(0, 120));
      await tester.pumpAndSettle();

      final dragSurface = tester.widget<Material>(
        find.ancestor(of: workTile, matching: find.byType(Material)).first,
      );
      expect(dragSurface.shape, optionShape);
      expect(dragSurface.clipBehavior, Clip.antiAlias);

      await drag.up();
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.widgetWithText(CheckboxListTile, rjCode)).dy,
        lessThan(tester.getTopLeft(find.widgetWithText(CheckboxListTile, workTitle)).dy),
        reason: 'The rendered order must update before persistence completes.',
      );

      await _tapAndSettle(tester, find.widgetWithText(CheckboxListTile, workTitle));
      expect(
        tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, workTitle)).value,
        isFalse,
      );
      expect(
        tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, rjCode)).value,
        isTrue,
      );
      expect(settingsRepository.folderNameFieldUpdates, isEmpty);

      await tester.tap(_byKey('asmr_download_folder_name_confirm'));
      await tester.pump();
      expect(settingsRepository.folderNameFieldUpdates.single, const [
        AsmrDownloadFolderNameField.rjCode,
      ]);
      settingsRepository._pendingPersistence.complete();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'ASMR folder name cancellation leaves repository state unchanged',
    (tester) async {
      final settingsRepository = _DeferredFolderNameSettingsRepository();
      final harness = AppRuntimeWidgetTestFixture(providedSettingsRepository: settingsRepository);
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build(const AsmrDownloadFolderNameSettingsSheet()));
      await tester.pumpAndSettle();

      final workTitle = harness.languageProvider.tr('asmr_download_folder_field_work_title');
      await _tapAndSettle(tester, find.widgetWithText(CheckboxListTile, workTitle));
      expect(
        tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, workTitle)).value,
        isFalse,
      );

      await _tapAndSettle(tester, _byKey('asmr_download_folder_name_cancel'));
      expect(settingsRepository.folderNameFieldUpdates, isEmpty);
      expect(settingsRepository.asmrDownloadFolderNameFields, const [
        AsmrDownloadFolderNameField.workTitle,
        AsmrDownloadFolderNameField.rjCode,
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'settings options share card surfaces and matching ink corners',
    (tester) async {
      final harness = _settingsFixture();
      await tester.pumpWidget(
        harness.build(
          const SettingsTab(),
          overrides: [
            if (defaultTargetPlatform == TargetPlatform.windows) _windowsStorage,
            lanMediaServerServiceProvider.overrideWith(
              (ref) => LanMediaServerService(
                library: harness.library,
                syncService: ref.watch(crossPlatformSyncServiceProvider),
                readSecret: (_) async => null,
                writeSecret: (_, _) async {},
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      void expectMatchingInkCorners() {
        final settingsCards = find.byType(AppSettingsCard);
        expect(settingsCards, findsWidgets);
        for (final element in settingsCards.evaluate()) {
          final settingsCard = find.byWidget(element.widget);
          final card = tester.widget<Card>(
            find.descendant(of: settingsCard, matching: find.byType(Card)).first,
          );
          expect(card.color, Theme.of(element).colorScheme.surfaceContainerLow);
          expect(card.surfaceTintColor, Colors.transparent);
          expect(card.shape, _settingsCardShape);
          final tiles = find.descendant(of: settingsCard, matching: find.byType(ListTile));
          for (final tileElement in tiles.evaluate()) {
            final tile = find.byWidget(tileElement.widget);
            final ink = tester.widget<InkWell>(
              find.descendant(of: tile, matching: find.byType(InkWell)).first,
            );
            expect(ink.customBorder, isA<RoundedRectangleBorder>());
            expect(
              (ink.customBorder! as RoundedRectangleBorder).borderRadius,
              (card.shape! as RoundedRectangleBorder).borderRadius,
              reason: 'The item highlight must follow its card corners.',
            );
            for (final entryInk in tester.widgetList<AppEntryInkWell>(
              find.ancestor(of: tile, matching: find.byType(AppEntryInkWell)),
            )) {
              expect(entryInk.borderRadius, (card.shape! as RoundedRectangleBorder).borderRadius);
            }
          }
        }
      }

      expectMatchingInkCorners();
      final i18n = harness.languageProvider;
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      for (final category in [
        'section_common',
        'section_appearance',
        'section_playback',
        'section_ai_models',
        'section_asmr_download',
        'section_data_storage',
        'section_network',
        isWindows ? 'settings_group_updates' : 'section_updates_permissions',
      ]) {
        final entry = find.text(i18n.tr(category));
        await tester.ensureVisible(entry);
        await tester.tap(entry);
        await pumpAndSettleWithAsync(tester);
        expectMatchingInkCorners();
        if (category == 'section_data_storage') {
          final cardFinder = find.descendant(
            of: _byKey('data-support-storage-usage'),
            matching: find.byType(Card),
          );
          final card = tester.widget<Card>(cardFinder);
          final context = tester.element(cardFinder);
          expect(card.color, Theme.of(context).colorScheme.surfaceContainerLow);
          expect(card.shape, _settingsCardShape);
          expect(CardTheme.of(context).color, Theme.of(context).colorScheme.surfaceContainerLow);
        }
        await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'network domain dropdown stays aligned and opens without backdrop blur',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = _settingsFixture();
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pumpAndSettle();
      final network = find.text(harness.languageProvider.tr('section_network'));
      await tester.ensureVisible(network);
      await _tapAndSettle(tester, network);

      final sharing = _byKey('lan-server-enable-switch');
      expect(tester.widget<SwitchListTile>(sharing).value, isFalse);
      expect(_byKey('lan-server-allow-edit-switch'), findsNothing);
      expect(_byKey('lan-server-allow-metadata-edit-switch'), findsNothing);
      final dropdown = find.byType(UnifiedDropdownButton<String>);
      final domain = tester.widget<UnifiedDropdownButton<String>>(dropdown).value!;
      final label = find.text(Uri.parse(domain).host);
      final x = tester.getTopLeft(find.text('DLsite')).dx;
      expect(tester.getTopLeft(find.text('Japanese ASMR')).dx, x);
      expect(tester.getTopLeft(label).dx, x);

      await _tapAndSettle(tester, label);
      expect(find.byType(AppModalBackground), findsNothing);
      expect(label, findsNWidgets(2));
      expect(tester.getTopLeft(label.last).dx, x);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'settings option rows share 64 dp height and primary icons',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = _settingsFixture();
      await tester.pumpWidget(
        harness.build(
          const SettingsTab(),
          overrides: [
            if (defaultTargetPlatform == TargetPlatform.windows) _windowsStorage,
          ],
        ),
      );
      await tester.pumpAndSettle();
      await harness.settingsRepository.setAsmrDownloadDestinationRoot(
        r'E:\音频下载\Favorite audio library\很长的作品目录名称用于验证设置行保持一致高度',
      );
      await tester.pumpAndSettle();

      void expectRows() {
        for (final element in find.byType(ListTile).evaluate()) {
          final tile = element.widget as ListTile;
          final finder = find.byWidget(tile);
          // Storage usage is an information card, rather than an option row.
          if (find
              .ancestor(
                of: finder,
                matching: _byKey('data-support-storage-usage'),
              ).evaluate()
              .isNotEmpty) {
            continue;
          }
          final title = tile.title;
          final allowsWrap = title is OverflowBar;
          final contentHeight = allowsWrap
              ? tester.getSize(find.byWidget(title)).height
              : 0.0;
          expect(
            tester.getSize(finder).height,
            contentHeight > 44 ? greaterThanOrEqualTo(64) : 64,
            reason: 'Settings row: $title',
          );
          if (tile.leading == null) continue;
          for (final icon in tester.widgetList<Icon>(
            find.descendant(of: finder, matching: find.byType(Icon)),
          )) {
            // The setting identity icon is 30 dp; arrows and controls retain
            // their own state colors. Disabled tiles dim their leading icon.
            if (icon.size == 30) {
              final cs = Theme.of(element).colorScheme;
              expect(icon.color, tile.enabled ? cs.primary : cs.onSurface.withValues(alpha: 0.38));
            }
          }
        }
      }

      expectRows();
      final i18n = harness.languageProvider;
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      for (final category in [
        'section_common',
        'section_appearance',
        'section_playback',
        'section_asmr_download',
        'section_data_storage',
        isWindows ? 'settings_group_updates' : 'section_updates_permissions',
      ]) {
        final entry = find.text(i18n.tr(category));
        await tester.ensureVisible(entry);
        await tester.tap(entry);
        await pumpAndSettleWithAsync(tester);
        expectRows();
        await _tapAndSettle(tester, find.byIcon(Icons.arrow_back_rounded));
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets('settings home shows category cards with disclosure arrows', (tester) async {
    final i18n = (await _pumpSettings(tester)).languageProvider;
    final headerCapsule = find.byType(HeaderTopCapsule);
    expect(headerCapsule, findsOneWidget);
    expect(find.byIcon(Icons.settings_rounded), findsOneWidget);
    final rootTile = find.widgetWithText(ListTile, i18n.tr('section_common'));
    final rootContext = tester.element(rootTile);
    final rootIcon = tester.widget<Icon>(
      find.descendant(of: rootTile, matching: find.byIcon(Icons.tune_rounded)),
    );
    expect(rootIcon.color, Theme.of(rootContext).colorScheme.primary);
    expect((tester.widget<ListTile>(rootTile).trailing! as Icon).icon, Icons.chevron_right_rounded);
    final rootCard = tester.widget<Card>(
      find.ancestor(of: rootTile, matching: find.byType(Card)).first,
    );
    final firstCardFinder = find.ancestor(of: rootTile, matching: find.byType(Card)).first;
    expect(
      tester.getTopLeft(firstCardFinder).dy -
          tester.getBottomLeft(headerCapsule).dy,
      closeTo(8, 0.001),
    );
    expect(rootCard.color, Theme.of(rootContext).colorScheme.surfaceContainerLow);
    expect(rootCard.shape, _settingsCardShape);
    final aboutCard = find.ancestor(
      of: find.widgetWithText(ListTile, i18n.tr('about')),
      matching: find.byType(Card),
    );
    expect(tester.widget<Card>(aboutCard.first).shape, _settingsCardShape);

    await _tapAndSettle(tester, rootTile);

    final detailTile = find.widgetWithText(ListTile, i18n.tr('startup_page'));
    final detailContext = tester.element(detailTile);
    final detailIcon = tester.widget<Icon>(
      find.descendant(of: detailTile, matching: find.byIcon(Icons.home_rounded)),
    );
    final colorScheme = Theme.of(detailContext).colorScheme;
    expect(detailIcon.color, colorScheme.primary);
    expect(
      find.ancestor(of: detailTile, matching: find.byType(Card)),
      findsOneWidget,
      reason: 'Settings secondary-page items should reuse the card style.',
    );
    final detailCard = tester.widget<Card>(
      find.ancestor(of: detailTile, matching: find.byType(Card)),
    );
    expect(detailCard.shape, _settingsCardShape);
    expect(detailCard.color, colorScheme.surfaceContainerLow);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Scaffold && widget.backgroundColor == colorScheme.surface,
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'subtitle font uses a full-width labeled field and updates the preview',
    (tester) async {
      final harness = _settingsFixture();
      await tester.pumpWidget(harness.build(const SubtitleWindowSettingsSheet()));
      await tester.pumpAndSettle();

      final field = find.byType(UnifiedDropdownButtonFormField<String>);
      final dropdown = tester.widget<UnifiedDropdownButtonFormField<String>>(field);
      expect(dropdown.expandWidth, isTrue);
      expect(dropdown.decoration.labelText, harness.languageProvider.tr('font_setting'));
      expect(dropdown.decoration.border, isNull);
      final fieldTheme = Theme.of(tester.element(field)).inputDecorationTheme;
      expect(
        (fieldTheme.border! as OutlineInputBorder).borderRadius,
        BorderRadius.circular(AppDesignTokens.of(tester.element(field)).radiusControl),
      );
      expect(
        dropdown.decoration.contentPadding,
        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      );
      final label = find.text(harness.languageProvider.tr('system_default'));
      await _tapAndSettle(tester, find.descendant(of: field, matching: label));
      expect(find.byType(AppModalBackground), findsNothing);
      final monoLabel = harness.languageProvider.tr('subtitle_font_monospace');
      await _tapAndSettle(tester, find.text(monoLabel));

      expect(find.descendant(of: field, matching: find.text(monoLabel)), findsOneWidget);
      final previewStyle = _renderedSubtitleStyle(
        tester,
        harness.languageProvider.tr('subtitle_preview_sample'),
      );
      expect(
        previewStyle.fontFamily,
        defaultTargetPlatform == TargetPlatform.windows
            ? 'Consolas'
            : 'monospace',
      );
      final container = ProviderScope.containerOf(tester.element(field), listen: false);
      final notifier = container.read(subtitleSettingsProvider.notifier);
      await notifier.flushAppearancePersistence();
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('subtitle_font_family'), 'monospace');
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'subtitle RGB input is compact, uses the field theme and updates preview',
    (tester) async {
      final harness = _settingsFixture();
      await tester.pumpWidget(harness.build(const SubtitleWindowSettingsSheet()));
      await tester.pumpAndSettle();

      final field = find.descendant(
        of: find.byType(SubtitleRgbControls).first,
        matching: find.byType(TextField),
      ).first;
      await Scrollable.ensureVisible(tester.element(field), alignment: 0.6);
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      final group = find.byType(SubtitleRgbControls).first;
      final controls = tester.widget<SubtitleRgbControls>(group);
      final slider = find.descendant(of: group, matching: find.byType(Slider)).first;
      final sliderData = tester.getSemantics(slider).getSemanticsData();
      expect(sliderData.label, '${controls.label} R');
      expect(sliderData.value, '255');
      expect(tester.getSemantics(field).getSemanticsData().label, '${controls.label} R');
      final fieldContext = tester.element(field);
      final fieldTheme = Theme.of(fieldContext).inputDecorationTheme;
      final decoration = tester.widget<InputDecorator>(
        find.descendant(of: field, matching: find.byType(InputDecorator)),
      ).decoration;
      expect(decoration.fillColor, fieldTheme.fillColor);
      expect(decoration.enabledBorder, fieldTheme.enabledBorder);
      expect(decoration.focusedBorder, fieldTheme.focusedBorder);
      expect(tester.getSize(field).width, 58);
      expect(tester.getSize(field).height, lessThan(fieldTheme.constraints!.minHeight));

      await tester.tap(field);
      await tester.enterText(field, '0');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '0');
      final previewStyle = _renderedSubtitleStyle(
        tester,
        harness.languageProvider.tr('subtitle_preview_sample'),
      );
      expect(previewStyle.color, const Color(0xFF00FFFF));
      final container = ProviderScope.containerOf(fieldContext, listen: false);
      await container.read(subtitleSettingsProvider.notifier).flushAppearancePersistence();
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('subtitle_font_color'), 'ff00ffff');
    },
    variant: kBothPlatforms,
  );

  for (final finish in ['release', 'close', 'background']) {
    testWidgets(
      'subtitle slider previews immediately and saves on $finish',
      (tester) async {
        final harness = _settingsFixture();
        final visible = ValueNotifier(true);
        addTearDown(visible.dispose);
        await tester.pumpWidget(
          harness.build(
            ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, show, _) => show
                  ? const SubtitleWindowSettingsSheet()
                  : const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SubtitleWindowSettingsSheet)),
          listen: false,
        );
        final notifier = container.read(subtitleSettingsProvider.notifier);
        final preferences = await SharedPreferences.getInstance();
        final slider = find.byType(Slider).first;
        final gesture = await tester.startGesture(tester.getCenter(slider));
        await gesture.moveBy(const Offset(100, 0));
        await tester.pump();
        final fontSize = container.read(subtitleSettingsProvider).fontSize;
        expect(fontSize, isNot(16));
        final previewStyle = _renderedSubtitleStyle(
          tester,
          harness.languageProvider.tr('subtitle_preview_sample'),
        );
        expect(previewStyle.fontSize, fontSize);
        expect(preferences.getString('subtitle_font_size'), isNull);

        switch (finish) {
          case 'release': await gesture.up();
          case 'close': visible.value = false;
            await tester.pump();
            await gesture.up();
          case 'background':
            tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
            await tester.pump();
            await gesture.up();
            tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        await notifier.flushAppearancePersistence();
        expect(preferences.getString('subtitle_font_size'), fontSize.toString());
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets(
    'subtitle preview fits a short card with large text',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Center(
              child: SizedBox(
                width: 220,
                child: SubtitleWindowPreviewCard(
                  settings: SubtitleSettingsState(fontSize: 32),
                  height: 136,
                  maxHeight: 136,
                  title: 'Live preview',
                  sampleText: 'A long subtitle in a small window',
                  animateChanges: false,
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(SubtitleWindowPreviewCard)).height, 136);
    },
    variant: kBothPlatforms,
  );

  testWidgets('subtitle window preview omits the explanatory hint', (tester) async {
    setTestViewport(tester, const Size(1280, 800));
    final i18n = (await _pumpSettings(tester)).languageProvider;
    await _openSubtitleSettings(tester, i18n);

    expect(find.text(i18n.tr('subtitle_window_preview')), findsOneWidget);
    expect(
      find.widgetWithText(AppBottomSheetHeader, i18n.tr('subtitle_window_settings')),
      findsOneWidget,
    );
    expect(find.text(i18n.tr('font_color')), findsOneWidget);
    expect(i18n.tr('font_color'), '文字颜色');
    expect(
      tester.getSize(_byKey('subtitle_window_preview_card')).height,
      greaterThanOrEqualTo(136),
    );
    final previewStyle = _renderedSubtitleStyle(tester, i18n.tr('subtitle_preview_sample'));
    expect(previewStyle.color, Colors.white);
    expect(previewStyle.fontWeight, FontWeight.normal);
    final previewSurface = find.descendant(
      of: _byKey('subtitle_window_visual_surface'),
      matching: find.byType(DecoratedBox),
    );
    final previewDecoration =
        tester.widget<DecoratedBox>(previewSurface).decoration as BoxDecoration;
    final previewRadius = previewDecoration.borderRadius! as BorderRadius;
    expect(previewRadius.topLeft.x, closeTo(14.4, 0.001));
    expect((previewDecoration.border! as Border).top.color, const Color(0x40FFFFFF));
    expect((previewDecoration.border! as Border).top.width, 2);
    expect(find.text('下方继续滚动调节参数，这里会固定位置并同步刷新。'), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SubtitleWindowSettingsSheet)),
      listen: false,
    );
    container.read(subtitleSettingsProvider.notifier).setFontSize(32);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(_byKey('subtitle_window_preview_card')).height,
      greaterThanOrEqualTo(136),
    );
  });

  testWidgets('controls remain painted around the floating preview after scrolling', (
    tester,
  ) async {
    final capture = GlobalKey();
    const red = Color(0xFFFF0000);
    const blue = Color(0xFF0000FF);
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: capture,
          child: SettingsPreviewPanel(
            previewBuilder: (_, _) => const ColoredBox(color: blue),
            controls: const SizedBox(
              width: double.infinity,
              height: 1400,
              child: ColoredBox(color: red),
            ),
          ),
        ),
      ),
    );
    final preview = find.byWidgetPredicate(
      (widget) => widget is ColoredBox && widget.color == blue,
    );
    final rect = tester.getRect(preview);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    for (final offset in [500.0, 250.0]) {
      scroll.position.jumpTo(offset);
      await tester.pumpAndSettle();
      expect(tester.getRect(preview), rect);
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(capture));
      final image = boundary.toImageSync();
      try {
        final bytes = (await tester.runAsync(image.toByteData))!;
        int pixel(double x) =>
            bytes.getUint32((rect.center.dy.floor() * image.width + x.floor()) * 4);
        expect(pixel(rect.left - 4), 0xFF0000FF);
        expect(pixel(rect.center.dx), 0x0000FFFF);
        expect(pixel(rect.right + 4), 0xFF0000FF);
      } finally {
        image.dispose();
      }
    }
  });

  testWidgets(
    'Windows subtitle preview stays with the header while settings scroll',
    (tester) async {
      setTestViewport(tester, const Size(1280, 800));
      final harness = _settingsFixture();
      final i18n = harness.languageProvider;
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pumpAndSettle();
      await _openSubtitleSettings(tester, i18n);

      final header = find.byType(AppBottomSheetHeader);
      final preview = _byKey('subtitle_window_preview_card');
      final scrollView = find.ancestor(
        of: find.text(i18n.tr('border_depth')),
        matching: find.byType(SingleChildScrollView),
      );
      final headerRect = tester.getRect(header);
      final previewRect = tester.getRect(preview);
      expect(tester.getRect(scrollView).top, lessThan(previewRect.top));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(scrollView),
          scrollDelta: const Offset(0, 1000),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(i18n.tr('border_depth')).hitTestable(), findsOneWidget);
      expect(tester.getRect(header), headerRect);
      expect(tester.getRect(preview), previewRect);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows minimum window keeps compact subtitle preview pinned while controls scroll',
    (tester) async {
      setTestViewport(tester, const Size(960, 600));
      final harness = _settingsFixture();
      final i18n = harness.languageProvider;
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pumpAndSettle();
      await _openSubtitleSettings(tester, i18n);

      final header = find.byType(AppBottomSheetHeader);
      final preview = _byKey('subtitle_window_preview_card');
      final scrollView = find.ancestor(
        of: find.text(i18n.tr('border_depth')),
        matching: find.byType(SingleChildScrollView),
      );
      final headerRect = tester.getRect(header);
      final previewRect = tester.getRect(preview);
      expect(tester.getRect(scrollView).top, lessThan(previewRect.top));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(scrollView),
          scrollDelta: const Offset(0, 1000),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(i18n.tr('border_depth')).hitTestable(), findsOneWidget);
      expect(tester.getRect(header), headerRect);
      expect(tester.getRect(preview), previewRect);
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  testWidgets('subtitle preview fallback text stays white in both themes', (tester) async {
    for (final theme in <ThemeData>[ThemeData.light(), ThemeData.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: SubtitleWindowVisual(
                settings: SubtitleSettingsState(),
                text: 'Theme independent subtitle',
                maxTextWidth: 260,
              ),
            ),
          ),
        ),
      );

      final style = _renderedSubtitleStyle(tester, 'Theme independent subtitle');
      expect(style.color, Colors.white);
      expect(style.fontWeight, FontWeight.normal);
    }
  });

  testWidgets('settings bottom gap matches the shared mobile overlay inset', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const overlayInset = 96.0;

    final harness = _settingsFixture();
    await tester.pumpWidget(
      harness.build(const MobileOverlayInset(bottomInset: overlayInset, child: SettingsTab())),
    );
    await tester.pumpAndSettle();

    final aboutTile = find.widgetWithText(ListTile, harness.languageProvider.tr('about'));
    await tester.scrollUntilVisible(aboutTile, 240, scrollable: find.byType(Scrollable).first);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -1000));
    await tester.pumpAndSettle();

    final viewportBottom = tester.getBottomLeft(find.byType(Scaffold).first).dy;
    final lastTileBottom = tester.getBottomLeft(aboutTile).dy;
    expect(viewportBottom - lastTileBottom, greaterThanOrEqualTo(overlayInset));
  });

  testWidgets('settings titles and choices wrap on narrow screens', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final i18n = (await _pumpSettings(tester)).languageProvider;
    await _tapAndSettle(tester, find.text(i18n.tr('section_common')));

    final startupTileFinder = find.widgetWithText(ListTile, i18n.tr('startup_page'));
    final title = tester.widget<Text>(
      find.descendant(of: startupTileFinder, matching: find.text(i18n.tr('startup_page'))),
    );
    expect(title.softWrap, isTrue);
    expect(title.overflow, TextOverflow.ellipsis);
    expect(tester.getSize(startupTileFinder).height, greaterThan(58));

    final dropdownFinder = find.byType(UnifiedDropdownButton<StartupPage>);
    final dropdown = tester.widget<UnifiedDropdownButton<StartupPage>>(dropdownFinder);
    expect(dropdown.multilineItems, isTrue);
    expect(dropdown.alignment, Alignment.centerRight);

    final optionText = dropdown.items.first.child as Text;
    expect(optionText.maxLines, isNull);
    expect(optionText.softWrap, isTrue);
    expect(optionText.overflow, TextOverflow.visible);
    expect(optionText.textAlign, TextAlign.right);
  });

  for (final (width, scale, wraps) in [
    (1280.0, 1.0, false),
    (320.0, 1.0, true),
    (320.0, 3.0, true),
  ]) {
    testWidgets(
      'Japanese interface language option fits the available width ($width, $scale)',
      (tester) async {
        final size = Size(width, 800);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final harness = _settingsFixture();
        final i18n = harness.languageProvider;
        await i18n.setLanguage(AppLanguage.ja);
        await tester.pumpWidget(harness.build(const SettingsTab()));
        await tester.pumpAndSettle();
        await _tapAndSettle(tester, find.text(i18n.tr('section_common')));

        final dropdown = find.byType(UnifiedDropdownButton<AppLanguagePreference>);
        final stacked = width <= 320 || scale >= 1.25;
        void expectDropdownLayout(Finder label, Finder trigger) {
          final labelRect = tester.getRect(label);
          final triggerRect = tester.getRect(trigger);
          if (stacked) {
            expect(labelRect.bottom, lessThanOrEqualTo(triggerRect.top + 1.0));
          } else {
            expect(labelRect.right, lessThan(triggerRect.left));
            expect(labelRect.center.dy, closeTo(triggerRect.center.dy, 0.5));
          }
        }

        int lineCount(Finder text) {
          final paragraph = tester.renderObject<RenderParagraph>(text);
          return paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: paragraph.text.toPlainText().length),
              ).map((box) => box.top).toSet().length;
        }

        final interfaceLabel = find.text(i18n.tr('interface_language'));
        expectDropdownLayout(interfaceLabel, dropdown);
        if (scale == 1) {
          expect(lineCount(interfaceLabel), 1);
          final selectedLanguage = find.descendant(
            of: dropdown,
            matching: find.text(i18n.languageName(AppLanguage.ja)),
          );
          expect(lineCount(selectedLanguage), 1);
        }

        for (final labelKey in [
          'dlsite_metadata_language',
          'asmr_page_language',
        ]) {
          final title = i18n.tr(labelKey);
          final tile = find.widgetWithText(ListTile, title);
          final trigger = find.descendant(
            of: tile,
            matching: find.byType(UnifiedDropdownButton<ContentLanguagePreference>),
          );
          final label = find.descendant(of: tile, matching: find.text(title));
          final choice = find.descendant(
            of: trigger,
            matching: find.text(i18n.tr('follow_interface_language')),
          );
          expectDropdownLayout(label, trigger);
          if (width > 320) {
            expect(lineCount(label), 1);
            expect(lineCount(choice), 1);
          }
        }

        final triggerBounds = tester.getRect(dropdown);
        await _tapAndSettle(tester, dropdown);

        final followSystem = i18n.tr('follow_system');
        final option = find.text(followSystem);
        if (!wraps) {
          expect(lineCount(option), 1);
        }
        expect(tester.getRect(option).right, lessThanOrEqualTo(triggerBounds.right + 1.0));
        expect(tester.takeException(), isNull);
      },
      variant: width > 320 ? kWindowsPlatform : kAndroidPlatform,
    );
  }

  testWidgets(
    'settings dropdowns remain usable across locales and large text',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final harness = _settingsFixture();
      for (final width in <double>[320, 360]) {
        await tester.binding.setSurfaceSize(Size(width, 720));
        for (final language in AppLanguage.values) {
          await harness.languageProvider.setLanguage(language);
          for (final scale in <double>[1, 2, 3]) {
            await tester.pumpWidget(
              harness.build(
                MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 720),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: const SettingsTab(),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final i18n = harness.languageProvider;
            await _tapAndSettle(tester, find.text(i18n.tr('section_common')));
            final tile = find.widgetWithText(ListTile, i18n.tr('startup_page'));
            expect(tile, findsOneWidget);
            expect(tester.getSize(tile).height, greaterThanOrEqualTo(58));
            expect(
              tester.takeException(),
              isNull,
              reason: 'width=$width language=${language.name} scale=$scale',
            );

            if (scale == 3) {
              await Scrollable.ensureVisible(tester.element(tile), alignment: 0.5);
              await tester.pumpAndSettle();
              final dropdown = find.byType(UnifiedDropdownButton<StartupPage>);
              await _tapAndSettle(tester, dropdown);
              expect(find.byType(AppModalBackground), findsNothing);
              expect(
                tester.takeException(),
                isNull,
                reason:
                    'open menu width=$width language=${language.name} '
                    'scale=$scale',
              );
              final playlistOption = find.text(i18n.tr('startup_page_playlist'));
              expect(playlistOption, findsWidgets);
              expect(tester.widget<Text>(playlistOption.last).textAlign, TextAlign.right);
              await _tapAndSettle(tester, playlistOption.last);
            }
          }
        }
      }
    },
  );

  testWidgets(
    'appearance omits the removed blur settings',
    (tester) async {
      final i18n = (await _pumpSettings(tester)).languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      expect(find.text('界面毛玻璃'), findsNothing);
      expect(find.text('播放页模糊背景'), findsNothing);
      expect(find.text(i18n.tr('subtitle_window_settings')), findsOneWidget);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'appearance applies and persists the bar glass switch immediately',
    (tester) async {
      await AppPreferences.init();
      final harness = await _pumpSettings(tester);
      final themeProvider = ProviderScope.containerOf(
        tester.element(find.byType(SettingsTab)),
        listen: false,
      ).read(themeProviderInstanceProvider);
      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));
      final toggle = _byKey('bar_glass_enabled_tile');
      final sectionTitle = _byKey('settings_section_pill_appearance_0');
      final titleBlur = find.descendant(of: sectionTitle, matching: find.byType(BackdropFilter));
      expect(titleBlur, findsNothing);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.text(i18n.tr('bar_glass_enabled')), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).subtitle, isNull);
      await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.5);
      await tester.pumpAndSettle();

      await tester.tap(toggle);
      await tester.pump();
      expect(themeProvider.barGlassEnabled, isTrue);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      expect(find.text(i18n.tr('bar_glass_enabled')), findsOneWidget);
      await tester.pumpAndSettle();
      expect(AppDesignTokens.of(tester.element(toggle)).barGlassEnabled, isTrue);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getBool('barGlassEnabled'), isTrue);
      expect(tester.widget<BackdropFilter>(titleBlur).enabled, isTrue);

      await tester.tap(toggle);
      await tester.pump();
      expect(themeProvider.barGlassEnabled, isFalse);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(find.text(i18n.tr('bar_glass_enabled')), findsOneWidget);
      await tester.pumpAndSettle();
      expect(AppDesignTokens.of(tester.element(toggle)).barGlassEnabled, isFalse);
      expect(preferences.getBool('barGlassEnabled'), isFalse);
      expect(titleBlur, findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'appearance opens modular shape slider sheet and persists per-module changes and reset',
    (tester) async {
      await AppPreferences.init();
      final harness = await _pumpSettings(tester);
      final themeProvider = ProviderScope.containerOf(
        tester.element(find.byType(SettingsTab)),
        listen: false,
      ).read(themeProviderInstanceProvider);
      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      final tile = _byKey('appearance_shape_settings_tile');
      expect(find.text(i18n.tr('appearance_shape_settings')), findsOneWidget);
      expect(themeProvider.shapeSettings, AppShapeSettings.defaults);

      await Scrollable.ensureVisible(tester.element(tile), alignment: 0.5);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, tile);

      expect(_byKey('appearance_shape_preview_card'), findsOneWidget);
      expect(_byKey('appearance_header_bar_slider'), findsOneWidget);
      final windows = defaultTargetPlatform == TargetPlatform.windows;
      final menuPreview = windows
          ? 'appearance_preview_menu_classic'
          : 'appearance_preview_menu_capsule';
      expect(
        _byKey('appearance_menu_bar_slider'),
        windows ? findsNothing : findsOneWidget,
      );
      expect(
        find.text(i18n.tr('appearance_shape_menu_bar')),
        windows ? findsNothing : findsOneWidget,
      );
      expect(_byKey('appearance_button_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_icon_button_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_badge_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_input_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_card_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_cover_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_overlay_radius_slider'), findsOneWidget);
      expect(_byKey('appearance_toast_radius_slider'), findsOneWidget);
      final preview = _byKey('appearance_shape_preview_card');
      for (final key in ['appearance_preview_track', 'play', 'search', 'queue_added_audio']) {
        expect(
          find.descendant(of: preview, matching: find.text(i18n.tr(key))),
          findsOneWidget,
        );
      }
      bool highlighted(String key) =>
          tester.widget<AnimatedContainer>(_byKey(key)).foregroundDecoration != null;
      final initialRect = tester.getRect(preview);
      final lastSlider = _byKey('appearance_toast_radius_slider');
      final scrollView = find.ancestor(
        of: lastSlider,
        matching: find.byType(SingleChildScrollView),
      );
      expect(tester.getRect(scrollView).top, lessThan(initialRect.top));
      await Scrollable.ensureVisible(tester.element(lastSlider));
      await tester.pumpAndSettle();
      expect(lastSlider.hitTestable(), findsOneWidget);
      expect(tester.getRect(preview), initialRect);

      // Switching the header must leave the menu unchanged.
      expect(_byKey('appearance_preview_header_capsule'), findsOneWidget);
      expect(_byKey(menuPreview), findsOneWidget);
      final headerSlider = tester.widget<Slider>(
        _byKey('appearance_header_bar_slider'),
      );
      expect(headerSlider.divisions, 1);
      headerSlider.onChanged!(0);
      await tester.pumpAndSettle();

      expect(themeProvider.headerBarStyle, AppBarStyle.classic);
      expect(themeProvider.menuBarStyle, AppBarStyle.capsule);
      expect(_byKey('appearance_preview_header_classic'), findsOneWidget);
      expect(highlighted('appearance_preview_header_classic'), isTrue);
      expect(highlighted(menuPreview), isFalse);
      expect(_byKey(menuPreview), findsOneWidget);

      // Adjust every remaining module slider independently.
      tester.widget<Slider>(_byKey('appearance_button_radius_slider')).onChanged!(
        1,
      );
      tester
          .widget<Slider>(_byKey('appearance_icon_button_radius_slider'))
          .onChanged!(2);
      tester.widget<Slider>(_byKey('appearance_badge_radius_slider')).onChanged!(
        0,
      );
      tester.widget<Slider>(_byKey('appearance_input_radius_slider')).onChanged!(
        3,
      );
      tester.widget<Slider>(_byKey('appearance_card_radius_slider')).onChanged!(
        0,
      );
      tester.widget<Slider>(_byKey('appearance_cover_radius_slider')).onChanged!(
        3,
      );
      tester
          .widget<Slider>(_byKey('appearance_overlay_radius_slider'))
          .onChanged!(1);
      tester.widget<Slider>(_byKey('appearance_toast_radius_slider')).onChanged!(
        2,
      );
      await tester.pumpAndSettle();

      expect(themeProvider.buttonRadiusLevel, 1);
      expect(themeProvider.iconButtonRadiusLevel, 2);
      expect(themeProvider.badgeRadiusLevel, 0);
      expect(themeProvider.inputRadiusLevel, 3);
      expect(themeProvider.cardRadiusLevel, 0);
      expect(themeProvider.coverRadiusLevel, 3);
      expect(themeProvider.overlayRadiusLevel, 1);
      expect(themeProvider.toastRadiusLevel, 2);
      expect(highlighted('appearance_preview_toast'), isTrue);
      expect(highlighted('appearance_preview_header_classic'), isFalse);

      BorderRadius? previewRadius(String key) =>
          (tester.widget<AnimatedContainer>(_byKey(key)).decoration
                  as BoxDecoration?)
              ?.borderRadius
              as BorderRadius?;
      expect(
        previewRadius('appearance_preview_button'),
        BorderRadius.circular(6.0),
      );
      expect(
        previewRadius('appearance_preview_icon_button'),
        BorderRadius.circular(9.5),
      );
      expect(
        previewRadius('appearance_preview_badge'),
        BorderRadius.circular(2.0),
      );
      expect(
        previewRadius('appearance_preview_input'),
        BorderRadius.circular(11.0),
      );
      expect(
        previewRadius('appearance_preview_work_card'),
        BorderRadius.circular(4.0),
      );
      expect(
        previewRadius('appearance_preview_cover'),
        BorderRadius.circular(11.0),
      );
      expect(
        previewRadius('appearance_preview_toast'),
        BorderRadius.circular(8.0),
      );
      expect(
        previewRadius('appearance_shape_preview_card'),
        BorderRadius.circular(11.0),
      );

      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString('headerBarStyle'), 'classic');
      expect(preferences.getInt('buttonRadiusLevel'), 1);
      expect(preferences.getInt('iconButtonRadiusLevel'), 2);
      expect(preferences.getInt('badgeRadiusLevel'), 0);
      expect(preferences.getInt('inputRadiusLevel'), 3);
      expect(preferences.getInt('cardRadiusLevel'), 0);
      expect(preferences.getInt('coverRadiusLevel'), 3);
      expect(preferences.getInt('overlayRadiusLevel'), 1);
      expect(preferences.getInt('toastRadiusLevel'), 2);

      // Apply preset and then reset back to defaults.
      final preset = _byKey('appearance_shape_preset_classic_soft');
      await Scrollable.ensureVisible(tester.element(preset), alignment: 1);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, preset);
      expect(
        themeProvider.shapeSettings,
        windows
            ? AppShapeSettings.classicSoft.copyWith(menuBarStyle: AppBarStyle.capsule)
            : AppShapeSettings.classicSoft,
      );
      expect(_byKey('appearance_preview_menu_classic'), findsOneWidget);
      if (windows) expect(preferences.containsKey('menuBarStyle'), isFalse);
      expect(highlighted('appearance_preview_toast'), isFalse);

      await _tapAndSettle(tester, _byKey('appearance_shape_reset_button'));
      expect(_byKey(menuPreview), findsOneWidget);
      if (windows) expect(preferences.containsKey('menuBarStyle'), isFalse);
      expect(themeProvider.shapeSettings, AppShapeSettings.defaults);
    },
    variant: kBothPlatforms,
  );

  testWidgets('appearance offers the 1200px cover resolution', (tester) async {
    final harness = await _pumpSettings(tester);

    final i18n = harness.languageProvider;
    await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

    final title = find.text(i18n.tr('cover_image_resolution'));
    await Scrollable.ensureVisible(tester.element(title), alignment: 0.5);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, find.byType(UnifiedDropdownButton<CoverImageResolution>));

    expect(find.text('300px'), findsWidgets);
    expect(find.text('600px'), findsWidgets);
    expect(find.text('900px'), findsWidgets);
    expect(find.text('1200px'), findsOneWidget);
    expect(find.text('原画'), findsOneWidget);

    await _tapAndSettle(tester, find.text('1200px'));
    expect(harness.settingsRepository.coverImageResolution, CoverImageResolution.ultraHigh);
  });

  testWidgets('page display switches the local work name', (tester) async {
    final harness = await _pumpSettings(tester);

    await _tapAndSettle(tester, find.text(harness.languageProvider.tr('section_common')));
    final title = find.text(harness.languageProvider.tr('work_name_display'));
    await Scrollable.ensureVisible(tester.element(title), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(harness.settings.workNameDisplay, WorkNameDisplay.workTitle);

    await _tapAndSettle(tester, find.byType(UnifiedDropdownButton<WorkNameDisplay>));
    expect(find.text(harness.languageProvider.tr('work_name_display_folderName')), findsOneWidget);
    await tester.tap(find.text(harness.languageProvider.tr('work_name_display_folderName')));
    await tester.pumpAndSettle();
    expect(harness.settings.workNameDisplay, WorkNameDisplay.folderName);
  });

  testWidgets(
    'appearance omits the cover display mode setting',
    (tester) async {
      final i18n = (await _pumpSettings(tester)).languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      final title = find.text(i18n.tr('cover_image_resolution'));
      await Scrollable.ensureVisible(tester.element(title), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(find.byType(UnifiedDropdownButton<CoverImageResolution>), findsOneWidget);
      expect(find.text('封面图片显示'), findsNothing);
      expect(find.byIcon(Icons.aspect_ratio_rounded), findsNothing);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'appearance switches work library display mode between list and grid',
    (tester) async {
      final harness = await _pumpSettings(tester);

      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      final tile = _byKey('work_library_display_mode_tile');
      await Scrollable.ensureVisible(tester.element(tile), alignment: 0.5);
      await tester.pumpAndSettle();

      expect(harness.settings.workLibraryDisplayMode, WorkLibraryDisplayMode.list);
      expect(find.text(i18n.tr('work_library_display_mode_list')), findsOneWidget);

      await _tapAndSettle(tester, find.byType(UnifiedDropdownButton<WorkLibraryDisplayMode>));
      await _tapAndSettle(tester, find.text(i18n.tr('work_library_display_mode_grid')));

      expect(harness.settings.workLibraryDisplayMode, WorkLibraryDisplayMode.grid);
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'appearance toggles the audio waveform progress bar',
    (tester) async {
      final harness = await _pumpSettings(tester);
      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));
      final toggle = _byKey('audio_waveform_switch');
      await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(find.text(i18n.tr('audio_waveform_progress')), findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await _tapAndSettle(tester, toggle);
      expect(harness.settingsRepository.audioWaveformEnabled, isTrue);
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    },
    variant: kBothPlatforms,
  );

  testWidgets('appearance toggles own cover preference', (tester) async {
    final harness = await _pumpSettings(tester);

    final i18n = harness.languageProvider;
    await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

    final toggle = _byKey('prefer_embedded_cover_switch');
    await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(harness.settingsRepository.preferEmbeddedCover, isFalse);
    final initialCoverGeneration = harness.runtimeGraph.library.coverArtworkCacheService.generation;

    await _tapAndSettle(tester, toggle);

    expect(harness.settingsRepository.preferEmbeddedCover, isTrue);
    expect(
      harness.runtimeGraph.library.coverArtworkCacheService.generation,
      initialCoverGeneration + 1,
    );
  });

  testWidgets('appearance exposes only app-wide theme color selection', (tester) async {
    await AppPreferences.init();
    final harness = await _pumpSettings(tester);
    final themeProvider = ProviderScope.containerOf(
      tester.element(find.byType(SettingsTab)),
      listen: false,
    ).read(themeProviderInstanceProvider);

    final i18n = harness.languageProvider;
    await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

    expect(_byKey('app_theme_color_tile'), findsOneWidget);
    expect(_byKey('asmr_theme_color_tile'), findsNothing);
    expect(find.text('在线作品库独立配色'), findsNothing);

    await _tapAndSettle(tester, _byKey('app_theme_color_tile'));
    expect(_byKey('theme_color_grid'), findsOneWidget);
    expect(_byKey('theme_color_dialog'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(
      tester.getCenter(_byKey('theme_color_dialog')),
      tester.getCenter(find.byType(MaterialApp)),
    );
    expect(
      find.descendant(of: _byKey('theme_color_grid'), matching: find.byType(InkWell)),
      findsNWidgets(16),
    );
    final tealChoice = _byKey('theme_color_teal');
    final tealSwatch = tester.widget<AnimatedContainer>(
      find.descendant(of: tealChoice, matching: find.byType(AnimatedContainer)),
    );
    expect(
      (tealSwatch.decoration! as BoxDecoration).color,
      ThemeAccentPreset.teal.colorScheme(Brightness.light).primary,
    );
    await _tapAndSettle(tester, tealChoice);
    expect(themeProvider.appThemeColor, ThemeAccentPreset.teal);
    final appIndicator = tester.widget<Container>(_byKey('app_theme_color_indicator'));
    expect(
      (appIndicator.decoration! as BoxDecoration).color,
      themeProvider.lightTheme.colorScheme.primary,
    );

    expect(_byKey('app_theme_color_tile'), findsOneWidget);
    expect(_byKey('asmr_theme_color_tile'), findsNothing);
    final appThemeColorTile = _byKey('app_theme_color_tile');
    await tester.ensureVisible(appThemeColorTile);
    expect(tester.getSize(appThemeColorTile).height, 64);
  });

  testWidgets(
    'appearance theme color dialog supports custom HSL color and system accent',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await AppPreferences.init();
      final themeProvider = ThemeProvider();
      themeProvider.setSystemAccentColor(const Color(0xFF1E88E5));
      final harness = _settingsFixture();
      await harness.languageProvider.setLanguage(AppLanguage.en);
      await tester.pumpWidget(harness.build(const SettingsTab(), themeProvider: themeProvider));
      await tester.pump();

      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      await _tapAndSettle(tester, _byKey('app_theme_color_tile'));

      expect(_byKey('theme_color_system_option'), findsOneWidget);
      await _tapAndSettle(tester, _byKey('theme_color_system_option'));
      expect(themeProvider.useSystemAccentColor, isTrue);

      await _tapAndSettle(tester, _byKey('app_theme_color_tile'));
      await _tapAndSettle(tester, _byKey('theme_color_custom_toggle'));
      expect(_byKey('theme_color_custom_editor'), findsOneWidget);
      expect(find.text('Saturation'), findsOneWidget);
      expect(find.text('Lightness'), findsOneWidget);
      final apply = _byKey('theme_color_custom_apply');
      await tester.ensureVisible(apply);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, apply);
      expect(themeProvider.customThemeColor, isNotNull);
      expect(themeProvider.useSystemAccentColor, isFalse);
    },
  );

  testWidgets('appearance reports a failed theme preference write', (tester) async {
    await AppPreferences.init();
    final harness = AppRuntimeWidgetTestFixture();
    final themeProvider = ThemeProvider(preferenceWriter: (_, _) async => false);
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.build(const SettingsTab(), themeProvider: themeProvider));
    await tester.pump();

    final i18n = harness.languageProvider;
    await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));
    await _tapAndSettle(tester, _byKey('app_theme_color_tile'));
    final targetPreset = ThemeAccentPreset.values.firstWhere(
      (preset) => preset != themeProvider.appThemeColor,
    );
    await tester.tap(find.byKey(ValueKey('theme_color_${targetPreset.name}')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(_byKey('theme_color_dialog'), findsNothing);
    expect(themeProvider.appThemeColor, isNot(targetPreset));
    expect(find.textContaining(i18n.tr('operation_failed_retry')), findsOneWidget);
  });

  testWidgets(
    'pure black theme switch is hidden in light appearance and visible in dark appearance',
    (tester) async {
      final harness = await _pumpSettings(tester);
      final themeProvider = ProviderScope.containerOf(
        tester.element(find.byType(SettingsTab)),
        listen: false,
      ).read(themeProviderInstanceProvider);

      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      // 1. In default light appearance, the switch is not shown
      expect(_byKey('pure_black_theme_tile'), findsNothing);

      // 2. Switch to dark appearance
      await themeProvider.setThemeMode(ThemeMode.dark);
      await tester.pumpAndSettle();

      final pureBlackSwitch = _byKey('pure_black_theme_tile');
      expect(pureBlackSwitch, findsOneWidget);
      expect(find.text(i18n.tr('black_theme')), findsOneWidget);
      expect(themeProvider.pureBlackTheme, isFalse);

      await Scrollable.ensureVisible(tester.element(pureBlackSwitch), alignment: 0.5);
      await tester.pumpAndSettle();

      await _tapAndSettle(tester, pureBlackSwitch);

      expect(themeProvider.pureBlackTheme, isTrue);

      await _tapAndSettle(tester, pureBlackSwitch);

      expect(themeProvider.pureBlackTheme, isFalse);

      // 3. Switch back to light appearance, the switch is hidden again
      await themeProvider.setThemeMode(ThemeMode.light);
      await tester.pumpAndSettle();

      expect(_byKey('pure_black_theme_tile'), findsNothing);
    },
  );

  testWidgets(
    'playback settings right-align the trailing dropdowns',
    (tester) async {
      final i18n = (await _pumpSettings(tester)).languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_playback')));

      expect(find.text('多线程播放'), findsNothing);
      final keys = [
        if (defaultTargetPlatform == TargetPlatform.android)
          'sleep_mode_auto_trigger',
        'audio_device_disconnect_behavior',
        if (defaultTargetPlatform == TargetPlatform.android) ...[
          'audio_focus_strategy',
          'transient_audio_focus_loss_behavior',
          'interruption_resume_behavior',
        ],
      ];
      if (defaultTargetPlatform == TargetPlatform.windows) {
        expect(find.text(i18n.tr('interruption_resume_behavior')), findsNothing);
      }
      for (final key in keys) {
        final tile = find.widgetWithText(ListTile, i18n.tr(key));
        await tester.scrollUntilVisible(tile, 200);
        final dropdown = tester.widget<UnifiedDropdownButton<dynamic>>(
          find.descendant(
            of: tile,
            matching: find.byWidgetPredicate((widget) => widget is UnifiedDropdownButton<dynamic>),
          ),
        );
        expect(dropdown.alignment, Alignment.centerRight, reason: key);
        for (final item in dropdown.items) {
          expect((item.child as Text).textAlign, TextAlign.right, reason: key);
        }
      }
    },
    variant: kBothPlatforms,
  );

  testWidgets('playback setting reports a rejected save', (tester) async {
    final harness = AppRuntimeWidgetTestFixture(
      providedSettingsRepository: _RejectedSettingsRepository(),
    );
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.build(const SettingsTab()));
    await tester.pump();
    await _tapAndSettle(tester, find.text(harness.languageProvider.tr('section_playback')));
    final toggle = _byKey('allow_video_playback_switch');
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.widget<SwitchListTile>(toggle).value, true);
    expect(
      find.textContaining(harness.languageProvider.tr('operation_failed_retry')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('playback policy retries a native failure from feedback', (tester) async {
    final harness = _settingsFixture();
    var attempts = 0;
    mockMethodChannel(nativePlaybackChannel, (call) async {
      if (call.method != 'setPlaybackBehavior') return {'ok': true};
      attempts++;
      return attempts == 1
          ? {'ok': false, 'error': 'Policy unavailable'}
          : {'ok': true};
    });
    final i18n = harness.languageProvider;
    await tester.pumpWidget(harness.build(const SettingsTab()));
    await _tapAndSettle(tester, find.text(i18n.tr('section_playback')));
    final dropdown = find.byType(UnifiedDropdownButton<AudioDeviceDisconnectBehavior>);
    await tester.scrollUntilVisible(dropdown, 200);
    await tester.pumpAndSettle();
    tester.widget<UnifiedDropdownButton<AudioDeviceDisconnectBehavior>>(dropdown)
        .onChanged!(AudioDeviceDisconnectBehavior.continuePlayback);
    final retry = find.text(i18n.tr('retry'));
    await pumpUntilFound(tester, retry);
    expect(attempts, 1);
    await _tapAndSettle(tester, retry);
    expect(attempts, 2);
    expect(harness.settingsRepository.audioDeviceDisconnectBehavior,
        AudioDeviceDisconnectBehavior.continuePlayback);
  }, variant: kAndroidPlatform);

  testWidgets(
    'folder naming saves once and finishes safely after swipe dismissal',
    (tester) async {
      final repository = _DeferredFolderNameSettingsRepository();
      final fixture = AppRuntimeWidgetTestFixture(providedSettingsRepository: repository);
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.build(const SettingsTab()));
      await tester.pumpAndSettle();
      final i18n = fixture.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_asmr_download')));
      final folderNameSetting = find.text(
        i18n.tr('asmr_download_folder_name_setting'),
      );
      await tester.ensureVisible(folderNameSetting);
      await tester.pumpAndSettle();
      await _tapAndSettle(tester, folderNameSetting);
      final sheet = find.byType(BottomSheet);
      expect(tester.widget<BottomSheet>(sheet).enableDrag, isTrue);
      expect(tester.widget<BottomSheet>(sheet).showDragHandle, isTrue);
      final sheetBounds = tester.getRect(sheet);
      final confirm = _byKey('asmr_download_folder_name_confirm');
      final save = tester.widget<AppPrimaryButton>(confirm).onPressed!;
      save();
      save();
      await tester.pump();
      expect(repository.folderNameFieldUpdates, hasLength(1));
      expect(tester.widget<AppPrimaryButton>(confirm).onPressed, isNull);
      expect(
        tester
            .widget<AppSecondaryButton>(_byKey('asmr_download_folder_name_cancel')).onPressed,
        isNull,
      );
      await tester.dragFrom(
        Offset(sheetBounds.center.dx, sheetBounds.top + 24),
        const Offset(0, 500),
      );
      await tester.pumpAndSettle();
      expect(confirm, findsNothing);
      repository._pendingPersistence.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AsmrDownloadFolderNameSettingsSheet), findsNothing);
      expect(find.text(i18n.tr('asmr_download_folder_name_setting')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'folder name selection restores repository state after save failure',
    (tester) async {
      final harness = AppRuntimeWidgetTestFixture(
        providedSettingsRepository: _RejectedSettingsRepository(),
      );
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build(const AsmrDownloadFolderNameSettingsSheet()));
      await tester.pumpAndSettle();
      final workTitle = find.widgetWithText(
        CheckboxListTile,
        harness.languageProvider.tr('asmr_download_folder_field_work_title'),
      );
      expect(tester.widget<CheckboxListTile>(workTitle).value, true);
      await _tapAndSettle(tester, workTitle);
      expect(tester.widget<CheckboxListTile>(workTitle).value, false);

      await tester.tap(_byKey('asmr_download_folder_name_confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.widget<CheckboxListTile>(workTitle).value, true);
      expect(
        find.textContaining(harness.languageProvider.tr('operation_failed_retry')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('update tile reflects checking and download progress', (tester) async {
    final harness = await _pumpSettings(tester);

    final i18n = harness.languageProvider;
    final updatesCategory = find.text(i18n.tr('section_updates_permissions'));
    await tester.ensureVisible(updatesCategory);
    await tester.pumpAndSettle();
    await _tapAndSettle(tester, updatesCategory);

    final checkingCompleter = Completer<void>();
    final checking = harness.uiOperationService.run<void>(
      scope: UiOperationScope.settingsUpdate,
      labelKey: 'checking_updates',
      task: (_) => checkingCompleter.future,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(i18n.tr('checking_updates')), findsOneWidget);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, i18n.tr('check_updates'))).onTap,
      isNull,
    );
    checkingCompleter.complete();
    await checking;
    await tester.pump();

    final downloadCompleter = Completer<void>();
    final download = harness.uiOperationService.run<void>(
      scope: UiOperationScope.settingsUpdate,
      labelKey: 'downloading_update',
      task: (progress) {
        progress.report(0.42);
        return downloadCompleter.future;
      },
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text(i18n.tr('downloading_update', {'percent': '42'})), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(progress.value, 0.42);
    downloadCompleter.complete();
    await download;
    await tester.pump();
  });

  testWidgets(
    'Windows settings back button and dropdowns highlight on hover',
    (tester) async {
      final i18n = (await _pumpSettings(tester)).languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_common')));

      final backButtonFinder = find.descendant(
        of: find.byType(TopPageHeader),
        matching: find.byType(IconButton),
      );
      expect(backButtonFinder, findsOneWidget);
      expect(tester.widget<IconButton>(backButtonFinder).color, isNull);

      final backIconFinder = find.byIcon(Icons.arrow_back_rounded);
      final backTheme = Theme.of(tester.element(backIconFinder));
      final backInk = tester.widget<InkWell>(
        find.descendant(of: backButtonFinder, matching: find.byType(InkWell)),
      );
      expect(backInk.customBorder, isA<CircleBorder>());
      expect(backInk.overlayColor!.resolve({WidgetState.hovered})!.a, greaterThan(0));

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(backButtonFinder));
      await tester.pumpAndSettle();
      expect(IconTheme.of(tester.element(backIconFinder)).color, backTheme.colorScheme.primary);

      final firstDropdown = find
          .byWidgetPredicate((widget) => widget is UnifiedDropdownButton).first;
      final arrowFinder = find.descendant(
        of: firstDropdown,
        matching: find.byIcon(Icons.arrow_drop_down_rounded),
      );
      final restArrow = IconTheme.of(tester.element(arrowFinder)).color;
      final surface = find.descendant(of: firstDropdown, matching: find.byType(DecoratedBox)).first;
      Color? fill() => (tester.widget<DecoratedBox>(surface).decoration as BoxDecoration).color;
      final restFill = fill();
      await mouse.moveTo(tester.getCenter(firstDropdown));
      await tester.pumpAndSettle();
      expect(fill(), isNot(restFill));
      expect(IconTheme.of(tester.element(arrowFinder)).color, restArrow);
      await mouse.removePointer();
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'sticky section title pushes upward cleanly when the next section approaches',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(600, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = _settingsFixture();
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pumpAndSettle();

      final i18n = harness.languageProvider;
      await _tapAndSettle(tester, find.text(i18n.tr('section_appearance')));

      final firstPill = _byKey('settings_section_pill_appearance_0');
      final secondPill = _byKey('settings_section_pill_appearance_1');
      final secondSlot = _byKey('settings_section_slot_appearance_1');
      final categoryList = find.byType(ListView).last;
      final controller = tester.widget<ListView>(categoryList).controller!;
      final pinnedTop = tester.getTopLeft(firstPill).dy;
      final pillHeight = tester.getSize(firstPill).height;

      // Scroll so the second section enters the pinned pill's height + gap zone.
      final slotTop = tester.getTopLeft(secondSlot).dy;
      controller.jumpTo(slotTop - pinnedTop - pillHeight / 2);
      await tester.pump();

      final firstRect = tester.getRect(firstPill);
      final secondRect = tester.getRect(secondPill);
      expect(firstRect.top, lessThan(pinnedTop));
      expect(firstRect.bottom, lessThanOrEqualTo(secondRect.top));
    },
    variant: kBothPlatforms,
  );

  testWidgets(
    'SettingsTileTheme preserves global bodyMedium and keeps high-contrast subtitle opaque',
    (tester) async {
      TextStyle? outerBodyMedium;
      TextStyle? innerBodyMedium;
      TextStyle? tileSubtitleStyle;
      Color? expectedVariant;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppDesignTokens.highContrastLight]),
          home: Builder(
            builder: (outerContext) {
              outerBodyMedium = Theme.of(outerContext).textTheme.bodyMedium;
              expectedVariant = Theme.of(outerContext).colorScheme.onSurfaceVariant;
              return SettingsTileTheme(
                child: Builder(
                  builder: (innerContext) {
                    innerBodyMedium = Theme.of(innerContext).textTheme.bodyMedium;
                    tileSubtitleStyle = ListTileTheme.of(innerContext).subtitleTextStyle;
                    return const AppSettingsGroupCard(children: [ListTile(title: Text('Row'))]);
                  },
                ),
              );
            },
          ),
        ),
      );

      expect(innerBodyMedium, outerBodyMedium);
      expect(tileSubtitleStyle?.color, expectedVariant);
      final card = tester.widget<Card>(find.byType(Card));
      expect((card.shape! as RoundedRectangleBorder).side, isNot(BorderSide.none));
      final inkShape = ListTileTheme.of(
        tester.element(find.byType(ListTile)),
      ).shape! as RoundedRectangleBorder;
      expect(inkShape.side, BorderSide.none);
    },
  );

  testWidgets(
    'SubtitleRgbControls keeps a stable 40px header height when custom color toggles',
    (tester) async {
      Color? color;
      late StateSetter setOuterState;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setOuterState = setState;
                return SubtitleRgbControls(
                  label: 'Font Color',
                  resetTooltip: 'Reset',
                  currentColor: color,
                  defaultColor: Colors.white,
                  cs: Theme.of(context).colorScheme,
                  labelStyle: Theme.of(context).textTheme.bodyMedium,
                  onChanged: (_) {},
                  onChangeStart: () {},
                  onChangeEnd: () {},
                  onReset: () {},
                );
              },
            ),
          ),
        ),
      );

      final initialHeight = tester.getSize(find.byType(SubtitleRgbControls)).height;
      setOuterState(() => color = const Color(0xFF123456));
      await tester.pump();
      final customHeight = tester.getSize(find.byType(SubtitleRgbControls)).height;
      expect(customHeight, closeTo(initialHeight, 0.01));
    },
  );

  testWidgets(
    'Windows wide settings switches to master-detail split layout without push/pop',
    (tester) async {
      setTestViewport(tester, const Size(1120, 760));
      final harness = _settingsFixture();
      await tester.pumpWidget(harness.build(const SettingsTab()));
      await tester.pumpAndSettle();

      final i18n = harness.languageProvider;
      expect(_byKey('settings_master_detail_layout'), findsOneWidget);
      expect(_byKey('settings_master_rail_common'), findsOneWidget);
      expect(find.text(i18n.tr('interface_language')), findsOneWidget);

      await _tapAndSettle(tester, _byKey('settings_master_rail_appearance'));
      expect(find.text(i18n.tr('dark_mode')), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

      await _tapAndSettle(tester, _byKey('settings_master_rail_about'));
      expect(find.byType(AboutPage), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

      setTestViewport(tester, const Size(760, 760));
      await tester.pumpAndSettle();
      expect(_byKey('settings_master_detail_layout'), findsNothing);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'Windows master-detail settings slides rail and detail together on tab transitions without double-nesting',
    (tester) async {
      setTestViewport(tester, const Size(1120, 760));
      final harness = _settingsFixture();
      final activeIndex = ValueNotifier<int>(0);
      addTearDown(activeIndex.dispose);

      await tester.pumpWidget(
        harness.build(
          AppFadeThroughIndexedStack.lazy(
            indexListenable: activeIndex,
            itemCount: 2,
            separateHeader: true,
            itemBuilder: (context, index) => index == 0
                ? const AppPageContentTransition(
                    child: SizedBox.expand(
                      child: Center(
                        child: Text('Other Tab', key: ValueKey('other_tab')),
                      ),
                    ),
                  )
                : const SettingsTab(tabIndex: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter SettingsTab: both rail and detail slide together in one transition.
      activeIndex.value = 1;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.descendant(
          of: _byKey('settings_master_detail_layout'),
          matching: find.byType(AppPageContentTransition),
        ),
        findsOneWidget,
      );
      final railEnteringLeft = tester
          .getTopLeft(_byKey('settings_master_rail_list'))
          .dx;
      final detailEnteringLeft = tester
          .getTopLeft(_byKey('settings_master_detail_common'))
          .dx;
      final otherExitingLeft = tester.getTopLeft(_byKey('other_tab')).dx;
      expect(railEnteringLeft, greaterThan(0));
      expect(detailEnteringLeft - railEnteringLeft, closeTo(249, 1));
      expect(otherExitingLeft, lessThan(560));

      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(_byKey('settings_master_rail_list')).dx,
        closeTo(0, 0.01),
      );

      // Switch to embedded AboutPage and exit SettingsTab: still only one
      // AppPageContentTransition so rail and embedded AboutPage slide in lockstep.
      await _tapAndSettle(tester, _byKey('settings_master_rail_about'));
      expect(find.byType(AboutPage), findsOneWidget);
      expect(
        find.descendant(
          of: _byKey('settings_master_detail_layout'),
          matching: find.byType(AppPageContentTransition),
        ),
        findsOneWidget,
      );

      activeIndex.value = 0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final railExitingLeft = tester
          .getTopLeft(_byKey('settings_master_rail_list'))
          .dx;
      final aboutExitingLeft = tester.getTopLeft(find.byType(AboutPage)).dx;
      expect(railExitingLeft, greaterThan(0));
      expect(aboutExitingLeft - railExitingLeft, closeTo(249, 1));

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: kWindowsPlatform,
  );

  testWidgets(
    'ASMR folder name sheet hides drag handle for single field and resets to default',
    (tester) async {
      final harness = _settingsFixture();
      await tester.pumpWidget(
        harness.build(const AsmrDownloadFolderNameSettingsSheet()),
      );
      await tester.pumpAndSettle();

      final i18n = harness.languageProvider;
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
      final resetFinder = _byKey('asmr_download_folder_name_reset');
      expect(tester.widget<AppLabelledButton>(resetFinder).onPressed, isNull);

      await _tapAndSettle(
        tester,
        find.widgetWithText(
          CheckboxListTile,
          i18n.tr('asmr_download_folder_field_rj_code'),
        ),
      );
      expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(2));
      expect(
        tester.widget<AppLabelledButton>(resetFinder).onPressed,
        isNotNull,
      );

      await _tapAndSettle(tester, resetFinder);
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
      expect(tester.widget<AppLabelledButton>(resetFinder).onPressed, isNull);
    },
  );
}

TextStyle _renderedSubtitleStyle(WidgetTester tester, String sample) {
  final richText = find.descendant(of: find.text(sample), matching: find.byType(RichText));
  return tester.widget<RichText>(richText).text.style!;
}

class _DeferredDestinationDownloadManager extends AsmrDownloadManager {
  _DeferredDestinationDownloadManager() : super(persistTasks: false);

  final destination = Completer<String?>();
  var pickCalls = 0;

  @override
  Future<String?> pickDestinationFolder({String? dialogTitle}) {
    pickCalls++;
    return destination.future;
  }
}

void _expectIconCentersAligned(WidgetTester tester, List<IconData> icons) {
  final listFinder = find.byType(ListView);
  final expectedCenter = tester
      .getCenter(find.descendant(of: listFinder, matching: find.byIcon(icons.first))).dx;
  for (final icon in icons.skip(1)) {
    expect(
      tester.getCenter(find.descendant(of: listFinder, matching: find.byIcon(icon))).dx,
      closeTo(expectedCenter, 0.01),
      reason: '$icon should use the same leading slot as ${icons.first}.',
    );
  }
}

final class _DeferredFolderNameSettingsRepository extends SettingsRepository {
  _DeferredFolderNameSettingsRepository() {
    asmrDownloadFolderNameFields = const [
      AsmrDownloadFolderNameField.workTitle,
      AsmrDownloadFolderNameField.rjCode,
    ];
    syncSlice(isInitialized: true);
  }

  final List<List<AsmrDownloadFolderNameField>> folderNameFieldUpdates = [];
  final Completer<void> _pendingPersistence = Completer<void>();

  @override
  Future<void> setAsmrDownloadFolderNameFields(
    Iterable<AsmrDownloadFolderNameField> fields,
  ) {
    folderNameFieldUpdates.add(List.of(fields));
    return _pendingPersistence.future;
  }
}

class _SettingsWebDavClient extends WebDavClient {
  _SettingsWebDavClient({required super.baseUri, this.onUpload});

  final ValueChanged<Uri>? onUpload;

  @override
  Future<void> testConnection() async {}

  @override
  Future<List<WebDavEntry>> listDirectory(
    Uri directoryUri, {
    int depth = 1,
    bool includeSelf = false,
    int maxResponseBytes = 16 * 1024 * 1024,
  }) async => const [];

  @override
  Future<void> ensureDirectory(Uri directoryUri) async {}

  @override
  Future<void> putBytesAtomic(
    Uri fileUri,
    Uint8List bytes, {
    String? expectedEtag,
    bool createOnly = false,
  }) async => onUpload?.call(fileUri);
}

class _UnavailableStorageGateway extends FileCachePlatformGateway {
  @override
  Future<StorageUsagePlatformSnapshot?> readStorageUsage() async => null;
}

final class _RejectedSettingsRepository extends SettingsRepository {
  _RejectedSettingsRepository() {
    asmrDownloadFolderNameFields = const [
      AsmrDownloadFolderNameField.workTitle,
      AsmrDownloadFolderNameField.rjCode,
    ];
    syncSlice(isInitialized: true);
  }

  @override
  Future<void> setAllowVideoPlayback(bool value) async {
    throw StateError('save rejected');
  }

  @override
  Future<void> setAsmrDownloadFolderNameFields(
    Iterable<AsmrDownloadFolderNameField> fields,
  ) async {
    throw StateError('save rejected');
  }
}
