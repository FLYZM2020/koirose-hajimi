import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

/// QQ 音乐本地保存的会话凭据。
class QqSession {
  const QqSession({
    required this.musicId,
    required this.musicKey,
    this.loginType = 2,
    this.nickname = '',
    this.avatarUrl = '',
    this.refreshKey = '',
  });

  final String musicId;
  final String musicKey;
  final int loginType;
  final String nickname;
  final String avatarUrl;
  final String refreshKey;

  bool get isValid => musicId.isNotEmpty && musicKey.isNotEmpty;

  String get displayName => nickname.isNotEmpty ? nickname : 'QQ $musicId';

  String toCookieHeader() =>
      'uin=$musicId; qqmusic_uin=$musicId; qqmusic_key=$musicKey; '
      'qm_keyst=$musicKey; tmeLoginType=$loginType';

  Map<String, Object?> toJson() => <String, Object?>{
        'musicId': musicId,
        'musicKey': musicKey,
        'loginType': loginType,
        'nickname': nickname,
        'avatarUrl': avatarUrl,
        'refreshKey': refreshKey,
      };

  static QqSession? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final musicId = (raw['musicId'] ?? '').toString().trim();
    final musicKey = (raw['musicKey'] ?? '').toString().trim();
    if (musicId.isEmpty || musicKey.isEmpty) return null;
    final ltRaw = raw['loginType'];
    final loginType = ltRaw is int ? ltRaw : int.tryParse('$ltRaw') ?? 2;
    return QqSession(
      musicId: musicId,
      musicKey: musicKey,
      loginType: loginType,
      nickname: (raw['nickname'] ?? '').toString().trim(),
      avatarUrl: (raw['avatarUrl'] ?? '').toString().trim(),
      refreshKey: (raw['refreshKey'] ?? '').toString().trim(),
    );
  }
}

/// QQ 扫码登录票据。
class QqQrTicket {
  const QqQrTicket({
    required this.imageBytes,
    required this.qrsig,
    required this.ptqrtoken,
  });

  final Uint8List imageBytes;
  final String qrsig;
  final int ptqrtoken;
}

/// QQ 扫码轮询状态常量。
abstract final class QqQrPollStatus {
  static const String waiting = 'waiting';
  static const String scanned = 'scanned';
  static const String expired = 'expired';
  static const String refused = 'refused';
  static const String success = 'success';
  static const String error = 'error';
}

class QqQrPollOutcome {
  const QqQrPollOutcome({
    required this.status,
    required this.message,
  });

  final String status;
  final String message;
}

/// QQ 音乐登录态存储与 QQ 扫码 / Cookie 登录流程管理器（风格与 BilibiliAuthStore 对齐）。
class QqAuthStore extends ChangeNotifier {
  QqAuthStore({
    required this.storage,
    required this.net,
    required this.ui,
    this.settings,
  });

  static const String storageKey = 'qq.auth.session.v1';
  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String _ptReferer = 'https://xui.ptlogin2.qq.com/';
  static const String _yqqReferer = 'https://y.qq.com/';
  static const String _qqAppId = '716027609';
  static const String _qqDaid = '383';
  static const String _qqClientId = '100497308';
  static const String _qqLoginJump = 'https://graph.qq.com/oauth2.0/login_jump';
  static const String _qqRedirectUri =
      'https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/';

  final StorageHost storage;
  final NetHost net;
  final UiHost ui;
  final RoseSettings? settings;
  final Random _rng = Random();

  QqSession? _session;
  bool _disposed = false;

  QqSession? get session => _session;
  bool get isLoggedIn => _session != null && _session!.isValid;
  String get displayName => _session?.displayName ?? '';

  void load() {
    _session = QqSession.fromJson(storage.get<Object?>(storageKey));
    syncSettingsDescription();
    _notify();
  }

  void syncSettingsDescription() {
    if (settings == null) return;
    if (isLoggedIn) {
      settings!.describe(
        'qqAccount',
        subtitle: '已登录：${_session!.displayName}',
        buttonLabel: '退出登录',
      );
    } else {
      settings!.describe(
        'qqAccount',
        subtitle: '未登录（会员曲目受限）',
        buttonLabel: '登录',
      );
    }
  }

  Future<void> _saveSession(QqSession? next) async {
    _session = next;
    if (next == null) {
      await storage.remove(storageKey);
    } else {
      await storage.set(storageKey, next.toJson());
    }
    syncSettingsDescription();
    _notify();
  }

  Future<void> logout() async {
    await _saveSession(null);
    ui.toast('已退出 QQ 音乐账号');
  }

  /// 计算 QQ ptqrtoken（seed=0）或 g_tk（seed=5381）。
  static int hash33(String input, {int seed = 0}) {
    var h = seed;
    for (var i = 0; i < input.length; i++) {
      h = (h + ((h << 5) & 0x7fffffff) + input.codeUnitAt(i)) & 0x7fffffff;
    }
    return h;
  }

  static Map<String, String> parseSetCookies(String? rawHeader) {
    final result = <String, String>{};
    if (rawHeader == null || rawHeader.isEmpty) return result;
    final normalized = rawHeader.replaceAll(
      RegExp(r',(?=\s*[A-Za-z0-9_.-]+=)'),
      '\n',
    );
    final lines = normalized.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final firstPart = line.split(';').first.trim();
      final eq = firstPart.indexOf('=');
      if (eq <= 0) continue;
      final k = firstPart.substring(0, eq).trim();
      final v = firstPart.substring(eq + 1).trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        result[k] = v;
      }
    }
    return result;
  }

  static QqSession? parseCookieString(String rawCookie) {
    final map = <String, String>{};
    final parts = rawCookie.split(';');
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i].trim();
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final k = part.substring(0, eq).trim();
      final v = part.substring(eq + 1).trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        map[k] = v;
      }
    }
    var uin = map['uin'] ??
        map['qqmusic_uin'] ??
        map['p_uin'] ??
        map['wxuin'] ??
        map['euin'] ??
        '';
    uin = uin.replaceFirst(RegExp(r'^[oO]0*'), '').trim();
    final key = map['qm_keyst'] ?? map['qqmusic_key'] ?? '';
    if (uin.isEmpty || key.isEmpty) return null;
    final loginType =
        (key.startsWith('W_X') || map.containsKey('wxuin')) ? 1 : 2;
    return QqSession(musicId: uin, musicKey: key, loginType: loginType);
  }

  /// 1. 申请 QQ 登录二维码图片与 `qrsig`。
  Future<QqQrTicket> generateQr() async {
    final t = _rng.nextDouble().toStringAsFixed(16);
    final uri = Uri.parse('https://ssl.ptlogin2.qq.com/ptqrshow').replace(
      queryParameters: <String, String>{
        'appid': _qqAppId,
        'e': '2',
        'l': 'M',
        's': '3',
        'd': '72',
        'v': '4',
        't': t,
        'daid': _qqDaid,
        'pt_3rd_aid': _qqClientId,
      },
    );
    final resp = await net.get(
      uri,
      headers: const <String, String>{
        'user-agent': _ua,
        'referer': _ptReferer,
      },
      type: NetResponseType.bytes,
      timeout: const Duration(seconds: 12),
    );
    if (resp.status != 200 || resp.bytes.isEmpty) {
      throw Exception('获取二维码失败（HTTP ${resp.status}）');
    }
    final cookies = parseSetCookies(resp.headers['set-cookie']);
    final qrsig = cookies['qrsig'] ?? '';
    if (qrsig.isEmpty) {
      throw Exception('未从登录服务返回 qrsig，请重试');
    }
    return QqQrTicket(
      imageBytes: resp.bytes,
      qrsig: qrsig,
      ptqrtoken: hash33(qrsig, seed: 0),
    );
  }

  /// 2. 轮询 QQ 二维码扫码状态；确认后自动完成 OAuth 与 QQ 音乐会话交换。
  Future<QqQrPollOutcome> pollQr(QqQrTicket ticket) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final uri = Uri.parse('https://ssl.ptlogin2.qq.com/ptqrlogin').replace(
      queryParameters: <String, String>{
        'u1': _qqLoginJump,
        'ptqrtoken': '${ticket.ptqrtoken}',
        'ptredirect': '0',
        'h': '1',
        't': '1',
        'g': '1',
        'from_ui': '1',
        'ptlang': '2052',
        'action': '0-0-$nowMs',
        'js_ver': '20102616',
        'js_type': '1',
        'login_sig': '',
        'pt_uistyle': '40',
        'aid': _qqAppId,
        'daid': _qqDaid,
        'pt_3rd_aid': _qqClientId,
        'has_onekey': '1',
      },
    );
    final resp = await net.get(
      uri,
      headers: <String, String>{
        'user-agent': _ua,
        'referer': _ptReferer,
        'cookie': 'qrsig=${ticket.qrsig}',
      },
      timeout: const Duration(seconds: 12),
    );
    final body = resp.text.trim();
    final args = _parsePtuiCbArgs(body);
    if (args.length < 5) {
      final preview = body.length > 80 ? body.substring(0, 80) : body;
      return QqQrPollOutcome(
        status: QqQrPollStatus.error,
        message: '扫码状态解析失败（HTTP ${resp.status}：$preview）',
      );
    }
    final code = args[0];
    final redirectUrl = args[2];
    final msg = args[4];
    final nick = args.length > 5 ? args[5] : '';

    if (code == '66') {
      return const QqQrPollOutcome(
        status: QqQrPollStatus.waiting,
        message: '请使用手机 QQ 扫码登录',
      );
    }
    if (code == '67') {
      return const QqQrPollOutcome(
        status: QqQrPollStatus.scanned,
        message: '已扫码，请在手机 QQ 上点击确认',
      );
    }
    if (code == '65') {
      return const QqQrPollOutcome(
        status: QqQrPollStatus.expired,
        message: '二维码已过期，正在刷新…',
      );
    }
    if (code == '68') {
      return QqQrPollOutcome(
        status: QqQrPollStatus.refused,
        message: msg.isNotEmpty ? msg : '已取消本次登录',
      );
    }
    if (code == '0' && redirectUrl.isNotEmpty) {
      final session = await _completeQrExchange(
        redirectUrl,
        fallbackNickname: nick,
      );
      await _saveSession(session);
      ui.toast('QQ 音乐已登录：${session.displayName}');
      return QqQrPollOutcome(
        status: QqQrPollStatus.success,
        message: '登录成功：${session.displayName}',
      );
    }
    return QqQrPollOutcome(
      status: QqQrPollStatus.error,
      message: msg.isNotEmpty ? msg : '登录返回状态 $code',
    );
  }

  /// 3. Cookie 兜底登录。
  Future<void> loginWithCookieString(String rawCookie) async {
    final parsed = parseCookieString(rawCookie);
    if (parsed == null) {
      throw Exception('Cookie 缺少 uin 或 qm_keyst / qqmusic_key');
    }
    final enriched = await _fetchUserProfile(parsed);
    await _saveSession(enriched);
    ui.toast('QQ 音乐已登录：${enriched.displayName}');
  }

  Future<QqSession> _completeQrExchange(
    String checkSigUrl, {
    String fallbackNickname = '',
  }) async {
    // 强制 nodirect=1，避免 302 跳转导致响应头 Set-Cookie 中的 p_skey 丢失
    final rawSigUri = Uri.parse(checkSigUrl);
    final sigParams = Map<String, String>.from(rawSigUri.queryParameters);
    sigParams['nodirect'] = '1';
    final sigUri = rawSigUri.replace(queryParameters: sigParams);

    final sigResp = await net.get(
      sigUri,
      headers: const <String, String>{
        'user-agent': _ua,
        'referer': _ptReferer,
      },
      timeout: const Duration(seconds: 15),
    );
    final cookies = parseSetCookies(sigResp.headers['set-cookie']);
    final pSkey = cookies['p_skey'] ?? cookies['skey'] ?? '';
    if (pSkey.isEmpty) {
      final keys = cookies.keys.join(',');
      throw Exception(
        '未能获取 OAuth p_skey（HTTP ${sigResp.status}，cookies=[$keys]），可改用 Cookie 登录',
      );
    }

    final gTk = hash33(pSkey, seed: 5381);
    final cookieHeader = _joinCookies(cookies);
    final formBody = Uri(
      queryParameters: <String, String>{
        'response_type': 'code',
        'client_id': _qqClientId,
        'redirect_uri': _qqRedirectUri,
        'scope': 'get_user_info,get_app_friends',
        'state': 'state',
        'switch': '',
        'from_ptlogin': '1',
        'src': '1',
        'update_auth': '1',
        'openapi': '1010_1030',
        'g_tk': '$gTk',
        'auth_time': '${DateTime.now().millisecondsSinceEpoch}',
        'ui': _randomUuid(),
      },
    ).query;
    final authResp = await net.post(
      Uri.parse('https://graph.qq.com/oauth2.0/authorize'),
      headers: <String, String>{
        'user-agent': _ua,
        'referer': 'https://graph.qq.com/oauth2.0/show?which=Login&display=pc'
            '&response_type=code&client_id=$_qqClientId',
        'content-type': 'application/x-www-form-urlencoded',
        'cookie': cookieHeader,
      },
      body: formBody,
      timeout: const Duration(seconds: 15),
    );

    final code = _extractOAuthCode(authResp);
    if (code == null || code.isEmpty) {
      throw Exception('未从 OAuth 跳转中提取到 code，请重试或改用 Cookie 登录');
    }

    final payload = <String, Object?>{
      'comm': <String, Object?>{
        'ct': 11,
        'cv': 13020508,
        'v': 13020508,
        'tmeAppID': 'qqmusic',
        'format': 'json',
        'inCharset': 'utf-8',
        'outCharset': 'utf-8',
        'tmeLoginType': '2',
      },
      'req_0': <String, Object?>{
        'module': 'QQConnectLogin.LoginServer',
        'method': 'QQLogin',
        'param': <String, Object?>{
          'code': code,
        },
      },
    };
    final loginResp = await net.post(
      Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
      headers: const <String, String>{
        'user-agent': _ua,
        'referer': _yqqReferer,
        'content-type': 'application/json; charset=utf-8',
      },
      body: jsonEncode(payload),
      timeout: const Duration(seconds: 15),
    );
    final decoded = _tryDecodeMap(loginResp.text);
    final req0 = _asMap(decoded?['req_0']);
    final data = _asMap(req0?['data']);
    if (data == null) {
      throw Exception('QQ 音乐会话交换返回异常');
    }
    final musicId = '${data['musicid'] ?? data['uin'] ?? ''}'.trim();
    final musicKey =
        '${data['musickey'] ?? data['qm_keyst'] ?? data['str_musicid'] ?? ''}'
            .trim();
    if (musicId.isEmpty || musicKey.isEmpty) {
      throw Exception('会话交换未返回有效凭据（code=${req0?['code']}）');
    }
    final refreshKey = '${data['refresh_key'] ?? ''}'.trim();
    final nick =
        '${data['nick'] ?? data['nickname'] ?? fallbackNickname}'.trim();
    final avatar = '${data['headimgurl'] ?? data['headpic'] ?? ''}'.trim();

    final base = QqSession(
      musicId: musicId,
      musicKey: musicKey,
      loginType: 2,
      nickname: nick,
      avatarUrl: _ensureHttps(avatar),
      refreshKey: refreshKey,
    );
    return _fetchUserProfile(base);
  }

  Future<QqSession> _fetchUserProfile(QqSession session) async {
    try {
      final uri = Uri.parse(
        'https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg',
      ).replace(
        queryParameters: <String, String>{
          'format': 'json',
          'cid': '205360838',
          'userid': session.musicId,
          'reqfrom': '1',
          'reqtype': '0',
        },
      );
      final resp = await net.get(
        uri,
        headers: <String, String>{
          'user-agent': _ua,
          'referer': _yqqReferer,
          'cookie': session.toCookieHeader(),
        },
        timeout: const Duration(seconds: 10),
      );
      final map = _tryDecodeMap(resp.text);
      final data = _asMap(map?['data']);
      final creator = _asMap(data?['creator']);
      if (creator != null) {
        final nick = (creator['nick'] ?? '').toString().trim();
        final headpic = (creator['headpic'] ?? '').toString().trim();
        return QqSession(
          musicId: session.musicId,
          musicKey: session.musicKey,
          loginType: session.loginType,
          nickname: nick.isNotEmpty ? nick : session.nickname,
          avatarUrl:
              headpic.isNotEmpty ? _ensureHttps(headpic) : session.avatarUrl,
          refreshKey: session.refreshKey,
        );
      }
    } catch (_) {}
    return session;
  }

  String _randomUuid() {
    const hex = '0123456789ABCDEF';
    final buf = StringBuffer();
    for (var i = 0; i < 36; i++) {
      if (i == 8 || i == 13 || i == 18 || i == 23) {
        buf.write('-');
      } else {
        buf.write(hex[_rng.nextInt(16)]);
      }
    }
    return buf.toString();
  }

  static String? _extractOAuthCode(NetResponse resp) {
    final finalUri = resp.finalUrl;
    if (finalUri != null) {
      final fromQuery = finalUri.queryParameters['code'];
      if (fromQuery != null && fromQuery.isNotEmpty) return fromQuery;
      final m = RegExp(r'[?&]code=([A-Za-z0-9_-]+)').firstMatch('$finalUri');
      if (m != null) return m.group(1);
    }
    final loc = resp.headers['location'] ?? '';
    if (loc.isNotEmpty) {
      final m = RegExp(r'[?&]code=([A-Za-z0-9_-]+)').firstMatch(loc);
      if (m != null) return m.group(1);
    }
    final bodyMatch =
        RegExp(r'[?&]code=([A-Za-z0-9_-]+)').firstMatch(resp.text);
    if (bodyMatch != null) return bodyMatch.group(1);
    return null;
  }

  static String _joinCookies(Map<String, String> cookies) {
    final parts = <String>[];
    cookies.forEach((String k, String v) {
      parts.add('$k=$v');
    });
    return parts.join('; ');
  }

  static List<String> _parsePtuiCbArgs(String body) {
    final startIdx = body.indexOf('ptuiCB(');
    if (startIdx < 0) return <String>[];
    final openParen = startIdx + 7;
    final closeParen = body.lastIndexOf(')');
    if (closeParen <= openParen) return <String>[];
    final inner = body.substring(openParen, closeParen);

    final args = <String>[];
    var i = 0;
    while (i < inner.length) {
      while (i < inner.length &&
          (inner[i] == ' ' || inner[i] == '\t' || inner[i] == ',')) {
        i++;
      }
      if (i >= inner.length) break;
      final ch = inner[i];
      if (ch == "'" || ch == '"') {
        final quote = ch;
        i++;
        final buf = StringBuffer();
        while (i < inner.length) {
          final c = inner[i];
          if (c == '\\' && i + 1 < inner.length) {
            buf.write(inner[i + 1]);
            i += 2;
            continue;
          }
          if (c == quote) {
            i++;
            break;
          }
          buf.write(c);
          i++;
        }
        args.add(buf.toString());
      } else {
        final buf = StringBuffer();
        while (i < inner.length && inner[i] != ',') {
          buf.write(inner[i]);
          i++;
        }
        args.add(buf.toString().trim());
      }
    }
    return args;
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

  static String _ensureHttps(String url) {
    final clean = url.trim();
    if (clean.isEmpty) return '';
    if (clean.startsWith('//')) return 'https:$clean';
    if (clean.startsWith('http://')) return 'https://${clean.substring(7)}';
    return clean;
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
