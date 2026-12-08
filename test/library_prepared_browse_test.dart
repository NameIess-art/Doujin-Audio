import 'dart:async';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:doujin_audio/features/library/presentation/library_view_models.dart';
import 'package:doujin_audio/features/library/presentation/work_detail_entries.dart';
import 'package:flutter_test/flutter_test.dart';

LibraryWorkRecord work(
  int index, {
  List<LibraryWorkEntry> entries = const [],
}) => LibraryWorkRecord(
  target: AudioDetailTarget.libraryRootFolder('C:/Library/Work $index'),
  sourceRoot: 'C:/Library',
  title: 'Work $index',
  trackCount: 1,
  durationMs: 1234,
  hasSubtitle: true,
  sourceFingerprint: 'version 1',
  entries: entries,
);

void main() {
  test(
    'prepared card pages preserve sorted target order and bound retention',
    () async {
      final works = List.generate(400, work).reversed.toList();
      final queries = <List<AudioDetailTarget>>[];
      final pager = LibraryWorkPageCache(
        targets: works.map((entry) => entry.target).toList(),
        loadPage: (targets) async {
          queries.add(targets);
          return targets
              .map(
                (target) => works.firstWhere((work) => work.target == target),
              )
              .toList();
        },
      );
      await pager.prepare(319);
      expect(
        queries.single,
        works.sublist(280, 320).map((entry) => entry.target),
      );
      expect(pager.peek(319)?.title, works[319].title);
      await pager.prepare(281);
      expect(queries, hasLength(1));
      for (var page = 0; page < 7; page++) {
        await pager.prepare(page * 40);
      }
      expect(pager.cachedPageCount, 6);
      expect(pager.peek(319), isNull);
      await pager.prepare(319);
      expect(pager.peek(319)?.target, works[319].target);
      pager.dispose();
    },
  );

  test(
    'prepared page requests coalesce and disposed results are discarded',
    () async {
      final completer = Completer<List<LibraryWorkRecord>>();
      var calls = 0;
      final pager = LibraryWorkPageCache(
        targets: [work(0).target],
        loadPage: (_) {
          calls++;
          return completer.future;
        },
      );
      final first = pager.prepare(0);
      final second = pager.prepare(0);
      expect(calls, 1);
      pager.dispose();
      completer.complete([work(0)]);
      await Future.wait([first, second]);
      expect(pager.cachedPageCount, 0);
    },
  );

  test(
    'indexed detail reads one parent and reuses the completed directory',
    () async {
      const opaqueAudio = 'content://provider/tree/root/document/opaque_92';
      const entries = [
        LibraryWorkEntry(
          sourcePath: opaqueAudio,
          relativePath: 'Audio/Track 2.wav',
          parentPath: 'Audio',
          name: 'Track 2.wav',
          kind: LibraryWorkEntryKind.audio,
          durationMs: 1234,
          sizeBytes: 98765,
        ),
        LibraryWorkEntry(
          sourcePath: 'content://provider/tree/root/document/opaque_37',
          displayPath: 'C:/Cache/original.jpg',
          thumbnailPath: 'C:/Cache/thumb.jpg',
          relativePath: 'Audio/cover.jpg',
          parentPath: 'Audio',
          name: 'cover.jpg',
          kind: LibraryWorkEntryKind.image,
        ),
      ];
      final requestedParents = <String>[];
      var completeReads = 0;
      final source = IndexedLocalWorkDirectory(
        work: work(0),
        loadEntries: (parent) async {
          requestedParents.add(parent);
          return entries;
        },
        loadCompleteEntries: () async {
          completeReads++;
          return entries;
        },
      );
      final path = source.atPath(['Audio']);
      final directory = await path.load();
      final rows = directory.entriesAt(['Audio']);
      expect(requestedParents, ['Audio']);
      expect(completeReads, 0);
      expect(rows.first.track?.path, opaqueAudio);
      expect(rows.first.duration, const Duration(milliseconds: 1234));
      expect(rows.last.thumbnailPath, 'C:/Cache/thumb.jpg');
      expect(rows.last.fullPathOrUrl, entries.last.sourcePath);
      expect(rows.last.imageItem?.path, 'C:/Cache/original.jpg');
      expect(directory.hasSubtitle, isTrue);
      expect(await path.load(), same(directory));
      expect(requestedParents, ['Audio']);
      await source.loadComplete();
      await source.loadComplete();
      expect(completeReads, 1);
    },
  );
}
