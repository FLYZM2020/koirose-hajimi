import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/search_controller.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

void main() {
  group('M1-08 搜索控制器：旧请求丢弃与批内分页', () {
    test('慢返回的前一次搜索结果到达时会被丢弃，不覆盖新搜索结果', () async {
      final firstGate = Completer<void>();
      var searchCall = 0;

      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/weapi/search/get') {
          searchCall++;
          if (searchCall == 1) {
            await firstGate.future;
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 200,
                'result': {
                  'playlistCount': 1,
                  'playlists': [
                    {
                      'id': 1,
                      'name': '旧搜索结果',
                      'coverImgUrl': '',
                      'creator': {'nickname': 'A'},
                      'trackCount': 5,
                    },
                  ],
                },
              }),
            );
          }
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 200,
              'result': {
                'playlistCount': 1,
                'playlists': [
                  {
                    'id': 2,
                    'name': '新搜索结果',
                    'coverImgUrl': '',
                    'creator': {'nickname': 'B'},
                    'trackCount': 8,
                  },
                ],
              },
            }),
          );
        }
        return NetResponse(status: 404, headers: const {});
      });

      final crypto = FakeCryptoHost();
      final ctrl = MediaSearchController(
        netease: NeteaseSource(api: NeteaseApi(net: net, crypto: crypto)),
        bilibili: BilibiliSource(api: BilibiliApi(net: net, crypto: crypto)),
      );
      ctrl.setKind(MediaItemKind.playlist);

      // 发起第 1 次慢搜索，未完成前立刻发起第 2 次快搜索
      final first = ctrl.search('old');
      await Future<void>.delayed(Duration.zero);
      final second = ctrl.search('new');
      await second;
      expect(ctrl.currentPageItems.single.title, '新搜索结果');

      // 第 1 次搜索此时才返回：必须被丢弃
      firstGate.complete();
      await first;
      expect(ctrl.currentPageItems.single.title, '新搜索结果');
      expect(ctrl.keyword, 'new');
    });

    test('每页 10 条批内翻页，翻到批尾自动拉取下一批', () async {
      var batchCount = 0;
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        batchCount++;
        final startId = (batchCount - 1) * 15 + 1;
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 200,
            'result': {
              'playlistCount': 30,
              'playlists': [
                for (var i = 0; i < 15; i++)
                  {
                    'id': startId + i,
                    'name': 'Playlist ${startId + i}',
                    'coverImgUrl': '',
                    'creator': {'nickname': 'U'},
                    'trackCount': 10,
                  },
              ],
            },
          }),
        );
      });

      final crypto = FakeCryptoHost();
      final ctrl = MediaSearchController(
        netease: NeteaseSource(api: NeteaseApi(net: net, crypto: crypto)),
        bilibili: BilibiliSource(api: BilibiliApi(net: net, crypto: crypto)),
      );
      ctrl.setKind(MediaItemKind.playlist);

      await ctrl.search('mix');
      expect(batchCount, 1);
      expect(ctrl.page, 1);
      expect(ctrl.totalPages, 3);
      expect(ctrl.currentPageItems.length, 10);
      expect(ctrl.currentPageItems.first.title, 'Playlist 1');

      // 第 2 页仍在第 1 批缓存内，不触发新请求
      await ctrl.nextPage();
      expect(batchCount, 1);
      expect(ctrl.page, 2);
      expect(ctrl.currentPageItems.length, 5);
      expect(ctrl.currentPageItems.first.title, 'Playlist 11');

      // 第 3 页超出第 1 批（15 条），自动拉取第 2 批
      await ctrl.nextPage();
      expect(batchCount, 2);
      expect(ctrl.page, 3);
      expect(ctrl.currentPageItems.first.title, 'Playlist 21');
    });
  });
}
