import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/favorite.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/favorites_store.dart';

import 'fake_host.dart';

void main() {
  group('M2-01 收藏存储（增删、墓碑、清理、查询、按 uid 分开）', () {
    const songA = MediaItem(
      source: MediaSourceId.netease,
      kind: MediaItemKind.song,
      mediaId: '186016',
      title: '晴天',
      author: '周杰伦',
      coverUrl: 'http://p1.music.126.net/a.jpg',
      websiteUrl: 'https://music.163.com/#/song?id=186016',
      durationSec: 269,
    );
    const mvB = MediaItem(
      source: MediaSourceId.netease,
      kind: MediaItemKind.mv,
      mediaId: '5436712',
      title: '夜に駆ける MV',
      author: 'YOASOBI',
      coverUrl: '//p2.music.126.net/mv.jpg',
      durationSec: 261,
      isVideo: true,
    );
    const playlistC = MediaItem(
      source: MediaSourceId.netease,
      kind: MediaItemKind.playlist,
      mediaId: '998877',
      title: '深夜循环',
      author: '示例用户',
      trackCount: 32,
    );
    const biliAv = MediaItem(
      source: MediaSourceId.bilibili,
      kind: MediaItemKind.video,
      mediaId: '170001',
      aid: 170001,
      title: '保加利亚妖王',
      author: 'UP主',
      durationSec: 252,
      isVideo: true,
    );
    const biliLive = MediaItem(
      source: MediaSourceId.bilibili,
      kind: MediaItemKind.live,
      mediaId: '21452505',
      title: '直播间',
    );

    test('收藏键规范、封面统一 https、直播不可收藏、增删与墓碑持久化', () async {
      final storage = FakeStorageHost();
      var now = 1700000000000;
      final store = FavoritesStore(
        storage: storage,
        uidProvider: () => 'uid_alice',
        writeDebounce: Duration.zero,
        nowMsProvider: () => now,
      );

      expect(Favorite.keyForItem(songA), 'netease:song:186016');
      expect(Favorite.keyForItem(mvB), 'netease:video:5436712');
      expect(Favorite.keyForItem(biliAv), 'bilibili:video:av170001');
      expect(() => store.add(biliLive), throwsArgumentError);

      final addedSong = store.add(songA);
      expect(addedSong.coverImg, 'https://p1.music.126.net/a.jpg');
      expect(addedSong.dirty, isTrue);
      expect(store.hasItem(songA), isTrue);

      now += 1000;
      final addedMv = store.add(mvB);
      expect(addedMv.coverImg, 'https://p2.music.126.net/mv.jpg');
      expect(addedMv.type, MediaItemKind.video);

      // 删除写墓碑而非物理删除
      now += 2000;
      expect(store.remove(addedSong.key), isTrue);
      expect(store.has(addedSong.key), isFalse);
      final tombstone = store.getRecord(addedSong.key);
      expect(tombstone, isNotNull);
      expect(tombstone!.deletedAt, now);
      expect(tombstone.dirty, isTrue);

      await store.flush();
      expect(storage.files.containsKey('favorites/uid_alice.json'), isTrue);

      // 重载后保留墓碑与活跃收藏
      final reloaded = FavoritesStore(
        storage: storage,
        uidProvider: () => 'uid_alice',
        writeDebounce: Duration.zero,
        nowMsProvider: () => now + 1000,
      );
      await reloaded.load();
      expect(reloaded.hasItem(songA), isFalse);
      expect(reloaded.getRecord(addedSong.key)?.deletedAt, now);
      expect(reloaded.hasItem(mvB), isTrue);
      expect(reloaded.getByKey(addedMv.key)!.toMediaItem().kind, MediaItemKind.mv);

      store.dispose();
      reloaded.dispose();
    });

    test('超过 30 天的墓碑在清理与加载时被物理移除', () async {
      final storage = FakeStorageHost();
      var now = 1700000000000;
      final store = FavoritesStore(
        storage: storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
        nowMsProvider: () => now,
      );

      store.add(songA);
      now += 1000;
      store.remove(Favorite.keyForItem(songA));
      await store.flush();

      // 29 天后墓碑仍在
      final day29 = now + 29 * 24 * 60 * 60 * 1000;
      expect(store.purgeExpiredTombstones(nowMs: day29), 0);
      expect(store.getRecord(Favorite.keyForItem(songA)), isNotNull);

      // 31 天后加载时自动清理
      final day31 = now + 31 * 24 * 60 * 60 * 1000;
      final reloaded = FavoritesStore(
        storage: storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
        nowMsProvider: () => day31,
      );
      await reloaded.load();
      expect(reloaded.getRecord(Favorite.keyForItem(songA)), isNull);

      store.dispose();
      reloaded.dispose();
    });

    test('查询按平台、类型/分组、关键词过滤并按 createdAt 降序', () {
      final storage = FakeStorageHost();
      var now = 1000;
      final store = FavoritesStore(
        storage: storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
        nowMsProvider: () => now,
      );

      store.add(songA);
      now = 2000;
      store.add(playlistC);
      now = 3000;
      store.add(mvB);
      now = 4000;
      store.add(biliAv);

      final all = store.query();
      expect(
        all.map((f) => f.key).toList(),
        <String>[
          'bilibili:video:av170001',
          'netease:video:5436712',
          'netease:playlist:998877',
          'netease:song:186016',
        ],
      );

      expect(
        store.query(filterGroup: FavoriteFilterGroup.song).map((f) => f.key),
        <String>['netease:song:186016'],
      );
      expect(
        store
            .query(filterGroup: FavoriteFilterGroup.collection)
            .map((f) => f.key),
        <String>['netease:playlist:998877'],
      );
      expect(
        store.query(filterGroup: FavoriteFilterGroup.video).map((f) => f.key),
        <String>['bilibili:video:av170001', 'netease:video:5436712'],
      );
      expect(
        store.query(platform: MediaSourceId.bilibili).map((f) => f.key),
        <String>['bilibili:video:av170001'],
      );
      expect(
        store.query(keyword: 'yoasobi').map((f) => f.key),
        <String>['netease:video:5436712'],
      );

      store.dispose();
    });

    test('按登录用户 uid 隔离收藏文件，未登录/游客回落到 unknown', () async {
      final storage = FakeStorageHost();
      String uid = '';
      final store = FavoritesStore(
        storage: storage,
        uidProvider: () => uid,
        writeDebounce: Duration.zero,
      );

      await store.load();
      expect(store.storagePath, 'favorites/unknown.json');
      store.add(songA);
      await store.flush();

      uid = 'user_bob';
      await store.ensureLoaded();
      expect(store.storagePath, 'favorites/user_bob.json');
      expect(store.activeCount, 0);
      store.add(playlistC);
      await store.flush();

      uid = '';
      await store.ensureLoaded();
      expect(store.hasItem(songA), isTrue);
      expect(store.hasItem(playlistC), isFalse);

      expect(storage.files.containsKey('favorites/unknown.json'), isTrue);
      expect(storage.files.containsKey('favorites/user_bob.json'), isTrue);

      store.dispose();
    });
  });
}
