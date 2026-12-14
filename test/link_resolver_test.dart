import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/link_resolver.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

void main() {
  group('M1-06 链接解析与直链探测（表驱动）', () {
    late FakeCryptoHost crypto;
    late FakeMediaHost mediaHost;
    late FakeNetHost netHost;
    late LinkResolver resolver;

    setUp(() {
      crypto = FakeCryptoHost();
      mediaHost = FakeMediaHost();
      netHost = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.host == 'b23.tv') {
          return NetResponse(
            status: 200,
            headers: const {},
            finalUrl: Uri.parse(
              'https://www.bilibili.com/video/BV1xx411c7mD?p=2',
            ),
          );
        }
        if (url.host == '163cn.tv') {
          return NetResponse(
            status: 200,
            headers: const {},
            finalUrl: Uri.parse(
              'https://music.163.com/#/song?id=1409311773',
            ),
          );
        }
        if (url.host == 'music.163.com') {
          if (url.path == '/api/song/detail') {
            return NetResponse(
              status: 200,
              headers: const {},
              text: _fixture('netease_song_detail.json'),
            );
          }
          if (url.path == '/api/v6/playlist/detail') {
            return NetResponse(
              status: 200,
              headers: const {},
              text: _fixture('netease_playlist_detail.json'),
            );
          }
          if (url.path.startsWith('/weapi/v1/album/')) {
            return NetResponse(
              status: 200,
              headers: const {},
              text: _fixture('netease_album_detail.json'),
            );
          }
          if (url.path == '/weapi/v1/mv/detail') {
            return NetResponse(
              status: 200,
              headers: const {},
              text: _fixture('netease_mv_detail.json'),
            );
          }
        }
        if (url.host == 'api.bilibili.com' && url.path == '/x/web-interface/view') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_view.json'),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      final netease = NeteaseSource(
        api: NeteaseApi(net: netHost, crypto: crypto),
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: netHost, crypto: crypto),
      );
      resolver = LinkResolver(
        net: netHost,
        media: mediaHost,
        netease: netease,
        bilibili: bilibili,
      );
    });

    test('表驱动：各种形态的网易云、哔哩哔哩、短链与裸 BV/av 识别正确', () async {
      final cases = <({
        String input,
        String expectedSource,
        String expectedKind,
        String expectedId,
        bool isCollection,
        int? expectedPage,
      })>[
        (
          input: '分享单曲 https://music.163.com/#/song?id=1409311773，快听！',
          expectedSource: MediaSourceId.netease,
          expectedKind: MediaItemKind.song,
          expectedId: '1409311773',
          isCollection: false,
          expectedPage: null,
        ),
        (
          input: 'music.163.com/song/1409311773',
          expectedSource: MediaSourceId.netease,
          expectedKind: MediaItemKind.song,
          expectedId: '1409311773',
          isCollection: false,
          expectedPage: null,
        ),
        (
          input: 'https://y.music.163.com/m/playlist?id=987654321',
          expectedSource: MediaSourceId.netease,
          expectedKind: MediaItemKind.playlist,
          expectedId: '987654321',
          isCollection: true,
          expectedPage: null,
        ),
        (
          input: 'https://music.163.com/#/album?id=121325042',
          expectedSource: MediaSourceId.netease,
          expectedKind: MediaItemKind.album,
          expectedId: '121325042',
          isCollection: true,
          expectedPage: null,
        ),
        (
          input: 'https://music.163.com/#/mv?id=10935916',
          expectedSource: MediaSourceId.netease,
          expectedKind: MediaItemKind.mv,
          expectedId: '10935916',
          isCollection: false,
          expectedPage: null,
        ),
        (
          input: 'https://163cn.tv/abcXYZ',
          expectedSource: MediaSourceId.netease,
          expectedKind: MediaItemKind.song,
          expectedId: '1409311773',
          isCollection: false,
          expectedPage: null,
        ),
        (
          input: 'https://www.bilibili.com/video/BV1xx411c7mD?p=2',
          expectedSource: MediaSourceId.bilibili,
          expectedKind: MediaItemKind.video,
          expectedId: 'BV1xx411c7mD',
          isCollection: false,
          expectedPage: 2,
        ),
        (
          input: 'https://www.bilibili.com/video/BV1xx411c7mD',
          expectedSource: MediaSourceId.bilibili,
          expectedKind: MediaItemKind.video,
          expectedId: 'BV1xx411c7mD',
          isCollection: true,
          expectedPage: null,
        ),
        (
          input: 'https://b23.tv/abc123',
          expectedSource: MediaSourceId.bilibili,
          expectedKind: MediaItemKind.video,
          expectedId: 'BV1xx411c7mD',
          isCollection: false,
          expectedPage: 2,
        ),
        (
          input: 'BV1xx411c7mD',
          expectedSource: MediaSourceId.bilibili,
          expectedKind: MediaItemKind.video,
          expectedId: 'BV1xx411c7mD',
          isCollection: true,
          expectedPage: null,
        ),
        (
          input: 'av170001?p=1',
          expectedSource: MediaSourceId.bilibili,
          expectedKind: MediaItemKind.video,
          expectedId: 'BV1xx411c7mD',
          isCollection: false,
          expectedPage: 1,
        ),
        (
          input: 'https://live.bilibili.com/21452505',
          expectedSource: MediaSourceId.bilibili,
          expectedKind: MediaItemKind.live,
          expectedId: '21452505',
          isCollection: false,
          expectedPage: null,
        ),
      ];

      for (final c in cases) {
        final resolved = await resolver.resolve(c.input);
        expect(resolved.isCollection, c.isCollection, reason: c.input);
        expect(resolved.item!.source, c.expectedSource, reason: c.input);
        expect(resolved.item!.kind, c.expectedKind, reason: c.input);
        expect(resolved.item!.mediaId, c.expectedId, reason: c.input);
        if (c.expectedPage != null) {
          expect(resolved.item!.pageNumber, c.expectedPage, reason: c.input);
        }
      }
    });

    test('直链探测：调用 host.media.probe、附加 #ext 提示片段、缺时长回退 240s / 直播 21600s',
        () async {
      // 1. 有完整探测信息的 mp3
      mediaHost.onProbe = (url) async => const MediaProbe(
            isMedia: true,
            isVideo: false,
            title: 'Live Set 2026',
            artist: 'DJ Rose',
            durationSec: 315.0,
          );
      final mp3 = await resolver.resolve('https://cdn.example.org/music/set.mp3');
      expect(mp3.isDirect, isTrue);
      expect(mp3.needsManualDuration, isFalse);
      expect(mp3.directRequest!.url, 'https://cdn.example.org/music/set.mp3#ext=.mp3');
      expect(mp3.directRequest!.platform, MediaPlatform.music);
      expect(mp3.directRequest!.title, 'Live Set 2026');
      expect(mp3.directRequest!.durationSec, 315.0);

      // 2. opus 附加 #ext=.ogg，无探测标题用文件名，无时长默认 240 且标记 needsManualDuration
      mediaHost.onProbe = (url) async => const MediaProbe(isMedia: true);
      final opus = await resolver.resolve('https://cdn.example.org/track.opus');
      expect(opus.directRequest!.url, 'https://cdn.example.org/track.opus#ext=.ogg');
      expect(opus.directRequest!.title, 'track.opus');
      expect(opus.directRequest!.durationSec, 240.0);
      expect(opus.needsManualDuration, isTrue);

      // 3. m3u8 直播流附加 #ext=.m3u8，时长回退 21600 秒
      mediaHost.onProbe = (url) async => const MediaProbe(
            isMedia: true,
            isVideo: true,
            isLive: true,
          );
      final hls = await resolver.resolve('https://stream.example.org/live.m3u8');
      expect(hls.directRequest!.url, 'https://stream.example.org/live.m3u8#ext=.m3u8');
      expect(hls.directRequest!.platform, MediaPlatform.video);
      expect(hls.directRequest!.durationSec, 21600.0);
      expect(hls.needsManualDuration, isFalse);

      // 4. 已有 fragment 的 URL 不重复追加 #ext
      final withFrag = await resolver.resolve('https://cdn.example.org/a.mp3#already');
      expect(withFrag.directRequest!.url, 'https://cdn.example.org/a.mp3#already');
    });

    test('不支持的网站与格式抛出规范提示', () async {
      for (final bad in [
        'https://y.qq.com/n/ryqq/songDetail/001',
        'https://www.kugou.com/song/123',
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      ]) {
        await expectLater(
          resolver.resolve(bad),
          throwsA(
            isA<UnsupportedLinkException>().having(
              (e) => e.message,
              'message',
              '暂不支持这个网站的链接',
            ),
          ),
        );
      }

      for (final badExt in ['mpd', 'wma', 'ape', 'amr', 'dsf', 'dff']) {
        await expectLater(
          resolver.resolve('https://cdn.example.org/file.$badExt'),
          throwsA(isA<UnsupportedLinkException>()),
        );
      }
    });
  });
}
