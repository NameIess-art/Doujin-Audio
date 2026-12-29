import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// The shared secret stays in secure storage. HTTP media requests use a
/// directional token, never the peer's PIN or the pairing key itself.
final class LanPairing {
  static const prefix = 'lan-pair-v1:';
  static const publicPrefix = 'lan-public-v1:';
  static final _hex = RegExp(r'^[a-f0-9]{64}$');
  static final _id = RegExp(r'^[a-f0-9]{32}$');

  final pending = <String, String>{};
  String? Function(String peerId)? savedSecret;
  Future<bool> Function(Uri address, String peerId, String key, bool public)?
  accept;

  static String randomKey() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static String? keyOf(String? secret) {
    if (secret == null) return null;
    final marker = secret.startsWith(publicPrefix) ? publicPrefix : prefix;
    if (!secret.startsWith(marker)) return null;
    final key = secret.substring(marker.length);
    return _hex.hasMatch(key) ? key : null;
  }

  static bool validOffer(String peerId, String key) =>
      _id.hasMatch(peerId) && _hex.hasMatch(key);

  static String _sign(String key, String message) =>
      Hmac(sha256, utf8.encode(key)).convert(utf8.encode(message)).toString();

  static String token(String key, String sender, String receiver) =>
      'p1.$sender.${_sign(key, 'media:$sender:$receiver')}';

  static String proof(String key, String serverId, String challenge) =>
      _sign(key, 'proof:$serverId:$challenge');

  String? answer(String localId, Map<String, String> query) {
    final peerId = query['peer'];
    final challenge = query['challenge'];
    if (peerId == null || challenge == null || !_hex.hasMatch(challenge)) {
      return null;
    }
    final key = keyOf(pending[peerId] ?? savedSecret?.call(peerId));
    return key == null ? null : proof(key, localId, challenge);
  }

  String? expectedToken(String localId, String candidate) {
    final parts = candidate.split('.');
    if (parts.length != 3 || parts.first != 'p1') return null;
    final sender = parts[1];
    // Public keys prove device identity only, even during the handshake.
    final secret = pending[sender] ?? savedSecret?.call(sender);
    if (secret == null || !secret.startsWith(prefix)) return null;
    final key = keyOf(secret);
    return key == null ? null : token(key, sender, localId);
  }

  static const String pairingUriScheme = 'doujinaudio';
  static const String pairingUriHost = 'lan-pair';

  /// Builds a shareable pairing URI (`doujinaudio://lan-pair?...`) for quick
  /// cross-device LAN setup without manually typing IP/port/code.
  static String buildPairingUri({
    required String host,
    required int port,
    required String serverId,
    required String name,
    String? accessCode,
  }) => Uri(
    scheme: pairingUriScheme,
    host: pairingUriHost,
    queryParameters: <String, String>{
      'host': host.trim(),
      'port': '$port',
      if (serverId.trim().isNotEmpty) 'id': serverId.trim(),
      if (name.trim().isNotEmpty) 'name': name.trim(),
      if (accessCode != null && accessCode.trim().isNotEmpty)
        'code': accessCode.trim(),
    },
  ).toString();

  static ({
    String baseUrl,
    String? serverId,
    String? name,
    String? accessCode,
  })?
  parsePairingUri(String raw) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme.toLowerCase() != pairingUriScheme ||
        uri.host.toLowerCase() != pairingUriHost) {
      return null;
    }
    final host = uri.queryParameters['host']?.trim() ?? '';
    final port = int.tryParse(uri.queryParameters['port']?.trim() ?? '');
    if (host.isEmpty || port == null || port < 1024 || port > 65535) {
      return null;
    }
    final name = uri.queryParameters['name']?.trim();
    final id = uri.queryParameters['id']?.trim();
    final code = uri.queryParameters['code']?.trim();
    return (
      baseUrl: 'http://$host:$port',
      serverId: id != null && id.isNotEmpty ? id : null,
      name: name != null && name.isNotEmpty ? name : null,
      accessCode: code != null && code.isNotEmpty ? code : null,
    );
  }
}
