import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/favorite.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/favorites_store.dart';
import 'package:media_station/services/history_store.dart';
import 'package:media_station/services/loop_controller.dart';
import 'package:media_station/services/request_service.dart';
import 'package:media_station/services/shuffle_controller.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/netease/lyric_merge.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

MediaItem _song(String id, String title) {
  return MediaItem(
    source: MediaSourceId.netease,
    kind: MediaItemKind.song,
    mediaId: id,
    title: title,
    author: '歌手',
    durationSec: 200,
  );
}

MediaItem _playlist(String id, String title, int count) {
  return MediaItem(
    source: MediaSourceId.netease,
    kind: MediaItemKind.playlist,
    mediaId: id,
    title: title,
    author: '作者',
    trackCount: count,
  );
}

RoseMedia _playing({
  required double durationSec,
  required double positionSec,
  bool requesterIsSelf = true,
  String url = 'https://example.com/cur.mp3',
}) {
  return RoseMedia(
    url: url,
    title: '当前曲',
    artist: '歌手',
    coverUrl: '',
    requesterName: requesterIsSelf ? '我' : '他人',
    requesterIsSelf: requesterIsSelf,
    durationSec: durationSec,
    positionSec: positionSec,
    isVideo: false,
    platformCode: '@0',
  );
}

void main() {
  group('M3-02 收藏随机与随机范围', () {
    test('两种权重分布：entry（条目等权约 50%/50%）与 song（曲目等权约 10%/90%）', () async {
      final host = FakeRoseHost(
        net: FakeNetHost((_, __, ___, ____, _____) async =>
            NetResponse(status: 200, headers: const {}, text: '{"code":200}')),
      );
      final favs = FavoritesStore(
        storage: host.storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
      );
      final single = _song('single_1', '独立单曲');
      final pl = _playlist('pl_9', '九首歌单', 9);
      favs.add(single);
      favs.add(pl);

      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );
      final history = HistoryStore(storage: host.storage);
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );
      final settings = FakeRoseSettings();
      final shuffle = ShuffleController(
        host: host,
        favoritesStore: favs,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
        settings: settings,
        random: Random(12345),
      );

      // 预填充歌单 9 首曲目缓存
      shuffle.cacheCollectionTracks(
        Favorite.keyForItem(pl),
        <MediaItem>[for (var i = 1; i <= 9; i++) _song('pl_t_$i', '歌单曲$i')],
      );
      expect(settings.descriptions['shuffleRange']?.subtitle, '共 10 首可随机');

      // 1) entry 权重：2 个条目各约 50%
      await shuffle.saveSelection(const ShuffleSelection(weight: ShuffleWeight.entry));
      var singleHitsEntry = 0;
      const draws = 2000;
      for (var i = 0; i < draws; i++) {
        final picked = await shuffle.pickNextItem();
        if (picked?.mediaId == 'single_1') singleHitsEntry++;
      }
      final entryRatio = singleHitsEntry / draws;
      expect(entryRatio, greaterThan(0.42));
      expect(entryRatio, lessThan(0.58));

      // 2) song 权重：1 首 vs 9 首 -> 独立单曲约 10%
      await shuffle.saveSelection(const ShuffleSelection(weight: ShuffleWeight.song));
      var singleHitsSong = 0;
      for (var i = 0; i < draws; i++) {
        final picked = await shuffle.pickNextItem();
        if (picked?.mediaId == 'single_1') singleHitsSong++;
      }
      final songRatio = singleHitsSong / draws;
      expect(songRatio, greaterThan(0.06));
      expect(songRatio, lessThan(0.14));

      // 3) 仅勾选歌单里的 2 首子曲目
      await shuffle.saveSelection(
        ShuffleSelection(
          weight: ShuffleWeight.song,
          items: <ShuffleSelectedItem>[
            ShuffleSelectedItem(
              key: Favorite.keyForItem(pl),
              tracks: const <String>['pl_t_2', 'pl_t_7'],
            ),
          ],
        ),
      );
      expect(settings.descriptions['shuffleRange']?.subtitle, '共 2 首可随机');
      for (var i = 0; i < 30; i++) {
        final picked = await shuffle.pickNextItem();
        expect(picked?.mediaId, anyOf('pl_t_2', 'pl_t_7'));
      }

      shuffle.dispose();
      reqSvc.dispose();
      favs.dispose();
      history.dispose();
    });

    test('提前准备（<=20s）、发出时机（<=5s，announce=false）与空闲立即发出', () async {
      final host = FakeRoseHost(
        net: FakeNetHost((_, __, ___, ____, _____) async => NetResponse(
              status: 200,
              headers: const {},
              text: jsonEncode({'code': 200}),
            )),
      );
      host.room.currentRoom = const RoseRoom(id: 'r1', name: '房间');
      var now = DateTime(2026, 12, 5, 12, 0, 0);

      final favs = FavoritesStore(
        storage: host.storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
      );
      favs.add(_song('101', '随机曲A'));

      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );
      final history = HistoryStore(storage: host.storage);
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );
      final shuffle = ShuffleController(
        host: host,
        favoritesStore: favs,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
        clock: () => now,
        random: Random(7),
      );

      await shuffle.setEnabled(true);

      // 剩余 30s -> 既不准备也不发出
      host.media.currentValue = _playing(durationSec: 200, positionSec: 170);
      await shuffle.tick();
      expect(shuffle.hasPreparedNext, isFalse);
      expect(host.media.requested, isEmpty);

      // 剩余 18s (<=20s) -> 提前准备好下一首，但暂不发出
      now = now.add(const Duration(seconds: 12));
      host.media.currentValue = _playing(durationSec: 200, positionSec: 182);
      await shuffle.tick();
      expect(shuffle.hasPreparedNext, isTrue);
      expect(host.media.requested, isEmpty);

      // 剩余 4s (<=5s) -> 立即发出准备好的曲目且 announce=false
      now = now.add(const Duration(seconds: 14));
      host.media.currentValue = _playing(durationSec: 200, positionSec: 196);
      await shuffle.tick();
      expect(host.media.requested.length, 1);
      expect(host.media.requested.first.title, '随机曲A');
      expect(host.media.requested.first.announce, isFalse);
      expect(shuffle.hasPreparedNext, isFalse);

      // 房间空闲 -> 超过冷却期后立即发出
      now = now.add(const Duration(seconds: 10));
      host.media.currentValue = null;
      await shuffle.tick();
      expect(host.media.requested.length, 2);

      shuffle.dispose();
      reqSvc.dispose();
      favs.dispose();
      history.dispose();
    });

    test('连续 5 首无法播放自动停止并提示，且与单曲循环互斥', () async {
      final host = FakeRoseHost(
        net: FakeNetHost((_, __, ___, ____, _____) async =>
            NetResponse(status: 500, headers: const {})),
      );
      host.room.currentRoom = const RoseRoom(id: 'r1', name: '房间');
      var now = DateTime(2026, 12, 5, 12, 0, 0);

      final favs = FavoritesStore(
        storage: host.storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
      );
      // 加入一个解析必定失败的条目（来源非 netease/bilibili）
      favs.add(
        const MediaItem(
          source: MediaSourceId.netease,
          kind: MediaItemKind.song,
          mediaId: 'bad_1',
          title: '故障曲',
          durationSec: 100,
        ),
      );
      host.media.onRequest = (_) async {
        throw StateError('模拟发送失败');
      };

      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );
      final history = HistoryStore(storage: host.storage);
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );
      final settings = FakeRoseSettings({'loop': false, 'shuffle': false});

      final loop = LoopController(
        host: host,
        lastSelfRequestProvider: () => null,
        settings: settings,
      );
      final shuffle = ShuffleController(
        host: host,
        favoritesStore: favs,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
        settings: settings,
        clock: () => now,
      );
      loop.onEnabled = () {
        if (shuffle.enabled) shuffle.setEnabled(false, showToast: false);
      };
      shuffle.onEnabled = () {
        if (loop.enabled) loop.setEnabled(false, showToast: false);
      };

      // 互斥检查：先开单曲循环，再开随机 -> 单曲循环自动关闭
      await loop.setEnabled(true);
      expect(loop.enabled, isTrue);
      await shuffle.setEnabled(true);
      expect(shuffle.enabled, isTrue);
      expect(loop.enabled, isFalse);

      // 连续 5 次空闲发送失败 -> 自动停止并提示规范文案
      host.media.currentValue = null;
      for (var i = 0; i < 5; i++) {
        await shuffle.tick();
        now = now.add(const Duration(seconds: 1));
      }
      expect(shuffle.enabled, isFalse);
      expect(settings.get<bool>('shuffle'), isFalse);
      expect(host.ui.toasts, contains('连续 5 首无法播放，已停止随机'));

      loop.dispose();
      shuffle.dispose();
      reqSvc.dispose();
      favs.dispose();
      history.dispose();
    });
  });
}
