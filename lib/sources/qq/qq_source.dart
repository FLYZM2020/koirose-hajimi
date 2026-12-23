import 'dart:convert';
import 'dart:math';

import 'package:rose_ext/rose_ext.dart';

import '../../model/media_item.dart';
import '../media_source.dart';
import 'qq_auth.dart';
import 'stream_check.dart';

class _QqQualitySpec {
  const _QqQualitySpec({
    required this.key,
    required this.prefix,
    required this.ext,
    required this.bitRate,
  });

  final String key;
  final String prefix;
  final String ext;
  final int bitRate;

  String buildSingleFilename(String mediaMid) => '$prefix$mediaMid.$ext';
  String buildDoubleFilename(String mediaMid) =>
      '$prefix$mediaMid$mediaMid.$ext';
}

/// QQ 音乐数据源（实现统一 [MediaSource] 接口，原生接入点歌台搜索、歌单、收藏、批量与链接识别）。
class QqMusicSource implements MediaSource {
  QqMusicSource({
    required this.net,
    required this.storage,
    required this.authStore,
    this.mvAudioProvider,
    String Function()? qualityProvider,
    bool Function()? includeLyricsProvider,
  })  : _qualityProvider = qualityProvider,
        _includeLyricsProvider = includeLyricsProvider;

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String _yqqReferer = 'https://y.qq.com/';
  static const String _defaultCdn = 'https://ws.stream.qqmusic.qq.com/';

  static const List<_QqQualitySpec> _qualities = <_QqQualitySpec>[
    _QqQualitySpec(key: 'flac', prefix: 'F000', ext: 'flac', bitRate: 999),
    _QqQualitySpec(key: '320', prefix: 'M800', ext: 'mp3', bitRate: 320),
    _QqQualitySpec(key: '128', prefix: 'M500', ext: 'mp3', bitRate: 128),
    _QqQualitySpec(key: '96', prefix: 'C400', ext: 'm4a', bitRate: 96),
  ];

  final NetHost net;
  final StorageHost storage;
  final QqAuthStore authStore;
  final bool Function()? mvAudioProvider;
  final String Function()? _qualityProvider;
  final bool Function()? _includeLyricsProvider;
  final Random _rng = Random();
  String? _cachedGuid;

  @override
  String get id => MediaSourceId.qq;

  QqSession? get _session => authStore.session;

  String get _preferredQuality =>
      _qualityProvider != null ? _qualityProvider() : '320';

  bool get _includeLyrics =>
      _includeLyricsProvider != null ? _includeLyricsProvider() : true;

  String get _guid {
    if (_cachedGuid != null) return _cachedGuid!;
    final saved = storage.get<Object?>('qq.music.guid');
    if (saved is String && saved.length == 32) {
      _cachedGuid = saved;
      return saved;
    }
    const chars = '0123456789ABCDEF';
    final buf = StringBuffer();
    for (var i = 0; i < 32; i++) {
      buf.write(chars[_rng.nextInt(chars.length)]);
    }
    final generated = buf.toString();
    _cachedGuid = generated;
    storage.set('qq.music.guid', generated);
    return generated;
  }

  String _randomSearchId() {
    const chars = '0123456789ABCDEF';
    final buf = StringBuffer();
    for (var i = 0; i < 37; i++) {
      buf.write(chars[_rng.nextInt(chars.length)]);
    }
    return buf.toString();
  }

  @override
  Future<MediaSearchPage> search(
    String keyword, {
    required String kind,
    int batch = 1,
  }) async {
    final clean = keyword.trim();
    if (clean.isEmpty) {
      return MediaSearchPage(
        items: const <MediaItem>[],
        totalCount: 0,
        batch: batch,
        hasMore: false,
      );
    }

    const pageSize = 30;
    if (kind == MediaItemKind.playlist) {
      return _searchPlaylists(clean, batch: batch, limit: 20);
    }
    return _searchSongs(clean,
        batch: batch, limit: pageSize, mv: kind == MediaItemKind.mv);
  }

  Future<MediaSearchPage> _searchSongs(
    String keyword, {
    required int batch,
    required int limit,
    required bool mv,
  }) async {
    try {
      final payload = <String, Object?>{
        'comm': _pcComm(_session),
        'music.search.SearchCgiService': <String, Object?>{
          'module': 'music.search.SearchCgiService',
          'method': 'DoSearchForQQMusicDesktop',
          'param': <String, Object?>{
            'query': keyword,
            'search_type': mv ? 4 : 0,
            'num_per_page': limit,
            'page_num': batch,
            'remoteplace': 'txt.newclient.top',
            'searchid': _randomSearchId(),
            'grp': 1,
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u6.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _pcHeaders(_session, attachCookie: false),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 15),
      );
      final root = _tryDecodeMap(resp.text);
      final svc = _asMap(root?['music.search.SearchCgiService']);
      final data = _asMap(svc?['data']);
      final meta = _asMap(data?['meta']);
      final body = _asMap(data?['body']);
      if (mv) {
        if (data == null || _toInt(svc?['code']) != 0)
          throw Exception('QQ 音乐 MV 搜索失败，请稍后重试');
        final section = body?['mv'] ?? body?['item_mv'];
        final rows = section is List ? section : _asMap(section)?['list'];
        final items = rows is List ? _parseMvs(rows) : <MediaItem>[];
        final total = _toInt(meta?['sum']);
        return MediaSearchPage(
            items: items,
            batch: batch,
            totalCount: total > items.length ? total : items.length,
            hasMore: items.isNotEmpty && _toInt(meta?['nextpage']) > 0);
      }
      final songObj = _asMap(body?['song']);
      final list = songObj?['list'];
      if (list is List && list.isNotEmpty) {
        final items = _parseSongList(list);
        final total = _toInt(meta?['sum']);
        final nextPage = _toInt(meta?['nextpage']);
        return MediaSearchPage(
          items: items,
          totalCount: total > items.length ? total : items.length,
          batch: batch,
          hasMore: nextPage > 0,
        );
      }
    } catch (_) {
      if (mv) rethrow;
    }

    // 备用旧 CGI 搜歌
    final uri = Uri.parse(
      'https://c.y.qq.com/soso/fcgi-bin/client_search_cp',
    ).replace(
      queryParameters: <String, String>{
        'w': keyword,
        'p': '$batch',
        'n': '$limit',
        'format': 'json',
      },
    );
    final resp = await net.get(
      uri,
      headers: const <String, String>{
        'user-agent': _ua,
        'referer': _yqqReferer,
      },
      timeout: const Duration(seconds: 12),
    );
    final root = _tryDecodeMap(resp.text);
    final data = _asMap(root?['data']);
    final songObj = _asMap(data?['song']);
    final list = songObj?['list'];
    final items = list is List ? _parseSongList(list) : <MediaItem>[];
    final total = _toInt(songObj?['totalnum']);
    return MediaSearchPage(
      items: items,
      totalCount: total > items.length ? total : items.length,
      batch: batch,
      hasMore: batch * limit < total,
    );
  }

  Future<MediaSearchPage> _searchPlaylists(
    String keyword, {
    required int batch,
    required int limit,
  }) async {
    final payload = <String, Object?>{
      'comm': _pcComm(_session),
      'music.search.SearchCgiService': <String, Object?>{
        'module': 'music.search.SearchCgiService',
        'method': 'DoSearchForQQMusicDesktop',
        'param': <String, Object?>{
          'query': keyword,
          'search_type': 3,
          'num_per_page': limit,
          'page_num': batch,
          'remoteplace': 'sizer.newclient.playlist',
          'searchid': _randomSearchId(),
          'grp': 1,
        },
      },
    };
    final resp = await net.post(
      Uri.parse('https://u6.y.qq.com/cgi-bin/musicu.fcg'),
      headers: _pcHeaders(_session, attachCookie: false),
      body: jsonEncode(payload),
      timeout: const Duration(seconds: 15),
    );
    final root = _tryDecodeMap(resp.text);
    final svc = _asMap(root?['music.search.SearchCgiService']);
    final data = _asMap(svc?['data']);
    final meta = _asMap(data?['meta']);
    final body = _asMap(data?['body']);
    final songlistObj = _asMap(body?['songlist']);
    final list = songlistObj?['list'];
    final out = <MediaItem>[];
    if (list is List) {
      for (var i = 0; i < list.length; i++) {
        final item = _asMap(list[i]);
        if (item == null) continue;
        final dissid = '${item['dissid'] ?? ''}'.trim();
        final title = _cleanHtml('${item['dissname'] ?? ''}');
        if (dissid.isEmpty || title.isEmpty) continue;
        final creatorMap = _asMap(item['creator']);
        final creator = _cleanHtml('${creatorMap?['name'] ?? ''}');
        out.add(
          MediaItem(
            source: MediaSourceId.qq,
            kind: MediaItemKind.playlist,
            mediaId: dissid,
            title: title,
            author: creator,
            coverUrl: normalizeHttpsUrl('${item['imgurl'] ?? ''}'),
            websiteUrl:
                Uri.https('y.qq.com', '/n/ryqq/playlist/$dissid').toString(),
            trackCount: _toInt(item['song_count']),
          ),
        );
      }
    }
    final total = _toInt(meta?['sum']);
    final nextPage = _toInt(meta?['nextpage']);
    return MediaSearchPage(
      items: out,
      totalCount: total > out.length ? total : out.length,
      batch: batch,
      hasMore: nextPage > 0,
    );
  }

  /// 特殊虚拟歌单 ID：每日推荐（每日 30 首）与「我喜欢」（无 tid 时按 dirid=201 兜底）。
  static const String dailyRecommendId = 'daily_recommend';
  static const String likedSongsId = 'liked_songs';

  static MediaItem dailyRecommendPlaceholder({
    String title = '每日推荐',
    String coverUrl = '',
    String dailyDisstid = '',
  }) {
    return MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.playlist,
      mediaId: dailyRecommendId,
      title: title.isNotEmpty ? title : '每日推荐',
      subtitle: '每日 30 首 · 个性化推荐',
      author: 'QQ 音乐',
      coverUrl: coverUrl,
      websiteUrl: 'https://y.qq.com/',
      trackCount: 30,
      extra: <String, Object?>{
        'dirId': 202,
        if (dailyDisstid.isNotEmpty) 'dailyDisstid': dailyDisstid,
      },
    );
  }

  /// 读取当前登录 QQ 音乐账号的每日推荐、自建歌单（含“我喜欢”）与收藏歌单（双通道 + 全量分页）。
  Future<List<MediaItem>> fetchUserPlaylists() async {
    final s = _session;
    if (s == null || !s.isValid) {
      throw Exception('请先登录 QQ 音乐后再查看个人歌单');
    }

    final euin = await authStore.ensureEncryptUin();
    final createdOut = <MediaItem>[];
    final favOut = <MediaItem>[];
    final seen = <String>{};
    var hasLiked = false;

    Object? createdErr;
    Object? favErr;
    var createdOk = false;
    var favOk = false;

    void addCreatedItem(MediaItem item, {required bool isLiked}) {
      if (isLiked) {
        if (hasLiked) return;
        hasLiked = true;
        seen.add(item.mediaId);
        createdOut.insert(0, item);
        return;
      }
      if (!seen.add(item.mediaId)) return;
      createdOut.add(item);
    }

    // 1. 自建歌单 + 「我喜欢」——通道 A：新版 musicu.fcg（PlaylistBaseRead.GetPlaylistByUin）
    try {
      final uinParam =
          RegExp(r'^\d+$').hasMatch(s.musicId) ? s.musicId : (euin.isNotEmpty ? euin : s.musicId);
      final payload = <String, Object?>{
        'comm': _genericComm(s),
        'req_0': <String, Object?>{
          'module': 'music.musicasset.PlaylistBaseRead',
          'method': 'GetPlaylistByUin',
          'param': <String, Object?>{'uin': uinParam},
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(s),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 15),
      );
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      final data = _asMap(req0?['data']);
      final list = data?['v_playlist'];
      if (_toInt(root?['code']) == 0 &&
          _toInt(req0?['code']) == 0 &&
          list is List) {
        createdOk = true;
        for (var i = 0; i < list.length; i++) {
          final item = _asMap(list[i]);
          if (item == null) continue;
          if (item['invalid'] == true) continue;
          final dirId = _toInt(item['dirId'] ?? item['dirid']);
          if (dirId == 205) continue; // 跳过 QZone 背景音乐
          final rawTid = '${item['tid'] ?? item['id'] ?? ''}'.trim();
          final isLiked = dirId == 201;
          final effectiveId =
              (rawTid.isEmpty || rawTid == '0') ? (isLiked ? likedSongsId : '') : rawTid;
          final name = _cleanHtml(
            '${item['dirName'] ?? item['title'] ?? (isLiked ? '我喜欢' : '')}',
          );
          if (effectiveId.isEmpty || name.isEmpty) continue;
          final cover = normalizeHttpsUrl(
            '${item['picUrl'] ?? item['picurl'] ?? item['bigpicUrl'] ?? item['albumPicUrl'] ?? ''}',
          );
          final author = _cleanHtml('${item['nick'] ?? s.displayName}');
          addCreatedItem(
            MediaItem(
              source: MediaSourceId.qq,
              kind: MediaItemKind.playlist,
              mediaId: effectiveId,
              title: name,
              author: author.isNotEmpty ? author : s.displayName,
              coverUrl: cover,
              websiteUrl: effectiveId == likedSongsId
                  ? 'https://y.qq.com/'
                  : Uri.https('y.qq.com', '/n/ryqq/playlist/$effectiveId')
                      .toString(),
              trackCount: _toInt(item['songNum'] ?? item['songnum']),
              extra: <String, Object?>{
                if (dirId > 0) 'dirId': dirId,
              },
            ),
            isLiked: isLiked,
          );
        }
      } else if (req0 != null) {
        createdErr = Exception('自建歌单接口异常（code=${req0['code']}）');
      }
    } catch (e) {
      createdErr = e;
    }

    // 1. 自建歌单 + 「我喜欢」——通道 B：旧版 c.y.qq.com（支持循环分页，补全遗漏）
    try {
      const pageSize = 100;
      var sin = 0;
      for (var page = 0; page < 20; page++) {
        final uri = Uri.parse(
          'https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss',
        ).replace(
          queryParameters: <String, String>{
            'hostuin': s.musicId,
            'sin': '$sin',
            'size': '$pageSize',
            'format': 'json',
            'inCharset': 'utf8',
            'outCharset': 'utf-8',
          },
        );
        final resp = await net.get(
          uri,
          headers: <String, String>{
            'user-agent': _ua,
            'referer': _yqqReferer,
            'cookie': s.toCookieHeader(),
          },
          timeout: const Duration(seconds: 15),
        );
        final root = _tryDecodeMap(resp.text);
        final code = _toInt(root?['code']);
        if (code != 0) {
          createdErr ??= Exception('QQ 音乐自建歌单返回异常（code=$code），请尝试重新登录');
          break;
        }
        createdOk = true;
        final data = _asMap(root?['data']);
        final dissList = data?['disslist'];
        if (dissList is! List || dissList.isEmpty) break;
        for (var i = 0; i < dissList.length; i++) {
          final item = _asMap(dissList[i]);
          if (item == null) continue;
          final rawTid = '${item['tid'] ?? ''}'.trim();
          final dirId = _toInt(item['dirid']);
          if (dirId == 205) continue;
          final isLiked = dirId == 201;
          final effectiveId =
              (rawTid.isEmpty || rawTid == '0') ? (isLiked ? likedSongsId : '') : rawTid;
          final name = _cleanHtml(
            '${item['diss_name'] ?? (isLiked ? '我喜欢' : '')}',
          );
          if (effectiveId.isEmpty || name.isEmpty) continue;
          addCreatedItem(
            MediaItem(
              source: MediaSourceId.qq,
              kind: MediaItemKind.playlist,
              mediaId: effectiveId,
              title: name,
              author: s.displayName,
              coverUrl: normalizeHttpsUrl('${item['diss_cover'] ?? ''}'),
              websiteUrl: effectiveId == likedSongsId
                  ? 'https://y.qq.com/'
                  : Uri.https('y.qq.com', '/n/ryqq/playlist/$effectiveId')
                      .toString(),
              trackCount: _toInt(item['song_cnt']),
              extra: <String, Object?>{
                if (dirId > 0) 'dirId': dirId,
              },
            ),
            isLiked: isLiked,
          );
        }
        sin += dissList.length;
        final total = _toInt(data?['total'] ?? data?['sum']);
        if ((total > 0 && sin >= total) || dissList.length < pageSize) {
          break;
        }
      }
    } catch (e) {
      createdErr ??= e;
    }

    // 1.5 「我喜欢」兜底探测：若上述两个通道均未返回 dirid=201，直接通过 CgiGetDiss(dirid=201) 探测
    if (!hasLiked) {
      try {
        final likedProbe = await _fetchDissPage(
          disstid: 0,
          dirId: 201,
          songBegin: 0,
          songNum: 1,
          encHostUin: euin,
        );
        if (likedProbe != null) {
          final dirinfo = _asMap(likedProbe['dirinfo']);
          final totalNum = _toInt(
            likedProbe['total_song_num'] ??
                dirinfo?['songnum'] ??
                dirinfo?['song_cnt'],
          );
          final likedTid = '${dirinfo?['id'] ?? dirinfo?['tid'] ?? ''}'.trim();
          final effectiveId =
              (likedTid.isNotEmpty && likedTid != '0') ? likedTid : likedSongsId;
          final title = _cleanHtml('${dirinfo?['title'] ?? '我喜欢'}');
          final cover = normalizeHttpsUrl('${dirinfo?['picurl'] ?? ''}');
          if (totalNum > 0 || dirinfo != null) {
            createdOk = true;
            addCreatedItem(
              MediaItem(
                source: MediaSourceId.qq,
                kind: MediaItemKind.playlist,
                mediaId: effectiveId,
                title: title.isNotEmpty ? title : '我喜欢',
                author: s.displayName,
                coverUrl: cover,
                websiteUrl: effectiveId == likedSongsId
                    ? 'https://y.qq.com/'
                    : Uri.https('y.qq.com', '/n/ryqq/playlist/$effectiveId')
                        .toString(),
                trackCount: totalNum,
                extra: const <String, Object?>{'dirId': 201},
              ),
              isLiked: true,
            );
          }
        }
      } catch (_) {}
    }

    // 2. 收藏的他人歌单——通道 A：新版 musicu.fcg（PlaylistFavRead.CgiGetPlaylistFavInfo，全量分页）
    final favUin = euin.isNotEmpty ? euin : s.musicId;
    try {
      const pageSize = 50;
      var offset = 0;
      for (var page = 0; page < 20; page++) {
        final payload = <String, Object?>{
          'comm': _genericComm(s),
          'req_0': <String, Object?>{
            'module': 'music.musicasset.PlaylistFavRead',
            'method': 'CgiGetPlaylistFavInfo',
            'param': <String, Object?>{
              'uin': favUin,
              'offset': offset,
              'size': pageSize,
            },
          },
        };
        final resp = await net.post(
          Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
          headers: _genericHeaders(s),
          body: jsonEncode(payload),
          timeout: const Duration(seconds: 15),
        );
        final root = _tryDecodeMap(resp.text);
        final req0 = _asMap(root?['req_0']);
        final data = _asMap(req0?['data']);
        if (_toInt(root?['code']) != 0 ||
            _toInt(req0?['code']) != 0 ||
            data == null) {
          if (req0 != null) {
            favErr = Exception('收藏歌单接口异常（code=${req0['code']}）');
          }
          break;
        }
        favOk = true;
        final list = data['v_list'];
        if (list is! List || list.isEmpty) break;
        for (var i = 0; i < list.length; i++) {
          final item = _asMap(list[i]);
          if (item == null) continue;
          final dissid =
              '${item['tid'] ?? item['id'] ?? item['dissid'] ?? ''}'.trim();
          final title = _cleanHtml(
            '${item['title'] ?? item['dissname'] ?? item['name'] ?? ''}',
          );
          if (dissid.isEmpty || dissid == '0' || title.isEmpty) continue;
          if (!seen.add(dissid)) continue;
          favOut.add(
            MediaItem(
              source: MediaSourceId.qq,
              kind: MediaItemKind.playlist,
              mediaId: dissid,
              title: title,
              author: _cleanHtml('${item['nickname'] ?? item['nick'] ?? ''}'),
              coverUrl: normalizeHttpsUrl(
                '${item['picurl'] ?? item['logo'] ?? item['albumPicUrl'] ?? ''}',
              ),
              websiteUrl:
                  Uri.https('y.qq.com', '/n/ryqq/playlist/$dissid').toString(),
              trackCount: _toInt(item['songnum'] ?? item['songNum']),
            ),
          );
        }
        offset += list.length;
        final hasMore = _toInt(data['hasmore']) != 0;
        final total = _toInt(data['total']);
        if (!hasMore && (total <= 0 || offset >= total)) break;
      }
    } catch (e) {
      favErr = e;
    }

    // 2. 收藏的他人歌单——通道 B：旧版 c.y.qq.com（带 g_tk 与循环分页，作为回退与补全）
    try {
      const pageSize = 50;
      final gTk = QqAuthStore.hash33(s.musicKey, seed: 5381);
      var sin = 0;
      for (var page = 0; page < 20; page++) {
        final ein = sin + pageSize - 1;
        final uri = Uri.parse(
          'https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg',
        ).replace(
          queryParameters: <String, String>{
            'ct': '20',
            'cid': '205360956',
            'userid': s.musicId,
            'reqtype': '3',
            'sin': '$sin',
            'ein': '$ein',
            'g_tk': '$gTk',
            'format': 'json',
          },
        );
        final resp = await net.get(
          uri,
          headers: <String, String>{
            'user-agent': _ua,
            'referer': _yqqReferer,
            'cookie': s.toCookieHeader(),
          },
          timeout: const Duration(seconds: 15),
        );
        final root = _tryDecodeMap(resp.text);
        final code = _toInt(root?['code']);
        if (code != 0) {
          favErr ??= Exception('QQ 音乐收藏歌单返回异常（code=$code），请尝试重新登录');
          break;
        }
        favOk = true;
        final data = _asMap(root?['data']);
        final cdlist = data?['cdlist'];
        if (cdlist is! List || cdlist.isEmpty) break;
        for (var i = 0; i < cdlist.length; i++) {
          final item = _asMap(cdlist[i]);
          if (item == null) continue;
          final dissid = '${item['dissid'] ?? ''}'.trim();
          final title = _cleanHtml('${item['dissname'] ?? ''}');
          if (dissid.isEmpty || dissid == '0' || title.isEmpty) continue;
          if (!seen.add(dissid)) continue;
          favOut.add(
            MediaItem(
              source: MediaSourceId.qq,
              kind: MediaItemKind.playlist,
              mediaId: dissid,
              title: title,
              author: _cleanHtml('${item['nickname'] ?? ''}'),
              coverUrl: normalizeHttpsUrl('${item['logo'] ?? ''}'),
              websiteUrl:
                  Uri.https('y.qq.com', '/n/ryqq/playlist/$dissid').toString(),
              trackCount: _toInt(item['songnum']),
            ),
          );
        }
        sin += cdlist.length;
        final totalDiss = _toInt(data?['totaldiss'] ?? data?['total']);
        if ((totalDiss > 0 && sin >= totalDiss) || cdlist.length < pageSize) {
          break;
        }
      }
    } catch (e) {
      favErr ??= e;
    }

    if (!createdOk && !favOk) {
      final err = createdErr ?? favErr;
      if (err != null) {
        throw Exception('拉取 QQ 音乐个人歌单失败：$err');
      }
    } else if (!favOk && favErr != null) {
      authStore.ui.toast('收藏歌单加载不完整：$favErr');
    } else if (!createdOk && createdErr != null) {
      authStore.ui.toast('自建歌单加载不完整：$createdErr');
    }

    // 3. 置顶加入「每日推荐（每日 30 首）」入口
    final dailyCard = await _fetchDailyRecommendCard();
    final out = <MediaItem>[
      dailyCard ?? dailyRecommendPlaceholder(),
      ...createdOut,
      ...favOut,
    ];
    return out;
  }

  /// 从首页推荐流查找「每日 30 首」动态卡片（含当日歌单 ID 与封面）。
  Future<MediaItem?> _fetchDailyRecommendCard() async {
    try {
      final payload = <String, Object?>{
        'comm': _genericComm(_session),
        'req_0': <String, Object?>{
          'module': 'music.recommend.RecommendFeed',
          'method': 'get_recommend_feed',
          'param': <String, Object?>{
            'direction': 0,
            'page': 1,
            'v_cache': const <String>[],
            'v_uniq': const <String>[],
            's_num': 0,
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(_session),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 10),
      );
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      final data = _asMap(req0?['data']);
      final shelves = data?['v_shelf'];
      if (shelves is! List) return null;
      for (var i = 0; i < shelves.length; i++) {
        final shelf = _asMap(shelves[i]);
        final niches = shelf?['v_niche'];
        if (niches is! List) continue;
        for (var j = 0; j < niches.length; j++) {
          final niche = _asMap(niches[j]);
          final cards = niche?['v_card'];
          if (cards is! List) continue;
          for (var k = 0; k < cards.length; k++) {
            final card = _asMap(cards[k]);
            if (card == null) continue;
            final subtype = _toInt(card['subtype']);
            final misc = _asMap(card['miscellany']);
            final dirId = _toInt(misc?['dirid']);
            final title = _cleanHtml('${card['title'] ?? ''}');
            final isDaily = subtype == 510 ||
                dirId == 202 ||
                title.contains('每日30') ||
                title.contains('每日推荐');
            if (!isDaily) continue;
            final rawId = '${card['id'] ?? ''}'.trim();
            final validDisstid =
                (RegExp(r'^\d+$').hasMatch(rawId) && rawId != '0') ? rawId : '';
            final cover = normalizeHttpsUrl('${card['cover'] ?? ''}');
            return dailyRecommendPlaceholder(
              title: title.isNotEmpty ? '每日推荐 · $title' : '每日推荐',
              coverUrl: cover,
              dailyDisstid: validDisstid,
            );
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// 获取 QQ 音乐「每日推荐（每日 30 首）」曲目详情：
  /// 优先拉取每日 30 首动态歌单 ID → dirid=202 兜底 → 雷达推荐 / 猜你喜欢保底。
  Future<MediaCollectionDetail> fetchDailyRecommendDetail({
    String? preferredDisstid,
    String fallbackCover = '',
  }) async {
    var dailyDisstid = (preferredDisstid ?? '').trim();
    var cover = fallbackCover;
    var title = '每日推荐 · 每日30首';

    if (dailyDisstid.isEmpty || dailyDisstid == '0') {
      final card = await _fetchDailyRecommendCard();
      if (card != null) {
        dailyDisstid = (card.extra['dailyDisstid'] ?? '').toString().trim();
        if (card.coverUrl.isNotEmpty) cover = card.coverUrl;
        if (card.title.isNotEmpty) title = card.title;
      }
    }

    // 通道 1：每日 30 首动态歌单 ID
    if (dailyDisstid.isNotEmpty &&
        dailyDisstid != '0' &&
        RegExp(r'^\d+$').hasMatch(dailyDisstid)) {
      try {
        final detail = await playlistDetail(dailyDisstid);
        if (detail.tracks.isNotEmpty) {
          return MediaCollectionDetail(
            item: MediaItem(
              source: MediaSourceId.qq,
              kind: MediaItemKind.playlist,
              mediaId: dailyRecommendId,
              title: title,
              author: 'QQ 音乐',
              coverUrl: detail.item.coverUrl.isNotEmpty
                  ? detail.item.coverUrl
                  : cover,
              websiteUrl: detail.item.websiteUrl,
              trackCount: detail.tracks.length,
              extra: <String, Object?>{'dailyDisstid': dailyDisstid},
            ),
            tracks: detail.tracks,
            description: detail.description.isNotEmpty
                ? detail.description
                : '根据你的听歌口味每日生成的个性化推荐',
          );
        }
      } catch (_) {}
    }

    // 通道 2：尝试 dirid=202（每日 30 首目录）
    try {
      final euin = await authStore.ensureEncryptUin();
      final byDir = await playlistDetailByDirId(
        dirId: 202,
        title: title,
        coverUrl: cover,
        encHostUin: euin,
      );
      if (byDir.tracks.isNotEmpty) {
        return byDir;
      }
    } catch (_) {}

    // 通道 3：雷达推荐（GetRadarSong，最多拉 3 页凑齐约 30 首）
    final radarTracks = <MediaItem>[];
    final seenIds = <String>{};
    try {
      for (var page = 1; page <= 3 && radarTracks.length < 30; page++) {
        final payload = <String, Object?>{
          'comm': _genericComm(_session),
          'req_0': <String, Object?>{
            'module': 'music.recommend.TrackRelationServer',
            'method': 'GetRadarSong',
            'param': <String, Object?>{
              'Page': page,
              'ReqType': 0,
              'FavSongs': const <int>[],
              'EntranceSongs': const <int>[],
            },
          },
        };
        final resp = await net.post(
          Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
          headers: _genericHeaders(_session),
          body: jsonEncode(payload),
          timeout: const Duration(seconds: 12),
        );
        final root = _tryDecodeMap(resp.text);
        final req0 = _asMap(root?['req_0']);
        final data = _asMap(req0?['data']);
        final vecSongs = data?['VecSongs'];
        if (vecSongs is! List || vecSongs.isEmpty) break;
        for (var i = 0; i < vecSongs.length; i++) {
          final entry = _asMap(vecSongs[i]);
          final trackMap = _asMap(entry?['Track'] ?? entry);
          if (trackMap == null) continue;
          final parsed = _parseSingleSong(trackMap);
          if (parsed != null && seenIds.add(parsed.mediaId)) {
            radarTracks.add(parsed);
          }
        }
        if (data?['HasMore'] == false) break;
      }
    } catch (_) {}

    if (radarTracks.isNotEmpty) {
      return MediaCollectionDetail(
        item: MediaItem(
          source: MediaSourceId.qq,
          kind: MediaItemKind.playlist,
          mediaId: dailyRecommendId,
          title: '每日推荐',
          author: 'QQ 音乐',
          coverUrl: cover.isNotEmpty ? cover : radarTracks.first.coverUrl,
          websiteUrl: 'https://y.qq.com/',
          trackCount: radarTracks.length,
        ),
        tracks: radarTracks,
        description: 'QQ 音乐个性化每日推荐曲目',
      );
    }

    // 通道 4：猜你喜欢电台（MbTrackRadioSvr.get_radio_track）
    try {
      final payload = <String, Object?>{
        'comm': _genericComm(_session),
        'req_0': <String, Object?>{
          'module': 'music.radioProxy.MbTrackRadioSvr',
          'method': 'get_radio_track',
          'param': <String, Object?>{
            'id': 99,
            'num': 30,
            'from': 0,
            'scene': 0,
            'song_ids': const <int>[],
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(_session),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 12),
      );
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      final data = _asMap(req0?['data']);
      final rawTracks = data?['tracks'];
      final tracks =
          rawTracks is List ? _parseSongList(rawTracks) : <MediaItem>[];
      if (tracks.isNotEmpty) {
        return MediaCollectionDetail(
          item: MediaItem(
            source: MediaSourceId.qq,
            kind: MediaItemKind.playlist,
            mediaId: dailyRecommendId,
            title: '每日推荐 · 猜你喜欢',
            author: 'QQ 音乐',
            coverUrl: cover.isNotEmpty ? cover : tracks.first.coverUrl,
            websiteUrl: 'https://y.qq.com/',
            trackCount: tracks.length,
          ),
          tracks: tracks,
          description: 'QQ 音乐个性化猜你喜欢推荐',
        );
      }
    } catch (_) {}

    throw Exception('暂未获取到 QQ 音乐每日推荐，请确认已登录并稍后重试');
  }

  /// 单页拉取歌单详情：支持 `uniform_get_Dissinfo` 主通道与 `DissInfo.CgiGetDiss` 回退通道。
  Future<Map<String, Object?>?> _fetchDissPage({
    required int disstid,
    required int dirId,
    required int songBegin,
    required int songNum,
    String encHostUin = '',
    bool onlySonglist = false,
  }) async {
    // 若 disstid == 0 且指定 dirId（如我喜欢 dirid=201 / 每日30首 dirid=202），直接使用 CgiGetDiss
    if (disstid > 0) {
      try {
        final payload = <String, Object?>{
          'comm': _genericComm(_session),
          'req_0': <String, Object?>{
            'module': 'music.srfDissInfo.aiDissInfo',
            'method': 'uniform_get_Dissinfo',
            'param': <String, Object?>{
              'disstid': disstid,
              if (dirId > 0) 'dirid': dirId,
              'enc_host_uin': encHostUin,
              'tag': onlySonglist ? 0 : 1,
              'userinfo': onlySonglist ? 0 : 1,
              'song_begin': songBegin,
              'song_num': songNum,
              'onlysonglist': onlySonglist ? 1 : 0,
              'orderlist': 1,
            },
          },
        };
        final resp = await net.post(
          Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
          headers: _genericHeaders(_session),
          body: jsonEncode(payload),
          timeout: const Duration(seconds: 15),
        );
        final root = _tryDecodeMap(resp.text);
        final req0 = _asMap(root?['req_0']);
        final data = _asMap(req0?['data']);
        if (data != null &&
            _toInt(root?['code']) == 0 &&
            _toInt(req0?['code']) == 0) {
          return data;
        }
      } catch (_) {}
    }

    // 回退 / dirid 直查通道：music.srfDissInfo.DissInfo.CgiGetDiss
    try {
      final payload = <String, Object?>{
        'comm': _genericComm(_session),
        'req_0': <String, Object?>{
          'module': 'music.srfDissInfo.DissInfo',
          'method': 'CgiGetDiss',
          'param': <String, Object?>{
            'disstid': disstid,
            'dirid': dirId,
            'tag': !onlySonglist,
            'song_begin': songBegin,
            'song_num': songNum,
            'userinfo': !onlySonglist,
            'orderlist': true,
            'onlysonglist': onlySonglist,
            if (encHostUin.isNotEmpty) 'enc_host_uin': encHostUin,
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(_session),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 15),
      );
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      final data = _asMap(req0?['data']);
      if (data != null &&
          _toInt(root?['code']) == 0 &&
          _toInt(req0?['code']) == 0) {
        return data;
      }
    } catch (_) {}

    return null;
  }

  /// 按 `dirId`（例如 `201`=我喜欢）分页拉取完整歌单详情。
  Future<MediaCollectionDetail> playlistDetailByDirId({
    required int dirId,
    String title = '我喜欢',
    String coverUrl = '',
    String? encHostUin,
  }) async {
    final euin = (encHostUin != null && encHostUin.isNotEmpty)
        ? encHostUin
        : await authStore.ensureEncryptUin();
    return _loadPaginatedPlaylistDetail(
      disstid: 0,
      dirId: dirId,
      mediaId: dirId == 201 ? likedSongsId : 'dir_$dirId',
      fallbackTitle: title,
      fallbackCover: coverUrl,
      encHostUin: euin,
    );
  }

  /// 展开 QQ 音乐歌单详情（完整分页拉取全部曲目，兼容超过单页上限的大歌单）。
  Future<MediaCollectionDetail> playlistDetail(
    String playlistId, {
    int dirId = 0,
  }) async {
    final trimmed = playlistId.trim();
    if (trimmed == dailyRecommendId) {
      return fetchDailyRecommendDetail();
    }
    if (trimmed == likedSongsId) {
      return playlistDetailByDirId(dirId: 201);
    }
    final numericId = int.tryParse(trimmed);
    if (numericId == null || numericId <= 0) {
      throw Exception('无效的 QQ 音乐歌单 ID：$playlistId');
    }
    final euin = _session?.encryptUin ?? '';
    return _loadPaginatedPlaylistDetail(
      disstid: numericId,
      dirId: dirId,
      mediaId: trimmed,
      fallbackTitle: 'QQ 音乐歌单 $trimmed',
      fallbackCover: '',
      encHostUin: euin,
    );
  }

  Future<MediaCollectionDetail> _loadPaginatedPlaylistDetail({
    required int disstid,
    required int dirId,
    required String mediaId,
    required String fallbackTitle,
    required String fallbackCover,
    required String encHostUin,
  }) async {
    const pageSize = 300;
    const maxPages = 30; // 最多拉取 9000 首

    final firstData = await _fetchDissPage(
      disstid: disstid,
      dirId: dirId,
      songBegin: 0,
      songNum: pageSize,
      encHostUin: encHostUin,
      onlySonglist: false,
    );
    if (firstData == null) {
      throw Exception('QQ 音乐歌单加载失败');
    }

    final dirinfo = _asMap(firstData['dirinfo']);
    final creatorMap = _asMap(dirinfo?['creator']);
    final title = _cleanHtml('${dirinfo?['title'] ?? fallbackTitle}');
    final cover = normalizeHttpsUrl(
      '${dirinfo?['picurl'] ?? fallbackCover}',
    );
    final desc = _cleanHtml('${dirinfo?['desc'] ?? ''}');
    final creator = _cleanHtml(
      '${creatorMap?['name'] ?? creatorMap?['nick'] ?? dirinfo?['host_nick'] ?? ''}',
    );

    final tracks = <MediaItem>[];
    final seenTrackKeys = <String>{};
    var totalSongNum = _toInt(
      firstData['total_song_num'] ??
          dirinfo?['songnum'] ??
          dirinfo?['song_cnt'],
    );
    var rawFetched = 0;

    void appendRawList(Object? songlist) {
      if (songlist is! List) return;
      rawFetched += songlist.length;
      final parsed = _parseSongList(songlist);
      for (var i = 0; i < parsed.length; i++) {
        final t = parsed[i];
        if (seenTrackKeys.add(t.mediaId)) {
          tracks.add(t);
        }
      }
    }

    final firstList = firstData['songlist'];
    appendRawList(firstList);
    var hasMore = _toInt(firstData['hasmore']) != 0 ||
        firstData['hasmore'] == true;
    var lastPageCount = firstList is List ? firstList.length : 0;

    for (var page = 1; page < maxPages; page++) {
      final needMore = lastPageCount > 0 &&
          (hasMore || (totalSongNum > 0 && rawFetched < totalSongNum));
      if (!needMore) break;

      final nextData = await _fetchDissPage(
        disstid: disstid,
        dirId: dirId,
        songBegin: rawFetched,
        songNum: pageSize,
        encHostUin: encHostUin,
        onlySonglist: true,
      );
      if (nextData == null) break;
      final nextList = nextData['songlist'];
      if (nextList is! List || nextList.isEmpty) break;
      final beforeTracks = tracks.length;
      appendRawList(nextList);
      lastPageCount = nextList.length;
      final nextTotal = _toInt(nextData['total_song_num']);
      if (nextTotal > totalSongNum) totalSongNum = nextTotal;
      hasMore = _toInt(nextData['hasmore']) != 0 || nextData['hasmore'] == true;
      // 若整页未产生任何新曲目（服务端忽略 song_begin 重复吐第 1 页），立即停止避免死循环
      if (tracks.length == beforeTracks) break;
    }

    final finalCount =
        totalSongNum > tracks.length ? totalSongNum : tracks.length;
    final headerItem = MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.playlist,
      mediaId: mediaId,
      title: title.isEmpty ? fallbackTitle : title,
      author: creator,
      coverUrl: cover,
      websiteUrl: disstid > 0
          ? Uri.https('y.qq.com', '/n/ryqq/playlist/$disstid').toString()
          : 'https://y.qq.com/',
      trackCount: finalCount,
      extra: <String, Object?>{
        if (dirId > 0) 'dirId': dirId,
      },
    );
    return MediaCollectionDetail(
      item: headerItem,
      tracks: tracks,
      description: desc,
    );
  }

  /// 按 songMid（或纯数字 songId）获取单曲元数据（供链接识别器与缺失字段补全使用）。
  Future<MediaItem?> songDetailByMid(String songMid) async {
    final clean = songMid.trim();
    if (clean.isEmpty) return null;
    final numericId = RegExp(r'^\d+$').hasMatch(clean) ? int.tryParse(clean) : null;
    final param = <String, Object?>{
      'types': <int>[0],
      'ctx': 0,
      'client': 1,
      'modify_stamp': <int>[0],
    };
    if (numericId != null && numericId > 0) {
      param['ids'] = <int>[numericId];
    } else {
      param['mids'] = <String>[clean];
    }
    final payload = <String, Object?>{
      'comm': _genericComm(_session),
      'req_0': <String, Object?>{
        'module': 'music.trackInfo.UniformRuleCtrl',
        'method': 'CgiGetTrackInfo',
        'param': param,
      },
    };
    final resp = await net.post(
      Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
      headers: _genericHeaders(_session),
      body: jsonEncode(payload),
      timeout: const Duration(seconds: 12),
    );
    final root = _tryDecodeMap(resp.text);
    final req0 = _asMap(root?['req_0']);
    final data = _asMap(req0?['data']);
    final tracks = data?['tracks'];
    if (tracks is List && tracks.isNotEmpty) {
      final parsed = _parseSongList(tracks);
      if (parsed.isNotEmpty) return parsed.first;
    }
    return null;
  }

  /// 按 vid 获取 QQ 音乐 MV 元数据（供链接识别器使用；元数据拉取失败时仍返回可点播条目）。
  Future<MediaItem?> mvDetailByVid(String rawVid) async {
    final vid = _vid(rawVid);
    if (vid.isEmpty) return null;
    var title = '';
    var author = '';
    var coverUrl = '';
    var duration = 0;
    try {
      final payload = <String, Object?>{
        'comm': _genericComm(_session),
        'req_0': <String, Object?>{
          'module': 'video.VideoDataServer',
          'method': 'get_video_info_batch',
          'param': <String, Object?>{
            'vidlist': <String>[vid],
            'required': <String>[
              'vid',
              'name',
              'singers',
              'cover_pic',
              'duration',
            ],
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(_session),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 8),
      );
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      final data = _asMap(req0?['data']);
      final info = _asMap(data?[vid]);
      if (info != null) {
        title = _cleanHtml('${info['name'] ?? info['title'] ?? ''}');
        coverUrl = normalizeHttpsUrl('${info['cover_pic'] ?? info['pic'] ?? ''}');
        duration = _toInt(info['duration']);
        final singers = info['singers'];
        if (singers is List) {
          final names = <String>[];
          for (var i = 0; i < singers.length; i++) {
            final sMap = _asMap(singers[i]);
            final sName = _cleanHtml('${sMap?['name'] ?? ''}');
            if (sName.isNotEmpty) names.add(sName);
          }
          author = names.join(' / ');
        }
      }
    } catch (_) {}

    return MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.mv,
      mediaId: vid,
      title: title.isNotEmpty ? title : 'QQ 音乐 MV ($vid)',
      author: author,
      coverUrl: coverUrl,
      websiteUrl: _mvPage(vid),
      durationSec: duration > 0 ? duration : null,
      isVideo: true,
    );
  }

  @override
  Future<MediaCollectionDetail> drillDown(MediaItem item) {
    if (item.mediaId == dailyRecommendId) {
      return fetchDailyRecommendDetail(
        preferredDisstid: (item.extra['dailyDisstid'] ?? '').toString(),
        fallbackCover: item.coverUrl,
      );
    }
    if (item.mediaId == likedSongsId) {
      return playlistDetailByDirId(
        dirId: 201,
        title: item.title,
        coverUrl: item.coverUrl,
      );
    }
    return playlistDetail(
      item.mediaId,
      dirId: _toInt(item.extra['dirId']),
    );
  }

  static String _vid(Object? value) {
    if (value is! String) return '';
    final id = value.trim();
    return RegExp(r'^[a-zA-Z0-9_-]{5,64}$').hasMatch(id) ? id : '';
  }

  static String _mvPage(String vid) => 'https://y.qq.com/n/ryqq/mv/$vid';

  static List<MediaItem> _parseMvs(List rawList) {
    final items = <MediaItem>[];
    final seen = <String>{};
    for (final entry in rawList) {
      final raw = _asMap(entry);
      if (raw == null) continue;
      final vid = _vid(raw['v_id'] ?? raw['vid']);
      final title = _cleanHtml(
          (raw['mv_name'] ?? raw['title'] ?? raw['name'] ?? '').toString());
      if (vid.isEmpty || title.isEmpty || !seen.add(vid)) continue;
      var author = _cleanHtml(
          (raw['singer_name'] ?? raw['singerName'] ?? raw['singername'] ?? '')
              .toString());
      if (author.isEmpty)
        author = _cleanHtml((raw['uploader_nick'] ?? '').toString());
      final duration = _toInt(raw['duration']);
      items.add(MediaItem(
        source: MediaSourceId.qq,
        kind: MediaItemKind.mv,
        mediaId: vid,
        title: title,
        author: author,
        isVideo: true,
        coverUrl: normalizeHttpsUrl(
            (raw['mv_pic_url'] ?? raw['pic'] ?? '').toString()),
        websiteUrl: _mvPage(vid),
        durationSec: duration > 0 ? duration : null,
      ));
    }
    return items;
  }

  static bool _isAllowedStreamHost(String host) {
    final lower = host.toLowerCase();
    return lower.endsWith('.stream.tencentmusic.com') ||
        lower.endsWith('.stream.qqmusic.qq.com') ||
        lower.endsWith('.qqmusic.qq.com') ||
        lower.endsWith('.tc.qq.com');
  }

  static int? _parseContentRangeTotal(Map<String, String> headers) {
    String? raw;
    headers.forEach((String k, String v) {
      if (k.toLowerCase() == 'content-range') {
        raw = v;
      }
    });
    if (raw == null || raw!.isEmpty) return null;
    final match = RegExp(r'/(\d+)\s*$').firstMatch(raw!);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static Duration _remainingBudget(DateTime? deadline, Duration fallback) {
    if (deadline == null) return fallback;
    final rem = deadline.difference(DateTime.now());
    if (rem <= const Duration(milliseconds: 200)) {
      return const Duration(milliseconds: 200);
    }
    return rem < fallback ? rem : fallback;
  }

  // Re-resolve on each play. The CDN query string expires.
  // Only probe public QQ playback hosts. Never send account headers to a CDN.
  Future<bool> _readable(
    String link,
    bool mv, {
    Duration timeout = const Duration(milliseconds: 1500),
    bool Function()? stopped,
    DateTime? deadline,
  }) async {
    final uri = Uri.tryParse(link);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        !_isAllowedStreamHost(uri.host)) {
      return false;
    }
    try {
      final response = await net.get(
        uri,
        headers: <String, String>{
          'Range': mv ? 'bytes=0-262143' : 'bytes=0-4095',
        },
        type: NetResponseType.bytes,
        timeout: timeout,
      );
      if (response.status != 206 && response.status != 200) return false;
      if (!mv) return hasSongAudio(response.bytes);

      final probe = inspectMvHeader(response.bytes);
      if (probe.status == MvHeaderStatus.hasAudio) return true;
      if (probe.status == MvHeaderStatus.noAudio) return false;

      // moov 位于文件尾部或超过前 256 KiB：在时间预算允许时补拉一次对应切片确认音轨
      if (stopped != null && stopped()) return false;
      if (deadline != null &&
          deadline.difference(DateTime.now()) <=
              const Duration(milliseconds: 250)) {
        return false;
      }

      final secondTimeout = _remainingBudget(deadline, timeout);
      if (probe.moovOffset != null) {
        final start = probe.moovOffset!;
        final capEnd = start + 1048575; // 最多补拉 1 MiB 的 moov
        final endByte =
            (probe.moovEnd != null && probe.moovEnd! - 1 < capEnd)
                ? probe.moovEnd! - 1
                : capEnd;
        if (endByte <= start) return false;
        final resp2 = await net.get(
          uri,
          headers: <String, String>{'Range': 'bytes=$start-$endByte'},
          type: NetResponseType.bytes,
          timeout: secondTimeout,
        );
        if (resp2.status != 206 && resp2.status != 200) return false;
        return hasMoovBoxAudio(resp2.bytes);
      }

      final total = _parseContentRangeTotal(response.headers);
      if (total != null && total <= response.bytes.length) {
        return false;
      }
      final tailRange = (total != null && total > 262144)
          ? 'bytes=${total - 262144}-${total - 1}'
          : 'bytes=-262144';
      final resp2 = await net.get(
        uri,
        headers: <String, String>{'Range': tailRange},
        type: NetResponseType.bytes,
        timeout: secondTimeout,
      );
      if (resp2.status != 206 && resp2.status != 200) return false;
      return hasTailMoovAudio(resp2.bytes);
    } catch (_) {
      return false;
    }
  }

  Future<MediaRequest> _resolveMv(
    MediaItem item,
    String vid,
    bool announce,
    bool audioOnly,
    bool Function() stopped, {
    Duration? linkBudget,
  }) async {
    if (_vid(vid).isEmpty) throw const QqLinkUnavailable('QQ 音乐 MV 标识无效');
    final deadline = linkBudget != null ? DateTime.now().add(linkBudget) : null;
    final session = _session;
    final payload = <String, Object?>{
      'comm': _pcComm(session),
      'req_0': {
        'module': 'music.stream.MvUrlProxy',
        'method': 'GetMvUrls',
        'param': {
          'vids': [vid],
          'request_type': 10003,
          'guid': _guid,
          'videoformat': 1,
          // Android-compatible MP4 rather than HEVC/Dolby variants.
          'format': 264,
          'dolby': 0,
          'use_new_domain': 1,
          'use_ipv6': 1,
        },
      },
    };
    try {
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _pcHeaders(session, attachCookie: true),
        body: jsonEncode(payload),
        timeout: deadline != null
            ? _remainingBudget(deadline, const Duration(milliseconds: 2200))
            : const Duration(seconds: 8),
      );
      final root = _tryDecodeMap(resp.text);
      final block = _asMap(root?['req_0']);
      final streams = _asMap(_asMap(block?['data'])?[vid]);
      final mp4 = streams?['mp4'];
      if (resp.status != 200 ||
          _toInt(root?['code']) != 0 ||
          _toInt(block?['code']) != 0 ||
          mp4 is! List) {
        throw const QqLinkUnavailable('未获取到 QQ 音乐 MV 播放信息');
      }
      final ranks = <String, int>{};
      bool restricted = false;
      for (final entry in mp4) {
        final stream = _asMap(entry);
        if (stream == null) continue;
        final code = _toInt(stream['code']);
        if (code == 1000) restricted = true;
        if (code != 0) continue;
        final format = _toInt(stream['format']);
        final level = _toInt(stream['filetype']);
        // Prefer AVC and ordinary HD over special high bitrate renditions.
        final codecRank = format == 264 ? 2 : (format == 0 ? 1 : 0);
        final tier = level > 0 && level <= 40 ? level : 0;
        for (final field in ['url', 'comm_url', 'freeflow_url']) {
          final urls = stream[field];
          if (urls is! List) continue;
          for (final value in urls) {
            if (value is! String || _isTrialUrl(value)) continue;
            // Keep the signed path and query byte-for-byte intact.
            final link = normalizeHttpsUrl(value);
            final uri = Uri.tryParse(link);
            if (uri == null ||
                uri.host.isEmpty ||
                uri.userInfo.isNotEmpty ||
                uri.scheme != 'https' ||
                uri.path.isEmpty) continue;
            final rank = codecRank * 1000 +
                tier * 10 +
                (field == 'freeflow_url' ? 0 : 2) +
                (value.startsWith('https://') ? 1 : 0);
            if (rank > (ranks[link] ?? -1)) ranks[link] = rank;
          }
        }
      }
      if (ranks.isEmpty) {
        if (restricted) {
          throw const QqLinkUnavailable('QQ 音乐未授权播放此 MV，请检查账号权限或地区限制');
        }
        throw const QqLinkUnavailable('QQ 音乐 MV 未返回可用播放地址');
      }
      final urls = ranks.keys.toList();
      urls.sort((a, b) => (ranks[b] ?? 0).compareTo(ranks[a] ?? 0));
      String best = '';
      for (var i = 0; i < urls.length && i < 3; i++) {
        if (stopped()) throw const QqLinkUnavailable('已停止点播');
        final probeTimeout = deadline != null
            ? _remainingBudget(deadline, const Duration(milliseconds: 1000))
            : const Duration(milliseconds: 1500);
        if (await _readable(
          urls[i],
          true,
          timeout: probeTimeout,
          stopped: stopped,
          deadline: deadline,
        )) {
          best = urls[i];
          break;
        }
      }
      if (best.isEmpty) {
        throw const QqLinkUnavailable('无法从 QQ 音乐 MV 读取音轨，请检查网络或播放权限');
      }
      final duration = _toInt(streams?['duration']);
      return MediaRequest(
        url: best,
        title: item.title,
        artist: item.author,
        coverUrl: item.coverUrl,
        durationSec:
            (duration > 0 ? duration : (item.durationSec ?? 240)).toDouble(),
        originUrl: _mvPage(vid),
        platform: audioOnly ? MediaPlatform.music : MediaPlatform.video,
        isVideo: !audioOnly,
        announce: announce,
      );
    } on QqLinkUnavailable {
      rethrow;
    } catch (_) {
      throw const QqLinkUnavailable('QQ 音乐 MV 请求失败');
    }
  }

  @override
  Future<MediaRequest> resolve(
    MediaItem item, {
    bool announce = true,
    Duration? linkBudget,
    bool Function()? cancelled,
  }) async {
    // Keep the two deadlines independent. A late audio response can neither
    // submit a request nor start a second MV lookup.
    final video =
        item.kind == MediaItemKind.mv || item.kind == MediaItemKind.video;
    var vid = video ? _vid(item.mediaId) : _vid(item.extra['mvVid']);
    bool stopped() => cancelled != null && cancelled();
    if (!video && !(vid.isNotEmpty && item.extra['mvOnly'] == true)) {
      var expired = false;
      var ready = false;
      final audio = _resolveAudio(
        item,
        announce: announce,
        linkBudget: linkBudget,
        onVideo: (String id) {
          if (!expired) vid = id;
        },
        onLinkReady: linkBudget == null
            ? null
            : () {
                ready = true;
              },
        expired: () => expired || stopped(),
      );
      try {
        if (linkBudget == null) return await audio;
        return await audio.timeout(linkBudget, onTimeout: () {
          if (ready) return audio;
          expired = true;
          throw const QqLinkUnavailable('3 秒内未获取到直链');
        });
      } on QqLinkUnavailable {
        if (vid.isEmpty || stopped()) rethrow;
      }
    }
    if (stopped()) throw const QqLinkUnavailable('已停止点播');
    final provider = mvAudioProvider;
    final audioOnly = !video && provider != null && provider();
    var mvExpired = false;
    final mv = _resolveMv(
      item,
      vid,
      announce,
      audioOnly,
      () => mvExpired || stopped(),
      linkBudget: linkBudget,
    );
    if (linkBudget == null) return mv;
    return mv.timeout(linkBudget, onTimeout: () {
      mvExpired = true;
      throw const QqLinkUnavailable('MV 直链获取超时');
    });
  }

  Future<MediaRequest> _resolveAudio(
    MediaItem item, {
    required bool announce,
    Duration? linkBudget,
    required void Function(String) onVideo,
    void Function()? onLinkReady,
    required bool Function() expired,
  }) async {
    final deadline = linkBudget != null ? DateTime.now().add(linkBudget) : null;
    var effectiveExtra = item.extra;
    var mediaMid = (effectiveExtra['mediaMid'] ?? '').toString().trim();
    if (mediaMid.isEmpty || effectiveExtra['lookupMv'] == true) {
      // 收藏夹/历史记录条目可能缺少 mediaMid，补查单曲详情以获取真实 media_mid 与音质信息
      try {
        final detail = await songDetailByMid(item.mediaId);
        if (detail != null) {
          effectiveExtra = detail.extra;
          mediaMid = (effectiveExtra['mediaMid'] ?? '').toString().trim();
        }
      } catch (_) {}
    }
    final vid = _vid(effectiveExtra['mvVid'] ?? item.extra['mvVid']);
    if (expired()) throw const QqLinkUnavailable('解析超时');
    if (vid.isNotEmpty) onVideo(vid);
    if (vid.isNotEmpty &&
        (effectiveExtra['mvOnly'] == true ||
            item.extra['lookupMv'] == true &&
                effectiveExtra['size128'] == null)) {
      throw const QqLinkUnavailable('仅提供 MV');
    }
    final resolvedMid = mediaMid.isNotEmpty ? mediaMid : item.mediaId;
    final chain = _filterAvailableQualities(
      _qualityFallbackChain(_preferredQuality),
      effectiveExtra,
    );

    String? resolvedUrl;
    _QqQualitySpec? resolvedSpec;
    var onlyTrial = false;
    for (var i = 0; i < chain.length; i++) {
      final spec = chain[i];
      if (expired()) throw const QqLinkUnavailable('解析超时');
      final vkeyTimeout = deadline != null
          ? _remainingBudget(deadline, const Duration(milliseconds: 1500))
          : const Duration(seconds: 6);
      final url = await _requestVkeyUrl(
        expired: expired,
        songMid: item.mediaId,
        singleFilename: spec.buildSingleFilename(resolvedMid),
        doubleFilename: spec.buildDoubleFilename(resolvedMid),
        requestTimeout: vkeyTimeout,
        onTrial: () {
          onlyTrial = true;
        },
      );
      if (url != null && url.isNotEmpty) {
        if (expired()) throw const QqLinkUnavailable('解析超时');
        final probeTimeout = deadline != null
            ? _remainingBudget(deadline, const Duration(milliseconds: 1200))
            : const Duration(milliseconds: 1500);
        if (!await _readable(
          url,
          false,
          timeout: probeTimeout,
          stopped: expired,
          deadline: deadline,
        )) {
          continue;
        }
        resolvedUrl = url;
        resolvedSpec = spec;
        break;
      }
    }

    if (resolvedUrl == null || resolvedSpec == null) {
      if (expired()) throw const QqLinkUnavailable('解析超时');
      final hint = onlyTrial || (item.fee > 0 && !authStore.isLoggedIn)
          ? '该 QQ 音乐曲目需要 VIP 权限（当前仅返回试听片段或无权限），请确认已登录有效会员账号'
          : '未获取到该 QQ 音乐曲目的可播放直链';
      throw QqLinkUnavailable(hint);
    }

    if (expired()) throw const QqLinkUnavailable('解析超时');
    if (onLinkReady != null) onLinkReady();
    String? lyrics;
    if (_includeLyrics) {
      final songId = _toInt(effectiveExtra['songId']);
      final pending = _fetchLyrics(songMid: item.mediaId, songId: songId);
      lyrics = onLinkReady == null
          ? await pending
          : await pending.timeout(const Duration(seconds: 2),
              onTimeout: () => null);
    }

    return MediaRequest(
      url: resolvedUrl,
      title: item.title,
      artist: item.author,
      coverUrl: item.coverUrl,
      durationSec: (item.durationSec ?? 240).toDouble(),
      originUrl: item.websiteUrl.isNotEmpty
          ? item.websiteUrl
          : Uri.https('y.qq.com', '/n/ryqq/songDetail/${item.mediaId}')
              .toString(),
      platform: MediaPlatform.qq,
      lyrics: lyrics,
      bitRate: resolvedSpec.bitRate,
      colorHex: '1E8E5A',
      announce: announce,
    );
  }

  Future<String?> _requestVkeyUrl({
    required String songMid,
    required String singleFilename,
    required String doubleFilename,
    Duration requestTimeout = const Duration(seconds: 6),
    bool Function()? expired,
    void Function()? onTrial,
  }) async {
    final s = _session;
    final uin = s != null && s.isValid ? s.musicId : '0';
    var sawTrial = false;

    // 通道 1：PC UrlGetVkey（双 media_mid）
    try {
      final payload = <String, Object?>{
        'comm': _pcComm(s),
        'music.vkey.GetVkey': <String, Object?>{
          'module': 'music.vkey.GetVkey',
          'method': 'UrlGetVkey',
          'param': <String, Object?>{
            'guid': _guid,
            'songmid': <String>[songMid],
            'songtype': <int>[0],
            'uin': uin,
            'loginflag': 1,
            'platform': '20',
            'filename': <String>[doubleFilename],
            'ctx': 0,
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u6.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _pcHeaders(s, attachCookie: s != null),
        body: jsonEncode(payload),
        timeout: requestTimeout,
      );
      final url =
          _extractVkeyUrl(_tryDecodeMap(resp.text), 'music.vkey.GetVkey');
      if (url != null && url.isNotEmpty) {
        if (_isTrialUrl(url)) {
          sawTrial = true;
        } else {
          return url;
        }
      }
    } catch (_) {}

    if (expired != null && expired()) return null;
    // 通道 2：GetEVkey / CgiGetEVkey（单 media_mid，可绕过部分 104003 无直链或试听回退）
    try {
      final evComm = <String, Object?>{
        'ct': 24,
        'cv': 0,
        'format': 'json',
        'uin': uin,
      };
      if (s != null && s.isValid) {
        evComm['authst'] = s.musicKey;
        evComm['tmeLoginType'] = s.loginType;
      }
      final payload = <String, Object?>{
        'comm': evComm,
        'req_0': <String, Object?>{
          'module': 'music.vkey.GetEVkey',
          'method': 'CgiGetEVkey',
          'param': <String, Object?>{
            'guid': _guid,
            'songmid': <String>[songMid],
            'songtype': <int>[0],
            'uin': uin,
            'loginflag': 1,
            'platform': '20',
            'filename': <String>[singleFilename],
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(s),
        body: jsonEncode(payload),
        timeout: requestTimeout,
      );
      final url = _extractVkeyUrl(_tryDecodeMap(resp.text), 'req_0');
      if (url != null && url.isNotEmpty) {
        if (_isTrialUrl(url)) {
          sawTrial = true;
        } else {
          return url;
        }
      }
    } catch (_) {}

    if (expired != null && expired()) return null;
    // 通道 3：vkey.GetVkeyServer / CgiGetVkey（单 media_mid 经典兜底）
    try {
      final payload = <String, Object?>{
        'comm': _genericComm(s),
        'req_0': <String, Object?>{
          'module': 'vkey.GetVkeyServer',
          'method': 'CgiGetVkey',
          'param': <String, Object?>{
            'guid': _guid,
            'songmid': <String>[songMid],
            'songtype': <int>[0],
            'uin': uin,
            'loginflag': 1,
            'platform': '20',
            'filename': <String>[singleFilename],
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(s),
        body: jsonEncode(payload),
        timeout: requestTimeout,
      );
      final url = _extractVkeyUrl(_tryDecodeMap(resp.text), 'req_0');
      if (url != null && url.isNotEmpty) {
        if (_isTrialUrl(url)) {
          sawTrial = true;
        } else {
          return url;
        }
      }
    } catch (_) {}

    if (sawTrial && onTrial != null) onTrial();
    return null;
  }

  Future<String?> _fetchLyrics({
    required String songMid,
    required int songId,
  }) async {
    try {
      final payload = <String, Object?>{
        'comm': _genericComm(_session),
        'req_0': <String, Object?>{
          'module': 'music.musichallSong.PlayLyricInfo',
          'method': 'GetPlayLyricInfo',
          'param': <String, Object?>{
            'songMID': songMid,
            'songID': songId,
            'trans': 0,
            'roma': 0,
            'crypt': 0,
            'qrc': 0,
          },
        },
      };
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: _genericHeaders(_session),
        body: jsonEncode(payload),
        timeout: const Duration(seconds: 10),
      );
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      final data = _asMap(req0?['data']);
      final rawLyric = (data?['lyric'] ?? '').toString().trim();
      if (rawLyric.isNotEmpty) {
        final decoded = _tryDecodeBase64Utf8(rawLyric);
        if (decoded.isNotEmpty) return decoded;
      }
    } catch (_) {}

    try {
      final uri = Uri.parse(
        'https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg',
      ).replace(
        queryParameters: <String, String>{
          'songmid': songMid,
          'format': 'json',
          'nobase64': '1',
          'g_tk': '5381',
        },
      );
      final resp = await net.get(
        uri,
        headers: const <String, String>{
          'user-agent': _ua,
          'referer': _yqqReferer,
        },
        timeout: const Duration(seconds: 10),
      );
      final root = _tryDecodeMap(resp.text);
      final rawLyric = (root?['lyric'] ?? '').toString().trim();
      if (rawLyric.isNotEmpty) return rawLyric;
    } catch (_) {}

    return null;
  }

  Map<String, Object?> _pcComm(QqSession? session) {
    final map = <String, Object?>{
      'ct': '19',
      'cv': '2276',
      '_channelid': '20',
      '_os_version': '6.2.9200-2',
      'patch': '118',
      'tmeAppID': 'qqmusic',
      'guid': _guid,
    };
    if (session != null && session.isValid) {
      map['uin'] = session.musicId;
      map['authst'] = session.musicKey;
      map['tmeLoginType'] = session.loginType;
    } else {
      map['uin'] = '0';
    }
    return map;
  }

  Map<String, Object?> _genericComm(QqSession? session) {
    final map = <String, Object?>{
      'ct': 11,
      'cv': 13020508,
      'v': 13020508,
      'tmeAppID': 'qqmusic',
      'format': 'json',
      'inCharset': 'utf-8',
      'outCharset': 'utf-8',
      'uid': _guid,
    };
    if (session != null && session.isValid) {
      map['qq'] = session.musicId;
      map['authst'] = session.musicKey;
      map['tmeLoginType'] = '${session.loginType}';
    } else {
      map['qq'] = '0';
    }
    return map;
  }

  Map<String, String> _pcHeaders(
    QqSession? session, {
    required bool attachCookie,
  }) {
    final headers = <String, String>{
      'user-agent': _ua,
      'referer': _yqqReferer,
      'content-type': 'application/json; charset=utf-8',
    };
    if (attachCookie && session != null && session.isValid) {
      headers['cookie'] = session.toCookieHeader();
    }
    return headers;
  }

  static List<_QqQualitySpec> _filterAvailableQualities(
    List<_QqQualitySpec> chain,
    Map<String, Object?> extra,
  ) {
    final hasSizeInfo = extra.containsKey('sizeFlac') ||
        extra.containsKey('size320') ||
        extra.containsKey('size128');
    if (!hasSizeInfo) return chain;
    final filtered = <_QqQualitySpec>[];
    for (var i = 0; i < chain.length; i++) {
      final q = chain[i];
      if (q.key == 'flac' && _toInt(extra['sizeFlac']) <= 0) continue;
      if (q.key == '320' && _toInt(extra['size320']) <= 0) continue;
      if (q.key == '128' && _toInt(extra['size128']) <= 0) continue;
      filtered.add(q);
    }
    return filtered.isEmpty ? chain : filtered;
  }

  static bool _isTrialUrl(String url) {
    final upper = url.toUpperCase();
    return upper.contains('/RS02') || upper.contains('RS0200');
  }

  Map<String, String> _genericHeaders(QqSession? session) {
    final headers = <String, String>{
      'user-agent': _ua,
      'referer': _yqqReferer,
      'content-type': 'application/json; charset=utf-8',
    };
    if (session != null && session.isValid) {
      headers['cookie'] = session.toCookieHeader();
    }
    return headers;
  }

  static List<_QqQualitySpec> _qualityFallbackChain(String preferred) {
    final idx = _qualities.indexWhere((_QqQualitySpec q) => q.key == preferred);
    if (idx < 0) return _qualities.sublist(1);
    return _qualities.sublist(idx);
  }

  static String? _extractVkeyUrl(Map<String, Object?>? root, String key) {
    final block = _asMap(root?[key]);
    final data = _asMap(block?['data']);
    if (data == null) return null;
    final midurlinfo = data['midurlinfo'];
    if (midurlinfo is! List || midurlinfo.isEmpty) return null;
    final first = _asMap(midurlinfo[0]);
    if (first == null ||
        _toInt(first['result']) != 0 ||
        _toInt(block?['code']) != 0 ||
        _toInt(root?['code']) != 0) return null;
    final purl = (first['purl'] ?? '').toString().trim();
    if (purl.isEmpty) return null;
    if (purl.startsWith('http://') || purl.startsWith('https://')) {
      return normalizeHttpsUrl(purl);
    }
    var base = _defaultCdn;
    final sip = data['sip'];
    if (sip is List) {
      for (var i = 0; i < sip.length; i++) {
        final candidate = (sip[i] ?? '').toString().trim();
        if (candidate.startsWith('https://')) {
          base = candidate;
          break;
        }
      }
      if (base == _defaultCdn && sip.isNotEmpty) {
        final firstSip = (sip[0] ?? '').toString().trim();
        if (firstSip.isNotEmpty) base = normalizeHttpsUrl(firstSip);
      }
    }
    if (!base.endsWith('/') && !purl.startsWith('/')) {
      return '$base/$purl';
    }
    return '$base$purl';
  }

  static List<MediaItem> _parseSongList(List<Object?> rawList) {
    final out = <MediaItem>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = _asMap(rawList[i]);
      if (item == null) continue;
      final parsed = _parseSingleSong(item);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  static MediaItem? _parseSingleSong(Map<String, Object?> raw) {
    final mid = '${raw['mid'] ?? raw['songmid'] ?? ''}'.trim();
    if (mid.isEmpty) return null;
    final songId = _toInt(raw['id'] ?? raw['songid']);
    final title =
        _cleanHtml('${raw['name'] ?? raw['title'] ?? raw['songname'] ?? ''}');
    if (title.isEmpty) return null;

    final fileMap = _asMap(raw['file']);
    final mv = _asMap(raw['mv']);
    var vid = _vid(mv?['vid']);
    if (vid.isEmpty) vid = _vid(mv?['v_id']);
    if (vid.isEmpty) vid = _vid(raw['vid']);
    if (vid.isEmpty) vid = _vid(raw['mvvid']);
    if (vid.isEmpty) vid = _vid(raw['v_id']);
    final noAudioFiles = fileMap != null &&
        fileMap.containsKey('size_128mp3') &&
        fileMap.containsKey('size_320mp3') &&
        _toInt(fileMap['size_128mp3']) == 0 &&
        _toInt(fileMap['size_320mp3']) == 0 &&
        _toInt(fileMap['size_flac']) == 0 &&
        _toInt(fileMap['size_96aac']) == 0;
    final mediaMid =
        '${fileMap?['media_mid'] ?? raw['strMediaMid'] ?? mid}'.trim();

    final albumMap = _asMap(raw['album']);
    final albumMid = '${albumMap?['mid'] ?? raw['albummid'] ?? ''}'.trim();
    final albumName =
        _cleanHtml('${albumMap?['name'] ?? raw['albumname'] ?? ''}');

    final singers = raw['singer'];
    final artistNames = <String>[];
    if (singers is List) {
      for (var i = 0; i < singers.length; i++) {
        final sMap = _asMap(singers[i]);
        final sName = _cleanHtml('${sMap?['name'] ?? ''}');
        if (sName.isNotEmpty) artistNames.add(sName);
      }
    }
    final artist = artistNames.isEmpty ? '未知歌手' : artistNames.join(' / ');
    final interval = _toInt(raw['interval']);
    final payMap = _asMap(raw['pay']);
    final payPlay = _toInt(payMap?['pay_play'] ?? payMap?['payplay']);

    final coverUrl = albumMid.isEmpty
        ? ''
        : Uri.https(
            'y.gtimg.cn',
            '/music/photo_new/T002R300x300M000$albumMid.jpg',
          ).toString();

    return MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: mid,
      title: title,
      subtitle: albumName,
      author: artist,
      coverUrl: coverUrl,
      websiteUrl: Uri.https('y.qq.com', '/n/ryqq/songDetail/$mid').toString(),
      durationSec: interval > 0 ? interval : null,
      fee: payPlay > 0 ? 1 : 0,
      extra: <String, Object?>{
        if (vid.isNotEmpty) 'mvVid': vid,
        if (noAudioFiles && vid.isNotEmpty) 'mvOnly': true,
        if (noAudioFiles && vid.isEmpty) 'lookupMv': true,
        'mediaMid': mediaMid.isEmpty ? mid : mediaMid,
        'songId': songId,
        if (fileMap != null) 'sizeFlac': _toInt(fileMap['size_flac']),
        if (fileMap != null) 'size320': _toInt(fileMap['size_320mp3']),
        if (fileMap != null) 'size128': _toInt(fileMap['size_128mp3']),
      },
    );
  }

  static String _tryDecodeBase64Utf8(String raw) {
    try {
      final cleaned = raw.replaceAll('\n', '').replaceAll('\r', '').trim();
      final bytes = base64Decode(cleaned);
      return utf8.decode(bytes, allowMalformed: true).trim();
    } catch (_) {
      return raw;
    }
  }

  static Map<String, Object?>? _tryDecodeMap(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } catch (_) {
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start >= 0 && end > start) {
        try {
          final decoded = jsonDecode(text.substring(start, end + 1));
          if (decoded is Map) return Map<String, Object?>.from(decoded);
        } catch (_) {}
      }
    }
    return null;
  }

  static Map<String, Object?>? _asMap(Object? raw) {
    if (raw is Map) return Map<String, Object?>.from(raw);
    return null;
  }

  static int _toInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is double) return raw.round();
    return int.tryParse('${raw ?? ''}') ?? 0;
  }

  static String _cleanHtml(String raw) {
    return raw
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .trim();
  }
}

class QqLinkUnavailable implements Exception {
  const QqLinkUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}
