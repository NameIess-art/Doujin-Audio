import 'dart:async';

import 'package:doujin_audio/core/ui/undoable_removal_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'transaction stages one snapshot and restores all failed keys',
    () async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      final states = <UndoableRemovalState>[];
      final subscription = service.changes.listen(states.add);
      addTearDown(subscription.cancel);
      UndoableRemovalKey key(int id) => UndoableRemovalKey('test', '$id');
      final committed = <List<int>>[];
      final ids = List.generate(1000, (index) => index);
      final staged = service.stageTransaction(
        [...ids, 1],
        keyOf: key,
        commit: (items) async => committed.add(items),
      );
      expect(staged, ids);
      expect(states, hasLength(1));
      expect(states.single.pendingCount, 1000);
      expect(
        service.stageTransaction(
          [1, 1000, 1001],
          keyOf: key,
          commit: (items) async => throw StateError('failed'),
        ),
        [1000, 1001],
      );
      expect(await service.commitPending(), 2);
      expect(committed, [ids]);
      expect(states, hasLength(4));
      expect(states.last.restoredKeys, {key(1000), key(1001)});
      expect(states.last.hiddenKeys, isEmpty);
      expect(states.first.hiddenKeys, hasLength(1000));
    },
  );

  test(
    'batch undo during preparation restores prepared and reserved entries',
    () async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      final ready = Completer<bool>();
      final calls = <int>[];
      final staging = service.stageAll([
        for (final id in [1, 2, 3])
          UndoableRemovalAction(
            key: UndoableRemovalKey('session', '$id'),
            prepare: () => id == 2 ? ready.future : true,
            commit: () => fail('cancelled'),
            undo: () => calls.add(id),
          ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(service.state.hiddenKeys, hasLength(3));
      await service.undoPending();
      ready.complete(true);
      expect(await staging, 0);
      expect(calls, [2, 1]);
      expect(service.state.restoredKeys, hasLength(3));
      expect(service.state.hiddenKeys, isEmpty);
    },
  );

  test('stage hides immediately and rejects a duplicate key', () async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    const key = UndoableRemovalKey('test', 'one');
    final releasePrepare = Completer<void>();
    final first = service.stage(
      UndoableRemovalAction(
        key: key,
        prepare: () async {
          await releasePrepare.future;
          return true;
        },
        commit: () {},
        undo: () {},
      ),
    );

    expect(service.state.isHidden(key), isTrue);
    expect(
      await service.stage(
        UndoableRemovalAction(key: key, commit: () {}, undo: () {}),
      ),
      isFalse,
    );
    releasePrepare.complete();
    expect(await first, isTrue);
    expect(service.state.pendingCount, 1);
  });

  test('undo restores a merged batch in reverse order', () async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    final calls = <String>[];
    for (final id in <String>['one', 'two']) {
      await service.stage(
        UndoableRemovalAction(
          key: UndoableRemovalKey('test', id),
          commit: () => calls.add('commit:$id'),
          undo: () => calls.add('undo:$id'),
        ),
      );
    }

    expect(service.state.pendingCount, 2);
    expect(
      service.state.filterVisible(
        const ['one', 'two', 'three'],
        (id) => UndoableRemovalKey('test', id),
      ),
      const ['three'],
    );
    expect(await service.undoPending(), 0);
    expect(calls, <String>['undo:two', 'undo:one']);
    expect(service.state.hiddenKeys, isEmpty);
    expect(
      service.state.filterVisible(
        const ['one', 'two', 'three'],
        (id) => UndoableRemovalKey('test', id),
      ),
      const ['one', 'two', 'three'],
    );
  });

  test('commit keeps keys hidden and restores only failed actions', () async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    final releaseFirst = Completer<void>();
    var failedUndoCount = 0;
    const firstKey = UndoableRemovalKey('test', 'one');
    const failedKey = UndoableRemovalKey('test', 'two');
    await service.stage(
      UndoableRemovalAction(
        key: firstKey,
        commit: () => releaseFirst.future,
        undo: () {},
      ),
    );
    await service.stage(
      UndoableRemovalAction(
        key: failedKey,
        commit: () => throw StateError('failed'),
        undo: () => failedUndoCount++,
      ),
    );

    final commit = service.commitPending();
    await Future<void>.delayed(Duration.zero);
    expect(service.state.isHidden(firstKey), isTrue);
    expect(service.state.isHidden(failedKey), isTrue);
    releaseFirst.complete();

    expect(await commit, 1);
    expect(failedUndoCount, 1);
    expect(service.state.hiddenKeys, isEmpty);
  });

  test('in-flight stage prepare cancelled by undo rolls back and does not stage', () async {
    final service = UndoableRemovalService();
    addTearDown(service.dispose);
    const key = UndoableRemovalKey('test', 'in-flight');
    final releasePrepare = Completer<void>();
    var undoCalls = 0;
    final staging = service.stage(
      UndoableRemovalAction(
        key: key,
        prepare: () async {
          await releasePrepare.future;
          return true;
        },
        commit: () {},
        undo: () => undoCalls++,
      ),
    );

    expect(service.state.isHidden(key), isTrue);
    expect(await service.undoPending(), 0);
    releasePrepare.complete();
    expect(await staging, isFalse);
    expect(undoCalls, 1);
    expect(service.state.hasPending, isFalse);
    expect(service.state.isHidden(key), isFalse);
  });

  test(
    'undoPending queued behind commitPending does not undo newly staged removals',
    () async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      final releaseCommit = Completer<void>();
      final calls = <String>[];
      const firstKey = UndoableRemovalKey('test', 'first');
      const secondKey = UndoableRemovalKey('test', 'second');

      await service.stage(
        UndoableRemovalAction(
          key: firstKey,
          commit: () async {
            calls.add('commit:first');
            await releaseCommit.future;
          },
          undo: () => calls.add('undo:first'),
        ),
      );
      final committing = service.commitPending();
      await Future<void>.delayed(Duration.zero);

      final undoing = service.undoPending();
      final stagedSecond = await service.stage(
        UndoableRemovalAction(
          key: secondKey,
          commit: () => calls.add('commit:second'),
          undo: () => calls.add('undo:second'),
        ),
      );
      expect(stagedSecond, isTrue);
      expect(service.state.isHidden(secondKey), isTrue);

      releaseCommit.complete();
      expect(await committing, 0);
      expect(await undoing, 0);

      expect(calls, <String>['commit:first']);
      expect(service.state.pendingCount, 1);
      expect(service.state.isHidden(secondKey), isTrue);
    },
  );

  test(
    'queued commitPending snapshots only items staged before it was called',
    () async {
      final service = UndoableRemovalService();
      addTearDown(service.dispose);
      final releaseFirst = Completer<void>();
      final calls = <String>[];
      const firstKey = UndoableRemovalKey('test', 'a');
      const secondKey = UndoableRemovalKey('test', 'b');
      const thirdKey = UndoableRemovalKey('test', 'c');

      await service.stage(
        UndoableRemovalAction(
          key: firstKey,
          commit: () async {
            calls.add('commit:a');
            await releaseFirst.future;
          },
          undo: () => calls.add('undo:a'),
        ),
      );
      final firstCommit = service.commitPending();
      await Future<void>.delayed(Duration.zero);

      await service.stage(
        UndoableRemovalAction(
          key: secondKey,
          commit: () => calls.add('commit:b'),
          undo: () => calls.add('undo:b'),
        ),
      );
      final secondCommit = service.commitPending();

      await service.stage(
        UndoableRemovalAction(
          key: thirdKey,
          commit: () => calls.add('commit:c'),
          undo: () => calls.add('undo:c'),
        ),
      );

      releaseFirst.complete();
      expect(await firstCommit, 0);
      expect(await secondCommit, 0);

      expect(calls, <String>['commit:a', 'commit:b']);
      expect(service.state.pendingCount, 1);
      expect(service.state.isHidden(thirdKey), isTrue);
      expect(await service.undoPending(), 0);
      expect(calls, <String>['commit:a', 'commit:b', 'undo:c']);
    },
  );
}
