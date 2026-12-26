import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:doujin_audio/app/theme/app_design_tokens.dart';
import 'package:doujin_audio/app/theme/app_styles.dart';
import 'package:doujin_audio/core/ui/ui_interaction_coordinator.dart';
import 'package:doujin_audio/features/player/presentation/playlist/session_detail_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/test_helpers.dart';

const _probeKey = ValueKey('theme-probe');

ThemeData _base(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: Colors.purple,
    brightness: brightness,
  ),
  extensions: [
    brightness == Brightness.dark
        ? AppDesignTokens.dark
        : AppDesignTokens.light,
  ],
  inputDecorationTheme: const InputDecorationTheme(
    focusedBorder: OutlineInputBorder(
      borderSide: BorderSide(color: Colors.purple, width: 1.4),
    ),
    errorBorder: OutlineInputBorder(borderSide: BorderSide(color: Colors.red)),
  ),
);

Widget _subject({
  required Future<String?> path,
  String? initialPath,
  Object request = 'track',
  ({String scope, int epoch, int revision}) coverRevision = (
    scope: 'track',
    epoch: 0,
    revision: 0,
  ),
  int? queueColor,
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
  bool highContrast = false,
  ValueListenable<bool>? transition,
}) => MaterialApp(
  theme: _base(brightness),
  themeAnimationDuration: Duration.zero,
  home: MediaQuery(
    data: MediaQueryData(
      platformBrightness: brightness,
      disableAnimations: disableAnimations,
      highContrast: highContrast,
    ),
    child: SessionDetailTheme(
      coverPathFuture: path,
      initialCoverPath: initialPath,
      requestKey: request,
      coverRevision: coverRevision,
      queueColorValue: queueColor,
      transitionActive: transition,
      child: const SizedBox(key: _probeKey),
    ),
  ),
);

ThemeData _theme(WidgetTester tester) =>
    Theme.of(tester.element(find.byKey(_probeKey)));

ThemeData _appliedTheme(WidgetTester tester) => tester
    .element(find.byKey(_probeKey))
    .findAncestorWidgetOfExactType<Theme>()!
    .data;

Animation<double> _paletteAnimation(WidgetTester tester) =>
    tester
            .widget<AnimatedBuilder>(
              find
                  .descendant(
                    of: find.byType(SessionDetailTheme),
                    matching: find.byType(AnimatedBuilder),
                  )
                  .first,
            )
            .animation
        as Animation<double>;

Future<void> _waitForFade(WidgetTester tester) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    if (_paletteAnimation(tester).status == AnimationStatus.forward) return;
  }
  fail('The cover palette fade did not start within one second.');
}

double _contrast(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  return a > b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
}

Future<File> _cover(WidgetTester tester, Color color, {File? replace}) async {
  return (await tester.runAsync(() async {
    final file =
        replace ??
        File(
          '${(await Directory.systemTemp.createTemp('detail-palette-')).path}'
          '${Platform.pathSeparator}cover.png',
        );
    if (replace == null) {
      addTearDown(() async {
        if (await file.parent.exists()) {
          await file.parent.delete(recursive: true);
        }
      });
    }
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(16, 16);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
    return file;
  }))!;
}

Future<void> _waitForTarget(
  WidgetTester tester,
  bool Function(ThemeData) predicate, {
  bool settle = true,
}) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    if (predicate(_theme(tester))) return;
  }
  fail('The cover palette did not arrive within one second.');
}

void main() {
  setUp(() => UiInteractionCoordinator.instance.resetForTest());
  tearDown(() => UiInteractionCoordinator.instance.resetForTest());

  testWidgets('fallback precedence is queue then application theme', (
    tester,
  ) async {
    final lightBase = _base(Brightness.light);
    final readableOrange = createPlaybackQueueSessionDetailTheme(
      lightBase,
      Colors.orange,
    ).colorScheme.primary;
    for (final (queue, expected) in [
      (null, lightBase.colorScheme.primary),
      (Colors.orange.toARGB32(), readableOrange),
    ]) {
      await tester.pumpWidget(
        _subject(path: Future<String?>.value(), queueColor: queue),
      );
      await tester.pumpAndSettle();
      expect(_theme(tester).colorScheme.primary, expected);
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'real red and blue covers produce readable ${brightness.name} themes',
      (tester) async {
        final red = await _cover(tester, Colors.red);
        final blue = await _cover(tester, Colors.blue);
        final fallback = _base(brightness).colorScheme.primary;
        Color? redPrimary;
        for (final file in [red, blue]) {
          await tester.pumpWidget(
            _subject(
              path: Future.value(file.path),
              request: file.path,
              brightness: brightness,
            ),
          );
          await _waitForTarget(
            tester,
            (theme) => theme.colorScheme.primary != (redPrimary ?? fallback),
          );
          await tester.pumpAndSettle();
          final theme = _theme(tester);
          final scheme = theme.colorScheme;
          final widgetScheme = await tester.runAsync(() => sessionDetailCoverScheme(
            path: file.path,
            revision: (scope: 'track', epoch: 0, revision: 0),
            brightness: brightness,
            pureBlack: false,
            highContrast: false,
          ));
          expect(widgetScheme?.surface, scheme.surface);
          expect(widgetScheme?.primary, scheme.primary);
          expect(widgetScheme?.onPrimary, scheme.onPrimary);
          expect(scheme.brightness, brightness);
          expect(
            _contrast(scheme.primary, scheme.onPrimary),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrast(scheme.surface, scheme.onSurface),
            greaterThanOrEqualTo(4.5),
          );
          expect(theme.scaffoldBackgroundColor, scheme.surface);
          expect(theme.sliderTheme.activeTrackColor, scheme.primary);
          if (defaultTargetPlatform == TargetPlatform.windows) {
            final tooltip = theme.tooltipTheme;
            final decoration = tooltip.decoration as BoxDecoration;
            expect(decoration.color, appFloatingSurfaceColor(scheme));
            expect(tooltip.textStyle!.color, scheme.onSurface);
            expect(
              decoration.borderRadius,
              BorderRadius.circular(
                theme.extension<AppDesignTokens>()!.radiusSmall,
              ),
            );
          }
          final border = theme.inputDecorationTheme.focusedBorder!;
          expect(border.borderSide.color, scheme.primary);
          expect(border.borderSide.width, 1.4);
          expect(
            theme.inputDecorationTheme.errorBorder!.borderSide.color,
            Colors.red,
          );
          expect(
            theme.filledButtonTheme.style!.backgroundColor!.resolve({}),
            scheme.primary,
          );
          expect(
            theme.filledButtonTheme.style!.backgroundColor!.resolve({
              WidgetState.disabled,
            }),
            scheme.onSurface.withValues(alpha: 0.12),
          );
          expect(scheme.error, _base(brightness).colorScheme.error);
          if (file == red) {
            redPrimary = scheme.primary;
            expect(scheme.primary.r, greaterThan(scheme.primary.b));
          } else {
            expect(scheme.primary.b, greaterThan(scheme.primary.r));
          }
        }
      },
      variant: kBothPlatforms,
    );
  }

  testWidgets('black, white, and transparent covers remain readable', (
    tester,
  ) async {
    for (final color in [Colors.black, Colors.white, Colors.transparent]) {
      await tester.pumpWidget(const SizedBox());
      final file = await _cover(tester, color);
      await tester.pumpWidget(_subject(path: Future.value(file.path)));
      await _waitForTarget(
        tester,
        (theme) =>
            theme.colorScheme.primary !=
            _base(Brightness.light).colorScheme.primary,
      );
      await tester.pumpAndSettle();
      final scheme = _theme(tester).colorScheme;
      expect(
        _contrast(scheme.primary, scheme.onPrimary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(scheme.surface, scheme.onSurface),
        greaterThanOrEqualTo(4.5),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('cover surface fades continuously between palette steps', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.red);
    final pending = Completer<String?>();
    await tester.pumpWidget(_subject(path: pending.future));
    final originalElement = tester.element(find.byKey(_probeKey));
    final original = _theme(tester).colorScheme.primary;
    await tester.pump(const Duration(milliseconds: 500));
    expect(_theme(tester).colorScheme.primary, original);
    pending.complete(file.path);
    await _waitForFade(tester);
    expect(_paletteAnimation(tester).status, AnimationStatus.forward);
    final destination = (await tester.runAsync(
      () => ColorScheme.fromImageProvider(
        provider: FileImage(file),
        dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
      ),
    ))!.primary;
    expect(_theme(tester).colorScheme.primary, original);
    final surface = SessionDetailTheme.surfaceOf(originalElement)!;
    final samples = <Color?>{surface.value};
    for (var frame = 0; frame < 19; frame++) {
      await tester.pump(const Duration(milliseconds: 10));
      samples.add(surface.value);
    }
    expect(samples.length, greaterThan(7));
    final halfway = _theme(tester).colorScheme.primary;
    expect(halfway, isNot(original));
    expect(halfway, isNot(destination));
    await tester.pump(const Duration(milliseconds: 190));
    expect(_theme(tester).colorScheme.primary, destination);
    expect(tester.element(find.byKey(_probeKey)), same(originalElement));
  });

  testWidgets('transition defers extraction until navigation finishes', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.green);
    final transition = ValueNotifier(true);
    addTearDown(transition.dispose);
    await tester.pumpWidget(
      _subject(
        path: Future.value(file.path),
        initialPath: file.path,
        transition: transition,
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final fallback = _base(Brightness.light).colorScheme.primary;
    expect(_theme(tester).colorScheme.primary, fallback);
    transition.value = false;
    await _waitForTarget(
      tester,
      (theme) => theme.colorScheme.primary != fallback,
    );
    await tester.pumpAndSettle();
    expect(_theme(tester).colorScheme.primary, isNot(fallback));
  });

  testWidgets(
    'late cover waits before extraction when another transition starts',
    (tester) async {
      final file = await _cover(tester, Colors.teal);
      final path = Completer<String?>();
      final transition = ValueNotifier(false);
      addTearDown(transition.dispose);
      await tester.pumpWidget(
        _subject(path: path.future, transition: transition),
      );
      await tester.pumpAndSettle();
      transition.value = true;
      path.complete(file.path);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      final provider = ResizeImage(
        FileImage(file),
        width: 112,
        height: 112,
        policy: ResizeImagePolicy.fit,
      );
      final key = await provider.obtainKey(ImageConfiguration.empty);
      final extractedDuringTransition = PaintingBinding.instance.imageCache
          .statusForKey(key)
          .tracked;
      transition.value = false;
      final fallback = _base(Brightness.light).colorScheme.primary;
      await _waitForTarget(
        tester,
        (theme) => theme.colorScheme.primary != fallback,
      );
      expect(
        extractedDuringTransition,
        isFalse,
        reason: 'Palette extraction must wait too, not only the theme update.',
      );
    },
  );

  testWidgets('rebuilding a settled palette does not restart the theme fade', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.red);
    final path = Future<String?>.value(file.path);
    await tester.pumpWidget(_subject(path: path));
    await _waitForTarget(
      tester,
      (theme) =>
          theme.colorScheme.primary !=
          _base(Brightness.light).colorScheme.primary,
    );
    await tester.pumpAndSettle();
    final settled = _appliedTheme(tester);

    await tester.pumpWidget(_subject(path: path));
    expect(_appliedTheme(tester), same(settled));
    final rebuilt = _appliedTheme(tester);
    await tester.pump(const Duration(milliseconds: 16));
    expect(_appliedTheme(tester), same(rebuilt));
    expect(_theme(tester).colorScheme, settled.colorScheme);
    await tester.pumpAndSettle();
  });

  testWidgets('navigation elsewhere pauses a running palette fade', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.orange);
    await tester.pumpWidget(_subject(path: Future.value(file.path)));
    await _waitForFade(tester);
    await tester.pump(const Duration(milliseconds: 100));
    final paused = _appliedTheme(tester);
    final interaction = UiInteractionCoordinator.instance;
    final source = Object();
    interaction.beginNavigation(source);
    await tester.pump(const Duration(milliseconds: 200));
    expect(_appliedTheme(tester), same(paused));
    interaction.endNavigation(source);
    await tester.pump(interaction.idleDelay);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_appliedTheme(tester), isNot(same(paused)));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'page motion pauses a palette fade and resumes its remaining time',
    (tester) async {
      final file = await _cover(tester, Colors.blue);
      final transition = ValueNotifier(false);
      addTearDown(transition.dispose);
      final path = Future<String?>.value(file.path);
      await tester.pumpWidget(_subject(path: path, transition: transition));
      await _waitForFade(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        _paletteAnimation(tester).value,
        allOf(greaterThan(0), lessThan(1)),
      );
      final paused = _appliedTheme(tester);
      transition.value = true;
      for (var frame = 0; frame < 25; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(_appliedTheme(tester), same(paused));
      }
      // Parent updates during a drag must not restart or replace the paused fade.
      // Theme.of uses an evictable localization cache; compare the data applied
      // by our Theme rather than the identity of Flutter's localized copy.
      for (var entry = 0; entry < 6; entry++) {
        ThemeData.localize(ThemeData(), const TextTheme());
      }
      await tester.pumpWidget(_subject(path: path, transition: transition));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_appliedTheme(tester), same(paused));
      expect(_theme(tester).colorScheme, paused.colorScheme);

      transition.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        _theme(tester).colorScheme.primary,
        isNot(paused.colorScheme.primary),
      );
      expect(_paletteAnimation(tester).status, AnimationStatus.forward);
      await tester.pump(const Duration(milliseconds: 181));
      expect(_paletteAnimation(tester).status, AnimationStatus.completed);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'switch keeps current colors and ignores the previous late cover',
    (tester) async {
      final red = await _cover(tester, Colors.red);
      final blue = await _cover(tester, Colors.blue);
      final first = Completer<String?>();
      await tester.pumpWidget(_subject(path: first.future, request: 'old'));
      final current = Completer<String?>();
      await tester.pumpWidget(
        _subject(path: current.future, request: 'current'),
      );
      current.complete(blue.path);
      final fallback = _base(Brightness.light).colorScheme.primary;
      await _waitForTarget(
        tester,
        (theme) => theme.colorScheme.primary != fallback,
      );
      await tester.pumpAndSettle();
      final bluePrimary = _theme(tester).colorScheme.primary;
      final next = Completer<String?>();
      await tester.pumpWidget(_subject(path: next.future, request: 'next'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(_theme(tester).colorScheme.primary, bluePrimary);
      first.complete(red.path);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
      expect(_theme(tester).colorScheme.primary, bluePrimary);
      next.complete(null);
      await tester.pumpAndSettle();
      expect(_theme(tester).colorScheme.primary, fallback);
    },
  );

  testWidgets(
    'missing and corrupt covers fall back and later valid covers recover',
    (tester) async {
      final file = await _cover(tester, Colors.green);
      await tester.runAsync(() => file.writeAsBytes([1, 2, 3], flush: true));
      for (final path in ['${file.path}.missing', file.path]) {
        await tester.pumpWidget(
          _subject(path: Future.value(path), request: path),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();
        expect(
          _theme(tester).colorScheme.primary,
          _base(Brightness.light).colorScheme.primary,
        );
        expect(tester.takeException(), isNull);
      }
      await _cover(tester, Colors.green, replace: file);
      await tester.pumpWidget(
        _subject(path: Future.value(file.path), request: 'recovered'),
      );
      await _waitForTarget(
        tester,
        (theme) =>
            theme.colorScheme.primary !=
            _base(Brightness.light).colorScheme.primary,
      );
      await tester.pumpAndSettle();
      expect(
        _theme(tester).colorScheme.primary.g,
        greaterThan(_theme(tester).colorScheme.primary.r),
      );
    },
  );

  testWidgets(
    'cached palette applies immediately and scope revision invalidates it',
    (tester) async {
      final file = await _cover(tester, Colors.red);
      await tester.pumpWidget(
        _subject(path: Future.value(file.path), initialPath: file.path),
      );
      await _waitForTarget(
        tester,
        (theme) =>
            theme.colorScheme.primary !=
            _base(Brightness.light).colorScheme.primary,
      );
      await tester.pumpAndSettle();
      final red = _theme(tester).colorScheme.primary;
      await tester.pumpWidget(const SizedBox());
      await _cover(tester, Colors.blue, replace: file);
      await tester.pumpWidget(
        _subject(path: Future.value(file.path), initialPath: file.path),
      );
      expect(_theme(tester).colorScheme.primary, red);
      await tester.pumpWidget(
        _subject(
          path: Future.value(file.path),
          initialPath: file.path,
          coverRevision: (scope: 'track', epoch: 0, revision: 1),
        ),
      );
      await _waitForTarget(tester, (theme) => theme.colorScheme.primary != red);
      await tester.pumpAndSettle();
      final blue = _theme(tester).colorScheme.primary;
      expect(blue.b, greaterThan(blue.r));
      await _cover(tester, Colors.green, replace: file);
      await tester.pumpWidget(
        _subject(
          path: Future.value(file.path),
          initialPath: file.path,
          coverRevision: (scope: 'track', epoch: 1, revision: 0),
        ),
      );
      await _waitForTarget(
        tester,
        (theme) => theme.colorScheme.primary != blue,
      );
      await tester.pumpAndSettle();
      final green = _theme(tester).colorScheme.primary;
      expect(green.g, greaterThan(green.r));
      await _cover(tester, Colors.blue, replace: file);
      await tester.pumpWidget(
        _subject(
          path: Future.value(file.path),
          initialPath: file.path,
          coverRevision: (scope: 'other', epoch: 1, revision: 0),
        ),
      );
      await _waitForTarget(
        tester,
        (theme) => theme.colorScheme.primary != green,
      );
      await tester.pumpAndSettle();
      final otherScope = _theme(tester).colorScheme.primary;
      expect(otherScope.b, greaterThan(otherScope.r));
    },
  );

  testWidgets('brightness and contrast changes regenerate the same cover', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.red);
    final path = Future<String?>.value(file.path);
    await tester.pumpWidget(_subject(path: path, initialPath: file.path));
    await _waitForTarget(
      tester,
      (theme) =>
          theme.colorScheme.primary !=
          _base(Brightness.light).colorScheme.primary,
    );
    await tester.pumpAndSettle();
    final normal = _theme(tester).colorScheme;
    await tester.pumpWidget(
      _subject(path: path, initialPath: file.path, highContrast: true),
    );
    await _waitForTarget(
      tester,
      (theme) =>
          theme.colorScheme.primary != normal.primary &&
          theme.colorScheme.primary !=
              _base(Brightness.light).colorScheme.primary,
    );
    await tester.pumpAndSettle();
    final contrast = _theme(tester).colorScheme;
    expect(
      _contrast(contrast.primary, contrast.onPrimary),
      greaterThan(_contrast(normal.primary, normal.onPrimary)),
    );
    await tester.pumpWidget(
      _subject(path: path, initialPath: file.path, brightness: Brightness.dark),
    );
    await _waitForTarget(
      tester,
      (theme) =>
          theme.colorScheme.brightness == Brightness.dark &&
          theme.colorScheme.primary !=
              _base(Brightness.dark).colorScheme.primary,
    );
    await tester.pumpAndSettle();
    expect(_theme(tester).colorScheme.primary, isNot(normal.primary));
    expect(
      _theme(tester).colorScheme.surface.computeLuminance(),
      lessThan(normal.surface.computeLuminance()),
    );
  });

  testWidgets('a failed path Future restores the queue fallback', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.red);
    await tester.pumpWidget(_subject(path: Future.value(file.path)));
    await _waitForTarget(
      tester,
      (theme) =>
          theme.colorScheme.primary !=
          _base(Brightness.light).colorScheme.primary,
    );
    await tester.pumpAndSettle();
    final failed = Completer<String?>();
    await tester.pumpWidget(
      _subject(
        path: failed.future,
        request: 'failed',
        queueColor: Colors.orange.toARGB32(),
      ),
    );
    await tester.pump();
    failed.completeError(const FileSystemException('Artwork unavailable'));
    await tester.pumpAndSettle();
    expect(
      _theme(tester).colorScheme.primary,
      createPlaybackQueueSessionDetailTheme(
        _base(Brightness.light),
        Colors.orange,
      ).colorScheme.primary,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabled animations apply the loaded palette in one frame', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.red);
    await tester.pumpWidget(
      _subject(path: Future.value(file.path), disableAnimations: true),
    );
    final fallback = _base(Brightness.light).colorScheme.primary;
    await _waitForTarget(
      tester,
      (theme) => theme.colorScheme.primary != fallback,
      settle: false,
    );
    expect(_paletteAnimation(tester).status, AnimationStatus.completed);
  });

  testWidgets('disposed detail ignores a later cover completion', (
    tester,
  ) async {
    final file = await _cover(tester, Colors.red);
    final pending = Completer<String?>();
    await tester.pumpWidget(_subject(path: pending.future));
    await tester.pumpWidget(const SizedBox());
    pending.complete(file.path);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'pure black dark theme retains OLED black surface under cover extraction and preserves 3-level text hierarchy',
    (tester) async {
      final file = await _cover(tester, Colors.blue);
      final pureBlackTheme = _base(Brightness.dark).copyWith(
        extensions: [AppDesignTokens.dark.copyWith(pureBlack: true)],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: pureBlackTheme,
          themeAnimationDuration: Duration.zero,
          home: SessionDetailTheme(
            coverPathFuture: Future.value(file.path),
            initialCoverPath: file.path,
            requestKey: 'pure-black-cover',
            coverRevision: (scope: 'track', epoch: 0, revision: 0),
            queueColorValue: null,
            child: const SizedBox(key: _probeKey),
          ),
        ),
      );
      await _waitForTarget(
        tester,
        (theme) =>
            theme.colorScheme.primary != pureBlackTheme.colorScheme.primary,
      );
      await tester.pumpAndSettle();
      final theme = _theme(tester);
      final scheme = theme.colorScheme;
      expect(scheme.surface, const Color(0xFF000000));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(scheme.primary.b, greaterThan(scheme.primary.r));
      expect(theme.textTheme.titleMedium!.color, scheme.onSurface);
      expect(theme.textTheme.bodyMedium!.color, isNot(scheme.onSurface));
      expect(theme.textTheme.bodySmall!.color, scheme.onSurfaceVariant);
    },
  );

  test('extreme queue colors are adjusted to remain readable against surface', () {
    final darkBase = _base(Brightness.dark);
    final darkFromBlack = createPlaybackQueueSessionDetailTheme(
      darkBase,
      const Color(0xFF000000),
    );
    expect(
      _contrast(darkFromBlack.colorScheme.primary, darkBase.colorScheme.surface),
      greaterThanOrEqualTo(3.5),
    );
    expect(
      _contrast(
        darkFromBlack.colorScheme.primary,
        darkFromBlack.colorScheme.onPrimary,
      ),
      greaterThanOrEqualTo(4.5),
    );

    final lightBase = _base(Brightness.light);
    final lightFromWhite = createPlaybackQueueSessionDetailTheme(
      lightBase,
      const Color(0xFFFFFFFF),
    );
    expect(
      _contrast(
        lightFromWhite.colorScheme.primary,
        lightBase.colorScheme.surface,
      ),
      greaterThanOrEqualTo(3.5),
    );
    expect(
      _contrast(
        lightFromWhite.colorScheme.primary,
        lightFromWhite.colorScheme.onPrimary,
      ),
      greaterThanOrEqualTo(4.5),
    );
  });

  test('derived detail theme keeps hovered selected switch thumb readable', () {
    for (final brightness in Brightness.values) {
      final base = _base(brightness);
      final derived = createPlaybackQueueSessionDetailTheme(
        base,
        const Color(0xFFD9B39B),
      );
      final thumb = derived.switchTheme.thumbColor!;
      final hovered = thumb.resolve({
        WidgetState.selected,
        WidgetState.hovered,
      });
      expect(hovered, isNotNull);
      expect(
        _contrast(hovered!, derived.colorScheme.primary),
        greaterThanOrEqualTo(3.5),
      );
      expect(
        thumb.resolve({WidgetState.selected}),
        derived.colorScheme.onPrimary,
      );
    }
  });

  testWidgets(
    'cover and queue detail themes satisfy dual-baseline contrast on pure white and black covers',
    (tester) async {
      final whiteCover = await _cover(tester, Colors.white);
      final blackCover = await _cover(tester, Colors.black);
      for (final brightness in Brightness.values) {
        final isDark = brightness == Brightness.dark;
        for (final highContrast in [false, true]) {
          final minPrimary = highContrast ? 4.5 : 3.5;
          final minOn = highContrast ? 7.0 : 4.5;
          final baseAlpha = highContrast ? 0.88 : (isDark ? 0.80 : 0.82);
          for (final file in [whiteCover, blackCover]) {
            final scheme = (await tester.runAsync(
              () => sessionDetailCoverScheme(
                path: file.path,
                revision: (scope: 'dual-baseline', epoch: 0, revision: 0),
                brightness: brightness,
                pureBlack: false,
                highContrast: highContrast,
              ),
            ))!;
            final worstBg = Color.alphaBlend(
              scheme.surface.withValues(alpha: baseAlpha),
              isDark ? Colors.white : Colors.black,
            );
            expect(
              _contrast(scheme.primary, scheme.surface),
              greaterThanOrEqualTo(minPrimary),
            );
            expect(
              _contrast(scheme.primary, worstBg),
              greaterThanOrEqualTo(minPrimary),
            );
            expect(
              _contrast(scheme.primary, scheme.onPrimary),
              greaterThanOrEqualTo(minOn),
            );
            expect(
              _contrast(scheme.primaryContainer, scheme.onPrimaryContainer),
              greaterThanOrEqualTo(minOn),
            );
          }
          final queueTheme = createPlaybackQueueSessionDetailTheme(
            _base(brightness),
            isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF5F5F5),
            highContrast: highContrast,
          );
          final qScheme = queueTheme.colorScheme;
          final worstBg = Color.alphaBlend(
            qScheme.surface.withValues(alpha: baseAlpha),
            isDark ? Colors.white : Colors.black,
          );
          expect(
            _contrast(qScheme.primary, qScheme.surface),
            greaterThanOrEqualTo(minPrimary),
          );
          expect(
            _contrast(qScheme.primary, worstBg),
            greaterThanOrEqualTo(minPrimary),
          );
          expect(
            _contrast(qScheme.primary, qScheme.onPrimary),
            greaterThanOrEqualTo(minOn),
          );
        }
      }
    },
  );
}
