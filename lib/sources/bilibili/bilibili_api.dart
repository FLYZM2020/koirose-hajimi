import 'dart:convert';

import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/media_item.dart';
import 'wbi.dart';

/// 哔哩哔哩接口异常。
class BilibiliApiException implements Exception {
  const BilibiliApiException(
    this.message, {
    this.code,
    this.isRiskControl = false,
  });

  final String message;
  final int? code;
  final bool isRiskControl;

  @override
  String toString() => message;
}

/// 视频单个分 P 信息。
class BiliVideoPage {
  const BiliVideoPage({
    required this.page,
    required this.cid,
    required this.part,
    required this.durationSec,
  });

  final int page;
  final int cid;
  final String part;
  final int durationSec;
}

/// 视频详情（`/x/web-interface/view`）。
class BiliVideoView {
  const BiliVideoView({
    required this.item,
    required this.bvid,
    required this.aid,
    required this.cid,
    required this.pages,
  });

  final MediaItem item;
  final String bvid;
  final int aid;
  final int cid;
  final List<BiliVideoPage> pages;
}

/// DASH 流条目。
class BiliDashTrack {
  const BiliDashTrack({
    required this.id,
    required this.codecid,
    required this.baseUrl,
  });

  final int id;
  final int codecid;
  final String baseUrl;
}

/// 播放地址响应（`/x/player/wbi/playurl` 或课程 `pugv`）。
class BiliPlayUrlData {
  const BiliPlayUrlData({
    required this.quality,
    required this.timelengthMs,
    this.durlUrls = const <String>[],
    this.dashVideos = const <BiliDashTrack>[],
    this.dashAudios = const <BiliDashTrack>[],
  });

  final int quality;
  final int timelengthMs;
  final List<String> durlUrls;
  final List<BiliDashTrack> dashVideos;
  final List<BiliDashTrack> dashAudios;
}

/// 课程单集条目（`/pugv/view/web/ep/list`）。
class BiliPugvEpisode {
  const BiliPugvEpisode({
    required this.epId,
    required this.aid,
    required this.cid,
    required this.title,
    required this.coverUrl,
    required this.durationSec,
  });

  final int epId;
  final int aid;
  final int cid;
  final String title;
  final String coverUrl;
  final int durationSec;
}

/// 导航接口信息（`/x/web-interface/nav`）。
class BiliNavInfo {
  const BiliNavInfo({
    required this.isLogin,
    this.mid = '',
    this.uname = '',
    this.face = '',
    this.imgUrl = '',
    this.subUrl = '',
  });

  final bool isLogin;
  final String mid;
  final String uname;
  final String face;
  final String imgUrl;
  final String subUrl;
}

/// 设备指纹信息（`/x/frontend/finger/spi`）。
class BiliSpiInfo {
  const BiliSpiInfo({
    required this.b3,
    required this.b4,
  });

  final String b3;
  final String b4;
}

/// 哔哩哔哩直连接口客户端（见 07-media-station.md 第 4.2 节）。
class BilibiliApi {
  BilibiliApi({
    required this.net,
    required CryptoHost crypto,
    String? Function()? cookieProvider,
    DateTime Function()? clock,
  }) : _cookieProvider = cookieProvider {
    wbi = WbiSigner(
      crypto: crypto,
      fetchKeys: _fetchWbiKeys,
      clock: clock,
    );
  }

  static const String referer = 'https://www.bilibili.com';
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/117.0.0.0 Safari/537.36';

  static final RegExp _htmlTagRegex = RegExp(r'<[^>]*>');

  final NetHost net;
  final String? Function()? _cookieProvider;
  late final WbiSigner wbi;

  /// 构建哔哩哔哩公共请求头（含当前可用 Cookie）。
  Map<String, String> buildHeaders({Map<String, String>? extra}) {
    final headers = <String, String>{
      'Referer': referer,
      'User-Agent': userAgent,
    };
    final cookie = _cookieProvider != null ? _cookieProvider() : null;
    if (cookie != null && cookie.trim().isNotEmpty) {
      headers['Cookie'] = cookie.trim();
    }
    if (extra != null) {
      extra.forEach((String k, String v) {
        headers[k] = v;
      });
    }
    return headers;
  }

  /// 清理搜索结果标题里的 HTML 高亮标签与常见实体。
  static String stripHtmlTags(String input) {
    return input
        .replaceAll(_htmlTagRegex, '')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .trim();
  }

  /// 解析 `mm:ss` 或 `h:mm:ss` 格式时长为秒数。
  static int parseDurationText(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 0;
    final parts = trimmed.split(':');
    if (parts.length == 2) {
      final m = int.tryParse(parts[0]) ?? 0;
      final s = int.tryParse(parts[1]) ?? 0;
      return m * 60 + s;
    }
    if (parts.length == 3) {
      final h = int.tryParse(parts[0]) ?? 0;
      final m = int.tryParse(parts[1]) ?? 0;
      final s = int.tryParse(parts[2]) ?? 0;
      return h * 3600 + m * 60 + s;
    }
    return int.tryParse(trimmed) ?? 0;
  }

  /// 搜索视频（每页 50 条）或直播间（每页 10 条）。
  Future<MediaSearchPage> search(
    String keyword, {
    required String searchType,
    int page = 1,
    int? pageSize,
  }) async {
    final safePage = page < 1 ? 1 : page;
    final size = pageSize ?? (searchType == 'live_room' ? 10 : 50);
    final query = await wbi.buildSignedQuery(<String, String>{
      'search_type': searchType,
      'keyword': keyword,
      'page': '$safePage',
      'page_size': '$size',
    });
    final uri = Uri.parse(
      'https://api.bilibili.com/x/web-interface/wbi/search/type?$query',
    );
    final data = await _getDataMap(uri, checkVoucher: true);

    final numPages = _asInt(data['numPages']) ?? 1;
    final numResults = _asInt(data['numResults']) ?? 0;

    if (searchType == 'live_room') {
      final rawList = _extractLiveSearchList(data['result']);
      final items = <MediaItem>[];
      for (var i = 0; i < rawList.length; i++) {
        final m = _asMap(rawList[i]);
        if (m == null) continue;
        final roomId = (m['roomid'] ?? m['room_id'] ?? '').toString();
        if (roomId.isEmpty) continue;
        final cover = normalizeHttpsUrl(
          (m['cover'] ?? m['user_cover'] ?? m['uface'] ?? '').toString(),
        );
        items.add(
          MediaItem(
            source: MediaSourceId.bilibili,
            kind: MediaItemKind.live,
            mediaId: roomId,
            title: stripHtmlTags((m['title'] ?? '').toString()),
            author: stripHtmlTags((m['uname'] ?? '').toString()),
            coverUrl: cover,
            websiteUrl: 'https://live.bilibili.com/$roomId',
            isVideo: true,
          ),
        );
      }
      return MediaSearchPage(
        items: items,
        totalCount: numResults > 0 ? numResults : items.length,
        batch: safePage,
        hasMore: safePage < numPages && items.isNotEmpty,
      );
    }

    // 视频搜索
    final rawList = _asList(data['result']);
    final items = <MediaItem>[];
    for (var i = 0; i < rawList.length; i++) {
      final m = _asMap(rawList[i]);
      if (m == null) continue;
      final bvid = (m['bvid'] ?? '').toString().trim();
      final aid = _asInt(m['aid']) ?? _asInt(m['id']);
      final mediaId = bvid.isNotEmpty ? bvid : (aid != null ? 'av$aid' : '');
      if (mediaId.isEmpty) continue;
      final itemType = (m['type'] ?? '').toString();
      final isKetang = itemType == 'ketang';
      final rawUrl = (m['arcurl'] ?? '').toString().trim();
      final website = rawUrl.isNotEmpty
          ? normalizeHttpsUrl(rawUrl)
          : (bvid.isNotEmpty
              ? 'https://www.bilibili.com/video/$bvid'
              : 'https://www.bilibili.com/video/av$aid');
      final seasonId = isKetang ? (_asInt(m['season_id']) ?? _asInt(m['id'])) : null;
      items.add(
        MediaItem(
          source: MediaSourceId.bilibili,
          kind: MediaItemKind.video,
          mediaId: mediaId,
          title: stripHtmlTags((m['title'] ?? '').toString()),
          author: stripHtmlTags((m['author'] ?? '').toString()),
          coverUrl: normalizeHttpsUrl((m['pic'] ?? '').toString()),
          websiteUrl: website,
          durationSec: parseDurationText((m['duration'] ?? '').toString()),
          aid: aid,
          seasonId: seasonId,
          isKetang: isKetang,
          isVideo: true,
        ),
      );
    }
    return MediaSearchPage(
      items: items,
      totalCount: numResults > 0 ? numResults : items.length,
      batch: safePage,
      hasMore: safePage < numPages && items.isNotEmpty,
    );
  }

  /// 首页推荐（WBI 签名）。
  Future<List<MediaItem>> feedRcmd({int freshIdx = 1}) async {
    final query = await wbi.buildSignedQuery(<String, String>{
      'fresh_type': '3',
      'version': '1',
      'ps': '10',
      'fresh_idx': '$freshIdx',
      'fresh_idx_1h': '$freshIdx',
      'brush': '0',
    });
    final uri = Uri.parse(
      'https://api.bilibili.com/x/web-interface/wbi/index/top/feed/rcmd?$query',
    );
    final data = await _getDataMap(uri, checkVoucher: true);
    final raw = _asList(data['item']);
    final items = <MediaItem>[];
    for (var i = 0; i < raw.length; i++) {
      final m = _asMap(raw[i]);
      if (m == null) continue;
      final bvid = (m['bvid'] ?? '').toString().trim();
      final aid = _asInt(m['id']);
      final mediaId = bvid.isNotEmpty ? bvid : (aid != null ? 'av$aid' : '');
      if (mediaId.isEmpty) continue;
      final owner = _asMap(m['owner']);
      items.add(
        MediaItem(
          source: MediaSourceId.bilibili,
          kind: MediaItemKind.video,
          mediaId: mediaId,
          title: stripHtmlTags((m['title'] ?? '').toString()),
          author: (owner?['name'] ?? '').toString(),
          coverUrl: normalizeHttpsUrl((m['pic'] ?? '').toString()),
          websiteUrl: bvid.isNotEmpty
              ? 'https://www.bilibili.com/video/$bvid'
              : 'https://www.bilibili.com/video/av$aid',
          durationSec: _asInt(m['duration']),
          aid: aid,
          cid: _asInt(m['cid']),
          isVideo: true,
        ),
      );
    }
    return items;
  }

  /// 视频详情与分 P 列表（`/x/web-interface/view`）。
  Future<BiliVideoView> videoView({String? bvid, int? aid}) async {
    final query = bvid != null && bvid.isNotEmpty
        ? 'bvid=${Uri.encodeQueryComponent(bvid)}'
        : 'aid=$aid';
    final uri = Uri.parse(
      'https://api.bilibili.com/x/web-interface/view?$query',
    );
    final data = await _getDataMap(uri);

    final resolvedBvid = (data['bvid'] ?? bvid ?? '').toString();
    final resolvedAid = _asInt(data['aid']) ?? aid ?? 0;
    final resolvedCid = _asInt(data['cid']) ?? 0;
    final owner = _asMap(data['owner']);
    final rawPages = _asList(data['pages']);
    final pages = <BiliVideoPage>[];
    for (var i = 0; i < rawPages.length; i++) {
      final pMap = _asMap(rawPages[i]);
      if (pMap == null) continue;
      pages.add(
        BiliVideoPage(
          page: _asInt(pMap['page']) ?? (i + 1),
          cid: _asInt(pMap['cid']) ?? resolvedCid,
          part: (pMap['part'] ?? '').toString(),
          durationSec: _asInt(pMap['duration']) ?? 0,
        ),
      );
    }

    final mediaId = resolvedBvid.isNotEmpty ? resolvedBvid : 'av$resolvedAid';
    final item = MediaItem(
      source: MediaSourceId.bilibili,
      kind: MediaItemKind.video,
      mediaId: mediaId,
      title: (data['title'] ?? '').toString(),
      author: (owner?['name'] ?? '').toString(),
      coverUrl: normalizeHttpsUrl((data['pic'] ?? '').toString()),
      websiteUrl: resolvedBvid.isNotEmpty
          ? 'https://www.bilibili.com/video/$resolvedBvid'
          : 'https://www.bilibili.com/video/av$resolvedAid',
      durationSec: _asInt(data['duration']),
      pageCount: pages.isEmpty ? 1 : pages.length,
      aid: resolvedAid,
      cid: resolvedCid,
      isVideo: true,
    );

    return BiliVideoView(
      item: item,
      bvid: resolvedBvid,
      aid: resolvedAid,
      cid: resolvedCid,
      pages: pages,
    );
  }

  /// 获取视频播放地址（WBI 签名）。
  Future<BiliPlayUrlData> playUrl({
    String? bvid,
    int? aid,
    required int cid,
    required int qn,
    required int fnval,
  }) async {
    final params = <String, String>{
      'cid': '$cid',
      'qn': '$qn',
      'high_quality': '1',
      'platform': 'html5',
      'fnver': '0',
      'fourk': '1',
      'fnval': '$fnval',
    };
    if (bvid != null && bvid.isNotEmpty) {
      params['bvid'] = bvid;
    } else if (aid != null && aid > 0) {
      params['avid'] = '$aid';
    }

    final query = await wbi.buildSignedQuery(params);
    final uri = Uri.parse(
      'https://api.bilibili.com/x/player/wbi/playurl?$query',
    );
    final data = await _getDataMap(uri);
    return _parsePlayUrlData(data);
  }

  /// 课程分集列表（`/pugv/view/web/ep/list`）。
  Future<List<BiliPugvEpisode>> pugvEpList(
    int seasonId, {
    int pn = 1,
    int ps = 1000,
  }) async {
    final uri = Uri.parse(
      'https://api.bilibili.com/pugv/view/web/ep/list?season_id=$seasonId&ps=$ps&pn=$pn',
    );
    final data = await _getDataMap(uri);
    final raw = _asList(data['items']);
    final out = <BiliPugvEpisode>[];
    for (var i = 0; i < raw.length; i++) {
      final m = _asMap(raw[i]);
      if (m == null) continue;
      out.add(
        BiliPugvEpisode(
          epId: _asInt(m['id']) ?? 0,
          aid: _asInt(m['aid']) ?? 0,
          cid: _asInt(m['cid']) ?? 0,
          title: (m['title'] ?? '').toString(),
          coverUrl: normalizeHttpsUrl((m['cover'] ?? '').toString()),
          durationSec: _asInt(m['duration']) ?? 0,
        ),
      );
    }
    return out;
  }

  /// 课程播放地址（`/pugv/player/web/playurl`）。
  Future<BiliPlayUrlData> pugvPlayUrl({
    required int aid,
    required int epId,
    required int cid,
    required int qn,
  }) async {
    final uri = Uri.parse(
      'https://api.bilibili.com/pugv/player/web/playurl?aid=$aid&ep_id=$epId&cid=$cid&qn=$qn&fnval=16&fourk=1',
    );
    final data = await _getDataMap(uri);
    return _parsePlayUrlData(data);
  }

  /// 直播间播放信息 v2（`getRoomPlayInfo`）。
  Future<Map<String, Object?>> liveRoomPlayInfo(
    int roomId, {
    int qn = 10000,
  }) {
    final uri = Uri.parse(
      'https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo'
      '?room_id=$roomId&protocol=0,1&format=0,1,2&codec=0&qn=$qn'
      '&platform=web&ptype=8&dolby=5&panorama=1',
    );
    return _getDataMap(uri);
  }

  /// 直播间后备播放地址 v1（`Room/playUrl`）。
  Future<Map<String, Object?>> livePlayUrlFallback(
    int roomId, {
    int quality = 4,
  }) {
    final uri = Uri.parse(
      'https://api.live.bilibili.com/room/v1/Room/playUrl'
      '?cid=$roomId&platform=web&quality=$quality',
    );
    return _getDataMap(uri);
  }

  /// 导航信息（用于登录状态、昵称与 WBI 密钥）。
  Future<BiliNavInfo> nav() async {
    final uri = Uri.parse('https://api.bilibili.com/x/web-interface/nav');
    final resp = await net.get(uri, headers: buildHeaders());
    final root = _decodeJsonMap(resp);
    final data = _asMap(root['data']) ?? const <String, Object?>{};
    final wbiImg = _asMap(data['wbi_img']);
    return BiliNavInfo(
      isLogin: data['isLogin'] == true,
      mid: (data['mid'] ?? '').toString().trim(),
      uname: (data['uname'] ?? '').toString(),
      face: normalizeHttpsUrl((data['face'] ?? '').toString()),
      imgUrl: (wbiImg?['img_url'] ?? '').toString(),
      subUrl: (wbiImg?['sub_url'] ?? '').toString(),
    );
  }

  /// 获取匿名设备标识 `buvid3` / `buvid4`。
  Future<BiliSpiInfo> spi() async {
    final uri = Uri.parse('https://api.bilibili.com/x/frontend/finger/spi');
    final data = await _getDataMap(uri);
    return BiliSpiInfo(
      b3: (data['b_3'] ?? '').toString(),
      b4: (data['b_4'] ?? '').toString(),
    );
  }

  Future<List<MediaItem>> favFolders(String upMid, {String uname = ''}) async {
    final uri = Uri.https('api.bilibili.com', '/x/v3/fav/folder/created/list-all', <String, String>{'up_mid': upMid.trim()});
    final data = await _getDataMap(uri);
    final raw = _asList(data['list']);
    final items = <MediaItem>[];
    for (var i = 0; i < raw.length; i++) {
      final m = _asMap(raw[i]);
      if (m == null) continue;
      final id = (m['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      items.add(MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.playlist,
        mediaId: 'fav:$id',
        title: (m['title'] ?? '默认收藏夹').toString(),
        author: uname.isNotEmpty ? uname : 'UID $upMid',
        coverUrl: normalizeHttpsUrl((m['cover'] ?? '').toString()),
        websiteUrl: 'https://space.bilibili.com/$upMid/favlist?fid=$id',
        trackCount: _asInt(m['media_count']) ?? 0,
      ));
    }
    return items;
  }

  Future<MediaCollectionDetail> favResources(String folderId, {MediaItem? fallbackItem}) async {
    final tracks = <MediaItem>[];
    MediaItem? resolvedItem = fallbackItem;
    for (var pn = 1; pn <= 5; pn++) {
      final uri = Uri.https('api.bilibili.com', '/x/v3/fav/resource/list', <String, String>{
        'media_id': folderId, 'pn': '$pn', 'ps': '20', 'platform': 'web',
      });
      final data = await _getDataMap(uri);
      if (pn == 1) {
        final info = _asMap(data['info']);
        if (info != null) {
          final upper = _asMap(info['upper']);
          final cover = normalizeHttpsUrl((info['cover'] ?? '').toString());
          resolvedItem = MediaItem(
            source: MediaSourceId.bilibili,
            kind: MediaItemKind.playlist,
            mediaId: 'fav:$folderId',
            title: (info['title'] ?? fallbackItem?.title ?? '收藏夹').toString(),
            author: (upper?['name'] ?? fallbackItem?.author ?? '').toString(),
            coverUrl: cover.isNotEmpty ? cover : (fallbackItem?.coverUrl ?? ''),
            websiteUrl: fallbackItem?.websiteUrl ?? 'https://www.bilibili.com/medialist/detail/ml$folderId',
            trackCount: _asInt(info['media_count']) ?? fallbackItem?.trackCount,
          );
        }
      }
      final medias = _asList(data['medias']);
      for (var i = 0; i < medias.length; i++) {
        final m = _asMap(medias[i]);
        if (m == null) continue;
        final attr = _asInt(m['attr']) ?? 0;
        final title = (m['title'] ?? '').toString().trim();
        if (attr == 9 || title == '已失效视频' || title.isEmpty) continue;
        final bvid = (m['bvid'] ?? m['bv_id'] ?? '').toString().trim();
        final aid = _asInt(m['id']);
        final mediaId = bvid.isNotEmpty ? bvid : (aid != null ? 'av$aid' : '');
        if (mediaId.isEmpty) continue;
        final upper = _asMap(m['upper']);
        tracks.add(MediaItem(
          source: MediaSourceId.bilibili,
          kind: MediaItemKind.video,
          mediaId: mediaId,
          title: title,
          author: (upper?['name'] ?? '').toString(),
          coverUrl: normalizeHttpsUrl((m['cover'] ?? '').toString()),
          websiteUrl: bvid.isNotEmpty ? 'https://www.bilibili.com/video/$bvid' : 'https://www.bilibili.com/video/av$aid',
          durationSec: _asInt(m['duration']),
          aid: aid,
          isVideo: true,
        ));
      }
      if (data['has_more'] != true || medias.isEmpty) break;
    }
    final header = resolvedItem ?? MediaItem(
      source: MediaSourceId.bilibili, kind: MediaItemKind.playlist, mediaId: 'fav:$folderId',
      title: '哔哩哔哩收藏夹', author: '', coverUrl: '',
      websiteUrl: 'https://www.bilibili.com/medialist/detail/ml$folderId', trackCount: tracks.length,
    );
    return MediaCollectionDetail(item: header, tracks: tracks);
  }

  Future<WbiKeys?> _fetchWbiKeys() async {
    final info = await nav();
    final imgKey = WbiSigner.extractKeyFromUrl(info.imgUrl);
    final subKey = WbiSigner.extractKeyFromUrl(info.subUrl);
    if (imgKey.isEmpty || subKey.isEmpty) return null;
    return WbiKeys(imgKey: imgKey, subKey: subKey);
  }

  Future<Map<String, Object?>> _getDataMap(
    Uri uri, {
    bool checkVoucher = false,
  }) async {
    final resp = await net.get(uri, headers: buildHeaders());
    if (resp.status < 200 || resp.status >= 300) {
      throw BilibiliApiException(
        MediaStationL10n.trf(
          '哔哩哔哩请求失败（HTTP {status}）',
          <String, String>{'status': '${resp.status}'},
        ),
        code: resp.status,
      );
    }
    final root = _decodeJsonMap(resp);
    final code = _asInt(root['code']);
    final data = _asMap(root['data']);

    if (checkVoucher && data != null) {
      final voucher = (data['v_voucher'] ?? '').toString().trim();
      if (voucher.isNotEmpty) {
        throw BilibiliApiException(
          MediaStationL10n.t('搜索失败，接口被风控，请在点歌台设置里登录哔哩哔哩账号'),
          isRiskControl: true,
        );
      }
    }

    if (code != 0) {
      if (code == -352) {
        throw BilibiliApiException(
          MediaStationL10n.t('搜索失败，接口被风控，请在点歌台设置里登录哔哩哔哩账号'),
          code: -352,
          isRiskControl: true,
        );
      }
      final msg = (root['message'] ?? root['msg'] ?? '').toString().trim();
      throw BilibiliApiException(
        msg.isEmpty
            ? MediaStationL10n.trf(
                '哔哩哔哩接口错误（{code}）',
                <String, String>{'code': '$code'},
              )
            : msg,
        code: code,
      );
    }
    return data ?? const <String, Object?>{};
  }

  static BiliPlayUrlData _parsePlayUrlData(Map<String, Object?> data) {
    final quality = _asInt(data['quality']) ?? 0;
    final timelengthMs = _asInt(data['timelength']) ?? 0;

    final durlUrls = <String>[];
    final rawDurl = _asList(data['durl']);
    for (var i = 0; i < rawDurl.length; i++) {
      final d = _asMap(rawDurl[i]);
      final u = (d?['url'] ?? '').toString().trim();
      if (u.isNotEmpty) durlUrls.add(u);
    }

    final dash = _asMap(data['dash']);
    final dashVideos = <BiliDashTrack>[];
    final rawVideos = _asList(dash?['video']);
    for (var i = 0; i < rawVideos.length; i++) {
      final v = _asMap(rawVideos[i]);
      if (v == null) continue;
      final baseUrl = (v['baseUrl'] ?? v['base_url'] ?? '').toString().trim();
      if (baseUrl.isEmpty) continue;
      dashVideos.add(
        BiliDashTrack(
          id: _asInt(v['id']) ?? 0,
          codecid: _asInt(v['codecid']) ?? 0,
          baseUrl: baseUrl,
        ),
      );
    }

    final dashAudios = <BiliDashTrack>[];
    final rawAudios = _asList(dash?['audio']);
    for (var i = 0; i < rawAudios.length; i++) {
      final a = _asMap(rawAudios[i]);
      if (a == null) continue;
      final baseUrl = (a['baseUrl'] ?? a['base_url'] ?? '').toString().trim();
      if (baseUrl.isEmpty) continue;
      dashAudios.add(
        BiliDashTrack(
          id: _asInt(a['id']) ?? 0,
          codecid: _asInt(a['codecid']) ?? 0,
          baseUrl: baseUrl,
        ),
      );
    }

    return BiliPlayUrlData(
      quality: quality,
      timelengthMs: timelengthMs,
      durlUrls: durlUrls,
      dashVideos: dashVideos,
      dashAudios: dashAudios,
    );
  }

  static List<Object?> _extractLiveSearchList(Object? rawResult) {
    if (rawResult is List) return List<Object?>.from(rawResult);
    final map = _asMap(rawResult);
    if (map != null) {
      return _asList(map['live_room']);
    }
    return const <Object?>[];
  }

  static Map<String, Object?> _decodeJsonMap(NetResponse resp) {
    if (resp.text.trim().isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('哔哩哔哩返回空响应'));
    }
    final decoded = jsonDecode(resp.text);
    final map = _asMap(decoded);
    if (map == null) {
      throw BilibiliApiException(MediaStationL10n.t('哔哩哔哩响应格式异常'));
    }
    return map;
  }

  static Map<String, Object?>? _asMap(Object? raw) {
    if (raw is! Map) return null;
    final out = <String, Object?>{};
    raw.forEach((Object? k, Object? v) {
      if (k != null) out[k.toString()] = v;
    });
    return out;
  }

  static List<Object?> _asList(Object? raw) {
    if (raw is List) return List<Object?>.from(raw);
    return const <Object?>[];
  }

  static int? _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }
}
