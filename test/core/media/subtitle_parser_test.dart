import 'package:doujin_audio/core/media/subtitle_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
    });
  });
}
