part of 'remote_library_controller.dart';

extension _LanPeers on RemoteLibraryController {
  String? _pairKey(RemoteMediaSource source) =>
      source.isLan ? LanPairing.keyOf(_secretsBySourceId[source.id]) : null;

  String? _savedPairSecret(String id) {
    for (final source in sources) {
      if (source.isLan && source.lanServerId == id) {
        return _secretsBySourceId[source.id];
      }
    }
    return null;
  }

  String? _credentialFor(String id) {
    final source = sourceById(id);
    if (source == null) return null;
    return source.isLan ? _lanToken(source) : _secretsBySourceId[id];
  }

  String? _lanToken(RemoteMediaSource source) {
    final key = _pairKey(source);
    if (key == null) return _secretsBySourceId[source.id];
    if (_secretsBySourceId[source.id]!.startsWith(LanPairing.publicPrefix)) {
      return null;
    }
    final local = _lanServer?.serverId;
    final peer = source.lanServerId;
    if (local == null || local.isEmpty || peer == null) return null;
    return LanPairing.token(key, local, peer);
  }

  Future<String> _pairWith(Uri address, String id, String? pin) async {
    final server = _lanServer!;
    final key = LanPairing.randomKey();
    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 5);
    final prefix = pin == null ? LanPairing.publicPrefix : LanPairing.prefix;
    final secret = '$prefix$key';
    server.pairing.pending[id] = secret;
    try {
      final request = await client.postUrl(
        RemoteLibraryController._resolveLanPath(address, '/api/v1/pair'),
      );
      request.followRedirects = false;
      if (pin != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $pin');
      }
      request.headers.contentType = ContentType.json;
      request.add(
        utf8.encode(
          jsonEncode({
            'serverId': server.serverId,
            'recipient': id,
            'port': server.boundPort,
            'key': key,
          }),
        ),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      await response.drain<void>().timeout(const Duration(seconds: 5));
      if (response.statusCode == HttpStatus.unauthorized) {
        throw const HttpException('remote_source_unauthorized');
      }
      if (response.statusCode != HttpStatus.ok || !server.isRunning) {
        throw const HttpException('lan_pair_failed');
      }
      return secret;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _acceptPeer(
    Uri address,
    String id,
    String key,
    bool public,
  ) async {
    final server = _lanServer!;
    if (_disposed ||
        !server.isRunning ||
        server.pairing.pending.containsKey(id)) {
      return false;
    }
    await initialize();
    RemoteMediaSource? pairedSource() =>
        _sources.where((s) => s.isLan && s.lanServerId == id).firstOrNull;
    final original = pairedSource();
    final originalSecret = original == null
        ? null
        : _secretsBySourceId[original.id];
    // The caller must prove control of the listening port on its own socket IP.
    final info = await _probeLanServerInfo(address, key: key, expectedId: id);
    if (info == null ||
        !info.pairing ||
        (public && !info.openPairing) ||
        _disposed ||
        !server.isRunning) {
      return false;
    }
    await _queueSourceMutation(() {
      final existing = pairedSource();
      final sourceConfigChanged =
          original != null &&
          (existing == null ||
              existing.id != original.id ||
              existing.name != original.name ||
              existing.baseUrl != original.baseUrl ||
              existing.username != original.username ||
              existing.secretConfigured != original.secretConfigured ||
              _secretsBySourceId[existing.id] != originalSecret);
      if (existing?.id != original?.id ||
          sourceConfigChanged ||
          !server.isRunning ||
          _pendingSourceRemovals.contains(existing?.id) ||
          (public &&
              (server.settings.requireAccessCode ||
                  existing?.secretConfigured == true))) {
        throw StateError('Pairing cancelled');
      }
      return _saveSource(
        id: existing?.id,
        type: RemoteMediaSourceType.windowsLan,
        name: existing?.name ?? info.name,
        baseUri: address,
        username: '',
        secret: '${public ? LanPairing.publicPrefix : LanPairing.prefix}$key',
        clearSecret: false,
        verifiedPeer: info,
      );
    });
    return true;
  }

  void _sharingChanged() {
    if (_disposed) return;
    notifyListeners();
    if (_initialized) _schedulePeers(immediate: true);
  }

  void _schedulePeers({bool immediate = false}) {
    final server = _lanServer;
    if (server == null || _disposed) return;
    _peerTimer?.cancel();
    if (!sources.any(isPaired) &&
        !(server.isRunning && sources.any((s) => s.isLan))) {
      return;
    }
    _peerTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(checkPairedDevices());
    });
    if (immediate) unawaited(checkPairedDevices(sync: true));
  }

  Future<void> _updatePeerPermissions(
    RemoteMediaSource source,
    _LanInfo info,
  ) async {
    final index = _sources.indexOf(source);
    if (_disposed ||
        index < 0 ||
        (source.allowSync == info.allowSync &&
            source.allowEdit == info.allowEdit &&
            source.allowMetadataEdit == info.allowMetadataEdit)) {
      return;
    }
    final updated = source.copyWith(
      allowSync: info.allowSync,
      allowEdit: info.allowEdit,
      allowMetadataEdit: info.allowMetadataEdit,
    );
    _sources[index] = updated;
    _refreshSourcesView();
    await _persistSources();
    notifyListeners();
    if (!source.allowSync && updated.allowSync) {
      // The catalog fetched before permission was granted has no collection IDs.
      unawaited(_restoreConnectedPeer(updated.id));
    }
  }

  Future<void> _syncConnectedPeer(RemoteMediaSource source) async {
    if (_disposed ||
        !lanSyncEnabled ||
        !source.allowSync ||
        _pairKey(source) == null) {
      return;
    }
    try {
      await syncWithLanSource(source.id);
    } on Object catch (error) {
      AppLogService.warning('lan_pair_sync_failed', error: error);
    }
  }

  Future<void> _restoreConnectedPeer(String id) async {
    final source = sourceById(id);
    if (_disposed || source == null) return;
    try {
      await refreshSource(id);
      final current = sourceById(id);
      if (current != null) await _syncConnectedPeer(current);
    } on Object {
      // refreshSource has already reported the failure and updated reachability.
    }
  }

  Future<void> _checkPeers(bool sync) async {
    if (_disposed || _lanServer == null) return;
    final offline = <RemoteMediaSource>[];
    for (final source in sources) {
      if (!source.isLan || _disposed) continue;
      try {
        if (_pairKey(source) == null) {
          final pin = _secretsBySourceId[source.id];
          if (!_lanServer.isRunning) continue;
          if (pin == null) {
            if (_lanServer.settings.requireAccessCode ||
                source.secretConfigured) {
              continue;
            }
          } else if (!sync ||
              source.lanServerId == null ||
              !RegExp(r'^[0-9]{6}$').hasMatch(pin)) {
            continue;
          }
          final info = await _probeLanServerInfo(
            Uri.parse(source.baseUrl),
            expectedId: source.lanServerId,
          );
          if (info != null &&
              info.pairing &&
              info.serverId != null &&
              (pin != null || info.openPairing) &&
              sourceById(source.id) == source) {
            await _queueSourceMutation(() {
              if (sourceById(source.id) != source || !_lanServer.isRunning) {
                throw StateError('Source changed');
              }
              return _saveSource(
                id: source.id,
                type: source.type,
                name: source.name,
                baseUri: Uri.parse(source.baseUrl),
                username: source.username,
                secret: null,
                clearSecret: false,
                pairingCandidate: info,
              );
            });
          }
          continue;
        }
        final wasOffline = isSourceOffline(source.id);
        if (!await probeSourceConnection(source.id)) {
          offline.add(source);
        } else if (sync && !wasOffline) {
          await _restoreConnectedPeer(source.id);
        }
      } on Object catch (error) {
        AppLogService.warning('lan_peer_check_failed', error: error);
      }
    }
    if (_disposed || offline.isEmpty) return;
    final List<LanDiscoveredServer> nearby;
    try {
      nearby = await _discoverPeers();
    } on Object catch (error) {
      AppLogService.warning('lan_peer_discovery_failed', error: error);
      return;
    }
    for (final source in offline) {
      if (_disposed || sourceById(source.id) != source) continue;
      final key = _pairKey(source);
      if (key == null) continue;
      for (final candidate in nearby) {
        if (candidate.serverId != source.lanServerId ||
            candidate.baseUrl == source.baseUrl) {
          continue;
        }
        final address = Uri.parse(candidate.baseUrl);
        final info = await _probeLanServerInfo(
          address,
          key: key,
          expectedId: source.lanServerId,
        );
        if (info == null ||
            (info.authRequired && _lanToken(source) == null) ||
            _disposed ||
            sourceById(source.id) != source) {
          continue;
        }
        try {
          final updated = await _queueSourceMutation(() {
            if (sourceById(source.id) != source) {
              throw StateError('Source changed');
            }
            return _saveSource(
              id: source.id,
              type: source.type,
              name: source.name,
              baseUri: address,
              username: '',
              secret: null,
              clearSecret: false,
              verifiedPeer: info,
            );
          });
          await _restoreConnectedPeer(updated.id);
        } on Object catch (error) {
          AppLogService.warning('lan_peer_reconnect_failed', error: error);
        }
        break;
      }
    }
  }
}
