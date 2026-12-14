import 'dart:convert';

import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';

/// 云同步接口 HTTP 409 冲突异常。
class SyncConflictException implements Exception {
  const SyncConflictException({this.remoteUpdatedAt});

  final int? remoteUpdatedAt;

  @override
  String toString() => MediaStationL10n.t('云端快照存在更新冲突');
}

/// 云同步接口错误异常。
class SyncApiException implements Exception {
  const SyncApiException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// GET `/v1/favorites?uid=<uid>` 响应结果。
class SyncGetResult {
  const SyncGetResult({
    required this.notModified,
    this.envelope,
    this.rev,
  });

  final bool notModified;
  final Map<String, Object?>? envelope;
  final String? rev;
}

/// PUT `/v1/favorites?uid=<uid>` 响应结果。
class SyncPutResult {
  const SyncPutResult({
    required this.updatedAt,
    this.rev,
  });

  final int updatedAt;
  final String? rev;
}

/// 收藏云同步 HTTP 客户端（07-media-station.md §5.10）。
///
/// 唯一路由：`/v1/favorites?uid=<uid>`，无鉴权，超时 15 秒。
class SyncClient {
  SyncClient({
    required this.net,
    String Function()? serverUrlProvider,
  }) : _serverUrlProvider = serverUrlProvider;

  static const String defaultServerUrl =
      'https://1309510434-0wsqedndx7.ap-guangzhou.tencentscf.com';
  static const Duration requestTimeout = Duration(seconds: 15);

  final NetHost net;
  final String Function()? _serverUrlProvider;

  String get serverUrl {
    final raw = (_serverUrlProvider != null ? _serverUrlProvider() : '')
        .trim();
    final base = raw.isEmpty ? defaultServerUrl : raw;
    return base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  }

  Uri _endpointFor(String uid) {
    return Uri.parse(
      '$serverUrl/v1/favorites?uid=${Uri.encodeQueryComponent(uid)}',
    );
  }

  /// 规范化 ETag：去掉 `W/` 前缀与首尾双引号。
  static String? normalizeEtag(String? raw) {
    if (raw == null) return null;
    var v = raw.trim();
    if (v.isEmpty) return null;
    if (v.startsWith('W/') || v.startsWith('w/')) {
      v = v.substring(2).trim();
    }
    if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
      v = v.substring(1, v.length - 1);
    }
    return v.isEmpty ? null : v;
  }

  static String? _readEtag(Map<String, String> headers) {
    String? found;
    headers.forEach((String k, String v) {
      if (k.toLowerCase() == 'etag') found = v;
    });
    return normalizeEtag(found);
  }

  /// 拉取云端加密快照。
  Future<SyncGetResult> fetch(String uid, {String? ifNoneMatch}) async {
    final headers = <String, String>{};
    if (ifNoneMatch != null && ifNoneMatch.trim().isNotEmpty) {
      headers['If-None-Match'] = ifNoneMatch.trim();
    }
    final res = await net.get(
      _endpointFor(uid),
      headers: headers.isEmpty ? null : headers,
      timeout: requestTimeout,
    );

    if (res.status == 304) {
      return SyncGetResult(
        notModified: true,
        rev: _readEtag(res.headers) ?? ifNoneMatch,
      );
    }

    _throwForErrorStatus(res);

    final rev = _readEtag(res.headers);
    if (res.text.trim().isEmpty) {
      return SyncGetResult(notModified: false, envelope: null, rev: rev);
    }
    final decoded = jsonDecode(res.text);
    if (decoded is! Map) {
      throw SyncApiException(MediaStationL10n.t('云端返回了无法解析的数据'));
    }
    final rawSnapshot = decoded['snapshot'];
    if (rawSnapshot == null) {
      return SyncGetResult(notModified: false, envelope: null, rev: rev);
    }
    if (rawSnapshot is! Map) {
      throw SyncApiException(MediaStationL10n.t('云端快照格式不正确'));
    }
    final env = <String, Object?>{};
    rawSnapshot.forEach((Object? k, Object? v) {
      if (k != null) env[k.toString()] = v;
    });
    return SyncGetResult(notModified: false, envelope: env, rev: rev);
  }

  /// 上传加密信封。409 抛 [SyncConflictException]，413 抛容量提示。
  Future<SyncPutResult> upload(
    String uid,
    Map<String, Object?> envelope,
  ) async {
    final res = await net.put(
      _endpointFor(uid),
      headers: const <String, String>{
        'Content-Type': 'application/json',
      },
      body: jsonEncode(envelope),
      timeout: requestTimeout,
    );

    if (res.status == 409) {
      int? remoteUpdatedAt;
      try {
        final body = jsonDecode(res.text);
        if (body is Map) {
          final v = body['updatedAt'];
          if (v is int) remoteUpdatedAt = v;
          if (v is num) remoteUpdatedAt = v.toInt();
        }
      } catch (_) {}
      throw SyncConflictException(remoteUpdatedAt: remoteUpdatedAt);
    }

    _throwForErrorStatus(res);

    int updatedAt = 0;
    String? rev = _readEtag(res.headers);
    if (res.text.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(res.text);
        if (decoded is Map) {
          final u = decoded['updatedAt'];
          if (u is int) updatedAt = u;
          if (u is num) updatedAt = u.toInt();
          final bodyRev = decoded['rev']?.toString();
          if (bodyRev != null && bodyRev.isNotEmpty) {
            rev = normalizeEtag(bodyRev) ?? bodyRev;
          }
        }
      } catch (_) {}
    }
    return SyncPutResult(updatedAt: updatedAt, rev: rev);
  }

  /// 删除云端快照。
  Future<void> clear(String uid) async {
    final res = await net.delete(
      _endpointFor(uid),
      timeout: requestTimeout,
    );
    _throwForErrorStatus(res);
  }

  static void _throwForErrorStatus(NetResponse res) {
    if (res.status >= 200 && res.status < 300) return;
    if (res.status == 413) {
      throw SyncApiException(
        MediaStationL10n.t('云端收藏包已满 512KB，请联系铭'),
        status: 413,
      );
    }
    if (res.status == 429 || res.status == 503) {
      throw SyncApiException(
        MediaStationL10n.t('云端同步服务繁忙，请稍后再试'),
        status: res.status,
      );
    }
    throw SyncApiException(
      MediaStationL10n.trf(
        '云同步请求失败（HTTP {status}）',
        <String, String>{'status': '${res.status}'},
      ),
      status: res.status,
    );
  }
}
