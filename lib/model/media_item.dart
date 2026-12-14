/// 媒体条目来源标识常量。
abstract final class MediaSourceId {
  static const String netease = 'netease';
  static const String bilibili = 'bilibili';
  static const String qq = 'qq';
  static const String direct = 'direct';
  static const String radio = 'radio';
}

/// 媒体条目类型常量。
abstract final class MediaItemKind {
  static const String song = 'song';
  static const String album = 'album';
  static const String playlist = 'playlist';
  static const String mv = 'mv';
  static const String video = 'video';
  static const String live = 'live';
  static const String radio = 'radio';
}

/// 跨数据源统一的媒体条目模型（搜索结果、集合曲目、链接识别共用）。
class MediaItem {
  const MediaItem({
    required this.source,
    required this.kind,
    required this.mediaId,
    required this.title,
    this.subtitle = '',
    this.author = '',
    this.coverUrl = '',
    this.websiteUrl = '',
    this.durationSec,
    this.trackCount,
    this.pageCount,
    this.pageNumber,
    this.cid,
    this.aid,
    this.seasonId,
    this.fee = 0,
    this.noCopyright = false,
    this.isKetang = false,
    this.isVideo = false,
    this.directUrl,
    this.extra = const <String, Object?>{},
  });

  final String source;
  final String kind;
  final String mediaId;
  final String title;
  final String subtitle;
  final String author;
  final String coverUrl;
  final String websiteUrl;
  final int? durationSec;
  final int? trackCount;
  final int? pageCount;
  final int? pageNumber;
  final int? cid;
  final int? aid;
  final int? seasonId;
  final int fee;
  final bool noCopyright;
  final bool isKetang;
  final bool isVideo;
  final String? directUrl;
  final Map<String, Object?> extra;

  /// 全局去重与收藏键：`<source>:<normalizedKind>:<mediaId>`。
  String get key {
    final normalizedKind = kind == MediaItemKind.mv ? MediaItemKind.video : kind;
    return '$source:$normalizedKind:$mediaId';
  }

  /// 是否应进入内页（歌单、专辑、多 P 视频）。
  bool get isCollection {
    if (kind == MediaItemKind.playlist || kind == MediaItemKind.album) {
      return true;
    }
    if (kind == MediaItemKind.video &&
        pageCount != null &&
        pageCount! > 1 &&
        pageNumber == null) {
      return true;
    }
    return false;
  }

  /// 是否支持收藏（直播、电台与直链不可收藏）。
  bool get isFavoritable {
    return (source == MediaSourceId.netease ||
            source == MediaSourceId.bilibili ||
            source == MediaSourceId.qq) &&
        kind != MediaItemKind.live &&
        kind != MediaItemKind.radio;
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'source': source,
      'kind': kind,
      'mediaId': mediaId,
      'title': title,
      'subtitle': subtitle,
      'author': author,
      'coverUrl': coverUrl,
      'websiteUrl': websiteUrl,
      'durationSec': durationSec,
      'trackCount': trackCount,
      'pageCount': pageCount,
      'pageNumber': pageNumber,
      'cid': cid,
      'aid': aid,
      'seasonId': seasonId,
      'fee': fee,
      'noCopyright': noCopyright,
      'isKetang': isKetang,
      'isVideo': isVideo,
      'directUrl': directUrl,
      'extra': extra,
    };
  }

  static MediaItem fromJson(Map<String, Object?> json) {
    final rawExtra = json['extra'];
    final extraMap = <String, Object?>{};
    if (rawExtra is Map) {
      rawExtra.forEach((Object? k, Object? v) {
        if (k != null) extraMap[k.toString()] = v;
      });
    }
    return MediaItem(
      source: (json['source'] ?? '').toString(),
      kind: (json['kind'] ?? '').toString(),
      mediaId: (json['mediaId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      author: (json['author'] ?? '').toString(),
      coverUrl: (json['coverUrl'] ?? '').toString(),
      websiteUrl: (json['websiteUrl'] ?? '').toString(),
      durationSec: _asInt(json['durationSec']),
      trackCount: _asInt(json['trackCount']),
      pageCount: _asInt(json['pageCount']),
      pageNumber: _asInt(json['pageNumber']),
      cid: _asInt(json['cid']),
      aid: _asInt(json['aid']),
      seasonId: _asInt(json['seasonId']),
      fee: _asInt(json['fee']) ?? 0,
      noCopyright: json['noCopyright'] == true,
      isKetang: json['isKetang'] == true,
      isVideo: json['isVideo'] == true,
      directUrl: json['directUrl']?.toString(),
      extra: extraMap,
    );
  }
}

/// 一次服务端搜索批次的结果。
class MediaSearchPage {
  const MediaSearchPage({
    required this.items,
    required this.totalCount,
    required this.batch,
    required this.hasMore,
  });

  final List<MediaItem> items;
  final int totalCount;
  final int batch;
  final bool hasMore;
}

/// 集合详情（歌单、专辑、多 P 视频的展开内容）。
class MediaCollectionDetail {
  const MediaCollectionDetail({
    required this.item,
    required this.tracks,
    this.description = '',
    this.trackIds = const <String>[],
  });

  final MediaItem item;
  final List<MediaItem> tracks;
  final String description;

  /// 歌单全部曲目 ID（用于超过首批 100 首时的懒加载补全）。
  final List<String> trackIds;
}

/// 将封面地址统一转为 `https://`。
String normalizeHttpsUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('//')) return 'https:$trimmed';
  if (trimmed.startsWith('http://')) {
    return 'https://${trimmed.substring(7)}';
  }
  return trimmed;
}

/// 格式化时长为 `m:ss` 或 `h:mm:ss`。
String formatDurationSec(int? seconds) {
  if (seconds == null || seconds <= 0) return '';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  final ss = s < 10 ? '0$s' : '$s';
  if (h > 0) {
    final mm = m < 10 ? '0$m' : '$m';
    return '$h:$mm:$ss';
  }
  return '$m:$ss';
}

int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}
