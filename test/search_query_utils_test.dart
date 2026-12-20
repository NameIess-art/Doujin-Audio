import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/media/search_query_utils.dart';

void main() {
  test('search text retains field boundaries and folds Unicode whitespace', () {
    final text = normalizeSearchText([
      '  Soft Rain  ',
      '',
      '夜\t \n風\u3000森',
      'A  B\u00a0C',
    ]);
    expect(text, 'soft rain\n\n夜 風 森\na b c');
    expect(
      matchesNormalizedSearchText(text, (all: ['rain 夜'], any: [])),
      isFalse,
    );
    expect(
      matchesNormalizedSearchText(text, (all: ['夜'], any: ['x', 'b c'])),
      isTrue,
    );
  });

  test(
    'metadata filters include their boundaries and exclude unknown values',
    () {
      final SearchFilters filters = (
        hasSubtitle: null,
        minimumRating: 4.5,
        minimumUserRating: null,
        listenStatus: null,
        minimumDuration: const Duration(minutes: 30),
        maximumDuration: null,
        firstReleaseDate: null,
        lastReleaseDate: DateTime(2024, 5, 13),
      );
      expect(canSubmitSearch('', filters), isTrue);
      expect(canSubmitSearch('unclosed(', filters), isFalse);
      bool matches({
        double? rating = 4.5,
        Duration? duration = const Duration(minutes: 30),
        DateTime? date,
      }) => matchesSearchMetadata(
        filters,
        rating: rating,
        duration: duration,
        releaseDate: date,
      );
      expect(matches(date: DateTime.utc(2024, 5, 13, 23, 59)), isTrue);
      expect(
        matches(date: DateTime(1999), duration: const Duration(hours: 4)),
        isTrue,
      );
      expect(matches(date: DateTime(2024, 5, 14)), isFalse);
      expect(matches(date: DateTime(2024, 5, 13), rating: 4.49), isFalse);
      expect(matches(date: DateTime(2024, 5, 13), duration: null), isFalse);
      expect(matches(), isFalse);
      expect(matchesSearchMetadata(emptySearchFilters), isTrue);
    },
  );

  test(
    'element search round-trips phrases, groups and literal punctuation',
    () {
      final query = parseSearchElements(
        r'耳语、Soft Rain（海浪）(Forest) Work\(live\) A\/B',
      );
      expect(query?.all, ['耳语', 'Soft Rain', 'Work(live) A/B']);
      expect(query?.any, ['海浪', 'Forest']);
      expect(
        formatSearchElements(query!),
        r'耳语, Soft Rain, Work\(live\) A\/B （海浪）（Forest）',
      );
      expect(
        searchElementBranches('Rain（Ocean）（Forest）').map(searchElementKeyword),
        ['Rain Ocean', 'Rain Forest'],
      );
      expect(searchElementBranches('(Ocean)').map(searchElementKeyword), [
        'Ocean',
      ]);
      expect(parseSearchElements(legacySearchElements('Work(live)'))?.all, [
        'Work(live)',
      ]);
      for (final invalid in [
        'Work(',
        'Work（)',
        '()',
        '(  )',
        '((Work))',
        'Work)',
      ]) {
        expect(parseSearchElements(invalid), isNull);
      }
    },
  );

  test('canonical queries retain AND boundaries and deduplicate phrases', () {
    expect(
      canonicalSearchQuery(' SOFT   Rain / 海浪，soft rain '),
      'SOFT Rain, 海浪',
    );
    expect(canonicalSearchQuery(' , /， '), isEmpty);
  });

  test('toggling a suggestion moves it between groups or removes it', () {
    final draft = parseSearchElements('Soft Rain（Ocean）')!;
    expect(
      toggleSearchElement(draft, 'Ocean', matchAll: true),
      'Soft Rain, Ocean',
    );
    expect(
      toggleSearchElement(draft, 'Soft Rain', matchAll: false),
      '（Ocean）（Soft Rain）',
    );
    expect(toggleSearchElement(draft, 'Ocean', matchAll: false), 'Soft Rain');
  });

  test('normalizeSearchQuery joins comma and slash separated terms', () {
    expect(
      normalizeSearchQuery('rain\uFF0Cocean/forest,  noise'),
      'rain ocean forest noise',
    );
  });

  test('extractSearchTerms keeps plain spaces as a single phrase', () {
    expect(extractSearchTerms('soft rain'), <String>['soft rain']);
  });
}
