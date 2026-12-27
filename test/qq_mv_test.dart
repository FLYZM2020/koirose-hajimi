import 'dart:typed_data';
import 'qq_header.dart';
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
  bool audioOnly = false, badAudio = false, silent = false;
  final probed = <String>[];
  final extraStreams = <Map<String, Object?>>[];
  bool blocked = false, playable = false;
  setUp(() {
    audio = videos = 0;
    slowVideo = false;
    audioOnly = badAudio = silent = false;
    probed.clear();
    extraStreams.clear();
    blocked = playable = false;
    NetResponse response(Map data) =>
        NetResponse(status: 200, headers: const {}, text: jsonEncode(data));
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        probed.add(url.path);
        if (headers?.containsKey('cookie') == true || headers?['Range'] == null)
          throw StateError('unexpected headers');
        if (url.path.endsWith('.mp3'))
          return NetResponse(
              status: 200,
              headers: const {},
              bytes: Uint8List.fromList((badAudio
                      ? '<html>access denied</html>'
                      : 'ID3abcdefghijklmno')
                  .codeUnits));
        return NetResponse(
            status: 206,
            headers: const {},
            bytes: mvHeader(sound: !silent && url.path != '/silent.mp4'));
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload['req_0']?['method'] == 'CgiGetTrackInfo') {
        return response({
          'req_0': {
            'data': {
              'tracks': [
                {
                  'name': '现场',
                  'mid': 'night',
                  'mv': {'vid': vid}
                }
              ]
            }
          }
        });
      }
      if (payload['req_0']?['method'] == 'uniform_get_Dissinfo') {
        return response({
          'req_0': {
            'data': {
              'songlist': [
                {
                  'mid': 'night',
                  'name': '揪心的玩笑与漫长的白日梦 (2024最美的夜跨年晚会现场)',
                  'mv': {'vid': '', 'v_id': vid},
                  'interval': 341,
                  'file': {'size_128mp3': 0, 'size_320mp3': 0}
                }
              ]
            }
          }
        });
      }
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
                    'url': [
                      'https://v19.stream.tencentmusic.com/unavailable.mp4'
                    ]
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
                      'url': ['https://v19.stream.tencentmusic.com/low.mp4']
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
        mvAudioProvider: () => audioOnly,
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
        'url': ['https://v19.stream.tencentmusic.com/hevc.mp4']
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
        'url': ['https://v19.stream.tencentmusic.com/direct.mp4']
      },
    ]);
    expect((await source.resolve(song)).url,
        'https://v19.stream.tencentmusic.com/direct.mp4');
  });
  test('我的歌单曲目音频不可用时转 MV（安卓使用音乐播放器），MV 搜索保持视频', () async {
    audioOnly = true;
    final playlist = await source.playlistDetail('12345');
    final req = await source.resolve(playlist.tracks.single);
    expect(req.platform, MediaPlatform.music);
    expect(req.isVideo, false);
    expect(audio, greaterThan(0));
    expect(probed, ['/test.mp4']);
    final result = await source.search('歌名', kind: MediaItemKind.mv);
    expect((await source.resolve(result.items.single)).isVideo, true);
  });
  test('音频链接实际是错误页时转 MV，无声视频换下一档', () async {
    playable = badAudio = audioOnly = true;
    extraStreams.add({
      'filetype': 40,
      'format': 264,
      'code': 0,
      'url': ['https://v19.stream.tencentmusic.com/silent.mp4']
    });
    final req = await source.resolve(song);
    expect(req.url, contains('test.mp4'));
    expect(
        probed, containsAllInOrder(['/song.mp3', '/silent.mp4', '/test.mp4']));
    expect(req.isVideo, false);
  });
  test('所有视频无音轨时不提交，mdat 中的 soun 不当音轨', () async {
    silent = true;
    await expectLater(
        source.resolve(song),
        throwsA(isA<QqLinkUnavailable>()
            .having((e) => e.message, 'reason', contains('音轨'))));
  });
  test('只有歌单 MID 时先尝试音频，取不到再从曲目详情补齐关联 MV', () async {
    audioOnly = true;
    final req = await source.resolve(const MediaItem(
        source: MediaSourceId.qq,
        kind: MediaItemKind.song,
        mediaId: 'night',
        title: '现场',
        author: '歌手',
        extra: {'mediaMid': 'night', 'lookupMv': true}));
    expect(req.originUrl, contains(vid));
    expect(audio, greaterThan(0));
    expect(videos, 1);
  });
  test('列表元数据 size 全为 0 时仍优先尝试音频，取到音频不转 MV，取不到才回退 MV', () async {
    final item =
        (await source.search('晴天', kind: MediaItemKind.song)).items.single;
    // 1. 音频可取到时直接走音频，不请求 MV
    playable = true;
    final audioReq = await source.resolve(item);
    expect(audioReq.isVideo, false);
    expect(audioReq.platform, MediaPlatform.qq);
    expect(audio, greaterThan(0));
    expect(videos, 0);

    // 2. 音频确实不可用时才回退关联 MV
    playable = false;
    audio = 0;
    final mvReq = await source.resolve(item);
    expect(mvReq.isVideo, true);
    expect(audio, greaterThan(0));
    expect(videos, 1);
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

  test('通道 1 单次批量查全音质且用单倍 mediaMid，返回 RS02 试听链时穿透到通道 2 CgiGetVkey 并优先选用 stream 域名',
      () async {
    final calls = <String>[];
    List<Object?>? ch1Filenames;
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: Uint8List.fromList('ID3abcdefghijklmno'.codeUnits),
        );
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload.containsKey('music.vkey.GetVkey')) {
        calls.add('GetVkey');
        ch1Filenames =
            payload['music.vkey.GetVkey']['param']['filename'] as List<Object?>;
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'music.vkey.GetVkey': {
              'data': {
                'sip': [
                  'http://aqqmusic.tc.qq.com/',
                  'http://sjy6.stream.qqmusic.qq.com/',
                ],
                'midurlinfo': [
                  {
                    'filename': 'M800song_trial_bypass.mp3',
                    'purl': 'RS0200trial.mp3?vkey=trial'
                  },
                  {
                    'filename': 'M500song_trial_bypass.mp3',
                    'purl': 'RS0200trial2.mp3?vkey=trial2'
                  },
                ]
              }
            }
          }),
        );
      }
      if (payload['req_0']?['method'] == 'CgiGetVkey') {
        calls.add('CgiGetVkey');
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'req_0': {
              'data': {
                'sip': [
                  'http://aqqmusic.tc.qq.com/',
                  'http://sjy6.stream.qqmusic.qq.com/',
                ],
                'midurlinfo': [
                  {
                    'filename': 'M800song_trial_bypass.mp3',
                    'purl': 'M800full.mp3?vkey=full'
                  }
                ]
              }
            }
          }),
        );
      }
      return NetResponse(status: 200, headers: const {}, text: '{}');
    });
    final storage = FakeStorageHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
      ..load();
    addTearDown(auth.dispose);
    final s = QqMusicSource(
      net: net,
      storage: storage,
      authStore: auth,
      qualityProvider: () => '320',
      includeLyricsProvider: () => false,
    );
    const noMvSong = MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: 'song_trial_bypass',
      title: '测试穿透',
      author: '歌手',
      extra: {'mediaMid': 'song_trial_bypass'},
    );
    final req = await s.resolve(noMvSong);
    expect(calls, ['GetVkey', 'CgiGetVkey']);
    expect(ch1Filenames, [
      'M800song_trial_bypass.mp3',
      'O600song_trial_bypass.ogg',
      'M500song_trial_bypass.mp3',
      'C400song_trial_bypass.m4a',
      'C200song_trial_bypass.m4a',
    ]);
    expect(req.url, 'https://sjy6.stream.qqmusic.qq.com/M800full.mp3?vkey=full');
    expect(req.bitRate, 320);
  });

  test('无关联 MV 的单曲音频返回错误页时拒绝并降级到下一可用音质，探测抛异常时不误杀有效直链', () async {
    final probedPaths = <String>[];
    var throwOnProbe = false;
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        probedPaths.add(url.path);
        if (throwOnProbe) {
          throw Exception('sandbox blocked 302 redirect to edge IP');
        }
        if (url.path.contains('M800')) {
          return NetResponse(
            status: 200,
            headers: const {},
            bytes: Uint8List.fromList('<html>403 forbidden</html>'.codeUnits),
          );
        }
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: Uint8List.fromList('ID3validmp3payload'.codeUnits),
        );
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload.containsKey('music.vkey.GetVkey')) {
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'music.vkey.GetVkey': {
              'data': {
                'midurlinfo': [
                  {
                    'filename': 'M800song_bad_320.mp3',
                    'purl': 'M800bad.mp3?vkey=1'
                  },
                  {
                    'filename': 'M500song_bad_320.mp3',
                    'purl': 'M500good.mp3?vkey=2'
                  },
                ]
              }
            }
          }),
        );
      }
      return NetResponse(status: 200, headers: const {}, text: '{}');
    });
    final storage = FakeStorageHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
      ..load();
    addTearDown(auth.dispose);
    final s = QqMusicSource(
      net: net,
      storage: storage,
      authStore: auth,
      qualityProvider: () => '320',
      includeLyricsProvider: () => false,
    );
    const noMvSong = MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: 'song_bad_320',
      title: '降级测试',
      author: '歌手',
      extra: {'mediaMid': 'song_bad_320'},
    );
    final req = await s.resolve(noMvSong);
    expect(probedPaths, ['/M800bad.mp3', '/M500good.mp3']);
    expect(req.bitRate, 128);

    // 探测因沙箱重定向或短超时抛出异常时，不误杀有效 vkey 直链
    probedPaths.clear();
    throwOnProbe = true;
    final req2 = await s.resolve(noMvSong);
    expect(req2.url, contains('M800bad.mp3?vkey=1'));
    expect(req2.bitRate, 320);
  });

  test('非 faststart MP4（moov 位于文件尾）与 64 位扩展盒通过二次尾部 Range 确认音轨', () async {
    List<int> box32(String name, List<int> data) {
      final len = data.length + 8;
      return [
        (len >> 24) & 0xff,
        (len >> 16) & 0xff,
        (len >> 8) & 0xff,
        len & 0xff,
        ...name.codeUnits,
        ...data,
      ];
    }

    // 头部切片：ftyp + 64-bit largesize mdat（超出 256 KiB 切片）
    final headBytes = Uint8List.fromList([
      ...box32('ftyp', 'isom0000'.codeUnits),
      0, 0, 0, 1, ...'mdat'.codeUnits,
      0, 0, 0, 0, 0, 0x20, 0, 0, // largesize = 2 MiB
      ...List.filled(64, 0x41),
    ]);
    // 尾部切片：mdat 尾部垃圾字节 + 结构合法的 moov(mvhd + trak/mdia/hdlr(soun))
    final tailBytes = Uint8List.fromList([
      ...List.filled(32, 0x55),
      ...box32('moov', [
        ...box32('mvhd', List.filled(16, 0)),
        ...box32(
          'trak',
          box32(
            'mdia',
            box32('hdlr', [...List.filled(8, 0), ...'soun'.codeUnits]),
          ),
        ),
      ]),
    ]);
    final ranges = <String>[];
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        final r = headers?['Range'] ?? '';
        ranges.add(r);
        if (r == 'bytes=0-262143') {
          return NetResponse(
            status: 206,
            headers: const {'content-range': 'bytes 0-262143/2097152'},
            bytes: headBytes,
          );
        }
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: tailBytes,
        );
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload['req_0']?['method'] == 'GetMvUrls') {
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'req_0': {
              'data': {
                vid: {
                  'duration': 200,
                  'mp4': [
                    {
                      'filetype': 30,
                      'format': 264,
                      'code': 0,
                      'url': ['https://mv.music.tc.qq.com/tail_moov.mp4'],
                    }
                  ],
                }
              }
            }
          }),
        );
      }
      return NetResponse(status: 200, headers: const {}, text: '{}');
    });
    final storage = FakeStorageHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
      ..load();
    addTearDown(auth.dispose);
    final s = QqMusicSource(
      net: net,
      storage: storage,
      authStore: auth,
      includeLyricsProvider: () => false,
    );
    final req = await s.resolve(const MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.mv,
      mediaId: vid,
      title: '尾部 moov MV',
      author: '歌手',
      isVideo: true,
    ));
    expect(req.url, 'https://mv.music.tc.qq.com/tail_moov.mp4');
    expect(ranges, ['bytes=0-262143', 'bytes=1835008-2097151']);
  });

  test('mediaMid 失效时通过单曲详情补齐真实 mediaMid 重取音频，不提前回退 MV', () async {
    var mvCalls = 0;
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: Uint8List.fromList('ID3validmp3payload'.codeUnits),
        );
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload['req_0']?['method'] == 'GetMvUrls') {
        mvCalls++;
        return NetResponse(status: 200, headers: const {}, text: '{}');
      }
      if (payload['req_0']?['method'] == 'CgiGetTrackInfo') {
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'req_0': {
              'code': 0,
              'data': {
                'tracks': [
                  {
                    'mid': 'song_old_mid',
                    'name': '真实音频曲目',
                    'mv': {'vid': vid},
                    'file': {
                      'media_mid': 'real_media_mid_999',
                      'size_128mp3': 3000000,
                    },
                  }
                ]
              }
            }
          }),
        );
      }
      if (payload.containsKey('music.vkey.GetVkey')) {
        final fns =
            (payload['music.vkey.GetVkey']['param']['filename'] as List)
                .map((e) => e.toString())
                .toList();
        if (fns.any((f) => f.contains('real_media_mid_999'))) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'music.vkey.GetVkey': {
                'code': 0,
                'data': {
                  'sip': ['https://ws.stream.qqmusic.qq.com/'],
                  'midurlinfo': [
                    {
                      'filename': 'M500real_media_mid_999.mp3',
                      'purl': 'M500real_media_mid_999.mp3?vkey=ok',
                    }
                  ],
                },
              },
            }),
          );
        }
      }
      return NetResponse(status: 200, headers: const {}, text: '{}');
    });
    final storage = FakeStorageHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
      ..load();
    addTearDown(auth.dispose);
    final s = QqMusicSource(
      net: net,
      storage: storage,
      authStore: auth,
      qualityProvider: () => '320',
      includeLyricsProvider: () => false,
    );
    final req = await s.resolve(const MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: 'song_old_mid',
      title: '真实音频曲目',
      author: '歌手',
      extra: {'mediaMid': 'song_old_mid', 'mvVid': vid},
    ));
    expect(req.platform, MediaPlatform.qq);
    expect(req.isVideo, false);
    expect(req.url, contains('M500real_media_mid_999.mp3?vkey=ok'));
    expect(mvCalls, 0);
  });

  test('通道 1 返回 104003 时，Web ct:24 通道拉取未加密 O600 OGG 音频成功且不回退 MV',
      () async {
    var mvCalls = 0;
    int? capturedWebCt;
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: Uint8List.fromList('OggS\x00\x02validoggstream'.codeUnits),
        );
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload['req_0']?['method'] == 'GetMvUrls') {
        mvCalls++;
        return NetResponse(status: 200, headers: const {}, text: '{}');
      }
      if (payload.containsKey('music.vkey.GetVkey')) {
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'music.vkey.GetVkey': {
              'code': 0,
              'data': {
                'midurlinfo': [
                  {'filename': 'M800vip_ogg.mp3', 'result': 104003, 'purl': ''},
                ],
              },
            },
          }),
        );
      }
      if (payload['req_0']?['method'] == 'CgiGetVkey' &&
          payload['comm']?['ct'] == 24) {
        capturedWebCt = payload['comm']['ct'] as int;
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'req_0': {
              'code': 0,
              'data': {
                'sip': ['https://ws.stream.qqmusic.qq.com/'],
                'midurlinfo': [
                  {
                    'filename': 'O600vip_ogg.ogg',
                    'result': 0,
                    'purl': 'O600vip_ogg.ogg?vkey=web_ok',
                  },
                ],
              },
            },
          }),
        );
      }
      return NetResponse(status: 200, headers: const {}, text: '{}');
    });
    final storage = FakeStorageHost();
    final ui = FakeUiHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: ui)..load();
    addTearDown(auth.dispose);
    final s = QqMusicSource(
      net: net,
      storage: storage,
      authStore: auth,
      qualityProvider: () => '320',
      includeLyricsProvider: () => false,
    );
    final req = await s.resolve(const MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: 'vip_ogg',
      title: 'VIP OGG 曲目',
      author: '歌手',
      fee: 1,
      extra: {'mediaMid': 'vip_ogg', 'mvVid': vid},
    ));
    expect(capturedWebCt, 24);
    expect(req.isVideo, false);
    expect(req.platform, MediaPlatform.qq);
    expect(req.bitRate, 192);
    expect(req.url, contains('O600vip_ogg.ogg?vkey=web_ok'));
    expect(mvCalls, 0);
  });

  test('已登录凭据过期时自动 refreshKey 续期并重试取回音频；续期失败转 MV 时明确提示过期', () async {
    var refreshSucceeds = true;
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        if (url.path.endsWith('.mp4')) {
          return NetResponse(
            status: 206,
            headers: const {},
            bytes: mvHeader(sound: true),
          );
        }
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: Uint8List.fromList('ID3validmp3payload'.codeUnits),
        );
      }
      final payload = jsonDecode(body as String) as Map;
      if (payload['req_0']?['module'] == 'music.login.LoginServer') {
        if (refreshSucceeds) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'req_0': {
                'code': 0,
                'data': {
                  'musicid': 123456,
                  'musickey': 'FRESH_VIP_KEY',
                  'refresh_key': 'rk_2',
                },
              },
            }),
          );
        }
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'req_0': {'code': 1000, 'data': {}},
          }),
        );
      }
      if (payload['req_0']?['method'] == 'GetMvUrls') {
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'req_0': {
              'code': 0,
              'data': {
                vid: {
                  'duration': 200,
                  'mp4': [
                    {
                      'filetype': 30,
                      'format': 264,
                      'code': 0,
                      'url': ['https://v19.stream.tencentmusic.com/mv_ok.mp4'],
                    }
                  ],
                }
              }
            }
          }),
        );
      }
      final authst = '${payload['comm']?['authst'] ?? ''}';
      if (payload.containsKey('music.vkey.GetVkey')) {
        if (authst == 'FRESH_VIP_KEY') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'music.vkey.GetVkey': {
                'code': 0,
                'data': {
                  'sip': ['https://ws.stream.qqmusic.qq.com/'],
                  'midurlinfo': [
                    {
                      'filename': 'M800vip_refresh.mp3',
                      'result': 0,
                      'purl': 'M800vip_refresh.mp3?vkey=refreshed',
                    }
                  ],
                },
              },
            }),
          );
        }
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode({
            'code': 0,
            'music.vkey.GetVkey': {
              'code': 0,
              'data': {
                'midurlinfo': [
                  {
                    'filename': 'M800vip_refresh.mp3',
                    'result': 104003,
                    'purl': '',
                  }
                ],
              },
            },
          }),
        );
      }
      return NetResponse(status: 200, headers: const {}, text: '{}');
    });

    final storage = FakeStorageHost();
    await storage.set(
      QqAuthStore.storageKey,
      const QqSession(
        musicId: '123456',
        musicKey: 'EXPIRED_KEY',
        refreshKey: 'rk_1',
      ).toJson(),
    );
    final ui = FakeUiHost();
    final auth = QqAuthStore(storage: storage, net: net, ui: ui)..load();
    addTearDown(auth.dispose);
    final s = QqMusicSource(
      net: net,
      storage: storage,
      authStore: auth,
      qualityProvider: () => '320',
      includeLyricsProvider: () => false,
    );
    const vipSong = MediaItem(
      source: MediaSourceId.qq,
      kind: MediaItemKind.song,
      mediaId: 'vip_refresh',
      title: 'VIP 续期曲目',
      author: '歌手',
      fee: 1,
      extra: {'mediaMid': 'vip_refresh', 'mvVid': vid},
    );

    // 1. 续期成功时直接取回音频，不转 MV
    final req = await s.resolve(vipSong);
    expect(req.isVideo, false);
    expect(req.url, contains('vkey=refreshed'));
    expect(auth.session!.musicKey, 'FRESH_VIP_KEY');
    expect(ui.toasts, isEmpty);

    // 2. 续期失败且回退到 MV 时，提示登录态已过期
    refreshSucceeds = false;
    await storage.set(
      QqAuthStore.storageKey,
      const QqSession(
        musicId: '123456',
        musicKey: 'DEAD_KEY',
        refreshKey: 'rk_dead',
      ).toJson(),
    );
    auth.load();
    final mvReq = await s.resolve(vipSong);
    expect(mvReq.isVideo, true);
    expect(auth.sessionExpired, isTrue);
    expect(ui.toasts, contains(contains('登录态已过期')));
  });
}
