import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/media_item.dart';
import '../media_source.dart';
import 'bilibili_api.dart';
import 'live.dart';
import 'stream_picker.dart';

/// 哔哩哔哩视频点击后的决策结果：直接点播或进入多 P 内页。
class BiliRequestDecision {
  const BiliRequestDecision.direct(MediaItem this.directItem)
      : collection = null;

  const BiliRequestDecision.openCollection(MediaCollectionDetail this.collection)
      : directItem = null;

  final MediaItem? directItem;
  final MediaCollectionDetail? collection;

  bool get shouldOpenCollection => collection != null;
}

/// 哔哩哔哩数据源（视频、多 P、课程、直播，见 07-media-station.md 第 4.2 节）。
class BilibiliSource implements MediaSource {
  BilibiliSource({
    required this.api,
    int Function()? videoQnProvider,
    String Function()? streamFormatProvider,
    int Function()? liveQnProvider,
    int Function()? liveDurationSecProvider,
  })  : _videoQnProvider = videoQnProvider,
        _streamFormatProvider = streamFormatProvider,
        _liveQnProvider = liveQnProvider,
        _liveDurationSecProvider = liveDurationSecProvider;

  final BilibiliApi api;
  final int Function()? _videoQnProvider;
  final String Function()? _streamFormatProvider;
  final int Function()? _liveQnProvider;
  final int Function()? _liveDurationSecProvider;

  @override
  String get id => MediaSourceId.bilibili;

  int get _videoQn => _videoQnProvider != null ? _videoQnProvider() : 112;

  String get _streamFormat => _streamFormatProvider != null
      ? _streamFormatProvider()
      : BiliStreamFormat.dash;

  int get _liveQn => _liveQnProvider != null ? _liveQnProvider() : 10000;

  int get _liveDurationSec =>
      _liveDurationSecProvider != null ? _liveDurationSecProvider() : 43200;

  @override
  Future<MediaSearchPage> search(
    String keyword, {
    required String kind,
    int batch = 1,
  }) {
    final searchType = kind == MediaItemKind.live ? 'live_room' : 'video';
    return api.search(keyword.trim(), searchType: searchType, page: batch);
  }

  /// 点播决策（见 07-media-station.md 第 4.2.3 节）：
  /// 1. 直播或课程 → 直接点播；
  /// 2. 指定了分 P → 点播该 P，不存在抛“未找到分P: P<n>”；
  /// 3. 只有一 P → 直接点播；
  /// 4. 多 P → 进入内页。
  Future<BiliRequestDecision> decide(
    MediaItem item, {
    int? pageNumber,
  }) async {
    if (item.kind == MediaItemKind.live || item.isKetang) {
      return BiliRequestDecision.direct(item);
    }

    final view = await _fetchViewFor(item);
    if (view.pages.isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('无法确定有效的分集'));
    }

    final targetPage = pageNumber ?? item.pageNumber;
    if (targetPage != null) {
      BiliVideoPage? found;
      for (var i = 0; i < view.pages.length; i++) {
        if (view.pages[i].page == targetPage) {
          found = view.pages[i];
          break;
        }
      }
      if (found == null) {
        throw BilibiliApiException(
          MediaStationL10n.trf(
            '未找到分P: P{page}',
            <String, String>{'page': '$targetPage'},
          ),
        );
      }
      return BiliRequestDecision.direct(_buildPageItem(view, found));
    }

    if (view.pages.length == 1) {
      final only = view.pages.first;
      return BiliRequestDecision.direct(
        MediaItem(
          source: MediaSourceId.bilibili,
          kind: MediaItemKind.video,
          mediaId: view.item.mediaId,
          title: view.item.title,
          author: view.item.author,
          coverUrl: view.item.coverUrl,
          websiteUrl: view.item.websiteUrl,
          durationSec: only.durationSec > 0 ? only.durationSec : view.item.durationSec,
          pageCount: 1,
          pageNumber: 1,
          aid: view.aid,
          cid: only.cid,
          isVideo: true,
        ),
      );
    }

    return BiliRequestDecision.openCollection(_buildCollectionDetail(view));
  }

  @override
  Future<MediaCollectionDetail> drillDown(MediaItem item) async {
    if (item.kind == MediaItemKind.playlist && item.mediaId.startsWith('fav:')) {
      return api.favResources(item.mediaId.substring(4), fallbackItem: item);
    }
    final view = await _fetchViewFor(item);
    if (view.pages.isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('无法确定有效的分集'));
    }
    return _buildCollectionDetail(view);
  }

  Future<List<MediaItem>> fetchUserFavFolders({String? mid, String uname = ''}) async {
    var resolvedMid = (mid ?? '').trim();
    var resolvedUname = uname.trim();
    if (resolvedMid.isEmpty) {
      final nav = await api.nav();
      if (!nav.isLogin || nav.mid.isEmpty) throw const BilibiliApiException('请先登录哔哩哔哩账号后再拉取收藏夹');
      resolvedMid = nav.mid;
      if (resolvedUname.isEmpty) resolvedUname = nav.uname;
    }
    return api.favFolders(resolvedMid, uname: resolvedUname);
  }

  @override
  Future<MediaRequest> resolve(
    MediaItem item, {
    bool announce = true,
  }) async {
    if (item.kind == MediaItemKind.live) {
      return BilibiliLiveResolver.resolve(
        item,
        api: api,
        qn: _liveQn,
        liveDurationSec: _liveDurationSec,
        announce: announce,
      );
    }

    if (item.isKetang) {
      return _resolveKetang(item, announce: announce);
    }

    return _resolveVideo(item, announce: announce);
  }

  Future<MediaRequest> _resolveKetang(
    MediaItem item, {
    required bool announce,
  }) async {
    final seasonId = item.seasonId ?? int.tryParse(item.mediaId) ?? 0;
    if (seasonId <= 0) {
      throw BilibiliApiException(MediaStationL10n.t('无法确定有效的分集'));
    }
    final eps = await api.pugvEpList(seasonId);
    if (eps.isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('无法确定有效的分集'));
    }
    final ep = eps.first;
    final playData = await api.pugvPlayUrl(
      aid: ep.aid,
      epId: ep.epId,
      cid: ep.cid,
      qn: _videoQn,
    );
    final picked = await BilibiliStreamPicker.pick(
      playData,
      qn: _videoQn,
      net: api.net,
      headers: api.buildHeaders(),
    );
    final dur = picked.durationSec > 0
        ? picked.durationSec
        : (ep.durationSec > 0 ? ep.durationSec.toDouble() : (item.durationSec ?? 0).toDouble());
    return MediaRequest(
      url: picked.url,
      title: ep.title.isNotEmpty ? ep.title : item.title,
      artist: item.author,
      coverUrl: ep.coverUrl.isNotEmpty ? ep.coverUrl : item.coverUrl,
      durationSec: dur,
      originUrl: item.websiteUrl,
      platform: MediaPlatform.bilibili,
      isVideo: true,
      bitRate: picked.quality,
      announce: announce,
    );
  }

  Future<MediaRequest> _resolveVideo(
    MediaItem item, {
    required bool announce,
  }) async {
    var bvid = _extractBvid(item.mediaId);
    var aid = item.aid ?? _extractAid(item.mediaId);
    var cid = item.cid ?? 0;
    var title = item.title;
    var author = item.author;
    var cover = item.coverUrl;
    var durationSec = item.durationSec ?? 0;
    var originUrl = item.websiteUrl;

    if (cid <= 0) {
      final view = await _fetchViewFor(item);
      bvid = view.bvid.isNotEmpty ? view.bvid : bvid;
      aid = view.aid > 0 ? view.aid : aid;
      if (title.isEmpty) title = view.item.title;
      if (author.isEmpty) author = view.item.author;
      if (cover.isEmpty) cover = view.item.coverUrl;
      if (originUrl.isEmpty) originUrl = view.item.websiteUrl;

      if (item.pageNumber != null && view.pages.isNotEmpty) {
        BiliVideoPage? matched;
        for (var i = 0; i < view.pages.length; i++) {
          if (view.pages[i].page == item.pageNumber) {
            matched = view.pages[i];
            break;
          }
        }
        if (matched == null) {
          throw BilibiliApiException(
            MediaStationL10n.trf(
              '未找到分P: P{page}',
              <String, String>{'page': '${item.pageNumber}'},
            ),
          );
        }
        cid = matched.cid;
        if (durationSec <= 0) durationSec = matched.durationSec;
      } else {
        cid = view.cid;
        if (durationSec <= 0) durationSec = view.item.durationSec ?? 0;
      }
    }

    if (cid <= 0) {
      throw BilibiliApiException(MediaStationL10n.t('无法确定有效的分集'));
    }

    final qn = _videoQn;
    final fnval = BilibiliStreamPicker.fnvalFor(_streamFormat, qn);
    final playData = await api.playUrl(
      bvid: bvid,
      aid: aid,
      cid: cid,
      qn: qn,
      fnval: fnval,
    );
    final picked = await BilibiliStreamPicker.pick(
      playData,
      qn: qn,
      net: api.net,
      headers: api.buildHeaders(),
    );

    if (picked.url.isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('获取播放地址失败'));
    }

    final finalDur =
        picked.durationSec > 0 ? picked.durationSec : durationSec.toDouble();
    final pageSuffix =
        item.pageNumber != null && item.pageNumber! > 1 ? '?p=${item.pageNumber}' : '';
    final resolvedOrigin = originUrl.isNotEmpty
        ? originUrl
        : (bvid != null && bvid.isNotEmpty
            ? 'https://www.bilibili.com/video/$bvid$pageSuffix'
            : 'https://www.bilibili.com/video/av$aid$pageSuffix');

    return MediaRequest(
      url: picked.url,
      title: title,
      artist: author,
      coverUrl: cover,
      durationSec: finalDur,
      originUrl: resolvedOrigin,
      platform: MediaPlatform.bilibili,
      isVideo: true,
      bitRate: picked.quality,
      announce: announce,
    );
  }

  Future<BiliVideoView> _fetchViewFor(MediaItem item) {
    final bvid = _extractBvid(item.mediaId);
    final aid = item.aid ?? _extractAid(item.mediaId);
    return api.videoView(bvid: bvid, aid: aid);
  }

  static MediaCollectionDetail _buildCollectionDetail(BiliVideoView view) {
    final tracks = <MediaItem>[];
    for (var i = 0; i < view.pages.length; i++) {
      tracks.add(_buildPageItem(view, view.pages[i]));
    }
    return MediaCollectionDetail(
      item: view.item,
      tracks: tracks,
    );
  }

  static MediaItem _buildPageItem(BiliVideoView view, BiliVideoPage page) {
    final label = page.part.trim().isEmpty
        ? 'P${page.page}'
        : 'P${page.page} ${page.part.trim()}';
    final baseUrl = view.item.websiteUrl;
    final pageUrl = baseUrl.contains('?')
        ? baseUrl
        : '$baseUrl?p=${page.page}';
    return MediaItem(
      source: MediaSourceId.bilibili,
      kind: MediaItemKind.video,
      mediaId: view.item.mediaId,
      title: label,
      subtitle: view.item.title,
      author: view.item.author,
      coverUrl: view.item.coverUrl,
      websiteUrl: pageUrl,
      durationSec: page.durationSec,
      pageCount: view.pages.length,
      pageNumber: page.page,
      aid: view.aid,
      cid: page.cid,
      isVideo: true,
    );
  }

  static String? _extractBvid(String mediaId) {
    final trimmed = mediaId.trim();
    if (trimmed.toLowerCase().startsWith('bv')) return trimmed;
    return null;
  }

  static int? _extractAid(String mediaId) {
    final lower = mediaId.trim().toLowerCase();
    if (lower.startsWith('av')) {
      return int.tryParse(lower.substring(2));
    }
    return int.tryParse(lower);
  }
}
