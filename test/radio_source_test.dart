import 'package:flutter_test/flutter_test.dart';
import 'package:media_station/sources/radio_source.dart';
import 'package:rose_ext/rose_ext.dart';

void main() {
  group('M3-05 电台点播参数（Listen.moe 与 Vocaloid Radio）', () {
    test('默认 43200 秒下两个电台流的 MediaRequest 参数完全符合 07-media-station.md §4.3',
        () {
      final source = RadioSource();
      expect(RadioSource.stations.length, 2);

      final listenReq = source.buildRequest(RadioSource.listenMoe);
      expect(listenReq.url, 'https://listen.moe/stream?format=mp3&ext=.mp3');
      expect(listenReq.coverUrl, 'http://r.iirose.com/i/26/3/4/4/5306-B0.png');
      expect(listenReq.title, 'Listen.moe - 电台 - 720 分钟');
      expect(listenReq.platform, MediaPlatform.music);
      expect(listenReq.isVideo, isFalse);
      expect(listenReq.bitRate, 320);
      expect(listenReq.durationSec, 43200.0);
      expect(listenReq.lyrics, isEmpty);

      final vocaloidReq = source.buildRequest(RadioSource.vocaloidRadio);
      expect(
        vocaloidReq.url,
        'https://vocaloid.radioca.st/stream?format=mp3&ext=.mp3',
      );
      expect(vocaloidReq.coverUrl, 'http://r.iirose.com/i/26/3/6/5/2829-MQ.png');
      expect(vocaloidReq.title, 'Vocaloid Radio - 电台 - 720 分钟');
      expect(vocaloidReq.platform, MediaPlatform.music);
      expect(vocaloidReq.isVideo, isFalse);
      expect(vocaloidReq.bitRate, 320);
      expect(vocaloidReq.durationSec, 43200.0);
      expect(vocaloidReq.lyrics, isEmpty);

      // 电台条目不可收藏
      expect(source.buildItem(RadioSource.listenMoe).isFavoritable, isFalse);
      expect(
        source.buildItem(RadioSource.vocaloidRadio).isFavoritable,
        isFalse,
      );
    });

    test('自定义 radioDurationSec 时长设置实时反映在标题分钟数与 durationSec 中', () {
      var durationSec = 3600;
      final source = RadioSource(durationSecProvider: () => durationSec);

      final req1 = source.buildRequest(RadioSource.listenMoe);
      expect(req1.durationSec, 3600.0);
      expect(req1.title, 'Listen.moe - 电台 - 60 分钟');

      durationSec = 1800;
      final req2 = source.buildRequest(RadioSource.vocaloidRadio);
      expect(req2.durationSec, 1800.0);
      expect(req2.title, 'Vocaloid Radio - 电台 - 30 分钟');
    });
  });
}
