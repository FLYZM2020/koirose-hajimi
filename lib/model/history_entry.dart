import 'media_item.dart';

/// 单条点播历史记录（见 07-media-station.md 第 5.8 节）。
class HistoryEntry {
  const HistoryEntry({
    required this.key,
    required this.source,
    required this.kind,
    required this.mediaId,
    required this.title,
    required this.artist,
    required this.cover,
    required this.link,
    required this.duration,
    required this.at,
  });

  final String key;
  final String source;
  final String kind;
  final String mediaId;
  final String title;
  final String artist;
  final String cover;
  final String link;
  final int duration;
  final int at;

  MediaItem toMediaItem() {
    final isVideo = kind == MediaItemKind.video ||
        kind == MediaItemKind.mv ||
        kind == MediaItemKind.live;
    return MediaItem(
      source: source,
      kind: kind,
      mediaId: mediaId,
      title: title,
      author: artist,
      coverUrl: cover,
      websiteUrl: link,
      durationSec: duration > 0 ? duration : null,
      isVideo: isVideo,
      directUrl: source == MediaSourceId.direct ? link : null,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'key': key,
      'source': source,
      'kind': kind,
      'mediaId': mediaId,
      'title': title,
      'artist': artist,
      'cover': cover,
      'link': link,
      'duration': duration,
      'at': at,
    };
  }

  static HistoryEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = (raw['key'] ?? '').toString();
    final title = (raw['title'] ?? '').toString();
    if (key.isEmpty || title.isEmpty) return null;
    return HistoryEntry(
      key: key,
      source: (raw['source'] ?? '').toString(),
      kind: (raw['kind'] ?? '').toString(),
      mediaId: (raw['mediaId'] ?? '').toString(),
      title: title,
      artist: (raw['artist'] ?? '').toString(),
      cover: (raw['cover'] ?? '').toString(),
      link: (raw['link'] ?? '').toString(),
      duration: _asInt(raw['duration']),
      at: _asInt(raw['at']),
    );
  }

  static int _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw) ?? 0;
    return 0;
  }
}
