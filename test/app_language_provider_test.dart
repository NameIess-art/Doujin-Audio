import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/core/persistence/app_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(const <String, Object>{});

  test(
    'a failed language save preserves the last successful choice and can retry',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = _RejectableLanguagePreferences();
      SharedPreferencesStorePlatform.instance = store;
      final provider = AppLanguageProvider();
      addTearDown(provider.dispose);
      await provider.initialized;
      await provider.setLanguage(AppLanguage.en);
      store.reject = true;
      await expectLater(provider.setLanguage(AppLanguage.ja), throwsStateError);
      expect(provider.language, AppLanguage.en);
      expect(provider.preference, AppLanguagePreference.en);
      store.reject = false;
      await provider.setLanguage(AppLanguage.ja);
      expect(provider.language, AppLanguage.ja);
    },
  );

  test(
    'background transparency and boosted volume copy are localized',
    () async {
      final provider = AppLanguageProvider();
      addTearDown(provider.dispose);

      await provider.setLanguage(AppLanguage.zh);
      expect(provider.tr('background_transparency'), '背景透明度');
      expect(provider.tr('haptic_feedback_enabled'), '操作震动');
      expect(provider.tr('volume_range_hint'), '0-150');

      await provider.setLanguage(AppLanguage.ja);
      expect(provider.tr('background_transparency'), '背景透明度');
      expect(provider.tr('volume_range_hint'), '0-150');
      expect(provider.tr('volume_warning_message'), '音量増幅で音割れや歪みが出る場合があります。');

      await provider.setLanguage(AppLanguage.en);
      expect(provider.tr('background_transparency'), 'Background transparency');
      expect(provider.tr('volume_range_hint'), '0-150');
      expect(provider.tr('exact_alarm_permission_title'), 'Allow exact alarms');
    },
  );

  test(
    'queue creation and other-detail labels use action-specific copy',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final provider = AppLanguageProvider();
      addTearDown(provider.dispose);
      await Future<void>.delayed(Duration.zero);

      await provider.setLanguage(AppLanguage.zh);
      expect(provider.tr('add_playback_queue'), '创建播放队列');
      expect(provider.tr('edit_queue_color'), '编辑队列颜色');
      expect(provider.tr('multi_select'), '选择模式');
      expect(provider.tr('asmr_category_favorites'), '收听状态');
      expect(provider.tr('collection_collect'), '收藏');
      expect(
        provider.tr('batch_added_to_playlist', {'count': '2'}),
        '已添加 2 个作品至播放列表',
      );
      expect(provider.tr('batch_metadata_completion_title'), '批量补全完成');
      expect(provider.tr('audio_detail_fetch_info'), '获取信息');
      expect(provider.tr('batch_metadata'), '批量补全信息');
      expect(
        provider.tr('batch_metadata_completion_saved', {'count': '2'}),
        '已保存 2 条作品信息',
      );
      expect(provider.tr('audio_detail_title'), '详细信息');
      expect(provider.tr('asmr_detail_other'), '其他信息');
      expect(provider.tr('asmr_category_rating'), '评分');

      await provider.setLanguage(AppLanguage.en);
      expect(provider.tr('add_playback_queue'), 'Create queue');
      expect(provider.tr('edit_queue_color'), 'Edit queue color');
      expect(provider.tr('multi_select'), 'Selection mode');
      expect(
        provider.tr('batch_added_to_playlist', {'count': '2'}),
        'Added 2 works to playlist',
      );
      expect(
        provider.tr('batch_metadata_completion_skipped', {'count': '3'}),
        'Info skipped for 3 works',
      );
      expect(provider.tr('audio_detail_title'), 'Details');
      expect(provider.tr('asmr_detail_other'), 'Other info');

      await provider.setLanguage(AppLanguage.ja);
      expect(provider.tr('add_playback_queue'), 'キューを作成');
      expect(provider.tr('edit_queue_color'), 'キューの色を編集');
      expect(provider.tr('multi_select'), '選択モード');
      expect(
        provider.tr('batch_added_to_playlist', {'count': '2'}),
        '2作品をプレイリストに追加',
      );
      expect(
        provider.tr('batch_metadata_completion_failed', {'count': '1'}),
        '1作品の補完に失敗',
      );
      expect(provider.tr('audio_detail_title'), '詳細情報');
      expect(provider.tr('asmr_detail_other'), 'その他');
    },
  );

  test('time segment default names are localized', () async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    final provider = AppLanguageProvider();
    addTearDown(provider.dispose);

    await provider.setLanguage(AppLanguage.zh);
    expect(provider.tr('segment_default_name', {'index': 1}), '标签1');

    await provider.setLanguage(AppLanguage.en);
    expect(provider.tr('segment_default_name', {'index': 2}), 'Label 2');

    await provider.setLanguage(AppLanguage.ja);
    expect(provider.tr('segment_default_name', {'index': 3}), 'ラベル3');
  });

  test(
    'cover resolution labels use pixel values and localized original',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final provider = AppLanguageProvider();
      addTearDown(provider.dispose);

      await provider.setLanguage(AppLanguage.zh);
      expect(provider.tr('cover_image_resolution_300'), '300px');
      expect(provider.tr('cover_image_resolution_600'), '600px');
      expect(provider.tr('cover_image_resolution_900'), '900px');
      expect(provider.tr('cover_image_resolution_1200'), '1200px');
      expect(provider.tr('cover_image_resolution_original'), '原画');

      await provider.setLanguage(AppLanguage.en);
      expect(provider.tr('cover_image_resolution_1200'), '1200px');
      expect(provider.tr('cover_image_resolution_original'), 'Original');

      await provider.setLanguage(AppLanguage.ja);
      expect(provider.tr('cover_image_resolution_1200'), '1200px');
      expect(provider.tr('cover_image_resolution_original'), '原寸');
    },
  );

  testWidgets('interface language defaults to and persists follow system', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    tester.binding.platformDispatcher.localesTestValue = const <Locale>[
      Locale('ja'),
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    final provider = AppLanguageProvider();
    addTearDown(provider.dispose);
    expect(provider.isSynchronouslyInitialized, isTrue);
    await tester.pump();

    expect(provider.preference, AppLanguagePreference.system);
    expect(provider.language, AppLanguage.ja);

    await provider.setLanguage(AppLanguage.en);
    expect(provider.preference, AppLanguagePreference.en);
    expect(provider.language, AppLanguage.en);

    await provider.setLanguagePreference(AppLanguagePreference.system);
    expect(provider.preference, AppLanguagePreference.system);
    expect(provider.language, AppLanguage.ja);
    expect(
      (await SharedPreferences.getInstance()).getString('app_language'),
      'system',
    );
  });

  testWidgets('follow system reacts to locale changes', (tester) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{});
    await AppPreferences.init();
    tester.binding.platformDispatcher.localesTestValue = const <Locale>[
      Locale('en'),
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    final provider = AppLanguageProvider();
    addTearDown(provider.dispose);
    await tester.pump();
    expect(provider.language, AppLanguage.en);

    tester.binding.platformDispatcher.localesTestValue = const <Locale>[
      Locale('zh'),
    ];
    await tester.pump();
    expect(provider.language, AppLanguage.zh);
    expect(provider.locale, AppLanguageProvider.zhLocale);
    expect(provider.locale.toLanguageTag(), 'zh-Hans-CN');
  });

  testWidgets('stored explicit interface language remains compatible', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(const <String, Object>{
      'app_language': 'en',
    });
    await AppPreferences.init();
    tester.binding.platformDispatcher.localesTestValue = const <Locale>[
      Locale('ja'),
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    final provider = AppLanguageProvider();
    addTearDown(provider.dispose);
    expect(provider.isSynchronouslyInitialized, isTrue);
    expect(provider.preference, AppLanguagePreference.en);
    expect(provider.language, AppLanguage.en);
    await tester.pump();

    expect(provider.preference, AppLanguagePreference.en);
    expect(provider.language, AppLanguage.en);
  });

  test('content language preference follows or overrides page language', () {
    expect(
      ContentLanguagePreference.followPage.resolve(AppLanguage.ja),
      AppLanguage.ja,
    );
    expect(
      ContentLanguagePreference.en.resolve(AppLanguage.ja),
      AppLanguage.en,
    );
    expect(
      ContentLanguagePreference.fromName('ja'),
      ContentLanguagePreference.ja,
    );
    expect(
      ContentLanguagePreference.fromName(null),
      ContentLanguagePreference.followPage,
    );
  });

  test('loop mode titles and playback modes are localized', () async {
    final provider = AppLanguageProvider();
    addTearDown(provider.dispose);

    await provider.setLanguage(AppLanguage.zh);
    expect(provider.tr('loop_mode_title'), '循环方式');
    expect(provider.tr('sequential_playback'), '顺序播放');
    expect(provider.tr('loop_playback'), '顺序播放');
    expect(provider.tr('shuffle_playback'), '随机播放');
    expect(provider.tr('single_loop'), '单曲循环');
    expect(provider.tr('pause_after_playback'), '一轮循环后暂停');
    expect(provider.tr('cross_folder'), '跨文件夹');
    expect(provider.tr('current_folder'), '当前文件夹');
    expect(provider.tr('eq_delete_preset'), '删除预设');
    expect(provider.tr('segment_delete_title'), '删除标签');
    expect(provider.tr('mute'), '静音');
    expect(provider.tr('unmute'), '取消静音');

    await provider.setLanguage(AppLanguage.en);
    expect(provider.tr('loop_mode_title'), 'Playback mode');
    expect(provider.tr('sequential_playback'), 'Sequential');
    expect(provider.tr('loop_playback'), 'Sequential');
    expect(provider.tr('shuffle_playback'), 'Shuffle');
    expect(provider.tr('single_loop'), 'Repeat one');
    expect(provider.tr('pause_after_playback'), 'Pause after one pass');
    expect(provider.tr('cross_folder'), 'Cross-folder');
    expect(provider.tr('current_folder'), 'Current folder');
    expect(provider.tr('eq_delete_preset'), 'Delete preset');
    expect(provider.tr('segment_delete_title'), 'Delete label');
    expect(provider.tr('mute'), 'Mute');
    expect(provider.tr('unmute'), 'Unmute');

    await provider.setLanguage(AppLanguage.ja);
    expect(provider.tr('loop_mode_title'), 'リピート設定');
    expect(provider.tr('sequential_playback'), '順番再生');
    expect(provider.tr('loop_playback'), '順番再生');
    expect(provider.tr('shuffle_playback'), 'シャッフル再生');
    expect(provider.tr('single_loop'), '1曲リピート');
    expect(provider.tr('pause_after_playback'), '1周後に一時停止');
    expect(provider.tr('cross_folder'), 'フォルダ横断');
    expect(provider.tr('current_folder'), '現在のフォルダ');
    expect(provider.tr('eq_delete_preset'), 'プリセット削除');
    expect(provider.tr('segment_delete_title'), 'ラベルを削除');
    expect(provider.tr('mute'), 'ミュート');
    expect(provider.tr('unmute'), 'ミュート解除');
  });

  test('copied feedback key is localized across zh, en, and ja', () async {
    final provider = AppLanguageProvider();
    addTearDown(provider.dispose);

    await provider.setLanguage(AppLanguage.zh);
    expect(provider.tr('copied'), '已复制');

    await provider.setLanguage(AppLanguage.en);
    expect(provider.tr('copied'), 'Copied');

    await provider.setLanguage(AppLanguage.ja);
    expect(provider.tr('copied'), 'コピー済み');
  });

  test(
    'reloadPersistedState awaits in-flight write and ignores stale preference updates',
    () async {
      SharedPreferences.setMockInitialValues(const <String, Object>{});
      final store = _RejectableLanguagePreferences();
      SharedPreferencesStorePlatform.instance = store;
      await AppPreferences.init();
      final provider = AppLanguageProvider();
      addTearDown(provider.dispose);
      await provider.initialized;
      await provider.setLanguage(AppLanguage.zh);

      final writeEntered = Completer<void>();
      final writeGate = Completer<void>();
      store.onWrite = () async {
        writeEntered.complete();
        await writeGate.future;
      };

      final writing = provider.setLanguagePreference(AppLanguagePreference.en);
      await writeEntered.future;

      var reloadDone = false;
      final reload = provider.reloadPersistedState().then((_) {
        reloadDone = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(reloadDone, isFalse);

      store.reject = true;
      writeGate.complete();
      await expectLater(writing, throwsStateError);
      await reload;
      expect(reloadDone, isTrue);
      expect(provider.preference, AppLanguagePreference.zh);
      expect(provider.language, AppLanguage.zh);

      // Concurrent language switches must not apply an older superseded write.
      store.reject = false;
      final firstEntered = Completer<void>();
      final firstGate = Completer<void>();
      store.onWrite = () async {
        firstEntered.complete();
        await firstGate.future;
      };
      final observed = <AppLanguagePreference>[];
      provider.addListener(() => observed.add(provider.preference));
      final first = provider.setLanguagePreference(AppLanguagePreference.en);
      await firstEntered.future;
      final second = provider.setLanguagePreference(AppLanguagePreference.ja);
      firstGate.complete();
      await Future.wait([first, second]);
      expect(provider.preference, AppLanguagePreference.ja);
      expect(observed, <AppLanguagePreference>[AppLanguagePreference.ja]);
    },
  );
}

class _RejectableLanguagePreferences extends InMemorySharedPreferencesStore {
  _RejectableLanguagePreferences() : super.empty();
  bool reject = false;
  Future<void> Function()? onWrite;
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    final hook = onWrite;
    onWrite = null;
    if (hook != null) await hook();
    if (reject) return false;
    return super.setValue(type, key, value);
  }
}
