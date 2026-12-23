import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/sources/qq/qq_auth.dart';
import 'package:media_station/sources/qq/qq_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

Map<String, Object?> _songJson(String mid, String name) => <String, Object?>{
      'mid': mid,
      'id': mid.hashCode & 0x7fffffff,
      'name': name,
      'singer': <Map<String, Object?>>[
        <String, Object?>{'name': '歌手'},
      ],
      'interval': 210,
      'file': <String, Object?>{'media_mid': mid, 'size_128mp3': 1024},
    };

void main() {
  group('QQ 音乐个人歌单、我喜欢、大歌单分页与每日推荐', () {
    test('parseCookieString 保留 euin 且兼容微信 Cookie 拼装', () {
      final wx = QqAuthStore.parseCookieString(
        'wxuin=115292150460; qm_keyst=W_X_token123; euin=owSq7e6q7w**',
      );
      expect(wx, isNotNull);
      expect(wx!.loginType, 1);
      expect(wx.musicId, '115292150460');
      expect(wx.encryptUin, 'owSq7e6q7w**');
      final header = wx.toCookieHeader();
      expect(header, contains('wxuin=115292150460'));
      expect(header, contains('login_type=2'));
      expect(header, contains('euin=owSq7e6q7w**'));
    });

    test('fetchUserPlaylists 双通道合并、我喜欢 tid=0 不丢弃、收藏歌单多页拉齐且置顶每日推荐',
        () async {
      final favOffsets = <int>[];
      final legacyFavSins = <String>[];

      final net = FakeNetHost((method, url, headers, body, timeout) async {
        if (url.path == '/rsc/fcgi-bin/fcg_get_profile_homepage.fcg') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'data': {
                'creator': {
                  'nick': '测试昵称',
                  'encrypt_uin': 'ENC_UIN_TEST',
                },
              },
            }),
          );
        }
        if (url.path == '/rsc/fcgi-bin/fcg_user_created_diss') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'data': {
                'total': 2,
                'disslist': [
                  {
                    'tid': 0,
                    'dirid': 201,
                    'diss_name': '我喜欢',
                    'song_cnt': 520,
                  },
                  {
                    'tid': 2002,
                    'dirid': 12,
                    'diss_name': '旧接口补齐歌单',
                    'song_cnt': 18,
                  },
                ],
              },
            }),
          );
        }
        if (url.path == '/fav/fcgi-bin/fcg_get_profile_order_asset.fcg') {
          final sin = url.queryParameters['sin'] ?? '0';
          legacyFavSins.add(sin);
          if (sin == '0') {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 0,
                'data': {
                  'totaldiss': 2,
                  'cdlist': [
                    {
                      'dissid': '3003',
                      'dissname': '旧接口收藏歌单',
                      'nickname': '作者C',
                      'songnum': 33,
                    },
                  ],
                },
              }),
            );
          }
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({'code': 0, 'data': {'totaldiss': 2, 'cdlist': []}}),
          );
        }
        if (url.host == 'u.y.qq.com' && body is String) {
          final payload = jsonDecode(body) as Map;
          final methodName = payload['req_0']?['method'];
          if (methodName == 'GetPlaylistByUin') {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 0,
                'req_0': {
                  'code': 0,
                  'data': {
                    'v_playlist': [
                      {
                        'tid': 0,
                        'dirId': 201,
                        'dirName': '我喜欢',
                        'songNum': 520,
                      },
                      {
                        'tid': 2001,
                        'dirId': 11,
                        'dirName': '自建摇滚',
                        'songNum': 42,
                      },
                      {
                        'tid': 2099,
                        'dirId': 205,
                        'dirName': 'QZone背景音乐',
                        'songNum': 5,
                      },
                    ],
                  },
                },
              }),
            );
          }
          if (methodName == 'CgiGetPlaylistFavInfo') {
            final param = payload['req_0']['param'] as Map;
            expect(param['uin'], 'ENC_UIN_TEST');
            final offset = param['offset'] as int;
            favOffsets.add(offset);
            if (offset == 0) {
              return NetResponse(
                status: 200,
                headers: const {},
                text: jsonEncode({
                  'code': 0,
                  'req_0': {
                    'code': 0,
                    'data': {
                      'total': 2,
                      'hasmore': 1,
                      'v_list': [
                        {
                          'tid': 3001,
                          'title': '收藏第1页',
                          'nickname': '作者A',
                          'songnum': 10,
                        },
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
                'req_0': {
                  'code': 0,
                  'data': {
                    'total': 2,
                    'hasmore': 0,
                    'v_list': [
                      {
                        'tid': 3002,
                        'title': '收藏第2页',
                        'nickname': '作者B',
                        'songnum': 20,
                      },
                    ],
                  },
                },
              }),
            );
          }
          if (methodName == 'get_recommend_feed') {
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 0,
                'req_0': {
                  'code': 0,
                  'data': {
                    'v_shelf': [
                      {
                        'id': 301,
                        'v_niche': [
                          {
                            'v_card': [
                              {
                                'id': '99887766',
                                'title': '每日30首',
                                'subtype': 510,
                                'cover': 'https://y.gtimg.cn/daily.jpg',
                                'miscellany': {'dirid': '202'},
                              },
                            ],
                          },
                        ],
                      },
                    ],
                  },
                },
              }),
            );
          }
          if (methodName == 'CgiGetDiss') {
            final param = payload['req_0']['param'] as Map;
            expect(param['dirid'], 201);
            expect(param['enc_host_uin'], 'ENC_UIN_TEST');
            return NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({
                'code': 0,
                'req_0': {
                  'code': 0,
                  'data': {
                    'dirinfo': {'title': '我喜欢', 'songnum': 2},
                    'total_song_num': 2,
                    'hasmore': 0,
                    'songlist': [
                      _songJson('liked_1', '红豆'),
                      _songJson('liked_2', '晴天'),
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
      final ui = FakeUiHost();
      final auth = QqAuthStore(storage: storage, net: net, ui: ui)..load();
      addTearDown(auth.dispose);
      await auth.loginWithCookieString('uin=123456; qm_keyst=Q_H_L_key');
      final qq = QqMusicSource(net: net, storage: storage, authStore: auth);

      final list = await qq.fetchUserPlaylists();
      expect(
        list.map((e) => e.mediaId).toList(),
        [
          QqMusicSource.dailyRecommendId,
          QqMusicSource.likedSongsId,
          '2001',
          '2002',
          '3001',
          '3002',
          '3003',
        ],
      );
      expect(list.first.extra['dailyDisstid'], '99887766');
      expect(favOffsets, [0, 1]);
      expect(legacyFavSins, contains('0'));

      // 点击「我喜欢」（tid=0 兜底）可经 dirid=201 正常展开全部曲目
      final likedDetail = await qq.drillDown(list[1]);
      expect(likedDetail.tracks.map((e) => e.mediaId), ['liked_1', 'liked_2']);
    });

    test('playlistDetail 大歌单按 song_begin 全量翻页并保留真实总数', () async {
      final begins = <int>[];
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        final payload = jsonDecode(body as String) as Map;
        final param = payload['req_0']['param'] as Map;
        final begin = param['song_begin'] as int;
        begins.add(begin);
        if (begin == 0) {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'req_0': {
                'code': 0,
                'data': {
                  'dirinfo': {
                    'title': '超大歌单',
                    'songnum': 5,
                    'creator': {'nick': '歌单主'},
                  },
                  'total_song_num': 5,
                  'hasmore': 1,
                  'songlist': [
                    _songJson('m1', '曲1'),
                    _songJson('m2', '曲2'),
                    _songJson('m3', '曲3'),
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
            'req_0': {
              'code': 0,
              'data': {
                'total_song_num': 5,
                'hasmore': 0,
                'songlist': [
                  _songJson('m4', '曲4'),
                  _songJson('m5', '曲5'),
                ],
              },
            },
          }),
        );
      });

      final storage = FakeStorageHost();
      final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
        ..load();
      addTearDown(auth.dispose);
      final qq = QqMusicSource(net: net, storage: storage, authStore: auth);

      final detail = await qq.playlistDetail('88888');
      expect(begins, [0, 3]);
      expect(detail.item.title, '超大歌单');
      expect(detail.item.author, '歌单主');
      expect(detail.item.trackCount, 5);
      expect(detail.tracks.map((e) => e.mediaId), ['m1', 'm2', 'm3', 'm4', 'm5']);
    });

    test('每日推荐：优先拉取每日30首动态歌单，id=0 时自动回退雷达推荐', () async {
      var dailyId = '55667788';
      final net = FakeNetHost((method, url, headers, body, timeout) async {
        final payload = jsonDecode(body as String) as Map;
        final methodName = payload['req_0']?['method'];
        if (methodName == 'get_recommend_feed') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'req_0': {
                'code': 0,
                'data': {
                  'v_shelf': [
                    {
                      'v_niche': [
                        {
                          'v_card': [
                            {
                              'id': dailyId,
                              'title': '每日30首',
                              'subtype': 510,
                              'cover': 'https://y.gtimg.cn/d30.jpg',
                            },
                          ],
                        },
                      ],
                    },
                  ],
                },
              },
            }),
          );
        }
        if (methodName == 'uniform_get_Dissinfo') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'req_0': {
                'code': 0,
                'data': {
                  'dirinfo': {'title': '每日30首'},
                  'total_song_num': 2,
                  'songlist': [
                    _songJson('d1', '日推一'),
                    _songJson('d2', '日推二'),
                  ],
                },
              },
            }),
          );
        }
        if (methodName == 'GetRadarSong') {
          return NetResponse(
            status: 200,
            headers: const {},
            text: jsonEncode({
              'code': 0,
              'req_0': {
                'code': 0,
                'data': {
                  'HasMore': false,
                  'VecSongs': [
                    {'Track': _songJson('r1', '雷达一')},
                    {'Track': _songJson('r2', '雷达二')},
                  ],
                },
              },
            }),
          );
        }
        return NetResponse(status: 200, headers: const {}, text: '{}');
      });

      final storage = FakeStorageHost();
      final auth = QqAuthStore(storage: storage, net: net, ui: FakeUiHost())
        ..load();
      addTearDown(auth.dispose);
      final qq = QqMusicSource(net: net, storage: storage, authStore: auth);

      // 场景 1：有动态每日 30 首 disstid
      final d1 = await qq.fetchDailyRecommendDetail();
      expect(d1.tracks.map((e) => e.mediaId), ['d1', 'd2']);

      // 场景 2：每日 30 首 id=0 时自动回退雷达推荐
      dailyId = '0';
      final d2 = await qq.fetchDailyRecommendDetail();
      expect(d2.tracks.map((e) => e.mediaId), ['r1', 'r2']);
    });
  });
}
