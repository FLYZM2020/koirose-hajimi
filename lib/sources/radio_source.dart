import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/media_item.dart';
import '../services/request_service.dart';

/// 预置网络电台流定义（见 07-media-station.md §4.3）。
class RadioStation {
  const RadioStation({
    required this.id,
    required this.name,
    required this.streamUrl,
    required this.coverUrl,
  });

  final String id;
  final String name;
  final String streamUrl;
  final String coverUrl;
}

/// 网络电台数据源：内置 Listen.moe 与 Vocaloid Radio 两个固定流（07-media-station.md §4.3）。
class RadioSource {
  RadioSource({
    int Function()? durationSecProvider,
  }) : _durationSecProvider = durationSecProvider;

  static const RadioStation listenMoe = RadioStation(
    id: 'listen_moe',
    name: 'Listen.moe',
    streamUrl: 'https://listen.moe/stream?format=mp3&ext=.mp3',
    coverUrl: 'http://r.iirose.com/i/26/3/4/4/5306-B0.png',
  );

  static const RadioStation vocaloidRadio = RadioStation(
    id: 'vocaloid_radio',
    name: 'Vocaloid Radio',
    streamUrl: 'https://vocaloid.radioca.st/stream?format=mp3&ext=.mp3',
    coverUrl: 'http://r.iirose.com/i/26/3/6/5/2829-MQ.png',
  );

  static const List<RadioStation> stations = <RadioStation>[
    listenMoe,
    vocaloidRadio,
  ];

  final int Function()? _durationSecProvider;

  int get durationSec {
    final raw = _durationSecProvider != null ? _durationSecProvider() : 43200;
    return raw > 0 ? raw : 43200;
  }

  /// 生成用于历史记录与点播状态跟踪的统一 [MediaItem]（电台不可收藏）。
  MediaItem buildItem(RadioStation station) {
    final sec = durationSec;
    return MediaItem(
      source: MediaSourceId.radio,
      kind: MediaItemKind.radio,
      mediaId: station.id,
      title: buildTitle(station.name, sec),
      author: station.name,
      coverUrl: station.coverUrl,
      websiteUrl: station.streamUrl,
      durationSec: sec,
      isVideo: false,
      directUrl: station.streamUrl,
    );
  }

  /// 组装电台点播请求：音乐、`MediaPlatform.music`、码率 320、无歌词。
  MediaRequest buildRequest(
    RadioStation station, {
    bool announce = true,
  }) {
    final sec = durationSec;
    return MediaRequest(
      url: station.streamUrl,
      title: buildTitle(station.name, sec),
      artist: station.name,
      coverUrl: station.coverUrl,
      durationSec: sec.toDouble(),
      originUrl: station.streamUrl,
      platform: MediaPlatform.music,
      isVideo: false,
      lyrics: '',
      bitRate: 320,
      announce: announce,
    );
  }

  /// 格式化标题：`<名称> - 电台 - <分钟数> 分钟`。
  static String buildTitle(String stationName, int durationSec) {
    final minutes = (durationSec / 60).round();
    return MediaStationL10n.trf(
      '{name} - 电台 - {minutes} 分钟',
      <String, String>{
        'name': stationName,
        'minutes': '$minutes',
      },
    );
  }
}

/// 网络电台选择对话框（由设置页“选择电台”按钮通过 `host.ui.showModal` 打开）。
class RadioPickerDialog extends StatelessWidget {
  const RadioPickerDialog({
    super.key,
    required this.radioSource,
    required this.requestService,
  });

  final RadioSource radioSource;
  final RequestService requestService;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MediaStationL10n.notifier,
      builder: (BuildContext context, Widget? _) {
        final colors = RoseTheme.colorsOf(context);
        final minutes = (radioSource.durationSec / 60).round();

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (var i = 0; i < RadioSource.stations.length; i++) ...<Widget>[
                      if (i > 0) Divider(height: 1, color: colors.outlineVariant),
                      _RadioStationTile(
                        station: RadioSource.stations[i],
                        durationMinutes: minutes,
                        onTap: () async {
                          final st = RadioSource.stations[i];
                          final item = radioSource.buildItem(st);
                          final req = radioSource.buildRequest(st);
                          Navigator.of(context).pop();
                          await requestService.requestItem(
                            item,
                            prebuiltRequest: req,
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _RadioStationTile extends StatelessWidget {
  const _RadioStationTile({
    required this.station,
    required this.durationMinutes,
    required this.onTap,
  });

  final RadioStation station;
  final int durationMinutes;
  final void Function() onTap;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: RoseCachedImage(
                url: station.coverUrl,
                width: 40,
                height: 40,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    station.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    MediaStationL10n.trf(
                      '电台 · {minutes} 分钟 · 320 kbps',
                      <String, String>{'minutes': '$durationMinutes'},
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Tooltip(
              message: MediaStationL10n.trf(
                '点播{title}',
                <String, String>{'title': station.name},
              ),
              child: Icon(
                RoseIcons.playArrow,
                size: 20,
                color: colors.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
