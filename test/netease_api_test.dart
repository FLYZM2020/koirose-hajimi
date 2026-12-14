import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/weapi.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

String _fixture(String name) =>
    File('test/fixtures/$name').readAsStringSync();

void main() {
  group('M1-02 weapi 加密与网易云接口', () {
    test('weapi 固定 secKey 已知向量：两轮 AES-128-CBC 可逆且 encSecKey 补齐 256 位十六进制',
        () async {
      final crypto = FakeCryptoHost();
      const payload = <String, Object?>{'s': 'YOASOBI', 'type': 1, 'limit': 100, 'offset': '0'};
      const fixedKey = '0123456789abcdef';

      final encrypted = await NeteaseWeapi.encrypt(
        payload,
        crypto,
        fixedSecKey: fixedKey,
      );

      final params = encrypted['params']!;
      final encSecKey = encrypted['encSecKey']!;

      // 已知向量校验：encSecKey 恰好 256 位小写十六进制且满足裸 RSA 模幂
      expect(encSecKey.length, 256);
      expect(RegExp(r'^[0-9a-f]{256}$').hasMatch(encSecKey), isTrue);
      // 固定 secKey '0123456789abcdef' 反转后为 'fedcba9876543210' 的 ASCII 十六进制
      final expectedReversedHex = '66656463626139383736353433323130';
      final expectedEncSecKey = crypto
          .modPowHex(
            expectedReversedHex,
            NeteaseWeapi.exponent,
            NeteaseWeapi.modulus,
          )
          .toLowerCase()
          .padLeft(256, '0');
      expect(encSecKey, expectedEncSecKey);

      // 两轮 AES-128-CBC 解密还原回原始 JSON
      final iv = utf8.encode(NeteaseWeapi.iv);
      final layer2 = await crypto.aesCbcDecrypt(
        utf8.encode(fixedKey),
        iv,
        base64Decode(params),
      );
      final layer1Base64 = utf8.decode(layer2);
      final layer1 = await crypto.aesCbcDecrypt(
        utf8.encode(NeteaseWeapi.presetKey),
        iv,
        base64Decode(layer1Base64),
      );
      expect(jsonDecode(utf8.decode(layer1)), payload);

      // 表单编码校验
      final form = NeteaseWeapi.encodeFormBody(encrypted);
      expect(form, contains('params='));
      expect(form, contains('&encSecKey=$encSecKey'));
    });

    test('搜索四种类型（单曲+详情补全、歌单、专辑、MV）与详情接口样本映射正确', () async {
      final crypto = FakeCryptoHost();
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        expect(headers?['Referer'], 'https://music.163.com/');
        expect(headers?['User-Agent'], isNotEmpty);
        expect(headers?.containsKey('Cookie'), isFalse);

        final path = url.path;
        if (path == '/weapi/search/get') {
          // 依据当前测试设置的路由表返回，使用 query 参数区分或顺序队列
          return NetResponse(status: 500, headers: const {});
        }
        return NetResponse(status: 404, headers: const {});
      });
      expect(net, isNotNull);

      final responses = <String>[
        _fixture('netease_search_song.json'),
        _fixture('netease_song_detail.json'),
        _fixture('netease_search_playlist.json'),
        _fixture('netease_search_album.json'),
        _fixture('netease_search_mv.json'),
        _fixture('netease_playlist_detail.json'),
        _fixture('netease_album_detail.json'),
        _fixture('netease_mv_url.json'),
        _fixture('netease_mv_detail.json'),
        _fixture('netease_lyric.json'),
      ];
      var idx = 0;
      final queuedNet = FakeNetHost((method, url, headers, body, timeout) async {
        expect(headers?['Referer'], 'https://music.163.com/');
        // Anonymous requests include only client metadata, never account credentials.
        expect(headers?['Cookie'], 'os=pc; appver=3.0.18.203152');
        expect(timeout, const Duration(seconds: 5));
        return NetResponse(
          status: 200,
          headers: const {'content-type': 'application/json'},
          text: responses[idx++],
        );
      });

      final api = NeteaseApi(net: queuedNet, crypto: crypto);

      // 1. 单曲搜索 + /api/song/detail 补全
      final songPage = await api.search('YOASOBI', type: NeteaseApi.typeSong);
      expect(songPage.totalCount, 2);
      expect(songPage.items.length, 2);
      final s0 = songPage.items[0];
      expect(s0.mediaId, '1409311773');
      expect(s0.title, '夜に駆ける');
      expect(s0.subtitle, '奔向夜晚');
      expect(s0.author, 'YOASOBI');
      expect(s0.coverUrl, 'https://p1.music.126.net/cover1.jpg');
      expect(s0.websiteUrl, 'https://music.163.com/#/song?id=1409311773');
      expect(s0.durationSec, 261);
      expect(s0.fee, 8);
      expect(s0.noCopyright, isFalse);

      final s1 = songPage.items[1];
      expect(s1.subtitle, 'Gunjou');
      expect(s1.coverUrl, 'https://p1.music.126.net/blur2.jpg');
      expect(s1.noCopyright, isTrue);

      // 2. 歌单搜索
      final plPage = await api.search('深夜', type: NeteaseApi.typePlaylist);
      expect(plPage.items.single.kind, MediaItemKind.playlist);
      expect(plPage.items.single.title, '深夜循环');
      expect(plPage.items.single.author, '示例用户');
      expect(plPage.items.single.trackCount, 32);
      expect(plPage.items.single.websiteUrl, 'https://music.163.com/#/playlist?id=987654321');

      // 3. 专辑搜索
      final albumPage = await api.search('THE BOOK', type: NeteaseApi.typeAlbum);
      expect(albumPage.items.single.kind, MediaItemKind.album);
      expect(albumPage.items.single.title, 'THE BOOK');
      expect(albumPage.items.single.author, 'YOASOBI');
      expect(albumPage.items.single.trackCount, 9);

      // 4. MV 搜索
      final mvPage = await api.search('夜に駆ける', type: NeteaseApi.typeMv);
      expect(mvPage.items.single.kind, MediaItemKind.mv);
      expect(mvPage.items.single.isVideo, isTrue);
      expect(mvPage.items.single.websiteUrl, 'https://music.163.com/#/mv?id=10935916');

      // 5. 歌单详情
      final plDetail = await api.playlistDetail('987654321');
      expect(plDetail.description, '适合夜里一个人听的歌单');
      expect(plDetail.tracks.length, 1);
      expect(plDetail.trackIds, ['1409311773', '1472480890']);

      // 6. 专辑详情
      final albumDetail = await api.albumDetail('121325042');
      expect(albumDetail.item.title, 'THE BOOK');
      expect(albumDetail.tracks.length, 1);

      // 7. MV 播放地址与详情
      final mvUrl = await api.mvUrl('10935916');
      expect(mvUrl, 'https://vodkgeyttp8.vod.126.net/mv_1080.mp4');
      final mvInfo = await api.mvDetail('10935916');
      expect(mvInfo.durationSec, 262);

      // 8. 歌词
      final lrc = await api.lyric('1409311773');
      expect(lrc.original, contains('沈むように'));
      expect(lrc.translated, contains('仿佛沉没般'));
    });

    test('歌曲详情超过 100 个 ID 自动按每批 100 拆分请求', () async {
      final chunkSizes = <int>[];
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        final rawIds = url.queryParameters['ids'] ?? '[]';
        final list = (jsonDecode(rawIds) as List).cast<Object?>();
        chunkSizes.add(list.length);
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 200,
            'songs': [
              for (final id in list)
                {
                  'id': id,
                  'name': 'Song $id',
                  'duration': 180000,
                  'album': {'picUrl': ''},
                  'artists': [
                    {'name': 'Artist'}
                  ],
                }
            ],
          }),
        );
      });
      final api = NeteaseApi(net: net, crypto: FakeCryptoHost());
      final ids = List<String>.generate(125, (i) => '${1000 + i}');
      final items = await api.songDetails(ids);
      expect(chunkSizes, [100, 25]);
      expect(items.length, 125);
    });

    test('风控错误码 -462/-460/460 均抛出规范中文提示，超时重试一次', () async {
      for (final riskCode in [-462, -460, 460]) {
        final net = FakeNetHost((method, url, headers, body, timeout) async {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({'code': riskCode, 'message': 'cheating'}),
          );
        });
        final api = NeteaseApi(net: net, crypto: FakeCryptoHost());
        await expectLater(
          api.lyric('1'),
          throwsA(
            isA<NeteaseApiException>().having(
              (e) => e.message,
              'message',
              '网易云风控校验，请稍后重试',
            ),
          ),
        );
      }

      // 超时第一次失败、第二次成功
      var calls = 0;
      final flakyNet = FakeNetHost((method, url, headers, body, timeout) async {
        calls++;
        if (calls == 1) throw TimeoutException('first timeout');
        return NetResponse(
          status: 200,
          headers: const {},
          text: _fixture('netease_lyric.json'),
        );
      });
      final api = NeteaseApi(net: flakyNet, crypto: FakeCryptoHost());
      final lrc = await api.lyric('1409311773');
      expect(calls, 2);
      expect(lrc.original, contains('沈むように'));

      // 两次都超时抛出中文超时提示
      final alwaysTimeout = FakeNetHost((_, __, ___, ____, _____) async {
        throw TimeoutException('still timeout');
      });
      final api2 = NeteaseApi(net: alwaysTimeout, crypto: FakeCryptoHost());
      await expectLater(
        api2.lyric('1'),
        throwsA(
          isA<NeteaseApiException>().having(
            (e) => e.message,
            'message',
            '网易云请求超时，请稍后重试',
          ),
        ),
      );
      expect(alwaysTimeout.calls.length, 2);
    });
  });
}
