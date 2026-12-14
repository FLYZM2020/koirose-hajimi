import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/services/loop_controller.dart';
import 'package:rose_ext/rose_ext.dart';

import 'fake_host.dart';

RoseMedia _media({
  required double durationSec,
  required double positionSec,
  bool requesterIsSelf = true,
  String url = 'https://example.com/song.mp3',
  String title = '晴天',
}) {
  return RoseMedia(
    url: url,
    title: title,
    artist: '周杰伦',
    coverUrl: '',
    requesterName: requesterIsSelf ? '我' : '他人',
    requesterIsSelf: requesterIsSelf,
    durationSec: durationSec,
    positionSec: positionSec,
    isVideo: false,
    platformCode: '@0',
  );
}

const MediaRequest _sampleReq = MediaRequest(
  url: 'https://example.com/song.mp3',
  title: '晴天',
  artist: '周杰伦',
  coverUrl: 'https://example.com/cover.jpg',
  durationSec: 269,
  platform: MediaPlatform.netease,
  announce: true,
);

void main() {
  group('M3-01 单曲循环控制器（假时钟）', () {
    test('剩余时间阈值公式：min(5, max(1, 时长 * 0.25))', () {
      expect(LoopController.replayThresholdSec(2), 1.0);
      expect(LoopController.replayThresholdSec(4), 1.0);
      expect(LoopController.replayThresholdSec(12), 3.0);
      expect(LoopController.replayThresholdSec(20), 5.0);
      expect(LoopController.replayThresholdSec(269), 5.0);
    });

    test('到点续播：canSeek=true 时 seekAbsolute(0)，canSeek=false 时无卡片重播 lastSelfRequest',
        () async {
      final host = FakeRoseHost();
      host.room.currentRoom = const RoseRoom(id: 'r1', name: '主房间');
      var now = DateTime(2026, 12, 5, 10, 0, 0);
      final loop = LoopController(
        host: host,
        lastSelfRequestProvider: () => _sampleReq,
        clock: () => now,
      );

      await loop.setEnabled(true);

      // 剩余 10s > 5s，不触发
      host.media.canSeekValue = true;
      host.media.currentValue = _media(durationSec: 200, positionSec: 190);
      await loop.tick();
      expect(host.media.seekAbsoluteCalls, isEmpty);
      expect(host.media.requested, isEmpty);

      // 剩余 4s <= 5s，且 canSeek=true -> seekAbsolute(0)
      now = now.add(const Duration(seconds: 6));
      host.media.currentValue = _media(durationSec: 200, positionSec: 196);
      await loop.tick();
      expect(host.media.seekAbsoluteCalls, <int>[0]);
      expect(host.media.requested, isEmpty);

      // 冷却期内下一秒不重复触发
      now = now.add(const Duration(seconds: 1));
      await loop.tick();
      expect(host.media.seekAbsoluteCalls.length, 1);

      // 冷却期过后，canSeek=false -> 重播 lastSelfRequest 且 announce=false
      now = now.add(const Duration(seconds: 10));
      host.media.canSeekValue = false;
      host.media.currentValue = _media(durationSec: 200, positionSec: 197);
      await loop.tick();
      expect(host.media.requested.length, 1);
      expect(host.media.requested.first.title, '晴天');
      expect(host.media.requested.first.announce, isFalse);

      loop.dispose();
    });

    test('他人点播时进入待机并提示，播完后恢复续播', () async {
      final host = FakeRoseHost();
      host.room.currentRoom = const RoseRoom(id: 'r1', name: '主房间');
      var now = DateTime(2026, 12, 5, 10, 0, 0);
      final loop = LoopController(
        host: host,
        lastSelfRequestProvider: () => _sampleReq,
        clock: () => now,
      );

      await loop.setEnabled(true);

      // 他人点播即将结束 -> 待机、只提示一次、不续播
      host.media.canSeekValue = true;
      host.media.currentValue = _media(
        durationSec: 200,
        positionSec: 198,
        requesterIsSelf: false,
      );
      await loop.tick();
      expect(loop.isStandby, isTrue);
      expect(
        host.ui.toasts
            .where((t) => t == '当前曲目由他人点播，暂不自动续播')
            .length,
        1,
      );
      expect(host.media.seekAbsoluteCalls, isEmpty);

      // 再次 tick 仍待机但不重复弹提示
      now = now.add(const Duration(seconds: 1));
      await loop.tick();
      expect(
        host.ui.toasts
            .where((t) => t == '当前曲目由他人点播，暂不自动续播')
            .length,
        1,
      );

      // 他人曲目结束、轮回自己点播 -> 离开待机并正常到点续播
      now = now.add(const Duration(seconds: 5));
      host.media.currentValue = _media(
        durationSec: 200,
        positionSec: 197,
        requesterIsSelf: true,
      );
      await loop.tick();
      expect(loop.isStandby, isFalse);
      expect(host.media.seekAbsoluteCalls, <int>[0]);

      loop.dispose();
    });

    test('主动切歌 8 秒内检测到曲目清空即重新点播，超过 8 秒窗口不触发', () async {
      final host = FakeRoseHost();
      host.room.currentRoom = const RoseRoom(id: 'r1', name: '主房间');
      var now = DateTime(2026, 12, 5, 10, 0, 0);
      final loop = LoopController(
        host: host,
        lastSelfRequestProvider: () => _sampleReq,
        clock: () => now,
      );

      await loop.setEnabled(true);
      host.media.currentValue = _media(durationSec: 200, positionSec: 30);
      await loop.tick();

      // 用户切歌，3 秒后房间当前曲目清空 -> 重新点播这一首（announce=false）
      loop.notifySelfCut();
      now = now.add(const Duration(seconds: 3));
      host.media.currentValue = null;
      await loop.tick();
      expect(host.media.requested.length, 1);
      expect(host.media.requested.first.announce, isFalse);

      // 超过 8 秒窗口后变空不触发
      loop.notifySelfCut();
      now = now.add(const Duration(seconds: 10));
      host.media.currentValue = null;
      await loop.tick();
      expect(host.media.requested.length, 1);

      loop.dispose();
    });

    test('切换房间或断开连接时自动关闭并同步设置 loop=false', () async {
      final host = FakeRoseHost();
      final settings = FakeRoseSettings({'loop': false});
      host.room.currentRoom = const RoseRoom(id: 'room_1', name: '房间1');
      final loop = LoopController(
        host: host,
        lastSelfRequestProvider: () => _sampleReq,
        settings: settings,
      );

      await loop.setEnabled(true);
      expect(settings.get<bool>('loop'), isTrue);

      // 切换房间 -> 关闭
      await loop.handleRoomEntered('room_2');
      expect(loop.enabled, isFalse);
      expect(settings.get<bool>('loop'), isFalse);

      // 重新开启后断线 -> 关闭
      host.room.currentRoom = const RoseRoom(id: 'room_2', name: '房间2');
      await loop.setEnabled(true);
      expect(loop.enabled, isTrue);
      await loop.handleConnectionPhase('disconnected');
      expect(loop.enabled, isFalse);
      expect(settings.get<bool>('loop'), isFalse);

      loop.dispose();
    });
  });
}
