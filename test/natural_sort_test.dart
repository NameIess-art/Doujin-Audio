import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/natural_sort.dart';

void main() {
  test('shared Chinese numbers only skip complete matching runs', () {
    expect(compareNatural('第二十一话10', '第二十一话2'), greaterThan(0));
    expect(compareNatural('第十话9', '第十一话1'), lessThan(0));
    expect(compareNatural('第十二话1', '第十一话9'), greaterThan(0));
    expect(compareNatural('第十', '第十话'), lessThan(0));
  });

  test('compareNatural sorts numeric suffixes naturally', () {
    final values = <String>['10', '1', '2', '01', '11']..sort(compareNatural);

    expect(values, <String>['1', '01', '2', '10', '11']);
  });

  test('compareNatural sorts mixed filenames naturally', () {
    final values = <String>[
      'Track 10',
      'Track 2',
      'Track 1',
      'Track 01',
      'Track 11',
    ]..sort(compareNatural);

    expect(values, <String>[
      'Track 1',
      'Track 01',
      'Track 2',
      'Track 10',
      'Track 11',
    ]);
  });

  test('numeric runs retain leading-zero and full-width tie ordering', () {
    final values = <String>[
      'Track ００b',
      'Track 00b',
      'Track 0b',
      'Track ０a',
      'Track 0a',
      'Track 0001',
      'Track １',
      'Track 01',
      'Track 1',
    ]..sort(compareNatural);
    expect(values, [
      'Track 0a',
      'Track ０a',
      'Track 0b',
      'Track 00b',
      'Track ００b',
      'Track 1',
      'Track １',
      'Track 01',
      'Track 0001',
    ]);
  });

  test('numeric runs compare beyond integer precision without parsing', () {
    final lower = 'RJ${'9' * 80}';
    final higher = 'RJ1${'0' * 80}';
    expect(compareNatural(lower, higher), lessThan(0));
    expect(compareNatural(higher, lower), greaterThan(0));
    expect(compareNatural('part02-track10', 'part2-track99'), greaterThan(0));
    expect(compareNatural('track2', 'TRACK2'), greaterThan(0));
    expect(
      compareNatural('Track2', 'track1', caseSensitive: true),
      lessThan(0),
    );
  });

  test('tree entries group folders before files and sort each naturally', () {
    final entries =
        <({bool isFolder, String name, String path})>[
          (isFolder: false, name: '10.mp3', path: '/10.mp3'),
          (isFolder: true, name: '10', path: '/10'),
          (isFolder: false, name: '2.mp3', path: '/2.mp3'),
          (isFolder: true, name: '2', path: '/2'),
          (isFolder: false, name: '01.mp3', path: '/01.mp3'),
          (isFolder: true, name: '01', path: '/01'),
        ]..sort(
          (left, right) => compareNaturalTreeEntries(
            leftIsFolder: left.isFolder,
            leftName: left.name,
            leftPath: left.path,
            rightIsFolder: right.isFolder,
            rightName: right.name,
            rightPath: right.path,
          ),
        );

    expect(entries.map((entry) => entry.name), <String>[
      '01',
      '2',
      '10',
      '01.mp3',
      '2.mp3',
      '10.mp3',
    ]);
  });

  test('compareNatural sorts Japanese titles with full-width digits', () {
    final values = <String>['トラック１０', 'トラック１１', 'トラック２', 'トラック１']
      ..sort(compareNatural);

    expect(values, <String>['トラック１', 'トラック２', 'トラック１０', 'トラック１１']);
  });

  test('compareNatural sorts Chinese chapter numerals naturally (user case)', () {
    final values = <String>[
      '第一篇 催眠音声',
      '第三篇 催眠音声',
      '第二篇 催眠音声',
      '第五篇 催眠音声',
      '第六篇 催眠音声',
      '第四篇 催眠音声',
    ]..sort(compareNatural);

    expect(values, <String>[
      '第一篇 催眠音声',
      '第二篇 催眠音声',
      '第三篇 催眠音声',
      '第四篇 催眠音声',
      '第五篇 催眠音声',
      '第六篇 催眠音声',
    ]);
  });

  test('compareNatural sorts Chinese numerals beyond ten naturally', () {
    final values = <String>[
      '第二十篇',
      '第十篇',
      '第一篇',
      '第十一篇',
      '第十二篇',
      '第二篇',
      '第九篇',
      '第一百篇',
      '第二十一篇',
    ]..sort(compareNatural);

    expect(values, <String>[
      '第一篇',
      '第二篇',
      '第九篇',
      '第十篇',
      '第十一篇',
      '第十二篇',
      '第二十篇',
      '第二十一篇',
      '第一百篇',
    ]);
  });

  test('compareNatural sorts mixed Arabic and Chinese numerals naturally', () {
    final values = <String>[
      '第10篇',
      '第2篇',
      '第一篇',
      '第四篇',
      '第3篇',
    ]..sort(compareNatural);

    expect(values, <String>[
      '第一篇',
      '第2篇',
      '第3篇',
      '第四篇',
      '第10篇',
    ]);
  });

  test('compareNatural sorts Japanese kanji numerals naturally', () {
    final values = <String>[
      '第拾話',
      '第壱話',
      '第参話',
      '第弐話',
      '第拾壱話',
    ]..sort(compareNatural);

    expect(values, <String>[
      '第壱話',
      '第弐話',
      '第参話',
      '第拾話',
      '第拾壱話',
    ]);
  });

  test('compareNatural sorts Chinese enumerated lists naturally', () {
    final values = <String>[
      '十、总结',
      '一、前言',
      '三、高潮',
      '二、发展',
      '十一、附录',
    ]..sort(compareNatural);

    expect(values, <String>[
      '一、前言',
      '二、发展',
      '三、高潮',
      '十、总结',
      '十一、附录',
    ]);
  });

  test(
    'compareNatural is antisymmetric and transitive across mixed digit representations',
    () {
      const samples = <String>[
        '1',
        '１',
        '01',
        '０１',
        '一',
        '壹',
        '零一',
        '1a',
        '1b',
        '１a',
        '01a',
        '一a',
        '一b',
        '壹a',
        '2',
        'a',
        '十',
        '十a',
        '十b',
        '零十',
        '零十a',
        '一〇',
      ];

      for (final a in samples) {
        expect(compareNatural(a, a), 0, reason: 'reflexive: $a');
        for (final b in samples) {
          final ab = compareNatural(a, b);
          final ba = compareNatural(b, a);
          expect(ab.sign, -ba.sign, reason: 'antisymmetric: $a vs $b');
          if (ab <= 0) {
            for (final c in samples) {
              final bc = compareNatural(b, c);
              if (bc <= 0) {
                final ac = compareNatural(a, c);
                expect(
                  ac,
                  ab < 0 || bc < 0 ? lessThan(0) : 0,
                  reason: 'transitive: $a <= $b <= $c',
                );
              }
            }
          }
        }
      }
    },
  );
}
