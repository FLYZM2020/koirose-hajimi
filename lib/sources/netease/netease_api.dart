import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/media_item.dart';
import '../bilibili/login.dart';
import 'weapi.dart';

/// 网易云接口异常（风控、超时或接口返回错误码）。
class NeteaseApiException implements Exception {
  const NeteaseApiException(this.message, {this.code});

  final String message;
  final int? code;

  @override
  String toString() => message;
}

/// 网易云歌词原始响应。
class NeteaseLyricData {
  const NeteaseLyricData({
    this.original = '',
    this.translated = '',
  });

  final String original;
  final String translated;
}

/// 网易云 MV 详情摘要。
class NeteaseMvDetail {
  const NeteaseMvDetail({
    required this.id,
    required this.title,
    required this.author,
    required this.coverUrl,
    required this.durationSec,
  });

  final String id;
  final String title;
  final String author;
  final String coverUrl;
  final int durationSec;
}

/// 网易云音乐直连接口客户端（不走代理，不带 Cookie，见 07-media-station.md 第 4.1 节）。
class NeteaseQrCheckResult {
  const NeteaseQrCheckResult({
    required this.code,
    this.message = '',
    this.nickname = '',
    this.headers = const <String, String>{},
  });
  final int code;
  final String message;
  final String nickname;
  final Map<String, String> headers;
}

class NeteaseAccountInfo {
  const NeteaseAccountInfo({
    this.userId = '',
    this.nickname = '',
    this.avatarUrl = '',
  });
  final String userId;
  final String nickname;
  final String avatarUrl;
}

class NeteaseApi {
  NeteaseApi({
    required this.net,
    required this.crypto,
    String? Function()? cookieProvider,
    this.timeout = const Duration(seconds: 5),
  }) : _cookieProvider = cookieProvider;

  final NetHost net;
  final CryptoHost crypto;
  final String? Function()? _cookieProvider;
  final Duration timeout;

  static const int typeSong = 1;
  static const int typeAlbum = 10;
  static const int typePlaylist = 1000;
  static const int typeMv = 1004;

  static const Map<String, String> _baseHeaders = <String, String>{
    'Referer': 'https://music.163.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/117.0.0.0 Safari/537.36',
  };

  /// 搜索单曲、专辑、歌单或 MV；单曲自动用 `/api/song/detail` 补全字段。
  Future<MediaSearchPage> search(
    String keyword, {
    required int type,
    int limit = 100,
    int batch = 1,
  }) async {
    final safeBatch = batch < 1 ? 1 : batch;
    final offset = limit * (safeBatch - 1);
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/search/get'),
      <String, Object?>{
        's': keyword,
        'type': type,
        'limit': limit,
        'offset': '$offset',
      },
    );

    final result = _asMap(data['result']);
    if (result == null) {
      return MediaSearchPage(
        items: const <MediaItem>[],
        totalCount: 0,
        batch: safeBatch,
        hasMore: false,
      );
    }

    if (type == typeSong) {
      final rawSongs = _asList(result['songs']);
      final total = _asInt(result['songCount']) ?? rawSongs.length;
      final ids = <String>[];
      for (var i = 0; i < rawSongs.length; i++) {
        final s = _asMap(rawSongs[i]);
        final id = s?['id']?.toString() ?? '';
        if (id.isNotEmpty) ids.add(id);
      }
      final items = ids.isEmpty ? const <MediaItem>[] : await songDetails(ids);
      return MediaSearchPage(
        items: items,
        totalCount: total,
        batch: safeBatch,
        hasMore: offset + rawSongs.length < total && rawSongs.isNotEmpty,
      );
    }

    if (type == typePlaylist) {
      final raw = _asList(result['playlists']);
      final total = _asInt(result['playlistCount']) ?? raw.length;
      final items = <MediaItem>[];
      for (var i = 0; i < raw.length; i++) {
        final m = _asMap(raw[i]);
        if (m == null) continue;
        final id = (m['id'] ?? '').toString();
        if (id.isEmpty) continue;
        final creator = _asMap(m['creator']);
        items.add(
          MediaItem(
            source: MediaSourceId.netease,
            kind: MediaItemKind.playlist,
            mediaId: id,
            title: (m['name'] ?? '').toString(),
            author: (creator?['nickname'] ?? '').toString(),
            coverUrl: normalizeHttpsUrl((m['coverImgUrl'] ?? '').toString()),
            websiteUrl: 'https://music.163.com/#/playlist?id=$id',
            trackCount: _asInt(m['trackCount']),
          ),
        );
      }
      return MediaSearchPage(
        items: items,
        totalCount: total,
        batch: safeBatch,
        hasMore: offset + raw.length < total && raw.isNotEmpty,
      );
    }

    if (type == typeAlbum) {
      final raw = _asList(result['albums']);
      final total = _asInt(result['albumCount']) ?? raw.length;
      final items = <MediaItem>[];
      for (var i = 0; i < raw.length; i++) {
        final m = _asMap(raw[i]);
        if (m == null) continue;
        final id = (m['id'] ?? '').toString();
        if (id.isEmpty) continue;
        final artist = _asMap(m['artist']);
        items.add(
          MediaItem(
            source: MediaSourceId.netease,
            kind: MediaItemKind.album,
            mediaId: id,
            title: (m['name'] ?? '').toString(),
            author: (artist?['name'] ?? '').toString(),
            coverUrl: normalizeHttpsUrl((m['picUrl'] ?? '').toString()),
            websiteUrl: 'https://music.163.com/#/album?id=$id',
            trackCount: _asInt(m['size']),
          ),
        );
      }
      return MediaSearchPage(
        items: items,
        totalCount: total,
        batch: safeBatch,
        hasMore: offset + raw.length < total && raw.isNotEmpty,
      );
    }

    // MV (1004)
    final raw = _asList(result['mvs']);
    final total = _asInt(result['mvCount']) ?? raw.length;
    final items = <MediaItem>[];
    for (var i = 0; i < raw.length; i++) {
      final m = _asMap(raw[i]);
      if (m == null) continue;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      final durMs = _asInt(m['duration']);
      items.add(
        MediaItem(
          source: MediaSourceId.netease,
          kind: MediaItemKind.mv,
          mediaId: id,
          title: (m['name'] ?? '').toString(),
          author: (m['artistName'] ?? '').toString(),
          coverUrl: normalizeHttpsUrl((m['cover'] ?? '').toString()),
          websiteUrl: 'https://music.163.com/#/mv?id=$id',
          durationSec: durMs != null && durMs > 0 ? (durMs / 1000).round() : null,
          isVideo: true,
        ),
      );
    }
    return MediaSearchPage(
      items: items,
      totalCount: total,
      batch: safeBatch,
      hasMore: offset + raw.length < total && raw.isNotEmpty,
    );
  }

  /// 批量获取歌曲详情（每次最多 100 个 ID）。
  Future<List<MediaItem>> songDetails(List<String> ids) async {
    if (ids.isEmpty) return const <MediaItem>[];
    final out = <MediaItem>[];
    for (var start = 0; start < ids.length; start += 100) {
      final end = start + 100 > ids.length ? ids.length : start + 100;
      final chunk = ids.sublist(start, end);
      final encodedIds = '[${chunk.join(',')}]';
      final uri = Uri.parse(
        'https://music.163.com/api/song/detail?ids=${Uri.encodeQueryComponent(encodedIds)}',
      );
      final data = await _getJson(uri);
      final songs = _asList(data['songs']);
      for (var i = 0; i < songs.length; i++) {
        final s = _asMap(songs[i]);
        if (s != null) {
          out.add(mapSongDetail(s));
        }
      }
    }
    return out;
  }

  /// 获取歌单详情与曲目。
  Future<MediaCollectionDetail> playlistDetail(String id) async {
    final uri = Uri.parse(
      'https://music.163.com/api/v6/playlist/detail?id=${Uri.encodeQueryComponent(id)}&n=100000&s=8',
    );
    final data = await _getJson(uri);
    final pl = _asMap(data['playlist']);
    if (pl == null) {
      throw NeteaseApiException(MediaStationL10n.t('歌单不存在或已删除'));
    }
    final creator = _asMap(pl['creator']);
    final plId = (pl['id'] ?? id).toString();
    final item = MediaItem(
      source: MediaSourceId.netease,
      kind: MediaItemKind.playlist,
      mediaId: plId,
      title: (pl['name'] ?? '').toString(),
      author: (creator?['nickname'] ?? '').toString(),
      coverUrl: normalizeHttpsUrl((pl['coverImgUrl'] ?? '').toString()),
      websiteUrl: 'https://music.163.com/#/playlist?id=$plId',
      trackCount: _asInt(pl['trackCount']),
    );

    final rawTracks = _asList(pl['tracks']);
    final tracks = <MediaItem>[];
    for (var i = 0; i < rawTracks.length; i++) {
      final t = _asMap(rawTracks[i]);
      if (t != null) {
        tracks.add(mapSongDetail(t));
      }
    }

    final rawTrackIds = _asList(pl['trackIds']);
    final trackIds = <String>[];
    for (var i = 0; i < rawTrackIds.length; i++) {
      final tid = _asMap(rawTrackIds[i])?['id']?.toString() ?? '';
      if (tid.isNotEmpty) trackIds.add(tid);
    }

    return MediaCollectionDetail(
      item: item,
      tracks: tracks,
      description: (pl['description'] ?? '').toString(),
      trackIds: trackIds,
    );
  }

  /// 获取专辑详情与曲目。
  Future<MediaCollectionDetail> albumDetail(String id) async {
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/v1/album/$id'),
      const <String, Object?>{'csrf_token': ''},
    );
    final album = _asMap(data['album']);
    if (album == null) {
      throw NeteaseApiException(MediaStationL10n.t('专辑不存在或已删除'));
    }
    final artist = _asMap(album['artist']);
    final albumId = (album['id'] ?? id).toString();
    final item = MediaItem(
      source: MediaSourceId.netease,
      kind: MediaItemKind.album,
      mediaId: albumId,
      title: (album['name'] ?? '').toString(),
      author: (artist?['name'] ?? '').toString(),
      coverUrl: normalizeHttpsUrl((album['picUrl'] ?? '').toString()),
      websiteUrl: 'https://music.163.com/#/album?id=$albumId',
      trackCount: _asInt(album['size']),
    );

    final rawSongs = _asList(data['songs']);
    final tracks = <MediaItem>[];
    for (var i = 0; i < rawSongs.length; i++) {
      final s = _asMap(rawSongs[i]);
      if (s != null) {
        tracks.add(mapSongDetail(s));
      }
    }

    return MediaCollectionDetail(
      item: item,
      tracks: tracks,
      description: (album['description'] ?? '').toString(),
    );
  }

  /// 获取 MV 播放地址。
  Future<String> mvUrl(String id) async {
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/song/enhance/play/mv/url'),
      <String, Object?>{
        'id': int.tryParse(id) ?? id,
        'r': 1080,
        'csrf_token': '',
      },
    );
    final inner = _asMap(data['data']);
    final url = (inner?['url'] ?? '').toString().trim();
    if (url.isEmpty) {
      throw NeteaseApiException(MediaStationL10n.t('获取 MV 播放地址失败'));
    }
    return url;
  }

  /// 获取 MV 详情（用于补全搜索结果缺失的时长等字段）。
  Future<NeteaseMvDetail> mvDetail(String id) async {
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/v1/mv/detail'),
      <String, Object?>{'id': int.tryParse(id) ?? id},
    );
    final inner = _asMap(data['data']);
    if (inner == null) {
      throw NeteaseApiException(MediaStationL10n.t('获取 MV 详情失败'));
    }
    final durMs = _asInt(inner['duration']) ?? 0;
    return NeteaseMvDetail(
      id: (inner['id'] ?? id).toString(),
      title: (inner['name'] ?? '').toString(),
      author: (inner['artistName'] ?? '').toString(),
      coverUrl: normalizeHttpsUrl((inner['cover'] ?? '').toString()),
      durationSec: durMs > 0 ? (durMs / 1000).round() : 0,
    );
  }

  /// 获取单曲原文与翻译歌词。
  Future<NeteaseLyricData> lyric(String id) async {
    final uri = Uri.parse(
      'https://music.163.com/api/song/lyric?id=${Uri.encodeQueryComponent(id)}&tv=-1&lv=-1&kv=-1&rv=-1',
    );
    final data = await _getJson(uri);
    final lrc = _asMap(data['lrc']);
    final tlyric = _asMap(data['tlyric']);
    return NeteaseLyricData(
      original: (lrc?['lyric'] ?? '').toString(),
      translated: (tlyric?['lyric'] ?? '').toString(),
    );
  }

  Future<String> createQrKey() async {
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/login/qrcode/unikey'),
      const <String, Object?>{'type': 1, 'csrf_token': ''},
    );
    final key = (data['unikey'] ?? '').toString().trim();
    if (key.isEmpty) throw const NeteaseApiException('获取网易云登录二维码失败');
    return key;
  }

  Future<NeteaseQrCheckResult> checkQrStatus(String unikey) async {
    final encrypted = await NeteaseWeapi.encrypt(
      <String, Object?>{'key': unikey, 'type': 1, 'csrf_token': ''},
      crypto,
    );
    final body = NeteaseWeapi.encodeFormBody(encrypted);
    final resp = await net.post(
      Uri.parse('https://music.163.com/weapi/login/qrcode/client/login'),
      headers: _buildHeaders(isForm: true, includeCookie: false),
      body: body,
      type: NetResponseType.text,
      timeout: const Duration(seconds: 10),
    );
    Map<String, Object?>? map;
    if (resp.text.trim().isNotEmpty) {
      try { map = _asMap(jsonDecode(resp.text)); } catch (_) {}
    }
    return NeteaseQrCheckResult(
      code: _asInt(map?['code']) ?? -1,
      message: (map?['message'] ?? map?['msg'] ?? '').toString().trim(),
      nickname: (map?['nickname'] ?? '').toString().trim(),
      headers: resp.headers,
    );
  }

  Future<NeteaseAccountInfo> accountInfo() async {
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/nuser/account/get'),
      const <String, Object?>{'csrf_token': ''},
    );
    final profile = _asMap(data['profile']);
    final account = _asMap(data['account']);
    final uid = (profile?['userId'] ?? account?['id'] ?? '').toString().trim();
    return NeteaseAccountInfo(
      userId: uid,
      nickname: (profile?['nickname'] ?? '').toString().trim(),
      avatarUrl: normalizeHttpsUrl((profile?['avatarUrl'] ?? '').toString()),
    );
  }

  Future<List<MediaItem>> userPlaylists(String uid, {int limit = 100}) async {
    final safeUid = int.tryParse(uid.trim()) ?? uid.trim();
    final data = await _postWeapi(
      Uri.parse('https://music.163.com/weapi/user/playlist'),
      <String, Object?>{
        'uid': safeUid,
        'limit': limit,
        'offset': 0,
        'includeVideo': true,
        'csrf_token': '',
      },
    );
    final raw = _asList(data['playlist']);
    final items = <MediaItem>[];
    for (var i = 0; i < raw.length; i++) {
      final m = _asMap(raw[i]);
      if (m == null) continue;
      final id = (m['id'] ?? '').toString();
      if (id.isEmpty) continue;
      final creator = _asMap(m['creator']);
      items.add(MediaItem(
        source: MediaSourceId.netease,
        kind: MediaItemKind.playlist,
        mediaId: id,
        title: (m['name'] ?? '').toString(),
        author: (creator?['nickname'] ?? '').toString(),
        coverUrl: normalizeHttpsUrl((m['coverImgUrl'] ?? '').toString()),
        websiteUrl: 'https://music.163.com/#/playlist?id=$id',
        trackCount: _asInt(m['trackCount']),
      ));
    }
    return items;
  }

  /// 将 `/api/song/detail` 或歌单/专辑内单曲 JSON 映射为 [MediaItem]。
  static MediaItem mapSongDetail(Map<String, Object?> song) {
    final id = (song['id'] ?? '').toString();
    final name = (song['name'] ?? '').toString();

    final transNames = _asList(song['transNames']);
    final tns = _asList(song['tns']);
    final alias = _asList(song['alias']);
    final alia = _asList(song['alia']);
    var subtitle = '';
    if (transNames.isNotEmpty) {
      subtitle = transNames.first.toString();
    } else if (tns.isNotEmpty) {
      subtitle = tns.first.toString();
    } else if (alias.isNotEmpty) {
      subtitle = alias.first.toString();
    } else if (alia.isNotEmpty) {
      subtitle = alia.first.toString();
    }

    final album = _asMap(song['album']) ?? _asMap(song['al']);
    final rawCover = (album?['picUrl'] ?? album?['blurPicUrl'] ?? '').toString();

    final artists = _asList(song['artists']);
    final ar = _asList(song['ar']);
    final artistList = artists.isNotEmpty ? artists : ar;
    var author = '';
    if (artistList.isNotEmpty) {
      final firstArtist = _asMap(artistList.first);
      author = (firstArtist?['name'] ?? '').toString();
    }

    final durMs = _asInt(song['duration']) ?? _asInt(song['dt']) ?? 0;
    final fee = _asInt(song['fee']) ?? 0;
    final noCopyright = song['noCopyrightRcmd'] != null;

    return MediaItem(
      source: MediaSourceId.netease,
      kind: MediaItemKind.song,
      mediaId: id,
      title: name,
      subtitle: subtitle,
      author: author,
      coverUrl: normalizeHttpsUrl(rawCover),
      websiteUrl: 'https://music.163.com/#/song?id=$id',
      durationSec: durMs > 0 ? (durMs / 1000).round() : 0,
      fee: fee,
      noCopyright: noCopyright,
    );
  }

  Map<String, String> _buildHeaders({bool isForm = false, bool includeCookie = true}) {
    final headers = <String, String>{
      'Referer': _baseHeaders['Referer']!,
      'User-Agent': _baseHeaders['User-Agent']!,
    };
    if (isForm) headers['Content-Type'] = 'application/x-www-form-urlencoded';
    final baseCookie = 'os=pc; appver=3.0.18.203152';
    if (includeCookie) {
      final cookie = _cookieProvider != null ? _cookieProvider() : null;
      if (cookie != null && cookie.trim().isNotEmpty) {
        headers['Cookie'] = cookie.contains('appver=') ? cookie.trim() : '$baseCookie; ${cookie.trim()}';
      } else {
        headers['Cookie'] = baseCookie;
      }
    } else {
      headers['Cookie'] = baseCookie;
    }
    return headers;
  }

  Future<Map<String, Object?>> _getJson(Uri uri) {
    return _withTimeoutRetry(() async {
      final resp = await net.get(uri, headers: _buildHeaders(), type: NetResponseType.text, timeout: timeout);
      return _decodeAndCheck(resp);
    });
  }

  Future<Map<String, Object?>> _postWeapi(Uri uri, Map<String, Object?> payload) async {
    final encrypted = await NeteaseWeapi.encrypt(payload, crypto);
    final body = NeteaseWeapi.encodeFormBody(encrypted);
    return _withTimeoutRetry(() async {
      final resp = await net.post(uri, headers: _buildHeaders(isForm: true), body: body, type: NetResponseType.text, timeout: timeout);
      return _decodeAndCheck(resp);
    });
  }

  Future<T> _withTimeoutRetry<T>(Future<T> Function() action) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return await action();
      } catch (e) {
        if (e is TimeoutException) {
          if (attempt == 1) {
            throw NeteaseApiException(MediaStationL10n.t('网易云请求超时，请稍后重试'));
          }
          continue;
        }
        rethrow;
      }
    }
    throw NeteaseApiException(MediaStationL10n.t('网易云请求超时，请稍后重试'));
  }

  Map<String, Object?> _decodeAndCheck(NetResponse resp) {
    Map<String, Object?>? map;
    if (resp.text.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.text);
        map = _asMap(decoded);
      } catch (_) {}
    }

    final code = _asInt(map?['code']);
    if (code == -462 || code == -460 || code == 460) {
      throw NeteaseApiException(
        MediaStationL10n.t('网易云风控校验，请稍后重试'),
        code: code,
      );
    }

    if (resp.status < 200 || resp.status >= 300) {
      throw NeteaseApiException(
        MediaStationL10n.trf(
          '网易云请求失败（HTTP {status}）',
          <String, String>{'status': '${resp.status}'},
        ),
        code: resp.status,
      );
    }

    if (map == null) {
      throw NeteaseApiException(MediaStationL10n.t('网易云响应格式异常'));
    }

    if (code != 200) {
      final msg = (map['message'] ?? map['msg'] ?? '').toString().trim();
      throw NeteaseApiException(
        msg.isEmpty
            ? MediaStationL10n.trf(
                '网易云接口返回错误（{code}）',
                <String, String>{'code': '$code'},
              )
            : msg,
        code: code,
      );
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

abstract final class NeteaseQrPollStatus {
  static const String waiting = 'waiting';
  static const String scanned = 'scanned';
  static const String expired = 'expired';
  static const String success = 'success';
}

class NeteaseAccount {
  const NeteaseAccount({
    this.token = '',
    this.csrf = '',
    this.rawHeader = '',
    this.userId = '',
    this.nickname = '',
    this.avatarUrl = '',
  });
  final String token;
  final String csrf;
  final String rawHeader;
  final String userId;
  final String nickname;
  final String avatarUrl;

  bool get isLoggedIn => token.isNotEmpty;

  String toSessionHeader() {
    if (!isLoggedIn) return '';
    if (rawHeader.isNotEmpty) {
      return rawHeader.contains('os=') ? rawHeader : '$rawHeader; os=pc';
    }
    final parts = <String>['MUSIC_U=$token', 'os=pc'];
    if (csrf.isNotEmpty) parts.add('__csrf=$csrf');
    return parts.join('; ');
  }

  NeteaseAccount copyWith({
    String? token, String? csrf, String? rawHeader,
    String? userId, String? nickname, String? avatarUrl,
  }) => NeteaseAccount(
    token: token ?? this.token,
    csrf: csrf ?? this.csrf,
    rawHeader: rawHeader ?? this.rawHeader,
    userId: userId ?? this.userId,
    nickname: nickname ?? this.nickname,
    avatarUrl: avatarUrl ?? this.avatarUrl,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'token': token, 'csrf': csrf, 'rawHeader': rawHeader,
    'userId': userId, 'nickname': nickname, 'avatarUrl': avatarUrl,
  };

  static NeteaseAccount fromJson(Map<String, Object?> json) => NeteaseAccount(
    token: (json['token'] ?? '').toString(),
    csrf: (json['csrf'] ?? '').toString(),
    rawHeader: (json['rawHeader'] ?? '').toString(),
    userId: (json['userId'] ?? '').toString(),
    nickname: (json['nickname'] ?? '').toString(),
    avatarUrl: (json['avatarUrl'] ?? '').toString(),
  );
}

class NeteaseQrGenerateResult {
  const NeteaseQrGenerateResult({required this.unikey, required this.qrUrl});
  final String unikey;
  final String qrUrl;
}

class NeteaseQrPollOutcome {
  const NeteaseQrPollOutcome({required this.status, required this.message, this.account});
  final String status;
  final String message;
  final NeteaseAccount? account;
}

class NeteaseAuthStore extends ChangeNotifier {
  NeteaseAuthStore({required this.storage, required this.ui, this.settings});
  static const String accountStorageKey = 'netease.account';
  final StorageHost storage;
  final UiHost ui;
  final RoseSettings? settings;
  NeteaseAccount? _account;
  bool _disposed = false;

  NeteaseAccount? get account => _account;
  bool get isLoggedIn => _account != null && _account!.isLoggedIn;
  String get nickname => _account?.nickname ?? '';
  String get userId => _account?.userId ?? '';

  void load() {
    final raw = storage.get<Object?>(accountStorageKey);
    if (raw is Map) {
      final map = <String, Object?>{};
      raw.forEach((Object? k, Object? v) { if (k != null) map[k.toString()] = v; });
      final parsed = NeteaseAccount.fromJson(map);
      if (parsed.isLoggedIn) _account = parsed;
    }
    syncSettingsDescription();
  }

  String? cookieHeader() {
    if (_account == null || !_account!.isLoggedIn) return null;
    final h = _account!.toSessionHeader();
    return h.isEmpty ? null : h;
  }

  Future<NeteaseQrGenerateResult> generateQr(NeteaseApi api) async {
    final unikey = await api.createQrKey();
    return NeteaseQrGenerateResult(unikey: unikey, qrUrl: 'https://music.163.com/login?codekey=$unikey');
  }

  Future<NeteaseQrPollOutcome> pollQr(String unikey, {required NeteaseApi api}) async {
    final resp = await api.checkQrStatus(unikey);
    if (resp.code == 801) return const NeteaseQrPollOutcome(status: NeteaseQrPollStatus.waiting, message: '请使用网易云音乐 App 扫码登录');
    if (resp.code == 802) {
      final nick = resp.nickname.isNotEmpty ? '（${resp.nickname}）' : '';
      return NeteaseQrPollOutcome(status: NeteaseQrPollStatus.scanned, message: '已扫码$nick，请在手机端确认登录');
    }
    if (resp.code == 800) return const NeteaseQrPollOutcome(status: NeteaseQrPollStatus.expired, message: '二维码已过期，正在刷新…');
    if (resp.code == 803) {
      final pairs = BilibiliAuthStore.parseSetCookieHeader(resp.headers);
      final token = pairs['MUSIC_U'] ?? '';
      if (token.isEmpty) throw const NeteaseApiException('未获取到网易云登录会话');
      final parts = <String>[];
      pairs.forEach((String k, String v) { if (v.isNotEmpty) parts.add('$k=$v'); });
      final saved = await _finalizeLogin(token: token, csrf: pairs['__csrf'] ?? '', rawHeader: parts.join('; '), api: api);
      return NeteaseQrPollOutcome(status: NeteaseQrPollStatus.success, message: '登录成功', account: saved);
    }
    throw NeteaseApiException(resp.message.isNotEmpty ? resp.message : '扫码登录失败（${resp.code}）', code: resp.code);
  }

  Future<NeteaseAccount> loginWithCookieString(String raw, {required NeteaseApi api}) async {
    final parsed = BilibiliAuthStore.parseCookieString(raw);
    final token = parsed['MUSIC_U'] ?? '';
    if (token.isEmpty) throw const FormatException('Cookie 中缺少 MUSIC_U');
    return _finalizeLogin(token: token, csrf: parsed['__csrf'] ?? '', rawHeader: raw.trim(), api: api, verify: true);
  }

  Future<void> logout() async {
    _account = null;
    await storage.remove(accountStorageKey);
    syncSettingsDescription();
    _notify();
    ui.toast('已退出网易云音乐账号');
  }

  Future<NeteaseAccount> _finalizeLogin({
    required String token, required String csrf, required String rawHeader,
    required NeteaseApi api, bool verify = false,
  }) async {
    final prev = _account;
    _account = NeteaseAccount(token: token, csrf: csrf, rawHeader: rawHeader);
    String userId = '', nickname = '', avatarUrl = '';
    try {
      final info = await api.accountInfo();
      if (verify && info.userId.isEmpty) {
        _account = prev;
        throw const FormatException('Cookie 无效或已过期，请重新复制');
      }
      userId = info.userId; nickname = info.nickname; avatarUrl = info.avatarUrl;
    } catch (e) {
      if (verify) { _account = prev; rethrow; }
    }
    final saved = _account!.copyWith(userId: userId, nickname: nickname, avatarUrl: avatarUrl);
    _account = saved;
    await storage.set(accountStorageKey, saved.toJson());
    syncSettingsDescription();
    _notify();
    final label = nickname.isNotEmpty ? nickname : userId;
    ui.toast('网易云音乐登录成功${label.isNotEmpty ? "：$label" : ""}');
    return saved;
  }

  void syncSettingsDescription() {
    if (settings == null) return;
    if (isLoggedIn) {
      final name = nickname.isNotEmpty ? nickname : (userId.isNotEmpty ? 'UID $userId' : '已登录');
      settings!.describe('neteaseAccount', subtitle: '已登录：$name', buttonLabel: '退出登录');
    } else {
      settings!.describe('neteaseAccount', subtitle: '未登录（登录后可拉取个人歌单）', buttonLabel: '登录');
    }
  }

  void _notify() { if (!_disposed) notifyListeners(); }
  @override void dispose() { _disposed = true; super.dispose(); }
}
