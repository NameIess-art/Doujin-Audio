import 'dart:io';

import 'package:doujin_audio/core/media/audio_detail.dart';
import 'package:doujin_audio/core/media/music_track.dart';
import 'package:doujin_audio/core/platform/file_cache_platform_gateway.dart';
import 'package:doujin_audio/features/library/application/audio_detail_repository.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_work_preparation_service.dart';
import 'package:doujin_audio/features/library/application/work_text_service.dart';
import 'package:doujin_audio/features/library/domain/library_node.dart';
import 'package:doujin_audio/features/library/domain/library_work_index.dart';
import 'package:flutter_test/flutter_test.dart';

class _Files extends Fake implements WorkTextService {
  int reads = 0;
  bool fail = false;
  @override
  Future<({List<WorkTextFile> texts, List<CoverImageReference> images})>
  prepareWorkFiles(
    String folderPath, {
    List<Map<String, Object?>>? sources,
  }) async {
    reads++;
    if (fail) throw const FileSystemException('Permission denied');
    return (
      texts: [
        WorkTextFile(
          name: 'script.txt',
          relativePath: 'notes/script.txt',
          path: '$folderPath/notes/script.txt',
          fileSizeBytes: 10,
        ),
        WorkTextFile(
          name: 'voice.srt',
          relativePath: 'voice.srt',
          path: '$folderPath/voice.srt',
        ),
      ],
      images: [
        CoverImageReference(
          displayPath: '$folderPath/gallery/cover.jpg',
          sourcePath: '$folderPath/gallery/cover.jpg',
        ),
      ],
    );
  }
}

class _Covers extends Fake implements CoverArtworkCacheService {
  int lookups = 0;
  int thumbnails = 0;
  String? resolvedFolderCover;
  @override
  Future<String?> futureForFolder(String folderPath) async {
    lookups++;
    return resolvedFolderCover;
  }

  @override
  Future<String?> prepareLibraryThumbnail(
    String source, {
    required int maxEdge,
    int? sizeBytes,
    int? modifiedAtMs,
  }) async {
    thumbnails++;
    return null;
  }
}

class _OpaqueFiles extends WorkTextService {
  _OpaqueFiles()
    : super(discoverImages: (_) async => fail('Duplicate image traversal'));
  static const root = 'content://provider/tree/root/document/opaque-root';
  static const folder = 'content://provider/tree/root/document/id-22';
  static const audio = 'content://provider/tree/root/document/id-77';
  @override
  Future<List<Map<String, Object?>>> prepareWorkSourcePaths(
    String folderPath,
  ) async => [
    {'path': folder, 'relativePath': '音声', 'isDirectory': true},
    {'path': audio, 'relativePath': '音声/01.wav', 'isDirectory': false},
    {
      'path': 'content://provider/tree/root/document/id-9',
      'relativePath': '音声/01%2Esrt',
      'displayName': '01.srt',
      'isWorkText': true,
    },
    {
      'path': 'content://provider/tree/root/document/id-8',
      'relativePath': '音声/art.jpg',
      'isImage': true,
      'sizeBytes': 45,
      'modifiedAtMs': 123,
    },
    {
      'path': 'content://provider/tree/root/document/id-10',
      'relativePath': '音声/notes.md',
      'displayName': 'notes.md',
      'isWorkText': true,
      'sizeBytes': 42,
    },
  ];
}

void main() {
  test(
    'opaque SAF folders retain actual provider URIs and displayed paths',
    () async {
      final service = LibraryWorkPreparationService(
        workTextService: _OpaqueFiles(),
        coverArtwork: _Covers(),
      );
      final work = FolderNode('作品', _OpaqueFiles.root)
        ..addChild(
          TrackNode(
            MusicTrack(
              path: _OpaqueFiles.audio,
              displayName: '01.wav',
              groupKey: _OpaqueFiles.folder,
              groupTitle: '音声',
              groupSubtitle: '',
              isSingle: false,
            ),
          ),
        );
      final result = await service.prepare(
        work: work,
        detail: AudioDetail.empty(
          AudioDetailTarget.libraryRootFolder(work.path),
        ),
        sourceRoot: _OpaqueFiles.root,
        isCurrent: () => true,
      );
      final folder = result.entries.singleWhere(
        (entry) => entry.kind == LibraryWorkEntryKind.folder,
      );
      expect(folder.sourcePath, _OpaqueFiles.folder);
      expect(folder.relativePath, '音声');
      final audio = result.entries.singleWhere(
        (entry) => entry.kind == LibraryWorkEntryKind.audio,
      );
      expect(audio.sourcePath, _OpaqueFiles.audio);
      expect(audio.relativePath, '音声/01.wav');
      expect(audio.parentPath, '音声');
      expect(result.hasSubtitle, isTrue);
      final textEntries = result.entries
          .where((entry) => entry.kind == LibraryWorkEntryKind.text)
          .toList();
      expect(textEntries.map((entry) => entry.name), ['01.srt', 'notes.md']);
      final text = textEntries.singleWhere((entry) => entry.name == 'notes.md');
      expect(text.sizeBytes, 42);
      expect(text.sourcePath, 'content://provider/tree/root/document/id-10');
      final subtitle = textEntries.singleWhere(
        (entry) => entry.name == '01.srt',
      );
      expect(subtitle.sourcePath, 'content://provider/tree/root/document/id-9');
      final image = result.entries.singleWhere(
        (e) => e.kind == LibraryWorkEntryKind.image,
      );
      expect(image.name, 'art.jpg');
      expect(image.sourcePath, 'content://provider/tree/root/document/id-8');
      expect(image.displayPath, isNull);
      expect(image.modifiedAtMs, 123);
    },
  );
  test('prepares directory, file metadata and explicit absence once', () async {
    final files = _Files();
    final covers = _Covers();
    final service = LibraryWorkPreparationService(
      workTextService: files,
      coverArtwork: covers,
    );
    final track = MusicTrack(
      path: 'C:/Library/Work/Audio/02.wav',
      displayName: '02.wav',
      groupKey: 'C:/Library/Work/Audio',
      groupTitle: 'Audio',
      groupSubtitle: '',
      isSingle: false,
      duration: const Duration(seconds: 12),
      fileSizeBytes: 120,
    );
    final work = FolderNode('Work', 'C:/Library/Work')
      ..addChild(TrackNode(track));
    final detail = AudioDetail.empty(
      AudioDetailTarget.libraryRootFolder(work.path),
    );
    final first = await service.prepare(
      work: work,
      detail: detail,
      sourceRoot: 'C:/Library',
      isCurrent: () => true,
    );
    expect(first.trackCount, 1);
    expect(first.durationMs, 12000);
    expect(first.hasSubtitle, isTrue);
    expect(first.coverPath, isNull);
    expect(
      first.entries
          .where((entry) => entry.kind == LibraryWorkEntryKind.folder)
          .map((e) => e.relativePath),
      ['Audio', 'gallery', 'notes'],
    );
    final audio = first.entries.singleWhere(
      (entry) => entry.kind == LibraryWorkEntryKind.audio,
    );
    expect(audio.parentPath, 'Audio');
    expect(audio.durationMs, 12000);
    expect(audio.sizeBytes, 120);
    expect(first.entries.any((entry) => entry.name == 'voice.srt'), isTrue);

    final second = await service.prepare(
      work: work,
      detail: detail,
      sourceRoot: 'C:/Library',
      isCurrent: () => true,
      previous: first,
    );
    expect(second.sourceFingerprint, first.sourceFingerprint);
    expect(files.reads, 1);
    expect(covers.lookups, 1);
    expect(covers.thumbnails, 1);

    final selected = detail.copyWith(
      cardCoverPath: 'content://provider/tree/root/document/selected',
      cardCoverSelected: true,
    );
    covers.resolvedFolderCover = 'C:/Cache/selected.jpg';
    final changed = await service.prepare(
      work: work,
      detail: selected,
      sourceRoot: 'C:/Library',
      isCurrent: () => true,
      // SQLite hydrates the old index row with the latest saved detail.
      previous: first.copyWith(detail: selected),
    );
    expect(changed.coverPath, 'C:/Cache/selected.jpg');
    expect(covers.lookups, 2);
    expect(covers.thumbnails, 2);
    expect(files.reads, 1);
  });

  test(
    'explicit refresh propagates discovery failure instead of returning stale files',
    () async {
      final files = _Files()..fail = true;
      final service = LibraryWorkPreparationService(
        workTextService: files,
        coverArtwork: _Covers(),
      );
      final work = FolderNode('Work', 'C:/Library/Work');
      await expectLater(
        service.prepare(
          work: work,
          detail: AudioDetail.empty(
            AudioDetailTarget.libraryRootFolder(work.path),
          ),
          sourceRoot: 'C:/Library',
          isCurrent: () => true,
          refreshFiles: true,
        ),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('cancelled preparation cannot return a ready record', () async {
    final service = LibraryWorkPreparationService(
      workTextService: _Files(),
      coverArtwork: _Covers(),
    );
    final work = FolderNode('Work', 'C:/Library/Work');
    await expectLater(
      service.prepare(
        work: work,
        detail: AudioDetail.empty(
          AudioDetailTarget.libraryRootFolder(work.path),
        ),
        sourceRoot: 'C:/Library',
        isCurrent: () => false,
      ),
      throwsA(isA<AudioDetailOperationCancelled>()),
    );
  });
}
