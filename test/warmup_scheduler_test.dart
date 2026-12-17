import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:doujin_audio/core/ui/warmup_scheduler.dart';

void main() {
  test('dispatch reads each queued priority once', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 32);
    scheduler.setPaused(true);
    scheduler.beginGeneration(1);
    final release = Completer<void>();
    final calls = List<int>.filled(32, 0);
    final started = <int>[];
    for (var index = 0; index < calls.length; index++) {
      final coverIndex = index;
      scheduler.schedule(
        key: 'cover:$index',
        priority: index,
        priorityResolver: () {
          calls[coverIndex]++;
          return -coverIndex;
        },
        generation: 1,
        task: () async {
          started.add(coverIndex);
          await release.future;
        },
      );
    }

    scheduler.setPaused(false);
    expect(started, <int>[31]);
    expect(calls, everyElement(1));
    final shutdown = scheduler.shutdown();
    release.complete();
    await shutdown;
  });

  test('each dispatch reads the latest queued priorities again', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 3);
    scheduler.setPaused(true);
    scheduler.beginGeneration(1);
    final release = List<Completer<void>>.generate(3, (_) => Completer<void>());
    final secondStarted = Completer<void>();
    final calls = List<int>.filled(3, 0);
    final started = <int>[];
    var focus = 0;
    for (var index = 0; index < calls.length; index++) {
      final coverIndex = index;
      scheduler.schedule(
        key: 'cover:$index',
        priority: index,
        priorityResolver: () {
          calls[coverIndex]++;
          return (coverIndex - focus).abs();
        },
        generation: 1,
        task: () async {
          started.add(coverIndex);
          if (started.length == 2) secondStarted.complete();
          await release[coverIndex].future;
        },
      );
    }

    scheduler.setPaused(false);
    expect(started, <int>[0]);
    expect(calls, <int>[1, 1, 1]);
    focus = 2;
    release[0].complete();
    await secondStarted.future;
    expect(started, <int>[0, 2]);
    expect(calls, <int>[1, 2, 2]);
    release[1].complete();
    release[2].complete();
    await scheduler.idle;
    expect(started, <int>[0, 2, 1]);
  });

  test('full queue admission reads each candidate priority once', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.setPaused(true);
    scheduler.beginGeneration(1);
    final calls = List<int>.filled(5, 0);
    final discarded = <int>[];
    for (var index = 0; index < calls.length; index++) {
      final coverIndex = index;
      expect(
        scheduler.schedule(
          key: 'cover:$index',
          priority: index,
          priorityResolver: () {
            calls[coverIndex]++;
            return coverIndex == 4 ? -1 : coverIndex;
          },
          generation: 1,
          onDiscard: () => discarded.add(coverIndex),
          task: () async {},
        ),
        isTrue,
      );
    }

    expect(calls, everyElement(1));
    expect(discarded, <int>[3]);
    expect(scheduler.pendingCount, 4);
    await scheduler.shutdown();
  });

  test('capacity waiter wakes before the remaining queue is idle', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 2);
    scheduler.beginGeneration(1);
    final releaseFirst = Completer<void>();
    final releaseSecond = Completer<void>();
    scheduler.schedule(
      key: 'first',
      priority: 0,
      generation: 1,
      task: () => releaseFirst.future,
    );
    scheduler.schedule(
      key: 'second',
      priority: 1,
      generation: 1,
      task: () => releaseSecond.future,
    );
    scheduler.schedule(
      key: 'third',
      priority: 2,
      generation: 1,
      task: () async {},
    );
    var capacityReady = false;
    final capacity = scheduler.capacityAvailable.then((_) {
      capacityReady = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(capacityReady, isFalse);

    releaseFirst.complete();
    await capacity;
    expect(scheduler.activeCount, 1);
    expect(scheduler.pendingCount, 1);
    expect(scheduler.isIdle, isFalse);

    releaseSecond.complete();
    await scheduler.idle;
  });

  test(
    'shutdown releases capacity waiters while active work finishes',
    () async {
      final scheduler = WarmupScheduler(maxQueueSize: 1);
      scheduler.beginGeneration(1);
      final releaseActive = Completer<void>();
      scheduler.schedule(
        key: 'active',
        priority: 0,
        generation: 1,
        task: () => releaseActive.future,
      );
      scheduler.schedule(
        key: 'queued',
        priority: 1,
        generation: 1,
        task: () async {},
      );
      final capacity = scheduler.capacityAvailable;
      final shutdown = scheduler.shutdown();
      await capacity;
      await scheduler.capacityAvailable;
      expect(scheduler.activeCount, 1);
      expect(scheduler.pendingCount, 0);
      releaseActive.complete();
      await shutdown;
    },
  );

  test('reorders queued covers when viewport focus changes', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(1);
    final releaseActive = Completer<void>();
    final started = <String>[];
    var focus = 'upper';
    scheduler.schedule(
      key: 'active',
      priority: 0,
      generation: 1,
      task: () => releaseActive.future,
    );
    for (final key in <String>['upper', 'lower']) {
      scheduler.schedule(
        key: key,
        priority: key == 'upper' ? 0 : 100,
        priorityResolver: () => key == focus ? 0 : 100,
        generation: 1,
        task: () async => started.add(key),
      );
    }

    focus = 'lower';
    expect(scheduler.activeCount, 1);
    expect(scheduler.pendingCount, 2);
    releaseActive.complete();
    await scheduler.idle;

    expect(started, <String>['lower', 'upper']);
    expect(scheduler.activeCount, 0);
  });

  test(
    'queue admission uses current priorities and releases evicted work',
    () async {
      final scheduler = WarmupScheduler(maxQueueSize: 2);
      scheduler.setPaused(true);
      scheduler.beginGeneration(1);
      final started = <String>[];
      final discarded = <String>[];
      var upperPriority = 0;
      var lowerPriority = 100;
      scheduler.schedule(
        key: 'upper',
        priority: 0,
        priorityResolver: () => upperPriority,
        generation: 1,
        onDiscard: () => discarded.add('upper'),
        task: () async => started.add('upper'),
      );
      scheduler.schedule(
        key: 'lower',
        priority: 100,
        priorityResolver: () => lowerPriority,
        generation: 1,
        onDiscard: () => discarded.add('lower'),
        task: () async => started.add('lower'),
      );

      upperPriority = 100;
      lowerPriority = 0;
      expect(
        scheduler.schedule(
          key: 'middle',
          priority: 200,
          priorityResolver: () => 50,
          generation: 1,
          task: () async => started.add('middle'),
        ),
        isTrue,
      );
      expect(discarded, <String>['upper']);
      expect(scheduler.pendingCount, 2);
      expect(
        scheduler.schedule(
          key: 'offscreen',
          priority: 0,
          priorityResolver: () => 200,
          generation: 1,
          onDiscard: () => discarded.add('offscreen'),
          task: () async => started.add('offscreen'),
        ),
        isFalse,
      );

      scheduler.setPaused(false);
      await scheduler.idle;
      expect(started, <String>['lower', 'middle']);
      expect(discarded, <String>['upper']);
    },
  );

  test('paused queue resumes latest focus within concurrency limit', () async {
    final scheduler = WarmupScheduler(maxConcurrent: 2, maxQueueSize: 4);
    scheduler.setPaused(true);
    scheduler.beginGeneration(1);
    final started = <String>[];
    final release = Completer<void>();
    var focus = 0;
    for (var index = 0; index < 4; index++) {
      final coverIndex = index;
      scheduler.schedule(
        key: 'cover:$index',
        priority: index,
        priorityResolver: () => (coverIndex - focus).abs(),
        generation: 1,
        task: () async {
          started.add('cover:$coverIndex');
          await release.future;
        },
      );
    }

    focus = 3;
    expect(started, isEmpty);
    expect(scheduler.pendingCount, 4);
    scheduler.setPaused(false);
    expect(started, <String>['cover:3', 'cover:2']);
    expect(scheduler.activeCount, 2);
    expect(scheduler.pendingCount, 2);

    release.complete();
    await scheduler.idle;
    expect(started, <String>['cover:3', 'cover:2', 'cover:1', 'cover:0']);
    expect(scheduler.activeCount, 0);
  });

  test('deduplicates queued work by key within a generation', () {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(1);

    final acceptedFirst = scheduler.schedule(
      key: 'cover:a',
      priority: 0,
      generation: 1,
      task: () async {},
    );
    final acceptedDuplicate = scheduler.schedule(
      key: 'cover:a',
      priority: 1,
      generation: 1,
      task: () async {},
    );

    expect(acceptedFirst, isTrue);
    expect(acceptedDuplicate, isFalse);
  });

  test(
    'limits concurrent work and starts queued task after completion',
    () async {
      final scheduler = WarmupScheduler(maxQueueSize: 4);
      scheduler.beginGeneration(2);

      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      var secondRan = false;

      scheduler.schedule(
        key: 'first',
        priority: 0,
        generation: 2,
        task: () async {
          firstStarted.complete();
          await releaseFirst.future;
        },
      );
      scheduler.schedule(
        key: 'second',
        priority: 1,
        generation: 2,
        task: () async {
          secondRan = true;
        },
      );

      await firstStarted.future;
      expect(scheduler.activeCount, 1);
      expect(scheduler.pendingCount, 1);
      expect(secondRan, isFalse);

      releaseFirst.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(secondRan, isTrue);
      expect(scheduler.activeCount, 0);
      expect(scheduler.pendingCount, 0);
    },
  );

  test('drops stale queued work when generation advances', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(3);

    final releaseFirst = Completer<void>();
    var staleRan = false;

    scheduler.schedule(
      key: 'active',
      priority: 0,
      generation: 3,
      task: () async {
        await releaseFirst.future;
      },
    );
    scheduler.schedule(
      key: 'stale',
      priority: 1,
      generation: 3,
      task: () async {
        staleRan = true;
      },
    );

    scheduler.beginGeneration(4);
    releaseFirst.complete();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(staleRan, isFalse);
    expect(scheduler.pendingCount, 0);
  });

  test('defers queued work during generation cooldown', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(6, cooldown: const Duration(milliseconds: 20));

    var ran = false;
    scheduler.schedule(
      key: 'deferred',
      priority: 0,
      generation: 6,
      task: () async {
        ran = true;
      },
    );

    await Future<void>.delayed(Duration.zero);
    expect(ran, isFalse);
    expect(scheduler.pendingCount, 1);

    await Future<void>.delayed(const Duration(milliseconds: 25));
    await Future<void>.delayed(Duration.zero);

    expect(ran, isTrue);
    expect(scheduler.pendingCount, 0);
  });

  test('new generation cancels previous cooldown timer', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(7, cooldown: const Duration(milliseconds: 40));

    var staleRan = false;
    scheduler.schedule(
      key: 'stale-cooldown',
      priority: 0,
      generation: 7,
      task: () async {
        staleRan = true;
      },
    );

    scheduler.beginGeneration(8);
    var freshRan = false;
    scheduler.schedule(
      key: 'fresh',
      priority: 0,
      generation: 8,
      task: () async {
        freshRan = true;
      },
    );

    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(staleRan, isFalse);
    expect(freshRan, isTrue);
  });

  test('paused scheduler keeps queued work until resumed', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.setPaused(true);
    scheduler.beginGeneration(9);
    var ran = false;

    scheduler.schedule(
      key: 'paused',
      priority: 0,
      generation: 9,
      task: () async {
        ran = true;
      },
    );

    await Future<void>.delayed(Duration.zero);
    expect(ran, isFalse);
    expect(scheduler.pendingCount, 1);

    scheduler.setPaused(false);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(ran, isTrue);
    expect(scheduler.pendingCount, 0);
  });

  test('shutdown drops queued work and waits for active work', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(10);
    final activeStarted = Completer<void>();
    final releaseActive = Completer<void>();
    var queuedRan = false;

    scheduler.schedule(
      key: 'active',
      priority: 0,
      generation: 10,
      task: () async {
        activeStarted.complete();
        await releaseActive.future;
      },
    );
    scheduler.schedule(
      key: 'queued',
      priority: 1,
      generation: 10,
      task: () async {
        queuedRan = true;
      },
    );

    await activeStarted.future;
    var shutdownCompleted = false;
    final shutdown = scheduler.shutdown().then((_) {
      shutdownCompleted = true;
    });

    await Future<void>.delayed(Duration.zero);
    expect(shutdownCompleted, isFalse);
    expect(scheduler.pendingCount, 0);
    expect(
      scheduler.schedule(
        key: 'rejected',
        priority: 0,
        generation: 10,
        task: () async {},
      ),
      isFalse,
    );

    releaseActive.complete();
    await shutdown;

    expect(queuedRan, isFalse);
    expect(scheduler.isIdle, isTrue);
  });

  test('clear invokes onDiscard for every pending task', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.beginGeneration(11);
    final activeStarted = Completer<void>();
    final releaseActive = Completer<void>();
    final discarded = <String>[];

    scheduler.schedule(
      key: 'active',
      priority: 0,
      generation: 11,
      onDiscard: () => discarded.add('active'),
      task: () async {
        activeStarted.complete();
        await releaseActive.future;
      },
    );
    scheduler.schedule(
      key: 'pending-a',
      priority: 1,
      generation: 11,
      onDiscard: () => discarded.add('pending-a'),
      task: () async {},
    );
    scheduler.schedule(
      key: 'pending-b',
      priority: 2,
      generation: 11,
      onDiscard: () => discarded.add('pending-b'),
      task: () async {},
    );

    await activeStarted.future;
    scheduler.clear();
    expect(discarded, <String>['pending-a', 'pending-b']);
    expect(scheduler.pendingCount, 0);

    releaseActive.complete();
    await scheduler.idle;
    expect(discarded, <String>['pending-a', 'pending-b']);
  });

  test('beginGeneration invokes onDiscard for dropped stale pending tasks', () async {
    final scheduler = WarmupScheduler(maxQueueSize: 4);
    scheduler.setPaused(true);
    scheduler.beginGeneration(12);
    final discarded = <String>[];

    scheduler.schedule(
      key: 'stale-a',
      priority: 0,
      generation: 12,
      onDiscard: () => discarded.add('stale-a'),
      task: () async {},
    );
    scheduler.schedule(
      key: 'stale-b',
      priority: 1,
      generation: 12,
      onDiscard: () => discarded.add('stale-b'),
      task: () async {},
    );

    final idle = scheduler.idle;
    scheduler.beginGeneration(13);
    await idle;
    expect(discarded, <String>['stale-a', 'stale-b']);
    expect(scheduler.pendingCount, 0);
  });
}
