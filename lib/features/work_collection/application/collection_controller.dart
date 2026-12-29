import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../library/domain/remote_media_source.dart';
import '../domain/collection_store.dart';
import '../domain/collection_work.dart';

String _uuid() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = bytes[6] & 15 | 64;
  bytes[8] = bytes[8] & 63 | 128;
  return [
    for (var i = 0; i < 16; i++)
      '${[4, 6, 8, 10].contains(i) ? '-' : ''}${bytes[i].toRadixString(16).padLeft(2, '0')}',
  ].join();
}

typedef Member = ({String id, CollectionWork work, int created});
typedef _BoundWork = ({CollectionWork reference, CollectionWork work});
typedef RowKey = ({String kind, String id});

class WorkGroup {
  WorkGroup(this.id, this.name, this.updated, this.items);
  final String id, name;
  final int updated;
  final List<Member> items;
  late final Set<String> workIds = {for (final item in items) item.work.id};
  late final int remoteCount = items.where((item) => item.work.isRemote).length;
  late final int localCount = items.where((item) => item.work.isLocal).length;
}

class CollectionController extends ChangeNotifier {
  CollectionController(
    this._store, {
    required this.catalog,
    this.connectedWorks,
    this.localCollectionId,
    this.onMembershipChanged,
    Stream<int>? catalogChanges,
  }) {
    _changes = _store.changes.listen((_) {
      // Each committed local edit already performs a fresh read.
      if (!_writing) _scheduleReload();
    });
    _catalogChanges = catalogChanges?.listen((_) {
      if (_bound.values.any((entry) => _needsCatalog(entry.reference))) {
        _scheduleCatalogRebind();
      }
    });
    _scheduleReload();
  }

  static const Duration _catalogRebindDebounce = Duration(milliseconds: 250);

  final CollectionStore _store;
  final List<CollectionWork> Function() catalog;
  final Iterable<RemoteLibraryWork> Function()? connectedWorks;
  final String? Function(AudioDetailTarget)? localCollectionId;
  final VoidCallback? onMembershipChanged;
  late final StreamSubscription<void> _changes;
  StreamSubscription<int>? _catalogChanges;
  Timer? _catalogRebindTimer;
  Future<void> _pending = Future.value();
  bool _closed = false, _queued = false;
  bool _queuedNeedsStoreRead = false;
  bool _writing = false;
  bool ready = false;
  Object? error;
  List<CollectionRow>? _cachedRows;
  final Expando<CollectionWork> _parsedItemCache = Expando<CollectionWork>(
    'collection_parsed_item',
  );
  List<WorkGroup> groups = const [];
  Map<String, String> _localIds = {};
  Map<String, _BoundWork> _bound = {};
  Future<void> get settled => _pending;

  @override
  void dispose() {
    _closed = true;
    _catalogRebindTimer?.cancel();
    _catalogRebindTimer = null;
    unawaited(_changes.cancel());
    unawaited(_catalogChanges?.cancel());
    super.dispose();
  }

  static bool _needsCatalog(CollectionWork work) =>
      work.isLocal || work.code.startsWith('RJ');

  void _scheduleCatalogRebind() {
    if (_closed) return;
    _catalogRebindTimer?.cancel();
    _catalogRebindTimer = Timer(_catalogRebindDebounce, () {
      _catalogRebindTimer = null;
      if (_closed) return;
      _scheduleReload(readStore: false);
    });
  }

  void _scheduleReload({bool readStore = true}) {
    if (_closed) return;
    if (readStore) {
      _catalogRebindTimer?.cancel();
      _catalogRebindTimer = null;
      _queuedNeedsStoreRead = true;
    }
    if (_queued) return;
    _queued = true;
    _pending = _pending.then((_) async {
      final shouldReadStore = _queuedNeedsStoreRead || _cachedRows == null;
      _queued = false;
      _queuedNeedsStoreRead = false;
      if (_closed) return;
      try {
        await _reload(readStore: shouldReadStore);
      } catch (e) {
        error = e;
        if (!_closed) notifyListeners();
      }
    });
  }

  void retry() => _scheduleReload();

  void rebind() => _scheduleReload(readStore: false);

  String identity(CollectionWork work) => _localIds[work.id] ?? work.id;
  bool contains(CollectionWork work) => _bound.containsKey(identity(work));
  Map<String, WorkGroup> _groupsById = const {};
  WorkGroup? group(String id) => _groupsById[id];

  Future<void> _reload({bool readStore = true}) async {
    final rows = readStore || _cachedRows == null
        ? await _store.read()
        : _cachedRows!;
    if (_closed) return;
    _cachedRows = rows;
    final bindings = <String, String>{};
    final members = <String, List<Member>>{};
    final names = <String, String>{};
    final updated = <String, int>{};
    for (final row in rows) {
      final d = row.data;
      if (row.kind == 'group') {
        final name = d['name'];
        final created = int.tryParse(d['created'] ?? '');
        if (name == null || name.trim().isEmpty || created == null) {
          AppLogService.warning('collection_invalid_group id=${row.id}');
          continue;
        }
        names[row.id] = name;
        updated[row.id] = created;
      } else if (row.bindingKey case final key?) {
        bindings[row.id] = key;
      }
    }
    final references = <String, CollectionWork>{};
    final items = <({String id, String group, String work, int created})>[];
    for (final row in rows) {
      if (row.kind != 'item') continue;
      final data = row.data;
      final group = data['group'];
      final work = data['work'];
      final created = int.tryParse(data['created'] ?? '');
      if (group == null || group.trim().isEmpty ||
          work == null || work.trim().isEmpty || created == null ||
          data['title'] == null ||
          (data['source'] != 'local' && int.tryParse(data['onlineId'] ?? '') == null)) {
        AppLogService.warning('collection_invalid_item id=${row.id}');
        continue;
      }
      if (!names.containsKey(group)) continue;
      try {
        references.putIfAbsent(
          work,
          () => _parsedItemCache[data] ??= CollectionWork.fromItem(data),
        );
      } on FormatException {
        AppLogService.warning('collection_invalid_item_metadata id=${row.id}');
        continue;
      }
      items.add((id: row.id, group: group, work: work, created: created));
    }
    final localIds = <String, String>{
      for (final entry in bindings.entries)
        if (references.containsKey(entry.key)) entry.value: entry.key,
    };
    final byKey = <String, CollectionWork>{};
    final byCode = <String, CollectionWork?>{};
    if (references.values.any(_needsCatalog)) {
      // A peer can favorite an original before its owner creates a binding.
      final unbound = references.keys
          .where(
            (id) => id.startsWith('local:lan:') && !bindings.containsKey(id),
          )
          .toSet();
      for (final work in catalog()) {
        byKey[work.id] = work;
        if (unbound.isNotEmpty && work.target != null) {
          final id = localCollectionId?.call(work.target!);
          if (id != null && unbound.remove(id)) {
            bindings[id] = work.id;
            localIds[work.id] = id;
          }
        }
        if (work.code.startsWith('RJ')) {
          byCode[work.code] = byCode.containsKey(work.code) ? null : work;
        }
      }
    }
    final peers = <String, RemoteLibraryWork?>{};
    for (final work in connectedWorks?.call() ?? const <RemoteLibraryWork>[]) {
      final key = work.collectionId;
      if (key == null || key.isEmpty) continue;
      peers[key] = peers.containsKey(key) ? null : work;
    }
    CollectionWork resolve(CollectionWork reference) {
      final localKey = bindings[reference.id];
      final bound = byKey[localKey];
      if (bound != null) {
        return bound.withId(reference.id, origin: reference.origin);
      }
      // A matching copy is a playback choice, never a new source binding.
      final copy = byCode[reference.code.toUpperCase()];
      if (copy != null) {
        if (reference.isLocal) {
          localIds.putIfAbsent(copy.id, () => reference.id);
        }
        return copy.withId(reference.id, origin: reference.origin);
      }
      if (!reference.isLocal) return reference;
      final peer = peers[reference.id];
      if (peer != null) return reference.onLan(peer);
      return localKey == null ? reference.onLan(null) : reference;
    }

    final resolved = references.map(
      (id, reference) =>
          MapEntry(id, (reference: reference, work: resolve(reference))),
    );
    for (final item in items) {
      updated[item.group] = max(updated[item.group]!, item.created);
      (members[item.group] ??= []).add((
        id: item.id,
        work: resolved[item.work]!.work,
        created: item.created,
      ));
    }
    if (_closed) return;
    int compareByTime(String a, String b, int aTime, int bTime) {
      final value = bTime.compareTo(aTime);
      return value == 0 ? a.compareTo(b) : value;
    }

    final result = <WorkGroup>[];
    for (final entry in names.entries) {
      final list = members[entry.key] ?? [];
      list.sort((a, b) => compareByTime(a.id, b.id, a.created, b.created));
      final nextUpdated = updated[entry.key]!;
      final previous = _groupsById[entry.key];
      if (previous != null &&
          _sameWorkGroup(previous, entry.value, nextUpdated, list)) {
        result.add(previous);
      } else {
        result.add(
          WorkGroup(
            entry.key,
            entry.value,
            nextUpdated,
            List.unmodifiable(list),
          ),
        );
      }
    }
    result.sort((a, b) => compareByTime(a.id, b.id, a.updated, b.updated));
    final unchanged =
        ready &&
        error == null &&
        _sameGroupList(groups, result) &&
        mapEquals(_localIds, localIds) &&
        _sameBoundMap(_bound, resolved);
    if (unchanged) return;
    groups = List.unmodifiable(result);
    _groupsById = {for (final group in result) group.id: group};
    _localIds = localIds;
    _bound = resolved;
    ready = true;
    error = null;
    notifyListeners();
  }

  static bool _sameCollectionWork(CollectionWork a, CollectionWork b) =>
      identical(a, b) ||
      (a.id == b.id &&
          a.title == b.title &&
          a.code == b.code &&
          a.cover == b.cover &&
          a.target == b.target &&
          identical(a.online, b.online) &&
          identical(a.lan, b.lan) &&
          a.isRemote == b.isRemote &&
          a.origin == b.origin);

  static bool _sameWorkGroup(
    WorkGroup previous,
    String name,
    int updated,
    List<Member> items,
  ) {
    if (previous.name != name ||
        previous.updated != updated ||
        previous.items.length != items.length) {
      return false;
    }
    for (var i = 0; i < items.length; i++) {
      final a = previous.items[i];
      final b = items[i];
      if (a.id != b.id ||
          a.created != b.created ||
          !_sameCollectionWork(a.work, b.work)) {
        return false;
      }
    }
    return true;
  }

  static bool _sameGroupList(List<WorkGroup> a, List<WorkGroup> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  static bool _sameBoundMap(
    Map<String, _BoundWork> a,
    Map<String, _BoundWork> b,
  ) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null ||
          !_sameCollectionWork(entry.value.reference, other.reference) ||
          !_sameCollectionWork(entry.value.work, other.work)) {
        return false;
      }
    }
    return true;
  }

  // Serialize edits with incoming sync notifications and publish committed rows only.
  Future<void> _edit(void Function(List<CollectionRow>, List<RowKey>) build) {
    final task = _pending.then((_) async {
      if (!ready || error != null || _closed) {
        throw StateError('Collection unavailable');
      }
      final changes = <CollectionRow>[], deletes = <RowKey>[];
      build(changes, deletes);
      if (changes.isEmpty && deletes.isEmpty) return;
      _writing = true;
      try {
        await _store.write(changes, deletes);
      } finally {
        _writing = false;
      }
      if (!_closed &&
          (changes.any((row) => row.kind == 'item') ||
              deletes.any((row) => row.kind == 'item'))) {
        onMembershipChanged?.call();
      }
      await _reload();
    });
    _pending = task.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return task;
  }

  bool nameAvailable(String name, {String? except}) =>
      name.trim().isNotEmpty &&
      !groups.any(
        (g) =>
            g.id != except && g.name.toLowerCase() == name.trim().toLowerCase(),
      );

  Future<String> saveGroup(String name, {String? id}) async {
    final key = id ?? _uuid();
    await _edit((rows, _) {
      if (!nameAvailable(name, except: id) || id != null && group(id) == null) {
        throw StateError('Invalid group');
      }
      final now = DateTime.now().microsecondsSinceEpoch.toString();
      rows.add(
        CollectionRow(
          kind: 'group',
          id: key,
          data: {'name': name.trim(), 'created': now},
        ),
      );
    });
    return key;
  }

  Future<void> deleteGroup(String id) => deleteGroups([id]);

  Future<void> deleteGroups(Iterable<String> ids) {
    final selected = ids.toSet();
    return _edit((_, deleted) {
      for (final id in selected) {
        final current = group(id);
        if (current == null) continue;
        deleted.addAll([(kind: 'group', id: id), (kind: 'groupOrder', id: id)]);
        for (final item in current.items) {
          deleted.addAll([
            (kind: 'item', id: item.id),
            (kind: 'itemOrder', id: item.id),
          ]);
        }
      }
    });
  }

  Future<void> bind(CollectionWork placeholder, CollectionWork local) => _edit((
    rows,
    _,
  ) {
    if (local.target == null ||
        !placeholder.isLocal ||
        _bound[placeholder.id]?.work.isRemote == true ||
        _bound[placeholder.id]?.reference.isLocal != true) {
      throw StateError('Invalid binding');
    }
    final used = _localIds[local.id];
    if (used != null && used != placeholder.id && _bound.containsKey(used)) {
      throw StateError('Already bound');
    }
    rows.add(CollectionRow.binding(placeholder.id, local.target!));
  });

  /// Atomically finds or creates a group by name and adds [works] to it in a
  /// single serialized transaction.
  Future<String> importGroupWithWorks({
    required String name,
    required List<CollectionWork> works,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('Invalid group');
    late String groupId;
    await _edit((rows, _) {
      final now = DateTime.now().microsecondsSinceEpoch;
      final existing = groups
          .where((g) => g.name.toLowerCase() == trimmed.toLowerCase())
          .firstOrNull;
      final existingWorkIds = existing?.workIds ?? const <String>{};
      if (existing != null) {
        groupId = existing.id;
      } else {
        groupId = _uuid();
        rows.add(
          CollectionRow(
            kind: 'group',
            id: groupId,
            data: {'name': trimmed, 'created': '$now'},
          ),
        );
      }
      final unique = {for (final work in works) identity(work): work};
      var offset = 1;
      for (final entry in unique.entries) {
        var work = _bound[entry.key]?.reference ?? entry.value.withId(entry.key);
        if (work.isLocal && !work.id.startsWith('local:')) {
          work = work.withId(
            localCollectionId?.call(work.target!) ?? 'local:${_uuid()}',
          );
          rows.add(CollectionRow.binding(work.id, work.target!));
        }
        if (existingWorkIds.contains(work.id)) continue;
        rows.add(
          CollectionRow(
            kind: 'item',
            id: '$groupId:${work.id}',
            data: {
              ...work.toItem(),
              'group': groupId,
              'created': '${now + offset++}',
            },
          ),
        );
      }
    });
    return groupId;
  }

  Future<void> setMembership(
    List<CollectionWork> works,
    Map<String, bool> changes,
  ) => _edit((rows, deletes) {
    final now = DateTime.now().microsecondsSinceEpoch;
    final unique = {for (final work in works) identity(work): work};
    var offset = 0;
    for (final entry in unique.entries) {
      // Moving a matched copy must preserve the portable source for other devices.
      var work = _bound[entry.key]?.reference ?? entry.value.withId(entry.key);
      if (work.isLocal && !work.id.startsWith('local:')) {
        if (!changes.containsValue(true)) continue;
        work = work.withId(
          localCollectionId?.call(work.target!) ?? 'local:${_uuid()}',
        );
        rows.add(CollectionRow.binding(work.id, work.target!));
      }
      for (final change in changes.entries) {
        final current = group(change.key);
        if (current == null) throw StateError('Group removed');
        if (current.workIds.contains(work.id) == change.value) continue;
        final id = '${current.id}:${work.id}';
        if (change.value) {
          rows.add(
            CollectionRow(
              kind: 'item',
              id: id,
              data: {
                ...work.toItem(),
                'group': current.id,
                'created': '${now + offset++}',
              },
            ),
          );
        } else {
          deletes.addAll([(kind: 'item', id: id), (kind: 'itemOrder', id: id)]);
        }
      }
    }
  });
}
