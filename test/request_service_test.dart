import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/history_entry.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/history_store.dart';
import 'package:media_station/services/request_service.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/netease/lyric_merge.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';

import 'fake_host.dart';

void main() {
  group('M1-07 点播服务与历史存储', () {
    test('历史记录去重移顶、上限 50 条与持久化恢复', () async {
      final storage = FakeStorageHost();
      final store = HistoryStore(storage: storage);

      for (var i = 1; i <= 55; i++) {
        await store.record(
          HistoryEntry(
            key: 'netease:song:$i',
            source: MediaSourceId.netease,
            kind: MediaItemKind.song,
            mediaId: '$i',
            title: 'Song $i',
            artist: 'Artist',
            cover: '',
            link: 'https://music.163.com/#/song?id=$i',
            duration: 180,
            at: 1000 + i,
          ),
        );
      }

      expect(store.entries.length, 50);
      expect(store.entries.first.mediaId, '55');
      expect(store.entries.last.mediaId, '6');

      // 重复点播第 20 首：去重并移到最前，总数不变
      await store.record(
        const HistoryEntry(
          key: 'netease:song:20',
          source: MediaSourceId.netease,
          kind: MediaItemKind.song,
          mediaId: '20',
          title: 'Song 20',
          artist: 'Artist',
          cover: '',
          link: 'https://music.163.com/#/song?id=20',
          duration: 180,
          at: 9999,
        ),
      );
      expect(store.entries.length, 50);
      expect(store.entries.first.mediaId, '20');
      expect(store.entries.where((e) => e.mediaId == '20').length, 1);

      // 持久化恢复
      final reloaded = HistoryStore(storage: storage)..load();
      expect(reloaded.entries.length, 50);
      expect(reloaded.entries.first.mediaId, '20');
    });

    test('点播前置检查、防重复提交状态机、播报方式（卡片/静默）与失败 3 秒自动恢复空闲',
        () async {
      final host = FakeRoseHost();
      final history = HistoryStore(storage: host.storage);
      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bilibili = BilibiliSource(
        api: BilibiliApi(net: host.net, crypto: host.crypto),
      );

      var mode = AnnounceMode.card;
      final service = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
        announceModeProvider: () => mode,
        errorDisplayDuration: const Duration(milliseconds: 50),
      );
      addTearDown(service.dispose);

      const song = MediaItem(
        source: MediaSourceId.netease,
        kind: MediaItemKind.song,
        mediaId: '1409311773',
        title: '夜に駆ける',
        author: 'YOASOBI',
        durationSec: 261,
      );

      // 1. canRequest 不允许时直接提示原因，不发点播请求
      host.media.canRequestValue = (allowed: false, reason: '当前房间禁止点播');
      final blocked = await service.requestItem(song);
      expect(blocked, isFalse);
      expect(host.ui.toasts.last, '当前房间禁止点播');
      expect(host.media.requested, isEmpty);

      // 2. 允许点播：处理中拒绝并发重入；完成后回到 idle、记录历史并按 card 播报
      host.media.canRequestValue = (allowed: true, reason: null);
      final gate = Completer<void>();
      host.media.onRequest = (_) => gate.future;

      final firstCall = service.requestItem(song);
      await Future<void>.delayed(Duration.zero);
      expect(service.statusOf(song), RequestStatus.busy);

      // 处理中再次点击被直接忽略
      final dupCall = await service.requestItem(song);
      expect(dupCall, isFalse);

      gate.complete();
      expect(await firstCall, isTrue);
      expect(service.statusOf(song), RequestStatus.idle);
      expect(host.media.requested.length, 1);
      expect(host.media.requested.first.announce, isTrue);
      expect(host.ui.toasts.last, '已点播《夜に駆ける》');
      expect(history.entries.length, 1);
      expect(service.lastSelfRequest, isNotNull);

      // 3. 静默模式 announce == false
      mode = AnnounceMode.silent;
      host.media.onRequest = null;
      expect(await service.requestItem(song), isTrue);
      expect(host.media.requested.last.announce, isFalse);

      // 4. 失败进入 error 状态，随后自动恢复 idle
      host.media.onRequest = (_) async => throw StateError('服务器拒绝');
      expect(await service.requestItem(song), isFalse);
      expect(service.statusOf(song), RequestStatus.error);
      expect(host.ui.toasts.last, contains('服务器拒绝'));

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(service.statusOf(song), RequestStatus.idle);
    });
  });
}
