import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/model/media_item.dart';
import 'package:media_station/services/batch_service.dart';
import 'package:media_station/services/favorites_store.dart';
import 'package:media_station/services/history_store.dart';
import 'package:media_station/services/request_service.dart';
import 'package:media_station/sources/bilibili/bilibili_api.dart';
import 'package:media_station/sources/bilibili/bilibili_source.dart';
import 'package:media_station/sources/link_resolver.dart';
import 'package:media_station/sources/netease/lyric_merge.dart';
import 'package:media_station/sources/netease/netease_api.dart';
import 'package:media_station/sources/netease/netease_source.dart';
import 'package:media_station/ui/media_station_dialog.dart';
import 'package:rose_ext/rose_ext.dart';

import 'package:media_station/sources/qq/qq_auth.dart';
import 'package:media_station/sources/qq/qq_source.dart';
import 'fake_host.dart';
import 'qq_header.dart';

MediaItem _song(String id, String title, {bool noCopyright = false}) {
  return MediaItem(
    source: MediaSourceId.netease,
    kind: MediaItemKind.song,
    mediaId: id,
    title: title,
    author: '歌手',
    durationSec: 210,
    noCopyright: noCopyright,
  );
}

FakeRoseHost _makeNeteaseHost() {
  return FakeRoseHost(
    net: FakeNetHost((method, url, headers, body, timeout) async {
      if (url.path.contains('lyric')) {
        return NetResponse(
          status: 200,
          headers: const {},
          text: jsonEncode(<String, Object?>{
            'code': 200,
            'lrc': {'lyric': ''},
          }),
        );
      }
      return NetResponse(
        status: 200,
        headers: const {},
        text: jsonEncode(<String, Object?>{'code': 200}),
      );
    }),
  );
}

void main() {
  testWidgets('QQ 批量直链等待 3 秒，超时及无链接均跳过，迟到不补点', (tester) async {
    final lateLink = Completer<NetResponse>();
    final ok = NetResponse(
        status: 200,
        headers: const {},
        text: jsonEncode({
          'music.vkey.GetVkey': {
            'data': {
              'midurlinfo': [
                {'purl': 'ok.mp3?vkey=test'}
              ]
            }
          }
        }));
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET') {
        return NetResponse(
          status: 206,
          headers: const {},
          bytes: Uint8List.fromList('ID3abcdefghijklmno'.codeUnits),
        );
      }
      if (body.toString().contains('slow')) return lateLink.future;
      if (body.toString().contains('blocked'))
        return NetResponse(status: 200, headers: const {}, text: '{}');
      return ok;
    });
    final host = FakeRoseHost(net: net);
    host.media.batchDelayOverride = Duration.zero;
    final auth = QqAuthStore(storage: host.storage, net: net, ui: host.ui)
      ..load();
    final qq = QqMusicSource(
        net: net,
        storage: host.storage,
        authStore: auth,
        includeLyricsProvider: () => false);
    final ne = NeteaseSource(api: NeteaseApi(net: net, crypto: host.crypto));
    final bili =
        BilibiliSource(api: BilibiliApi(net: net, crypto: host.crypto));
    final history = HistoryStore(storage: host.storage);
    final service = RequestService(
        host: host, netease: ne, bilibili: bili, qq: qq, historyStore: history);
    final batch = BatchService(
        host: host,
        netease: ne,
        bilibili: bili,
        qq: qq,
        requestService: service,
        historyStore: history,
        intervalSecProvider: () => 1);
    await batch.startBatch(
        collectionKey: 'qq:test',
        collectionTitle: 'Test',
        allPlayableSelected: true,
        selectedTracks: [
          for (final id in ['slow', 'blocked', 'ok'])
            MediaItem(
                source: MediaSourceId.qq,
                kind: MediaItemKind.song,
                mediaId: id,
                title: id,
                author: '',
                extra: {'mediaMid': id})
        ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2999));
    expect(host.media.requested, isEmpty);
    expect(batch.activeTask?.skipped, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(host.ui.toasts, contains('《slow》3 秒内未获取到直链，已跳过'));
    expect(batch.activeTask?.skipped, 2);
    expect(host.media.requested.map((r) => r.title), ['ok']);
    lateLink.complete(ok);
    await tester.pump();
    expect(host.media.requested.length, 1);
    batch.dispose();
    service.dispose();
    history.dispose();
    auth.dispose();
  });

  testWidgets('QQ 音频超时后给 MV 独立时间，迟到音频不补点', (tester) async {
    final lateLink = Completer<NetResponse>();
    final ok = NetResponse(
        status: 200,
        headers: const {},
        text: jsonEncode({
          'music.vkey.GetVkey': {
            'data': {
              'midurlinfo': [
                {'purl': 'ok.mp3?vkey=test'}
              ]
            }
          }
        }));
    final video = Completer<NetResponse>();
    var mvAttempts = 0;
    final net = FakeNetHost((method, url, headers, body, timeout) async {
      if (method == 'GET')
        return NetResponse(status: 206, headers: const {}, bytes: mvHeader());
      if (body.toString().contains('GetMvUrls')) {
        mvAttempts++;
        return video.future;
      }
      if (body.toString().contains('slow')) return lateLink.future;
      return ok;
    });
    final host = FakeRoseHost(net: net);
    host.media.batchDelayOverride = Duration.zero;
    final auth = QqAuthStore(storage: host.storage, net: net, ui: host.ui)
      ..load();
    final qq = QqMusicSource(
        net: net,
        storage: host.storage,
        authStore: auth,
        includeLyricsProvider: () => false);
    final ne = NeteaseSource(api: NeteaseApi(net: net, crypto: host.crypto));
    final bili =
        BilibiliSource(api: BilibiliApi(net: net, crypto: host.crypto));
    final history = HistoryStore(storage: host.storage);
    final service = RequestService(
        host: host, netease: ne, bilibili: bili, qq: qq, historyStore: history);
    final batch = BatchService(
        host: host,
        netease: ne,
        bilibili: bili,
        qq: qq,
        requestService: service,
        historyStore: history,
        intervalSecProvider: () => 1);
    await batch.startBatch(
        collectionKey: 'qq:test',
        collectionTitle: 'Test',
        allPlayableSelected: true,
        selectedTracks: [
          for (final id in ['slow', 'ok'])
            MediaItem(
                source: MediaSourceId.qq,
                kind: MediaItemKind.song,
                mediaId: id,
                title: id,
                author: '',
                extra: {'mediaMid': id, if (id == 'slow') 'mvVid': 'video1'})
        ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2999));
    expect(host.media.requested, isEmpty);
    expect(batch.activeTask?.skipped, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(mvAttempts, 1);
    expect(host.media.requested, isEmpty);
    lateLink.complete(ok);
    await tester.pump(const Duration(milliseconds: 2999));
    expect(host.media.requested, isEmpty);
    expect(batch.activeTask?.skipped, 0);
    video.complete(NetResponse(
        status: 200,
        headers: const {},
        text: jsonEncode({
          'req_0': {
            'data': {
              'video1': {
                'mp4': [
                  {
                    'code': 0,
                    'url': ['https://v19.stream.tencentmusic.com/play.mp4']
                  }
                ]
              }
            }
          }
        })));
    await tester.pump();
    expect(host.media.requested.map((r) => r.title), ['slow', 'ok']);
    expect(host.media.requested.first.isVideo, true);
    expect(mvAttempts, 1);
    expect(batch.activeTask?.skipped, 0);
    batch.dispose();
    service.dispose();
    history.dispose();
    auth.dispose();
  });

  group('M2-02 批量点播服务、去重、洗牌、停止与后台持久进度', () {
    test('批量间隔取自设置并限制在 1-10 秒，跳过无版权曲目并记录全部已发送项', () async {
      final host = _makeNeteaseHost();
      host.media.batchDelayOverride = Duration.zero;
      var intervalSetting = 5;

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
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
        intervalSecProvider: () => intervalSetting,
      );

      final tracks = <MediaItem>[
        _song('1', '曲目一'),
        _song('2', '无版权曲', noCopyright: true),
        _song('3', '曲目三'),
      ];

      final ok = await batch.startBatch(
        collectionKey: 'netease:playlist:100',
        collectionTitle: '深夜循环',
        selectedTracks: tracks,
        allPlayableSelected: true,
      );
      expect(ok, isTrue);
      await batch.currentDone;
      await Future<void>.delayed(Duration.zero);

      expect(host.media.lastBatchInterval, const Duration(seconds: 5));
      expect(host.media.requested.map((r) => r.title).toList(), <String>[
        '曲目一',
        '曲目三',
      ]);
      expect(batch.activeTask?.title, '深夜循环');
      expect(batch.activeTask?.phase, BatchPhase.completed);
      expect(batch.activeTask?.skipped, 1);
      expect(host.ui.toasts, contains('已点播完《深夜循环》'));

      // 超出范围的设置值被限制在 1-10 秒
      intervalSetting = 99;
      expect(batch.intervalSec, 10);
      intervalSetting = 0;
      expect(batch.intervalSec, 1);

      batch.dispose();
      reqSvc.dispose();
      history.dispose();
    });

    test('Fisher-Yates 洗牌改变顺序且保留全部元素，部分勾选生成“歌单名·所选 N 首”标题', () async {
      final host = _makeNeteaseHost();
      host.media.batchDelayOverride = Duration.zero;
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
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
        random: Random(42),
      );

      final tracks = <MediaItem>[
        _song('1', 'A'),
        _song('2', 'B'),
        _song('3', 'C'),
        _song('4', 'D'),
        _song('5', 'E'),
      ];

      await batch.startBatch(
        collectionKey: 'netease:playlist:200',
        collectionTitle: '精选集',
        selectedTracks: tracks,
        allPlayableSelected: false,
        shuffle: true,
      );
      await batch.currentDone;
      await Future<void>.delayed(Duration.zero);

      final sentTitles = host.media.requested.map((r) => r.title).toList();
      expect(sentTitles.length, 5);
      expect(sentTitles.toSet(), <String>{'A', 'B', 'C', 'D', 'E'});
      expect(sentTitles, isNot(<String>['A', 'B', 'C', 'D', 'E']));
      expect(batch.activeTask?.title, '精选集·所选 5 首');

      batch.dispose();
      reqSvc.dispose();
      history.dispose();
    });

    test('同歌单去重提示“这张歌单正在点播中”，点击停止后不再发送后续曲目', () async {
      final host = _makeNeteaseHost();
      host.media.batchDelayOverride = Duration.zero;
      final gate1 = Completer<void>();
      final item0Sent = Completer<void>();

      host.media.onBeforeBatchItem = (int index) async {
        if (index == 1) {
          if (!item0Sent.isCompleted) item0Sent.complete();
          await gate1.future;
        }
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
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
      );

      final tracks = <MediaItem>[
        _song('1', '一'),
        _song('2', '二'),
        _song('3', '三'),
      ];

      final started = await batch.startBatch(
        collectionKey: 'netease:playlist:300',
        collectionTitle: '夜曲',
        selectedTracks: tracks,
        allPlayableSelected: true,
      );
      expect(started, isTrue);
      await item0Sent.future;

      // 再次触发同一歌单 -> 去重拒绝并提示
      final dup = await batch.startBatch(
        collectionKey: 'netease:playlist:300',
        collectionTitle: '夜曲',
        selectedTracks: tracks,
        allPlayableSelected: true,
      );
      expect(dup, isFalse);
      expect(host.ui.toasts, contains('这张歌单正在点播中'));

      // 停止并放行闸门 -> 后续两首不会被发送
      batch.cancel();
      gate1.complete();
      await batch.currentDone;
      await Future<void>.delayed(Duration.zero);

      expect(host.media.requested.map((r) => r.title).toList(), <String>['一']);
      expect(batch.activeTask?.phase, BatchPhase.stopped);
      expect(host.ui.toasts, contains('已停止《夜曲》'));

      batch.dispose();
      reqSvc.dispose();
      history.dispose();
    });

    test('只选 1 首时等同于单曲点播，不启动批量任务', () async {
      final host = _makeNeteaseHost();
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
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
      );

      final ok = await batch.startBatch(
        collectionKey: 'netease:playlist:400',
        collectionTitle: '单选测试',
        selectedTracks: <MediaItem>[_song('99', '唯一一首')],
        allPlayableSelected: false,
      );
      expect(ok, isTrue);
      expect(batch.activeTask, isNull);
      expect(
          host.media.requested.map((r) => r.title).toList(), <String>['唯一一首']);
      expect(host.ui.toasts, contains('已点播《唯一一首》'));

      batch.dispose();
      reqSvc.dispose();
      history.dispose();
    });

    testWidgets('关闭对话框后批量任务继续，重新打开对话框仍可见进行中进度条', (tester) async {
      final host = _makeNeteaseHost();
      host.media.batchDelayOverride = Duration.zero;
      final gate1 = Completer<void>();
      final firstSent = Completer<void>();
      host.media.onBeforeBatchItem = (int index) async {
        if (index == 1) {
          if (!firstSent.isCompleted) firstSent.complete();
          await gate1.future;
        }
      };

      final netease = NeteaseSource(
        api: NeteaseApi(net: host.net, crypto: host.crypto),
        lyricOptionProvider: () => LyricOption.off,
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
      final history = HistoryStore(storage: host.storage);
      final favorites = FavoritesStore(
        storage: host.storage,
        uidProvider: () => 'u1',
        writeDebounce: Duration.zero,
      );
      final reqSvc = RequestService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        historyStore: history,
      );
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
      );
      final ctx = FakeRoseContext(host: host);

      await batch.startBatch(
        collectionKey: 'netease:playlist:500',
        collectionTitle: '后台续跑歌单',
        selectedTracks: <MediaItem>[
          _song('1', '曲目一'),
          _song('2', '曲目二'),
          _song('3', '曲目三'),
        ],
        allPlayableSelected: true,
      );
      await firstSent.future;
      await tester.pump();

      // 打开对话框 -> 关闭对话框 -> 再次打开对话框
      Widget buildDialog() => MaterialApp(
            home: Scaffold(
              body: MediaStationDialog(
                ctx: ctx,
                netease: netease,
                bilibili: bilibili,
                linkResolver: resolver,
                requestService: reqSvc,
                batchService: batch,
                historyStore: history,
                favoritesStore: favorites,
              ),
            ),
          );

      await tester.pumpWidget(buildDialog());
      expect(find.text('正在点播《后台续跑歌单》'), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('可以关闭窗口，点播会在后台继续。'), findsOneWidget);

      // 模拟关闭对话框（卸载组件）
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      expect(batch.isRunning, isTrue);

      // 重新打开对话框仍看到同一进度横幅
      await tester.pumpWidget(buildDialog());
      expect(find.text('正在点播《后台续跑歌单》'), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);

      batch.cancel();
      gate1.complete();
      await batch.currentDone;
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pump();

      batch.dispose();
      reqSvc.dispose();
      favorites.dispose();
      history.dispose();
    });
  });

  group('M2-03 批量总结播报、文本清洗与三种更正消息', () {
    test('文本清洗去除换行与 HTML 标签、转义 *_` 并按 119 字符截断简介', () {
      final dirtyTitle = '<b>深夜*循环_歌单`1</b>\n第二行';
      expect(
        BatchService.sanitizeSummaryText(dirtyTitle),
        r'深夜\*循环\_歌单\`1 第二行',
      );

      final longDesc = '<p>${'测' * 125}</p>\r\n尾巴';
      final cleanedDesc =
          BatchService.sanitizeSummaryText(longDesc, maxChars: 119);
      expect(cleanedDesc, '${'测' * 119}…');

      final withDesc = BatchService.buildSummaryMessage(
        title: '深夜*循环',
        total: 12,
        description: '<i>精选</i>\n轻音乐_合集`A',
      );
      expect(
        withDesc,
        '\\\\\\*\n'
        '🎵 已提交点播 **《深夜\\*循环》**，共 **12** 项\n'
        '> 精选 轻音乐\\_合集\\`A',
      );

      // 无简介时省略第三行
      final noDesc = BatchService.buildSummaryMessage(
        title: '深夜循环',
        total: 5,
        description: '   <br>  ',
      );
      expect(
        noDesc,
        '\\\\\\*\n'
        '🎵 已提交点播 **《深夜循环》**，共 **5** 项',
      );
    });

    test('批量总结模式单曲关闭卡片、开始发总结，全部提交不发更正消息', () async {
      final host = _makeNeteaseHost();
      host.media.batchDelayOverride = Duration.zero;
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
        announceModeProvider: () => AnnounceMode.summary,
      );
      final batch = BatchService(
        host: host,
        netease: netease,
        bilibili: bilibili,
        requestService: reqSvc,
        historyStore: history,
        announceModeProvider: () => AnnounceMode.summary,
      );

      await batch.startBatch(
        collectionKey: 'netease:playlist:601',
        collectionTitle: '测试歌单',
        description: '安静听歌',
        selectedTracks: <MediaItem>[_song('1', 'A'), _song('2', 'B')],
        allPlayableSelected: true,
      );
      await batch.currentDone;
      await Future<void>.delayed(Duration.zero);

      expect(host.media.requested.every((r) => !r.announce), isTrue);
      expect(host.message.publicMessages.length, 1);
      expect(
        host.message.publicMessages.first,
        '\\\\\\*\n🎵 已提交点播 **《测试歌单》**，共 **2** 项\n> 安静听歌',
      );

      batch.dispose();
      reqSvc.dispose();
      history.dispose();
    });

    test('三种更正消息：0 项取消、用户停止、错误中断', () async {
      // 1) 0 项提交 -> 已取消
      final host1 = _makeNeteaseHost();
      host1.media.batchDelayOverride = Duration.zero;
      final gate0 = Completer<void>();
      final entered0 = Completer<void>();
      host1.media.onBeforeBatchItem = (int index) async {
        if (index == 0) {
          if (!entered0.isCompleted) entered0.complete();
          await gate0.future;
        }
      };
      final ne1 = NeteaseSource(
        api: NeteaseApi(net: host1.net, crypto: host1.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bi1 = BilibiliSource(
        api: BilibiliApi(net: host1.net, crypto: host1.crypto),
      );
      final hist1 = HistoryStore(storage: host1.storage);
      final req1 = RequestService(
        host: host1,
        netease: ne1,
        bilibili: bi1,
        historyStore: hist1,
        announceModeProvider: () => AnnounceMode.summary,
      );
      final batch1 = BatchService(
        host: host1,
        netease: ne1,
        bilibili: bi1,
        requestService: req1,
        historyStore: hist1,
        announceModeProvider: () => AnnounceMode.summary,
      );
      await batch1.startBatch(
        collectionKey: 'netease:playlist:701',
        collectionTitle: '歌单A',
        selectedTracks: <MediaItem>[_song('1', '1'), _song('2', '2')],
        allPlayableSelected: true,
      );
      await entered0.future;
      batch1.cancel();
      gate0.complete();
      await batch1.currentDone;
      await Future<void>.delayed(Duration.zero);
      expect(host1.message.publicMessages.last, '🎵 《歌单A》已取消，未提交曲目');
      batch1.dispose();
      req1.dispose();
      hist1.dispose();

      // 2) 用户停止（已提交 1 / 3）
      final host2 = _makeNeteaseHost();
      host2.media.batchDelayOverride = Duration.zero;
      final gate1 = Completer<void>();
      final entered1 = Completer<void>();
      host2.media.onBeforeBatchItem = (int index) async {
        if (index == 1) {
          if (!entered1.isCompleted) entered1.complete();
          await gate1.future;
        }
      };
      final ne2 = NeteaseSource(
        api: NeteaseApi(net: host2.net, crypto: host2.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bi2 = BilibiliSource(
        api: BilibiliApi(net: host2.net, crypto: host2.crypto),
      );
      final hist2 = HistoryStore(storage: host2.storage);
      final req2 = RequestService(
        host: host2,
        netease: ne2,
        bilibili: bi2,
        historyStore: hist2,
        announceModeProvider: () => AnnounceMode.summary,
      );
      final batch2 = BatchService(
        host: host2,
        netease: ne2,
        bilibili: bi2,
        requestService: req2,
        historyStore: hist2,
        announceModeProvider: () => AnnounceMode.summary,
      );
      await batch2.startBatch(
        collectionKey: 'netease:playlist:702',
        collectionTitle: '歌单B',
        selectedTracks: <MediaItem>[
          _song('1', '1'),
          _song('2', '2'),
          _song('3', '3'),
        ],
        allPlayableSelected: true,
      );
      await entered1.future;
      batch2.cancel();
      gate1.complete();
      await batch2.currentDone;
      await Future<void>.delayed(Duration.zero);
      expect(host2.message.publicMessages.last, '🎵 《歌单B》已停止，实际提交 **1** / 3 项');
      batch2.dispose();
      req2.dispose();
      hist2.dispose();

      // 3) 错误中断（第 2 首抛出异常，已提交 1 / 3）
      final host3 = _makeNeteaseHost();
      host3.media.batchDelayOverride = Duration.zero;
      final ne3 = NeteaseSource(
        api: NeteaseApi(net: host3.net, crypto: host3.crypto),
        lyricOptionProvider: () => LyricOption.off,
      );
      final bi3 = BilibiliSource(
        api: BilibiliApi(net: host3.net, crypto: host3.crypto),
      );
      final hist3 = HistoryStore(storage: host3.storage);
      final req3 = RequestService(
        host: host3,
        netease: ne3,
        bilibili: bi3,
        historyStore: hist3,
        announceModeProvider: () => AnnounceMode.summary,
      );
      final batch3 = BatchService(
        host: host3,
        netease: ne3,
        bilibili: bi3,
        requestService: req3,
        historyStore: hist3,
        announceModeProvider: () => AnnounceMode.summary,
      );
      await batch3.startBatch(
        collectionKey: 'netease:playlist:703',
        collectionTitle: '歌单C',
        selectedTracks: <MediaItem>[
          _song('1', '正常曲目'),
          const MediaItem(
            source: 'unknown_source',
            kind: MediaItemKind.song,
            mediaId: 'bad',
            title: '故障曲目',
          ),
          _song('3', '未触达曲目'),
        ],
        allPlayableSelected: true,
      );
      await batch3.currentDone;
      await Future<void>.delayed(Duration.zero);
      expect(
        host3.message.publicMessages.last,
        '🎵 《歌单C》因错误中断，实际提交 **1** / 3 项',
      );
      batch3.dispose();
      req3.dispose();
      hist3.dispose();
    });
  });
}
