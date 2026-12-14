import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/sources/netease/lyric_merge.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

void main() {
  group('M1-03 歌词合并与网易云 MediaRequest 组装', () {
    test('四种歌词选项：off/original/translated/both 及时间戳不对齐边界', () {
      const orig = '[ti:夜に駆ける]\n'
          '[00:01.20]沈むように溶けてゆくように\n'
          '[00:05.00]二人だけの空が広がる夜に\n'
          '[00:09.50]さよならだけだった';
      const trans = '[00:01.20]仿佛沉没般仿佛融化般\n'
          '[00:05.01]时间戳差 0.01 秒不应合并\n'
          '[00:09.50]只留下一句再见';

      // 1. off：永不带歌词，即使译文为空也不退回原文
      expect(
        NeteaseLyricMerge.merge(
          option: LyricOption.off,
          original: orig,
          translated: '',
        ),
        isNull,
      );

      // 2. original：只返回原文
      expect(
        NeteaseLyricMerge.merge(
          option: LyricOption.original,
          original: orig,
          translated: trans,
        ),
        orig,
      );

      // 3. translated：有译文返回译文，无译文退回原文
      expect(
        NeteaseLyricMerge.merge(
          option: LyricOption.translated,
          original: orig,
          translated: trans,
        ),
        trans,
      );
      expect(
        NeteaseLyricMerge.merge(
          option: LyricOption.translated,
          original: orig,
          translated: '   ',
        ),
        orig,
      );

      // 4. both：仅时间戳完全一致的行在行尾追加 " | 译文"
      final merged = NeteaseLyricMerge.merge(
        option: LyricOption.both,
        original: orig,
        translated: trans,
      );
      expect(
        merged,
        '[ti:夜に駆ける]\n'
        '[00:01.20]沈むように溶けてゆくように | 仿佛沉没般仿佛融化般\n'
        '[00:05.00]二人だけの空が広がる夜に\n'
        '[00:09.50]さよならだけだった | 只留下一句再见',
      );
    });

    test('单曲组装作者解析地址、歌词与无版权跳过', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/api/song/lyric') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_lyric.json'),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      var lyricOpt = LyricOption.both;
      final source = NeteaseSource(
        api: NeteaseApi(net: net, crypto: FakeCryptoHost()),
        lyricOptionProvider: () => lyricOpt,
      );

      const song = MediaItem(
        source: MediaSourceId.netease,
        kind: MediaItemKind.song,
        mediaId: '1409311773',
        title: '夜に駆ける',
        author: 'YOASOBI',
        coverUrl: 'https://p1.music.126.net/cover1.jpg',
        websiteUrl: 'https://music.163.com/#/song?id=1409311773',
        durationSec: 261,
        fee: 8,
      );

      final req = await source.resolve(song);
      expect(
        req.url,
        'https://1309510434-1fsutl4dzp.ap-hongkong.tencentscf.com/musicstreamlink/'
        '?platform=netease&id=1409311773&quality=320&vip=8#.mp3',
      );
      expect(req.platform, MediaPlatform.netease);
      expect(req.bitRate, 320);
      expect(req.isVideo, isFalse);
      expect(req.durationSec, 261);
      expect(req.lyrics, contains('沈むように溶けてゆくように | 仿佛沉没般仿佛融化般'));
      // 不向作者解析后端发请求（只请求了歌词接口）
      expect(net.calls.length, 1);
      expect(net.calls.first.url.host, 'music.163.com');

      // 关闭歌词时不再发歌词请求，lyrics 为 null
      lyricOpt = LyricOption.off;
      final silentLrcReq = await source.resolve(song, announce: false);
      expect(silentLrcReq.lyrics, isNull);
      expect(silentLrcReq.announce, isFalse);
      expect(net.calls.length, 1);

      // 无版权歌曲抛出 NoCopyrightTrackException 且列表过滤统计跳过数
      const noCopy = MediaItem(
        source: MediaSourceId.netease,
        kind: MediaItemKind.song,
        mediaId: '1472480890',
        title: '群青',
        noCopyright: true,
      );
      await expectLater(
        source.resolve(noCopy),
        throwsA(isA<NoCopyrightTrackException>()),
      );

      var skipped = 0;
      final kept = NeteaseSource.filterPlayableTracks(
        [song, noCopy],
        onSkipped: (n) => skipped = n,
      );
      expect(kept.length, 1);
      expect(skipped, 1);
    });

    test('MV 点播缺失时长时通过 mv/detail 补全，且支持 id= 快捷搜索', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/weapi/song/enhance/play/mv/url') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_mv_url.json'),
          );
        }
        if (url.path == '/weapi/v1/mv/detail') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_mv_detail.json'),
          );
        }
        if (url.path == '/api/song/detail') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_song_detail.json'),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      final source = NeteaseSource(
        api: NeteaseApi(net: net, crypto: FakeCryptoHost()),
      );

      const mvWithoutDuration = MediaItem(
        source: MediaSourceId.netease,
        kind: MediaItemKind.mv,
        mediaId: '10935916',
        title: '夜に駆ける MV',
        author: 'YOASOBI',
        coverUrl: 'https://p3.music.126.net/mv.jpg',
        isVideo: true,
      );

      final mvReq = await source.resolve(mvWithoutDuration);
      expect(mvReq.url, 'https://vodkgeyttp8.vod.126.net/mv_1080.mp4');
      expect(mvReq.platform, MediaPlatform.neteaseMv);
      expect(mvReq.isVideo, isTrue);
      expect(mvReq.durationSec, 262);
      expect(mvReq.bitRate, 1080);

      // 搜索词含 id= 时直接查详情，不走 /weapi/search/get
      final idPage = await source.search('id=1409311773', kind: MediaItemKind.song);
      expect(idPage.items.first.mediaId, '1409311773');
      expect(
        net.calls.any((c) => c.url.path == '/weapi/search/get'),
        isFalse,
      );
    });
  });
}
