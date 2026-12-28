import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/app/localization/app_language_en.dart';
import 'package:doujin_audio/app/localization/app_language_ja.dart';
import 'package:doujin_audio/app/localization/app_language_zh.dart';

void main() {
  test(
    'online library names share the existing navigation and startup keys',
    () {
      final tables = {
        '在线作品库': appLanguageZh,
        'Online Library': appLanguageEn,
        'オンラインライブラリ': appLanguageJa,
      };
      for (final entry in tables.entries) {
        for (final key in [
          'online_audio_library',
          'show_asmr_one',
          'startup_page_asmrOne',
        ]) {
          expect(entry.value[key], entry.key, reason: key);
        }
        expect(entry.value['asmr_account_title'], contains('ASMR.ONE'));
      }
      for (final key in [
        'music_library',
        'show_local_library',
        'storage_usage_audio_library',
        'startup_page_library',
      ]) {
        expect(appLanguageZh[key], '本地作品库', reason: key);
      }
    },
  );

  test('localized language tables expose the same keys as Chinese', () {
    final zhKeys = appLanguageZh.keys.toSet();

    expect(appLanguageJa.keys.toSet(), zhKeys);
    expect(appLanguageEn.keys.toSet(), zhKeys);
  });

  test('localized values preserve the placeholders used in Chinese', () {
    final placeholderPattern = RegExp(r'\{[^{}]+\}');

    List<String> placeholders(String value) {
      final matches = placeholderPattern
          .allMatches(value)
          .map((match) => match.group(0)!)
          .toList();
      return matches..sort();
    }

    for (final entry in appLanguageZh.entries) {
      final expected = placeholders(entry.value);

      expect(
        placeholders(appLanguageJa[entry.key]!),
        expected,
        reason: 'ja:${entry.key}',
      );
      expect(
        placeholders(appLanguageEn[entry.key]!),
        expected,
        reason: 'en:${entry.key}',
      );
    }
  });

  test('localized values are non-empty and have no edge whitespace', () {
    final languageTables = <String, Map<String, String>>{
      'zh': appLanguageZh,
      'ja': appLanguageJa,
      'en': appLanguageEn,
    };

    for (final language in languageTables.entries) {
      for (final entry in language.value.entries) {
        expect(entry.value, isNotEmpty, reason: '${language.key}:${entry.key}');
        expect(
          entry.value.trim(),
          entry.value,
          reason: '${language.key}:${entry.key}',
        );
        expect(
          entry.value,
          isNot(contains('???')),
          reason: 'corrupted encoding at ${language.key}:${entry.key}',
        );
        expect(
          entry.value,
          isNot(contains('...')),
          reason: 'use Unicode ellipsis … at ${language.key}:${entry.key}',
        );
      }
    }
  });

  test('wiki failure copy is distinct from GitHub project failure copy', () {
    for (final table in [appLanguageZh, appLanguageEn, appLanguageJa]) {
      expect(
        table['about_wiki_open_failed'],
        isNot(table['about_github_open_failed']),
      );
    }
    expect(appLanguageJa['my_folders'], 'コレクション');
  });

  test('about page localization keys are present in every language', () {
    const requiredKeys = <String>[
      'about',
      'about_version',
      'about_source_code',
      'about_wiki',
      'about_feedback',
      'about_feedback_open_failed',
      'about_feedback_page_open_failed',
      'about_wiki_open_failed',
      'about_author',
      'about_reward',
      'about_reward_open_failed',
    ];

    for (final key in requiredKeys) {
      expect(appLanguageZh[key], isNotNull, reason: 'zh:$key');
      expect(appLanguageJa[key], isNotNull, reason: 'ja:$key');
      expect(appLanguageEn[key], isNotNull, reason: 'en:$key');
    }
  });

  test('download conflict overwrite labels stay concise across languages', () {
    expect(appLanguageZh['asmr_download_conflict_overwrite'], '覆盖');
    expect(appLanguageJa['asmr_download_conflict_overwrite'], '上書き');
    expect(appLanguageEn['asmr_download_conflict_overwrite'], 'Overwrite');
  });

  test(
    'download and safe error localization keys are present in every language',
    () {
      const requiredKeys = <String>[
        'asmr_download_task_not_found',
        'asmr_download_details_title',
        'asmr_download_no_files_selected',
        'refresh',
        'downloads',
        'asmr_network_failed_retry',
        'asmr_authentication_failed_retry',
        'playback_network_failed_retry',
      ];

      for (final key in requiredKeys) {
        expect(appLanguageZh[key], isNotNull, reason: 'zh:$key');
        expect(appLanguageJa[key], isNotNull, reason: 'ja:$key');
        expect(appLanguageEn[key], isNotNull, reason: 'en:$key');
      }
    },
  );

  test('action, subtitle and duration keys are localized properly', () {
    expect(appLanguageZh['root_directory'], '根目录');
    expect(appLanguageJa['root_directory'], 'ルートフォルダ');
    expect(appLanguageEn['root_directory'], 'Root directory');

    expect(appLanguageZh['download'], '下载');
    expect(appLanguageJa['download'], 'ダウンロード');
    expect(appLanguageEn['download'], 'Download');

    expect(appLanguageZh['add'], '添加');
    expect(appLanguageJa['add'], '追加');
    expect(appLanguageEn['add'], 'Add');

    expect(appLanguageZh['back'], '返回');
    expect(appLanguageJa['back'], '戻る');
    expect(appLanguageEn['back'], 'Back');

    expect(appLanguageZh['error'], '错误');
    expect(appLanguageJa['error'], 'エラー');
    expect(appLanguageEn['error'], 'Error');

    expect(appLanguageZh['asmr_has_subtitle'], '有字幕');
    expect(appLanguageJa['asmr_has_subtitle'], '字幕あり');
    expect(appLanguageEn['asmr_has_subtitle'], 'Subtitles');

    expect(appLanguageZh['asmr_no_subtitle'], '无字幕');
    expect(appLanguageJa['asmr_no_subtitle'], '字幕なし');
    expect(appLanguageEn['asmr_no_subtitle'], 'No subtitles');

    expect(appLanguageZh['minutes_duration'], '{count}分钟');
    expect(appLanguageJa['minutes_duration'], '{count}分');
    expect(appLanguageEn['minutes_duration'], '{count} min');

    expect(appLanguageZh['subtitle_global_display'], '字幕悬浮窗');
    expect(appLanguageJa['subtitle_global_display'], '字幕ウィンドウ');
    expect(appLanguageEn['subtitle_global_display'], 'Subtitle window');

    expect(appLanguageZh['no_results_found'], isNotEmpty);
    expect(appLanguageJa['no_results_found'], isNotEmpty);
    expect(appLanguageEn['no_results_found'], isNotEmpty);

    expect(appLanguageZh['search_no_match'], isNotEmpty);
    expect(appLanguageJa['search_no_match'], isNotEmpty);
    expect(appLanguageEn['search_no_match'], isNotEmpty);
  });

  test('my catalog status and update cancel/checksum keys exist in every language', () {
    const requiredKeys = <String>[
      'my_catalog_incomplete',
      'my_catalog_error',
      'my_voice_catalog_incomplete',
      'my_voice_catalog_error',
      'my_circle_catalog_incomplete',
      'my_circle_catalog_error',
      'update_cancel_download',
      'update_download_cancelled',
      'update_checksum_failed',
      'update_checksum_failed_next_step',
    ];
    for (final key in requiredKeys) {
      expect(appLanguageZh[key], isNotEmpty, reason: 'zh:$key');
      expect(appLanguageEn[key], isNotEmpty, reason: 'en:$key');
      expect(appLanguageJa[key], isNotEmpty, reason: 'ja:$key');
    }
  });
}
