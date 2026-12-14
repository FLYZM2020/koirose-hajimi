import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/sources/qq/qq_auth.dart';
import 'package:media_station/sources/qq/qq_source.dart';
import 'package:rose_ext/rose_ext.dart';
import 'fake_host.dart';

void main() {
  late QqMusicSource source;
  late Map mvParams;
  const vid = 'w0026q7f01a';
  var audio = 0, videos = 0;
  bool slowVideo = false;
  final extraStreams = <Map<String, Object?>>[];
  bool blocked = false, playable = false;
  setUp(() {
    audio = videos = 0;
    slowVideo = false;
    extraStreams.clear();
    blocked = playable = false;
    NetResponse response(Map data) =>
        NetResponse(status: 200, headers: const {}, text: jsonEncode(data));
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      final payload = jsonDecode(body as String) as Map;
      const search = 'music.search.SearchCgiService';
      if (payload.containsKey(search)) {
        final mv = payload[search]['param']['search_type'] == 4;
        return response({
          search: {
            'data': {
              'meta': {'sum': 1},
              'body': {
                if (mv)
                  'mv': {
                    'list': [
                      {
                        'v_id': vid,
                        'mv_name': '<em>晴天</em>',
                        'singer_name': '周杰伦',
                        'duration': 317,
                        'mv_pic_url': 'https://y.gtimg.cn/test.jpg'
                      }
                    ]
                  },
                if (!mv)
                  'song': {
                    'list': [
                      {
                        'mid': 'song1',
                        'name': '晴天',
                        'mv': {'vid': vid},
                        'file': {'size_128mp3': 0, 'size_320mp3': 0}
                      }
                    ]
                  }
              }
            }
          }
        });
      }
      if (payload['req_0']?['method'] == 'GetMvUrls') {
        videos++;
        mvParams = payload['req_0']['param'] as Map;
        if (slowVideo) await Future<void>.delayed(const Duration(seconds: 4));
        return response({
          'req_0': {
            'data': {
              vid: {
                'duration': 317,
                'mp4': [
                  ...extraStreams,
                  {
                    'filetype': 40,
                    'code': 1000,
                    'url': ['https://example.org/unavailable.mp4']
                  },
                  if (!blocked)
                    {
                      'filetype': 30,
                      'format': 264,
                      'code': 0,
                      'url': [],
                      'freeflow_url': [
                        'http://v19.stream.tencentmusic.com/test.mp4?key=fixture'
                      ]
                    },
                  if (!blocked)
                    {
                      'filetype': 10,
                      'code': 0,
                      'url': ['https://example.org/low.mp4']
                    }
                ]
              }
            }
          }
        });
      }
      audio++;
      if (playable)
        return response({
          'music.vkey.GetVkey': {
            'data': {
              'midurlinfo': [
                {'purl': 'song.mp3?vkey=test'}
              ]
            }
          }
        });
      return response({});
    });
    final storage = FakeStorageHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
      ..load();
    addTearDown(auth.dispose);
    source = QqMusicSource(
        net: net,
        storage: storage,
        authStore: auth,
        includeLyricsProvider: () => false);
  });
  const song = MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: 'song1',
      title: '晴天',
      author: '周杰伦',
      extra: {'mediaMid': 'song1', 'mvVid': vid});
  test('独立 MV 搜索及视频请求，保留签名和时长', () async {
    final item =
        (await source.search('晴天', kind: MediaItemKind.mv)).items.single;
    expect(item.title, '晴天');
    expect(item.isVideo, true);
    final req = await source.resolve(item, announce: false);
    expect(mvParams['format'], 264);
    expect(mvParams['dolby'], 0);
    expect(mvParams['vids'], [vid]);
    expect(req.url, 'https://v19.stream.tencentmusic.com/test.mp4?key=fixture');
    expect(req.durationSec, 317);
    expect(req.platform, MediaPlatform.video);
    expect(req.isVideo, true);
    expect(req.announce, false);
    expect(audio, 0);
  });
  test('安卓选用带签名的 HTTPS AVC 直链，不按最高档盲选 HEVC', () async {
    extraStreams.addAll([
      {
        'filetype': 60,
        'format': 265,
        'code': 0,
        'url': ['https://example.org/hevc.mp4']
      },
      {
        'filetype': 40,
        'format': 264,
        'code': 0,
        'url': [
          'http://v19.stream.tencentmusic.com/s.mp4?dis_k=a%2Bb%2F&dis_t=1&x=+'
        ]
      },
    ]);
    final req = await source.resolve(song);
    expect(req.url,
        'https://v19.stream.tencentmusic.com/s.mp4?dis_k=a%2Bb%2F&dis_t=1&x=+');
    expect(req.isVideo, true);
  });
  test('同档普通 HTTPS 地址优先，拒绝受限和非法地址', () async {
    extraStreams.addAll([
      {
        'filetype': 40,
        'format': 264,
        'code': 0,
        'url': ['file:///bad.mp4']
      },
      {
        'filetype': 30,
        'format': 264,
        'code': 0,
        'url': ['https://example.org/direct.mp4']
      },
    ]);
    expect((await source.resolve(song)).url, 'https://example.org/direct.mp4');
  });
  test('仅 MV 的单曲无需等待音频', () async {
    final item =
        (await source.search('晴天', kind: MediaItemKind.song)).items.single;
    expect((await source.resolve(item)).isVideo, true);
    expect(audio, 0);
  });
  test('音频可用时保持单曲点播', () async {
    playable = true;
    expect((await source.resolve(song)).isVideo, false);
    expect(videos, 0);
  });
  test('音频无法获取时使用关联视频', () async {
    expect((await source.resolve(song)).isVideo, true);
    expect(audio, greaterThan(0));
    expect(videos, 1);
  });
  test('受限 MV 不提交视频', () async {
    blocked = true;
    await expectLater(source.resolve(song), throwsA(isA<QqLinkUnavailable>()));
  });
  testWidgets('直链明确不可用立即转 MV，MV 自身超时后才跳过', (tester) async {
    slowVideo = true;
    final result = source.resolve(song, linkBudget: const Duration(seconds: 3));
    final check = expectLater(
        result,
        throwsA(isA<QqLinkUnavailable>()
            .having((e) => e.message, 'reason', 'MV 直链获取超时')));
    await tester.pump();
    expect(videos, 1);
    await tester.pump(const Duration(seconds: 3));
    await check;
    await tester.pump(const Duration(seconds: 1));
  });
}
