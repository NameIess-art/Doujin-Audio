part of 'playback_subtitle_service.dart';

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _onlineKey(String url, MusicTrack? track) {
  final data = track?.remoteMetadata;
  final work = data?['workKey'] ?? data?['id'] ?? track?.groupKey;
  final item = data?['trackStableKey'] ?? data?['trackRelativePath'];
  final ref = PlaybackMediaReference.parse(url);
  final stable =
      work != null &&
      work.toString().isNotEmpty &&
      item is String &&
      item.isNotEmpty;
  return 'online:${_digest([track?.remoteMetadataKind, track?.remoteSourceId, work, stable ? item : url, ref.startMs, ref.endMs])}';
}

bool _validOnlineSubtitleId(String id) =>
    RegExp(
      r'^(?:(?:edited|transcription|script|translation)-)?[a-f0-9]{64}\.[a-z]+$',
    ).hasMatch(id) &&
    supportedSubtitleExtensions.contains(path.extension(id));

Stream<OnlineSubtitleFile> savedOnlineSubtitles(
  MusicTrack track,
  OnlineSubtitleStore store,
) async* {
  final key = _onlineKey(track.path, track);
  final state = await store.read(key);
  if (state == null) return;
  final selected = state.file;
  if (selected != null && _validOnlineSubtitleId(selected.id)) yield selected;
  for (final version in await store.versions(key)) {
    if (version.id == selected?.id || !_validOnlineSubtitleId(version.id)) {
      continue;
    }
    final file = await store.file(key, version.id);
    if (file != null) yield file;
  }
}

extension OnlinePlaybackSubtitles on PlaybackSubtitleService {
  // The player may report a cached file while the queue owns the chapter URL.
  String? _onlineSource(String input, MusicTrack? track) {
    if (PathMatcher.isRemoteUri(input)) return input;
    if (track != null && track.isRemoteMedia && PathMatcher.isRemoteUri(track.path)) {
      return track.path;
    }
    return null;
  }

  bool managesOnline(String input) =>
      _onlineStore != null && _trackKey(input).startsWith('online:');

  Future<SubtitleDraft?> _withSubtitleAudio(
    String url,
    Future<void>? cancellation,
    bool Function()? cancelled,
    Future<SubtitleDraft?> Function(String) prepare,
  ) async {
    if (!managesOnline(url)) return prepare(url);
    final track = _trackResolver(url);
    final cache = _audioCache;
    if (track == null || cache == null) {
      throw StateError('Online audio unavailable');
    }
    final downloaded = await _findDownloadedAudio(track);
    if (_disposed || cancelled?.call() == true) {
      throw const SubtitleTaskCancelled();
    }
    if (downloaded != null) return prepare(downloaded);
    final owner = 'subtitle-${DateTime.now().microsecondsSinceEpoch}';
    var stopped = false;
    try {
      final local = await Future.any([
        cache.cacheTrack(track, ownerId: owner),
        if (cancellation != null)
          cancellation.then<String?>((_) {
            stopped = true;
            return null;
          }),
      ]);
      if (_disposed || cancelled?.call() == true || stopped) {
        throw const SubtitleTaskCancelled();
      }
      if (local == null) {
        throw const FileSystemException('Cannot prepare online audio');
      }
      final lease = AppCacheService.protectPaths([local]);
      try {
        return await prepare(local);
      } finally {
        lease.release();
      }
    } finally {
      cache.releaseOwner(owner);
    }
  }

  Future<Uint8List?> _readSubtitleInput(String source) async {
    if (!PathMatcher.isRemoteUri(source)) {
      return _fileCacheGateway.readDocumentBytes(source);
    }
    final texts = _remoteTextService ??= WorkTextService(
      platformGateway: _fileCacheGateway,
    );
    return texts.readDocumentBytes(
      WorkTextFile(
        name: path.basename(Uri.parse(source).path),
        relativePath: '',
        path: source,
      ),
    );
  }

  List<WorkTextFile> onlineScripts(String url) {
    final scripts = _trackResolver(url)?.remoteMetadata?['availableScripts'];
    if (scripts is! List) return const [];
    return [
      for (final item in scripts)
        if (item case {
          'url': final String source,
          'name': final String name,
          'path': final String relative,
        })
          if (PathMatcher.isRemoteUri(source))
            WorkTextFile(name: name, relativePath: relative, path: source),
    ];
  }

  Map<String, ({String url, String name})> _originals(MusicTrack? track) {
    final data = track?.remoteMetadata;
    final result = <String, ({String url, String name})>{};
    final primary = data?['subtitleUrl'];
    if (primary is String && PathMatcher.isRemoteUri(primary)) {
      result['original'] = (
        url: primary,
        name:
            data?['subtitleTitle']?.toString() ??
            path.basename(Uri.parse(primary).path),
      );
    }
    final siblings = data?['availableSubtitles'];
    if (siblings is List) {
      for (final item in siblings) {
        if (item case {'url': final String url, 'name': final String name}) {
          if (url == primary || !PathMatcher.isRemoteUri(url)) continue;
          final relative = item['path']?.toString() ?? Uri.parse(url).path;
          result['original:${_digest(relative)}'] = (url: url, name: name);
        }
      }
    }
    return result;
  }

  MusicTrack _selectedRemoteTrack(
    MusicTrack track,
    String key, {
    String? selected,
  }) {
    final id = selected ?? _selectedOriginals[key];
    if (id == null) return track;
    final choice = _originals(track)[id];
    if (choice == null) return track;
    return track.copyWith(
      remoteMetadata: {
        ...?track.remoteMetadata,
        'subtitleUrl': choice.url,
        'subtitleTitle': choice.name,
        'subtitleSourcePath': choice.name,
        'subtitleExtension': path.extension(choice.name),
      },
    );
  }

  String selectedOnlineSource(String url) {
    final key = _trackKey(url);
    final selected = _selectedOriginals[key];
    return _customPaths[key] ??
        (selected != null &&
                _originals(_trackResolver(url)).containsKey(selected)
            ? selected
            : 'original');
  }

  Future<Directory> _onlineDirectory(String key) async {
    final root = await _subtitlesDirectoryResolver();
    return Directory(
      path.join(root.path, 'online', key.substring('online:'.length)),
    );
  }

  // IDs come from a restorable database. Never interpret a stored name as a path.
  String _versionPath(Directory dir, String id) {
    if (!_validOnlineSubtitleId(id)) {
      throw const FormatException('Invalid subtitle version');
    }
    return path.join(dir.path, id);
  }

  Future<String> _materialize(String key, OnlineSubtitleFile file) async {
    final directory = await _onlineDirectory(key);
    final target = File(_versionPath(directory, file.id));
    await directory.create(recursive: true);
    if (!await target.exists() ||
        !listEquals(await target.readAsBytes(), file.content)) {
      final staging = await directory.createTemp('.version-');
      try {
        final temp = File(path.join(staging.path, 'content'));
        await temp.writeAsBytes(file.content, flush: true);
        await temp.rename(target.path);
      } finally {
        await staging.delete(recursive: true);
      }
    }
    return target.path;
  }

  Future<void> _restoreOnline(
    String url,
    String key,
    bool Function() current,
  ) async {
    final startOffsetRevision = _offsetRevisions[key] ?? 0;
    final hadPendingOffsetAtStart = _pendingOnlineOffsets.containsKey(key);
    final store = _onlineStore!;
    var state = await store.read(key);
    if (!current()) return;
    final legacy = PathMatcher.equivalenceKey(
      _onlineSource(url, _trackResolver(url)) ?? url,
    );
    final oldPath = _customPaths[legacy];
    final offset = _offsets[legacy];
    if (state == null && (oldPath != null || offset != null)) {
      OnlineSubtitleFile? imported;
      if (oldPath != null &&
          path.isWithin((await _subtitlesDirectoryResolver()).path, oldPath)) {
        final bytes = await _fileCacheGateway.readDocumentBytes(oldPath);
        final ext = path.extension(oldPath).toLowerCase();
        if (bytes != null &&
            supportedSubtitleExtensions.contains(ext) &&
            await _loadFromFile(oldPath) != null) {
          imported = OnlineSubtitleFile(
            '${_digest(oldPath)}$ext',
            path.basename(oldPath),
            bytes,
          );
        }
      }
      if (current() && (imported != null || offset != null)) {
        await store.select(
          key,
          imported?.id,
          file: imported,
          initialOffset: offset,
        );
        state = await store.read(key);
        if (state != null && state.selected == imported?.id) {
          if (imported != null) {
            _customPaths.remove(legacy);
            _customRawPaths.remove(legacy);
            await _persistCustomPaths();
          }
          _localOffsetsDirty = true;
          _localOffsetsRevision++;
          _offsets.remove(legacy);
          _offsetRawPaths.remove(legacy);
          await _persistOffsets();
        }
      }
    }
    final file = state?.file;
    String? local;
    if (file != null) {
      try {
        local = await _materialize(key, file);
      } on FormatException catch (error, stack) {
        AppLogService.warning(
          'online_subtitle_restore_invalid_id',
          error: error,
          stackTrace: stack,
        );
      } on FileSystemException catch (error, stack) {
        AppLogService.warning(
          'online_subtitle_restore_failed',
          error: error,
          stackTrace: stack,
        );
      }
    }
    if (!current()) return;
    if (!hadPendingOffsetAtStart &&
        (_offsetRevisions[key] ?? 0) == startOffsetRevision &&
        !_pendingOnlineOffsets.containsKey(key)) {
      _offsets.remove(key);
      if (state != null && state.offset != Duration.zero) {
        _offsets[key] = state.offset;
      }
    }
    _customPaths.remove(key);
    _selectedOriginals.remove(key);
    if (local != null) {
      _customPaths[key] = local;
    } else if (state?.selected?.startsWith('original:') == true) {
      _selectedOriginals[key] = state!.selected!;
    }
  }

  Future<List<({String sourcePath, String name})>> _onlineChoices(
    String url,
  ) async {
    final key = _trackKey(url);
    final dir = await _onlineDirectory(key);
    final choices = <({String sourcePath, String name})>[
      for (final choice in _originals(_trackResolver(url)).entries)
        (sourcePath: choice.key, name: choice.value.name),
    ];
    for (final file in await _onlineStore!.versions(key)) {
      try {
        choices.add((sourcePath: _versionPath(dir, file.id), name: file.name));
      } on FormatException catch (error, stack) {
        AppLogService.warning(
          'online_subtitle_choice_invalid_id id=${file.id}',
          error: error,
          stackTrace: stack,
        );
      }
    }
    return choices;
  }

  Future<SubtitleTrack> _selectOnline(String url, String source) async {
    final key = _trackKey(url);
    if (!_onlineWrites.add(key)) throw const SubtitleSourceChanged();
    try {
      final track = _trackResolver(url);
      final remote = _originals(track)[source];
      final revision = _trackRevisions[key];
      final generation = _generation;
      bool current() =>
          !_disposed &&
          generation == _generation &&
          _trackKey(url) == key &&
          _trackRevisions[key] == revision &&
          _generationJob?.status != SubtitleGenerationStatus.running;
      SubtitleTrack? loaded;
      String? id;
      if (remote != null && track != null) {
        id = source == 'original' ? null : source;
        loaded = await _loadAsmrTrack(
          id == null ? track : _selectedRemoteTrack(track, key, selected: id),
          isCurrent: current,
        );
      } else {
        id = path.basename(source);
        if (_versionPath(await _onlineDirectory(key), id) != source) {
          throw const SubtitleSourceChanged();
        }
        final file = await _onlineStore!.file(key, id);
        if (file != null) {
          loaded = await _loadFromFile(await _materialize(key, file));
        }
      }
      if (loaded == null || !current()) throw const SubtitleSourceChanged();
      await _onlineStore!.select(key, id);
      if (!current()) throw const SubtitleSourceChanged();
      _customPaths.remove(key);
      _selectedOriginals.remove(key);
      if (remote == null) {
        _customPaths[key] = loaded.sourcePath;
      } else if (id != null) {
        _selectedOriginals[key] = id;
      }
      return _applySubtitle(url, loaded);
    } finally {
      _onlineWrites.remove(key);
    }
  }

  Future<SubtitleTrack> _saveOnline(
    String url,
    Uint8List bytes,
    String extension, {
    required String name,
    String? kind,
    String? editing,
    bool Function()? isCancelled,
    VoidCallback? onCommitStarted,
  }) async {
    final key = _trackKey(url);
    if (!_onlineWrites.add(key)) throw const SubtitleSourceChanged();
    try {
      final ext = extension.toLowerCase();
      final previous = _customPaths[key];
      final existing = editing != null && previous == editing
          ? await _onlineStore!.file(key, path.basename(editing))
          : null;
      final update = existing != null && existing.id.startsWith('edited-');
      final prefix = kind == null ? '' : '$kind-';
      final id = update
          ? existing.id
          : '$prefix${_digest([key, DateTime.now().microsecondsSinceEpoch, name])}$ext';
      final file = OnlineSubtitleFile(id, name, bytes);
      final target = _versionPath(await _onlineDirectory(key), id);
      final parsed = await PlaybackSubtitleService._parseSubtitleBytes(
        sourcePath: target,
        bytes: bytes,
        extension: ext,
        allowEmpty: editing != null,
      );
      if (parsed == null) throw const FormatException('Invalid subtitle');
      if (_disposed || isCancelled?.call() == true) {
        throw const SubtitleTaskCancelled();
      }
      if (key != _trackKey(url) || previous != _customPaths[key]) {
        throw const SubtitleSourceChanged();
      }
      await _materialize(key, file);
      try {
        if (isCancelled?.call() == true) throw const SubtitleTaskCancelled();
        onCommitStarted?.call();
        await _onlineStore!.select(key, id, file: file);
      } catch (_) {
        try {
          if (update) {
            await _materialize(key, existing);
          } else {
            final targetFile = File(target);
            if (await targetFile.exists()) {
              await targetFile.delete();
            }
          }
        } catch (rollbackError, rollbackStack) {
          AppLogService.warning(
            'online_subtitle_save_rollback_failed',
            error: rollbackError,
            stackTrace: rollbackStack,
          );
        }
        rethrow;
      }
      if (_disposed || key != _trackKey(url)) {
        throw const SubtitleSourceChanged();
      }
      _selectedOriginals.remove(key);
      _customPaths[key] = target;
      return _applySubtitle(url, parsed);
    } finally {
      _onlineWrites.remove(key);
    }
  }
}
