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
    this.encryptUin = '',
  });

  final String musicId;
  final String musicKey;
  final int loginType;
  final String nickname;
  final String avatarUrl;
  final String refreshKey;
  final String encryptUin;

  bool get isValid => musicId.isNotEmpty && musicKey.isNotEmpty;

  String get displayName => nickname.isNotEmpty ? nickname : 'QQ $musicId';

  String toCookieHeader() {
    final parts = <String>[
      'uin=$musicId',
      if (loginType == 1) 'wxuin=$musicId',
      'qqmusic_uin=$musicId',
      'qqmusic_key=$musicKey',
      'qm_keyst=$musicKey',
      'tmeLoginType=$loginType',
      if (loginType == 1) 'login_type=2',
      if (encryptUin.isNotEmpty) 'euin=$encryptUin',
    ];
    return parts.join('; ');
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'musicId': musicId,
        'musicKey': musicKey,
        'loginType': loginType,
        'nickname': nickname,
        'avatarUrl': avatarUrl,
        'refreshKey': refreshKey,
        'encryptUin': encryptUin,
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
      encryptUin:
          (raw['encryptUin'] ?? raw['euin'] ?? '').toString().trim(),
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
  bool _sessionExpired = false;
  DateTime? _lastRefreshAttempt;

  static const Duration _refreshCooldown = Duration(minutes: 5);

  QqSession? get session => _session;
  bool get isLoggedIn => _session != null && _session!.isValid;
  bool get sessionExpired => _sessionExpired;
  String get displayName => _session?.displayName ?? '';

  void load() {
    _session = QqSession.fromJson(storage.get<Object?>(storageKey));
    _sessionExpired = false;
    _lastRefreshAttempt = null;
    syncSettingsDescription();
    _notify();
  }

  void syncSettingsDescription() {
    if (settings == null) return;
    if (isLoggedIn) {
      settings!.describe(
        'qqAccount',
        subtitle: _sessionExpired
            ? '登录态已过期（${_session!.displayName}），请重新登录'
            : '已登录：${_session!.displayName}',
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
    _sessionExpired = false;
    _lastRefreshAttempt = null;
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
    return parseSetCookiesForHost(rawHeader);
  }

  /// 解析 `Set-Cookie` 响应头，支持按目标域名（如 `graph.qq.com`）优先选取作用域匹配的 Cookie，
  /// 避免跨子域（如 `ptlogin2.graph.qq.com`）或空值覆盖掉 `graph.qq.com` 的 `p_skey`。
  static Map<String, String> parseSetCookiesForHost(
    String? rawHeader, {
    String? preferredDomain,
  }) {
    final result = <String, String>{};
    if (rawHeader == null || rawHeader.isEmpty) return result;
    final pref = preferredDomain?.trim().toLowerCase() ?? '';
    final preferredKeys = <String>{};

    final normalized = rawHeader.replaceAll(
      RegExp(r',(?=\s*[A-Za-z0-9_.-]+=)'),
      '\n',
    );
    final lines = normalized.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final segments = line.split(';');
      final firstPart = segments.first.trim();
      final eq = firstPart.indexOf('=');
      if (eq <= 0) continue;
      final k = firstPart.substring(0, eq).trim();
      final v = firstPart.substring(eq + 1).trim();
      if (k.isEmpty || v.isEmpty) continue;

      String domain = '';
      for (var j = 1; j < segments.length; j++) {
        final attr = segments[j].trim();
        final aEq = attr.indexOf('=');
        if (aEq <= 0) continue;
        final ak = attr.substring(0, aEq).trim().toLowerCase();
        if (ak == 'domain') {
          domain = attr.substring(aEq + 1).trim().toLowerCase();
          if (domain.startsWith('.')) domain = domain.substring(1);
          break;
        }
      }

      if (pref.isNotEmpty && domain.isNotEmpty) {
        final matchesPref = pref == domain || pref.endsWith('.$domain');
        if (!matchesPref) {
          // 跳过明确属于其它子域（例如 ptlogin2.graph.qq.com）的 Cookie
          continue;
        }
        final isExactPref = domain == pref;
        if (isExactPref) {
          result[k] = v;
          preferredKeys.add(k);
          continue;
        }
        if (preferredKeys.contains(k)) {
          // 已有精确命中目标域名的同名 Cookie，不被更宽泛的父域覆盖
          continue;
        }
      }

      result[k] = v;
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
    final rawEuin = (map['euin'] ?? map['encrypt_uin'] ?? '').trim();
    var uin = map['uin'] ??
        map['qqmusic_uin'] ??
        map['p_uin'] ??
        map['wxuin'] ??
        rawEuin;
    final isNumericOrO = RegExp(r'^[oO]?\d+$').hasMatch(uin.trim());
    if (isNumericOrO) {
      uin = uin.replaceFirst(RegExp(r'^[oO]0*'), '').trim();
    } else {
      uin = uin.trim();
    }
    final key = map['qm_keyst'] ?? map['qqmusic_key'] ?? '';
    if (uin.isEmpty || key.isEmpty) return null;
    final loginType =
        (key.startsWith('W_X') || map.containsKey('wxuin')) ? 1 : 2;
    final euin = rawEuin.isNotEmpty
        ? rawEuin
        : (RegExp(r'^\d+$').hasMatch(uin) ? '' : uin);
    return QqSession(
      musicId: uin,
      musicKey: key,
      loginType: loginType,
      encryptUin: euin,
    );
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

  static String _withNodirect1(String checkSigUrl) {
    final re = RegExp(r'([?&])nodirect=[^&]*');
    if (re.hasMatch(checkSigUrl)) {
      return checkSigUrl.replaceFirstMapped(re, (Match m) => '${m.group(1)}nodirect=1');
    }
    return checkSigUrl.contains('?')
        ? '$checkSigUrl&nodirect=1'
        : '$checkSigUrl?nodirect=1';
  }

  static String _encodeFormBody(Map<String, String> params) {
    final parts = <String>[];
    params.forEach((String k, String v) {
      parts.add('${Uri.encodeQueryComponent(k)}=${Uri.encodeQueryComponent(v)}');
    });
    return parts.join('&');
  }

  static String? _headerIgnoreCase(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    String? found;
    headers.forEach((String k, String v) {
      if (k.toLowerCase() == target) {
        found = v;
      }
    });
    return found;
  }

  static String _safeUrlSummary(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '-';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return '-';
    return '${uri.host}${uri.path}';
  }

  static String _safeErrorSnippet(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return '';
    final titleMatch =
        RegExp(r'<title[^>]*>([^<]{1,40})', caseSensitive: false)
            .firstMatch(trimmed);
    if (titleMatch != null) {
      final title = titleMatch.group(1)!.trim();
      if (title.isNotEmpty) return '，page=$title';
    }
    final errMatch = RegExp(
      r'"(?:error_description|msg|message)"\s*:\s*"([^"]{1,40})"',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (errMatch != null) {
      final msg = errMatch.group(1)!.trim();
      if (msg.isNotEmpty) return '，msg=$msg';
    }
    return '';
  }

  Future<QqSession> _completeQrExchange(
    String checkSigUrl, {
    String fallbackNickname = '',
  }) async {
    // 强制 nodirect=1，避免 302 跳转导致响应头 Set-Cookie 中的 p_skey 丢失；
    // 仅替换 nodirect 参数，保持 ptsigx / s_url 等原始编码字节不变。
    final sigUri = Uri.parse(_withNodirect1(checkSigUrl));

    final sigResp = await net.get(
      sigUri,
      headers: const <String, String>{
        'user-agent': _ua,
        'referer': _ptReferer,
      },
      timeout: const Duration(seconds: 15),
    );
    final rawSetCookie = _headerIgnoreCase(sigResp.headers, 'set-cookie');
    final cookies = parseSetCookiesForHost(
      rawSetCookie,
      preferredDomain: 'graph.qq.com',
    );
    final rawPskey = cookies['p_skey'] ?? '';
    final pSkey = rawPskey.isNotEmpty ? rawPskey : (cookies['skey'] ?? '');
    if (pSkey.isEmpty) {
      final keys = cookies.keys.join(',');
      throw Exception(
        '未能获取 OAuth p_skey（HTTP ${sigResp.status}，cookies=[$keys]），可改用 Cookie 登录',
      );
    }

    final gTk = hash33(pSkey, seed: 5381);
    final cookieHeader = _joinCookies(cookies);
    final authorizeReferer =
        'https://graph.qq.com/oauth2.0/show?which=Login&display=pc'
        '&response_type=code&client_id=$_qqClientId'
        '&redirect_uri=${Uri.encodeQueryComponent(_qqRedirectUri)}';

    // 依次尝试实时授权页参数（openapi=1010）与历史兼容参数（openapi=1010_1030 / update_auth=0）
    final attempts = <List<String>>[
      const <String>['get_user_info', '1010', '1'],
      const <String>['get_user_info,get_app_friends', '1010_1030', '1'],
      const <String>['get_user_info', '1010', '0'],
    ];

    String? code;
    NetResponse? lastAuthResp;
    for (var i = 0; i < attempts.length; i++) {
      final spec = attempts[i];
      final formBody = _encodeFormBody(<String, String>{
        'response_type': 'code',
        'client_id': _qqClientId,
        'redirect_uri': _qqRedirectUri,
        'scope': spec[0],
        'state': 'state',
        'switch': '',
        'from_ptlogin': '1',
        'src': '1',
        'update_auth': spec[2],
        'openapi': spec[1],
        'g_tk': '$gTk',
        'auth_time': '${DateTime.now().millisecondsSinceEpoch}',
        'ui': _randomUuid(),
      });
      final authResp = await net.post(
        Uri.parse('https://graph.qq.com/oauth2.0/authorize'),
        headers: <String, String>{
          'user-agent': _ua,
          'origin': 'https://graph.qq.com',
          'referer': authorizeReferer,
          'content-type': 'application/x-www-form-urlencoded',
          'cookie': cookieHeader,
        },
        body: formBody,
        timeout: const Duration(seconds: 15),
      );
      lastAuthResp = authResp;
      code = _extractOAuthCode(authResp);
      if (code != null && code.isNotEmpty) break;
    }

    if (code == null || code.isEmpty) {
      final resp = lastAuthResp;
      final status = resp?.status ?? 0;
      final finalSummary = _safeUrlSummary('${resp?.finalUrl ?? ''}');
      final locSummary =
          _safeUrlSummary(_headerIgnoreCase(resp?.headers ?? const <String, String>{}, 'location') ?? '');
      final snippet = _safeErrorSnippet(resp?.text ?? '');
      final cookieKeys = cookies.keys.join(',');
      throw Exception(
        '未从 OAuth 跳转中提取到 code（HTTP $status，sig=${sigResp.status}，'
        'hasPskey=${rawPskey.isNotEmpty}，final=$finalSummary，loc=$locSummary，'
        'cookies=[$cookieKeys]$snippet），请重试或改用 Cookie 登录',
      );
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
    final encryptUin =
        '${data['encrypt_uin'] ?? data['encryptUin'] ?? data['euin'] ?? ''}'
            .trim();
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
      encryptUin: encryptUin,
    );
    return _fetchUserProfile(base);
  }

  /// 使用持久化保存的 `refreshKey` 通过 `music.login.LoginServer / Login` 静默续期 `musickey`。
  ///
  /// - 续期成功时写回最新凭据并清除过期标记，返回 `true`。
  /// - 服务端明确拒绝（`code != 0` 或未返回有效 `musickey`）时标记 [sessionExpired]，返回 `false`。
  /// - 默认带有 5 分钟冷却，防止批量点歌期间重复高频请求登录接口。
  Future<bool> refreshSessionIfNeeded({
    bool force = false,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final s = _session;
    if (s == null || !s.isValid || s.refreshKey.isEmpty) {
      return false;
    }
    final now = DateTime.now();
    if (!force &&
        _lastRefreshAttempt != null &&
        now.difference(_lastRefreshAttempt!) < _refreshCooldown) {
      return false;
    }
    _lastRefreshAttempt = now;

    final numericId = int.tryParse(s.musicId) ?? 0;
    final loginMode = s.loginType == 1 ? 1 : 2;
    final payload = <String, Object?>{
      'comm': <String, Object?>{
        'ct': 11,
        'cv': 13020508,
        'v': 13020508,
        'tmeAppID': 'qqmusic',
        'format': 'json',
        'inCharset': 'utf-8',
        'outCharset': 'utf-8',
        'tmeLoginType': loginMode,
      },
      'req_0': <String, Object?>{
        'module': 'music.login.LoginServer',
        'method': 'Login',
        'param': <String, Object?>{
          'str_musicid': s.musicId,
          'musicid': numericId,
          'musickey': s.musicKey,
          'refresh_key': s.refreshKey,
          'loginMode': loginMode,
        },
      },
    };
    try {
      final resp = await net.post(
        Uri.parse('https://u.y.qq.com/cgi-bin/musicu.fcg'),
        headers: <String, String>{
          'user-agent': _ua,
          'referer': _yqqReferer,
          'content-type': 'application/json; charset=utf-8',
          'cookie': s.toCookieHeader(),
        },
        body: jsonEncode(payload),
        timeout: timeout,
      );
      if (resp.status != 200) return false;
      final root = _tryDecodeMap(resp.text);
      final req0 = _asMap(root?['req_0']);
      if (root == null || req0 == null) return false;
      final rootCode = _toInt(root['code']);
      final reqCode = _toInt(req0['code']);
      final data = _asMap(req0['data']);
      if (rootCode == 0 && reqCode == 0 && data != null) {
        final newKey = '${data['musickey'] ?? data['qm_keyst'] ?? ''}'.trim();
        if (newKey.isNotEmpty) {
          final newRefresh = '${data['refresh_key'] ?? ''}'.trim();
          final newEuin =
              '${data['encryptUin'] ?? data['encrypt_uin'] ?? data['euin'] ?? ''}'
                  .trim();
          final newNick = '${data['nick'] ?? data['nickname'] ?? ''}'.trim();
          final newAvatar =
              '${data['logo'] ?? data['headimgurl'] ?? data['headpic'] ?? ''}'
                  .trim();
          await _saveSession(
            QqSession(
              musicId: s.musicId,
              musicKey: newKey,
              loginType: s.loginType,
              nickname: newNick.isNotEmpty ? newNick : s.nickname,
              avatarUrl: newAvatar.isNotEmpty
                  ? _ensureHttps(newAvatar)
                  : s.avatarUrl,
              refreshKey: newRefresh.isNotEmpty ? newRefresh : s.refreshKey,
              encryptUin: newEuin.isNotEmpty ? newEuin : s.encryptUin,
            ),
          );
          return true;
        }
      }
      _sessionExpired = true;
      syncSettingsDescription();
      _notify();
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 将外部接口返回的加密 UIN（`euin`）写回并持久化到当前会话。
  Future<void> saveEncryptUin(String euin) async {
    final clean = euin.trim();
    final s = _session;
    if (clean.isEmpty || s == null || !s.isValid || s.encryptUin == clean) {
      return;
    }
    await _saveSession(
      QqSession(
        musicId: s.musicId,
        musicKey: s.musicKey,
        loginType: s.loginType,
        nickname: s.nickname,
        avatarUrl: s.avatarUrl,
        refreshKey: s.refreshKey,
        encryptUin: clean,
      ),
    );
  }

  /// 确保已获取当前账号的加密 UIN（`euin`），供新版 `musicu.fcg` 收藏歌单与我喜欢接口使用。
  Future<String> ensureEncryptUin() async {
    final s = _session;
    if (s == null || !s.isValid) return '';
    if (s.encryptUin.isNotEmpty) return s.encryptUin;
    final enriched = await _fetchUserProfile(s);
    if (enriched.encryptUin.isNotEmpty && enriched.encryptUin != s.encryptUin) {
      await _saveSession(enriched);
      return enriched.encryptUin;
    }
    final fromDiss = await _fetchEncryptUinFromCreatedDiss(s);
    if (fromDiss.isNotEmpty) {
      await saveEncryptUin(fromDiss);
      return fromDiss;
    }
    return '';
  }

  Future<String> _fetchEncryptUinFromCreatedDiss(QqSession session) async {
    try {
      final gTk = hash33(session.musicKey, seed: 5381);
      final uri = Uri.parse(
        'https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss',
      ).replace(
        queryParameters: <String, String>{
          'hostuin': session.musicId,
          'loginUin': session.musicId,
          'sin': '0',
          'size': '1',
          'g_tk': '$gTk',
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
          'cookie': session.toCookieHeader(),
        },
        timeout: const Duration(seconds: 8),
      );
      final map = _tryDecodeMap(resp.text);
      final data = _asMap(map?['data']);
      return (data?['encrypt_uin'] ?? '').toString().trim();
    } catch (_) {
      return '';
    }
  }

  Future<QqSession> _fetchUserProfile(QqSession session) async {
    try {
      final gTk = hash33(session.musicKey, seed: 5381);
      final uri = Uri.parse(
        'https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg',
      ).replace(
        queryParameters: <String, String>{
          'format': 'json',
          'cid': '205360838',
          'userid': session.musicId,
          'loginUin': session.musicId,
          'g_tk': '$gTk',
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
        final euin =
            (creator['encrypt_uin'] ?? creator['euin'] ?? '').toString().trim();
        return QqSession(
          musicId: session.musicId,
          musicKey: session.musicKey,
          loginType: session.loginType,
          nickname: nick.isNotEmpty ? nick : session.nickname,
          avatarUrl:
              headpic.isNotEmpty ? _ensureHttps(headpic) : session.avatarUrl,
          refreshKey: session.refreshKey,
          encryptUin: euin.isNotEmpty ? euin : session.encryptUin,
        );
      }
    } catch (_) {}
    return session;
  }

  String _randomUuid() {
    const hex = '0123456789abcdef';
    final buf = StringBuffer();
    for (var i = 0; i < 36; i++) {
      if (i == 8 || i == 13 || i == 18 || i == 23) {
        buf.write('-');
      } else if (i == 14) {
        buf.write('4');
      } else if (i == 19) {
        buf.write(hex[8 + _rng.nextInt(4)]);
      } else {
        buf.write(hex[_rng.nextInt(16)]);
      }
    }
    return buf.toString();
  }

  static String? _extractCodeFromString(String raw) {
    if (raw.isEmpty) return null;
    final direct =
        RegExp(r'[?&#]code=([A-Za-z0-9_-]{6,})').firstMatch(raw);
    if (direct != null) return direct.group(1);
    final encoded = RegExp(
      r'(?:%3[fF]|%26|%23)code%3[dD]([A-Za-z0-9_-]{6,})',
    ).firstMatch(raw);
    if (encoded != null) return encoded.group(1);
    return null;
  }

  static String? _extractOAuthCode(NetResponse resp) {
    final finalUri = resp.finalUrl;
    if (finalUri != null) {
      final fromQuery = finalUri.queryParameters['code'];
      if (fromQuery != null && fromQuery.length >= 6) return fromQuery;
      final fromRaw = _extractCodeFromString('$finalUri');
      if (fromRaw != null) return fromRaw;
    }
    final loc = _headerIgnoreCase(resp.headers, 'location') ?? '';
    if (loc.isNotEmpty) {
      final fromLoc = _extractCodeFromString(loc);
      if (fromLoc != null) return fromLoc;
    }
    final fromBody = _extractCodeFromString(resp.text);
    if (fromBody != null) return fromBody;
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

  static int _toInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is double) return raw.round();
    return int.tryParse('${raw ?? ''}') ?? 0;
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
