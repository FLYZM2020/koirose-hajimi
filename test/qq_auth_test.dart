import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/sources/qq/qq_auth.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

void main() {
  group('QqAuthStore OAuth 扫码与 Cookie 解析', () {
    test('parseSetCookiesForHost 优先选取 graph.qq.com 的 p_skey 且过滤无关子域', () {
      const raw =
          'pt2gguin=o123456; EXPIRES=Fri, 02-Jan-2030 00:00:00 GMT; PATH=/; DOMAIN=qq.com\n'
          'uin=o123456; PATH=/; DOMAIN=qq.com\n'
          'skey=@skey123; PATH=/; DOMAIN=qq.com\n'
          'p_skey=graph_pskey_real; PATH=/; DOMAIN=graph.qq.com\n'
          'p_skey=other_sub_pskey; PATH=/; DOMAIN=ptlogin2.graph.qq.com\n'
          'p_skey=broad_qq_pskey; PATH=/; DOMAIN=qq.com\n'
          'p_skey=; EXPIRES=Thu, 01-Jan-1970 00:00:00 GMT; PATH=/; DOMAIN=graph.qq.com\n'
          'pt4_token=tok_graph; PATH=/; DOMAIN=graph.qq.com';

      final cookies = QqAuthStore.parseSetCookiesForHost(
        raw,
        preferredDomain: 'graph.qq.com',
      );
      expect(cookies['p_skey'], 'graph_pskey_real');
      expect(cookies['skey'], '@skey123');
      expect(cookies['uin'], 'o123456');
      expect(cookies['pt4_token'], 'tok_graph');
    });

    test('pollQr 完整流程：保留 check_sig 编码、修正 switch= 与 Origin、支持 openapi 自动回退',
        () async {
      String? capturedSigUrl;
      final authorizeBodies = <String>[];
      final authorizeHeaders = <Map<String, String>?>[];
      var authAttempt = 0;

      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.host == 'ssl.ptlogin2.qq.com' && url.path == '/ptqrlogin') {
          return NetResponse(
            status: 200,
            headers: const {},
            text:
                "ptuiCB('0','0','https://ssl.ptlogin2.graph.qq.com/check_sig?pttype=1&uin=123456&nodirect=0&ptsigx=SIG_RAW&f_url=&s_url=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump','0','登录成功！','测试用户')",
          );
        }
        if (url.host == 'ssl.ptlogin2.graph.qq.com' &&
            url.path == '/check_sig') {
          capturedSigUrl = url.toString();
          return NetResponse(
            status: 200,
            headers: const {
              'set-cookie':
                  'uin=o123456; PATH=/; DOMAIN=qq.com\nskey=@abc; PATH=/; DOMAIN=qq.com\np_uin=o123456; PATH=/; DOMAIN=graph.qq.com\np_skey=secret_pskey_val; PATH=/; DOMAIN=graph.qq.com',
            },
            text: '',
          );
        }
        if (url.host == 'graph.qq.com' && url.path == '/oauth2.0/authorize') {
          authAttempt++;
          authorizeBodies.add('$body');
          authorizeHeaders.add(headers);
          if (authAttempt == 1) {
            // 首次尝试 openapi=1010 模拟未返回 code，验证自动回退到 openapi=1010_1030
            return NetResponse(
              status: 302,
              headers: const {
                'location': 'https://graph.qq.com/oauth2.0/show?which=Login',
              },
              text: '',
            );
          }
          return NetResponse(
            status: 302,
            headers: const {
              'Location':
                  'https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/&code=ABCDEF1234567890&state=state',
            },
            text: '',
          );
        }
        if (url.host == 'u.y.qq.com' && url.path == '/cgi-bin/musicu.fcg') {
          final map = jsonDecode(body as String) as Map;
          expect(map['req_0']['param']['code'], 'ABCDEF1234567890');
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'req_0': {
                'code': 0,
                'data': {
                  'musicid': '123456',
                  'musickey': 'Q_H_L_testkey',
                  'nick': '测试用户',
                },
              },
            }),
          );
        }
        return NetResponse(status: 200, headers: const {}, text: '{}');
      });

      final storage = FakeStorageHost();
      final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
        ..load();
      addTearDown(auth.dispose);

      final outcome = await auth.pollQr(
        QqQrTicket(
          imageBytes: Uint8List(4),
          qrsig: 'test_qrsig',
          ptqrtoken: 123,
        ),
      );
      expect(outcome.status, QqQrPollStatus.success);
      expect(auth.isLoggedIn, isTrue);
      expect(auth.session!.musicId, '123456');
      expect(capturedSigUrl, contains('nodirect=1'));
      expect(capturedSigUrl, contains('f_url='));
      expect(authorizeBodies.length, 2);
      expect(authorizeBodies[0], contains('openapi=1010&'));
      expect(authorizeBodies[0], contains('switch=&'));
      expect(authorizeBodies[1], contains('openapi=1010_1030&'));
      expect(authorizeHeaders[0]?['origin'], 'https://graph.qq.com');
      expect(authorizeHeaders[0]?['referer'], contains('redirect_uri='));
    });

    test('未能提取 code 时返回安全诊断信息且绝不泄露 p_skey 值', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.host == 'ssl.ptlogin2.qq.com' && url.path == '/ptqrlogin') {
          return NetResponse(
            status: 200,
            headers: const {},
            text:
                "ptuiCB('0','0','https://ssl.ptlogin2.graph.qq.com/check_sig?nodirect=0&ptsigx=abc','0','登录成功！','nick')",
          );
        }
        if (url.host == 'ssl.ptlogin2.graph.qq.com') {
          return NetResponse(
            status: 200,
            headers: const {
              'set-cookie':
                  'uin=o123; DOMAIN=qq.com\np_skey=TOP_SECRET_VALUE_999; DOMAIN=graph.qq.com',
            },
            text: '',
          );
        }
        return NetResponse(
          status: 200,
          headers: const {},
          finalUrl: Uri.parse('https://graph.qq.com/oauth2.0/show?which=error'),
          text: '<html><title>QQ登录异常</title></html>',
        );
      });

      final storage = FakeStorageHost();
      final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
        ..load();
      addTearDown(auth.dispose);

      await expectLater(
        auth.pollQr(
          QqQrTicket(imageBytes: Uint8List(4), qrsig: 'q', ptqrtoken: 1),
        ),
        throwsA(
          predicate<Object>((Object e) {
            final msg = e.toString();
            return msg.contains('未从 OAuth 跳转中提取到 code') &&
                msg.contains('HTTP 200') &&
                msg.contains('hasPskey=true') &&
                msg.contains('final=graph.qq.com/oauth2.0/show') &&
                msg.contains('page=QQ登录异常') &&
                !msg.contains('TOP_SECRET_VALUE_999');
          }),
        ),
      );
    });

    test('refreshSessionIfNeeded 支持 refreshKey 续期、冷却去重与失效标记', () async {
      var loginCalls = 0;
      var failNext = false;
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        final payload = jsonDecode(body as String) as Map;
        if (payload['req_0']?['module'] == 'music.login.LoginServer' &&
            payload['req_0']?['method'] == 'Login') {
          loginCalls++;
          if (failNext) {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 0,
                'req_0': {'code': 1000, 'data': {'errMsg': 'expired'}},
              }),
            );
          }
          expect(payload['req_0']['param']['refresh_key'], 'rk_old');
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'req_0': {
                'code': 0,
                'data': {
                  'musicid': 123456,
                  'musickey': 'Q_H_L_new_key',
                  'refresh_key': 'rk_new',
                  'encryptUin': 'owv57wE5oivq',
                  'nick': '续期昵称',
                },
              },
            }),
          );
        }
        return NetResponse(status: 200, headers: const {}, text: '{}');
      });
      final storage = FakeStorageHost();
      await storage.set(
        QqAuthStore.storageKey,
        const QqSession(
          musicId: '123456',
          musicKey: 'Q_H_L_old_key',
          refreshKey: 'rk_old',
        ).toJson(),
      );
      final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
        ..load();
      addTearDown(auth.dispose);

      // 1. 续期成功并持久化最新凭据
      expect(await auth.refreshSessionIfNeeded(), isTrue);
      expect(auth.sessionExpired, isFalse);
      expect(auth.session!.musicKey, 'Q_H_L_new_key');
      expect(auth.session!.refreshKey, 'rk_new');
      expect(auth.session!.encryptUin, 'owv57wE5oivq');
      expect(loginCalls, 1);

      // 2. 服务端明确返回失效码时标记 sessionExpired，且 5 分钟冷却内不重复请求
      failNext = true;
      expect(await auth.refreshSessionIfNeeded(), isFalse);
      expect(auth.sessionExpired, isTrue);
      expect(loginCalls, 2);
      expect(await auth.refreshSessionIfNeeded(), isFalse);
      expect(loginCalls, 2);
    });
  });
}
