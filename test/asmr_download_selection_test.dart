import 'package:flutter_test/flutter_test.dart';

import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_selection.dart';

void main() {
  AsmrTrackFile folder(
    String title,
    String relativePath, {
    List<AsmrTrackFile> children = const <AsmrTrackFile>[],
  }) {
    return AsmrTrackFile(
      hash: relativePath,
      title: title,
      type: 'folder',
      streamUrl: null,
      downloadUrl: null,
      lowQualityUrl: null,
      duration: Duration.zero,
      size: 0,
      children: children,
      workId: 1,
      workTitle: 'Work',
      sourceId: 'RJ000000',
      relativePath: relativePath,
    );
  }

  AsmrTrackFile file(String title, String relativePath, {int size = 1024}) {
    return AsmrTrackFile(
      hash: relativePath,
      title: title,
      type: 'audio',
      streamUrl: 'https://example.com/$relativePath',
      downloadUrl: 'https://example.com/$relativePath',
      lowQualityUrl: null,
      duration: const Duration(minutes: 1),
      size: size,
      children: const <AsmrTrackFile>[],
      workId: 1,
      workTitle: 'Work',
      sourceId: 'RJ000000',
      relativePath: relativePath,
    );
  }

  test('empty subtrees never participate in selection', () {
    final empty = folder('Empty', 'Empty');
    final emptyOnly = AsmrDownloadSelectionModel([empty]);
    emptyOnly.toggleAll(true);
    expect(emptyOnly.allSelectionState, isFalse);
    expect(emptyOnly.selectedDownloadRoots(), isEmpty);

    final model = AsmrDownloadSelectionModel([
      empty,
      folder('Disc', 'Disc', children: [
        folder('Extras', 'Disc/Extras', children: [
          folder('Empty', 'Disc/Extras/Empty'),
        ]),
        file('A.mp3', 'Disc/A.mp3'),
        file('B.wav', 'Disc/B.wav'),
      ]),
    ]);
    model.togglePath('Disc/Extras', true);
    expect(model.allSelectionState, isFalse);
    model.togglePath('Disc/A.mp3', true);
    expect(model.allSelectionState, isNull);
    model.toggleGroup(AsmrDownloadFileGroup.wav);
    expect(model.stateForPath('Disc'), isTrue);
    expect(model.allSelectionState, isTrue);
    model.toggleAll(false);
    model.toggleAll(true);
    expect(model.stateForPath('Empty'), isFalse);
    expect(model.stateForPath('Disc/Extras'), isFalse);
    expect(model.stateForPath('Disc/Extras/Empty'), isFalse);
    expect(model.selectedLeafCount(), 2);
    expect(model.selectedDownloadRoots().single.relativePath, 'Disc');
  });

  test(
    'large prepared works retain an editable selection and size summary',
    () async {
      final work = AsmrWork.fromJson(const {'id': 1, 'title': 'Large work'});
      final selection = await AsmrDownloadSelectionModel.prepareForWork(work, [
        folder(
          'Disc',
          'Disc',
          children: [
            for (var i = 0; i < 140; i++) file('Track $i.mp3', 'Disc/$i.mp3'),
            file('Unknown.wav', 'Disc/Unknown.wav', size: 0),
          ],
        ),
      ]);
      expect(selection.rootNodes.single.track.title, 'Large work');
      selection.toggleGroup(AsmrDownloadFileGroup.mp3);
      expect(selection.stateForPath('Disc/139.mp3'), isTrue);
      expect(selection.stateForPath('Disc'), isNull);
      expect(selection.selectedSummary(), (
        leafCount: 140,
        totalSizeBytes: 140 * 1024,
        hasUnknownSize: false,
      ));
      selection.togglePath('Disc/Unknown.wav', true);
      expect(selection.stateForPath('Disc'), isTrue);
      expect(selection.selectedSummary().hasUnknownSize, isTrue);
    },
  );

  test(
    'file groups share selection across nested folders and manual edits',
    () {
      final model = AsmrDownloadSelectionModel([
        folder(
          'Root',
          'Root',
          children: [
            file('First.MP3', 'Root/First.MP3'),
            file('Cover.JPG', 'Root/Cover.JPG'),
            file('Manual.PDF', 'Root/Manual.PDF'),
            file('Clip.mp4', 'Root/Clip.mp4'),
            folder(
              'Disc',
              'Root/Disc',
              children: [
                file('Second.mp3', 'Root/Disc/Second.mp3'),
                file('Track.WAV', 'Root/Disc/Track.WAV'),
                file('Info.TXT', 'Root/Disc/Info.TXT', size: 0),
                file('Caption.srt', 'Root/Disc/Caption.srt'),
              ],
            ),
          ],
        ),
      ]);
      const mp3 = AsmrDownloadFileGroup.mp3;

      model.togglePath('Root/First.MP3', true);
      expect(model.groupSelection(mp3), isFalse);
      expect(model.selectedSummary().leafCount, 1);
      model.toggleGroup(mp3);
      expect(model.groupSelection(mp3), isTrue);
      expect(model.stateForPath('Root/Disc'), isNull);
      expect(model.selectedSummary(), (
        leafCount: 2,
        totalSizeBytes: 2048,
        hasUnknownSize: false,
      ));

      for (final group in [
        AsmrDownloadFileGroup.image,
        AsmrDownloadFileGroup.wav,
        AsmrDownloadFileGroup.txt,
        AsmrDownloadFileGroup.pdf,
      ]) {
        model.toggleGroup(group);
        expect(model.groupSelection(group), isTrue);
      }
      model.toggleGroup(mp3);
      expect(model.groupSelection(mp3), isFalse);
      expect(model.selectedDownloadRoots().map((file) => file.relativePath), [
        'Root/Cover.JPG',
        'Root/Manual.PDF',
        'Root/Disc/Track.WAV',
        'Root/Disc/Info.TXT',
      ]);
      expect(model.selectedSummary().hasUnknownSize, isTrue);
      expect(model.stateForPath('Root'), isNull);

      model.togglePath('Root', true);
      expect(model.stateForPath('Root'), isTrue);
      expect(model.stateForPath('Root/Disc'), isTrue);
      expect(model.selectedDownloadRoots().single.relativePath, 'Root');
      model.togglePath('Root', false);
      expect(model.stateForPath('Root'), isFalse);
      expect(model.selectedSummary().leafCount, 0);
    },
  );

  test('unknown sizes follow selected files and partial folder selection', () {
    final model = AsmrDownloadSelectionModel([
      folder('Disc', 'Disc', children: [
        file('Known', 'Disc/known.mp3'),
        file('Unknown', 'Disc/unknown.m4a', size: 0),
      ]),
    ]);
    expect(model.rootNodes.single.hasUnknownSize, isTrue);
    expect(model.selectedHasUnknownSize(), isFalse);
    model.togglePath('Disc', true);
    expect(model.selectedHasUnknownSize(), isTrue);
    expect(model.selectedTotalSizeBytes(), 1024);
    model.togglePath('Disc/unknown.m4a', false);
    expect(model.selectedHasUnknownSize(), isFalse);
    expect(model.selectedLeafCount(), 1);
    model.togglePath('Disc', false);
    expect(model.selectedHasUnknownSize(), isFalse);
  });

  test(
    'selecting a folder cascades to descendants and prunes selected roots',
    () {
      final tree = <AsmrTrackFile>[
        folder(
          'Disc 1',
          'Disc 1',
          children: [
            file('Track 1', 'Disc 1/Track 1.mp3'),
            file('Track 2', 'Disc 1/Track 2.mp3'),
            folder('Bonus', 'Disc 1/Bonus'),
          ],
        ),
      ];
      final model = AsmrDownloadSelectionModel(tree);

      model.togglePath('Disc 1', true);
      expect(model.stateForPath('Disc 1'), true);
      expect(model.stateForPath('Disc 1/Track 1.mp3'), true);
      expect(model.stateForPath('Disc 1/Bonus'), false);
      expect(model.selectedLeafCount(), 2);
      expect(
        model.selectedDownloadRoots().map((node) => node.relativePath),
        equals(<String>['Disc 1']),
      );

      model.togglePath('Disc 1/Track 1.mp3', false);
      expect(model.stateForPath('Disc 1'), null);
      expect(model.stateForPath('Disc 1/Track 1.mp3'), false);
      expect(model.stateForPath('Disc 1/Track 2.mp3'), true);
      expect(
        model.selectedDownloadRoots().map((node) => node.relativePath),
        equals(<String>['Disc 1/Track 2.mp3']),
      );
    },
  );

  test('selectedTotalSizeBytes sums selected files only', () {
    final tree = <AsmrTrackFile>[
      folder(
        'Root',
        'Root',
        children: [
          file('Track 1', 'Root/Track 1.mp3'),
          folder(
            'Images',
            'Root/Images',
            children: [
              file('Cover.png', 'Root/Images/Cover.png', size: 2048),
              file('Booklet.png', 'Root/Images/Booklet.png', size: 4096),
            ],
          ),
          file('Readme.txt', 'Root/Readme.txt', size: 512),
        ],
      ),
    ];
    final model = AsmrDownloadSelectionModel(tree);

    model.togglePath('Root/Images', true);
    model.togglePath('Root/Readme.txt', true);

    expect(model.selectedLeafCount(), 3);
    expect(model.selectedTotalSizeBytes(), 6656);

    model.togglePath('Root/Images/Cover.png', false);

    expect(model.selectedLeafCount(), 2);
    expect(model.selectedTotalSizeBytes(), 4608);
  });

  test(
    'cached subtree sizes include nested files independently of selection',
    () {
      final model = AsmrDownloadSelectionModel([
        folder(
          'Root',
          'Root',
          children: [
            file('Track', 'Root/Track', size: 512),
            folder(
              'Nested',
              'Root/Nested',
              children: [file('Cover', 'Root/Nested/Cover', size: 2048)],
            ),
            folder('Empty', 'Root/Empty'),
          ],
        ),
      ]);
      final root = model.rootNodes.single;
      expect(root.totalSizeBytes, 2560);
      expect(root.children[0].totalSizeBytes, 512);
      expect(root.children[1].totalSizeBytes, 2048);
      expect(root.children[2].totalSizeBytes, 0);
      model.togglePath('Root', true);
      expect(model.selectedTotalSizeBytes(), 2560);
      model.togglePath('Root/Nested/Cover', false);
      expect(model.selectedTotalSizeBytes(), 512);
      expect(root.totalSizeBytes, 2560);
      model.togglePath('Root', false);
      expect(model.selectedTotalSizeBytes(), 0);
      expect(root.totalSizeBytes, 2560);
    },
  );

  test(
    'selected leaf counts reuse subtree totals across rebuilds and selection changes',
    () {
      var folderReads = 0;
      final root = _CountingTrackFile(
        'Root',
        folder: true,
        onFolderRead: () => folderReads++,
        children: [
          for (var i = 0; i < 2000; i++)
            _CountingTrackFile(
              'Root/$i.mp3',
              onFolderRead: () => folderReads++,
            ),
          _CountingTrackFile(
            'Root/Empty',
            folder: true,
            onFolderRead: () => folderReads++,
          ),
        ],
      );
      final model = AsmrDownloadSelectionModel([root])
        ..togglePath('Root', true);

      expect(model.selectedLeafCount(), 2000);
      final initialReads = folderReads;
      expect(initialReads, greaterThanOrEqualTo(2001));
      expect(model.selectedLeafCount(), 2000);
      expect(folderReads, initialReads);

      model.togglePath('Root/0.mp3', false);
      expect(model.stateForPath('Root'), isNull);
      expect(model.selectedLeafCount(), 1999);
      expect(folderReads, initialReads);
      model.togglePath('Root/0.mp3', null);
      expect(model.stateForPath('Root'), isTrue);
      expect(model.selectedLeafCount(), 2000);
      expect(folderReads, initialReads);

      model.togglePath('Root', false);
      expect(model.selectedLeafCount(), 0);
      model.togglePath('Root/Empty', true);
      expect(model.selectedLeafCount(), 0);
      model.togglePath('Root/0.mp3', true);
      expect(model.selectedLeafCount(), 1);
      model.togglePath('Root', true);
      expect(model.selectedLeafCount(), 2000);
      expect(folderReads, initialReads);
    },
  );

  test(
    'selecting a leaf selects its direct parent and keeps higher ancestors indeterminate',
    () {
      final tree = <AsmrTrackFile>[
        folder(
          'Root',
          'Root',
          children: [
            folder(
              'Disc 1',
              'Root/Disc 1',
              children: [file('Track 1', 'Root/Disc 1/Track 1.mp3')],
            ),
            folder(
              'Disc 2',
              'Root/Disc 2',
              children: [file('Track 2', 'Root/Disc 2/Track 2.mp3')],
            ),
          ],
        ),
      ];
      final model = AsmrDownloadSelectionModel(tree);

      model.togglePath('Root/Disc 1/Track 1.mp3', true);
      expect(model.stateForPath('Root'), null);
      expect(model.stateForPath('Root/Disc 1'), true);
      expect(model.stateForPath('Root/Disc 1/Track 1.mp3'), true);
      expect(
        model.selectedDownloadRoots().map((node) => node.relativePath),
        equals(<String>['Root/Disc 1']),
      );
    },
  );

  test(
    'file groups support flac, m4a, subtitle counts and select-all controls',
    () {
      final model = AsmrDownloadSelectionModel([
        folder(
          'Disc',
          'Disc',
          children: [
            file('01.flac', 'Disc/01.flac'),
            file('02.flac', 'Disc/02.flac'),
            file('03.m4a', 'Disc/03.m4a'),
            file('01.lrc', 'Disc/01.lrc', size: 128),
            file('02.vtt', 'Disc/02.vtt', size: 128),
            file('03.srt', 'Disc/03.srt', size: 128),
          ],
        ),
      ]);

      expect(model.groupStats(AsmrDownloadFileGroup.flac), (
        selectedCount: 0,
        totalCount: 2,
      ));
      expect(model.groupStats(AsmrDownloadFileGroup.m4a), (
        selectedCount: 0,
        totalCount: 1,
      ));
      expect(model.groupStats(AsmrDownloadFileGroup.subtitle), (
        selectedCount: 0,
        totalCount: 3,
      ));
      expect(model.allSelectionState, isFalse);

      model.togglePath('Disc/01.flac', true);
      expect(model.groupStats(AsmrDownloadFileGroup.flac), (
        selectedCount: 1,
        totalCount: 2,
      ));
      expect(model.groupSelection(AsmrDownloadFileGroup.flac), isFalse);
      expect(model.allSelectionState, isNull);

      model.toggleGroup(AsmrDownloadFileGroup.flac);
      expect(model.groupStats(AsmrDownloadFileGroup.flac), (
        selectedCount: 2,
        totalCount: 2,
      ));
      expect(model.groupSelection(AsmrDownloadFileGroup.flac), isTrue);

      model.toggleGroup(AsmrDownloadFileGroup.subtitle);
      expect(model.groupStats(AsmrDownloadFileGroup.subtitle), (
        selectedCount: 3,
        totalCount: 3,
      ));

      model.toggleAll(true);
      expect(model.allSelectionState, isTrue);
      expect(model.selectedLeafCount(), 6);

      model.toggleAll(false);
      expect(model.allSelectionState, isFalse);
      expect(model.selectedLeafCount(), 0);
    },
  );
}

class _CountingTrackFile extends AsmrTrackFile {
  _CountingTrackFile(
    String path, {
    bool folder = false,
    super.children = const [],
    required this.onFolderRead,
  }) : super(
         hash: path,
         title: path,
         type: folder ? 'folder' : 'audio',
         streamUrl: null,
         downloadUrl: null,
         lowQualityUrl: null,
         duration: Duration.zero,
         size: 0,
         workId: 1,
         workTitle: 'Work',
         sourceId: 'RJ000000',
         relativePath: path,
       );

  final void Function() onFolderRead;

  @override
  bool get isFolder {
    onFolderRead();
    return super.isFolder;
  }
}
