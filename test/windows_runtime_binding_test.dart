import 'dart:async';

import 'package:doujin_audio/app/application/app_runtime_lifecycle.dart';
import 'package:doujin_audio/app/localization/app_language_provider.dart';
import 'package:doujin_audio/features/settings/application/settings_repository.dart';
import 'package:doujin_audio/features/settings/application/settings_state.dart';
import 'package:doujin_audio/app/application/windows_runtime_binding.dart';
import 'package:doujin_audio/app/presentation/app_presentation_providers.dart';
import 'package:doujin_audio/core/platform/windows_desktop_service.dart';
import 'package:doujin_audio/features/library/application/library_facade.dart';
import 'package:doujin_audio/features/library/presentation/library_providers.dart';
import 'package:doujin_audio/features/player/application/notification_facade.dart';
import 'package:doujin_audio/features/player/application/playback_facade.dart';
import 'package:doujin_audio/features/player/application/playback_notification_service.dart';
import 'package:doujin_audio/features/player/application/timer_facade.dart';
import 'package:doujin_audio/features/player/presentation/playback_providers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_persistence_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('doujin_audio/windows_desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late PlaybackFacade playback;
  late NotificationFacade notifications;
  late TimerFacade timer;
  late _Runtime runtime;
  late List<String> calls;
  Completer<void>? saveGate;
  Object? saveError;
  late WindowsRuntimeBinding binding;

  setUp(() {
    calls = [];
    saveGate = null;
    saveError = null;
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    playback = PlaybackFacade.create(
      databaseRepository: TestPersistenceRepository(),
    )..configurePersistence(enabled: false);
    notifications = NotificationFacade.create(
      service: PlaybackNotificationService(),
    );
    timer = TimerFacade.create(
      preferencesLoader: () async {
        calls.add('saveTimer');
        await saveGate?.future;
        if (saveError case final error?) throw error;
        return SharedPreferences.getInstance();
      },
    );
    runtime = _Runtime(calls);
    binding = WindowsRuntimeBinding(
      desktop: WindowsDesktopService(channel: channel),
    );
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    channel.setMethodCallHandler(null);
    await notifications.dispose();
    await playback.dispose();
    await timer.dispose();
  });
  Future<void> attach() async {
    await binding.attach();
    binding.bindRuntime(
      runtime: runtime,
      playback: playback,
      notifications: notifications,
      timer: timer,
    );
    await binding.initializeRuntime(() async {});
  }

  test(
    'Windows startup reads the OS setting and syncs idle shell state',
    () async {
      final sent = <String, dynamic>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent[call.method] = call.arguments;
        return call.method == 'getLaunchAtStartup' ? true : null;
      });
      final language = AppLanguageProvider();
      final settings = SettingsRepository(
        onWindowsLaunchAtStartupChanged: binding.setLaunchAtStartup,
      );
      addTearDown(language.dispose);
      addTearDown(binding.stopDesktopSync);
      await binding.attach();
      binding.bindRuntime(
        runtime: runtime,
        playback: playback,
        notifications: notifications,
        timer: timer,
        settings: settings,
        language: language,
      );
      var subtitleEnabled = false;
      final subtitleChanges = StreamController<void>.broadcast();
      addTearDown(subtitleChanges.close);
      binding.bindSubtitleControl(
        isEnabled: () => subtitleEnabled,
        toggle: (_) {
          subtitleEnabled = !subtitleEnabled;
          subtitleChanges.add(null);
        },
        changes: subtitleChanges.stream,
      );
      await binding.initializeRuntime(() async {});
      expect(settings.windowsLaunchAtStartup, isTrue);
      expect(sent, isNot(contains('setLaunchAtStartup')));
      expect(sent['setCloseToTray'], {'enabled': true});
      expect(sent['setTrayState']['tooltip'], 'Doujin Audio');
      expect(sent['setTrayState']['subtitleEnabled'], isFalse);
      expect(sent['setTimeline']['durationMs'], 0);
      await settings.setWindowsLaunchAtStartup(false);
      await settings.setWindowsCloseBehavior(WindowsCloseBehavior.exitApp);
      await Future<void>.delayed(Duration.zero);
      expect(sent['setLaunchAtStartup'], {'enabled': false});
      expect(sent['setCloseToTray'], {'enabled': false});
      await _sendAction(channel, 'toggleMiniPlayer');
      expect(sent['setFloatingPlayer']['enabled'], true);
      await _sendAction(channel, 'toggleSubtitle');
      expect(subtitleEnabled, isTrue);
      expect(sent['setTrayState']['subtitleEnabled'], isTrue);
    },
  );

  test('bootstrap failure can exit without saving default state', () async {
    await binding.attach();
    await expectLater(
      binding.initializeStartup(() async => throw StateError('startup failed')),
      throwsStateError,
    );
    await _sendAction(channel, 'play');
    await _sendAction(channel, 'exit');
    expect(calls, ['ready', 'exit']);
  });

  test('exit invalidates and drains initialization before disposing', () async {
    final initialization = Completer<void>();
    await binding.attach();
    var invalidations = 0;
    binding.bindRuntime(
      runtime: runtime,
      playback: playback,
      notifications: notifications,
      timer: timer,
      invalidateInitialization: () => invalidations++,
    );
    final attempt = binding.initializeRuntime(() => initialization.future);
    final failedAttempt = expectLater(attempt, throwsStateError);
    final exit = _sendAction(channel, 'exit');
    final repeated = _sendAction(channel, 'exit');
    await Future<void>.delayed(Duration.zero);
    expect(invalidations, 1);
    expect(calls, ['ready']);
    initialization.complete();
    await Future.wait([failedAttempt, exit, repeated]);
    expect(calls, ['ready', 'dispose', 'exit']);
  });

  test(
    'runtime failure and retry keep a single desktop registration',
    () async {
      await binding.attach();
      binding.bindRuntime(
        runtime: runtime,
        playback: playback,
        notifications: notifications,
        timer: timer,
      );
      await expectLater(
        binding.initializeRuntime(() async => throw StateError('load failed')),
        throwsStateError,
      );
      await binding.attach();
      await binding.initializeRuntime(() async {});
      await _sendAction(channel, 'exit');
      expect(calls, ['ready', 'saveTimer', 'dispose', 'exit']);
    },
  );

  test('failed runtime is disposed without persisting partial state', () async {
    await binding.attach();
    binding.bindRuntime(
      runtime: runtime,
      playback: playback,
      notifications: notifications,
      timer: timer,
    );
    await expectLater(
      binding.initializeRuntime(() async => throw StateError('load failed')),
      throwsStateError,
    );
    await _sendAction(channel, 'endSession');
    expect(calls, ['ready', 'dispose']);
  });

  test('endSession acknowledges only after saving and disposing', () async {
    saveGate = Completer<void>();
    runtime.disposeGate = Completer<void>();
    await attach();
    var acknowledged = false;
    final ended = _sendAction(channel, 'endSession').then((_) {
      acknowledged = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['ready', 'saveTimer']);
    expect(acknowledged, false);
    saveGate!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['ready', 'saveTimer', 'dispose']);
    expect(acknowledged, false);
    runtime.disposeGate!.complete();
    await ended;
    expect(acknowledged, true);
    expect(calls, ['ready', 'saveTimer', 'dispose']);
  });

  for (final blockedSave in [true, false]) {
    test(
      'endSession reply covers stalled ${blockedSave ? 'save' : 'dispose'}',
      () async {
        final blocked = Completer<void>();
        if (blockedSave) {
          saveGate = blocked;
        } else {
          runtime.disposeGate = blocked;
        }
        final shortBinding = WindowsRuntimeBinding(
          desktop: WindowsDesktopService(channel: channel),
          endSessionReplyBudget: const Duration(milliseconds: 50),
        );
        await shortBinding.attach();
        shortBinding.bindRuntime(
          runtime: runtime,
          playback: playback,
          notifications: notifications,
          timer: timer,
        );
        await shortBinding.initializeRuntime(() async {});

        final trayExit = _sendAction(channel, 'exit');
        await Future<void>.delayed(Duration.zero);
        await expectLater(
          _sendAction(
            channel,
            'endSession',
          ).timeout(const Duration(seconds: 1)),
          throwsA(isA<PlatformException>()),
        );
        expect(calls, ['ready', 'saveTimer', if (!blockedSave) 'dispose']);
        blocked.complete();
        await trayExit;
        expect(calls, ['ready', 'saveTimer', 'dispose']);
        expect(runtime.fastShutdown, isTrue);
      },
    );
  }

  test('repeated exit shares one cleanup and closes the window once', () async {
    runtime.disposeGate = Completer<void>();
    await attach();
    final first = _sendAction(channel, 'exit');
    final second = _sendAction(channel, 'exit');
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['ready', 'saveTimer', 'dispose']);
    runtime.disposeGate!.complete();
    await Future.wait([first, second]);
    expect(calls, ['ready', 'saveTimer', 'dispose', 'exit']);
  });

  test(
    'tray exit releases playback with the playlist provider paused',
    () async {
      final container = ProviderContainer(
        overrides: [playbackFacadeProvider.overrideWithValue(playback)],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        playlistResumeBatchProvider,
        (_, _) {},
      );
      subscription.pause();
      await container.pump();

      runtime.disposePlayback = () async {
        await playback.dispose();
        calls.add('playbackDisposed');
      };
      await attach();
      await _sendAction(channel, 'exit').timeout(const Duration(seconds: 2));
      expect(calls, [
        'ready',
        'saveTimer',
        'dispose',
        'playbackDisposed',
        'exit',
      ]);
    },
  );

  test(
    'tray exit releases the library with its prepared index provider paused',
    () async {
      final library = LibraryFacade.create(
        databaseRepository: TestPersistenceRepository(),
      );
      final container = ProviderContainer(
        overrides: [libraryFacadeProvider.overrideWithValue(library)],
      );
      final subscription = container.listen(
        preparedLibraryRevisionProvider,
        (_, _) {},
      );
      subscription.pause();
      await container.pump();

      runtime.disposePlayback = () async {
        await library.dispose();
        calls.add('libraryDisposed');
      };
      await attach();
      try {
        await _sendAction(channel, 'exit').timeout(const Duration(seconds: 2));
        expect(calls, [
          'ready',
          'saveTimer',
          'dispose',
          'libraryDisposed',
          'exit',
        ]);
      } finally {
        // Release the paused listener even when testing the original deadlock.
        container.dispose();
      }
    },
  );

  test(
    'endSession waits for an ongoing exit and suppresses window close',
    () async {
      runtime.disposeGate = Completer<void>();
      await attach();
      final first = _sendAction(channel, 'exit');
      await Future<void>.delayed(Duration.zero);
      expect(runtime.disposeFastShutdownCalls, [false]);
      var acknowledged = false;
      final second = _sendAction(channel, 'endSession').then((_) {
        acknowledged = true;
      });
      final repeated = _sendAction(channel, 'endSession');
      await Future<void>.delayed(Duration.zero);
      expect(acknowledged, false);
      expect(runtime.fastShutdown, isTrue);
      expect(runtime.disposeFastShutdownCalls, [false, true]);
      runtime.disposeGate!.complete();
      await Future.wait([first, second, repeated]);
      expect(calls, ['ready', 'saveTimer', 'dispose']);
    },
  );

  test('cleanup failure replies without repeating disposal', () async {
    runtime.disposeError = StateError('cleanup failed');
    await attach();
    await expectLater(
      _sendAction(channel, 'endSession'),
      throwsA(isA<PlatformException>()),
    );
    expect(calls, ['ready', 'saveTimer', 'dispose']);
    runtime.disposeError = null;
    await expectLater(
      _sendAction(channel, 'endSession'),
      throwsA(isA<PlatformException>()),
    );
    expect(calls, ['ready', 'saveTimer', 'dispose']);
  });

  test(
    'timer save failure still releases runtime and permits tray exit',
    () async {
      await attach();
      saveError = StateError('disk full');
      await _sendAction(channel, 'exit');
      expect(calls, ['ready', 'saveTimer', 'dispose', 'exit']);
    },
  );

  test(
    'exit waits for in-flight async action before saving and disposing',
    () async {
      runtime.resumeEntered = Completer<void>();
      runtime.resumeGate = Completer<void>();
      await attach();

      final resumeAction = _sendAction(channel, 'resume');
      await runtime.resumeEntered!.future;
      final exitAction = _sendAction(channel, 'exit');
      await Future<void>.delayed(Duration.zero);

      expect(calls, ['ready', 'resumeForeground']);
      runtime.resumeGate!.complete();
      await Future.wait([resumeAction, exitAction]);
      expect(calls, [
        'ready',
        'resumeForeground',
        'saveTimer',
        'dispose',
        'exit',
      ]);
    },
  );

  test(
    'endSession shares one drain budget across initialization and in-flight actions',
    () async {
      final shortBinding = WindowsRuntimeBinding(
        desktop: WindowsDesktopService(channel: channel),
        endSessionDrainBudget: const Duration(milliseconds: 120),
      );
      await shortBinding.attach();
      shortBinding.bindRuntime(
        runtime: runtime,
        playback: playback,
        notifications: notifications,
        timer: timer,
      );
      await shortBinding.initializeRuntime(() async {});
      runtime.resumeEntered = Completer<void>();
      runtime.resumeGate = Completer<void>();
      final stuckAction = _sendAction(channel, 'resume');
      await runtime.resumeEntered!.future;

      final stuckInit = Completer<void>();
      final initFuture = shortBinding.initializeStartup(() => stuckInit.future);
      final sw = Stopwatch()..start();
      await _sendAction(channel, 'endSession');
      sw.stop();
      expect(calls, ['ready', 'resumeForeground', 'saveTimer', 'dispose']);
      expect(runtime.fastShutdown, isTrue);
      expect(runtime.disposeFastShutdownCalls, [true]);
      expect(sw.elapsedMilliseconds, lessThan(220));
      stuckInit.complete();
      runtime.resumeGate!.complete();
      await expectLater(initFuture, throwsStateError);
      await stuckAction;
    },
  );

  test(
    'endSession escalates an ongoing exit to fastShutdown and bounds drain wait',
    () async {
      final shortBinding = WindowsRuntimeBinding(
        desktop: WindowsDesktopService(channel: channel),
        endSessionDrainBudget: const Duration(milliseconds: 80),
      );
      await shortBinding.attach();
      shortBinding.bindRuntime(
        runtime: runtime,
        playback: playback,
        notifications: notifications,
        timer: timer,
      );
      await shortBinding.initializeRuntime(() async {});
      runtime.resumeEntered = Completer<void>();
      runtime.resumeGate = Completer<void>();
      final stuckAction = _sendAction(channel, 'resume');
      await runtime.resumeEntered!.future;

      final exitAction = _sendAction(channel, 'exit');
      await Future<void>.delayed(Duration.zero);
      expect(calls, ['ready', 'resumeForeground']);

      final sw = Stopwatch()..start();
      final endSessionAction = _sendAction(channel, 'endSession');
      await Future.wait([exitAction, endSessionAction]);
      sw.stop();

      expect(calls, ['ready', 'resumeForeground', 'saveTimer', 'dispose']);
      expect(runtime.fastShutdown, isTrue);
      expect(runtime.disposeFastShutdownCalls, [true]);
      expect(sw.elapsedMilliseconds, lessThan(400));
      runtime.resumeGate!.complete();
      await stuckAction;
    },
  );

  test(
    'tray exit drains multiple in-flight actions concurrently',
    () async {
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      runtime.resumeEntered = Completer<void>();
      runtime.resumeGate = firstGate;
      runtime.backgroundEntered = Completer<void>();
      runtime.backgroundGate = secondGate;
      await attach();

      final resumeAction = _sendAction(channel, 'resume');
      await runtime.resumeEntered!.future;
      final bgAction = _sendAction(channel, 'background');
      await runtime.backgroundEntered!.future;

      var exitDone = false;
      final exitAction = _sendAction(channel, 'exit').then((_) {
        exitDone = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(exitDone, isFalse);

      firstGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(exitDone, isFalse);

      secondGate.complete();
      await Future.wait([resumeAction, bgAction, exitAction]);
      expect(exitDone, isTrue);
      expect(calls, containsAllInOrder(['saveTimer', 'dispose', 'exit']));
    },
  );

  test('failed attach clears cached future so a retry succeeds', () async {
    var readyCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'ready' && ++readyCalls == 1) {
        throw PlatformException(code: 'unavailable');
      }
      return null;
    });

    await expectLater(binding.attach(), throwsA(isA<PlatformException>()));
    await binding.attach();
    await binding.attach();
    expect(readyCalls, 2);
  });

  test(
    'background and resume before state load apply latest state once loaded',
    () async {
      await binding.attach();
      binding.bindRuntime(
        runtime: runtime,
        playback: playback,
        notifications: notifications,
        timer: timer,
      );
      final gate = Completer<void>();
      final init = binding.initializeRuntime(() => gate.future);
      await _sendAction(channel, 'background');
      await _sendAction(channel, 'resume');
      await _sendAction(channel, 'background');
      expect(calls, ['ready']);

      gate.complete();
      await init;
      expect(calls, ['ready', 'enterBackground']);
    },
  );
}

Future<void> _sendAction(MethodChannel channel, String action) {
  final reply = Completer<void>();
  const codec = StandardMethodCodec();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall('action', action)),
        (data) {
          try {
            codec.decodeEnvelope(data!);
            reply.complete();
          } catch (error, stackTrace) {
            reply.completeError(error, stackTrace);
          }
        },
      );
  return reply.future;
}

final class _Runtime implements AppRuntimeLifecycle {
  _Runtime(this.calls);
  final List<String> calls;
  final List<bool> disposeFastShutdownCalls = <bool>[];
  bool fastShutdown = false;
  Future<void>? _disposeFuture;
  Completer<void>? disposeGate;
  Completer<void>? resumeEntered;
  Completer<void>? resumeGate;
  Completer<void>? backgroundEntered;
  Completer<void>? backgroundGate;
  Object? disposeError;
  Future<void> Function()? disposePlayback;
  @override
  Future<void> dispose({bool fastShutdown = false}) {
    disposeFastShutdownCalls.add(fastShutdown);
    if (fastShutdown) this.fastShutdown = true;
    return _disposeFuture ??= _runDispose();
  }

  Future<void> _runDispose() async {
    calls.add('dispose');
    await disposeGate?.future;
    if (disposeError case final error?) throw error;
    await disposePlayback?.call();
  }

  @override
  Future<void> start() async {}
  @override
  Future<void> initializeSecondaryData() async {}
  @override
  Future<void> enterBackground({bool keepListening = true}) async {
    calls.add('enterBackground');
    backgroundEntered?.complete();
    await backgroundGate?.future;
  }
  @override
  Future<void> resumeForeground() async {
    calls.add('resumeForeground');
    resumeEntered?.complete();
    await resumeGate?.future;
  }

  @override
  Future<void> handleMemoryPressure() async {}
}
