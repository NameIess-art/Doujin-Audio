import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cover_image_format.dart';

enum _Source {
  bangumi(''),
  vtuber('vtuber2/'),
  iikoe('iikoe/'),
  twitcast('twitcast/');

  const _Source(this.prefix);
  final String prefix;
}

String _normalizeVoiceActorName(String value) => value.trim().toLowerCase();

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
  final _pending = <String, Future<Uint8List?>>{};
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
      final key = _normalizeVoiceActorName(candidate);
      if (key.isNotEmpty) names.putIfAbsent(key, candidate.trim);
    }
    final sources = fetch == null
        ? _Source.values
        : [_Source.bangumi, if (_fetchVtuber != null) _Source.vtuber];
    // Check every cache before starting network work. A fresh fallback
    // should survive an expired miss or a temporarily unreachable primary.
    final missing = <(File, String, _Source)>[];
    for (final source in sources) {
      for (final entry in names.entries) {
        final key = '${source.prefix}${entry.key}';
        try {
          final file = await _cacheFile(key);
          final stat = await file.stat();
          if (stat.type == FileSystemEntityType.file && stat.size > 0) {
            final age = DateTime.now().difference(stat.modified);
            if (stat.size == 1 && age < const Duration(days: 1)) continue;
            if (stat.size > 1 && age < const Duration(days: 30)) {
              final bytes = await file.readAsBytes();
              if (detectCoverMimeType('', bytes) != null) return bytes;
            }
          }
          if (!cacheOnly) missing.add((file, entry.value, source));
        } on FileSystemException {
          continue;
        } on Exception {
          // The platform cache directory itself is unavailable.
          return null;
        }
      }
    }
    for (final (file, candidate, source) in missing) {
      if (canFetch?.call() == false) return null;
      try {
        final result = await _pending.putIfAbsent(
          file.path,
          () => _lookup(file, candidate, source, canFetch).whenComplete(() {
            _pending.remove(file.path);
          }),
        );
        if (result != null) return result;
      } on Exception {
        // One unreachable directory must not mask a later source.
        continue;
      }
    }
    return null;
  }

  Future<File> _cacheFile(String key) async {
    final root = await (_root ??= directory().onError<Object>((error, stack) {
      _root = null;
      Error.throwWithStackTrace(error, stack);
    }));
    return File(
      p.join(
        root.path,
        'voice_avatars_v1',
        sha256.convert(utf8.encode(key)).toString(),
      ),
    );
  }

  Future<Uint8List?> _lookup(
    File file,
    String name,
    _Source source,
    bool Function()? canFetch,
  ) async {
    if (_active == 3) {
      final waiter = Completer<void>();
      _waiting.add(waiter);
      await waiter.future;
    } else {
      _active++;
    }
    try {
      if (canFetch?.call() == false) return null;
      final override = switch (source) {
        _Source.bangumi => fetch,
        _Source.vtuber => _fetchVtuber,
        _ => null,
      };
      final bytes =
          await (override?.call(name) ??
              _fetch(name, source: source, canFetch: canFetch));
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
                .any((part) => _normalizeVoiceActorName(part) == target)) {
          return true;
        }
      }
    }
    return false;
  }

  static Uri? match(String name, List<dynamic> people) {
    final target = _normalizeVoiceActorName(name);
    if (target.isEmpty) return null;
    final actors = people.whereType<Map<String, dynamic>>().where(
      (person) =>
          person['name'] is String &&
          person['career'] is List &&
          (person['career'] as List).contains('seiyu'),
    );
    final primary = actors.where(
      (person) => _normalizeVoiceActorName(person['name'] as String) == target,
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
    final target = _normalizeVoiceActorName(name);
    if (target.isEmpty) return null;
    final matches = <String, Uri?>{};
    for (final card in html.split('<div class="td_module_16 ').skip(1)) {
      final end = card.indexOf('</h2>');
      if (end < 0) continue;
      final header = card.substring(0, end);
      final channel = _channelLink.firstMatch(header);
      if (channel == null) continue;
      final title = _normalizeVoiceActorName(
        channel[2]!.replaceAll('&amp;', '&'),
      );
      if (title != target &&
          title != '$target!' &&
          title != '$target！' &&
          !(title.endsWith(' asmr $target') &&
              RegExp(r'^[a-z0-9_-]+ asmr ').hasMatch(title))) {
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

  static final _actor = RegExp(
    r'<a href="/actor_page/(\d+)" class="iikoe_actor_link">',
  );
  static final _actorName = RegExp(
    r'<h1 class="search_actor_name">([^<]+)</h1>',
  );
  static final _actorImage = RegExp(
    r'<img class="iikoe_search_actor_image [^"]*" src="([^"]+)"',
  );

  static Uri? matchIikoe(String name, String html) {
    if (!html.contains('name="keyword"')) {
      throw const FormatException('Invalid iikoe result');
    }
    final matches = <String, Uri?>{};
    final cards = _actor.allMatches(html).toList();
    for (final (i, link) in cards.indexed) {
      final card = html.substring(
        link.end,
        i + 1 < cards.length ? cards[i + 1].start : html.length,
      );
      final title = _actorName.firstMatch(card)?[1];
      if (title == null ||
          _normalizeVoiceActorName(title) != _normalizeVoiceActorName(name)) {
        continue;
      }
      final id = link[1]!;
      final uri = Uri.tryParse(_actorImage.firstMatch(card)?[1] ?? '');
      matches[id] =
          uri != null &&
              uri.scheme == 'https' &&
              uri.userInfo.isEmpty &&
              uri.origin == 'https://iikoe.s3.ap-northeast-1.amazonaws.com' &&
              uri.path.startsWith('/public/profile_image/$id.')
          ? uri
          : null;
    }
    return matches.length == 1 ? matches.values.single : null;
  }

  static final _profile = RegExp(
    r'<a href="/([a-zA-Z0-9_:]+)">\s*<img src="([^"]+)"[^>]*>\s*</a>\s*</div>\s*<div class="usertext">\s*<a href="/\1"><span class="username">([^<]+)</span>',
  );
  static final _gateway = RegExp(r'^imagegw\d+\.twitcasting\.tv$');
  static final _decorations = RegExp(
    r'^[\p{Extended_Pictographic}\uFE0F\s]+|[\p{Extended_Pictographic}（\uFE0F].*$',
    unicode: true,
  );

  static final _edgeSymbols = RegExp(
    r'^[\p{Extended_Pictographic}\uFE0F\s]+|[\p{Extended_Pictographic}\uFE0F!！\s]+$',
    unicode: true,
  );

  static Uri? matchTwitcast(String name, String html) {
    if (!html.contains('/search/text/')) {
      throw const FormatException('Invalid TwitCasting result');
    }
    final target = _normalizeVoiceActorName(name);
    if (target.runes.length < 3) return null;
    final matches = <String, Uri?>{};
    var best = 0;
    for (final profile in _profile.allMatches(html.replaceAll('<wbr>', ''))) {
      final title = _normalizeVoiceActorName(
        profile[3]!.replaceAll(_decorations, '').split('/').first,
      );
      if (title != target && title != '$target!' && title != '$target！') {
        continue;
      }
      final raw = _normalizeVoiceActorName(profile[3]!);
      final score = raw == target
          ? 3
          : raw.replaceAll(_edgeSymbols, '') == target
          ? 2
          : 1;
      if (score < best) continue;
      if (score > best) {
        matches.clear();
        best = score;
      }
      final uri = Uri.tryParse(profile[2]!);
      matches[profile[1]!] =
          uri != null &&
              uri.scheme == 'https' &&
              _gateway.hasMatch(uri.host) &&
              !uri.hasPort &&
              uri.userInfo.isEmpty &&
              (uri.path.startsWith('/image3s/pbs.twimg.com/profile_images/') ||
                  uri.path.startsWith(
                    '/image3s/img-twitcasting.s3-us-west-1.amazonaws.com/',
                  ))
          ? uri
          : null;
    }
    return matches.length == 1 ? matches.values.single : null;
  }

  // Channel directories may serve a valid JPEG containing just a glyph on
  // a flat background. Inspect a small decode once, before caching the image.
  static Future<bool> hasPortrait(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 24,
      targetHeight: 24,
    );
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final data = await image.toByteData();
        if (data == null) return false;
        final pixels = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        var different = 0;
        for (var i = 0; i < pixels.length; i += 4) {
          if ((pixels[i] - pixels[0]).abs() > 22 ||
              (pixels[i + 1] - pixels[1]).abs() > 22 ||
              (pixels[i + 2] - pixels[2]).abs() > 22 ||
              (pixels[i + 3] - pixels[3]).abs() > 22) {
            different++;
          }
        }
        return different > image.width * image.height * .22;
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  static Future<Uint8List?> _fetch(
    String name, {
    required _Source source,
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
      if (source != _Source.bangumi) {
        final (url, parse) = switch (source) {
          _Source.iikoe => (
            Uri.https('iikoe.org', '/actor_list', {
              'keyword': name,
              'name_only': '1',
            }),
            matchIikoe,
          ),
          _Source.twitcast => (
            Uri(
              scheme: 'https',
              host: 'search.twitcasting.tv',
              pathSegments: ['search', 'text', name],
            ),
            matchTwitcast,
          ),
          _Source.vtuber => (
            Uri.https('www.vtuberranking.com', '/channel', {'word': name}),
            matchVtuber,
          ),
          _Source.bangumi => throw StateError('Expected a profile directory'),
        };
        final request = await client.getUrl(url);
        request.followRedirects = false;
        return parse(name, utf8.decode(await read(request)));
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
      return await hasPortrait(bytes) ? bytes : null;
    }

    try {
      return await download().timeout(const Duration(seconds: 12));
    } finally {
      client.close(force: true);
    }
  }
}
