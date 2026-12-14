import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import 'bilibili_api.dart';

/// 哔哩哔哩视频流获取格式常量（与设置 `biliStreamFormat` 一致）。
abstract final class BiliStreamFormat {
  static const String durl = 'durl';
  static const String dash = 'dash';
  static const String mixed = 'mixed';
}

/// 选流结果。
class BiliPickedStream {
  const BiliPickedStream({
    required this.url,
    required this.quality,
    required this.durationSec,
  });

  final String url;
  final int quality;
  final double durationSec;
}

/// 哔哩哔哩视频选流与可达性探测（见 07-media-station.md 第 4.2.2 节）。
abstract final class BilibiliStreamPicker {
  static const Duration probeTimeout = Duration(seconds: 4);

  /// 由设置 `biliStreamFormat` 与清晰度 `qn` 计算 `fnval`。
  static int fnvalFor(String streamFormat, int qn) {
    if (streamFormat == BiliStreamFormat.durl) return 1;
    if (streamFormat == BiliStreamFormat.mixed) {
      return qn <= 64 ? 1 : 4048;
    }
    return 4048;
  }

  /// 从 `playurl` 响应中按规则挑选流并做 4 秒 HEAD 可达性探测。
  static Future<BiliPickedStream> pick(
    BiliPlayUrlData data, {
    required int qn,
    required NetHost net,
    required Map<String, String> headers,
  }) async {
    final durationSec = data.timelengthMs > 0 ? data.timelengthMs / 1000.0 : 0.0;
    final effectiveQn = data.quality > 0 ? data.quality : qn;

    // 1. 优先 durl
    if (data.durlUrls.isNotEmpty) {
      final url = await _pickReachableUrl(
        data.durlUrls,
        net: net,
        headers: headers,
      );
      return BiliPickedStream(
        url: url,
        quality: effectiveQn,
        durationSec: durationSec,
      );
    }

    // 2. DASH：视频取 id == qn && codecid == 13，否则取 codecid 为 13 或 7 的首个
    if (data.dashVideos.isEmpty || data.dashAudios.isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('获取视频流失败，可能是付费内容'));
    }

    final videoCandidates = _rankDashVideos(data.dashVideos, qn);
    final videoUrls = <String>[];
    for (var i = 0; i < videoCandidates.length; i++) {
      videoUrls.add(videoCandidates[i].baseUrl);
    }
    final audioUrls = <String>[];
    for (var i = 0; i < data.dashAudios.length; i++) {
      audioUrls.add(data.dashAudios[i].baseUrl);
    }

    final videoUrl = await _pickReachableUrl(
      videoUrls,
      net: net,
      headers: headers,
    );
    final audioUrl = await _pickReachableUrl(
      audioUrls,
      net: net,
      headers: headers,
    );

    return BiliPickedStream(
      url: '$videoUrl#audio=$audioUrl',
      quality: effectiveQn,
      durationSec: durationSec,
    );
  }

  static List<BiliDashTrack> _rankDashVideos(
    List<BiliDashTrack> videos,
    int qn,
  ) {
    final exact = <BiliDashTrack>[];
    final preferredCodec = <BiliDashTrack>[];
    final fallback = <BiliDashTrack>[];

    for (var i = 0; i < videos.length; i++) {
      final v = videos[i];
      if (v.id == qn && v.codecid == 13) {
        exact.add(v);
      } else if (v.codecid == 13 || v.codecid == 7) {
        preferredCodec.add(v);
      } else {
        fallback.add(v);
      }
    }

    final out = <BiliDashTrack>[];
    out.addAll(exact);
    out.addAll(preferredCodec);
    if (out.isEmpty) {
      out.addAll(fallback);
    }
    return out;
  }

  static Future<String> _pickReachableUrl(
    List<String> candidates, {
    required NetHost net,
    required Map<String, String> headers,
  }) async {
    if (candidates.length == 1) {
      // 单候选时仍做一次探测，失败回落自身，满足“全部失败仍用第一个候选”
      await _probeHead(candidates.first, net: net, headers: headers);
      return candidates.first;
    }

    for (var i = 0; i < candidates.length; i++) {
      final url = candidates[i];
      final ok = await _probeHead(url, net: net, headers: headers);
      if (ok) return url;
    }
    return candidates.first;
  }

  static Future<bool> _probeHead(
    String rawUrl, {
    required NetHost net,
    required Map<String, String> headers,
  }) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.scheme.toLowerCase() != 'https') {
      return false;
    }
    try {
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
}
