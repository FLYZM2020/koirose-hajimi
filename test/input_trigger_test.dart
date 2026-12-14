import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/services/history_store.dart';
import 'package:media_station/services/input_trigger.dart';
import 'package:media_station/services/request_service.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/link_resolver.dart';
import 'package:media_station/sources/netease/lyric_merge.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

void main() {
  group('M3-04 @链接 输入触发（表驱动）', () {
    test('表驱动：受支持的整条 @链接/@BV/@av 命中提取，@名字/@@ 开头/附带文字/不支持站点均放行', () {
      const cases = <({String input, String? expected})>[
        // 应拦截
        (
          input: '@https://music.163.com/#/song?id=186016',
          expected: 'https://music.163.com/#/song?id=186016',
        ),
        (
          input: '  @https://b23.tv/abc123  ',
          expected: 'https://b23.tv/abc123',
        ),
        (
          input: '@https://www.bilibili.com/video/BV1xx411c7mD?p=3',
          expected: 'https://www.bilibili.com/video/BV1xx411c7mD?p=3',
        ),
        (
          input: '@https://live.bilibili.com/21452505',
          expected: 'https://live.bilibili.com/21452505',
        ),
        (
          input: '@BV1xx411c7mD',
          expected: 'BV1xx411c7mD',
        ),
        (
          input: '@av170001',
          expected: 'av170001',
        ),
        (
          input: '@music.163.com/song?id=186016',
          expected: 'https://music.163.com/song?id=186016',
        ),
        (
          input: '@bilibili.com/video/BV1xx411c7mD',
          expected: 'https://bilibili.com/video/BV1xx411c7mD',
        ),
        (
          input: '@https://cdn.example.com/audio/set.mp3',
          expected: 'https://cdn.example.com/audio/set.mp3',
        ),
        (
          input: '@https://cdn.example.com/live/stream.m3u8?token=1',
          expected: 'https://cdn.example.com/live/stream.m3u8?token=1',
        ),
        // 应放行（返回 null）
        (input: '@小明', expected: null),
        (input: '@YOASOBI', expected: null),
        (input: '@@https://b23.tv/abc123', expected: null),
        (input: '@@BV1xx411c7mD', expected: null),
        (input: '@https://b23.tv/abc123 帮我放这首', expected: null),
        (input: '点一首 @BV1xx411c7mD', expected: null),
        (input: '@https://y.qq.com/n/ryqq/songDetail/001', expected: null),
        (input: '@https://example.com/music/bad.wma', expected: null),
        (input: '@https://example.com/index.html', expected: null),
        (input: 'https://music.163.com/#/song?id=186016', expected: null),
        (input: '@', expected: null),
        (input: '@@', expected: null),
        (input: '普通公聊消息', expected: null),
      ];

      for (final c in cases) {
        expect(
          InputTriggerService.extractTriggerTarget(c.input),
          c.expected,
          reason: 'input="${c.input}"',
        );
      }
    });

    test('默认关闭放行一切；开启后仅在公聊拦截并完成点播，私聊放行，cut 通知切歌并放行', () async {
      final host = FakeRoseHost(
        net: FakeNetHost((method, url, headers, body, timeout) async {
          if (url.path.contains('/song/detail')) {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 200,
                'songs': [
                  {
                    'id': 186016,
                    'name': '晴天',
                    'dt': 269000,
                    'ar': [
                      {'name': '周杰伦'},
                    ],
                    'al': {'picUrl': 'https://p1.music.126.net/a.jpg'},
                  },
                ],
              }),
            );
          }
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({'code': 200}),
          );
        }),
      );
      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );
      final resolver = LinkResolver(
        net: host.net,
        media: host.media,
        netease: netease,
        bilibili: bilibili,
      );
      final history = HistoryStore(storage: host.storage);
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );

      var mode = InputTriggerMode.off;
      var cutNotified = 0;
      final trigger = InputTriggerService(
        host: host,
        resolver: resolver,
        requestService: reqSvc,
        modeProvider: () => mode,
        onSelfCut: () => cutNotified++,
      );

      const pubLink = OutgoingMessage(
        text: '@https://music.163.com/#/song?id=186016',
        target: MessageTarget.public,
      );
      const privLink = OutgoingMessage(
        text: '@https://music.163.com/#/song?id=186016',
        target: MessageTarget.private,
        peerUid: 'u2',
      );
      const pubCut = OutgoingMessage(
        text: 'cut',
        target: MessageTarget.public,
      );

      // 默认 off：放行
      expect(trigger.handleOutgoing(pubLink), same(pubLink));
      expect(host.media.requested, isEmpty);

      // 切换为 link：私聊放行，公聊 cut 放行并触发切歌通知
      mode = InputTriggerMode.link;
      expect(trigger.handleOutgoing(privLink), same(privLink));
      expect(trigger.handleOutgoing(pubCut), same(pubCut));
      expect(cutNotified, 1);

      // 公聊 @链接：返回 null（拦下）并触发解析与点播
      final intercepted = trigger.handleOutgoing(pubLink);
      expect(intercepted, isNull);
      await trigger.lastTriggerDone;
      expect(host.media.requested.length, 1);
      expect(host.media.requested.first.title, '晴天');

      reqSvc.dispose();
      history.dispose();
    });
  });
}
