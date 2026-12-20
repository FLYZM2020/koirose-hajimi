import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';
import '../model/media_item.dart';
import 'bilibili/bilibili_source.dart';
import 'netease/netease_source.dart';
import 'qq/qq_source.dart';

/// 链接解析异常（不支持的网站、格式或无法提取有效条目）。
class UnsupportedLinkException implements Exception {
  const UnsupportedLinkException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 链接识别结果：单条目、待展开集合，或已组装好的直链请求。
class ResolvedLink {
  const ResolvedLink({
    required this.label,
    this.item,
    this.collection,
    this.directRequest,
    this.needsManualDuration = false,
  });

  /// 识别卡片顶部的来源标签，如“哔哩哔哩视频”“网易云单曲”“音频直链”。
  final String label;
  final MediaItem? item;
  final MediaCollectionDetail? collection;
  final MediaRequest? directRequest;

  /// 直链无法探测出时长（且非直播流）时为 true，界面允许用户填写时长（默认 240 秒）。
  final bool needsManualDuration;

  bool get isCollection => collection != null;
  bool get isDirect => directRequest != null;
}

/// 链接提取、短链展开与多平台识别器（见 07-media-station.md 第 4.4 节）。
class LinkResolver {
  LinkResolver({
    required this.net,
    required this.media,
    required this.netease,
    required this.bilibili,
    this.qq,
  });

  final NetHost net;
  final MediaHost media;
  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;

  static const Set<String> audioExtensions = <String>{
    'mp3',
    'wav',
    'm4a',
    'ogg',
    'oga',
    'opus',
    'flac',
    'aac',
    'weba',
  };

  static const Set<String> videoExtensions = <String>{
    'mp4',
    'm3u8',
    'webm',
    'flv',
    'mov',
    'm4v',
    'mkv',
  };

  static const Set<String> unsupportedExtensions = <String>{
    'mpd',
    'wma',
    'ape',
    'amr',
    'dsf',
    'dff',
  };

  static final RegExp _httpUrlRegex = RegExp(
    r'https?://[^\s\u3000-\u303F\uFF00-\uFFEF<>]+',
    caseSensitive: false,
  );

  static final RegExp _bareHostUrlRegex = RegExp(
    r'(?:(?:www|m|y|i\.y|c\.y|c6\.y|live)\.)?(?:bilibili\.com|b23\.tv|music\.163\.com|163cn\.tv|qq\.com)/[^\s\u3000-\u303F\uFF00-\uFFEF<>]+',
    caseSensitive: false,
  );

  static final RegExp _trailingPunctRegex = RegExp(r'''[.,;:!?)】》」』"']+$''');
  static final RegExp _bvidRegex = RegExp(r'\b(BV[0-9a-zA-Z]{10})\b', caseSensitive: false);
  static final RegExp _aidRegex = RegExp(r'\b(av\d{1,12})\b', caseSensitive: false);
  static final RegExp _neteaseTypePathRegex = RegExp(
    r'/(song|playlist|album|mv)(?:/(\d+))?',
    caseSensitive: false,
  );
  static final RegExp _idParamRegex = RegExp(r'[?&]id=(\d+)');
  static final RegExp _pageParamRegex = RegExp(r'[?&]p=(\d+)', caseSensitive: false);
  static final RegExp _liveRoomRegex = RegExp(r'^/(?:blanc/)?(\d+)');

  /// 从任意文本里提取 URL（按 §4.4 规则去掉末尾标点，裸域名补 `https://`）。
  static String? extractUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;

    final httpMatch = _httpUrlRegex.firstMatch(trimmed);
    if (httpMatch != null) {
      return _cleanUrl(httpMatch.group(0)!);
    }

    final bareMatch = _bareHostUrlRegex.firstMatch(trimmed);
    if (bareMatch != null) {
      return _cleanUrl('https://${bareMatch.group(0)!}');
    }
    return null;
  }

  /// 是否应自动切到哔哩哔哩搜索来源（BV / av 号或哔哩哔哩链接）。
  static bool looksLikeBilibiliInput(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return false;
    if (_bvidRegex.hasMatch(trimmed) || _aidRegex.hasMatch(trimmed)) {
      return true;
    }
    final url = extractUrl(trimmed);
    if (url == null) return false;
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == 'b23.tv' ||
        host == 'bilibili.com' ||
        host.endsWith('.bilibili.com');
  }

  /// 是否看起来像本扩展支持的任意链接（网易云、哔哩哔哩或受支持的媒体直链）。
  static bool looksLikeSupportedLink(String input) {
    final url = extractUrl(input);
    if (url == null) return false;
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    if (host == 'music.163.com' ||
        host.endsWith('.music.163.com') ||
        host == '163cn.tv' ||
        host == 'y.qq.com' ||
        host.endsWith('.y.qq.com') ||
        host == 'bilibili.com' ||
        host.endsWith('.bilibili.com') ||
        host == 'b23.tv') {
      return true;
    }
    final ext = _extractExtension(uri);
    if (ext != null &&
        (audioExtensions.contains(ext) || videoExtensions.contains(ext))) {
      return true;
    }
    return false;
  }

  /// 是否匹配裸 `BV...` 或 `av...` 编号。
  static bool looksLikeBareBiliId(String input) {
    final trimmed = input.trim();
    return _bvidRegex.hasMatch(trimmed) || _aidRegex.hasMatch(trimmed);
  }

  /// 追加直链播放器扩展提示片段（已有 `#` 片段时不追加）。
  static String appendDirectPlaybackHint(String rawUrl, String ext) {
    if (rawUrl.contains('#')) return rawUrl;
    final lower = ext.toLowerCase();
    if (lower == 'm3u8') return '$rawUrl#ext=.m3u8';
    if (lower == 'flv') return '$rawUrl#ext=.flv';
    if (lower == 'ogg' || lower == 'oga' || lower == 'opus') {
      return '$rawUrl#ext=.ogg';
    }
    if (audioExtensions.contains(lower)) {
      return '$rawUrl#ext=.mp3';
    }
    return rawUrl;
  }

  /// 解析输入的链接或 BV/av 文本。
  Future<ResolvedLink> resolve(String input) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      throw UnsupportedLinkException(MediaStationL10n.t('请输入或粘贴链接'));
    }

    var extracted = extractUrl(trimmed);
    if (extracted == null) {
      // 裸 BV 号或 av 号
      final bvidMatch = _bvidRegex.firstMatch(trimmed);
      if (bvidMatch != null) {
        return _resolveBilibiliVideo(
          bvid: _normalizeBvidCase(bvidMatch.group(1)!),
          page: _extractPageNumber(trimmed),
        );
      }
      final aidMatch = _aidRegex.firstMatch(trimmed);
      if (aidMatch != null) {
        final aidNum = int.tryParse(aidMatch.group(1)!.substring(2));
        if (aidNum != null) {
          return _resolveBilibiliVideo(
            aid: aidNum,
            page: _extractPageNumber(trimmed),
          );
        }
      }
      throw UnsupportedLinkException(MediaStationL10n.t('暂不支持这个网站的链接'));
    }

    var uri = Uri.tryParse(extracted);
    if (uri == null || uri.host.isEmpty) {
      throw UnsupportedLinkException(MediaStationL10n.t('链接格式无效'));
    }

    // 短链展开（b23.tv / 163cn.tv / QQ 音乐 c6.y.qq.com 分享短链）
    final initialHost = uri.host.toLowerCase();
    final isQqShortLink = qq != null &&
        (initialHost == 'c6.y.qq.com' ||
            (initialHost == 'c.y.qq.com' &&
                uri.path.toLowerCase().contains('/base/fcgi-bin/u')));
    if (initialHost == 'b23.tv' ||
        initialHost == '163cn.tv' ||
        isQqShortLink) {
      final expanded = await _unshorten(uri);
      if (expanded != null) {
        uri = expanded;
        extracted = expanded.toString();
      }
    }

    final host = uri.host.toLowerCase();

    // 1. 网易云音乐
    if (host == 'music.163.com' || host.endsWith('.music.163.com')) {
      return _resolveNeteaseUri(uri);
    }

    // 1.5 QQ 音乐
    if ((host == 'y.qq.com' || host.endsWith('.y.qq.com')) && qq != null) {
      return _resolveQqUri(uri);
    }

    // 2. 哔哩哔哩直播
    if (host == 'live.bilibili.com') {
      return _resolveBilibiliLive(uri);
    }

    // 3. 哔哩哔哩视频
    if (host == 'bilibili.com' || host.endsWith('.bilibili.com')) {
      final full = uri.toString();
      final bvidMatch = _bvidRegex.firstMatch(full);
      final aidMatch = _aidRegex.firstMatch(full);
      final page = int.tryParse(uri.queryParameters['p'] ?? '') ??
          _extractPageNumber(full);
      if (bvidMatch != null) {
        return _resolveBilibiliVideo(
          bvid: _normalizeBvidCase(bvidMatch.group(1)!),
          page: page,
        );
      }
      if (aidMatch != null) {
        final aidNum = int.tryParse(aidMatch.group(1)!.substring(2));
        if (aidNum != null) {
          return _resolveBilibiliVideo(aid: aidNum, page: page);
        }
      }
      throw UnsupportedLinkException(MediaStationL10n.t('无法识别这条哔哩哔哩链接'));
    }

    // 4. 媒体直链
    final ext = _extractExtension(uri);
    if (ext != null) {
      if (unsupportedExtensions.contains(ext)) {
        throw UnsupportedLinkException(MediaStationL10n.t('暂不支持这个格式的媒体直链'));
      }
      if (audioExtensions.contains(ext) || videoExtensions.contains(ext)) {
        return _resolveDirectMedia(uri, ext);
      }
    }

    // 5. 其它站点一律拒绝（不走官方解析）
    throw UnsupportedLinkException(MediaStationL10n.t('暂不支持这个网站的链接'));
  }

  Future<Uri?> _unshorten(Uri shortUri) async {
    final httpsUri = shortUri.scheme.toLowerCase() == 'https'
        ? shortUri
        : shortUri.replace(scheme: 'https');
    final resp = await net.get(
      httpsUri,
      headers: const <String, String>{
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/117.0.0.0 Safari/537.36',
      },
      type: NetResponseType.text,
      timeout: const Duration(seconds: 5),
    );
    if (resp.finalUrl != null &&
        resp.finalUrl!.host.toLowerCase() != shortUri.host.toLowerCase()) {
      return resp.finalUrl;
    }
    final loc = resp.headers['location'];
    if (loc != null && loc.isNotEmpty) {
      final parsed = Uri.tryParse(loc);
      if (parsed != null) return httpsUri.resolveUri(parsed);
    }
    return null;
  }

  Future<ResolvedLink> _resolveNeteaseUri(Uri uri) async {
    // 同时检查 path 与 fragment（兼容 /#/song?id=... 和 /song?id=... 和 /song/12345）
    final combinedPath = uri.fragment.isNotEmpty
        ? (uri.fragment.startsWith('/') ? uri.fragment : '/${uri.fragment}')
        : '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';

    final typeMatch = _neteaseTypePathRegex.firstMatch(combinedPath) ??
        _neteaseTypePathRegex.firstMatch(uri.path);
    if (typeMatch == null) {
      throw UnsupportedLinkException(MediaStationL10n.t('无法识别这条网易云音乐链接'));
    }

    final kind = typeMatch.group(1)!.toLowerCase();
    var targetId = typeMatch.group(2) ?? '';
    if (targetId.isEmpty) {
      targetId = uri.queryParameters['id'] ?? '';
    }
    if (targetId.isEmpty) {
      final idMatch = _idParamRegex.firstMatch(combinedPath);
      if (idMatch != null) targetId = idMatch.group(1)!;
    }
    if (targetId.isEmpty) {
      throw UnsupportedLinkException(MediaStationL10n.t('链接中缺少网易云条目 ID'));
    }

    if (kind == 'playlist') {
      final detail = await netease.api.playlistDetail(targetId);
      return ResolvedLink(
        label: MediaStationL10n.t('网易云歌单'),
        item: detail.item,
        collection: detail,
      );
    }
    if (kind == 'album') {
      final detail = await netease.api.albumDetail(targetId);
      return ResolvedLink(
        label: MediaStationL10n.t('网易云专辑'),
        item: detail.item,
        collection: detail,
      );
    }
    if (kind == 'mv') {
      final mv = await netease.api.mvDetail(targetId);
      return ResolvedLink(
        label: MediaStationL10n.t('网易云 MV'),
        item: MediaItem(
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
      );
    }

    // song
    final details = await netease.api.songDetails(<String>[targetId]);
    if (details.isEmpty) {
      throw UnsupportedLinkException(MediaStationL10n.t('未找到这首网易云歌曲'));
    }
    return ResolvedLink(
      label: MediaStationL10n.t('网易云单曲'),
      item: details.first,
    );
  }

  Future<ResolvedLink> _resolveQqUri(Uri uri) async {
    final full = uri.toString();
    final lowerPath = uri.path.toLowerCase();

    // 1. QQ 音乐 MV（/n/ryqq/mv/<vid>、/n/yqq/mv/v/<vid>.html、share/details/mv.html?vid=<vid>）
    final mvMatch = RegExp(
          r'/mv/(?:v/)?([A-Za-z0-9_-]{5,64})(?:\.html|[/?#]|$)',
          caseSensitive: false,
        ).firstMatch(full) ??
        (lowerPath.contains('mv')
            ? RegExp(r'[?&](?:vid|v_id)=([A-Za-z0-9_-]{5,64})',
                    caseSensitive: false)
                .firstMatch(full)
            : null);
    if (mvMatch != null && mvMatch.groupCount >= 1) {
      final vid = mvMatch.group(1)!;
      final mv = await qq!.mvDetailByVid(vid);
      if (mv == null) {
        throw const UnsupportedLinkException('未找到这条 QQ 音乐 MV');
      }
      return ResolvedLink(
        label: 'QQ 音乐 MV',
        item: mv,
      );
    }

    // 2. QQ 音乐单曲（优先于通用 id= 歌单匹配，避免移动端单曲参数被误判为歌单）
    final songMatch = RegExp(
          r'songDetail/([A-Za-z0-9]+)',
          caseSensitive: false,
        ).firstMatch(full) ??
        RegExp(
          r'/song/([A-Za-z0-9]+)(?:\.html|[/?#]|$)',
          caseSensitive: false,
        ).firstMatch(full) ??
        RegExp(r'[?&]songmid=([A-Za-z0-9]+)', caseSensitive: false)
            .firstMatch(full) ??
        RegExp(r'[?&]songid=(\d+)', caseSensitive: false).firstMatch(full);
    if (songMatch != null && songMatch.groupCount >= 1) {
      final midOrId = songMatch.group(1)!;
      final song = await qq!.songDetailByMid(midOrId);
      if (song == null) {
        throw const UnsupportedLinkException('未找到这首 QQ 音乐歌曲');
      }
      return ResolvedLink(
        label: 'QQ 音乐单曲',
        item: song,
      );
    }

    // 3. QQ 音乐歌单（仅在明确歌单路径下匹配泛化 id= 参数）
    final isPlaylistPath = lowerPath.contains('playlist') ||
        lowerPath.contains('taoge') ||
        lowerPath.contains('diss');
    final playlistMatch = RegExp(r'playlist/(\d+)', caseSensitive: false)
            .firstMatch(full) ??
        RegExp(r'[?&]disstid=(\d+)', caseSensitive: false).firstMatch(full) ??
        (isPlaylistPath ? RegExp(r'[?&]id=(\d{5,})').firstMatch(full) : null);
    if (playlistMatch != null && playlistMatch.groupCount >= 1) {
      final pid = playlistMatch.group(1)!;
      final detail = await qq!.playlistDetail(pid);
      return ResolvedLink(
        label: 'QQ 音乐歌单',
        item: detail.item,
        collection: detail,
      );
    }

    throw const UnsupportedLinkException('无法识别这条 QQ 音乐链接');
  }

  Future<ResolvedLink> _resolveBilibiliVideo({
    String? bvid,
    int? aid,
    int? page,
  }) async {
    final seed = MediaItem(
      source: MediaSourceId.bilibili,
      kind: MediaItemKind.video,
      mediaId: bvid ?? 'av$aid',
      title: '',
      aid: aid,
      pageNumber: page,
      isVideo: true,
    );
    final decision = await bilibili.decide(seed, pageNumber: page);
    if (decision.shouldOpenCollection) {
      return ResolvedLink(
        label: MediaStationL10n.t('哔哩哔哩多 P 视频'),
        item: decision.collection!.item,
        collection: decision.collection,
      );
    }
    return ResolvedLink(
      label: MediaStationL10n.t('哔哩哔哩视频'),
      item: decision.directItem,
    );
  }

  ResolvedLink _resolveBilibiliLive(Uri uri) {
    final match = _liveRoomRegex.firstMatch(uri.path);
    if (match == null) {
      throw UnsupportedLinkException(MediaStationL10n.t('无法识别这条哔哩哔哩直播链接'));
    }
    final roomId = match.group(1)!;
    return ResolvedLink(
      label: MediaStationL10n.t('哔哩哔哩直播'),
      item: MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.live,
        mediaId: roomId,
        title: MediaStationL10n.trf(
          '哔哩哔哩直播 {roomId}',
          <String, String>{'roomId': roomId},
        ),
        author: MediaStationL10n.t('哔哩哔哩直播'),
        websiteUrl: 'https://live.bilibili.com/$roomId',
        isVideo: true,
      ),
    );
  }

  Future<ResolvedLink> _resolveDirectMedia(Uri uri, String ext) async {
    MediaProbe? probe;
    try {
      probe = await media.probe(uri);
    } catch (_) {
      // 探测失败时按扩展名降级，让用户自行确认时长
    }

    final isVideo = (probe != null && probe.isMedia)
        ? probe.isVideo
        : videoExtensions.contains(ext);
    final isLive = (probe != null && probe.isLive) ||
        (ext == 'm3u8' && probe?.durationSec == null);

    var title = (probe?.title ?? '').trim();
    if (title.isEmpty) {
      title = _fileNameFromUri(uri);
    }
    if (title.isEmpty) {
      final kindText = isLive
          ? MediaStationL10n.t('直播流')
          : (isVideo ? MediaStationL10n.t('视频直链') : MediaStationL10n.t('音频直链'));
      title = '${uri.host} · $kindText';
    }

    final artist = (probe?.artist ?? '').trim().isNotEmpty
        ? probe!.artist!.trim()
        : uri.host;

    double durationSec;
    var needsManual = false;
    if (probe?.durationSec != null && probe!.durationSec! > 0) {
      durationSec = probe.durationSec!;
    } else if (isLive) {
      durationSec = 21600;
    } else {
      durationSec = 240;
      needsManual = true;
    }

    final hintedUrl = appendDirectPlaybackHint(uri.toString(), ext);
    final req = MediaRequest(
      url: hintedUrl,
      title: title,
      artist: artist,
      coverUrl: '',
      durationSec: durationSec,
      originUrl: uri.toString(),
      platform: isVideo ? MediaPlatform.video : MediaPlatform.music,
      isVideo: isVideo,
    );

    final item = MediaItem(
      source: MediaSourceId.direct,
      kind: isVideo ? MediaItemKind.video : MediaItemKind.song,
      mediaId: uri.toString(),
      title: title,
      author: artist,
      websiteUrl: uri.toString(),
      durationSec: durationSec.round(),
      isVideo: isVideo,
      directUrl: hintedUrl,
    );

    final label = isLive
        ? MediaStationL10n.t('直播直链')
        : (isVideo ? MediaStationL10n.t('视频直链') : MediaStationL10n.t('音频直链'));
    return ResolvedLink(
      label: label,
      item: item,
      directRequest: req,
      needsManualDuration: needsManual,
    );
  }

  static String _cleanUrl(String raw) => raw.replaceAll(_trailingPunctRegex, '');

  static String _normalizeBvidCase(String raw) {
    if (raw.length >= 2) {
      return 'BV${raw.substring(2)}';
    }
    return raw;
  }

  static int? _extractPageNumber(String text) {
    final m = _pageParamRegex.firstMatch(text);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  static String? _extractExtension(Uri uri) {
    final path = uri.path;
    final slash = path.lastIndexOf('/');
    final seg = slash >= 0 ? path.substring(slash + 1) : path;
    final dot = seg.lastIndexOf('.');
    if (dot <= 0 || dot >= seg.length - 1) return null;
    return seg.substring(dot + 1).toLowerCase();
  }

  static String _fileNameFromUri(Uri uri) {
    final segments = uri.pathSegments;
    if (segments.isEmpty) return '';
    final last = segments.last.trim();
    if (last.isEmpty) return '';
    try {
      return Uri.decodeComponent(last);
    } catch (_) {
      return last;
    }
  }
}
