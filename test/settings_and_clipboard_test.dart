import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/media_station_plugin.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/history_store.dart';
import 'package:media_station/services/request_service.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/link_resolver.dart';
import 'package:media_station/sources/netease/lyric_merge.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

void main() {
  group('M1-09 设置联动与剪贴板点播命令', () {
    test('画质、格式、歌词与播报设置改动立即生效', () async {
      final capturedQn = <String>[];
      final capturedFnval = <String>[];
      var lyricCalls = 0;

      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/api/song/lyric') {
          lyricCalls++;
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_lyric.json'),
          );
        }
        if (url.path == '/x/web-interface/nav') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_nav.json'),
          );
        }
        if (url.path == '/x/player/wbi/playurl') {
          capturedQn.add(url.queryParameters['qn'] ?? '');
          capturedFnval.add(url.queryParameters['fnval'] ?? '');
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('bili_playurl_dash.json'),
          );
        }
        return NetResponse(status: 200, headers: const {});
      });

      final host = FakeRoseHost(net: net);
      final settings = FakeRoseSettings({
        'announceMode': 'card',
        'lyricOption': 'both',
        'biliQn': '112',
        'biliStreamFormat': 'dash',
      });

      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => settings.get<String>('lyricOption'),
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
        videoQnProvider: () => int.parse(settings.get<String>('biliQn')),
        streamFormatProvider: () => settings.get<String>('biliStreamFormat'),
      );

      const song = MediaItem(
        source: MediaSourceId.netease,
        kind: MediaItemKind.song,
        mediaId: '1409311773',
        title: '夜に駆ける',
        author: 'YOASOBI',
        durationSec: 261,
      );
      final r1 = await netease.resolve(song);
      expect(r1.lyrics, contains(' | '));
      expect(lyricCalls, 1);

      await settings.set('lyricOption', LyricOption.off);
      final r2 = await netease.resolve(song);
      expect(r2.lyrics, isNull);
      expect(lyricCalls, 1);

      const video = MediaItem(
        source: MediaSourceId.bilibili,
        kind: MediaItemKind.video,
        mediaId: 'BV1xx411c7mD',
        title: '视频',
        cid: 279786,
        durationSec: 261,
        isVideo: true,
      );
      await bilibili.resolve(video);
      expect(capturedQn.last, '112');
      expect(capturedFnval.last, '4048');

      await settings.set('biliQn', '64');
      await settings.set('biliStreamFormat', 'mixed');
      await bilibili.resolve(video);
      expect(capturedQn.last, '64');
      expect(capturedFnval.last, '1');
    });

    test('命令“点播剪贴板里的链接”读取剪贴板并完成点播，空内容给提示', () async {
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/api/song/detail') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_song_detail.json'),
          );
        }
        if (url.path == '/api/song/lyric') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: _fixture('netease_lyric.json'),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      final host = FakeRoseHost(net: net);
      final history = HistoryStore(storage: host.storage);
      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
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
      final reqService = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );

      // 空剪贴板提示
      host.ui.clipboardText = '';
      expect(
        await MediaStationPlugin.requestClipboardLink(
          host: host,
          resolver: resolver,
          requestService: reqService,
        ),
        isFalse,
      );
      expect(host.ui.toasts.last, '剪贴板里没有可点播的链接');

      // 网易云链接成功点播
      host.ui.clipboardText = 'https://music.163.com/#/song?id=1409311773';
      expect(
        await MediaStationPlugin.requestClipboardLink(
          host: host,
          resolver: resolver,
          requestService: reqService,
        ),
        isTrue,
      );
      expect(host.media.requested.length, 1);
      expect(host.media.requested.first.title, '夜に駆ける');
    });
  });
}
