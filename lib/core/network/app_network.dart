import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../logging/app_log_service.dart';
import '../platform/network_platform_service.dart';
import 'dns_server_resolver.dart';
import 'network_route_settings.dart';
import 'network_socket.dart';

/// One loopback transport for Dart and FFmpeg/libmpv. CONNECT copies encrypted
/// bytes, so origin certificates and TLS host names remain the client's job.
class AppNetwork extends HttpOverrides {
  AppNetwork({
    Future<String> Function(Uri)? resolveSystemProxy,
    Future<void> Function(NetworkRouteSettings, String?)? applyNativeRoute,
    DnsServerResolver Function(InternetAddress)? createDnsResolver,
    Future<ConnectionTask<Socket>> Function(InternetAddress, int)?
    startSocketConnect,
    Duration Function()? monotonicElapsed,
    Duration addressConnectTimeout = const Duration(seconds: 8),
    bool runInBackgroundIsolate = false,
  }) : _resolveSystemProxy =
           resolveSystemProxy ?? NetworkPlatformService().resolveSystemProxy,
       _applyNativeRoute =
           applyNativeRoute ?? NetworkPlatformService().applyNetworkRoute,
       _createDnsResolver = createDnsResolver ?? DnsServerResolver.new,
       _startSocketConnect = startSocketConnect ?? Socket.startConnect,
       _elapsed = monotonicElapsed ?? (() => _clock.elapsed),
       _addressConnectTimeout = addressConnectTimeout,
       _runInBackgroundIsolate = runInBackgroundIsolate;

  static final instance = AppNetwork(runInBackgroundIsolate: true);
  static final _clock = Stopwatch()..start();
  static const _systemProxyCacheTtl = Duration(seconds: 20);
  static const _systemProxyCacheLimit = 128;
  final Future<String> Function(Uri) _resolveSystemProxy;
  final Future<void> Function(NetworkRouteSettings, String?) _applyNativeRoute;
  final DnsServerResolver Function(InternetAddress) _createDnsResolver;
  final Future<ConnectionTask<Socket>> Function(InternetAddress, int)
  _startSocketConnect;
  final Duration Function() _elapsed;
  final Duration _addressConnectTimeout;
  final bool _runInBackgroundIsolate;
  final _pendingSystemProxyRoutes = <Uri, Future<List<_ProxyRoute>>>{};
  final _cachedSystemProxyRoutes =
      <Uri, ({List<_ProxyRoute> routes, Duration expiresAt})>{};
  final _connectionAttempts = <ConnectionTask<Socket>>{};
  final _connecting = <Completer<Socket>>{};
  final _retiredDnsResolvers = <_ManagedDnsResolver>{};
  _ManagedDnsResolver? _dnsResolver;
  ServerSocket? _server;
  Isolate? _workerIsolate;
  ReceivePort? _workerReceivePort;
  SendPort? _workerSendPort;
  int? _workerProxyPort;
  int _workerRpcId = 0;
  final _workerPendingRpcs = <int, Completer<Object?>>{};
  Future<void>? _starting;
  Future<void> _configureTail = Future<void>.value();
  int _lifecycleGeneration = 0;
  HttpOverrides? _previousOverrides;
  bool _installed = false;
  NetworkRouteSettings _settings = const NetworkRouteSettings();
  String? _password;
  final _sockets = <Socket>{};

  String get proxyUrl {
    final port = _workerProxyPort ?? _server?.port;
    if (port == null) throw StateError('Application network has not started');
    return 'http://127.0.0.1:$port';
  }

  Future<void> ensureStarted() => _starting ??= _start();

  Future<void> _start() async {
    if (_runInBackgroundIsolate) {
      await _startWorkerIsolate();
      return;
    }
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      server.listen((socket) {
        _enableTcpNoDelay(socket);
        _sockets.add(socket);
        unawaited(_handle(socket));
      });
    } catch (_) {
      _starting = null;
      rethrow;
    }
  }

  Future<void> _startWorkerIsolate() async {
    final receivePort = ReceivePort();
    final ready = Completer<(SendPort, int)>();
    _workerReceivePort = receivePort;
    receivePort.listen((message) {
      if (message is! List<Object?> || message.isEmpty) return;
      final kind = message[0];
      if (kind == 'ready') {
        if (!ready.isCompleted) {
          ready.complete((message[1]! as SendPort, message[2]! as int));
        }
      } else if (kind == 'startError') {
        if (!ready.isCompleted) {
          ready.completeError(
            SocketException(message[1]?.toString() ?? 'Worker start failed'),
          );
        }
      } else if (kind == 'ack') {
        final id = message[1]! as int;
        final error = message[2] as String?;
        final completer = _workerPendingRpcs.remove(id);
        if (completer != null && !completer.isCompleted) {
          if (error != null) {
            completer.completeError(SocketException(error));
          } else {
            completer.complete(null);
          }
        }
      } else if (kind == 'resolveSystemProxy') {
        final id = message[1]! as int;
        final rawUri = message[2]! as String;
        unawaited(_handleWorkerSystemProxyLookup(id, rawUri));
      } else if (kind == 'invalidateSystemProxy') {
        final rawUri = message[1]! as String;
        final uri = Uri.tryParse(rawUri);
        if (uri != null) {
          _cachedSystemProxyRoutes.remove(uri);
        }
      }
    });
    try {
      _workerIsolate = await Isolate.spawn(
        _appNetworkWorkerMain,
        (receivePort.sendPort, _addressConnectTimeout.inMilliseconds),
        debugName: 'app_network_proxy',
      );
      final (sendPort, port) = await ready.future;
      _workerSendPort = sendPort;
      _workerProxyPort = port;
    } catch (_) {
      _workerIsolate?.kill(priority: Isolate.immediate);
      _workerIsolate = null;
      receivePort.close();
      if (identical(_workerReceivePort, receivePort)) {
        _workerReceivePort = null;
      }
      _workerSendPort = null;
      _workerProxyPort = null;
      _starting = null;
      rethrow;
    }
  }

  Future<void> _handleWorkerSystemProxyLookup(int id, String rawUri) async {
    final sendPort = _workerSendPort;
    final generation = _lifecycleGeneration;
    if (sendPort == null) return;
    try {
      final uri = Uri.parse(rawUri);
      final policy = await _resolveSystemProxy(uri);
      if (generation != _lifecycleGeneration ||
          !identical(_workerSendPort, sendPort)) {
        return;
      }
      final routes = _parsePolicy(policy);
      if (routes.isNotEmpty) {
        _cacheSystemProxyRoute(uri, routes);
      }
      sendPort.send(<Object?>['proxyReply', id, policy, null]);
    } catch (error) {
      if (generation != _lifecycleGeneration ||
          !identical(_workerSendPort, sendPort)) {
        return;
      }
      sendPort.send(<Object?>['proxyReply', id, null, error.toString()]);
    }
  }

  Future<void> _sendWorkerCommand(List<Object?> payload) {
    final sendPort = _workerSendPort;
    if (sendPort == null) return Future<void>.value();
    final id = ++_workerRpcId;
    final completer = Completer<Object?>();
    _workerPendingRpcs[id] = completer;
    sendPort.send(<Object?>[payload[0], id, ...payload.skip(1)]);
    return completer.future;
  }

  void _cacheSystemProxyRoute(Uri uri, List<_ProxyRoute> routes) {
    _cachedSystemProxyRoutes[uri] = (
      routes: routes,
      expiresAt: _elapsed() + _systemProxyCacheTtl,
    );
    if (_cachedSystemProxyRoutes.length > _systemProxyCacheLimit) {
      _cachedSystemProxyRoutes.remove(_cachedSystemProxyRoutes.keys.first);
    }
  }

  bool _canBypassDirectFor(Uri uri) {
    if (_settings.proxyMode != AppProxyMode.system ||
        _settings.customDnsServer.isNotEmpty) {
      return false;
    }
    final key = uri.scheme == 'https'
        ? Uri(
            scheme: 'https',
            host: uri.host,
            port: uri.hasPort ? uri.port : 443,
          )
        : uri;
    final cached = _cachedSystemProxyRoutes[key];
    if (cached == null) return false;
    if (_elapsed() >= cached.expiresAt) {
      _cachedSystemProxyRoutes.remove(key);
      return false;
    }
    return cached.routes.length == 1 && cached.routes.first.type == 'DIRECT';
  }

  /// Returns true when [uri] can connect directly without routing media bytes
  /// through the local Dart loopback TCP proxy (default system proxy resolving
  /// to DIRECT and no custom DNS configured).
  Future<bool> canBypassLoopbackProxyForMedia(Uri uri) async {
    if (_settings.proxyMode != AppProxyMode.system ||
        _settings.customDnsServer.isNotEmpty) {
      return false;
    }
    if (_canBypassDirectFor(uri)) return true;
    try {
      final policy = await _resolveSystemProxy(uri);
      final routes = _parsePolicy(policy);
      final key = uri.scheme == 'https'
          ? Uri(
              scheme: 'https',
              host: uri.host,
              port: uri.hasPort ? uri.port : 443,
            )
          : uri;
      _cacheSystemProxyRoute(key, routes);
      return routes.length == 1 && routes.first.type == 'DIRECT';
    } catch (_) {
      return false;
    }
  }

  Future<void> install({bool startInBackground = false}) async {
    if (!_installed) {
      _previousOverrides = HttpOverrides.current;
      HttpOverrides.global = this;
      _installed = true;
    }
    if (startInBackground) {
      unawaited(
        ensureStarted().catchError((Object error, StackTrace stackTrace) {
          AppLogService.warning(
            'app_network_background_start_failed',
            error: error,
            stackTrace: stackTrace,
          );
        }),
      );
      return;
    }
    await ensureStarted();
  }

  Future<void> configure(
    NetworkRouteSettings settings,
    String? password,
  ) {
    // A restored device may have preferences but no device-bound password.
    // Keep that route blocked until credentials are supplied, without making
    // the settings page itself inaccessible during startup.
    settings.validate(requireCredentials: false);
    final normalizedDns = settings.customDnsServer.isEmpty
        ? ''
        : NetworkRouteSettings.normalizeDns(settings.customDnsServer)!;
    final normalizedSettings = normalizedDns == settings.customDnsServer
        ? settings
        : settings.copyWith(customDnsServer: normalizedDns);
    final generation = _lifecycleGeneration;
    final operation = _configureTail.then((_) async {
      if (generation != _lifecycleGeneration) return;
      await ensureStarted();
      if (generation != _lifecycleGeneration) return;
      // A native failure must not publish a route used only by Flutter.
      await _applyNativeRoute(normalizedSettings, password);
      if (generation != _lifecycleGeneration) return;
      if (_runInBackgroundIsolate && _workerSendPort != null) {
        await _sendWorkerCommand(<Object?>[
          'configure',
          normalizedSettings.proxyMode.index,
          normalizedSettings.proxyHost,
          normalizedSettings.proxyPort,
          normalizedSettings.proxyAuthenticationEnabled,
          normalizedSettings.proxyUsername,
          normalizedSettings.proxyPasswordConfigured,
          normalizedSettings.customDnsServer,
          password,
        ]);
        if (generation != _lifecycleGeneration) return;
      } else if (_settings != normalizedSettings ||
          _password != password ||
          (_dnsResolver == null &&
              normalizedSettings.customDnsServer.isNotEmpty)) {
        // Retire the previous resolver without closing it mid-lookup; active
        // connections release their lease as soon as _connect finishes.
        final previous = _dnsResolver;
        _dnsResolver = normalizedSettings.customDnsServer.isEmpty
            ? null
            : _ManagedDnsResolver(
                _createDnsResolver(
                  InternetAddress(normalizedSettings.customDnsServer),
                ),
                onRetiredClosed: _retiredDnsResolvers.remove,
              );
        if (previous != null) {
          _retiredDnsResolvers.add(previous);
          previous.retire();
        }
      }
      _clearSystemProxyRoutes();
      _settings = normalizedSettings;
      _password = password;
    });
    _configureTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client =
        _previousOverrides?.createHttpClient(context) ??
        super.createHttpClient(context);
    client.findProxy = (uri) {
      if (isLocalOrPrivateNetworkHost(uri.host)) return 'DIRECT';
      if (_canBypassDirectFor(uri)) return 'DIRECT';
      final port = _workerProxyPort ?? _server?.port;
      if (port == null) {
        return HttpClient.findProxyFromEnvironment(uri);
      }
      return 'PROXY 127.0.0.1:$port';
    };
    return client;
  }

  Future<void> close() async {
    _lifecycleGeneration++;
    _clearSystemProxyRoutes();
    if (_installed) {
      HttpOverrides.global = _previousOverrides;
      _installed = false;
    }
    if (_workerSendPort != null) {
      try {
        await _sendWorkerCommand(<Object?>[
          'close',
        ]).timeout(const Duration(seconds: 2));
      } catch (error, stackTrace) {
        AppLogService.warning(
          'app_network_worker_close_failed',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    for (final pending in _workerPendingRpcs.values.toList()) {
      if (!pending.isCompleted) {
        pending.completeError(
          const SocketException('Application network is closed'),
        );
      }
    }
    _workerPendingRpcs.clear();
    _workerIsolate?.kill(priority: Isolate.immediate);
    _workerIsolate = null;
    _workerReceivePort?.close();
    _workerReceivePort = null;
    _workerSendPort = null;
    _workerProxyPort = null;
    await _server?.close();
    _server = null;
    _starting = null;
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    _sockets.clear();
    for (final connection in _connecting.toList()) {
      if (!connection.isCompleted) {
        connection.completeError(
          const SocketException('Application network is closed'),
        );
      }
    }
    for (final attempt in _connectionAttempts.toList()) {
      attempt.cancel();
    }
    _connectionAttempts.clear();
    _settings = const NetworkRouteSettings();
    _password = null;
    _dnsResolver?.closeNow();
    _dnsResolver = null;
    for (final retired in _retiredDnsResolvers.toList()) {
      retired.closeNow();
    }
    _retiredDnsResolvers.clear();
  }

  Future<void> _handle(Socket socket) async {
    NetworkSocket? outgoing;
    var forwarding = false;
    try {
      final incoming = NetworkSocket(socket);
      final header = await incoming.readHeader().timeout(
        const Duration(seconds: 15),
      );
      final lines = header.split('\r\n');
      final first = lines.first.split(' ');
      if (first.length != 3 || !first[2].startsWith('HTTP/1.')) {
        throw const HttpException('Invalid proxy request');
      }
      final connect = first[0] == 'CONNECT';
      final uri = connect
          ? Uri.parse('https://${first[1]}')
          : Uri.parse(first[1]);
      if (!const {'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.port < 1 ||
          uri.port > 65535) {
        throw const HttpException('Invalid proxy target');
      }
      if ((uri.host == 'localhost' ||
              InternetAddress.tryParse(uri.host)?.isLoopback == true) &&
          uri.port == _server?.port) {
        throw const HttpException('Recursive proxy target');
      }
      final settings = _settings;
      final password = _password;
      final dnsLease = _dnsResolver;
      dnsLease?.acquire();
      _ProxyRoute? chosen;
      try {
        final localTarget = isLocalOrPrivateNetworkHost(uri.host);
        final routes = localTarget
            ? [const _ProxyRoute('DIRECT', '', 0)]
            : settings.proxyMode == AppProxyMode.system
            ? await _systemProxyRoutes(uri)
            : [
                _ProxyRoute(
                  settings.proxyMode == AppProxyMode.http ? 'PROXY' : 'SOCKS5',
                  settings.proxyHost,
                  settings.proxyPort,
                ),
              ];
        Object? failure;
        for (final route in routes) {
          try {
            outgoing = await _connect(
              uri,
              route,
              settings,
              password,
              connect,
              dnsLease?.resolver,
            );
            chosen = route;
            break;
          } catch (error) {
            failure = error;
          }
        }
        if (outgoing == null || chosen == null) {
          // Re-resolve on the next request if a network change invalidated
          // this route before the short cache lifetime expired.
          if (identical(_cachedSystemProxyRoutes[uri]?.routes, routes)) {
            _cachedSystemProxyRoutes.remove(uri);
          }
          throw failure ?? const SocketException('No route');
        }
      } finally {
        dnsLease?.release();
      }
      if (connect) {
        socket.add(ascii.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
      } else {
        final upstreamHttp = chosen.isHttp;
        final target = upstreamHttp
            ? uri.toString()
            : '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
        final forwarded = <String>['${first[0]} $target ${first[2]}'];
        for (final line in lines.skip(1)) {
          if (line.isEmpty) continue;
          final key = line.split(':').first.toLowerCase();
          if (const {
            'connection',
            'proxy-connection',
            'proxy-authorization',
          }.contains(key)) {
            continue;
          }
          forwarded.add(line);
        }
        // Plain HTTP is uncommon here; close after its response rather than
        // interpreting another absolute request inside an origin connection.
        forwarded.add('Connection: close');
        final authorization = upstreamHttp
            ? _authorization(settings, password)
            : null;
        if (upstreamHttp && authorization != null) {
          forwarded.add('Proxy-Authorization: $authorization');
        }
        outgoing.socket.add(latin1.encode('${forwarded.join('\r\n')}\r\n\r\n'));
      }
      forwarding = true;
      await Future.wait([
        _copy(incoming, outgoing.socket),
        _copy(outgoing, socket),
      ], eagerError: true);
    } catch (_) {
      if (!forwarding) {
        try {
          socket.add(
            ascii.encode(
              'HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n',
            ),
          );
          await socket.flush();
        } on Object {
          // The consumer may have cancelled while DNS or the proxy was opening.
        }
      }
    } finally {
      if (outgoing != null) {
        _sockets.remove(outgoing.socket);
        outgoing.destroy();
      }
      _sockets.remove(socket);
      socket.destroy();
    }
  }

  void _clearSystemProxyRoutes() {
    _pendingSystemProxyRoutes.clear();
    _cachedSystemProxyRoutes.clear();
  }

  Future<List<_ProxyRoute>> _systemProxyRoutes(Uri uri) {
    // PAC can route HTTP requests on the same origin differently by URL.
    // CONNECT provides only the HTTPS authority.
    final cached = _cachedSystemProxyRoutes[uri];
    if (cached != null && _elapsed() < cached.expiresAt) {
      return Future.value(cached.routes);
    }
    _cachedSystemProxyRoutes.remove(uri);
    final pending = _pendingSystemProxyRoutes[uri];
    if (pending != null) return pending;

    late final Future<List<_ProxyRoute>> lookup;
    lookup = Future.sync(() => _resolveSystemProxy(uri))
        .then((policy) {
          final routes = _parsePolicy(policy);
          if (routes.isEmpty) throw const HttpException('Empty proxy policy');
          // Reconfiguration or close may have started a new lookup meanwhile.
          if (identical(_pendingSystemProxyRoutes[uri], lookup)) {
            _cacheSystemProxyRoute(uri, routes);
          }
          return routes;
        })
        .whenComplete(() {
          if (identical(_pendingSystemProxyRoutes[uri], lookup)) {
            _pendingSystemProxyRoutes.remove(uri);
          }
        });
    _pendingSystemProxyRoutes[uri] = lookup;
    return lookup;
  }

  Future<NetworkSocket> _connect(
    Uri uri,
    _ProxyRoute route,
    NetworkRouteSettings settings,
    String? password,
    bool tunnel,
    DnsServerResolver? dnsResolver,
  ) async {
    Socket? socket;
    Completer<Socket>? pendingConnection;
    var expired = false;
    final timer = Timer(const Duration(seconds: 10), () {
      expired = true;
      socket?.destroy();
      if (pendingConnection?.isCompleted == false) {
        pendingConnection!.completeError(
          TimeoutException('Network route timed out'),
        );
      }
    });
    try {
      if (route.type != 'DIRECT' &&
          settings.proxyMode != AppProxyMode.system &&
          settings.proxyAuthenticationEnabled &&
          (password == null || password.isEmpty)) {
        throw const SocketException('Proxy credentials are unavailable');
      }
      final host = route.type == 'DIRECT' ? uri.host : route.host;
      final port = route.type == 'DIRECT' ? uri.port : route.port;
      if (route.type == 'HTTPS') {
        socket = await SecureSocket.connect(
          host,
          port,
          timeout: const Duration(seconds: 8),
        );
      } else if (route.type == 'DIRECT' &&
          !isLocalOrPrivateNetworkHost(host) &&
          settings.customDnsServer.isNotEmpty &&
          dnsResolver != null) {
        final connected = Completer<Socket>();
        _connecting.add(connected);
        pendingConnection = connected;
        final addresses = <InternetAddress>[];
        final attempts = <ConnectionTask<Socket>>{};
        final activeFamilies = <InternetAddressType>{};
        Object? error;
        var active = 0;
        var dnsDone = false;
        Timer? stagger;
        late void Function(bool) pump;
        Future<void> attempt(InternetAddress address) async {
          ConnectionTask<Socket>? task;
          try {
            task = await _startSocketConnect(address, port);
            if (connected.isCompleted) {
              task.cancel();
              await task.socket.then<void>(
                (abandoned) => abandoned.destroy(),
                onError: (Object _, StackTrace _) {},
              );
              return;
            }
            attempts.add(task);
            _connectionAttempts.add(task);
            final candidate = await awaitCancellableSocket(
              task.socket,
              cancel: task.cancel,
              timeout: _addressConnectTimeout,
              timeoutMessage: 'Address connection timed out',
            );
            if (connected.isCompleted) {
              candidate.destroy();
            } else {
              connected.complete(candidate);
            }
          } catch (failure) {
            error = failure;
          } finally {
            attempts.remove(task);
            _connectionAttempts.remove(task);
            active--;
            activeFamilies.remove(address.type);
            pump(true);
          }
        }

        // A slow IPv6 connect must not hold an already-resolved IPv4 address
        // for eight seconds. Keep one cancellable attempt per family so a
        // batch of slow addresses cannot occupy both available slots.
        pump = (immediately) {
          if (connected.isCompleted) return;
          final next = addresses.indexWhere(
            (address) => !activeFamilies.contains(address.type),
          );
          if (next >= 0 && active < 2) {
            if (active > 0 && !immediately) {
              stagger ??= Timer(const Duration(milliseconds: 250), () {
                stagger = null;
                pump(true);
              });
              return;
            }
            stagger?.cancel();
            stagger = null;
            active++;
            final address = addresses.removeAt(next);
            activeFamilies.add(address.type);
            unawaited(attempt(address));
            pump(false);
          } else if (active == 0 && dnsDone) {
            connected.completeError(
              error ?? const SocketException('No DNS addresses'),
            );
          }
        };
        final subscription = dnsResolver
            .lookupAddresses(host)
            .listen(
              (address) {
                addresses.add(address);
                pump(false);
              },
              onError: (Object failure) {
                error = failure;
                dnsDone = true;
                pump(true);
              },
              onDone: () {
                dnsDone = true;
                pump(false);
              },
            );
        try {
          socket = await connected.future;
        } finally {
          _connecting.remove(connected);
          stagger?.cancel();
          for (final task in attempts.toList()) {
            task.cancel();
          }
          await subscription.cancel();
        }
      } else {
        // Proxy bootstrap uses OS DNS. Target names stay unresolved for proxies.
        socket = await Socket.connect(
          host,
          port,
          timeout: const Duration(seconds: 8),
        );
      }
      if (expired) throw TimeoutException('Network route timed out');
      if (_server == null) {
        throw const SocketException('Application network is closed');
      }
      _enableTcpNoDelay(socket);
      _sockets.add(socket);
      final connection = NetworkSocket(socket);
      if (route.type == 'SOCKS' || route.type == 'SOCKS5') {
        final authenticate =
            settings.proxyMode != AppProxyMode.system &&
            settings.proxyAuthenticationEnabled;
        await connection
            .socksConnect(
              uri.host,
              uri.port,
              username: authenticate ? settings.proxyUsername : null,
              password: authenticate ? password : null,
            )
            .timeout(const Duration(seconds: 8));
      } else if (route.isHttp && tunnel) {
        await connection
            .httpConnect(
              uri.host,
              uri.port,
              authorization: _authorization(settings, password),
            )
            .timeout(const Duration(seconds: 8));
      }
      return connection;
    } catch (_) {
      if (socket != null) _sockets.remove(socket);
      socket?.destroy();
      rethrow;
    } finally {
      timer.cancel();
    }
  }

  static void _enableTcpNoDelay(Socket socket) {
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {
      // Test doubles or closed sockets may not support TCP options.
    }
  }

  static Future<void> _copy(NetworkSocket source, Socket destination) async {
    await destination.addStream(source.remaining);
    await destination.flush();
    await destination.close();
  }

  static String? _authorization(
    NetworkRouteSettings settings,
    String? password,
  ) {
    if (settings.proxyMode == AppProxyMode.system ||
        !settings.proxyAuthenticationEnabled) {
      return null;
    }
    if (password == null || password.isEmpty) {
      throw const FormatException('Missing proxy password');
    }
    return 'Basic ${base64.encode(utf8.encode('${settings.proxyUsername}:$password'))}';
  }

  static final _explicitProxyPort = RegExp(r':([0-9]+)$');
  static final _policyWhitespace = RegExp(r'\s+');

  static List<_ProxyRoute> _parsePolicy(String policy) {
    final routes = <_ProxyRoute>[];
    for (final rawEntry in policy.split(';')) {
      final entry = rawEntry.trim();
      if (entry.isEmpty) continue;
      final parts = entry.split(_policyWhitespace);
      final type = parts.first.toUpperCase();
      if (type == 'DIRECT' && parts.length == 1) {
        routes.add(const _ProxyRoute('DIRECT', '', 0));
      } else if (const {
            'PROXY',
            'HTTP',
            'HTTPS',
            'SOCKS',
            'SOCKS5',
          }.contains(type) &&
          parts.length == 2) {
        final target = parts[1];
        if (target.endsWith(':')) {
          throw const FormatException('Invalid system proxy address');
        }
        final address = Uri.tryParse(
          target.contains('://') ? target : 'http://$target',
        );
        if (address == null ||
            address.host.isEmpty ||
            address.userInfo.isNotEmpty ||
            address.path.isNotEmpty ||
            address.hasQuery ||
            address.hasFragment) {
          throw const FormatException('Invalid system proxy address');
        }
        // Uri may elide a port that matches the input scheme's default,
        // which can differ from the system policy's actual proxy type.
        final explicitPort = _explicitProxyPort.firstMatch(target)?.group(1);
        final port = explicitPort != null
            ? int.tryParse(explicitPort) ?? 0
            : switch (type) {
                'HTTPS' => 443,
                'SOCKS' || 'SOCKS5' => 1080,
                _ => 80,
              };
        if (port < 1 || port > 65535) {
          throw const FormatException('Invalid system proxy address');
        }
        routes.add(_ProxyRoute(type, address.host, port));
      } else {
        throw const FormatException('Unsupported system proxy policy');
      }
    }
    return routes;
  }
}

class _ManagedDnsResolver {
  _ManagedDnsResolver(this.resolver, {required this.onRetiredClosed});

  final DnsServerResolver resolver;
  final void Function(_ManagedDnsResolver) onRetiredClosed;
  int _activeUses = 0;
  bool _retired = false;
  bool _closed = false;

  void acquire() {
    _activeUses++;
  }

  void release() {
    if (_activeUses > 0) _activeUses--;
    if (_retired && _activeUses == 0) {
      closeNow();
    }
  }

  void retire() {
    _retired = true;
    if (_activeUses == 0) {
      closeNow();
    }
  }

  void closeNow() {
    if (_closed) return;
    _closed = true;
    _retired = true;
    onRetiredClosed(this);
    resolver.close();
  }
}

class _ProxyRoute {
  const _ProxyRoute(this.type, this.host, this.port);
  final String type;
  final String host;
  final int port;
  bool get isHttp => const {'PROXY', 'HTTP', 'HTTPS'}.contains(type);
}

bool isLocalOrPrivateNetworkHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  final zoneIndex = host.indexOf('%');
  if (zoneIndex >= 0) host = host.substring(0, zoneIndex);
  if (host.isEmpty) return false;
  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local')) {
    return true;
  }
  final address = InternetAddress.tryParse(host);
  if (address == null) return false;
  if (address.isLoopback || address.isLinkLocal) return true;
  final bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
    return _isPrivateIpv4Bytes(bytes[0], bytes[1]);
  }
  if (address.type == InternetAddressType.IPv6 && bytes.length == 16) {
    if (bytes.every((b) => b == 0)) return true;
    if ((bytes[0] & 0xfe) == 0xfc) return true; // fc00::/7
    final isV4Mapped =
        bytes.sublist(0, 10).every((b) => b == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    if (isV4Mapped) return _isPrivateIpv4Bytes(bytes[12], bytes[13]);
  }
  return false;
}

bool _isPrivateIpv4Bytes(int b0, int b1) =>
    b0 == 0 ||
    b0 == 10 ||
    b0 == 127 ||
    (b0 == 169 && b1 == 254) ||
    (b0 == 172 && b1 >= 16 && b1 <= 31) ||
    (b0 == 192 && b1 == 168) ||
    (b0 == 100 && b1 >= 64 && b1 <= 127);

void _appNetworkWorkerMain((SendPort, int) init) {
  final (mainSendPort, addressTimeoutMs) = init;
  final workerReceivePort = ReceivePort();
  final pendingProxyLookups = <int, Completer<String>>{};
  var nextLookupId = 0;

  final worker = AppNetwork(
    addressConnectTimeout: Duration(milliseconds: addressTimeoutMs),
    applyNativeRoute: (_, _) async {},
    resolveSystemProxy: (uri) {
      final id = ++nextLookupId;
      final completer = Completer<String>();
      pendingProxyLookups[id] = completer;
      mainSendPort.send(<Object?>['resolveSystemProxy', id, uri.toString()]);
      return completer.future;
    },
  );

  workerReceivePort.listen((message) async {
    if (message is! List<Object?> || message.isEmpty) return;
    final kind = message[0];
    if (kind == 'proxyReply') {
      final id = message[1]! as int;
      final policy = message[2] as String?;
      final error = message[3] as String?;
      final completer = pendingProxyLookups.remove(id);
      if (completer != null && !completer.isCompleted) {
        if (error != null || policy == null) {
          completer.completeError(
            SocketException(error ?? 'Proxy lookup failed'),
          );
        } else {
          completer.complete(policy);
        }
      }
      return;
    }
    if (kind == 'configure') {
      final id = message[1]! as int;
      try {
        final settings = NetworkRouteSettings(
          proxyMode: AppProxyMode.values[message[2]! as int],
          proxyHost: message[3]! as String,
          proxyPort: message[4]! as int,
          proxyAuthenticationEnabled: message[5]! as bool,
          proxyUsername: message[6]! as String,
          proxyPasswordConfigured: message[7]! as bool,
          customDnsServer: message[8]! as String,
        );
        final password = message[9] as String?;
        await worker.configure(settings, password);
        mainSendPort.send(<Object?>['ack', id, null]);
      } catch (error) {
        mainSendPort.send(<Object?>['ack', id, error.toString()]);
      }
      return;
    }
    if (kind == 'close') {
      final id = message[1]! as int;
      for (final pending in pendingProxyLookups.values.toList()) {
        if (!pending.isCompleted) {
          pending.completeError(
            const SocketException('Application network is closed'),
          );
        }
      }
      pendingProxyLookups.clear();
      try {
        await worker.close();
        mainSendPort.send(<Object?>['ack', id, null]);
      } catch (error) {
        mainSendPort.send(<Object?>['ack', id, error.toString()]);
      } finally {
        workerReceivePort.close();
      }
    }
  });

  unawaited(
    worker.ensureStarted().then(
      (_) {
        final port = Uri.parse(worker.proxyUrl).port;
        mainSendPort.send(<Object?>['ready', workerReceivePort.sendPort, port]);
      },
      onError: (Object error) {
        mainSendPort.send(<Object?>['startError', error.toString()]);
        workerReceivePort.close();
      },
    ),
  );
}
