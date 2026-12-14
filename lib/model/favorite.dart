import 'media_item.dart';

/// 收藏记录模型（严格对齐 07-media-station.md §5.7 与云同步快照格式）。
class Favorite {
  const Favorite({
    required this.key,
    required this.platform,
    required this.type,
    required this.title,
    this.subtitle = '',
    this.coverImg = '',
    this.author = '',
    this.websiteUrl = '',
    this.duration,
    this.trackCount,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.dirty = false,
    this.syncedAt,
    this.platformData = const <String, Object?>{},
  });

  final String key;
  final String platform;
  final String type;
  final String title;
  final String subtitle;
  final String coverImg;
  final String author;
  final String websiteUrl;
  final int? duration;
  final String? trackCount;
  final int createdAt;
  final int updatedAt;
  final int? deletedAt;
  final bool dirty;
  final int? syncedAt;
  final Map<String, Object?> platformData;

  bool get isDeleted => deletedAt != null;

  /// 计算标准收藏键：`<platform>:<type>:<mediaId>`。
  ///
  /// 网易云 MV 归一为 `video`；哔哩哔哩优先 `bvid`，无 `bvid` 时用 `av<aid>`。
  static String keyForItem(MediaItem item) {
    final platform = item.source;
    final type = _normalizedType(item.kind);
    final id = _normalizedMediaId(item);
    return '$platform:$type:$id';
  }

  static String _normalizedType(String kind) {
    if (kind == MediaItemKind.mv) return MediaItemKind.video;
    return kind;
  }

  static String _normalizedMediaId(MediaItem item) {
    if (item.source == MediaSourceId.bilibili) {
      final raw = item.mediaId.trim();
      if (raw.startsWith('BV') || raw.startsWith('bv')) return raw;
      if (raw.startsWith('av') || raw.startsWith('AV')) {
        return 'av${raw.substring(2)}';
      }
      if (item.aid != null && item.aid! > 0) {
        return 'av${item.aid}';
      }
      if (raw.isNotEmpty) {
        final numeric = int.tryParse(raw);
        if (numeric != null && numeric > 0) return 'av$numeric';
      }
      return raw;
    }
    return item.mediaId.trim();
  }

  /// 由搜索/内页条目构造收藏记录。
  static Favorite fromMediaItem(MediaItem item, {int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final trackCountText = item.trackCount != null && item.trackCount! > 0
        ? '${item.trackCount}'
        : (item.pageCount != null && item.pageCount! > 1
            ? '${item.pageCount}'
            : null);
    return Favorite(
      key: keyForItem(item),
      platform: item.source,
      type: _normalizedType(item.kind),
      title: item.title,
      subtitle: item.subtitle,
      coverImg: normalizeHttpsUrl(item.coverUrl),
      author: item.author,
      websiteUrl: item.websiteUrl,
      duration: item.durationSec,
      trackCount: trackCountText,
      createdAt: now,
      updatedAt: now,
      deletedAt: null,
      dirty: true,
      syncedAt: null,
      platformData: item.toJson(),
    );
  }

  /// 还原为可用于点播或进入内页的 `MediaItem`。
  MediaItem toMediaItem() {
    if (platformData.isNotEmpty &&
        platformData['source'] != null &&
        platformData['mediaId'] != null) {
      final restored = MediaItem.fromJson(platformData);
      return MediaItem(
        source: restored.source.isNotEmpty ? restored.source : platform,
        kind: restored.kind.isNotEmpty ? restored.kind : _restoredKind(),
        mediaId: restored.mediaId.isNotEmpty ? restored.mediaId : _idFromKey(),
        title: restored.title.isNotEmpty ? restored.title : title,
        subtitle: restored.subtitle.isNotEmpty ? restored.subtitle : subtitle,
        author: restored.author.isNotEmpty ? restored.author : author,
        coverUrl: restored.coverUrl.isNotEmpty
            ? normalizeHttpsUrl(restored.coverUrl)
            : normalizeHttpsUrl(coverImg),
        websiteUrl:
            restored.websiteUrl.isNotEmpty ? restored.websiteUrl : websiteUrl,
        durationSec: restored.durationSec ?? duration,
        trackCount: restored.trackCount ?? _parsedTrackCount(),
        pageCount: restored.pageCount,
        pageNumber: restored.pageNumber,
        cid: restored.cid,
        aid: restored.aid,
        seasonId: restored.seasonId,
        fee: restored.fee,
        noCopyright: restored.noCopyright,
        isKetang: restored.isKetang,
        isVideo: restored.isVideo || type == MediaItemKind.video,
        directUrl: restored.directUrl,
        extra: restored.extra,
      );
    }

    final id = _idFromKey();
    int? parsedAid;
    if (platform == MediaSourceId.bilibili && id.startsWith('av')) {
      parsedAid = int.tryParse(id.substring(2));
    }
    return MediaItem(
      source: platform,
      kind: _restoredKind(),
      mediaId: id,
      title: title,
      subtitle: subtitle,
      author: author,
      coverUrl: normalizeHttpsUrl(coverImg),
      websiteUrl: websiteUrl,
      durationSec: duration,
      trackCount:
          type == MediaItemKind.playlist || type == MediaItemKind.album
              ? _parsedTrackCount()
              : null,
      pageCount: type == MediaItemKind.video ? _parsedTrackCount() : null,
      aid: parsedAid,
      isVideo: type == MediaItemKind.video,
      extra: platformData,
    );
  }

  String _restoredKind() {
    if (platform == MediaSourceId.netease && type == MediaItemKind.video) {
      return MediaItemKind.mv;
    }
    return type;
  }

  String _idFromKey() {
    final parts = key.split(':');
    if (parts.length >= 3) {
      return parts.sublist(2).join(':');
    }
    return key;
  }

  int? _parsedTrackCount() {
    if (trackCount == null) return null;
    return int.tryParse(trackCount!.trim());
  }

  Favorite copyWith({
    String? title,
    String? subtitle,
    String? coverImg,
    String? author,
    String? websiteUrl,
    int? duration,
    String? trackCount,
    int? createdAt,
    int? updatedAt,
    int? deletedAt,
    bool clearDeletedAt = false,
    bool? dirty,
    int? syncedAt,
    bool clearSyncedAt = false,
    Map<String, Object?>? platformData,
  }) {
    return Favorite(
      key: key,
      platform: platform,
      type: type,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      coverImg: coverImg ?? this.coverImg,
      author: author ?? this.author,
      websiteUrl: websiteUrl ?? this.websiteUrl,
      duration: duration ?? this.duration,
      trackCount: trackCount ?? this.trackCount,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      dirty: dirty ?? this.dirty,
      syncedAt: clearSyncedAt ? null : (syncedAt ?? this.syncedAt),
      platformData: platformData ?? this.platformData,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'key': key,
      'platform': platform,
      'type': type,
      'title': title,
      'subtitle': subtitle,
      'coverImg': normalizeHttpsUrl(coverImg),
      'author': author,
      'websiteUrl': websiteUrl,
      'duration': duration,
      'trackCount': trackCount,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
      'deletedAt': deletedAt,
      'dirty': dirty,
      'syncedAt': syncedAt,
      'platformData': platformData,
    };
  }

  static Favorite fromJson(Map<String, Object?> json) {
    final rawPd = json['platformData'];
    final pd = <String, Object?>{};
    if (rawPd is Map) {
      rawPd.forEach((Object? k, Object? v) {
        if (k != null) pd[k.toString()] = v;
      });
    }
    return Favorite(
      key: (json['key'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      type: (json['type'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      coverImg: normalizeHttpsUrl((json['coverImg'] ?? '').toString()),
      author: (json['author'] ?? '').toString(),
      websiteUrl: (json['websiteUrl'] ?? '').toString(),
      duration: _asInt(json['duration']),
      trackCount: json['trackCount']?.toString(),
      createdAt: _asInt(json['createdAt']) ?? 0,
      updatedAt: _asInt(json['updatedAt']) ?? 0,
      deletedAt: _asInt(json['deletedAt']),
      dirty: json['dirty'] == true,
      syncedAt: _asInt(json['syncedAt']),
      platformData: pd,
    );
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}
