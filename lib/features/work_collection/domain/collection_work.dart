import 'dart:convert';

import '../../../core/media/audio_detail.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/path_matcher.dart';
import '../../library/domain/library_node.dart';
import '../../library/domain/remote_media_source.dart';
import '../../asmr/domain/asmr_models.dart';

/// A portable work reference and the optional, device-only library target.
final class CollectionWork {
  const CollectionWork._(
    this.id,
    this.title,
    this.code,
    this.cover,
    this.target,
    this.online, [
    this.lan,
    this.isRemote = false,
    this.origin,
  ]);

  factory CollectionWork.local(
    AudioDetailTarget target, {
    required String title,
    String code = '',
    String? cover,
  }) => CollectionWork._(
    targetKey(target),
    title,
    code.trim().toUpperCase(),
    cover,
    target,
    null,
  );

  factory CollectionWork.remote(RemoteLibraryWork work) => CollectionWork._(
    work.collectionId ?? work.uniqueKey,
    work.title,
    work.rjCode,
    work.coverUrl,
    null,
    null,
    work,
    true,
  );

  factory CollectionWork.online(AsmrWork work) => CollectionWork._(
    'online:${work.workKey}',
    work.title,
    work.workCode,
    work.preferredCoverUrl,
    null,
    work,
  );

  static String targetKey(AudioDetailTarget target) =>
      '${target.targetType.name}:${PathMatcher.equivalenceKey(target.targetPath)}';

  final String id, title, code;
  final String? cover;
  final AudioDetailTarget? target;
  final AsmrWork? online;
  final bool isRemote;
  final String? origin;
  bool get isLocal => online == null && !isRemote;
  bool get remoteOffline => isRemote && lan == null;
  final RemoteLibraryWork? lan;
  bool get available => online != null || target != null || lan != null;

  String get folderName => target == null
      ? lan?.folderName ?? ''
      : PathDisplay.folderName(target!.targetPath);

  String displayTitle(WorkNameDisplay display) =>
      display.resolve(workTitle: title, folderName: folderName);

  bool matchesNameOrCode(String lowerQuery) =>
      title.toLowerCase().contains(lowerQuery) ||
      code.toLowerCase().contains(lowerQuery) ||
      folderName.toLowerCase().contains(lowerQuery);

  CollectionWork onLan(RemoteLibraryWork? work) => CollectionWork._(
    id,
    work?.title ?? title,
    code,
    work?.coverUrl,
    null,
    null,
    work,
    true,
    origin,
  );

  CollectionWork withId(String value, {String? origin}) => CollectionWork._(
    value,
    title,
    code,
    cover,
    target,
    online,
    lan,
    isRemote,
    origin ?? this.origin,
  );

  factory CollectionWork.fromItem(Map<String, String> data) {
    final id = data['work']!;
    final title = data['title']!;
    final code = data['code'] ?? '';
    if (data['source'] == 'local') {
      return CollectionWork._(
        id,
        title,
        code,
        null,
        null,
        null,
        null,
        false,
        data['origin'],
      );
    }
    final work = AsmrWork.fromJson({
      'id': int.parse(data['onlineId']!),
      'title': title,
      'sourceType': data['sourceType'],
      'sourceId': data['sourceId'] ?? code,
      'circleName': data['circle'],
      for (final key in ['tags', 'voiceActors'])
        if (data[key] case final list?) key: jsonDecode(list),
      'hasSubtitle': data['subtitles'] == 'true',
      'releaseDate': data['release'],
      'durationMs': int.tryParse(data['duration'] ?? ''),
      'rating': double.tryParse(data['rating'] ?? ''),
      'coverUrl': data['artwork'],
      if (data['resources'] case final resources?)
        'resources': jsonDecode(resources),
    });
    return CollectionWork.online(work).withId(id);
  }

  Map<String, String> toItem() {
    final work = online;
    final uri = Uri.tryParse(cover ?? '');
    return {
      'work': id,
      'title': title,
      'code': code,
      'source': work == null ? 'local' : 'online',
      'origin': ?origin,
      if (work != null) ...{
        'onlineId': work.id.toString(),
        'sourceId': work.sourceId,
        'sourceType': work.sourceType,
        'circle': work.circleName,
        if (work.tags.isNotEmpty) 'tags': jsonEncode(work.tags),
        if (work.voiceActors.isNotEmpty)
          'voiceActors': jsonEncode(work.voiceActors),
        if (work.hasSubtitle) 'subtitles': 'true',
        if (work.releaseDate case final date?)
          'release': date.toIso8601String(),
        if (work.duration > Duration.zero)
          'duration': work.duration.inMilliseconds.toString(),
        if (work.rating > 0) 'rating': work.rating.toString(),
        if (uri != null &&
            (uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            !uri.hasQuery)
          'artwork': uri.toString(),
        'resources': jsonEncode([
          for (final resource in work.resources)
            {
              'source': resource.source.name,
              'id': resource.id,
              'code': resource.code,
            },
        ]),
      },
    };
  }
}
