import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../platform/file_cache_platform_gateway.dart';

enum JsonDocumentLocationKind { folderChild, fileSibling }

final class JsonDocumentLocation {
  const JsonDocumentLocation._({
    required this.kind,
    required this.basePath,
    required this.name,
  });

  const JsonDocumentLocation.folderChild({
    required String folder,
    required String name,
  }) : this._(
         kind: JsonDocumentLocationKind.folderChild,
         basePath: folder,
         name: name,
       );

  const JsonDocumentLocation.fileSibling({
    required String filePath,
    required String name,
  }) : this._(
         kind: JsonDocumentLocationKind.fileSibling,
         basePath: filePath,
         name: name,
       );

  final JsonDocumentLocationKind kind;
  final String basePath;
  final String name;

  bool get usesSaf => basePath.trimLeft().startsWith('content://');

  Map<String, Object?> toPlatformArguments() => <String, Object?>{
    'locationKind': kind.name,
    'basePath': basePath,
    'name': name,
  };

  static final RegExp _trailingSlashes = RegExp(r'/+$');

  String get lockKey {
    if (usesSaf) {
      final normalizedBase = basePath.trim().replaceAll(_trailingSlashes, '');
      return '${kind.name}\u0000$normalizedBase\u0000${name.toLowerCase()}';
    }
    final parentPath = switch (kind) {
      JsonDocumentLocationKind.folderChild => basePath,
      JsonDocumentLocationKind.fileSibling => path.dirname(basePath),
    };
    var targetPath = path.normalize(path.absolute(path.join(parentPath, name)));
    if (Platform.isWindows) targetPath = targetPath.toLowerCase();
    return 'local\u0000$targetPath';
  }
}

enum JsonDocumentReadStatus { found, missing, unreadable }

final class JsonDocumentSnapshot {
  const JsonDocumentSnapshot({required this.bytes, required this.revision});

  final Uint8List bytes;
  final String revision;

  String get text => utf8.decode(bytes);
}

final class JsonDocumentReadResult {
  const JsonDocumentReadResult._({
    required this.status,
    this.snapshot,
    this.error,
  });

  const JsonDocumentReadResult.found(JsonDocumentSnapshot snapshot)
    : this._(status: JsonDocumentReadStatus.found, snapshot: snapshot);

  const JsonDocumentReadResult.missing()
    : this._(status: JsonDocumentReadStatus.missing);

  const JsonDocumentReadResult.unreadable(String error)
    : this._(status: JsonDocumentReadStatus.unreadable, error: error);

  final JsonDocumentReadStatus status;
  final JsonDocumentSnapshot? snapshot;
  final String? error;
}

enum JsonDocumentWriteMode { createIfAbsent, replaceIfRevision }

enum JsonDocumentWriteStatus { created, replaced, preserved, conflict }

enum JsonDocumentDeleteStatus { deleted, missing, conflict }

final class JsonDocumentDeleteResult {
  const JsonDocumentDeleteResult({required this.status, this.error});

  final JsonDocumentDeleteStatus status;
  final String? error;
}

final class JsonDocumentWriteResult {
  const JsonDocumentWriteResult({
    required this.status,
    this.revision,
    this.bytesWritten = 0,
    this.error,
  });

  final JsonDocumentWriteStatus status;
  final String? revision;
  final int bytesWritten;
  final String? error;

  bool get committed =>
      status == JsonDocumentWriteStatus.created ||
      status == JsonDocumentWriteStatus.replaced;
}

abstract interface class JsonDocumentStore {
  Future<JsonDocumentReadResult> read(JsonDocumentLocation location);

  Future<JsonDocumentWriteResult> write({
    required JsonDocumentLocation location,
    required Uint8List bytes,
    required JsonDocumentWriteMode mode,
    String? expectedRevision,
  });

  Future<JsonDocumentDeleteResult> delete({
    required JsonDocumentLocation location,
    required String expectedRevision,
  });
}

final class DefaultJsonDocumentStore implements JsonDocumentStore {
  DefaultJsonDocumentStore({
    FileCachePlatformGateway? platformGateway,
    bool? caseSensitiveFileSystem,
  }) : _platformGateway = platformGateway ?? FileCachePlatformGateway.instance,
       _caseSensitiveFileSystem = caseSensitiveFileSystem;

  final FileCachePlatformGateway _platformGateway;
  final bool? _caseSensitiveFileSystem;

  static Future<T> _runLocal<T>(Future<T> Function() action) =>
      IOOverrides.current == null ? Isolate.run(action) : action();

  @override
  Future<JsonDocumentReadResult> read(JsonDocumentLocation location) {
    return _serialized(location, () async {
      if (location.usesSaf) {
        final value = await _platformGateway.readJsonDocument(
          location.toPlatformArguments(),
        );
        return _decodePlatformRead(value);
      }
      final caseSensitive = _caseSensitiveFileSystem;
      return _runLocal(
        () => _readLocal(location, caseSensitiveFileSystem: caseSensitive),
      );
    });
  }

  Future<T> readAndTransform<T>(
    JsonDocumentLocation location,
    T Function(JsonDocumentReadResult result) transform,
  ) {
    return _serialized(location, () async {
      if (location.usesSaf) {
        final value = await _platformGateway.readJsonDocument(
          location.toPlatformArguments(),
        );
        final result = _decodePlatformRead(value);
        if (result.status != JsonDocumentReadStatus.found) {
          return transform(result);
        }
        return Isolate.run(() => transform(result));
      }
      final caseSensitive = _caseSensitiveFileSystem;
      return _runLocal(
        () async => transform(
          await _readLocal(location, caseSensitiveFileSystem: caseSensitive),
        ),
      );
    });
  }

  Future<List<T>> readManyLocalAndTransform<T>(
    List<JsonDocumentLocation> locations,
    List<T> Function(List<JsonDocumentReadResult> results) transform,
  ) {
    if (locations.isEmpty) return Future<List<T>>.value(const []);
    final caseSensitive = _caseSensitiveFileSystem;
    return _JsonDocumentOperationCoordinator.runMany(
      locations.map((location) => location.lockKey),
      () => _runLocal(() async {
        final results = <JsonDocumentReadResult>[];
        for (final location in locations) {
          results.add(
            await _readLocal(location, caseSensitiveFileSystem: caseSensitive),
          );
        }
        return transform(results);
      }),
    );
  }

  @override
  Future<JsonDocumentWriteResult> write({
    required JsonDocumentLocation location,
    required Uint8List bytes,
    required JsonDocumentWriteMode mode,
    String? expectedRevision,
  }) {
    return _serialized(location, () async {
      if (!location.usesSaf) {
        final caseSensitive = _caseSensitiveFileSystem;
        try {
          return await _runLocal(
            () => _writeLocal(
              location: location,
              bytes: bytes,
              mode: mode,
              expectedRevision: expectedRevision,
              caseSensitiveFileSystem: caseSensitive,
            ),
          );
        } on Object catch (error) {
          return JsonDocumentWriteResult(
            status: JsonDocumentWriteStatus.conflict,
            error: error.toString(),
          );
        }
      }
      final validationError = await Isolate.run(() => _validate(bytes));
      if (validationError != null) {
        return JsonDocumentWriteResult(
          status: JsonDocumentWriteStatus.conflict,
          error: validationError,
        );
      }
      if (mode == JsonDocumentWriteMode.replaceIfRevision &&
          (expectedRevision == null || expectedRevision.isEmpty)) {
        return const JsonDocumentWriteResult(
          status: JsonDocumentWriteStatus.conflict,
          error: 'expected_revision_required',
        );
      }
      final value = await _platformGateway.writeJsonDocument(
        location: location.toPlatformArguments(),
        bytes: bytes,
        mode: mode.name,
        expectedRevision: expectedRevision,
      );
      return _decodePlatformWrite(value);
    });
  }

  @override
  Future<JsonDocumentDeleteResult> delete({
    required JsonDocumentLocation location,
    required String expectedRevision,
  }) {
    return _serialized(location, () async {
      if (expectedRevision.isEmpty) {
        return const JsonDocumentDeleteResult(
          status: JsonDocumentDeleteStatus.conflict,
          error: 'expected_revision_required',
        );
      }
      if (location.usesSaf) {
        final value = await _platformGateway.deleteJsonDocument(
          location: location.toPlatformArguments(),
          expectedRevision: expectedRevision,
        );
        return _decodePlatformDelete(value);
      }
      final caseSensitive = _caseSensitiveFileSystem;
      return _runLocal(
        () => _deleteLocal(
          location,
          expectedRevision,
          caseSensitiveFileSystem: caseSensitive,
        ),
      );
    });
  }

  static Future<JsonDocumentDeleteResult> _deleteLocal(
    JsonDocumentLocation location,
    String expectedRevision, {
    bool? caseSensitiveFileSystem,
  }) async {
    try {
      final recovered = await _recoverLocal(
        location,
        caseSensitiveFileSystem: caseSensitiveFileSystem,
      );
      if (recovered.error != null) {
        return JsonDocumentDeleteResult(
          status: JsonDocumentDeleteStatus.conflict,
          error: recovered.error,
        );
      }
      final target = recovered.target;
      if (target == null) {
        return const JsonDocumentDeleteResult(
          status: JsonDocumentDeleteStatus.missing,
        );
      }
      if (_revision(recovered.bytes!) != expectedRevision) {
        return const JsonDocumentDeleteResult(
          status: JsonDocumentDeleteStatus.conflict,
          error: 'revision_mismatch',
        );
      }
      await target.delete();
      return const JsonDocumentDeleteResult(
        status: JsonDocumentDeleteStatus.deleted,
      );
    } on Object catch (error) {
      return JsonDocumentDeleteResult(
        status: JsonDocumentDeleteStatus.conflict,
        error: error.toString(),
      );
    }
  }

  Future<T> _serialized<T>(
    JsonDocumentLocation location,
    Future<T> Function() action,
  ) => _JsonDocumentOperationCoordinator.run(location.lockKey, action);

  static Future<JsonDocumentReadResult> _readLocal(
    JsonDocumentLocation location, {
    bool? caseSensitiveFileSystem,
  }) async {
    try {
      final recovered = await _recoverLocal(
        location,
        forRead: true,
        caseSensitiveFileSystem: caseSensitiveFileSystem,
      );
      if (recovered.error != null) {
        return JsonDocumentReadResult.unreadable(recovered.error!);
      }
      final bytes = recovered.bytes;
      if (bytes == null) return const JsonDocumentReadResult.missing();
      return JsonDocumentReadResult.found(
        JsonDocumentSnapshot(bytes: bytes, revision: _revision(bytes)),
      );
    } on Object catch (error) {
      return JsonDocumentReadResult.unreadable(error.toString());
    }
  }

  static Future<JsonDocumentWriteResult> _writeLocal({
    required JsonDocumentLocation location,
    required Uint8List bytes,
    required JsonDocumentWriteMode mode,
    required String? expectedRevision,
    bool? caseSensitiveFileSystem,
  }) async {
    final validationError = _validate(bytes);
    if (validationError != null) {
      return JsonDocumentWriteResult(
        status: JsonDocumentWriteStatus.conflict,
        error: validationError,
      );
    }
    if (mode == JsonDocumentWriteMode.replaceIfRevision &&
        (expectedRevision == null || expectedRevision.isEmpty)) {
      return const JsonDocumentWriteResult(
        status: JsonDocumentWriteStatus.conflict,
        error: 'expected_revision_required',
      );
    }
    final targetRevision = _revision(bytes);
    final target = _localTarget(location);
    final parent = target.parent;
    await parent.create(recursive: true);
    final recovered = await _recoverLocal(
      location,
      caseSensitiveFileSystem: caseSensitiveFileSystem,
    );
    if (recovered.error != null) {
      return JsonDocumentWriteResult(
        status: JsonDocumentWriteStatus.conflict,
        error: recovered.error,
      );
    }
    final existing = recovered.target;
    final existingBytes = recovered.bytes;
    if (mode == JsonDocumentWriteMode.createIfAbsent && existing != null) {
      return JsonDocumentWriteResult(
        status: JsonDocumentWriteStatus.preserved,
        revision: _revision(existingBytes!),
      );
    }
    FileStat? existingStatBeforeStaging;
    if (mode == JsonDocumentWriteMode.replaceIfRevision) {
      if (existing == null) {
        return const JsonDocumentWriteResult(
          status: JsonDocumentWriteStatus.conflict,
          error: 'document_missing',
        );
      }
      final currentRevision = _revision(existingBytes!);
      if (currentRevision != expectedRevision) {
        return JsonDocumentWriteResult(
          status: JsonDocumentWriteStatus.conflict,
          revision: currentRevision,
          error: 'revision_mismatch',
        );
      }
      existingStatBeforeStaging = await existing.stat();
    }

    final temporary = _transactionFile(target, '.doujin.part');
    final backup = _transactionFile(target, '.doujin.bak');
    File? movedExisting;
    try {
      final stagedFile = await temporary.open(mode: FileMode.write);
      try {
        await stagedFile.writeFrom(bytes);
        await stagedFile.flush();
      } finally {
        await stagedFile.close();
      }
      if (await temporary.length() != bytes.length) {
        throw const FormatException('staging_validation_failed');
      }

      // Recheck the current file after staging; only re-hash if an external
      // writer modified its stat since recovery (intra-process writes are
      // serialized by _JsonDocumentOperationCoordinator).
      File? latest;
      if (existing != null && await existing.exists()) {
        latest = existing;
      } else if (await target.exists()) {
        latest = target;
      }
      if (mode == JsonDocumentWriteMode.createIfAbsent && latest != null) {
        await temporary.delete();
        return JsonDocumentWriteResult(
          status: JsonDocumentWriteStatus.preserved,
          revision: _revision(await latest.readAsBytes()),
        );
      }
      if (mode == JsonDocumentWriteMode.replaceIfRevision) {
        if (latest == null) {
          await temporary.delete();
          return const JsonDocumentWriteResult(
            status: JsonDocumentWriteStatus.conflict,
            error: 'revision_mismatch',
          );
        }
        final latestStat = await latest.stat();
        final statChanged =
            existingStatBeforeStaging == null ||
            latest.path != existing?.path ||
            latestStat.size != existingStatBeforeStaging.size ||
            latestStat.modified != existingStatBeforeStaging.modified;
        if (statChanged && _revision(await latest.readAsBytes()) != expectedRevision) {
          await temporary.delete();
          return const JsonDocumentWriteResult(
            status: JsonDocumentWriteStatus.conflict,
            error: 'revision_mismatch',
          );
        }
        movedExisting = await latest.rename(backup.path);
      }

      await temporary.rename(target.path);
      if (await target.length() != bytes.length) {
        throw const FormatException('commit_validation_failed');
      }
      if (movedExisting != null) {
        try {
          if (await movedExisting.exists()) {
            await movedExisting.delete();
          }
        } on Object {
          // The replacement is already committed and validated; stale backup
          // files are cleaned up on the next recovery pass.
        }
      }
      return JsonDocumentWriteResult(
        status: mode == JsonDocumentWriteMode.createIfAbsent
            ? JsonDocumentWriteStatus.created
            : JsonDocumentWriteStatus.replaced,
        revision: targetRevision,
        bytesWritten: bytes.length,
      );
    } on Object catch (error) {
      try {
        if (await temporary.exists()) await temporary.delete();
      } on Object {
        // Proceed to restore the displaced document even if temp cleanup fails.
      }
      if (movedExisting != null && await movedExisting.exists()) {
        if (await target.exists()) await target.delete();
        await movedExisting.rename(target.path);
      }
      return JsonDocumentWriteResult(
        status: JsonDocumentWriteStatus.conflict,
        error: error.toString(),
      );
    }
  }

  static Future<({File? target, Uint8List? bytes, String? error})>
  _recoverLocal(
    JsonDocumentLocation location, {
    bool forRead = false,
    bool? caseSensitiveFileSystem,
  }) async {
    final target = _localTarget(location);
    final caseSensitive = caseSensitiveFileSystem ?? !Platform.isWindows;
    var files = await _findLocalTransactionFiles(
      target,
      caseSensitiveFileSystem: caseSensitive,
    );
    var actualTarget = files.target;
    var backup = files.backup;
    var staged = files.staged;
    try {
      final targetBytes = await _validJsonBytes(actualTarget);
      if (targetBytes != null) {
        try {
          await _deleteIfPresent(backup);
          await _deleteIfPresent(staged);
        } on Object {
          // A validated main document remains readable when stale cleanup fails.
          // Mutations still require cleanup before reusing transaction names.
          if (!forRead) rethrow;
        }
        return (target: actualTarget, bytes: targetBytes, error: null);
      }
      if (caseSensitive &&
          actualTarget != null &&
          (backup == null || staged == null)) {
        // Exact target existed but failed validation; lazily check case-variant
        // backup/staged recovery files before reporting unreadable.
        files = await _findLocalTransactionFiles(
          target,
          caseSensitiveFileSystem: true,
          includeCaseVariantsWhenTargetPresent: true,
        );
        actualTarget = files.target;
        backup = files.backup;
        staged = files.staged;
      }
      final backupBytes = await _validJsonBytes(backup);
      if (backupBytes != null) {
        await _deleteIfPresent(actualTarget);
        await _deleteIfPresent(staged);
        final restored = await backup!.rename(target.path);
        return (target: restored, bytes: backupBytes, error: null);
      }
      final stagedBytes = await _validJsonBytes(staged);
      if (stagedBytes != null) {
        await _deleteIfPresent(actualTarget);
        await _deleteIfPresent(backup);
        final restored = await staged!.rename(target.path);
        return (target: restored, bytes: stagedBytes, error: null);
      }
      return (
        target: null,
        bytes: null,
        error: actualTarget != null || backup != null || staged != null
            ? 'transaction_recovery_failed'
            : null,
      );
    } on Object catch (error) {
      return (
        target: null,
        bytes: null,
        error: 'transaction_recovery_failed: $error',
      );
    }
  }

  static Future<Uint8List?> _validJsonBytes(File? file) async {
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return _validate(bytes) == null ? bytes : null;
  }

  static Future<void> _deleteIfPresent(File? file) async {
    if (file != null && await file.exists()) await file.delete();
  }

  static File _transactionFile(File target, String suffix) =>
      File('${target.path}$suffix');

  static File _localTarget(JsonDocumentLocation location) {
    final parentPath = switch (location.kind) {
      JsonDocumentLocationKind.folderChild => location.basePath,
      JsonDocumentLocationKind.fileSibling => path.dirname(location.basePath),
    };
    return File(path.join(parentPath, location.name));
  }

  static Future<({File? target, File? backup, File? staged})>
  _findLocalTransactionFiles(
    File target, {
    required bool caseSensitiveFileSystem,
    bool includeCaseVariantsWhenTargetPresent = false,
  }) async {
    final expected = <File>[
      target,
      _transactionFile(target, '.doujin.bak'),
      _transactionFile(target, '.doujin.part'),
    ];
    final present = await Future.wait(expected.map((file) => file.exists()));
    final matches = <File?>[
      for (var i = 0; i < expected.length; i++) present[i] ? expected[i] : null,
    ];
    final shouldListParent =
        caseSensitiveFileSystem &&
        (!present[0] ||
            (includeCaseVariantsWhenTargetPresent &&
                (!present[1] || !present[2])));
    if (shouldListParent && await target.parent.exists()) {
      final names = expected
          .map((file) => path.basename(file.path).toLowerCase())
          .toList(growable: false);
      // Only enumerate on case-sensitive file systems when the exact target is
      // absent (or corrupt recovery needs case-variant recovery files).
      await for (final entity in target.parent.list(followLinks: false)) {
        if (entity is! File) continue;
        final index = names.indexOf(path.basename(entity.path).toLowerCase());
        if (index >= 0) matches[index] ??= entity;
      }
    }
    return (target: matches[0], backup: matches[1], staged: matches[2]);
  }

  JsonDocumentReadResult _decodePlatformRead(Map<String, Object?>? value) {
    final status = value?['status']?.toString();
    if (status == 'missing') return const JsonDocumentReadResult.missing();
    if (status != 'found') {
      return JsonDocumentReadResult.unreadable(
        value?['error']?.toString() ?? 'platform_read_failed',
      );
    }
    final rawBytes = value?['bytes'];
    final bytes = switch (rawBytes) {
      Uint8List typed => typed,
      List<int> list => Uint8List.fromList(list),
      _ => null,
    };
    final revision = value?['revision']?.toString();
    if (bytes == null || revision == null || revision.isEmpty) {
      return const JsonDocumentReadResult.unreadable(
        'invalid_platform_snapshot',
      );
    }
    return JsonDocumentReadResult.found(
      JsonDocumentSnapshot(bytes: bytes, revision: revision),
    );
  }

  JsonDocumentWriteResult _decodePlatformWrite(Map<String, Object?>? value) {
    final status = switch (value?['status']?.toString()) {
      'created' => JsonDocumentWriteStatus.created,
      'replaced' => JsonDocumentWriteStatus.replaced,
      'preserved' => JsonDocumentWriteStatus.preserved,
      _ => JsonDocumentWriteStatus.conflict,
    };
    return JsonDocumentWriteResult(
      status: status,
      revision: value?['revision']?.toString(),
      bytesWritten: (value?['bytesWritten'] as num?)?.toInt() ?? 0,
      error: value?['error']?.toString(),
    );
  }

  JsonDocumentDeleteResult _decodePlatformDelete(Map<String, Object?>? value) {
    final status = switch (value?['status']?.toString()) {
      'deleted' => JsonDocumentDeleteStatus.deleted,
      'missing' => JsonDocumentDeleteStatus.missing,
      _ => JsonDocumentDeleteStatus.conflict,
    };
    return JsonDocumentDeleteResult(
      status: status,
      error: value?['error']?.toString(),
    );
  }
}

final class _JsonDocumentOperationCoordinator {
  static final Map<String, Future<void>> _tails = <String, Future<void>>{};

  static Future<T> run<T>(String key, Future<T> Function() action) async {
    final previous = _tails[key] ?? Future<void>.value();
    final ready = previous.then<void>((_) {}, onError: (_, _) {});
    final completer = Completer<void>();
    _tails[key] = completer.future;
    await ready;
    try {
      return await action();
    } finally {
      completer.complete();
      if (identical(_tails[key], completer.future)) {
        final _ = _tails.remove(key);
      }
    }
  }

  static Future<T> runMany<T>(
    Iterable<String> keys,
    Future<T> Function() action,
  ) async {
    final sortedKeys = keys.toSet().toList(growable: false)..sort();
    if (sortedKeys.isEmpty) return action();
    if (sortedKeys.length == 1) return run(sortedKeys.first, action);
    final predecessors = <Future<void>>[
      for (final key in sortedKeys)
        if (_tails[key] case final previous?)
          previous.then<void>((_) {}, onError: (_, _) {}),
    ];
    final completer = Completer<void>();
    for (final key in sortedKeys) {
      _tails[key] = completer.future;
    }
    if (predecessors.isNotEmpty) {
      await Future.wait(predecessors);
    }
    try {
      return await action();
    } finally {
      completer.complete();
      for (final key in sortedKeys) {
        if (identical(_tails[key], completer.future)) {
          final _ = _tails.remove(key);
        }
      }
    }
  }
}

String? _validate(Uint8List bytes) {
  if (bytes.isEmpty) return 'empty_document';
  try {
    final text = utf8.decode(bytes);
    if (text.trim().isEmpty) return 'blank_document';
    jsonDecode(text);
    return null;
  } on Object catch (error) {
    return 'invalid_json: $error';
  }
}

String _revision(List<int> bytes) => sha256.convert(bytes).toString();
