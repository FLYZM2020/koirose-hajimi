import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/media_item.dart';
import 'bilibili_api.dart';

class _LiveCandidate {
  const _LiveCandidate({
    required this.url,
    required this.isHls,
    required this.qn,
  });

  final String url;
  final bool isHls;
  final int qn;
}

/// 哔哩哔哩直播流解析与探测（见 07-media-station.md 第 4.2.3 节）。
abstract final class BilibiliLiveResolver {
  static const Duration probeTimeout = Duration(seconds: 4);

  /// 解析直播间可播放地址并组装为 [MediaRequest]。
  static Future<MediaRequest> resolve(
    MediaItem item, {
    required BilibiliApi api,
    required int qn,
    required int liveDurationSec,
    bool announce = true,
  }) async {
    final roomId = int.tryParse(item.mediaId) ?? 0;
    if (roomId <= 0) {
      throw BilibiliApiException(MediaStationL10n.t('获取直播流失败'));
    }

    final info = await api.liveRoomPlayInfo(roomId, qn: qn);
    if (info['is_hidden'] == true ||
        info['is_locked'] == true ||
        info['encrypted'] == true) {
      throw BilibiliApiException(MediaStationL10n.t('直播间当前不可播放'));
    }
    final liveStatus = _asInt(info['live_status']) ?? 0;
    if (liveStatus != 1) {
      throw BilibiliApiException(MediaStationL10n.t('直播间尚未开播'));
    }

    final candidates = _extractCandidates(info, fallbackQn: qn);
    final headers = api.buildHeaders();

    if (candidates.isNotEmpty) {
      final checks = await Future.wait<bool>(
        <Future<bool>>[
          for (var i = 0; i < candidates.length; i++)
            _probeCandidate(candidates[i], net: api.net, headers: headers),
        ],
      );
      for (var i = 0; i < candidates.length; i++) {
        if (checks[i]) {
          return _buildRequest(
            item,
            roomId: roomId,
            url: candidates[i].url,
            bitRate: candidates[i].qn,
            liveDurationSec: liveDurationSec,
            announce: announce,
          );
        }
      }
    }

    // 全部探测失败时回退到 v1 Room/playUrl 后备接口
    final fallbackQuality = qn >= 10000 ? 4 : 3;
    try {
      final fb = await api.livePlayUrlFallback(roomId, quality: fallbackQuality);
      final fbQn = _asInt(fb['current_qn']) ?? qn;
      final durls = _asList(fb['durl']);
      for (var i = 0; i < durls.length; i++) {
        final u = (_asMap(durls[i])?['url'] ?? '').toString().trim();
        if (u.isNotEmpty) {
          return _buildRequest(
            item,
            roomId: roomId,
            url: u,
            bitRate: fbQn,
            liveDurationSec: liveDurationSec,
            announce: announce,
          );
        }
      }
    } catch (_) {
      // 继续抛出规范错误
    }

    throw BilibiliApiException(MediaStationL10n.t('获取直播流失败'));
  }

  static MediaRequest _buildRequest(
    MediaItem item, {
    required int roomId,
    required String url,
    required int bitRate,
    required int liveDurationSec,
    required bool announce,
  }) {
    final safeDuration = liveDurationSec > 0 ? liveDurationSec : 43200;
    return MediaRequest(
      url: url,
      title: item.title.isNotEmpty
          ? item.title
          : MediaStationL10n.trf(
              '哔哩哔哩直播 {roomId}',
              <String, String>{'roomId': '$roomId'},
            ),
      artist: item.author.isNotEmpty
          ? item.author
          : MediaStationL10n.t('哔哩哔哩直播'),
      coverUrl: item.coverUrl,
      durationSec: safeDuration.toDouble(),
      originUrl: item.websiteUrl.isNotEmpty
          ? item.websiteUrl
          : 'https://live.bilibili.com/$roomId',
      platform: MediaPlatform.bilibiliLive,
      isVideo: true,
      bitRate: bitRate,
      announce: announce,
    );
  }

  static List<_LiveCandidate> _extractCandidates(
    Map<String, Object?> info, {
    required int fallbackQn,
  }) {
    final playurlInfo = _asMap(info['playurl_info']);
    final playurl = _asMap(playurlInfo?['playurl']);
    final streams = _asList(playurl?['stream']);

    final httpStreamList = <_LiveCandidate>[];
    final httpHlsList = <_LiveCandidate>[];

    for (var i = 0; i < streams.length; i++) {
      final s = _asMap(streams[i]);
      if (s == null) continue;
      final protocol = (s['protocol_name'] ?? '').toString();
      if (protocol != 'http_stream' && protocol != 'http_hls') continue;
      final isHls = protocol == 'http_hls';
      final formats = _asList(s['format']);
      for (var j = 0; j < formats.length; j++) {
        final f = _asMap(formats[j]);
        if (f == null) continue;
        final codecs = _asList(f['codec']);
        for (var k = 0; k < codecs.length; k++) {
          final c = _asMap(codecs[k]);
          if (c == null) continue;
          if ((c['codec_name'] ?? '').toString() != 'avc') continue;
          final baseUrl = (c['base_url'] ?? '').toString();
          final currentQn = _asInt(c['current_qn']) ?? fallbackQn;
          final urlInfos = _asList(c['url_info']);
          for (var uIdx = 0; uIdx < urlInfos.length; uIdx++) {
            final ui = _asMap(urlInfos[uIdx]);
            if (ui == null) continue;
            final host = (ui['host'] ?? '').toString();
            final extra = (ui['extra'] ?? '').toString();
            final full = '$host$baseUrl$extra';
            if (full.isEmpty) continue;
            final cand = _LiveCandidate(
              url: full,
              isHls: isHls,
              qn: currentQn,
            );
            if (isHls) {
              httpHlsList.add(cand);
            } else {
              httpStreamList.add(cand);
            }
          }
        }
      }
    }

    // 严格按协议顺序：http_stream 优先于 http_hls
    final ordered = <_LiveCandidate>[];
    ordered.addAll(httpStreamList);
    ordered.addAll(httpHlsList);
    return ordered;
  }

  static Future<bool> _probeCandidate(
    _LiveCandidate candidate, {
    required NetHost net,
    required Map<String, String> headers,
  }) async {
    final uri = Uri.tryParse(candidate.url);
    if (uri == null || uri.scheme.toLowerCase() != 'https') {
      return false;
    }
    try {
      if (candidate.isHls) {
        final resp = await net.get(
          uri,
          headers: headers,
          type: NetResponseType.text,
          timeout: probeTimeout,
        );
        return resp.status >= 200 &&
            resp.status < 400 &&
            resp.text.trimLeft().startsWith('#EXTM3U');
      }
      final resp = await net.head(
        uri,
        headers: headers,
        timeout: probeTimeout,
      );
      return resp.status >= 200 && resp.status < 400;
    } catch (_) {
      return false;
    }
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
