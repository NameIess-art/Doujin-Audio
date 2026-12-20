import 'dart:math';

import 'package:doujin_audio/core/media/time_segment_label.dart';
import 'package:doujin_audio/features/player/presentation/playlist/segment_hit_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final epoch = DateTime.utc(2026);
  TimeSegmentLabel label(int id, int start, int end) => TimeSegmentLabel(
    id: '$id',
    trackKey: 'track',
    name: 'segment $id',
    start: Duration(microseconds: start),
    end: Duration(microseconds: end),
    colorValue: 0xff112233,
    createdAt: epoch,
    updatedAt: epoch,
  );

  test(
    'scrubbing in either direction preserves closed intervals and order',
    () {
      final random = Random(9127);
      for (final count in [0, 1, 16, 17, 250]) {
        final labels = List.generate(count, (i) {
          final start = random.nextInt(80) * 10;
          return label(i, start, start + random.nextInt(12) * 10);
        })..shuffle(random);
        final index = SegmentHitIndex(labels);
        final probes = <int>[
          for (var i = -1; i <= 910; i++) i,
          for (var i = 910; i >= -1; i -= 3) i,
          for (var i = 0; i < 128; i++) random.nextInt(920),
        ];
        for (final time in probes) {
          final position = Duration(microseconds: time);
          expect(
            index.at(position),
            labels.where((l) => l.contains(position)),
            reason: 'count=$count, position=$time',
          );
        }
      }
    },
  );

  test('ordered overlaps include duplicate starts, ends and point labels', () {
    final labels = [
      for (var i = 0; i < 30; i++) label(i, i ~/ 2, i ~/ 2 + 4),
      label(30, 19, 19),
    ];
    final index = SegmentHitIndex(labels);
    for (var i = 21; i >= -1; i--) {
      final position = Duration(microseconds: i);
      expect(index.at(position), labels.where((l) => l.contains(position)));
    }
  });

  test('a dense timeline reuses hits up to and including the end', () {
    final labels = List.generate(10000, (i) => label(i, 10 * i, 10 * i + 9));
    final index = SegmentHitIndex(labels);
    final first = index.at(const Duration(microseconds: 50000));
    expect(first.single, same(labels[5000]));
    expect(index.at(const Duration(microseconds: 50009)), same(first));
    expect(
      index.at(const Duration(microseconds: 50010)).single,
      same(labels[5001]),
    );
    expect(
      index.at(const Duration(microseconds: 49999)).single,
      same(labels[4999]),
    );
  });

  if (const bool.fromEnvironment('PERF_SEGMENT_HITS')) {
    test('measure ordered tooltip queries including index construction', () {
      int median(List<int> samples) => (samples.sublist(1)..sort())[2];
      for (final count in [100, 1000, 10000]) {
        final labels = List.generate(
          count,
          (i) => label(i, i * 100000, i * 100000 + 150000),
        );
        final points = List.generate(
          2000,
          (i) => Duration(milliseconds: i * count * 100 ~/ 2000),
        );
        final linear = <int>[];
        final indexed = <int>[];
        final first = <int>[];
        for (var round = 0; round < 6; round++) {
          var expected = 0;
          final watch = Stopwatch()..start();
          for (final point in points) {
            expected += labels
                .where((label) => label.contains(point))
                .toList(growable: false)
                .length;
          }
          linear.add(watch.elapsedMicroseconds);
          watch.reset();
          final index = SegmentHitIndex(labels);
          var actual = index.at(points.first).length;
          first.add(watch.elapsedMicroseconds);
          for (var i = 1; i < points.length; i++) {
            actual += index.at(points[i]).length;
          }
          indexed.add(watch.elapsedMicroseconds);
          expect(actual, expected);
        }
        // ignore: avoid_print
        print(
          'SEGMENT_HITS count=$count linearUs=${median(linear)} '
          'indexedUs=${median(indexed)} firstUs=${median(first)}',
        );
      }
    });
  }
}
