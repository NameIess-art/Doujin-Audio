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
  VoiceAvatarService({
    this.fetch,
    Future<Uint8List?> Function(String)? fetchVtuber,
    this.directory = getTemporaryDirectory,
  }) : _fetchVtuber = fetchVtuber;

  final Future<Uint8List?> Function(String)? _fetchVtuber;

  final Future<Uint8List?> Function(String)? fetch;
  final Future<Directory> Function() directory;
  Future<Directory>? _root;
  final _pending = <(String, bool), Future<Uint8List?>>{};
  final _waiting = Queue<Completer<void>>();
  int _active = 0;

  Future<Uint8List?> load(String name, [Iterable<String> aliases = const []]) =>
      lookup(name, aliases);

  Future<Uint8List?> lookup(
    String name,
    Iterable<String> aliases, {
    bool Function()? canFetch,
    bool cacheOnly = false,
  }) async {
    final names = <String, String>{};
    for (final candidate in [name, ...aliases]) {
      final key = normalizeAsmrTag(candidate);
      if (key.isNotEmpty) names.putIfAbsent(key, candidate.trim);
    }
    try {
      // Exhaust Bangumi names before querying the secondary directory.
      for (final vtuber in [
        false,
        if (fetch == null || _fetchVtuber != null) true,
      ]) {
        final prefix = vtuber ? 'vtuber/' : '';
        final source = vtuber ? _fetchVtuber : fetch;
        for (final entry in names.entries) {
          final key = '$prefix${entry.key}';
          if (!cacheOnly && canFetch?.call() == false) return null;
          final requestKey = (key, cacheOnly);
          final result = await _pending.putIfAbsent(
            requestKey,
            () => _lookup(key, entry.value, source, vtuber, cacheOnly, canFetch)
                .whenComplete(() {
                  _pending.remove(requestKey);
                }),
          );
          if (result != null) return result;
        }
      }
    } on Exception {
      // Offline, unavailable cache directory, invalid response or ambiguous name.
    }
    return null;
  }

  Future<Uint8List?> _lookup(
    String key,
    String name,
    Future<Uint8List?> Function(String)? source,
    bool vtuber,
    bool cacheOnly,
    bool Function()? canFetch,
  ) async {
    final root = await (_root ??= directory().onError<Object>((error, stack) {
      _root = null;
      Error.throwWithStackTrace(error, stack);
    }));
    final file = File(
      p.join(
        root.path,
        'voice_avatars_v1',
        sha256.convert(utf8.encode(key)).toString(),
      ),
    );
    final stat = await file.stat();
    // Legacy zero-byte misses predate alias matching. Keep valid portraits.
    final ttl = Duration(days: stat.size == 1 ? 1 : 30);
    if (stat.type == FileSystemEntityType.file &&
        stat.size > 0 &&
        DateTime.now().difference(stat.modified) < ttl) {
      if (stat.size == 1) return null;
      final bytes = await file.readAsBytes();
      if (detectCoverMimeType('', bytes) != null) return bytes;
    }
    if (cacheOnly || canFetch?.call() == false) return null;
    if (_active == 3) {
      final waiter = Completer<void>();
      _waiting.add(waiter);
      await waiter.future;
    } else {
      _active++;
    }
    try {
      if (canFetch?.call() == false) return null;
      final bytes =
          await (source?.call(name) ??
              _fetch(name, vtuber: vtuber, canFetch: canFetch));
      try {
        await file.parent.create(recursive: true);
        final temp = File('${file.path}.$pid.tmp');
        await temp.writeAsBytes(bytes ?? const <int>[1]);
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

  static final _aliasSeparator = RegExp(r'[=＝、,，;；\r\n]');

  static bool _hasAlias(Object? infobox, String target) {
    if (infobox is! List) return false;
    for (final field in infobox) {
      if (field is! Map || !const {'别名', '別名'}.contains(field['key'])) {
        continue;
      }
      final value = field['value'];
      for (final entry in value is List ? value : [value]) {
        final text = entry is Map ? entry['v'] : entry;
        if (text is String &&
            text
                .split(_aliasSeparator)
                .any((part) => normalizeAsmrTag(part) == target)) {
          return true;
        }
      }
    }
    return false;
  }

  static Uri? match(String name, List<dynamic> people) {
    final target = normalizeAsmrTag(name);
    if (target.isEmpty) return null;
    final actors = people.whereType<Map<String, dynamic>>().where(
      (person) =>
          person['name'] is String &&
          person['career'] is List &&
          (person['career'] as List).contains('seiyu'),
    );
    final primary = actors.where(
      (person) => normalizeAsmrTag(person['name'] as String) == target,
    );
    final matches = primary.isNotEmpty
        ? primary
        : actors.where((person) => _hasAlias(person['infobox'], target));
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

  static final _channelLink = RegExp(
    r'<a href="https://www\.vtuberranking\.com/channel/(UC[\w-]{22})">\s*([^<]+)</a>',
  );
  static final _channelImage = RegExp(r'<img [^>]*\bdata-img-url="([^"]+)"');

  static Uri? matchVtuber(String name, String html) {
    if (!html.contains('name="word"') || !html.contains('</html>')) {
      throw const FormatException('Invalid VTuber directory response');
    }
    final target = normalizeAsmrTag(name);
    if (target.isEmpty) return null;
    final matches = <String, Uri?>{};
    for (final card in html.split('<div class="td_module_16 ').skip(1)) {
      final end = card.indexOf('</h2>');
      if (end < 0) continue;
      final header = card.substring(0, end);
      final channel = _channelLink.firstMatch(header);
      if (channel == null) continue;
      final title = normalizeAsmrTag(channel[2]!.replaceAll('&amp;', '&'));
      if (title != target && title != '$target!' && title != '$target！') {
        continue;
      }
      final src = _channelImage.firstMatch(header)?[1];
      final uri = src == null ? null : Uri.tryParse(src);
      final valid =
          uri != null &&
          uri.scheme == 'https' &&
          !uri.hasPort &&
          uri.userInfo.isEmpty &&
          const {
            'yt3.ggpht.com',
            'yt3.googleusercontent.com',
          }.contains(uri.host);
      matches[channel[1]!] = valid
          ? uri.replace(
              path: uri.path.replaceFirst(RegExp(r'=s\d+-c-'), '=s100-c-'),
            )
          : null;
    }
    return matches.length == 1 ? matches.values.single : null;
  }

  static Future<Uint8List?> _fetch(
    String name, {
    required bool vtuber,
    bool Function()? canFetch,
  }) async {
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

    Future<Uri?> lookup() async {
      if (vtuber) {
        final request = await client.getUrl(
          Uri.https('www.vtuberranking.com', '/channel', {'word': name}),
        );
        request.followRedirects = false;
        return matchVtuber(name, utf8.decode(await read(request)));
      }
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
      return match(name, json['data'] as List);
    }

    Future<Uint8List?> download() async {
      final uri = await lookup();
      if (uri == null) return null;
      if (canFetch?.call() == false) {
        throw const HttpException('Avatar no longer visible');
      }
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
