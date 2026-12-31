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
  verified('verified/'),
  bangumi(''),
  vtuber('vtuber2/'),
  iikoe('iikoe/'),
  twitcast('twitcast/');

  const _Source(this.prefix);
  final String prefix;
}

/// Stable ASMR.ONE IDs from /api/vas/. Public profile URLs are stable,
/// while the CDNs may rotate their signed image URLs.
enum VerifiedVoiceProfile {
  hazuki('cf5e9d1f-9256-503c-9516-dc8b08304a9a', '葉月'),
  anri('f73d64c2-e840-51ce-b36d-c41d29d8b536', '安里'),
  uzulim('0e2e8931-b076-5a3d-9d85-23ee413e5d80', '兎月りりむ。');

  const VerifiedVoiceProfile(this.id, this.name);
  final String id;
  final String name;

  static final _byId = {for (final profile in values) profile.id: profile};
  static final _byName = {for (final profile in values) profile.name: profile};

  // Eara's popular-voice suggestions carry only the display name. Never
  // substitute a name match when a different ASMR.ONE ID is supplied.
  static VerifiedVoiceProfile? resolve(String name, String? asmrOneId) =>
      asmrOneId == null
      ? _byName[name.trim()]
      : _byId[asmrOneId.trim().toLowerCase()];

  Uri get page => this == uzulim
      ? Uri.https('www.youtube.com', '/channel/UCIyS_Ohh2r1_cBnyo_Zkg7w')
      : Uri.https('bedtimestoryasmr.com', '/');

  Uri? portrait(String html, {bool alternate = false}) {
    if (this == uzulim) {
      final meta = RegExp(
        r'<meta property="og:image" content="(https://yt3\.googleusercontent\.com/[^"]+)"',
      );
      final url = meta.firstMatch(html)?[1];
      if (url == null) return null;
      return Uri.tryParse(url.replaceFirst(RegExp(r'=s\d+-c-'), '=s100-c-'));
    }
    final tag = RegExp(
      '<img alt="被談聲聆 $name 配音 網配 聲演 演員"[^>]*>',
    ).firstMatch(html)?[0];
    if (tag == null) return null;
    final urls = RegExp(
      r'https://img\.portaly\.cc/[^\s"]+/rs:fill:(64|96|128)/[^\s"]+',
    ).allMatches(tag);
    final sizes = {for (final match in urls) match[1]: match[0]!};
    final url = alternate
        ? sizes['128'] ?? sizes['64'] ?? sizes['96']
        : sizes['96'] ?? sizes['128'] ?? sizes['64'];
    return url == null ? null : Uri.tryParse(url);
  }
}

String _normalizeVoiceActorName(String value) => value.trim().toLowerCase();

/// A missing image is a confirmed miss. Transport failures are never cached.
class VoiceAvatarService {
  VoiceAvatarService({
    this.fetch,
    this.fetchVerified,
    Future<Uint8List?> Function(String)? fetchVtuber,
    this.directory = getTemporaryDirectory,
  }) : _fetchVtuber = fetchVtuber;

  final Future<Uint8List?> Function(String)? _fetchVtuber;

  final Future<Uint8List?> Function(String)? fetch;
  final Future<Uint8List?> Function(String)? fetchVerified;
  final Future<Directory> Function() directory;
  Future<Directory>? _root;
  final _profilePages = <Uri, Future<String>>{};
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
    String? asmrOneId,
  }) async {
    final profile = VerifiedVoiceProfile.resolve(name, asmrOneId);
    // Keep verified identities separate from both positive and negative
    // name caches, including those left behind by older app versions.
    if (profile != null) {
      return _lookupSources(
        {profile.id: profile.id},
        const [_Source.verified],
        cacheOnly,
        canFetch,
      );
    }
    final names = <String, String>{};
    for (final candidate in [name, ...aliases]) {
      final key = _normalizeVoiceActorName(candidate);
      if (key.isNotEmpty) names.putIfAbsent(key, candidate.trim);
    }
    final sources = [
      _Source.bangumi,
      if (fetch == null || _fetchVtuber != null) _Source.vtuber,
      if (fetch == null) ...[_Source.iikoe, _Source.twitcast],
    ];
    return _lookupSources(names, sources, cacheOnly, canFetch);
  }

  Future<Uint8List?> _lookupSources(
    Map<String, String> names,
    List<_Source> sources,
    bool cacheOnly,
    bool Function()? canFetch,
  ) async {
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
            if (stat.size == 1 &&
                source != _Source.verified &&
                age < const Duration(days: 1)) {
              continue;
            }
            if (stat.size > 1 && age < const Duration(days: 30)) {
              final bytes = await file.readAsBytes();
              if (detectCoverMimeType('', bytes) != null) {
                return bytes;
              }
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
        _Source.verified => fetchVerified,
        _Source.bangumi => fetch,
        _Source.vtuber => _fetchVtuber,
        _ => null,
      };
      Future<Uint8List?> request({bool alternate = false}) =>
          override?.call(name) ??
          _fetch(
            name,
            source: source,
            canFetch: canFetch,
            alternate: alternate,
          );
      Uint8List? bytes;
      try {
        bytes = await request();
      } on Exception {
        if (source != _Source.verified) rethrow;
      }
      // Verified profiles have a known portrait. A failed CDN response
      // must not turn into a day-long negative name cache.
      if (source == _Source.verified && bytes == null) {
        if (canFetch?.call() == false) return null;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (canFetch?.call() == false) return null;
        bytes = await request(alternate: true);
        if (bytes == null) return null;
      }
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

  Future<Uint8List?> _fetch(
    String name, {
    required _Source source,
    required bool alternate,
    bool Function()? canFetch,
  }) async {
    final client = HttpClient()
      ..userAgent = 'DoujinAudio/0.41.0 (voice actor avatars)';
    Future<Uint8List> read(
      HttpClientRequest request, {
      int limit = 1024 * 1024,
    }) async {
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > limit) {
          throw const FormatException('Oversized avatar response');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    }

    Future<Uri?> lookup() async {
      if (source == _Source.verified) {
        final profile = VerifiedVoiceProfile._byId[name]!;
        final page = profile.page;
        final html = await _profilePages.putIfAbsent(page, () async {
          try {
            final request = await client.getUrl(page);
            request.followRedirects = false;
            return utf8.decode(await read(request, limit: 3 * 1024 * 1024));
          } finally {
            unawaited(_profilePages.remove(page));
          }
        });
        final uri = profile.portrait(html, alternate: alternate);
        if (uri == null) throw const FormatException('Missing profile image');
        return uri;
      }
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
          _Source.verified ||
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
