part of 'windows_playback_bridge.dart';

typedef _WindowsQueueEntryKey = (String, Object?, Object?, String?);

class _WindowsPlaybackSession {
  _WindowsPlaybackSession(this.id, this.readNativePlaylist, this.startPlayer);
  final Future<void> Function(_WindowsPlaybackSession, Player) startPlayer;
  String? pinnedOutput;
  final String id;
  final Future<String> Function(Player)? readNativePlaylist;
  Player? player;
  VideoController? videoController;
  final subscriptions = <StreamSubscription<dynamic>>[];
  Future<void> serial = Future.value();
  bool retired = false, eventPending = false;
  bool isTemporary = false;
  int mountedVideoSurfaces = 0;
  bool hadVideoSurfaceAttached = false;
  bool stopAfterCurrentTrack = false,
      nativeQueueLimited = false,
      nativeOrderMatchesLogical = false;
  final nativeQueueIndices = <int, int>{};
  List<Map<String, Object?>>? lastQueueInput;
  Object? lastEventKey;
  int queueRevision = 0,
      externalQueueRevision = 0,
      emittedQueueRevision = -1,
      seekRevision = 0;
  Duration? lastProgressPosition;
  Duration? lastProgressElapsed;
  Duration? duration;

  Future<T> enqueue<T>(Future<T> Function() action) {
    final result = serial.then((_) => action());
    serial = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  List<Map<String, Object?>> _queue = [];
  List<String>? _cachedRetainedUris;
  Map<String, Object?>? _referenceItem;
  PlaybackMediaReference? _reference;

  List<Map<String, Object?>> get queue => _queue;
  set queue(List<Map<String, Object?>> items) {
    var retainedChanged = items.length != _queue.length;
    if (!retainedChanged) {
      for (var i = 0; i < items.length; i++) {
        if (items[i]['uri'] != _queue[i]['uri']) {
          retainedChanged = true;
          break;
        }
      }
    }
    _queue = items;
    if (retainedChanged) invalidateRetainedUris();
  }

  void invalidateRetainedUris() {
    _cachedRetainedUris = null;
    // A network retry can replace the URI on the current queue item in place.
    _referenceItem = null;
    _reference = null;
    queueRevision++;
  }

  ({String key, Duration start, Duration end})? abLoop;

  Future<void> applyAbLoop(NativePlayer platform, int queueIndex) async {
    final item = queue[queueIndex];
    if (abLoop?.key != _queueKey(item)) abLoop = null;
    // Keep the requested range keyed to this track while mpv runs to EOF.
    final loop = stopAfterCurrentTrack ? null : abLoop;
    final offset = referenceFor(item).startMs;
    String seconds(Duration point) => '${(offset + point.inMilliseconds) / 1000}';
    // Disarm the previous endpoint before changing an active range.
    await platform.setProperty('ab-loop-b', 'no');
    await platform.setProperty(
      'ab-loop-a',
      loop == null ? 'no' : seconds(loop.start),
    );
    if (loop != null) {
      await platform.setProperty('ab-loop-b', seconds(loop.end));
    }
  }

  int index = 0;
  Duration position = Duration.zero;
  Duration? pendingStart;
  String? requiredHeadphoneOutputId;
  double volume = 1, speed = 1, fade = 1;
  double? temporarySpeed;
  bool repeatOne = false,
      repeatAll = false,
      shuffle = false,
      wantsPlay = false,
      confirmedPlaying = false,
      completed = false,
      opening = false;
  NativeAudioEffects effects = NativeAudioEffects(
    state: AudioEffectsState.flat,
    channelSwapEnabled: false,
  );
  String? error;
  // A partially applied native edit can leave the retained decoder off index 0.
  int? retainedCurrentIndex;
  int commandId = 0,
      retryAttempt = 0,
      generation = 0,
      reuseRequestVersion = 0,
      transportVersion = 0,
      retryGeneration = 0,
      idleReleaseGeneration = 0;
  Timer? stallTimer;
  Duration? stallSince;
  Duration? stableProgressSince;
  int stallRecoveries = 0;
  int totalStallRecoveries = 0;
  bool watchingBuffering = false;

  void stopStallWatch({bool reset = false}) {
    stallTimer?.cancel();
    stallTimer = null;
    stallSince = null;
    if (reset) {
      stallRecoveries = 0;
      totalStallRecoveries = 0;
      stableProgressSince = null;
    }
  }

  Timer? retryTimer;
  Timer? idleReleaseTimer;
  Duration? retryStartedAt;

  static PlaybackMediaReference referenceFor(Map<String, Object?> item) {
    final parsed = PlaybackMediaReference.parse(item['uri'] as String);
    return PlaybackMediaReference(
      streamUrl: parsed.streamUrl,
      startMs: (item['clipStartMs'] as num?)?.toInt() ?? parsed.startMs,
      endMs: (item['clipEndMs'] as num?)?.toInt() ?? parsed.endMs,
      httpHeaders:
          (item['httpHeaders'] as Map?)?.cast<String, String>() ??
          parsed.httpHeaders,
    );
  }

  static String _nativeMediaPath(String uri) {
    if (!Platform.isWindows || uri.isEmpty) return uri;
    if (uri.startsWith(r'\\?\') || uri.startsWith(r'\\')) return uri;
    final hasDrivePrefix =
        uri.length >= 2 &&
        uri[1] == ':' &&
        ((uri.codeUnitAt(0) >= 65 && uri.codeUnitAt(0) <= 90) ||
            (uri.codeUnitAt(0) >= 97 && uri.codeUnitAt(0) <= 122));
    if (!hasDrivePrefix) return uri;
    final normalized = p.normalize(uri.replaceAll('/', r'\'));
    final trimmed = normalized.length > 3 && normalized.endsWith(r'\')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
    return r'\\?\' + trimmed;
  }

  static final _httpCacheSigner = (() {
    final random = Random.secure();
    return Hmac(sha256, List<int>.generate(32, (_) => random.nextInt(256)));
  })();

  static String _httpCacheKey(Map<String, String> headers) {
    final names = headers.keys.toList()..sort();
    return _httpCacheSigner
        .convert(
          utf8.encode(
            jsonEncode([
              for (final name in names) [name, headers[name]],
            ]),
          ),
        )
        .toString();
  }

  // Adjacent entries from a single remote source usually share credentials.
  // Keep only a per-operation snapshot so rotated credentials are never reused.
  static String Function(Map<String, String>) _batchHeaderKey() {
    Map<String, String>? previous;
    late String digest;
    return (headers) {
      if (!WindowsPlaybackBridge._sameHttpHeaders(headers, previous)) {
        previous = Map.of(headers);
        digest = _httpCacheKey(headers);
      }
      return digest;
    };
  }

  static Media mediaFor(
    Map<String, Object?> item, {
    required bool useNativeHttpCacheKey,
    String Function(Map<String, String>) headerKey = _httpCacheKey,
  }) {
    final reference = referenceFor(item);
    var resource = reference.streamUrl;
    if (useNativeHttpCacheKey && reference.httpHeaders.isNotEmpty) {
      final uri = Uri.parse(resource);
      if (uri.isScheme('http') || uri.isScheme('https')) {
        // media_kit caches headers globally by full URI and uses that cache on
        // mpv's load event. Keep the key stable across rebuilt entries with
        // the same request headers and separate differing header sets.
        // HTTP drops the fragment, so signed URL paths and queries stay intact.
        final key = headerKey(reference.httpHeaders);
        resource = uri
            .replace(
              fragment:
                  '${uri.hasFragment ? '${uri.fragment}&' : ''}doujin-native=$key',
            )
            .toString();
      }
    }
    return Media(
      resource,
      start: reference.isChapter
          ? Duration(milliseconds: reference.startMs)
          : null,
      end: reference.endMs == null
          ? null
          : Duration(milliseconds: reference.endMs!),
      httpHeaders: reference.httpHeaders,
    );
  }

  PlaybackMediaReference get reference {
    final item = queue[index];
    if (!identical(item, _referenceItem)) {
      _reference = referenceFor(item);
      _referenceItem = item;
    }
    return _reference!;
  }

  Duration absolutePosition(Duration relative) =>
      relative + Duration(milliseconds: reference.startMs);
  Duration clampPosition(Duration position) {
    final end = reference.durationMs;
    final milliseconds = position.inMilliseconds;
    return Duration(
      milliseconds: milliseconds.clamp(0, end ?? 0x7fffffffffffffff),
    );
  }

  Duration relativePosition(Duration absolute) =>
      clampPosition(absolute - Duration(milliseconds: reference.startMs));
  Duration? relativeDuration(Duration? absolute) {
    final chapterDuration = reference.durationMs;
    if (chapterDuration != null) return Duration(milliseconds: chapterDuration);
    return absolute == null || absolute <= Duration.zero
        ? null
        : relativePosition(absolute);
  }

  Duration? get currentDuration =>
      relativeDuration(player?.state.duration) ?? duration;

  void cancelRetry() {
    retryGeneration++;
    retryTimer?.cancel();
    retryTimer = null;
  }

  void cancelIdleRelease() {
    idleReleaseGeneration++;
    idleReleaseTimer?.cancel();
    idleReleaseTimer = null;
  }

  NativePlaybackSnapshot snapshot({bool includeRetainedUris = true}) {
    final currentQueue = queue;
    final currentIndex = index.clamp(0, currentQueue.length - 1);
    final item = currentQueue[currentIndex];
    final state = player?.state;
    final itemReference = currentIndex == index
        ? reference
        : referenceFor(item);
    return NativePlaybackSnapshot(
      sessionId: id,
      uri: item['uri'] as String?,
      path: item['path'] as String?,
      title: item['title'] as String?,
      subtitle: item['subtitle'] as String?,
      artUri: item['artUri'] as String?,
      playing: state?.playing == true && !opening && error == null,
      playWhenReady: wantsPlay,
      processingState: opening || pendingStart != null
          ? 'loading'
          : state == null
          ? completed
                ? 'completed'
                : 'idle'
          : completed || (!itemReference.isChapter && state.completed)
          ? 'completed'
          : state.buffering
          ? 'buffering'
          : 'ready',
      position: position,
      bufferedPosition: relativePosition(state?.buffer ?? Duration.zero),
      duration: currentDuration,
      volume: volume,
      speed: speed,
      boostGain: volume > 1 ? volume : 1,
      channelSwapEnabled: effects.channelSwapEnabled,
      audioEffects: effects.state,
      eqCapabilities: windowsEqCapabilities,
      error: error,
      queueIndex: currentIndex,
      retainedUris: includeRetainedUris
          ? (_cachedRetainedUris ??= immutableList(
              currentQueue.map((i) => i['uri'] as String),
            ))
          : const [],
      hasRetainedUrisPayload: includeRetainedUris,
      transportCommandId: commandId,
      stopAfterCurrentTrack: stopAfterCurrentTrack,
    );
  }

  static String _queueKey(Map<String, Object?> item) =>
      (item['path'] ?? item['uri']) as String;

  static _WindowsQueueEntryKey _queueEntryKey(
    Map<String, Object?> item,
    String Function(Map<String, String>) headerKey,
  ) {
    final headers = item['httpHeaders'] as Map?;
    return (
      _queueKey(item),
      item['clipStartMs'],
      item['clipEndMs'],
      headers == null
          ? null
          : headers.isEmpty
          ? ''
          : headerKey(headers.cast<String, String>()),
    );
  }

  Future<List<int>> nativeEntryIds(Player player) async {
    final platform = player.platform;
    if (readNativePlaylist == null && platform is! NativePlayer) {
      return player.state.playlist.medias.map(mockMediaId).toList();
    }
    // mpv FORMAT_STRING prints NODE properties as JSON. The physical order and
    // stable entry IDs remain distinct even when multiple entries share a URI.
    final raw = readNativePlaylist != null
        ? await readNativePlaylist!(player)
        : await (platform as NativePlayer).getProperty('playlist');
    if (raw.length >= 128 * 1024) return compute(_decodeNativeEntryIds, raw);
    return _decodeNativeEntryIds(raw);
  }

  static List<int> _decodeNativeEntryIds(String raw) {
    final entries = jsonDecode(raw);
    if (entries is! List) throw FormatException('Invalid native playlist', raw);
    final ids = <int>[];
    final seen = <int>{};
    for (final entry in entries) {
      final id = entry is Map ? entry['id'] : null;
      if (id is! int || !seen.add(id)) {
        throw FormatException('Invalid native playlist entry ID', entry);
      }
      ids.add(id);
    }
    return ids;
  }

  Future<int?> currentNativeEntryId(Player player) async {
    final platform = player.platform;
    if (platform is NativePlayer) {
      final index = int.parse(
        await platform.getProperty('playlist-playing-pos'),
      );
      return index < 0
          ? null
          : int.parse(await platform.getProperty('playlist/$index/id'));
    }
    final playlist = player.state.playlist;
    return playlist.index < 0 || playlist.index >= playlist.medias.length
        ? null
        : mockMediaId(playlist.medias[playlist.index]);
  }

  Future<void> mapNativeEntries(Player player) async {
    final generation = this.generation;
    final ids = await nativeEntryIds(player);
    if (retired ||
        !identical(this.player, player) ||
        generation != this.generation) {
      return;
    }
    _setNativeEntryOrder(ids);
  }

  void _setNativeEntryOrder(List<int> ids, {List<int>? logicalIndices}) {
    if (ids.isEmpty) throw StateError('Current native playlist is empty');
    nativeQueueIndices
      ..clear()
      ..addAll({
        for (var i = 0; i < ids.length; i++)
          ids[i]: nativeQueueLimited ? index : logicalIndices?[i] ?? i,
      });
  }

  Future<void> keepCurrentNativeEntry(Player player) async {
    final platform = player.platform;
    final currentId = await currentNativeEntryId(player);
    final logicalIndex = nativeQueueIndices[currentId];
    if (currentId == null || logicalIndex == null) {
      throw StateError('Current native entry is unmapped');
    }
    if (platform is NativePlayer) {
      // mpv keeps the current decoder. Synchronize media_kit's public queue
      // state once so later edits still operate on the same physical entries.
      final current = mediaFor(
        queue[logicalIndex],
        useNativeHttpCacheKey: true,
      );
      final playlist = Playlist([current]);
      await platform.command(['playlist-clear']);
      if (await platform.getProperty('playlist-count') != '1' ||
          int.tryParse(await platform.getProperty('playlist/0/id')) !=
              currentId) {
        throw StateError('Current native entry was not retained');
      }
      platform.current = playlist.medias;
      platform.state = platform.state.copyWith(playlist: playlist);
    } else {
      final ids = await nativeEntryIds(player);
      final currentIndex = ids.indexOf(currentId);
      if (currentIndex < 0) throw StateError('Current native entry is missing');
      for (var i = ids.length - 1; i >= 0; i--) {
        if (i != currentIndex) await player.remove(i);
      }
    }
    index = logicalIndex;
    nativeQueueLimited = true;
    _setNativeEntryOrder([currentId]);
  }

  static Future<bool> _appendNativePlaylist(
    NativePlayer native,
    Iterable<String> paths,
    bool Function() isCurrent, {
    Future<void> Function()? beforeAppend,
  }) async {
    final playlist = StringBuffer('#EXTM3U\n');
    final slice = Stopwatch()..start();
    for (final path in paths) {
      if (slice.elapsedMicroseconds >= 2000) {
        await Future<void>.delayed(Duration.zero);
        if (!isCurrent()) return false;
        slice.reset();
      }
      final local = p.windows.isAbsolute(path);
      final scheme = local ? null : Uri.tryParse(path)?.scheme;
      if (path.trim() != path ||
          path.contains('\r') ||
          path.contains('\n') ||
          !(local || scheme == 'http' || scheme == 'https')) {
        // The line-oriented playlist format cannot represent every URI.
        return false;
      }
      playlist.writeln(path);
    }
    final Directory directory;
    try {
      directory = await Directory.systemTemp.createTemp('doujin-playlist-');
    } on FileSystemException {
      return false;
    }
    final file = File(p.join(directory.path, 'queue.m3u8'));
    try {
      try {
        await file.writeAsString(playlist.toString());
      } on FileSystemException {
        return false;
      }
      if (!isCurrent()) return false;
      if (beforeAppend != null) await beforeAppend();
      if (!isCurrent()) return false;
      await native.command(['loadlist', file.path, 'append']);
      return true;
    } finally {
      try {
        if (await file.exists()) await file.delete();
        await directory.delete();
      } on FileSystemException catch (error, stack) {
        AppLogService.warning(
          'windows_playlist_temporary_cleanup_failed',
          error: error,
          stackTrace: stack,
        );
      }
    }
  }

  static Set<int> _stationaryTokens(List<int?> desired) {
    // Keep the longest subsequence already in physical order. A
    // queue-head drag to the tail then moves that entry only once.
    final tails = <int>[];
    final predecessors = <int, int?>{};
    for (final token in desired) {
      if (token == null) continue;
      var low = 0, high = tails.length;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        if (tails[middle] < token) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      predecessors[token] = low == 0 ? null : tails[low - 1];
      if (low == tails.length) {
        tails.add(token);
      } else {
        tails[low] = token;
      }
    }
    final stationary = <int>{};
    int? token = tails.lastOrNull;
    while (token != null) {
      stationary.add(token);
      token = predecessors[token];
    }
    return stationary;
  }

  Future<void> updateQueue(
    List<Map<String, Object?>> queue, {
    int? queueStartIndex,
    required bool Function() isCurrent,
    bool restoreNativeQueue = false,
  }) async {
    final editGeneration = generation;
    final previousQueue = this.queue;
    final previous = previousQueue[this.index];
    final items = List<Map<String, Object?>>.of(queue);
    final headerKey = _batchHeaderKey();
    _WindowsQueueEntryKey keyOf(Map<String, Object?> item) =>
        _queueEntryKey(item, headerKey);
    final previousKey = keyOf(previous);
    final itemKeys = items.map(keyOf).toList(growable: true);
    var index = -1;
    if (queueStartIndex != null && itemKeys[queueStartIndex] == previousKey) {
      index = queueStartIndex;
    } else {
      var occurrence = previousQueue
          .take(this.index)
          .where((item) => keyOf(item) == previousKey)
          .length;
      for (var i = 0; i < items.length; i++) {
        if (itemKeys[i] == previousKey && occurrence-- == 0) {
          index = i;
          break;
        }
      }
    }
    final retainCurrent = index < 0;
    if (index < 0) {
      // Finish the removed current item with its existing decoder.
      items.insert(0, previous);
      itemKeys.insert(0, previousKey);
      index = 0;
    }
    final keepRetained =
        retainCurrent ||
        ((restoreNativeQueue || identical(queue, previousQueue)) &&
            this.index == retainedCurrentIndex &&
            index == retainedCurrentIndex);
    final player = this.player;
    if (player != null && (!nativeQueueLimited || restoreNativeQueue)) {
      // mpv shuffles physical entries; their IDs remain stable even when URIs
      // repeat. Reconcile edits against that order without reopening the decoder.
      final preserveShuffleOrder = player.state.shuffle && !restoreNativeQueue;
      final ids = await nativeEntryIds(player);
      if (!isCurrent() || !identical(this.player, player)) return;
      final physicalQueue = [
        for (final id in ids) previousQueue[nativeQueueIndices[id]!],
      ];
      final currentToken = ids.indexWhere(
        (id) => nativeQueueIndices[id] == this.index,
      );
      if (currentToken < 0) throw StateError('Current native entry is missing');
      final order = List.generate(physicalQueue.length, (i) => i);
      final addedItems = <Map<String, Object?>>[];
      var replacing = false;
      try {
        final available = <(_WindowsQueueEntryKey, Object?), List<int>>{};
        final tokensByLogicalIndex = List<int?>.filled(
          previousQueue.length,
          null,
        );
        for (var i = 0; i < physicalQueue.length; i++) {
          tokensByLogicalIndex[nativeQueueIndices[ids[i]]!] = i;
        }
        for (final token in tokensByLogicalIndex) {
          if (token == null || token == currentToken) continue;
          final item = physicalQueue[token];
          available
              .putIfAbsent((keyOf(item), item['uri']), () => [])
              .add(token);
        }
        final cursors = <(_WindowsQueueEntryKey, Object?), int>{};
        final desired = <int?>[];
        for (var i = 0; i < items.length; i++) {
          if (i == index) {
            desired.add(currentToken);
            continue;
          }
          final key = (itemKeys[i], items[i]['uri']);
          final tokens = available[key];
          final cursor = cursors[key] ?? 0;
          if (tokens != null && cursor < tokens.length) {
            desired.add(tokens[cursor]);
            cursors[key] = cursor + 1;
          } else {
            desired.add(null);
          }
        }
        final retained = desired.whereType<int>().toSet();
        final stationary = preserveShuffleOrder
            ? const <int>{}
            : _stationaryTokens(desired);
        final platform = player.platform;
        final native = platform is NativePlayer ? platform : null;
        // Batch media_kit's Dart playlist state update once across removals,
        // appends, and moves to avoid O(K*N) / O(K*N log N) copies in NativePlayer.
        List<Media>? nativeMedias;
        var nativeMediasMutated = false;
        try {
          // Removals plus the minimum moves give a lower bound on mpv
          // commands. Keep isolated edits and shuffled physical IDs intact.
          final replaceTail =
              native != null &&
              !preserveShuffleOrder &&
              !restoreNativeQueue &&
              !player.state.completed &&
              native.current.length == ids.length &&
              order.length - stationary.length >= max(32, desired.length ~/ 8);
          // Leave native transitions observable while staging a replacement.
          // The session lane will process them if the entry advances first.
          opening = !replaceTail;
          if (replaceTail) {
            nativeMedias = [native.current[currentToken]];
            desired.fillRange(0, desired.length, null);
            desired[index] = currentToken;
          }
          Future<void> retainDecoder() async {
            if (!replaceTail || replacing) return;
            // Prepare the playlist first. A track may have advanced while
            // generating the file, so verify the decoder just before clearing.
            if (await currentNativeEntryId(player) != ids[currentToken] ||
                editGeneration != generation ||
                player.state.completed) {
              throw const _WindowsBridgeFailure(
                NativeErrorCode.playerError,
                'The playing entry changed during the queue update',
              );
            }
            if (!isCurrent()) return;
            opening = true;
            replacing = true;
            await native.command(['playlist-clear']);
            if (!isCurrent()) return;
            if (await native.getProperty('playlist-count') != '1' ||
                await native.getProperty('playlist/0/id') !=
                    '${ids[currentToken]}') {
              throw StateError('Current native entry was not retained');
            }
            order
              ..clear()
              ..add(currentToken);
            nativeMediasMutated = true;
          }

          for (var i = order.length - 1; !replaceTail && i >= 0; i--) {
            if (!retained.contains(order[i])) {
              if (native != null) {
                await native.command(['playlist-remove', '$i']);
                if (!isCurrent()) return;
                nativeMedias ??= List<Media>.of(native.current);
                if (i < nativeMedias.length) nativeMedias.removeAt(i);
                nativeMediasMutated = true;
              } else {
                await player.remove(i);
                if (!isCurrent()) return;
              }
              order.removeAt(i);
            }
          }
          final additions = <int>[
            for (var i = 0; i < desired.length; i++)
              if (desired[i] == null) i,
          ];
          var nextAddition = 0;
          if (native != null && additions.length >= 32) {
            final medias = <Media>[];
            final slice = Stopwatch()..start();
            for (final i in additions) {
              medias.add(
                mediaFor(
                  items[i],
                  useNativeHttpCacheKey: true,
                  headerKey: headerKey,
                ),
              );
              if (slice.elapsedMicroseconds >= 2000) {
                await Future<void>.delayed(Duration.zero);
                if (!isCurrent()) return;
                slice.reset();
              }
            }
            final paths = medias.map((media) => _nativeMediaPath(media.uri));
            final initialCount = replaceTail ? 1 : order.length;
            final appended = await _appendNativePlaylist(
              native,
              paths,
              isCurrent,
              beforeAppend: replaceTail ? retainDecoder : null,
            );
            if (!isCurrent()) return;
            if (appended) {
              final count = await native.getProperty('playlist-count');
              if (!isCurrent()) return;
              if (count != '$initialCount') {
                if (count != '${initialCount + additions.length}') {
                  throw StateError(
                    'Native playlist restore appended an unexpected count',
                  );
                }
                nativeMedias ??= List<Media>.of(native.current);
                nativeMedias.addAll(medias);
                nativeMediasMutated = true;
                for (final i in additions) {
                  final token = -1 - addedItems.length;
                  desired[i] = token;
                  order.add(token);
                  addedItems.add(items[i]);
                }
                nextAddition = additions.length;
              }
            }
          }
          if (replaceTail && !replacing) {
            await retainDecoder();
            if (!isCurrent()) return;
          }
          for (; nextAddition < additions.length; nextAddition++) {
            final i = additions[nextAddition];
            final media = mediaFor(
              items[i],
              useNativeHttpCacheKey: native != null,
              headerKey: headerKey,
            );
            if (native != null) {
              await native.command([
                'loadfile',
                _nativeMediaPath(media.uri),
                'append',
              ]);
              if (!isCurrent()) return;
              nativeMedias ??= List<Media>.of(native.current);
              nativeMedias.add(media);
              nativeMediasMutated = true;
            } else {
              await player.add(media);
              if (!isCurrent()) return;
            }
            final token = -1 - addedItems.length;
            desired[i] = token;
            order.add(token);
            addedItems.add(items[i]);
          }
          if (replaceTail || (restoreNativeQueue && ids.length == 1)) {
            // Appended entries are already in order. Move the retained decoder
            // once instead of moving every entry that preceded it.
            if (index > 0) {
              if (native != null) {
                await native.command(['playlist-move', '0', '${index + 1}']);
                if (!isCurrent()) return;
                nativeMedias ??= List<Media>.of(native.current);
                if (nativeMedias.isNotEmpty && index < nativeMedias.length) {
                  nativeMedias.insert(index, nativeMedias.removeAt(0));
                }
                nativeMediasMutated = true;
              } else {
                await player.move(0, index + 1);
                if (!isCurrent()) return;
              }
              order.insert(index, order.removeAt(0));
            }
          } else if (!preserveShuffleOrder &&
              desired.length == order.length &&
              desired.asMap().entries.every(
                (entry) => entry.value == order[order.length - 1 - entry.key],
              )) {
            // Each move extends the reversed prefix by one entry. Build
            // this order once, even on a partial failure, for retry and recovery.
            final tail = order.length - 1;
            var moved = 0;
            try {
              while (moved < tail) {
                if (native != null) {
                  await native.command(['playlist-move', '${moved + 1}', '0']);
                } else {
                  await player.move(moved + 1, 0);
                }
                moved++;
                if (!isCurrent()) return;
              }
            } finally {
              if (moved > 0) {
                List<T> reordered<T>(List<T> entries) => [
                  ...entries.reversed.skip(entries.length - moved - 1),
                  ...entries.skip(moved + 1),
                ];
                order.setAll(0, reordered(order));
                if (native != null) {
                  nativeMedias = reordered(nativeMedias ?? native.current);
                  nativeMediasMutated = true;
                }
              }
            }
          } else if (!preserveShuffleOrder) {
            final positions = <int, int>{
              for (var i = 0; i < order.length; i++) order[i]: i,
            };
            var nextIndex = order.length;
            for (var i = desired.length - 1; i >= 0; i--) {
              final token = desired[i]!;
              if (stationary.contains(token)) {
                // Read a stationary anchor only when a move precedes it.
                if (i > 0 && !stationary.contains(desired[i - 1])) {
                  nextIndex = positions[token]!;
                }
              } else {
                final from = positions[token]!;
                final to = nextIndex;
                // mpv inserts before the original target index. Passing length
                // places an entry at the tail even when it moves forward.
                final destination = from < to ? to - 1 : to;
                if (from != destination) {
                  if (native != null) {
                    await native.command(['playlist-move', '$from', '$to']);
                    if (!isCurrent()) return;
                    nativeMedias ??= List<Media>.of(native.current);
                    if (from < nativeMedias.length &&
                        destination < nativeMedias.length) {
                      nativeMedias.insert(
                        destination,
                        nativeMedias.removeAt(from),
                      );
                    }
                    nativeMediasMutated = true;
                  } else {
                    await player.move(from, to);
                    if (!isCurrent()) return;
                  }
                  order.insert(destination, order.removeAt(from));
                  final start = from < destination ? from : destination;
                  final end = from < destination ? destination : from;
                  for (var pos = start; pos <= end; pos++) {
                    positions[order[pos]] = pos;
                  }
                }
                nextIndex = destination;
              }
              if (!isCurrent()) return;
            }
          }
        } finally {
          if (native != null && nativeMediasMutated && nativeMedias != null) {
            final currentPos = order.indexOf(currentToken);
            native.current = nativeMedias;
            native.state = native.state.copyWith(
              playlist: native.state.playlist.copyWith(
                medias: nativeMedias,
                index: currentPos >= 0
                    ? currentPos
                    : native.state.playlist.index,
              ),
            );
          }
        }
        final editedIds = addedItems.isEmpty
            ? [for (final token in order) ids[token]]
            : await nativeEntryIds(player);
        if (!isCurrent() || !identical(this.player, player)) return;
        nativeQueueLimited = false;
        nativeOrderMatchesLogical = !preserveShuffleOrder;
        if (preserveShuffleOrder) {
          final logicalIndicesByToken = {
            for (var i = 0; i < desired.length; i++) desired[i]!: i,
          };
          _setNativeEntryOrder(
            editedIds,
            logicalIndices: [
              for (final token in order) logicalIndicesByToken[token]!,
            ],
          );
        } else {
          _setNativeEntryOrder(editedIds);
        }
      } catch (_) {
        if (isCurrent() && replacing) {
          // The bulk replacement deliberately dropped entries that were not
          // removed by the user. Never publish its temporary partial queue.
          if (editGeneration == generation) wantsPlay = false;
          await releasePlayer();
        } else if (isCurrent() && opening && !restoreNativeQueue) {
          // Earlier successful edits remain applied when a later command fails.
          lastQueueInput = null;
          nativeOrderMatchesLogical = false;
          this.queue = [
            for (final token in order)
              token >= 0 ? physicalQueue[token] : addedItems[-token - 1],
          ];
          this.index = order.indexOf(currentToken);
          retainedCurrentIndex = keepRetained ? this.index : null;
          await mapNativeEntries(player);
        }
        rethrow;
      } finally {
        opening = false;
      }
    }
    lastQueueInput = null;
    this.queue = items;
    this.index = index;
    retainedCurrentIndex = keepRetained ? index : null;
    if (nativeQueueLimited && !restoreNativeQueue) {
      // Keep the single retained native entry mapped to its new logical index
      // so disabling stopAfterCurrentTrack later restores the full queue cleanly.
      nativeQueueIndices.updateAll((_, _) => index);
    }
    if (restoreNativeQueue) nativeQueueLimited = false;
    if (player != null &&
        pendingStart != null &&
        player.state.duration > Duration.zero) {
      await restorePendingPosition(player, isCurrent: isCurrent);
    }
  }

  Future<void> restorePendingPosition(
    Player player, {
    required bool Function() isCurrent,
  }) async {
    final target = pendingStart!;
    final generation = this.generation;
    // Ignore decoder positions from the start of the file until the seek lands.
    try {
      await player.seek(absolutePosition(target));
    } finally {
      pendingStart = null;
    }
    if (isCurrent() &&
        generation == this.generation &&
        identical(this.player, player) &&
        wantsPlay) {
      await startPlayer(this, player);
    }
  }

  Future<void> releasePlayer() async {
    stopStallWatch(reset: true);
    cancelRetry();
    cancelIdleRelease();
    temporarySpeed = null;
    confirmedPlaying = false;
    final current = player;
    if (current == null) return;
    if (current.state.duration > Duration.zero) {
      duration = relativeDuration(current.state.duration);
    }
    final hadVideoController = videoController != null;
    player = null;
    pinnedOutput = null;
    nativeQueueIndices.clear();
    nativeQueueLimited = false;
    nativeOrderMatchesLogical = false;
    videoController = null;
    hadVideoSurfaceAttached = mountedVideoSurfaces > 0;
    pendingStart = null;
    lastProgressPosition = null;
    lastProgressElapsed = null;
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    subscriptions.clear();
    if (hadVideoController) {
      final platform = current.platform;
      if (platform != null) {
        try {
          await platform.waitForVideoControllerInitializationIfAttached.timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
        } catch (_) {
          // Ignore video controller init failures while tearing down the player.
        }
      }
    }
    await current.dispose();
  }
}
