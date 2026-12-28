import 'dart:convert';
import 'dart:io';

import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/app/state/app_runtime_providers.dart';
import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/core/ui/cover_image_retention.dart';
import 'package:doujin_audio/core/widgets/file_tree_row.dart';
import 'package:doujin_audio/features/asmr/application/asmr_download_selection.dart';
import 'package:doujin_audio/features/asmr/domain/asmr_models.dart';
import 'package:doujin_audio/features/asmr/presentation/asmr_download_selection_tree.dart';
import 'package:doujin_audio/features/library/application/cover_artwork_cache_service.dart';
import 'package:doujin_audio/features/library/application/library_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/app_runtime_test_fixture.dart';

AsmrTrackFile _node(
  String path, {
  List<AsmrTrackFile>? children,
  String? streamUrl,
  String? downloadUrl,
}) => AsmrTrackFile(
  hash: path,
  title: path,
  type: children == null ? 'audio' : 'folder',
  streamUrl: streamUrl,
  downloadUrl: downloadUrl,
  lowQualityUrl: null,
  duration: Duration.zero,
  size: children == null ? 1024 : 0,
  children: children ?? const [],
  workId: 1,
  workTitle: 'Work',
  sourceId: 'RJ000001',
  relativePath: path,
);

Future<void> _pumpList(
  WidgetTester tester,
  AsmrDownloadSelectionModel selection, {
  bool reduceMotion = false,
  double textScale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  final language = AppLanguageProvider();
  await language.initialized;
  addTearDown(language.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appLanguageProviderInstanceProvider.overrideWithValue(language),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduceMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, setState) => AsmrDownloadSelectionList(
              selection: selection,
              onSelectionChanged: () => setState(() {}),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _jumpToEnd(WidgetTester tester, ScrollPosition position) async {
  for (var i = 0; i < 4; i++) {
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'download rows keep their height and center one or two name lines',
    (tester) async {
      setTestViewport(tester, const Size(320, 800));
      const longFolder = 'A long folder name that needs two lines';
      const longFile = 'A long audio filename that needs two lines.mp3';
      final model = AsmrDownloadSelectionModel([
        _node('Root', children: [_node('Short.mp3'), _node(longFile)]),
        _node(longFolder, children: [_node('Other.mp3')]),
      ]);
      await _pumpList(tester, model);
      final rows = find.byType(FileTreeRow);
      expect(rows, findsNWidgets(5));
      final expectedRowHeight =
          defaultTargetPlatform == TargetPlatform.android ? 48.0 : 44.0;
      for (var index = 0; index < 5; index++) {
        final row = rows.at(index);
        final title = tester.widget<FileTreeRow>(row).title;
        final textFinder = find.descendant(of: row, matching: find.text(title));
        final text = tester.widget<Text>(textFinder);
        final nameRect = tester.getRect(textFinder);
        final rowRect = tester.getRect(row);
        expect(rowRect.height, expectedRowHeight);
        expect(text.maxLines, 2);
        expect(nameRect.center.dy, closeTo(rowRect.center.dy, 0.01));
        final painter = TextPainter(
          text: TextSpan(text: title, style: text.style),
          textDirection: TextDirection.ltr,
          maxLines: 2,
          ellipsis: '…',
        )..layout(maxWidth: nameRect.width);
        expect(painter.computeLineMetrics().length, title.length > 20 ? 2 : 1);
        painter.dispose();
      }
      expect(tester.takeException(), isNull);
    },
    variant: kBothPlatforms,
  );

  testWidgets('download file type icons use work detail colors', (
    tester,
  ) async {
    final model = AsmrDownloadSelectionModel([
      _node(
        'folder',
        children: [
          _node('audio.mp3'),
          _node('notes.txt'),
          _node('cover.jpg'),
          _node('subtitle.srt'),
          _node('metadata.json'),
          _node('audio.cue'),
          _node('booklet.pdf'),
          _node('cover.bmp'),
        ],
      ),
    ]);
    await _pumpList(tester, model);
    final expected = {
      'folder': AppDesignTokens.folderIconColor,
      'audio.mp3': Theme.of(
        tester.element(find.byType(AsmrDownloadSelectionList)),
      ).colorScheme.primary,
      'notes.txt': AppDesignTokens.textFileIconColor,
      'cover.jpg': AppDesignTokens.imageFileIconColor,
      'subtitle.srt': AppDesignTokens.textFileIconColor,
      'metadata.json': AppDesignTokens.textFileIconColor,
      'audio.cue': AppDesignTokens.textFileIconColor,
      'booklet.pdf': AppDesignTokens.textFileIconColor,
      'cover.bmp': AppDesignTokens.imageFileIconColor,
    };
    for (final entry in expected.entries) {
      final row = find.ancestor(
        of: find.text(entry.key),
        matching: find.byType(FileTreeRow),
      );
      final icon = find.descendant(of: row, matching: find.byType(Icon)).first;
      expect(tester.widget<Icon>(icon).color, entry.value);
      expect(tester.widget<Icon>(icon).size, AppDesignTokens.fileEntryIconSize);
    }
    expect(find.byIcon(AppDesignTokens.audioFileIcon), findsOneWidget);
    expect(find.byIcon(AppDesignTokens.textFileIcon), findsNWidgets(5));
    expect(find.byIcon(AppDesignTokens.imageFileIcon), findsNWidgets(2));
  });

  testWidgets(
    'download image thumbnail loads from the source and remains selectable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('download_image_');
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/cover.png')
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
      const url = 'https://example.test/cover.png';
      final requests = <String>[];
      final fixture = AppRuntimeWidgetTestFixture(
        coverArtworkCacheService: CoverArtworkCacheService(
          libraryService: LibraryService(),
          remoteCoverDownloader: (source) async {
            requests.add(source);
            return file.path;
          },
        ),
      );
      addTearDown(fixture.dispose);
      final selection = AsmrDownloadSelectionModel([
        _node('cover.png', streamUrl: ' ', downloadUrl: url),
        _node('track.mp3', streamUrl: 'https://example.test/track.mp3'),
      ]);
      await tester.pumpWidget(
        fixture.build(
          Scaffold(
            body: AsmrDownloadSelectionList(
              selection: selection,
              onSelectionChanged: () {},
            ),
          ),
        ),
      );

      final row = find.widgetWithText(FileTreeRow, 'cover.png');
      final placeholder = find.descendant(
        of: row,
        matching: find.byIcon(AppDesignTokens.imageFileIcon),
      );
      expect(placeholder, findsOneWidget);
      final thumb = find.descendant(of: row, matching: find.byType(Image));
      for (
        var attempt = 0;
        attempt < 100 && thumb.evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(requests, [url]);
      expect(thumb, findsOneWidget);
      expect(tester.getSize(thumb), const Size.square(32));
      expect(
        tester.getRect(thumb).right,
        lessThan(tester.getTopLeft(find.text('cover.png')).dx),
      );
      expect(selection.stateForPath('cover.png'), isFalse);
      await tester.tap(thumb);
      expect(selection.stateForPath('cover.png'), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      releaseRetainedCoverImages();
    },
    variant: kBothPlatforms,
  );

  testWidgets('download rows show invariant subtree sizes and shared shape', (
    tester,
  ) async {
    final model = AsmrDownloadSelectionModel([
      _node('root', children: [_node('one'), _node('two')]),
    ]);
    await _pumpList(tester, model);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(find.text('1.0 KB'), findsNWidgets(2));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    expect(find.byType(Checkbox), findsNWidgets(3));
    expect(
      tester.getSize(find.byType(Checkbox).first),
      Size.square(isAndroid ? 48 : 36),
    );
    expect(
      tester.getSize(find.byType(FileTreeRow).first).height,
      isAndroid ? 48 : 44,
    );
    final rows = find.byType(FileTreeRow);
    for (var index = 0; index < 3; index++) {
      expect(tester.getSize(rows.at(index)).height, isAndroid ? 48 : 44);
      if (index > 0) {
        expect(
          tester.getRect(rows.at(index)).top,
          tester.getRect(rows.at(index - 1)).bottom,
        );
      }
    }
    final ink = tester.widget<InkWell>(
      find
          .descendant(
            of: find.byType(FileTreeRow).first,
            matching: find.byType(InkWell),
          )
          .first,
    );
    expect(ink.borderRadius, FileTreeRow.borderRadius);
    await tester.tap(find.text('one'));
    await tester.pumpAndSettle();
    expect(model.stateForPath('root'), isNull);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(model.selectedTotalSizeBytes(), 1024);

    if (isAndroid) {
      // Collapse folder, then tap near the boundary of its 48x48 checkbox:
      // selection must toggle without expanding the folder.
      await tester.tap(find.text('root'));
      await tester.pumpAndSettle();
      expect(find.text('one'), findsNothing);
      final folderCheckbox = find.byType(Checkbox).first;
      final checkboxRect = tester.getRect(folderCheckbox);
      expect(checkboxRect.size, const Size.square(48));
      final before = model.stateForPath('root');
      await tester.tapAt(checkboxRect.topLeft + const Offset(3, 3));
      await tester.pumpAndSettle();
      expect(model.stateForPath('root'), isNot(before));
      expect(find.text('one'), findsNothing);
    }
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'adjacent folders keep their own opening and closing progress',
      (tester) async {
        final model = AsmrDownloadSelectionModel([
          _node(
            'root',
            children: [
              _node('A', children: [_node('a1')]),
              _node('B', children: [_node('b1')]),
            ],
          ),
        ]);
        await _pumpList(tester, model);
        final child = find.byKey(const ValueKey('asmr_download_node_a1'));
        final row = find
            .ancestor(of: child, matching: find.byType(SizeTransition))
            .first;

        await tester.tap(find.text('A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final openingHeight = tester.getSize(row).height;
        final fullHeight = tester.getSize(child).height;
        expect(openingHeight, inExclusiveRange(0, fullHeight));
        await tester.tap(find.text('B'));
        await tester.pump();
        expect(tester.getSize(row).height, closeTo(openingHeight, 0.001));
        await tester.pumpAndSettle();
        expect(tester.getSize(row).height, fullHeight);

        await tester.tap(find.text('A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        final closingHeight = tester.getSize(row).height;
        expect(closingHeight, inExclusiveRange(0, fullHeight));
        await tester.tap(find.text('B'));
        await tester.pump();
        expect(tester.getSize(row).height, closeTo(closingHeight, 0.001));
        await tester.pumpAndSettle();
        expect(child, findsNothing);
        expect(find.text('b1'), findsNothing);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download rows fit deep folders with large text on $platform',
      (tester) async {
        setTestViewport(tester, const Size(320, 600));
        var roots = [_node('long audio file name.mp3')];
        for (var depth = 8; depth >= 0; depth--) {
          roots = [_node('folder$depth', children: roots)];
        }
        final model = AsmrDownloadSelectionModel(roots);
        await _pumpList(tester, model, textScale: 2);
        for (var depth = 1; depth <= 8; depth++) {
          await tester.scrollUntilVisible(find.text('folder$depth'), 100);
          await tester.ensureVisible(find.text('folder$depth'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('folder$depth'));
          await tester.pumpAndSettle();
        }
        await tester.scrollUntilVisible(
          find.text('long audio file name.mp3'),
          100,
        );
        await tester.ensureVisible(find.text('long audio file name.mp3'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.text('long audio file name.mp3')).width,
          greaterThan(40),
        );
        await tester.tap(find.text('long audio file name.mp3'));
        await tester.pumpAndSettle();
        expect(model.selectedLeafCount(), 1);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download folders animate and safely reverse on $platform',
      (tester) async {
        final model = AsmrDownloadSelectionModel([
          _node(
            'root',
            children: [
              _node('disc', children: [_node('one')]),
            ],
          ),
        ]);
        await _pumpList(tester, model);
        await tester.tap(find.text('disc'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final opacity = tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: find.text('one'),
                    matching: find.byType(FadeTransition),
                  )
                  .first,
            )
            .opacity
            .value;
        expect(opacity, greaterThan(0));
        expect(opacity, lessThan(1));
        await tester.tap(find.text('disc'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(find.text('one'), warnIfMissed: false);
        await tester.pump();
        expect(model.stateForPath('one'), isFalse);
        await tester.tap(find.text('disc'));
        await tester.pump(const Duration(milliseconds: 30));
        await tester.tap(find.text('disc'));
        await tester.pumpAndSettle();
        expect(find.text('one'), findsNothing);
        await tester.tap(find.text('disc'));
        await tester.pumpAndSettle();
        expect(find.text('one'), findsOneWidget);

        await tester.tap(find.text('disc'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 215));
        final collapsing = find
            .ancestor(
              of: find.text('one'),
              matching: find.byType(SizeTransition),
            )
            .first;
        expect(tester.getSize(collapsing).height, inExclusiveRange(0, 1));
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('one'), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download animation work stays constant for large folders on $platform',
      (tester) async {
        for (final count in [20, 2000]) {
          final model = AsmrDownloadSelectionModel([
            _node(
              'root',
              children: [
                _node(
                  'disc',
                  children: [for (var i = 0; i < count; i++) _node('track$i')],
                ),
              ],
            ),
          ]);
          await _pumpList(tester, model);
          await tester.tap(find.text('disc'));
          // Check before the first frame: AnimatedList used to start one
          // ticker for every descendant despite only mounting viewport rows.
          expect(tester.binding.transientCallbackCount, lessThan(10));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          final fades = find
              .byType(FadeTransition)
              .evaluate()
              .map((element) => element.widget as FadeTransition)
              .where((fade) => fade.opacity.value > 0 && fade.opacity.value < 1)
              .toList();
          expect(fades.length, greaterThan(1));
          expect(fades.map((fade) => fade.opacity).toSet(), hasLength(1));
          expect(
            find.byType(AsmrDownloadNodeTile).evaluate().length,
            lessThan(110),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('track0'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('disc'));
          expect(tester.binding.transientCallbackCount, lessThan(10));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tap(find.text('disc'));
          await tester.pumpAndSettle();
          expect(model.stateForPath('track0'), isTrue);
          expect(find.text('track0'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download folder keeps its scroll anchor while changing on $platform',
      (tester) async {
        final model = AsmrDownloadSelectionModel([
          _node(
            'root',
            children: [
              for (var i = 0; i < 100; i++) _node('before$i'),
              _node('disc', children: [_node('one'), _node('two')]),
              for (var i = 0; i < 100; i++) _node('after$i'),
            ],
          ),
        ]);
        await _pumpList(tester, model);
        await tester.scrollUntilVisible(find.text('disc'), 200);
        await tester.ensureVisible(find.text('disc'));
        await tester.pumpAndSettle();
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        final offset = position.pixels;
        final top = tester.getRect(find.text('disc')).top;
        await tester.tap(find.text('disc'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(position.pixels, closeTo(offset, 0.01));
        expect(tester.getRect(find.text('disc')).top, closeTo(top, 0.01));
        await tester.tap(find.text('disc'));
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(offset, 0.01));
        expect(tester.getRect(find.text('disc')).top, closeTo(top, 0.01));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );

    testWidgets(
      'download can change another folder during animation on $platform',
      (tester) async {
        final model = AsmrDownloadSelectionModel([
          _node(
            'root',
            children: [
              _node(
                'disc',
                children: [
                  _node('nested', children: [_node('leaf')]),
                  _node('one'),
                ],
              ),
              _node('other', children: [_node('two')]),
            ],
          ),
        ]);
        await _pumpList(tester, model);
        await tester.tap(find.text('disc'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 185));
        await tester.tap(find.text('nested'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 185));
        await tester.tap(find.text('other'));
        await tester.pumpAndSettle();
        expect(find.text('leaf'), findsOneWidget);
        expect(find.text('two'), findsOneWidget);
        await tester.tap(find.text('leaf'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('disc'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(find.text('other'));
        await tester.pumpAndSettle();
        expect(find.text('leaf'), findsNothing);
        expect(find.text('two'), findsNothing);
        await tester.tap(find.text('disc'));
        await tester.pumpAndSettle();
        expect(find.text('leaf'), findsOneWidget);
        expect(model.stateForPath('leaf'), isTrue);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets('reduced motion completes folder changes immediately', (
    tester,
  ) async {
    final model = AsmrDownloadSelectionModel([
      _node(
        'root',
        children: [
          _node('disc', children: [_node('one')]),
        ],
      ),
    ]);
    await _pumpList(tester, model, reduceMotion: true);
    await tester.tap(find.text('disc'));
    await tester.pump();
    expect(find.text('one'), findsOneWidget);
    expect(
      tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.text('one'),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value,
      1,
    );
    expect(
      tester
          .widget<AnimatedRotation>(find.byType(AnimatedRotation).last)
          .duration,
      Duration.zero,
    );
    await tester.tap(find.text('disc'));
    await tester.pump();
    expect(find.text('one'), findsNothing);
  });

  testWidgets('large download expansion stays lazy throughout animation', (
    tester,
  ) async {
    final model = AsmrDownloadSelectionModel([
      _node(
        'root',
        children: [
          _node(
            'disc',
            children: [for (var i = 0; i < 2000; i++) _node('track$i')],
          ),
        ],
      ),
    ]);
    await _pumpList(tester, model);
    await tester.tap(find.text('disc'));
    await tester.pump();
    expect(find.byType(AsmrDownloadNodeTile).evaluate().length, lessThan(110));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AsmrDownloadNodeTile).evaluate().length, lessThan(110));
    await tester.pumpAndSettle();
    expect(find.byType(AsmrDownloadNodeTile).evaluate().length, lessThan(30));
    await tester.tap(find.text('disc'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AsmrDownloadNodeTile).evaluate().length, lessThan(110));
    await tester.pumpAndSettle();
    expect(find.text('track0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('deep download folders remain selectable in a narrow pane', (
    tester,
  ) async {
    setTestViewport(tester, const Size(320, 1000));
    var tree = [_node('leaf.mp3')];
    for (var depth = 20; depth >= 0; depth--) {
      tree = [_node('folder$depth', children: tree)];
    }
    final model = AsmrDownloadSelectionModel(tree);
    await _pumpList(tester, model);
    for (var depth = 1; depth <= 20; depth++) {
      final folder = find.byKey(ValueKey('asmr_download_node_folder$depth'));
      await tester.scrollUntilVisible(folder, 100);
      await tester.ensureVisible(find.text('folder$depth'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: folder, matching: find.text('folder$depth')),
      );
      await tester.pumpAndSettle();
    }
    final leaf = find.byKey(const ValueKey('asmr_download_node_leaf.mp3'));
    await tester.scrollUntilVisible(leaf, 100);
    expect(tester.takeException(), isNull);
    final title = find.descendant(of: leaf, matching: find.text('leaf.mp3'));
    expect(tester.getSize(title).width, greaterThan(40));
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(model.stateForPath('leaf.mp3'), isTrue);
    expect(model.selectedLeafCount(), 1);

    tester.view.physicalSize = const Size(510, 1000);
    await tester.pumpAndSettle();
    expect(find.text('leaf.mp3'), findsOneWidget);
    expect(model.stateForPath('leaf.mp3'), isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets(
      'large download directory mounts only viewport rows on $platform',
      (tester) async {
        final model = AsmrDownloadSelectionModel([
          _node(
            'root',
            children: [for (var i = 0; i < 2000; i++) _node('track$i')],
          ),
        ]);
        await _pumpList(tester, model);
        expect(find.text('track0'), findsOneWidget);
        expect(find.text('track1999'), findsNothing);
        expect(
          find.byType(AsmrDownloadNodeTile).evaluate().length,
          lessThan(30),
        );

        final position = tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position;
        await _jumpToEnd(tester, position);
        expect(find.text('track1999'), findsOneWidget);
        expect(
          find.byType(AsmrDownloadNodeTile).evaluate().length,
          lessThan(30),
        );
        await tester.tap(find.text('track1999'));
        await tester.pumpAndSettle();
        expect(model.stateForPath('track1999'), isTrue);
        expect(model.stateForPath('root'), isNull);
        expect(model.selectedLeafCount(), 1);
        expect(model.selectedTotalSizeBytes(), 1024);
      },
      variant: TargetPlatformVariant({platform}),
    );
  }

  testWidgets(
    'download expansion and selection survive collapse and scrolling',
    (tester) async {
      final model = AsmrDownloadSelectionModel([
        _node(
          'root',
          children: [
            _node('disc', children: [_node('one'), _node('two')]),
            _node('empty', children: []),
            for (var i = 0; i < 200; i++) _node('extra$i'),
          ],
        ),
      ]);
      await _pumpList(tester, model);
      expect(find.text('one'), findsNothing);
      await tester.tap(find.text('disc'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('one'));
      await tester.pumpAndSettle();
      expect(model.stateForPath('disc'), isNull);
      expect(model.stateForPath('root'), isNull);
      await tester.tap(find.text('root'));
      await tester.pumpAndSettle();
      expect(find.text('disc'), findsNothing);
      await tester.tap(find.text('root'));
      await tester.pumpAndSettle();
      expect(find.text('one'), findsOneWidget);

      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      await _jumpToEnd(tester, position);
      position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('one'), findsOneWidget);
      final disc = find.byKey(const ValueKey('asmr_download_node_disc'));
      await tester.tap(
        find.descendant(of: disc, matching: find.byType(Checkbox)),
      );
      await tester.pumpAndSettle();
      expect(model.stateForPath('one'), isFalse);
      expect(model.stateForPath('two'), isFalse);
      await tester.tap(
        find.descendant(of: disc, matching: find.byType(Checkbox)),
      );
      await tester.pumpAndSettle();
      expect(model.stateForPath('one'), isTrue);
      expect(model.stateForPath('two'), isTrue);
      expect(model.selectedLeafCount(), 2);
      final empty = find.byKey(const ValueKey('asmr_download_node_empty'));
      final checkbox = tester.widget<Checkbox>(
        find.descendant(of: empty, matching: find.byType(Checkbox)),
      );
      expect(checkbox.onChanged, isNull);
      expect(checkbox.value, isFalse);
      await tester.tap(find.text('empty'));
      await tester.pumpAndSettle();
      final language = ProviderScope.containerOf(
        tester.element(disc),
        listen: false,
      ).read(appLanguageProviderInstanceProvider);
      expect(
        find.text(language.tr('asmr_download_empty_folder')),
        findsOneWidget,
      );
    },
  );
}
