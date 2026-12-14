import 'package:rose_ext/rose_ext.dart';

import '../model/media_item.dart';

/// 数据源统一抽象（网易云音乐、哔哩哔哩等均实现此接口）。
abstract class MediaSource {
  /// 数据源标识（见 [MediaSourceId]）。
  String get id;

  /// 搜索一批结果。[batch] 从 1 开始递增。
  Future<MediaSearchPage> search(
    String keyword, {
    required String kind,
    int batch = 1,
  });

  /// 展开歌单、专辑或多 P 视频的内部曲目列表。
  Future<MediaCollectionDetail> drillDown(MediaItem item);

  /// 将可点播条目解析为可发给 `host.media.request` 的 [MediaRequest]。
  Future<MediaRequest> resolve(
    MediaItem item, {
    bool announce = true,
  });
}
