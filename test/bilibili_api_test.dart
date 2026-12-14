import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/wbi.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

void main() {
  group('M1-04 WBI 签名与哔哩哔哩接口', () {
    test('WBI 签名已知向量：固定 img_key/sub_key/wts、过滤特殊字符、30 分钟缓存', () async {
      final crypto = FakeCryptoHost();
      const imgUrl =
          'https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png';
      const subUrl =
          'https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png';
      final imgKey = WbiSigner.extractKeyFromUrl(imgUrl);
      final subKey = WbiSigner.extractKeyFromUrl(subUrl);
      expect(imgKey, '7cd084941338484aae1ad9425b84077c');
      expect(subKey, '4932caff0ff746eab6f01bf08b70ac45');

      // 公开 Bilibili WBI 标准示例已知向量
      final mixin = WbiSigner.deriveMixinKey(imgKey, subKey);
      expect(mixin, 'ea1db124af3c7062474693fa704f4ff8');

      final signed = WbiSigner.signQuery(
        const {'foo': '114', 'bar': '514', 'zab': "a!b'c(d)e*f"},
        imgKey: imgKey,
        subKey: subKey,
        crypto: crypto,
        wts: 1702204169,
      );
      // 键已排序，特殊字符 !'()* 已过滤
      expect(signed, startsWith('bar=514&foo=114&wts=1702204169&zab=abcdef&w_rid='));
      final expectedRid = crypto.md5Hex(
        utf8.encode('bar=514&foo=114&wts=1702204169&zab=abcdef$mixin'),
      );
      expect(signed, endsWith('w_rid=$expectedRid'));

      // 30 分钟缓存验证
      var now = DateTime.utc(2026, 12, 1, 10, 0, 0);
      var fetchCount = 0;
      final signer = WbiSigner(
        crypto: crypto,
        clock: () => now,
        fetchKeys: () async {
          fetchCount++;
          return WbiKeys(imgKey: imgKey, subKey: subKey);
        },
      );
      await signer.buildSignedQuery({'a': '1'});
      now = now.add(const Duration(minutes: 29));
      await signer.buildSignedQuery({'a': '2'});
      expect(fetchCount, 1);

      now = now.add(const Duration(minutes: 2));
      await signer.buildSignedQuery({'a': '3'});
      expect(fetchCount, 2);
    });

    test('搜索（视频/课程/直播）、视频详情、播放地址与课程接口样本映射正确', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        expect(headers?['Referer'], 'https://www.bilibili.com');
        expect(headers?['Cookie'], 'buvid3=abc; buvid4=def');

        if (url.path == '/x/web-interface/nav') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_nav.json'),
          );
        }
        if (url.path == '/x/web-interface/wbi/search/type') {
          expect(url.queryParameters['w_rid'], isNotEmpty);
          final st = url.queryParameters['search_type'];
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture(
              st == 'live_room'
                  ? 'bili_search_live.json'
                  : 'bili_search_video.json',
            ),
          );
        }
        if (url.path == '/x/web-interface/view') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_view.json'),
          );
        }
        if (url.path == '/x/player/wbi/playurl') {
          expect(url.queryParameters['w_rid'], isNotEmpty);
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_playurl_dash.json'),
          );
        }
        if (url.path == '/pugv/view/web/ep/list') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_pugv_list.json'),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      final api = BilibiliApi(
        net: net,
        crypto: FakeCryptoHost(),
        cookieProvider: () => 'buvid3=abc; buvid4=def',
      );

      // 1. 视频与课程搜索（去 HTML 高亮标签 + 实体解码）
      final vidPage = await api.search('夏日祭', searchType: 'video');
      expect(vidPage.items.length, 2);
      expect(vidPage.hasMore, isTrue);
      final v0 = vidPage.items[0];
      expect(v0.mediaId, 'BV1xx411c7mD');
      expect(v0.title, '【4K】夏日祭现场全程 & 回放');
      expect(v0.coverUrl, 'https://i0.hdslb.com/bfs/archive/vid1.jpg');
      expect(v0.durationSec, 6130);
      expect(v0.isKetang, isFalse);

      final v1 = vidPage.items[1];
      expect(v1.isKetang, isTrue);
      expect(v1.seasonId, 8899);

      // 2. 直播搜索
      final livePage = await api.search('点歌', searchType: 'live_room');
      expect(livePage.items.single.kind, MediaItemKind.live);
      expect(livePage.items.single.mediaId, '21452505');
      expect(livePage.items.single.title, '点歌深夜电台直播');

      // 3. 视频详情与多 P
      final view = await api.videoView(bvid: 'BV1xx411c7mD');
      expect(view.pages.length, 2);
      expect(view.item.pageCount, 2);
      expect(view.pages[1].part, '第二首：帰り道');

      // 4. 播放地址
      final play = await api.playUrl(
        bvid: 'BV1xx411c7mD',
        cid: 279786,
        qn: 80,
        fnval: 4048,
      );
      expect(play.timelengthMs, 261000);
      expect(play.dashVideos.length, 3);
      expect(play.dashAudios.single.baseUrl, contains('a_30280.m4s'));

      // 5. 课程分集
      final eps = await api.pugvEpList(8899);
      expect(eps.single.epId, 5001);
      expect(eps.single.durationSec, 750);
    });

    test('v_voucher 风控响应抛出规范中文提示', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/x/web-interface/nav') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_nav.json'),
          );
        }
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'data': {'v_voucher': 'voucher_xyz'},
          }),
        );
      });

      final api = BilibiliApi(net: net, crypto: FakeCryptoHost());
      await expectLater(
        api.search('test', searchType: 'video'),
        throwsA(
          isA<BilibiliApiException>()
              .having((e) => e.isRiskControl, 'isRiskControl', isTrue)
              .having(
                (e) => e.message,
                'message',
                '搜索失败，接口被风控，请在点歌台设置里登录哔哩哔哩账号',
              ),
        ),
      );
    });
  });
}
