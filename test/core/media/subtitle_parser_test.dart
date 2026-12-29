import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('subtitle display keeps the saved bilingual cue and handles empty translations', () {
    const source = '一行目\n二行目';
    const translation = '第一行\n第二行';
    const timing = '00:00:01,000 --> 00:00:03,000';
    SubtitleCue parse(String text) => parseSubtitleTrackSync(
      sourcePath: 'online.srt',
      extension: '.srt',
      raw: '1\n$timing\n$text\n',
    )!.cues.single;

    final cue = parse('$source\n$subtitleTranslationBoundary$translation');
    expect(cue.displayLines, (primary: translation, original: source));
    expect(cue.text, '$source\n$translation');
    expect(cue.originalText, source);
    expect(cue.displayTextForMode(SubtitleDisplayMode.bilingual), '$source\n$translation');
    expect(cue.displayTextForMode(SubtitleDisplayMode.originalOnly), source);
    expect(cue.displayTextForMode(SubtitleDisplayMode.translationOnly), translation);
    for (final mode in SubtitleDisplayMode.values) {
      expect(parse(source).displayTextForMode(mode), source);
    }
    for (final value in ['', source]) {
      final repeated = parse('$source\n$subtitleTranslationBoundary$value');
      expect(repeated.displayLines, (primary: source, original: null));
    }
    expect(parse(source).displayLines, (primary: source, original: null));
  });

  test('SubtitleTrack.availableDisplayModes reflects subtitle content type', () {
    final emptyTrack = SubtitleTrack(sourcePath: 'a.srt', cues: const []);
    expect(emptyTrack.availableDisplayModes, isEmpty);

    final originalTrack = SubtitleTrack(
      sourcePath: 'track.srt',
      cues: const [
        SubtitleCue(start: Duration.zero, end: Duration(seconds: 1), text: '原文'),
      ],
    );
    expect(
      originalTrack.availableDisplayModes,
      {SubtitleDisplayMode.originalOnly},
    );

    final translatedOnlyTrack = SubtitleTrack(
      sourcePath: 'track.translated.zh.srt',
      cues: const [
        SubtitleCue(start: Duration.zero, end: Duration(seconds: 1), text: '译文'),
      ],
    );
    expect(
      translatedOnlyTrack.availableDisplayModes,
      {SubtitleDisplayMode.translationOnly},
    );

    final safTranslatedTrack = SubtitleTrack(
      sourcePath: 'content://provider/doc/work%2Ftrack.translated.en.srt',
      cues: const [
        SubtitleCue(start: Duration.zero, end: Duration(seconds: 1), text: 'Translated'),
      ],
    );
    expect(
      safTranslatedTrack.availableDisplayModes,
      {SubtitleDisplayMode.translationOnly},
    );

    for (final source in [
      'https://example.org/track.translated.zh.srt?version=2',
      r'C:\字幕\translation-1234.srt',
    ]) {
      expect(
        SubtitleTrack(sourcePath: source, cues: translatedOnlyTrack.cues)
            .availableDisplayModes,
        {SubtitleDisplayMode.translationOnly},
      );
    }

    final bilingualTrack = SubtitleTrack(
      sourcePath: 'track.translated.zh.srt',
      cues: const [
        SubtitleCue(
          start: Duration.zero,
          end: Duration(seconds: 1),
          text: '原文\n译文',
          originalText: '原文',
        ),
      ],
    );
    expect(
      bilingualTrack.availableDisplayModes,
      SubtitleDisplayMode.values.toSet(),
    );
  });

  test('parses LRC with leading BOM and offset tag', () async {
    final track = await parseSubtitleTrackFromRaw(
      sourcePath: 'test.lrc',
      raw: '\uFEFF[offset:500]\n[00:01.00]Hello\n[00:03.00]World',
      extension: '.lrc',
    );
    expect(track!.cues, hasLength(2));
    expect(track.cues.first.start, const Duration(milliseconds: 1500));
    expect(track.cues.first.text, 'Hello');
  });

  test('parses WebVTT header metadata and NOTE-prefixed cue ids while skipping comments', () async {
    final headerTrack = await parseSubtitleTrackFromRaw(
      sourcePath: 'test.vtt',
      raw: 'WEBVTT - Sample Track\n\n00:00:01.000 --> 00:00:03.000\nLine one',
      extension: '.vtt',
    );
    expect(headerTrack!.cues, hasLength(1));
    expect(headerTrack.cues.first.start, const Duration(seconds: 1));
    expect(headerTrack.cues.first.end, const Duration(seconds: 3));
    expect(headerTrack.cues.first.text, 'Line one');

    final noteTrack = await parseSubtitleTrackFromRaw(
      sourcePath: 'notes.vtt',
      raw: 'WEBVTT\n\nNOTE\nThis multiline comment\nshould be ignored.\n\n'
          'NOTE inline comment\nStill a comment.\n\nNOTE\ttab comment\n\n'
          'NOTE1\n00:00:01.000 --> 00:00:02.000\nFirst cue\n\n'
          'NOTE-2\n00:00:03.000 --> 00:00:04.000\nSecond cue\n',
      extension: '.vtt',
    );
    expect(noteTrack!.cues.map((c) => c.text).toList(), ['First cue', 'Second cue']);
  });

  test('decodes HTML entities in SRT and WebVTT cues after stripping tags', () {
    final srt = parseSubtitleTrackSync(
      sourcePath: 'entities.srt',
      extension: '.srt',
      raw:
          '1\n00:00:01,000 --> 00:00:03,000\n'
          '<i>A &amp; B &lt;3&gt; &quot;hi&quot; &apos;ok&#39; &#x27;&#65;</i>\n',
    );
    expect(srt, isNotNull);
    expect(srt!.cues.single.text, 'A & B <3> "hi" \'ok\' \'A');

    final vtt = parseSubtitleTrackSync(
      sourcePath: 'entities.vtt',
      extension: '.vtt',
      raw:
          'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n'
          'Tom&nbsp;&amp;&nbsp;Jerry &#x3042;\n',
    );
    expect(vtt, isNotNull);
    expect(vtt!.cues.single.text, 'Tom & Jerry あ');
  });

  group('ASS timestamp fractional precision (#71)', () {
    test('parses 1-digit and 2-digit fractional seconds accurately', () {
      const raw = '''
[Script Info]
ScriptType: v4.00+

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.5,0:00:02.5,Default,,0,0,0,,Tenths
Dialogue: 0,0:00:03.05,0:00:04.50,Default,,0,0,0,,Centiseconds
''';

      final track = parseSubtitleTrackSync(
        sourcePath: 'sample.ass',
        raw: raw,
        extension: '.ass',
      );

      expect(track, isNotNull);
      expect(track!.cues, hasLength(2));
      expect(track.cues[0].start, const Duration(milliseconds: 1500));
      expect(track.cues[0].end, const Duration(milliseconds: 2500));
      expect(track.cues[1].start, const Duration(milliseconds: 3050));
      expect(track.cues[1].end, const Duration(milliseconds: 4500));
    });
  });

  group('SubtitleTrack timelineCues and timelineCueIndexAt (#22)', () {
    test(
      'preserves source order in cues while exposing time-ordered timelineCues and binary search',
      () {
        const raw = '''
[Script Info]
ScriptType: v4.00+

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:30.00,0:00:35.00,Title,,0,0,0,,Late sign
Dialogue: 0,0:00:02.00,0:00:05.00,Default,,0,0,0,,First line
Dialogue: 0,0:00:10.00,0:00:14.00,Default,,0,0,0,,Second line
Dialogue: 0,0:00:10.00,0:00:12.00,Default,,0,0,0,,Second line tie
''';

        final track = parseSubtitleTrackSync(
          sourcePath: 'unordered.ass',
          raw: raw,
          extension: '.ass',
        )!;

        // Source order stays intact for ASS editing.
        expect(track.cues.map((cue) => cue.text).toList(), [
          'Late sign',
          'First line',
          'Second line',
          'Second line tie',
        ]);

        // Timeline view order is stably sorted by start time.
        expect(track.timelineCues.map((cue) => cue.text).toList(), [
          'First line',
          'Second line',
          'Second line tie',
          'Late sign',
        ]);

        expect(track.timelineCueIndexAt(Duration.zero), 0);
        expect(track.timelineCueIndexAt(const Duration(seconds: 3)), 0);
        expect(track.timelineCueIndexAt(const Duration(seconds: 10)), 2);
        expect(track.timelineCueIndexAt(const Duration(seconds: 32)), 3);

        final shifted = track.withOffset(const Duration(seconds: 5));
        expect(identical(shifted.timelineCues, track.timelineCues), isTrue);
        expect(shifted.timelineCueIndexAt(const Duration(seconds: 6)), 0);
        expect(shifted.timelineCueIndexAt(const Duration(seconds: 15)), 2);
        expect(shifted.timelineCueIndexAt(const Duration(seconds: 36)), 3);
      },
    );

    test('returns null timelineCueIndexAt for empty track', () {
      final track = SubtitleTrack(sourcePath: 'empty.srt', cues: const []);
      expect(track.timelineCues, isEmpty);
      expect(track.timelineCueIndexAt(const Duration(seconds: 1)), isNull);
      expect(track.timelineCueWindowAt(const Duration(seconds: 1)), isNull);
    });

    test(
      'cueWindowAt and timelineCueWindowAt match exact lookup across overlaps, ties, gaps, and offsets',
      () {
        final base = SubtitleTrack(
          sourcePath: 'complex.srt',
          cues: const [
            SubtitleCue(
              start: Duration(seconds: 2),
              end: Duration(seconds: 10),
              text: 'Long overlapping cue',
            ),
            SubtitleCue(
              start: Duration(seconds: 4),
              end: Duration(seconds: 6),
              text: 'Short inner cue',
            ),
            SubtitleCue(
              start: Duration(seconds: 12),
              end: Duration(seconds: 14),
              text: 'Tie A',
            ),
            SubtitleCue(
              start: Duration(seconds: 12),
              end: Duration(seconds: 15),
              text: 'Tie B',
            ),
          ],
        );

        for (final track in [base, base.withOffset(const Duration(seconds: 3))]) {
          for (final persistent in [false, true]) {
            for (var ms = 0; ms <= 20000; ms += 250) {
              final pos = Duration(milliseconds: ms);
              final window = track.cueWindowAt(pos, persistent: persistent);
              final effective = pos - track.offset;
              if (window.validStart != null) {
                expect(effective >= window.validStart!, isTrue);
              }
              if (window.validEnd != null) {
                expect(effective < window.validEnd!, isTrue);
              }
              // Every point inside the returned window must resolve to the exact same cue.
              final checkEnd = window.validEnd ?? const Duration(seconds: 20);
              final checkStart = window.validStart ?? const Duration(seconds: -5);
              for (
                var probeMs = checkStart.inMilliseconds;
                probeMs < checkEnd.inMilliseconds;
                probeMs += 250
              ) {
                final probePos = Duration(milliseconds: probeMs) + track.offset;
                expect(
                  track.cueAt(probePos, persistent: persistent),
                  same(window.cue),
                );
              }
            }
          }

          for (var ms = 0; ms <= 20000; ms += 250) {
            final pos = Duration(milliseconds: ms);
            final window = track.timelineCueWindowAt(pos)!;
            final effective = pos - track.offset;
            if (window.validStart != null) {
              expect(effective >= window.validStart!, isTrue);
            }
            if (window.validEnd != null) {
              expect(effective < window.validEnd!, isTrue);
            }
            final checkEnd = window.validEnd ?? const Duration(seconds: 20);
            final checkStart = window.validStart ?? const Duration(seconds: -5);
            for (
              var probeMs = checkStart.inMilliseconds;
              probeMs < checkEnd.inMilliseconds;
              probeMs += 250
            ) {
              final probePos = Duration(milliseconds: probeMs) + track.offset;
              expect(track.timelineCueIndexAt(probePos), window.index);
            }
          }
        }
      },
    );
  });
}
