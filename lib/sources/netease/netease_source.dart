import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/media_item.dart';
import '../media_source.dart';
import 'lyric_merge.dart';
import 'netease_api.dart';

/// 无版权歌曲异常（单曲点播给出提示，批量点播计入跳过数）。
class NoCopyrightTrackException implements Exception {
  const NoCopyrightTrackException(this.title);

  final String title;

  @override
  String toString() => MediaStationL10n.trf(
        '《{title}》暂无版权，已跳过',
        <String, String>{'title': title},
      );
}

/// 网易云音乐数据源（搜索、歌单/专辑展开、单曲与 MV 点播组装）。
class NeteaseSource implements MediaSource {
  NeteaseSource({
    required this.api,
    String Function()? lyricOptionProvider,
  }) : _lyricOptionProvider = lyricOptionProvider;

  static const String streamBaseUrl =
      'https://1309510434-1fsutl4dzp.ap-hongkong.tencentscf.com/musicstreamlink/';

  final NeteaseApi api;
  final String Function()? _lyricOptionProvider;

  static final RegExp _idShortcutRegex = RegExp(r'id=(\d+)');

  @override
  String get id => MediaSourceId.netease;

  /// 组装网易云单曲播放地址（交由房间各端播放器拉取，客户端自身不请求此地址）。
  static String buildSongStreamUrl(String songId, {int? fee}) {
    final safeVip = (fee != null && fee >= 0) ? fee : 0;
    return '$streamBaseUrl?platform=netease&id=$songId&quality=320&vip=$safeVip#.mp3';
  }

  /// 过滤无版权曲目并返回保留列表与跳过数量。
  static List<MediaItem> filterPlayableTracks(
    List<MediaItem> tracks, {
    void Function(int skippedCount)? onSkipped,
  }) {
    final kept = <MediaItem>[];
    var skipped = 0;
    for (var i = 0; i < tracks.length; i++) {
      if (tracks[i].noCopyright) {
        skipped++;
      } else {
        kept.add(tracks[i]);
      }
    }
    if (skipped > 0 && onSkipped != null) {
      onSkipped(skipped);
    }
    return kept;
  }

  @override
  Future<MediaSearchPage> search(
    String keyword, {
    required String kind,
    int batch = 1,
  }) async {
    final trimmed = keyword.trim();
    final idMatch = _idShortcutRegex.firstMatch(trimmed);
    if (idMatch != null) {
      final targetId = idMatch.group(1)!;
      return _searchByDirectId(targetId, kind: kind);
    }

    int type = NeteaseApi.typeSong;
    if (kind == MediaItemKind.album) {
      type = NeteaseApi.typeAlbum;
    } else if (kind == MediaItemKind.playlist) {
      type = NeteaseApi.typePlaylist;
    } else if (kind == MediaItemKind.mv) {
      type = NeteaseApi.typeMv;
    }
    return api.search(trimmed, type: type, batch: batch);
  }

  Future<MediaSearchPage> _searchByDirectId(
    String targetId, {
    required String kind,
  }) async {
    if (kind == MediaItemKind.playlist) {
      final detail = await api.playlistDetail(targetId);
      return MediaSearchPage(
        items: <MediaItem>[detail.item],
        totalCount: 1,
        batch: 1,
        hasMore: false,
      );
    }
    if (kind == MediaItemKind.album) {
      final detail = await api.albumDetail(targetId);
      return MediaSearchPage(
        items: <MediaItem>[detail.item],
        totalCount: 1,
        batch: 1,
        hasMore: false,
      );
    }
    if (kind == MediaItemKind.mv) {
      final mv = await api.mvDetail(targetId);
      return MediaSearchPage(
        items: <MediaItem>[
          MediaItem(
            source: MediaSourceId.netease,
            kind: MediaItemKind.mv,
            mediaId: mv.id,
            title: mv.title,
            author: mv.author,
            coverUrl: mv.coverUrl,
            websiteUrl: 'https://music.163.com/#/mv?id=${mv.id}',
            durationSec: mv.durationSec,
            isVideo: true,
          ),
        ],
        totalCount: 1,
        batch: 1,
        hasMore: false,
      );
    }
    final songs = await api.songDetails(<String>[targetId]);
    return MediaSearchPage(
      items: songs,
      totalCount: songs.length,
      batch: 1,
      hasMore: false,
    );
  }

  @override
  Future<MediaCollectionDetail> drillDown(MediaItem item) {
    if (item.kind == MediaItemKind.album) {
      return api.albumDetail(item.mediaId);
    }
    return api.playlistDetail(item.mediaId);
  }

  /// 分批懒加载歌单尚未取到详情的曲目（每批最多 100 首）。
  Future<List<MediaItem>> loadTracksByIds(List<String> ids) {
    return api.songDetails(ids);
  }

  Future<List<MediaItem>> fetchUserPlaylists(String uid) {
    return api.userPlaylists(uid);
  }

  @override
  Future<MediaRequest> resolve(
    MediaItem item, {
    bool announce = true,
    void Function()? onLinkReady,
  }) async {
    if (item.kind == MediaItemKind.mv) {
      return _resolveMv(item, announce: announce);
    }
    return _resolveSong(item, announce: announce, onLinkReady: onLinkReady);
  }

  Future<MediaRequest> _resolveSong(
    MediaItem item, {
    required bool announce,
    void Function()? onLinkReady,
  }) async {
    var effective = item;
    if (effective.noCopyright) {
      throw NoCopyrightTrackException(effective.title);
    }
    if (effective.durationSec == null || effective.durationSec! <= 0) {
      final details = await api.songDetails(<String>[effective.mediaId]);
      if (details.isNotEmpty) {
        effective = details.first;
      }
    }
    if (effective.noCopyright) {
      throw NoCopyrightTrackException(effective.title);
    }

    final url = buildSongStreamUrl(effective.mediaId, fee: effective.fee);
    if (onLinkReady != null) onLinkReady();
    final option = _lyricOptionProvider != null
        ? _lyricOptionProvider()
        : LyricOption.both;
    String? mergedLyrics;
    if (option != LyricOption.off) {
      try {
        final pending = api.lyric(effective.mediaId);
        final lrc = onLinkReady == null
            ? await pending
            : await pending.timeout(const Duration(seconds: 2));
        mergedLyrics = NeteaseLyricMerge.merge(
          option: option,
          original: lrc.original,
          translated: lrc.translated,
        );
      } catch (_) {
        // 歌词拉取失败不阻塞点播
      }
    }

    final origin = effective.websiteUrl.isNotEmpty
        ? effective.websiteUrl
        : 'https://music.163.com/#/song?id=${effective.mediaId}';

    return MediaRequest(
      url: url,
      title: effective.title,
      artist: effective.author,
      coverUrl: effective.coverUrl,
      durationSec: (effective.durationSec ?? 0).toDouble(),
      originUrl: origin,
      platform: MediaPlatform.netease,
      isVideo: false,
      lyrics: mergedLyrics,
      bitRate: 320,
      announce: announce,
    );
  }

  Future<MediaRequest> _resolveMv(
    MediaItem item, {
    required bool announce,
  }) async {
    final playUrl = await api.mvUrl(item.mediaId);
    var title = item.title;
    var author = item.author;
    var cover = item.coverUrl;
    var durationSec = item.durationSec ?? 0;

    if (durationSec <= 0 || title.isEmpty) {
      final detail = await api.mvDetail(item.mediaId);
      if (durationSec <= 0) durationSec = detail.durationSec;
      if (title.isEmpty) title = detail.title;
      if (author.isEmpty) author = detail.author;
      if (cover.isEmpty) cover = detail.coverUrl;
    }

    final origin = item.websiteUrl.isNotEmpty
        ? item.websiteUrl
        : 'https://music.163.com/#/mv?id=${item.mediaId}';

    return MediaRequest(
      url: playUrl,
      title: title,
      artist: author,
      coverUrl: cover,
      durationSec: durationSec.toDouble(),
      originUrl: origin,
      platform: MediaPlatform.neteaseMv,
      isVideo: true,
      bitRate: 1080,
      announce: announce,
    );
  }
}
