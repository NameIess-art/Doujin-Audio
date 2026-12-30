import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/media/cover_image_format.dart';
import '../domain/asmr_tag_interest.dart';

/// A missing image is a confirmed miss. Transport failures are never cached.
class VoiceAvatarService {
  VoiceAvatarService({this.fetch, this.directory = getTemporaryDirectory});

  final Future<Uint8List?> Function(String)? fetch;
  final Future<Directory> Function() directory;
  final _pending = <String, Future<Uint8List?>>{};
  final _waiting = Queue<Completer<void>>();
  int _active = 0;

  Future<Uint8List?> load(
    String name, [
    Iterable<String> aliases = const [],
  ]) async {
    final seen = <String>{};
    try {
      for (final candidate in [name, ...aliases]) {
        final key = normalizeAsmrTag(candidate);
        if (key.isEmpty || !seen.add(key)) continue;
        final result = await _pending.putIfAbsent(
          key,
          () => _lookup(key, candidate.trim()).whenComplete(() {
            _pending.remove(key);
          }),
        );
        if (result != null) return result;
      }
    } on Exception {
      // Offline, unavailable cache directory, invalid response or ambiguous name.
    }
    return null;
  }

  Future<Uint8List?> _lookup(String key, String name) async {
    final root = await directory();
    final file = File(
      p.join(
        root.path,
        'voice_avatars_v1',
        sha256.convert(utf8.encode(key)).toString(),
      ),
    );
    final stat = await file.stat();
    final ttl = Duration(days: stat.size == 0 ? 1 : 30);
    if (stat.type == FileSystemEntityType.file &&
        DateTime.now().difference(stat.modified) < ttl) {
      if (stat.size == 0) return null;
      final bytes = await file.readAsBytes();
      if (detectCoverMimeType('', bytes) != null) return bytes;
    }
    if (_active == 3) {
      final waiter = Completer<void>();
      _waiting.add(waiter);
      await waiter.future;
    } else {
      _active++;
    }
    try {
      final bytes = await (fetch ?? _fetch)(name);
      try {
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.$pid.tmp');
        await temp.writeAsBytes(bytes ?? const <int>[]);
        await temp.rename(file.path);
      } on FileSystemException {
        // A read-only cache must not hide a successfully downloaded image.
      }
      return bytes;
    } finally {
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  static Uri? match(String name, List<dynamic> people) {
    final matches = people.whereType<Map<String, dynamic>>().where(
      (person) =>
          person['name'] is String &&
          normalizeAsmrTag(person['name'] as String) ==
              normalizeAsmrTag(name) &&
          person['career'] is List &&
          (person['career'] as List).contains('seiyu'),
    );
    if (matches.isEmpty) return null;
    if (matches.length > 1) {
      throw const FormatException('Ambiguous voice actor');
    }
    final images = matches.single['images'];
    if (images is! Map || images['small'] is! String) return null;
    final uri = Uri.tryParse(images['small'] as String);
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host == 'lain.bgm.tv' &&
            uri.path.contains('/pic/crt/')
        ? uri
        : null;
  }

  static Future<Uint8List?> _fetch(String name) async {
    final client = HttpClient()
      ..userAgent = 'DoujinAudio/0.41.0 (voice actor avatars)';
    Future<Uint8List> read(HttpClientRequest request) async {
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > 1024 * 1024) {
          throw const FormatException('Oversized avatar response');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    }

    Future<Uint8List?> download() async {
      final request = await client.postUrl(
        Uri.https('api.bgm.tv', '/v0/search/persons', {'limit': '20'}),
      );
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.add(
        utf8.encode(
          jsonEncode({
            'keyword': name,
            'filter': {
              'career': ['seiyu'],
            },
          }),
        ),
      );
      final json = jsonDecode(utf8.decode(await read(request)));
      if (json is! Map || json['data'] is! List) {
        throw const FormatException('Invalid person search');
      }
      final uri = match(name, json['data'] as List);
      if (uri == null) return null;
      final imageRequest = await client.getUrl(uri);
      imageRequest.followRedirects = false;
      final bytes = await read(imageRequest);
      if (detectCoverMimeType('', bytes) == null) {
        throw const FormatException('Invalid avatar');
      }
      return bytes;
    }

    try {
      return await download().timeout(const Duration(seconds: 12));
    } finally {
      client.close(force: true);
    }
  }
}
