import 'package:rose_ext/rose_ext.dart';

import 'media_station_plugin.dart';

/// 扩展包入口：宿主在加载字节码时调用此顶层函数创建扩展实例。
RosePlugin createPlugin() => MediaStationPlugin();
