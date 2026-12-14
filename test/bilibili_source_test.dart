import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/bilibili/live.dart';
import 'package:media_station/sources/bilibili/stream_picker.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

void main() {
  group('M1-05 选流、点播决策与直播', () {
    test('fnval 规则与样本 playurl 选流（durl 优先、DASH 优先 qn+codecid=13、4秒 HEAD 探测与回落）',
        () async {
      expect(BilibiliStreamPicker.fnvalFor(BiliStreamFormat.durl, 112), 1);
      expect(BilibiliStreamPicker.fnvalFor(BiliStreamFormat.dash, 32), 4048);
      expect(BilibiliStreamPicker.fnvalFor(BiliStreamFormat.mixed, 64), 1);
      expect(BilibiliStreamPicker.fnvalFor(BiliStreamFormat.mixed, 80), 4048);

      // 1. durl 存在时直接使用 durl[0]
      final durlNet = FakeNetHost((method, url, headers, body, timeout) async {
        expect(method, 'HEAD');
        expect(timeout, const Duration(seconds: 4));
        return NetResponse(status: 200, headers: const {});
      });
      final durlPicked = await BilibiliStreamPicker.pick(
        const BiliPlayUrlData(
          quality: 64,
          timelengthMs: 125000,
          durlUrls: ['https://upos-hz.bilivideo.com/durl_64.mp4'],
        ),
        qn: 64,
        net: durlNet,
        headers: const {'Referer': 'https://www.bilibili.com'},
      );
      expect(durlPicked.url, 'https://upos-hz.bilivideo.com/durl_64.mp4');
      expect(durlPicked.durationSec, 125.0);

      // 2. DASH：优先 id==qn && codecid==13；首候选 403 时退到下一个 codecid 7
      final dashNet = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.toString().contains('v_80_av1')) {
          return NetResponse(status: 403, headers: const {});
        }
        return NetResponse(status: 200, headers: const {});
      });
      final dashPicked = await BilibiliStreamPicker.pick(
        const BiliPlayUrlData(
          quality: 80,
          timelengthMs: 261000,
          dashVideos: [
            BiliDashTrack(id: 80, codecid: 12, baseUrl: 'https://upos-hz.bilivideo.com/v_80_hevc.m4s'),
            BiliDashTrack(id: 80, codecid: 13, baseUrl: 'https://upos-hz.bilivideo.com/v_80_av1.m4s'),
            BiliDashTrack(id: 64, codecid: 7, baseUrl: 'https://upos-hz.bilivideo.com/v_64_avc.m4s'),
          ],
          dashAudios: [
            BiliDashTrack(id: 30280, codecid: 0, baseUrl: 'https://upos-hz.bilivideo.com/a_30280.m4s'),
          ],
        ),
        qn: 80,
        net: dashNet,
        headers: const {'Referer': 'https://www.bilibili.com'},
      );
      expect(
        dashPicked.url,
        'https://upos-hz.bilivideo.com/v_64_avc.m4s#audio=https://upos-hz.bilivideo.com/a_30280.m4s',
      );
      expect(dashPicked.durationSec, 261.0);

      // 3. 所有探测都失败时仍回落第一个候选（qn==80 && codecid==13）
      final failNet = FakeNetHost((_, __, ___, ____, _____) async {
        return NetResponse(status: 503, headers: const {});
      });
      final fallbackPicked = await BilibiliStreamPicker.pick(
        const BiliPlayUrlData(
          quality: 80,
          timelengthMs: 100000,
          dashVideos: [
            BiliDashTrack(id: 80, codecid: 13, baseUrl: 'https://upos-hz.bilivideo.com/v_80_av1.m4s'),
            BiliDashTrack(id: 64, codecid: 7, baseUrl: 'https://upos-hz.bilivideo.com/v_64_avc.m4s'),
          ],
          dashAudios: [
            BiliDashTrack(id: 30280, codecid: 0, baseUrl: 'https://upos-hz.bilivideo.com/a_30280.m4s'),
          ],
        ),
        qn: 80,
        net: failNet,
        headers: const {'Referer': 'https://www.bilibili.com'},
      );
      expect(
        fallbackPicked.url,
        'https://upos-hz.bilivideo.com/v_80_av1.m4s#audio=https://upos-hz.bilivideo.com/a_30280.m4s',
      );
    });

    test('点播决策表：课程直点、单 P 直点、多 P 进内页、指定分 P 点播与不存在分 P 报错', () async {
      var singlePageMode = false;
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/x/web-interface/nav') {
          return NetResponse(status: 200, headers: const {}, text: _fixture('bili_nav.json'));
        }
        if (url.path == '/x/web-interface/view') {
          if (singlePageMode) {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 0,
                'data': {
                  'bvid': 'BV1single',
                  'aid': 123,
                  'cid': 456,
                  'title': '单P钢琴曲',
                  'pic': 'https://i0.hdslb.com/single.jpg',
                  'duration': 252,
                  'owner': {'name': '琴键上的猫'},
                  'pages': [
                    {'page': 1, 'cid': 456, 'part': '单P钢琴曲', 'duration': 252},
                  ],
                },
              }),
            );
          }
          return NetResponse(status: 200, headers: const {}, text: _fixture('bili_view.json'));
        }
        if (url.path == '/pugv/view/web/ep/list') {
          return NetResponse(status: 200, headers: const {}, text: _fixture('bili_pugv_list.json'));
        }
        if (url.path == '/pugv/player/web/playurl' || url.path == '/x/player/wbi/playurl') {
          return NetResponse(status: 200, headers: const {}, text: _fixture('bili_playurl_dash.json'));
        }
        return NetResponse(status: 200, headers: const {});
      });

      final api = BilibiliApi(net: net, crypto: FakeCryptoHost());
      final source = BilibiliSource(api: api, videoQnProvider: () => 80);

      // 1. 课程直接点播并走 pugv/player/web/playurl
      const ketang = MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.video,
        mediaId: 'av8899',
        title: '编曲入门课程',
        author: '音乐学院',
        seasonId: 8899,
        isKetang: true,
        isVideo: true,
      );
      final kDecision = await source.decide(ketang);
      expect(kDecision.shouldOpenCollection, isFalse);
      final kReq = await source.resolve(ketang);
      expect(kReq.platform, MediaPlatform.bilibili);
      expect(kReq.url, contains('#audio='));

      // 2. 多 P 未指定分 P -> 打开内页，标题格式为 "P<n> <part>"
      const multiP = MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.video,
        mediaId: 'BV1xx411c7mD',
        title: '【4K】夏日祭现场全程',
        isVideo: true,
      );
      final mDecision = await source.decide(multiP);
      expect(mDecision.shouldOpenCollection, isTrue);
      expect(mDecision.collection!.tracks.length, 2);
      expect(mDecision.collection!.tracks[0].title, 'P1 第一首：夜に駆ける');
      expect(mDecision.collection!.tracks[1].title, 'P2 第二首：帰り道');

      // 3. 指定分 P=2 -> 直接点播第 2 P
      final p2Decision = await source.decide(multiP, pageNumber: 2);
      expect(p2Decision.shouldOpenCollection, isFalse);
      expect(p2Decision.directItem!.title, 'P2 第二首：帰り道');
      expect(p2Decision.directItem!.cid, 279787);

      // 4. 指定不存在分 P=9 -> 抛出 "未找到分P: P9"
      await expectLater(
        source.decide(multiP, pageNumber: 9),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.message,
            'message',
            '未找到分P: P9',
          ),
        ),
      );

      // 5. 只有一 P -> 直接点播
      singlePageMode = true;
      const singleItem = MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.video,
        mediaId: 'BV1single',
        title: '单P钢琴曲',
        isVideo: true,
      );
      final sDecision = await source.decide(singleItem);
      expect(sDecision.shouldOpenCollection, isFalse);
      expect(sDecision.directItem!.cid, 456);
    });

    test('直播选流（http_stream 优先于 http_hls、HLS 校验 #EXTM3U、后备回退）与三类错误文案',
        () async {
      const liveItem = MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.live,
        mediaId: '21452505',
        title: '深夜电台直播',
        author: '深夜主播',
        coverUrl: 'https://i0.hdslb.com/live.jpg',
        isVideo: true,
      );

      // 1. http_stream 探测成功时优先采用 FLV，时长取设置值
      final flvOkNet = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path.contains('getRoomPlayInfo')) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_live_playinfo.json'),
          );
        }
        if (url.path.endsWith('.m3u8')) {
          return NetResponse(status: 200, headers: const {}, text: '#EXTM3U\n#EXT-X-VERSION:3');
        }
        return NetResponse(status: 200, headers: const {});
      });
      final reqFlv = await BilibiliLiveResolver.resolve(
        liveItem,
        api: BilibiliApi(net: flvOkNet, crypto: FakeCryptoHost()),
        qn: 10000,
        liveDurationSec: 36000,
      );
      expect(reqFlv.platform, MediaPlatform.bilibiliLive);
      expect(reqFlv.url, contains('room1.flv'));
      expect(reqFlv.durationSec, 36000);

      // 2. http_stream 不可达时切到有效 #EXTM3U 的 http_hls
      final hlsOnlyNet = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path.contains('getRoomPlayInfo')) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_live_playinfo.json'),
          );
        }
        if (url.path.endsWith('.flv')) {
          return NetResponse(status: 404, headers: const {});
        }
        return NetResponse(status: 200, headers: const {}, text: '#EXTM3U\n#EXTINF:2.0,\nseg.ts');
      });
      final reqHls = await BilibiliLiveResolver.resolve(
        liveItem,
        api: BilibiliApi(net: hlsOnlyNet, crypto: FakeCryptoHost()),
        qn: 10000,
        liveDurationSec: 43200,
      );
      expect(reqHls.url, contains('room1.m3u8'));

      // 3. v2 探测全失败时回退到 v1 Room/playUrl
      final fallbackNet = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path.contains('getRoomPlayInfo')) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_live_playinfo.json'),
          );
        }
        if (url.path.contains('Room/playUrl')) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'data': {
                'current_qn': 10000,
                'durl': [
                  {'url': 'https://d1--cn-gotcha04.bilivideo.com/fallback.flv'},
                ],
              },
            }),
          );
        }
        return NetResponse(status: 500, headers: const {});
      });
      final reqFb = await BilibiliLiveResolver.resolve(
        liveItem,
        api: BilibiliApi(net: fallbackNet, crypto: FakeCryptoHost()),
        qn: 10000,
        liveDurationSec: 43200,
      );
      expect(reqFb.url, 'https://d1--cn-gotcha04.bilivideo.com/fallback.flv');

      // 4. 三种错误文案
      Future<void> assertLiveError(
        Map<String, Object?> data,
        String expectedMessage,
      ) async {
        final net = FakeNetHost((method, url, headers, body, timeout) async {
          if (url.path.contains('getRoomPlayInfo')) {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({'code': 0, 'data': data}),
            );
          }
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({'code': 0, 'data': {'durl': []}}),
          );
        });
        await expectLater(
          BilibiliLiveResolver.resolve(
            liveItem,
            api: BilibiliApi(net: net, crypto: FakeCryptoHost()),
            qn: 10000,
            liveDurationSec: 43200,
          ),
          throwsA(
            isA<BilibiliApiException>().having(
              (e) => e.message,
              'message',
              expectedMessage,
            ),
          ),
        );
      }

      await assertLiveError(
        {'live_status': 1, 'is_locked': true},
        '直播间当前不可播放',
      );
      await assertLiveError(
        {'live_status': 0, 'is_hidden': false, 'is_locked': false, 'encrypted': false},
        '直播间尚未开播',
      );
      await assertLiveError(
        {'live_status': 1, 'is_hidden': false, 'is_locked': false, 'encrypted': false},
        '获取直播流失败',
      );
    });
  });
}
