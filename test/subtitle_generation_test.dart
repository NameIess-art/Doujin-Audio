import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:doujin_audio/features/player/application/subtitle_generation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('untimed script notes are excluded from dialogue', () {
    final lines = scriptDialogueLines('''
※ 場面説明
# 収録メモ
【扉を開ける】
1. お姉ちゃん：もっとこっちに来て（小声で）

・ お姉ちゃん：今日は一緒に眠りましょう
''');
    expect(lines, ['もっとこっちに来て', '今日は一緒に眠りましょう']);
  });

  test('source language is explicit only with enough Japanese evidence', () {
    List<SubtitleCue> cues(String text) => [
      SubtitleCue(
        start: Duration.zero,
        end: const Duration(seconds: 2),
        text: text,
      ),
    ];
    expect(
      classifySubtitleLanguage(cues('お姉ちゃん、今日は一緒に寝ましょうね。')),
      SubtitleLanguage.japanese,
    );
    expect(
      classifySubtitleLanguage(
        cues('This is an English subtitle with plenty of words.'),
      ),
      SubtitleLanguage.other,
    );
    expect(classifySubtitleLanguage(cues('はい')), SubtitleLanguage.unknown);
    expect(detectSubtitleSourceLanguage(cues('お姉ちゃん、今日は一緒に寝ましょうね。')), 'ja');
    expect(detectSubtitleSourceLanguage(cues('今天晚上一起听雨声吧，慢慢放松。')), 'zh');
    expect(
      detectSubtitleSourceLanguage(
        cues('This is an English subtitle with plenty of words.'),
      ),
      'en',
    );
    expect(detectSubtitleSourceLanguage(cues('...')), 'auto');
  });

  test('subtitle target and source language normalization supports multi-direction', () {
    expect(normalizeSubtitleTargetLanguage('zh'), 'zh');
    expect(normalizeSubtitleTargetLanguage('zh-CN'), 'zh');
    expect(normalizeSubtitleTargetLanguage('zh-TW'), 'zh-TW');
    expect(normalizeSubtitleTargetLanguage('en'), 'en');
    expect(normalizeSubtitleTargetLanguage('ja'), 'ja');
    expect(normalizeSubtitleTargetLanguage('fr'), isNull);
    expect(subtitleTranslationApiTarget('zh'), 'zh-CN');
    expect(subtitleTranslationApiTarget('zh-TW'), 'zh-TW');
    expect(subtitleTranslationApiTarget('ja'), 'ja');
    expect(normalizeSubtitleSourceLanguage(null), 'auto');
    expect(normalizeSubtitleSourceLanguage('ja-JP'), 'ja');
    expect(normalizeSubtitleSourceLanguage('zh-CN'), 'zh');
    expect(normalizeSubtitleSourceLanguage('en-US'), 'en');
  });

  test('32-bit Android reports why subtitle generation is unavailable', () {
    expect(
      subtitleGenerationUnavailableReasonFor(
        isAndroid: true,
        isWindows: false,
        pointerBytes: 4,
      ),
      'subtitle_unsupported_32bit',
    );
    expect(
      subtitleGenerationUnavailableReasonFor(
        isAndroid: true,
        isWindows: false,
        pointerBytes: 8,
      ),
      isNull,
    );
  });
}
