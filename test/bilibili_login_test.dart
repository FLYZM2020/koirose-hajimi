import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/login.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

void main() {
  group('M2-04 哔哩哔哩扫码登录、粘贴 Cookie、退出与隔离存储', () {
    test('二维码轮询状态机：86101 -> 连续 10 次 86090 刷新 -> 86038 过期 -> 0 成功并携带 Cookie',
        () async {
      final pollQueue = <Map<String, Object?>>[
        {'code': 86101, 'message': '未扫码'},
        for (var i = 0; i < 10; i++) {'code': 86090, 'message': '已扫码未确认'},
        {'code': 86038, 'message': '二维码已失效'},
        {
          'code': 0,
          'message': '',
          'refresh_token': 'ref_tok_123',
        },
      ];
      var pollIdx = 0;
      String? lastNavCookie;

      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path.endsWith('/qrcode/generate')) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'data': {
                'url': 'https://passport.bilibili.com/h5-app/passport/login/scan?key=k1',
                'qrcode_key': 'qr_key_001',
              },
            }),
          );
        }
        if (url.path.endsWith('/qrcode/poll')) {
          final current = pollQueue[pollIdx++];
          final isSuccess = current['code'] == 0;
          return NetResponse(
            status: 200,
            headers: isSuccess
                ? const {
                    'set-cookie':
                        'SESSDATA=sess_abc; Path=/; HttpOnly\n'
                            'bili_jct=csrf_def; Path=/\n'
                            'DedeUserID=987654; Path=/\n'
                            'DedeUserID__ckMd5=md5_xyz; Path=/',
                  }
                : const {},
            text: jsonEncode({'code': 0, 'data': current}),
          );
        }
        if (url.path.endsWith('/finger/spi')) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'data': {'b_3': 'BUV3_DEV', 'b_4': 'BUV4_DEV'},
            }),
          );
        }
        if (url.path.endsWith('/x/web-interface/nav')) {
          lastNavCookie = headers?['Cookie'];
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'data': {
                'isLogin': true,
                'uname': '测试UP主',
                'face': 'https://i0.hdslb.com/face.jpg',
                'wbi_img': {
                  'img_url': 'https://i0.hdslb.com/a.png',
                  'sub_url': 'https://i0.hdslb.com/b.png',
                },
              },
            }),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      final storage = FakeStorageHost();
      final ui = FakeUiHost();
      final settings = FakeRoseSettings({'biliQn': '112'});
      final auth = BilibiliAuthStore(
        storage: storage,
        net: net,
        ui: ui,
        settings: settings,
      )..load();
      final api = BilibiliApi(
        net: net,
        crypto: FakeCryptoHost(),
        cookieProvider: auth.cookieHeader,
      );

      // 未登录时拉取设备指纹，后续请求只带 buvid3/buvid4
      await auth.ensureBuvid(api);
      expect(auth.isLoggedIn, isFalse);
      expect(auth.cookieHeader(), 'buvid3=BUV3_DEV; buvid4=BUV4_DEV');
      expect(settings.descriptions['biliAccount']?.buttonLabel, '登录');

      final qr = await auth.generateQr();
      expect(qr.qrcodeKey, 'qr_key_001');

      // 86101 -> waiting
      final r1 = await auth.pollQr(qr.qrcodeKey, api: api);
      expect(r1.status, BiliQrPollStatus.waiting);

      // 前 9 次 86090 -> scanned，第 10 次 -> refreshed + toast
      for (var i = 0; i < 9; i++) {
        final r = await auth.pollQr(qr.qrcodeKey, api: api);
        expect(r.status, BiliQrPollStatus.scanned);
      }
      final r10 = await auth.pollQr(qr.qrcodeKey, api: api);
      expect(r10.status, BiliQrPollStatus.refreshed);
      expect(ui.toasts, contains('长时间未确认，已刷新二维码'));

      // 86038 -> expired
      final rExp = await auth.pollQr(qr.qrcodeKey, api: api);
      expect(rExp.status, BiliQrPollStatus.expired);

      // 0 -> success，写入 bilibili.account 并同步设置页副标题/按钮文字
      final rOk = await auth.pollQr(qr.qrcodeKey, api: api);
      expect(rOk.status, BiliQrPollStatus.success);
      expect(auth.isLoggedIn, isTrue);
      expect(auth.uname, '测试UP主');
      expect(ui.toasts, contains('登录成功，用户名：测试UP主'));
      expect(settings.descriptions['biliAccount']?.subtitle, '已登录：测试UP主');
      expect(settings.descriptions['biliAccount']?.buttonLabel, '退出登录');

      // 后续请求携带完整 Cookie 且不含 uname / face / refresh_token
      expect(lastNavCookie, contains('SESSDATA=sess_abc'));
      expect(lastNavCookie, contains('bili_jct=csrf_def'));
      expect(lastNavCookie, contains('DedeUserID=987654'));
      expect(lastNavCookie, contains('DedeUserID__ckMd5=md5_xyz'));
      expect(lastNavCookie, contains('buvid3=BUV3_DEV'));
      expect(lastNavCookie, isNot(contains('uname')));
      expect(lastNavCookie, isNot(contains('refresh_token')));

      // 账号凭据存在私有存储 bilibili.account，绝不出现在设置导出里
      expect(storage.kv.containsKey(BilibiliAuthStore.accountStorageKey), isTrue);
      final exported = jsonEncode(settings.export());
      expect(exported, isNot(contains('sess_abc')));
      expect(exported, isNot(contains('bilibili.account')));
      expect(exported, isNot(contains('SESSDATA')));

      // 退出登录删除 bilibili.account
      await auth.logout(api: api);
      expect(auth.isLoggedIn, isFalse);
      expect(storage.kv.containsKey(BilibiliAuthStore.accountStorageKey), isFalse);
      expect(auth.cookieHeader(), 'buvid3=BUV3_DEV; buvid4=BUV4_DEV');
      expect(settings.descriptions['biliAccount']?.buttonLabel, '登录');

      auth.dispose();
    });

    test('粘贴 Cookie 登录校验 SESSDATA 与 nav 登录态', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        final cookie = headers?['Cookie'] ?? '';
        final valid = cookie.contains('SESSDATA=good_sess');
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'data': {
              'isLogin': valid,
              'uname': valid ? 'Cookie用户' : '',
              'face': '',
            },
          }),
        );
      });

      final storage = FakeStorageHost();
      final ui = FakeUiHost();
      final auth = BilibiliAuthStore(storage: storage, net: net, ui: ui);
      final api = BilibiliApi(
        net: net,
        crypto: FakeCryptoHost(),
        cookieProvider: auth.cookieHeader,
      );

      // 缺少 SESSDATA 抛错
      await expectLater(
        () => auth.loginWithCookieString('bili_jct=123', api: api),
        throwsFormatException,
      );

      // 无效 Cookie 回滚登录态
      await expectLater(
        () => auth.loginWithCookieString('SESSDATA=bad', api: api),
        throwsFormatException,
      );
      expect(auth.isLoggedIn, isFalse);

      // 有效 Cookie 登录成功
      final acc = await auth.loginWithCookieString(
        'SESSDATA=good_sess; bili_jct=j1; DedeUserID=42; DedeUserID__ckMd5=m1',
        api: api,
      );
      expect(acc.uname, 'Cookie用户');
      expect(auth.isLoggedIn, isTrue);
      expect(auth.cookieHeader(), contains('SESSDATA=good_sess'));

      auth.dispose();
    });
  });
}
