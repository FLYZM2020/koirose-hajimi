import 'dart:convert';

import 'package:rose_ext/rose_ext.dart';

/// WBI 密钥对（取自 `/x/web-interface/nav`）。
class WbiKeys {
  const WbiKeys({
    required this.imgKey,
    required this.subKey,
  });

  final String imgKey;
  final String subKey;
}

/// 哔哩哔哩 WBI 请求签名工具（见 07-media-station.md 第 4.2.1 节）。
class WbiSigner {
  WbiSigner({
    required this.crypto,
    required this.fetchKeys,
    DateTime Function()? clock,
    this.cacheTtl = const Duration(minutes: 30),
  }) : _clock = clock ?? DateTime.now;

  static const List<int> mixinKeyEncTab = <int>[
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
    27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
    37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
    22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
  ];

  static final RegExp _chrFilter = RegExp(r"[!'()*]");

  final CryptoHost crypto;
  final Future<WbiKeys?> Function() fetchKeys;
  final DateTime Function() _clock;
  final Duration cacheTtl;

  WbiKeys? _cached;
  DateTime? _cachedAt;

  /// 从 `img_url` / `sub_url` 提取文件名（去掉路径与扩展名）。
  static String extractKeyFromUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    final slash = trimmed.lastIndexOf('/');
    final fileName = slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  /// 按固定 64 位置换表生成 32 位 mixinKey。
  static String deriveMixinKey(String imgKey, String subKey) {
    final combined = '$imgKey$subKey';
    final buf = StringBuffer();
    for (var i = 0; i < mixinKeyEncTab.length; i++) {
      final idx = mixinKeyEncTab[i];
      if (idx >= 0 && idx < combined.length) {
        buf.write(combined[idx]);
      }
      if (buf.length >= 32) break;
    }
    return buf.toString();
  }

  /// 使用给定 `imgKey`、`subKey` 和时间戳 [wts] 对参数签名，返回编码后的查询串。
  static String signQuery(
    Map<String, String> params, {
    required String imgKey,
    required String subKey,
    required CryptoHost crypto,
    required int wts,
  }) {
    final mixin = deriveMixinKey(imgKey, subKey);
    final merged = Map<String, String>.of(params);
    merged['wts'] = '$wts';

    final keys = merged.keys.toList();
    keys.sort();

    final parts = <String>[];
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i];
      final cleaned = (merged[k] ?? '').replaceAll(_chrFilter, '');
      parts.add('${Uri.encodeComponent(k)}=${Uri.encodeComponent(cleaned)}');
    }
    final query = parts.join('&');
    final wRid = crypto.md5Hex(utf8.encode('$query$mixin'));
    return '$query&w_rid=$wRid';
  }

  /// 未签名时的回落查询串编码。
  static String encodeUnsignedQuery(Map<String, String> params) {
    final keys = params.keys.toList();
    keys.sort();
    final parts = <String>[];
    for (var i = 0; i < keys.length; i++) {
      final k = keys[i];
      final v = params[k] ?? '';
      parts.add('${Uri.encodeComponent(k)}=${Uri.encodeComponent(v)}');
    }
    return parts.join('&');
  }

  /// 清除缓存（登录状态变化时调用）。
  void invalidate() {
    _cached = null;
    _cachedAt = null;
  }

  /// 对参数进行 WBI 签名（密钥缓存 30 分钟；取不到时直接返回未签名查询串）。
  Future<String> buildSignedQuery(Map<String, String> params) async {
    final now = _clock();
    WbiKeys? keys = _cached;
    if (keys == null ||
        _cachedAt == null ||
        now.difference(_cachedAt!) >= cacheTtl) {
      try {
        keys = await fetchKeys();
        if (keys != null &&
            keys.imgKey.isNotEmpty &&
            keys.subKey.isNotEmpty) {
          _cached = keys;
          _cachedAt = now;
        } else {
          keys = null;
        }
      } catch (_) {
        keys = null;
      }
    }

    if (keys == null) {
      return encodeUnsignedQuery(params);
    }

    final wts = now.millisecondsSinceEpoch ~/ 1000;
    return signQuery(
      params,
      imgKey: keys.imgKey,
      subKey: keys.subKey,
      crypto: crypto,
      wts: wts,
    );
  }
}
