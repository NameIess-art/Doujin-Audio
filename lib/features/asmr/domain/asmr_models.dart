import 'package:meta/meta.dart';

import '../../../core/app_language.dart';
import '../../../core/immutable_collections.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/media/path_display.dart';
import '../../../core/media/remote_media_file.dart';
import 'asmr_media_sources.dart';

export '../../../core/media/audio_detail.dart' show WorkListenStatus;
export '../../../core/media/remote_media_file.dart'
    show
        RemoteMediaFile,
        isRemoteMediaTreeSortedNaturally,
        sortRemoteMediaTreeNaturally;

typedef AsmrTrackFile = RemoteMediaFile;

enum AsmrCatalogSource { asmrOne, japaneseAsmr }

final _workCodePattern = RegExp(r'^(RJ|UND|UN)[-_ ]?(\d+)$');
final _dmmCodePattern = RegExp(r'^D_(\d+)$');

String normalizeAsmrWorkCode(String value) {
  final code = value.trim().toUpperCase();
  final match = _workCodePattern.firstMatch(code);
  if (match != null) {
    final digits = match[1] == 'RJ' ? match[2]!.padLeft(6, '0') : match[2]!;
    return '${match[1]}$digits';
  }
  final dmm = _dmmCodePattern.firstMatch(code);
  return dmm == null ? '' : 'UND${dmm[1]}';
}

@immutable
class AsmrWorkResource {
  const AsmrWorkResource({
    required this.source,
    required this.id,
    required this.code,
    required this.pageUrl,
  });
  final AsmrCatalogSource source;
  final int id;
  final String code;
  final String pageUrl;

  Map<String, Object?> toJson() => {
    'source': source.name,
    'id': id,
    'code': code,
    'pageUrl': pageUrl,
  };
  factory AsmrWorkResource.fromJson(Map<String, dynamic> json) =>
      AsmrWorkResource(
        source: AsmrCatalogSource.values.firstWhere(
          (source) => source.name == json['source'],
          orElse: () => AsmrCatalogSource.asmrOne,
        ),
        id: (json['id'] as num?)?.toInt() ?? 0,
        code: json['code'] as String? ?? '',
        pageUrl: json['pageUrl'] as String? ?? '',
      );
}

enum AsmrCategoryType {
  collected,
  recommendation,
  sales,
  rating,
  reviews,
  release,
  favorites,
  history,
}

const List<AsmrCategoryType> kAsmrSelectableCategories = <AsmrCategoryType>[
  AsmrCategoryType.collected,
  AsmrCategoryType.recommendation,
  AsmrCategoryType.sales,
  AsmrCategoryType.rating,
  AsmrCategoryType.reviews,
  AsmrCategoryType.release,
  AsmrCategoryType.history,
];

const List<AsmrCategoryType> kDefaultVisibleAsmrCategories = <AsmrCategoryType>[
  AsmrCategoryType.collected,
  AsmrCategoryType.recommendation,
  AsmrCategoryType.rating,
  AsmrCategoryType.history,
];

enum AsmrContentLanguage {
  zh('zh-cn'),
  ja('ja-jp'),
  en('en-us');

  const AsmrContentLanguage(this.locale);

  final String locale;

  AppLanguage get appLanguage => switch (this) {
    AsmrContentLanguage.zh => AppLanguage.zh,
    AsmrContentLanguage.ja => AppLanguage.ja,
    AsmrContentLanguage.en => AppLanguage.en,
  };

  static AsmrContentLanguage fromName(String? name) {
    return AsmrContentLanguage.values.firstWhere(
      (language) => language.name == name || language.locale == name,
      orElse: () => AsmrContentLanguage.zh,
    );
  }

  static AsmrContentLanguage fromAppLanguageName(String name) {
    return switch (name) {
      'ja' => AsmrContentLanguage.ja,
      'en' => AsmrContentLanguage.en,
      _ => AsmrContentLanguage.zh,
    };
  }

  static AsmrContentLanguage fromAppLanguage(AppLanguage language) =>
      switch (language) {
        AppLanguage.zh => AsmrContentLanguage.zh,
        AppLanguage.ja => AsmrContentLanguage.ja,
        AppLanguage.en => AsmrContentLanguage.en,
      };
}

enum AsmrSyncOperationType {
  favoriteAdd,
  favoriteRemove,
  historyListening,
  reviewUpsert,
  reviewDelete;

  static AsmrSyncOperationType fromName(String? name) {
    return AsmrSyncOperationType.values.firstWhere(
      (type) => type.name == name,
      orElse: () => AsmrSyncOperationType.favoriteAdd,
    );
  }
}

enum AsmrSyncPhase { idle, syncing, succeeded, failed }

@immutable
class AsmrAuthSession {
  const AsmrAuthSession({required this.token, required this.userName});

  final String token;
  final String userName;

  bool get isValid => token.trim().isNotEmpty;
}

@immutable
class AsmrReviewRecord {
  const AsmrReviewRecord({
    required this.work,
    required this.progress,
    required this.updatedAt,
    this.userRating,
    this.reviewText = '',
  });

  final AsmrWork work;
  final String progress;
  final DateTime? updatedAt;
  final int? userRating;
  final String reviewText;

  WorkListenStatus? get listenStatus =>
      WorkListenStatus.tryFromWireValue(progress);

  factory AsmrReviewRecord.fromJson(
    Map<String, dynamic> json, {
    AsmrContentLanguage language = AsmrContentLanguage.zh,
  }) {
    final updatedAt = AsmrWork._dateTimeOrNull(
      json['updated_at'] ?? json['updatedAt'] ?? json['reviewUpdatedAt'],
    );
    final progress = (json['progress'] as String?) ?? '';
    final listenStatus = WorkListenStatus.tryFromWireValue(progress);
    final userRating = AsmrWork._userRatingOrNull(json['userRating']);
    final reviewText = AudioDetail.normalizeReviewText(
      (json['review_text'] as String?) ?? (json['reviewText'] as String?) ?? '',
    );
    final parsedWork = AsmrWork.fromJson(json, language: language);
    return AsmrReviewRecord(
      work: parsedWork.copyWith(
        listenStatus: listenStatus,
        clearListenStatus: listenStatus == null,
        isFavorite: listenStatus == WorkListenStatus.marked,
        userRating: userRating,
        clearUserRating: userRating == null,
        reviewText: reviewText,
        reviewUpdatedAt: updatedAt ?? parsedWork.reviewUpdatedAt,
      ),
      progress: progress,
      updatedAt: updatedAt,
      userRating: userRating,
      reviewText: reviewText,
    );
  }
}

@immutable
class AsmrSyncOperation {
  const AsmrSyncOperation({
    required this.type,
    required this.workId,
    required this.sourceId,
    required this.createdAt,
    this.retryCount = 0,
    this.progress,
    this.userRating,
    this.reviewText,
    this.hasReviewPayload = false,
  });

  final AsmrSyncOperationType type;
  final int workId;
  final String sourceId;
  final DateTime createdAt;
  final int retryCount;
  final String? progress;
  final int? userRating;
  final String? reviewText;
  final bool hasReviewPayload;

  AsmrSyncOperation copyWith({
    int? retryCount,
    String? progress,
    bool clearProgress = false,
    int? userRating,
    bool clearUserRating = false,
    String? reviewText,
    bool clearReviewText = false,
    bool? hasReviewPayload,
  }) {
    return AsmrSyncOperation(
      type: type,
      workId: workId,
      sourceId: sourceId,
      createdAt: createdAt,
      retryCount: retryCount ?? this.retryCount,
      progress: clearProgress ? null : (progress ?? this.progress),
      userRating: clearUserRating ? null : (userRating ?? this.userRating),
      reviewText: clearReviewText ? null : (reviewText ?? this.reviewText),
      hasReviewPayload: hasReviewPayload ?? this.hasReviewPayload,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type.name,
    'workId': workId,
    'sourceId': sourceId,
    'createdAt': createdAt.toIso8601String(),
    'retryCount': retryCount,
    'progress': progress,
    'userRating': userRating,
    'reviewText': reviewText,
    'hasReviewPayload': hasReviewPayload,
  };

  factory AsmrSyncOperation.fromJson(Map<String, dynamic> json) {
    return AsmrSyncOperation(
      type: AsmrSyncOperationType.fromName(json['type'] as String?),
      workId: (json['workId'] as num?)?.toInt() ?? 0,
      sourceId: (json['sourceId'] as String?) ?? '',
      createdAt:
          AsmrWork._dateTimeOrNull(json['createdAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      retryCount: (json['retryCount'] as num?)?.toInt() ?? 0,
      progress: json['progress'] as String?,
      userRating: AsmrWork._userRatingOrNull(json['userRating']),
      reviewText: json['reviewText'] as String?,
      hasReviewPayload: json['hasReviewPayload'] as bool? ?? false,
    );
  }
}

@immutable
class AsmrWorkPage {
  AsmrWorkPage({
    required List<AsmrWork> works,
    required this.currentPage,
    required this.pageSize,
    required this.totalCount,
  }) : works = immutableList(works);

  final List<AsmrWork> works;
  final int currentPage;
  final int pageSize;
  final int totalCount;

  bool get hasMore =>
      works.isNotEmpty &&
      pageSize > 0 &&
      works.length >= pageSize &&
      currentPage * pageSize < totalCount;

  factory AsmrWorkPage.fromJson(
    Map<String, dynamic> json, {
    AsmrContentLanguage language = AsmrContentLanguage.zh,
  }) {
    final pagination =
        json['pagination'] as Map<String, dynamic>? ??
        const <String, dynamic>{};
    final works = (json['works'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map((json) => AsmrWork.fromJson(json, language: language))
        .toList(growable: false);
    final pageSize = (pagination['pageSize'] as num?)?.toInt() ?? works.length;
    final currentPage = (pagination['currentPage'] as num?)?.toInt() ?? 1;
    final totalCount =
        (pagination['totalCount'] as num?)?.toInt() ?? works.length;
    return AsmrWorkPage(
      works: works,
      currentPage: currentPage,
      pageSize: pageSize,
      totalCount: totalCount,
    );
  }
}

@immutable
class AsmrWork {
  AsmrWork({
    required this.id,
    required this.title,
    required this.circleName,
    required this.sourceId,
    required this.sourceType,
    required this.sourceUrl,
    required this.coverUrl,
    required this.thumbnailUrl,
    required this.mainCoverUrl,
    required this.releaseDate,
    required this.createDate,
    required this.duration,
    required this.dlCount,
    required this.reviewCount,
    required this.rating,
    required List<String> voiceActors,
    required List<String> tags,
    List<int> tagIds = const [],
    List<AsmrWorkResource>? resources,
    this.hasSubtitle = false,
    bool isFavorite = false,
    WorkListenStatus? listenStatus,
    int? userRating,
    String reviewText = '',
    this.reviewUpdatedAt,
  }) : listenStatus =
           listenStatus ?? (isFavorite ? WorkListenStatus.marked : null),
       isFavorite = listenStatus != null
           ? listenStatus == WorkListenStatus.marked
           : isFavorite,
       userRating = userRating != null && userRating >= 1 && userRating <= 5
           ? userRating
           : null,
       reviewText = AudioDetail.normalizeReviewText(reviewText),
       voiceActors = immutableList(voiceActors),
       tags = immutableList(tags),
       tagIds = immutableList(tagIds),
       resources = _resolveResources(
         id,
         sourceId,
         sourceType,
         sourceUrl,
         resources,
       );

  static List<AsmrWorkResource> _resolveResources(
    int id,
    String sourceId,
    String sourceType,
    String sourceUrl,
    List<AsmrWorkResource>? resources,
  ) {
    final isJapanese = sourceType == 'jp-asmr';
    if (resources == null || resources.isEmpty) {
      return List.unmodifiable([
        AsmrWorkResource(
          source: isJapanese
              ? AsmrCatalogSource.japaneseAsmr
              : AsmrCatalogSource.asmrOne,
          id: id,
          code: sourceId,
          pageUrl: sourceUrl,
        ),
      ]);
    }
    if (!isJapanese) return immutableList(resources);
    final repaired = <AsmrWorkResource>[];
    var hasJapaneseResource = resources.any(
      (resource) =>
          resource.source == AsmrCatalogSource.japaneseAsmr &&
          resource.id == id,
    );
    for (final resource in resources) {
      // Old track metadata can carry the same mislabeled resource as the database.
      if (resource.source == AsmrCatalogSource.asmrOne &&
          resource.id == id &&
          resource.code == sourceId &&
          resource.pageUrl == sourceUrl) {
        if (hasJapaneseResource) continue;
        repaired.add(
          AsmrWorkResource(
            source: AsmrCatalogSource.japaneseAsmr,
            id: id,
            code: sourceId,
            pageUrl: sourceUrl,
          ),
        );
        hasJapaneseResource = true;
      } else {
        repaired.add(resource);
      }
    }
    return immutableList(repaired);
  }

  final int id;
  final String title;
  final String circleName;
  final String sourceId;
  final String sourceType;
  final String sourceUrl;
  final String coverUrl;
  final String thumbnailUrl;
  final String mainCoverUrl;
  final DateTime? releaseDate;
  final DateTime? createDate;
  final Duration duration;
  final int dlCount;
  final int reviewCount;
  final double rating;
  final List<String> voiceActors;
  final List<String> tags;
  final List<int> tagIds;
  final bool hasSubtitle;
  final bool isFavorite;
  final WorkListenStatus? listenStatus;
  final int? userRating;
  final String reviewText;
  final DateTime? reviewUpdatedAt;

  bool get hasUserReview =>
      listenStatus != null || userRating != null || reviewText.isNotEmpty;

  final List<AsmrWorkResource> resources;
  AsmrWorkResource? resourceFor(AsmrCatalogSource source) =>
      resources.where((resource) => resource.source == source).firstOrNull;
  AsmrWorkResource get preferredResource =>
      resourceFor(AsmrCatalogSource.asmrOne) ?? resources.first;
  // Lazy rows read identity for keys, selection and artwork. Immutable works
  // share one normalized identity across those reads and subsequent visits.
  late final String workCode = _resolveWorkCode();

  String _resolveWorkCode() {
    final sourceCode = normalizeAsmrWorkCode(sourceId);
    if (sourceCode.isNotEmpty) return sourceCode;
    for (final resource in resources) {
      final normalized = normalizeAsmrWorkCode(resource.code);
      if (normalized.isNotEmpty) return normalized;
    }
    return '';
  }

  late final String workKey = workCode.isNotEmpty
      ? 'code:$workCode'
      : 'source:${preferredResource.source.name}:${preferredResource.id}';
  String get rjCode => workCode.startsWith('RJ') ? workCode : '';

  AsmrWork mergeResources(Iterable<AsmrWorkResource> additional) {
    final merged = <AsmrWorkResource>[...resources];
    var changed = false;
    for (final resource in additional) {
      final index = merged.indexWhere(
        (item) => item.source == resource.source && item.id == resource.id,
      );
      if (index < 0) {
        merged.add(resource);
        changed = true;
      } else if (merged[index].code != resource.code ||
          merged[index].pageUrl != resource.pageUrl) {
        merged[index] = resource;
        changed = true;
      }
    }
    if (!changed) return this;
    merged.sort((a, b) => a.source.index.compareTo(b.source.index));
    return copyWith(resources: merged);
  }

  AsmrWork mergedWith(AsmrWork other) {
    if (workKey != other.workKey) {
      throw ArgumentError('Only identical works can be merged.');
    }
    final preferred = resourceFor(AsmrCatalogSource.asmrOne) != null
        ? this
        : other;
    final alternate = identical(preferred, this) ? other : this;
    var merged = preferred.mergeResources([...resources, ...other.resources]);
    final cover = _missingCoverFrom(merged.coverUrl, alternate.coverUrl);
    final thumbnail = _missingCoverFrom(
      merged.thumbnailUrl,
      alternate.thumbnailUrl,
    );
    final main = _missingCoverFrom(merged.mainCoverUrl, alternate.mainCoverUrl);
    if (cover != null || thumbnail != null || main != null) {
      merged = merged.copyWith(
        coverUrl: cover,
        thumbnailUrl: thumbnail,
        mainCoverUrl: main,
      );
    }
    final AsmrWork reviewSource;
    if (!hasUserReview && !other.hasUserReview) {
      final favorite = isFavorite || other.isFavorite;
      return merged.isFavorite == favorite
          ? merged
          : merged.copyWith(isFavorite: favorite);
    } else if (hasUserReview && !other.hasUserReview) {
      reviewSource = this;
    } else if (!hasUserReview && other.hasUserReview) {
      reviewSource = other;
    } else {
      final selfTime = reviewUpdatedAt;
      final otherTime = other.reviewUpdatedAt;
      if (selfTime != null && otherTime != null) {
        reviewSource = otherTime.isBefore(selfTime) ? this : other;
      } else if (otherTime != null) {
        reviewSource = other;
      } else if (selfTime != null) {
        reviewSource = this;
      } else {
        reviewSource = other;
      }
    }
    if (merged.listenStatus == reviewSource.listenStatus &&
        merged.isFavorite == reviewSource.isFavorite &&
        merged.userRating == reviewSource.userRating &&
        merged.reviewText == reviewSource.reviewText &&
        merged.reviewUpdatedAt == reviewSource.reviewUpdatedAt) {
      return merged;
    }
    return merged.copyWith(
      listenStatus: reviewSource.listenStatus,
      clearListenStatus: reviewSource.listenStatus == null,
      isFavorite: reviewSource.isFavorite,
      userRating: reviewSource.userRating,
      clearUserRating: reviewSource.userRating == null,
      reviewText: reviewSource.reviewText,
      reviewUpdatedAt: reviewSource.reviewUpdatedAt,
      clearReviewUpdatedAt: reviewSource.reviewUpdatedAt == null,
    );
  }

  static String? _missingCoverFrom(String current, String alternate) =>
      current.trim().isEmpty && alternate.trim().isNotEmpty ? alternate : null;

  String get preferredCoverUrl {
    for (final url in <String>[mainCoverUrl, coverUrl, thumbnailUrl]) {
      final trimmed = url.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }

  late final List<String> browseCoverUrls = _browseCoverUrls();

  List<String> _browseCoverUrls() {
    final urls = <String>{
      thumbnailUrl.trim(),
      mainCoverUrl.trim(),
      coverUrl.trim(),
    }..remove('');
    if (urls.isNotEmpty) return List.unmodifiable(urls);

    final one = resourceFor(AsmrCatalogSource.asmrOne);
    if (one == null || one.id <= 0 || workCode.isEmpty) return const [];
    final dlsiteUrl = sourceType.toUpperCase() == 'DLSITE'
        ? _dlsiteMainCoverUrl()
        : null;
    // Stored account records can have a work ID without any cover metadata.
    return List.unmodifiable([
      for (final domain in asmrApiDomains.take(2)) ...[
        '$domain/api/cover/${one.id}.jpg?type=240x240',
        '$domain/api/cover/${one.id}.jpg?type=main',
      ],
      ?dlsiteUrl,
    ]);
  }

  String? _dlsiteMainCoverUrl() {
    final code = rjCode;
    if (code.isEmpty) return null;
    final digits = code.substring(2);
    final number = int.tryParse(digits);
    if (number == null || number <= 0) return null;
    final group = ((number - 1) ~/ 1000 + 1) * 1000;
    final directory = 'RJ${group.toString().padLeft(digits.length, '0')}';
    return 'https://img.dlsite.jp/modpub/images2/work/doujin/'
        '$directory/${code}_img_main.jpg';
  }

  AsmrWork copyWith({
    bool? isFavorite,
    List<AsmrWorkResource>? resources,
    String? coverUrl,
    String? thumbnailUrl,
    String? mainCoverUrl,
    WorkListenStatus? listenStatus,
    bool clearListenStatus = false,
    int? userRating,
    bool clearUserRating = false,
    String? reviewText,
    DateTime? reviewUpdatedAt,
    bool clearReviewUpdatedAt = false,
  }) {
    final resolvedListenStatus = clearListenStatus
        ? null
        : listenStatus ??
              (isFavorite == true && this.listenStatus == null
                  ? WorkListenStatus.marked
                  : (isFavorite == false &&
                            this.listenStatus == WorkListenStatus.marked
                        ? null
                        : this.listenStatus));
    final resolvedFavorite = resolvedListenStatus != null
        ? resolvedListenStatus == WorkListenStatus.marked
        : (isFavorite ?? false);
    return AsmrWork(
      id:
          (resources ?? this.resources)
              .where((resource) => resource.source == AsmrCatalogSource.asmrOne)
              .firstOrNull
              ?.id ??
          id,
      title: title,
      circleName: circleName,
      sourceId: sourceId,
      sourceType: sourceType,
      sourceUrl: sourceUrl,
      coverUrl: coverUrl ?? this.coverUrl,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      mainCoverUrl: mainCoverUrl ?? this.mainCoverUrl,
      releaseDate: releaseDate,
      createDate: createDate,
      duration: duration,
      dlCount: dlCount,
      reviewCount: reviewCount,
      rating: rating,
      voiceActors: voiceActors,
      tags: tags,
      tagIds: tagIds,
      hasSubtitle: hasSubtitle,
      isFavorite: resolvedFavorite,
      listenStatus: resolvedListenStatus,
      userRating: clearUserRating ? null : (userRating ?? this.userRating),
      reviewText: reviewText ?? this.reviewText,
      reviewUpdatedAt: clearReviewUpdatedAt
          ? null
          : (reviewUpdatedAt ?? this.reviewUpdatedAt),
      resources: resources ?? this.resources,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'circleName': circleName,
    'sourceId': sourceId,
    'sourceType': sourceType,
    'sourceUrl': sourceUrl,
    'coverUrl': coverUrl,
    'thumbnailUrl': thumbnailUrl,
    'mainCoverUrl': mainCoverUrl,
    'releaseDate': releaseDate?.toIso8601String(),
    'createDate': createDate?.toIso8601String(),
    'durationMs': duration.inMilliseconds,
    'dlCount': dlCount,
    'reviewCount': reviewCount,
    'rating': rating,
    'voiceActors': voiceActors,
    'tags': tags,
    'tagIds': tagIds,
    'hasSubtitle': hasSubtitle,
    'isFavorite': isFavorite,
    'listenStatus': listenStatus?.wireValue,
    'userRating': userRating,
    'reviewText': reviewText,
    'reviewUpdatedAt': reviewUpdatedAt?.toIso8601String(),
    'workKey': workKey,
    'resources': resources
        .map((resource) => resource.toJson())
        .toList(growable: false),
  };

  factory AsmrWork.fromJson(
    Map<String, dynamic> json, {
    AsmrContentLanguage language = AsmrContentLanguage.zh,
  }) {
    final circle = json['circle'];
    final circleName =
        (json['circleName'] as String?) ??
        (json['name'] as String?) ??
        (circle is Map<String, dynamic> ? circle['name'] as String? : null) ??
        '';
    final tags = (json['tags'] as List<dynamic>? ?? const <dynamic>[])
        .map((dynamic item) {
          if (item is Map<String, dynamic>) {
            return _localizedText(item, language, 'name');
          }
          return item.toString();
        })
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
    final listenStatus = WorkListenStatus.tryFromWireValue(
      (json['listenStatus'] as String?) ?? (json['progress'] as String?),
    );
    final isFavorite =
        listenStatus == WorkListenStatus.marked ||
        (listenStatus == null && (json['isFavorite'] as bool? ?? false));
    return AsmrWork(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: _localizedText(json, language, 'title'),
      circleName: circleName,
      sourceId:
          (json['sourceId'] as String?) ?? (json['source_id'] as String?) ?? '',
      sourceType:
          (json['sourceType'] as String?) ??
          (json['source_type'] as String?) ??
          '',
      sourceUrl:
          (json['sourceUrl'] as String?) ??
          (json['source_url'] as String?) ??
          '',
      coverUrl:
          (json['coverUrl'] as String?) ??
          (json['samCoverUrl'] as String?) ??
          '',
      thumbnailUrl:
          (json['thumbnailUrl'] as String?) ??
          (json['thumbnailCoverUrl'] as String?) ??
          '',
      mainCoverUrl: (json['mainCoverUrl'] as String?) ?? '',
      releaseDate: _dateTimeOrNull(json['releaseDate'] ?? json['release']),
      createDate: _dateTimeOrNull(json['createDate'] ?? json['create_date']),
      duration: _durationFromJson(json),
      dlCount:
          (json['dlCount'] as num?)?.toInt() ??
          (json['dl_count'] as num?)?.toInt() ??
          0,
      reviewCount:
          (json['reviewCount'] as num?)?.toInt() ??
          (json['review_count'] as num?)?.toInt() ??
          0,
      rating:
          (json['rating'] as num?)?.toDouble() ??
          (json['rate_average_2dp'] as num?)?.toDouble() ??
          0,
      voiceActors: voiceActorsFromJson(json),
      tags: tags,
      tagIds:
          (json['tagIds'] as List? ??
                  (json['tags'] as List? ?? [])
                      .whereType<Map<Object?, Object?>>()
                      .map((tag) => tag['id'])
                      .whereType<num>()
                      .toList())
              .whereType<num>()
              .map((id) => id.toInt())
              .toList(),
      hasSubtitle:
          json['hasSubtitle'] as bool? ??
          json['has_subtitle'] as bool? ??
          false,
      isFavorite: isFavorite,
      listenStatus: listenStatus,
      userRating: _userRatingOrNull(json['userRating']),
      reviewText: AudioDetail.normalizeReviewText(
        (json['reviewText'] as String?) ??
            (json['review_text'] as String?) ??
            '',
      ),
      reviewUpdatedAt: _dateTimeOrNull(
        json['reviewUpdatedAt'] ?? json['updated_at'] ?? json['updatedAt'],
      ),
      resources: (json['resources'] as List?)
          ?.whereType<Map<Object?, Object?>>()
          .map((resource) => AsmrWorkResource.fromJson(resource.cast()))
          .toList(),
    );
  }

  static int? _userRatingOrNull(Object? value) {
    if (value is num) {
      final parsed = value.toInt();
      if (parsed >= 1 && parsed <= 5) return parsed;
    }
    return null;
  }

  static List<String> voiceActorsFromJson(Map<String, dynamic> json) =>
      (json['voiceActors'] as List<dynamic>? ??
              json['vas'] as List<dynamic>? ??
              const <dynamic>[])
          .map((dynamic item) {
            if (item is Map) return (item['name'] as String?) ?? '';
            return item.toString();
          })
          .where((item) => item.isNotEmpty)
          .toList(growable: false);

  static DateTime? _dateTimeOrNull(Object? value) {
    if (value is String && value.isNotEmpty) {
      return DateTime.tryParse(value);
    }
    return null;
  }

  static Duration _durationFromJson(Map<String, dynamic> json) {
    final durationMs = (json['durationMs'] as num?)?.toInt();
    if (durationMs != null && durationMs > 0) {
      return Duration(milliseconds: durationMs);
    }
    return Duration(
      milliseconds: (((json['duration'] as num?)?.toDouble() ?? 0) * 1000)
          .round(),
    );
  }
}

String _localizedText(
  Map<String, dynamic> json,
  AsmrContentLanguage language,
  String key,
) {
  final localized = json['i18n'];
  if (localized is Map) {
    final languageJson = localized[language.locale];
    if (languageJson is Map) {
      final value = languageJson[key];
      if (value is String && value.trim().isNotEmpty) {
        return value;
      }
    }
  }
  final fallback = json[key];
  if (fallback is String) {
    return fallback;
  }
  return '';
}

/// Exposes the site's outer folder contents while retaining remote file keys.
Iterable<AsmrTrackFile> japaneseAsmrContentRoots(
  Iterable<AsmrTrackFile> roots,
) sync* {
  for (final root in roots) {
    if (root.isFolder &&
        root.relativePath.toLowerCase() == PathDisplay.japaneseAsmrSiteFolder) {
      yield* root.children;
    } else {
      yield root;
    }
  }
}
