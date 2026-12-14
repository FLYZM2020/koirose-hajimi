import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import 'bilibili_api.dart';

/// 哔哩哔哩扫码轮询状态常量。
abstract final class BiliQrPollStatus {
  static const String waiting = 'waiting';
  static const String scanned = 'scanned';
  static const String expired = 'expired';
  static const String refreshed = 'refreshed';
  static const String success = 'success';
}

/// 哔哩哔哩账号凭据模型（仅存在扩展私有存储 `bilibili.account`，见 §4.2.4）。
class BilibiliAccount {
  const BilibiliAccount({
    this.sessdata = '',
    this.biliJct = '',
    this.dedeUserId = '',
    this.dedeUserIdCkMd5 = '',
    this.refreshToken = '',
    this.buvid3 = '',
    this.buvid4 = '',
    this.uname = '',
    this.face = '',
  });

  final String sessdata;
  final String biliJct;
  final String dedeUserId;
  final String dedeUserIdCkMd5;
  final String refreshToken;
  final String buvid3;
  final String buvid4;
  final String uname;
  final String face;

  bool get isLoggedIn => sessdata.isNotEmpty;

  /// 生成哔哩哔哩请求 `Cookie` 头（不含 `uname`、`face`、`refresh_token`）。
  String toCookieHeader() {
    final parts = <String>[];
    if (isLoggedIn) {
      if (sessdata.isNotEmpty) parts.add('SESSDATA=$sessdata');
      if (biliJct.isNotEmpty) parts.add('bili_jct=$biliJct');
      if (dedeUserId.isNotEmpty) parts.add('DedeUserID=$dedeUserId');
      if (dedeUserIdCkMd5.isNotEmpty) {
        parts.add('DedeUserID__ckMd5=$dedeUserIdCkMd5');
      }
    }
    if (buvid3.isNotEmpty) parts.add('buvid3=$buvid3');
    if (buvid4.isNotEmpty) parts.add('buvid4=$buvid4');
    return parts.join('; ');
  }

  BilibiliAccount copyWith({
    String? sessdata,
    String? biliJct,
    String? dedeUserId,
    String? dedeUserIdCkMd5,
    String? refreshToken,
    String? buvid3,
    String? buvid4,
    String? uname,
    String? face,
  }) {
    return BilibiliAccount(
      sessdata: sessdata ?? this.sessdata,
      biliJct: biliJct ?? this.biliJct,
      dedeUserId: dedeUserId ?? this.dedeUserId,
      dedeUserIdCkMd5: dedeUserIdCkMd5 ?? this.dedeUserIdCkMd5,
      refreshToken: refreshToken ?? this.refreshToken,
      buvid3: buvid3 ?? this.buvid3,
      buvid4: buvid4 ?? this.buvid4,
      uname: uname ?? this.uname,
      face: face ?? this.face,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'SESSDATA': sessdata,
      'bili_jct': biliJct,
      'DedeUserID': dedeUserId,
      'DedeUserID__ckMd5': dedeUserIdCkMd5,
      'refresh_token': refreshToken,
      'buvid3': buvid3,
      'buvid4': buvid4,
      'uname': uname,
      'face': face,
    };
  }

  static BilibiliAccount fromJson(Map<String, Object?> json) {
    return BilibiliAccount(
      sessdata: (json['SESSDATA'] ?? '').toString(),
      biliJct: (json['bili_jct'] ?? '').toString(),
      dedeUserId: (json['DedeUserID'] ?? '').toString(),
      dedeUserIdCkMd5: (json['DedeUserID__ckMd5'] ?? '').toString(),
      refreshToken: (json['refresh_token'] ?? '').toString(),
      buvid3: (json['buvid3'] ?? '').toString(),
      buvid4: (json['buvid4'] ?? '').toString(),
      uname: (json['uname'] ?? '').toString(),
      face: (json['face'] ?? '').toString(),
    );
  }
}

/// 二维码生成结果。
class BilibiliQrGenerateResult {
  const BilibiliQrGenerateResult({
    required this.url,
    required this.qrcodeKey,
  });

  final String url;
  final String qrcodeKey;
}

/// 单次二维码轮询结果。
class BilibiliQrPollOutcome {
  const BilibiliQrPollOutcome({
    required this.status,
    required this.message,
    this.account,
  });

  final String status;
  final String message;
  final BilibiliAccount? account;
}

/// 哔哩哔哩账号凭据与扫码/Cookie 登录状态机（07-media-station.md §4.2.4）。
///
/// 敏感凭据仅存扩展私有存储 `bilibili.account`，绝不写入声明式设置，因此不出现在“导出设置”里。
class BilibiliAuthStore extends ChangeNotifier {
  BilibiliAuthStore({
    required this.storage,
    required this.net,
    required this.ui,
    this.settings,
  });

  static const String accountStorageKey = 'bilibili.account';
  static const String buvidStorageKey = 'bilibili.buvid';
  static const int maxConsecutiveScanned = 10;

  final StorageHost storage;
  final NetHost net;
  final UiHost ui;
  final RoseSettings? settings;

  BilibiliAccount? _account;
  String _buvid3 = '';
  String _buvid4 = '';
  int _consecutiveScanned = 0;
  bool _buvidFetched = false;
  bool _disposed = false;

  BilibiliAccount? get account => _account;
  bool get isLoggedIn => _account != null && _account!.isLoggedIn;
  String get uname => _account?.uname ?? '';
  int get consecutiveScanned => _consecutiveScanned;

  /// 从扩展私有存储同步恢复登录状态与设备标识。
  void load() {
    final rawAccount = storage.get<Object?>(accountStorageKey);
    if (rawAccount is Map) {
      final map = <String, Object?>{};
      rawAccount.forEach((Object? k, Object? v) {
        if (k != null) map[k.toString()] = v;
      });
      final parsed = BilibiliAccount.fromJson(map);
      if (parsed.isLoggedIn) {
        _account = parsed;
        if (parsed.buvid3.isNotEmpty) _buvid3 = parsed.buvid3;
        if (parsed.buvid4.isNotEmpty) _buvid4 = parsed.buvid4;
      }
    }

    final rawBuvid = storage.get<Object?>(buvidStorageKey);
    if (rawBuvid is Map) {
      final b3 = (rawBuvid['buvid3'] ?? '').toString();
      final b4 = (rawBuvid['buvid4'] ?? '').toString();
      if (_buvid3.isEmpty && b3.isNotEmpty) _buvid3 = b3;
      if (_buvid4.isEmpty && b4.isNotEmpty) _buvid4 = b4;
    }

    syncSettingsDescription();
  }

  /// 当前哔哩哔哩请求应携带的 Cookie 头（已登录含 4 项登录凭据 + buvid；未登录仅 buvid）。
  String? cookieHeader() {
    if (_account != null && _account!.isLoggedIn) {
      final combined = _account!.copyWith(
        buvid3: _account!.buvid3.isNotEmpty ? _account!.buvid3 : _buvid3,
        buvid4: _account!.buvid4.isNotEmpty ? _account!.buvid4 : _buvid4,
      );
      final header = combined.toCookieHeader();
      return header.isEmpty ? null : header;
    }
    final parts = <String>[];
    if (_buvid3.isNotEmpty) parts.add('buvid3=$_buvid3');
    if (_buvid4.isNotEmpty) parts.add('buvid4=$_buvid4');
    return parts.isEmpty ? null : parts.join('; ');
  }

  /// 若尚无 `buvid3`/`buvid4`，调用 `/x/frontend/finger/spi` 获取一次并缓存。
  Future<void> ensureBuvid(BilibiliApi api) async {
    if (_buvidFetched || (_buvid3.isNotEmpty && _buvid4.isNotEmpty)) return;
    _buvidFetched = true;
    try {
      final spi = await api.spi();
      if (spi.b3.isEmpty && spi.b4.isEmpty) return;
      _buvid3 = spi.b3;
      _buvid4 = spi.b4;
      await storage.set(buvidStorageKey, <String, Object?>{
        'buvid3': _buvid3,
        'buvid4': _buvid4,
      });
      if (_account != null && _account!.isLoggedIn) {
        _account = _account!.copyWith(buvid3: _buvid3, buvid4: _buvid4);
        await storage.set(accountStorageKey, _account!.toJson());
      }
    } catch (_) {
      // 设备标识拉取失败不影响主流程。
    }
  }

  /// 第 1 步：请求生成哔哩哔哩登录二维码。
  Future<BilibiliQrGenerateResult> generateQr() async {
    _consecutiveScanned = 0;
    final uri = Uri.parse(
      'https://passport.bilibili.com/x/passport-login/web/qrcode/generate',
    );
    final res = await net.get(
      uri,
      headers: const <String, String>{
        'Referer': BilibiliApi.referer,
        'User-Agent': BilibiliApi.userAgent,
      },
      timeout: const Duration(seconds: 10),
    );
    if (res.status < 200 || res.status >= 300) {
      throw BilibiliApiException(
        MediaStationL10n.trf(
          '获取登录二维码失败（HTTP {status}）',
          <String, String>{'status': '${res.status}'},
        ),
      );
    }
    final decoded = jsonDecode(res.text);
    if (decoded is! Map) {
      throw BilibiliApiException(MediaStationL10n.t('获取登录二维码失败'));
    }
    final data = decoded['data'];
    if (data is! Map) {
      throw BilibiliApiException(MediaStationL10n.t('获取登录二维码失败'));
    }
    final url = (data['url'] ?? '').toString();
    final key = (data['qrcode_key'] ?? '').toString();
    if (url.isEmpty || key.isEmpty) {
      throw BilibiliApiException(MediaStationL10n.t('获取登录二维码失败'));
    }
    return BilibiliQrGenerateResult(url: url, qrcodeKey: key);
  }

  /// 第 2 步：轮询二维码扫描状态（每 2 秒由界面定时调用一次）。
  ///
  /// - `86101`：等待扫码
  /// - `86090`：已扫码待确认；连续 10 次触发刷新并提示“长时间未确认，已刷新二维码”
  /// - `86038`：已过期，需重新生成
  /// - `0`：登录成功，提取 Cookie + `refresh_token` + `nav` 用户名并持久化
  Future<BilibiliQrPollOutcome> pollQr(
    String qrcodeKey, {
    required BilibiliApi api,
  }) async {
    final uri = Uri.parse(
      'https://passport.bilibili.com/x/passport-login/web/qrcode/poll'
      '?qrcode_key=${Uri.encodeQueryComponent(qrcodeKey)}',
    );
    final res = await net.get(
      uri,
      headers: const <String, String>{
        'Referer': BilibiliApi.referer,
        'User-Agent': BilibiliApi.userAgent,
      },
      timeout: const Duration(seconds: 10),
    );
    if (res.status < 200 || res.status >= 300) {
      throw BilibiliApiException(
        MediaStationL10n.trf(
          '轮询扫码状态失败（HTTP {status}）',
          <String, String>{'status': '${res.status}'},
        ),
      );
    }
    final decoded = jsonDecode(res.text);
    if (decoded is! Map) {
      throw BilibiliApiException(MediaStationL10n.t('轮询扫码状态失败'));
    }
    final data = decoded['data'];
    if (data is! Map) {
      throw BilibiliApiException(MediaStationL10n.t('轮询扫码状态失败'));
    }
    final code = _asInt(data['code']) ?? -1;

    if (code == 86101) {
      _consecutiveScanned = 0;
      return BilibiliQrPollOutcome(
        status: BiliQrPollStatus.waiting,
        message: MediaStationL10n.t('请使用哔哩哔哩 App 扫码登录'),
      );
    }

    if (code == 86090) {
      _consecutiveScanned++;
      if (_consecutiveScanned >= maxConsecutiveScanned) {
        _consecutiveScanned = 0;
        final msg = MediaStationL10n.t('长时间未确认，已刷新二维码');
        ui.toast(msg);
        return BilibiliQrPollOutcome(
          status: BiliQrPollStatus.refreshed,
          message: msg,
        );
      }
      return BilibiliQrPollOutcome(
        status: BiliQrPollStatus.scanned,
        message: MediaStationL10n.t('已扫码，请在手机端确认登录'),
      );
    }

    if (code == 86038) {
      _consecutiveScanned = 0;
      return BilibiliQrPollOutcome(
        status: BiliQrPollStatus.expired,
        message: MediaStationL10n.t('二维码已过期，正在刷新…'),
      );
    }

    if (code == 0) {
      _consecutiveScanned = 0;
      final cookies = parseSetCookieHeader(res.headers);
      // 兼容部分情况下凭据出现在 data.url 查询参数中
      final callbackUrl = (data['url'] ?? '').toString();
      if (callbackUrl.isNotEmpty) {
        final parsedUri = Uri.tryParse(callbackUrl);
        if (parsedUri != null) {
          parsedUri.queryParameters.forEach((String k, String v) {
            if ((cookies[k] ?? '').isEmpty && v.isNotEmpty) {
              cookies[k] = v;
            }
          });
        }
      }
      final refreshToken = (data['refresh_token'] ?? '').toString();
      final saved = await _finalizeLogin(
        sessdata: cookies['SESSDATA'] ?? '',
        biliJct: cookies['bili_jct'] ?? '',
        dedeUserId: cookies['DedeUserID'] ?? '',
        dedeUserIdCkMd5: cookies['DedeUserID__ckMd5'] ?? '',
        refreshToken: refreshToken,
        buvid3: cookies['buvid3'] ?? _buvid3,
        buvid4: cookies['buvid4'] ?? _buvid4,
        api: api,
      );
      return BilibiliQrPollOutcome(
        status: BiliQrPollStatus.success,
        message: MediaStationL10n.trf(
          '登录成功，用户名：{name}',
          <String, String>{'name': saved.uname},
        ),
        account: saved,
      );
    }

    final msg = (data['message'] ?? '').toString().trim();
    throw BilibiliApiException(
      msg.isEmpty
          ? MediaStationL10n.trf(
              '扫码登录失败（{code}）',
              <String, String>{'code': '$code'},
            )
          : msg,
    );
  }

  /// 通过粘贴的 Cookie 文本登录（按 `;` 拆分键值）。
  Future<BilibiliAccount> loginWithCookieString(
    String raw, {
    required BilibiliApi api,
  }) async {
    final parsed = parseCookieString(raw);
    final sessdata = parsed['SESSDATA'] ?? '';
    if (sessdata.isEmpty) {
      throw FormatException(MediaStationL10n.t('Cookie 中缺少 SESSDATA'));
    }
    return await _finalizeLogin(
      sessdata: sessdata,
      biliJct: parsed['bili_jct'] ?? '',
      dedeUserId: parsed['DedeUserID'] ?? '',
      dedeUserIdCkMd5: parsed['DedeUserID__ckMd5'] ?? '',
      refreshToken: parsed['refresh_token'] ?? '',
      buvid3: parsed['buvid3'] ?? _buvid3,
      buvid4: parsed['buvid4'] ?? _buvid4,
      api: api,
      verifyLogin: true,
    );
  }

  /// 退出登录：删除扩展私有存储里的 `bilibili.account` 并清除 WBI 缓存。
  Future<void> logout({BilibiliApi? api}) async {
    _account = null;
    _consecutiveScanned = 0;
    await storage.remove(accountStorageKey);
    api?.wbi.invalidate();
    syncSettingsDescription();
    _notify();
    ui.toast(MediaStationL10n.t('已退出哔哩哔哩账号'));
  }

  Future<BilibiliAccount> _finalizeLogin({
    required String sessdata,
    required String biliJct,
    required String dedeUserId,
    required String dedeUserIdCkMd5,
    required String refreshToken,
    required String buvid3,
    required String buvid4,
    required BilibiliApi api,
    bool verifyLogin = false,
  }) async {
    if (sessdata.isEmpty) {
      throw BilibiliApiException(
        MediaStationL10n.t('未获取到有效的登录 Cookie（SESSDATA）'),
      );
    }
    final previous = _account;
    if (buvid3.isNotEmpty) _buvid3 = buvid3;
    if (buvid4.isNotEmpty) _buvid4 = buvid4;

    // 先临时写入内存以便随后调用 api.nav() 自动携带新 Cookie
    _account = BilibiliAccount(
      sessdata: sessdata,
      biliJct: biliJct,
      dedeUserId: dedeUserId,
      dedeUserIdCkMd5: dedeUserIdCkMd5,
      refreshToken: refreshToken,
      buvid3: _buvid3,
      buvid4: _buvid4,
    );
    api.wbi.invalidate();

    String uname = '';
    String face = '';
    try {
      final nav = await api.nav();
      if (verifyLogin && !nav.isLogin) {
        _account = previous;
        throw FormatException(MediaStationL10n.t('Cookie 无效或已过期，请重新复制'));
      }
      uname = nav.uname;
      face = nav.face;
    } catch (e) {
      if (verifyLogin) {
        _account = previous;
        rethrow;
      }
    }

    final finalAccount = _account!.copyWith(uname: uname, face: face);
    _account = finalAccount;
    await storage.set(accountStorageKey, finalAccount.toJson());
    syncSettingsDescription();
    _notify();
    final displayName = uname.isNotEmpty ? uname : dedeUserId;
    ui.toast(
      MediaStationL10n.trf(
        '登录成功，用户名：{name}',
        <String, String>{'name': displayName},
      ),
    );
    return finalAccount;
  }

  void syncSettingsDescription() {
    if (settings == null) return;
    if (isLoggedIn) {
      final name = uname.isNotEmpty
          ? uname
          : (_account?.dedeUserId ?? MediaStationL10n.t('已登录'));
      settings!.describe(
        'biliAccount',
        subtitle: MediaStationL10n.trf(
          '已登录：{name}',
          <String, String>{'name': name},
        ),
        buttonLabel: MediaStationL10n.t('退出登录'),
      );
    } else {
      settings!.describe(
        'biliAccount',
        subtitle: MediaStationL10n.t('未登录（最高 480P）'),
        buttonLabel: MediaStationL10n.t('登录'),
      );
    }
  }

  /// 从响应头 `set-cookie`（多值以 `\n` 拼接）中解析键值对。
  static Map<String, String> parseSetCookieHeader(Map<String, String> headers) {
    final result = <String, String>{};
    String? raw;
    headers.forEach((String k, String v) {
      if (k.toLowerCase() == 'set-cookie') {
        raw = raw == null ? v : '$raw\n$v';
      }
    });
    if (raw == null || raw!.isEmpty) return result;

    final lines = raw!.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final semiIdx = line.indexOf(';');
      final pair = semiIdx >= 0 ? line.substring(0, semiIdx).trim() : line;
      final eqIdx = pair.indexOf('=');
      if (eqIdx <= 0) continue;
      final key = pair.substring(0, eqIdx).trim();
      final value = pair.substring(eqIdx + 1).trim();
      if (key.isNotEmpty) {
        result[key] = value;
      }
    }
    return result;
  }

  /// 解析用户粘贴的 Cookie 字符串（按 `;` 拆分键值）。
  static Map<String, String> parseCookieString(String raw) {
    final result = <String, String>{};
    final parts = raw.split(';');
    for (var i = 0; i < parts.length; i++) {
      final segment = parts[i].trim();
      if (segment.isEmpty) continue;
      final eqIdx = segment.indexOf('=');
      if (eqIdx <= 0) continue;
      final key = segment.substring(0, eqIdx).trim();
      final value = segment.substring(eqIdx + 1).trim();
      if (key.isNotEmpty && value.isNotEmpty) {
        result[key] = value;
      }
    }
    return result;
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
