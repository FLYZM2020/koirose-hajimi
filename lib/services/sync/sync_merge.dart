import '../../l10n.dart';
import '../../model/favorite.dart';

/// 收藏云同步合并算法与快照编解码（严格对齐 07-media-station.md §5.10）。
abstract final class SyncMerge {
  /// 合并本地与云端记录（含墓碑），结果按 `key` 升序排列。
  ///
  /// 三条规则（时间戳取墓碑的 `deletedAt` 或记录的 `createdAt`，不取 `updatedAt`）：
  /// 1. 两个墓碑 → 较晚的（`deletedAt` 大者，相等时保留本地）。
  /// 2. 墓碑与记录 → 墓碑严格更新（`deletedAt > createdAt`）时墓碑赢，否则记录赢。
  /// 3. 两条记录 → `createdAt` 较早的赢（相等时保留本地）。
  static List<Favorite> merge(
    List<Favorite> local,
    List<Favorite> remote,
  ) {
    final localMap = <String, Favorite>{};
    for (var i = 0; i < local.length; i++) {
      localMap[local[i].key] = local[i];
    }
    final remoteMap = <String, Favorite>{};
    for (var i = 0; i < remote.length; i++) {
      remoteMap[remote[i].key] = remote[i];
    }

    final allKeys = <String>{};
    allKeys.addAll(localMap.keys);
    allKeys.addAll(remoteMap.keys);

    final sortedKeys = allKeys.toList()..sort();
    final merged = <Favorite>[];
    for (var i = 0; i < sortedKeys.length; i++) {
      final key = sortedKeys[i];
      final a = localMap[key];
      final b = remoteMap[key];
      if (a == null) {
        merged.add(b!);
      } else if (b == null) {
        merged.add(a);
      } else {
        merged.add(resolvePair(a, b));
      }
    }
    return merged;
  }

  /// 对同一 `key` 的两条记录执行三条合并规则。
  static Favorite resolvePair(Favorite local, Favorite remote) {
    final localTomb = local.deletedAt != null;
    final remoteTomb = remote.deletedAt != null;

    // 规则 1：两个墓碑 -> 较晚的
    if (localTomb && remoteTomb) {
      return remote.deletedAt! > local.deletedAt! ? remote : local;
    }

    // 规则 2：墓碑与记录 -> 墓碑严格更新时墓碑赢，否则记录赢
    if (localTomb && !remoteTomb) {
      return local.deletedAt! > remote.createdAt ? local : remote;
    }
    if (!localTomb && remoteTomb) {
      return remote.deletedAt! > local.createdAt ? remote : local;
    }

    // 规则 3：两条记录 -> createdAt 较早的赢
    return remote.createdAt < local.createdAt ? remote : local;
  }

  /// 统计未删除的活跃收藏条数。
  static int countActive(List<Favorite> records) {
    var count = 0;
    for (var i = 0; i < records.length; i++) {
      if (!records[i].isDeleted) count++;
    }
    return count;
  }

  /// 将记录列表编码为云端 v2 快照 JSON 对象（`items` 按 `key` 排序）。
  static Map<String, Object?> encodeSnapshot(
    List<Favorite> records, {
    required int updatedAt,
  }) {
    final sorted = List<Favorite>.from(records)
      ..sort((Favorite a, Favorite b) => a.key.compareTo(b.key));
    final items = <Map<String, Object?>>[];
    for (var i = 0; i < sorted.length; i++) {
      final rec = sorted[i];
      if (rec.isDeleted) {
        items.add(<String, Object?>{
          'key': rec.key,
          'record': null,
          'deletedAt': rec.deletedAt,
        });
      } else {
        items.add(<String, Object?>{
          'key': rec.key,
          'record': rec.toJson(),
          'deletedAt': null,
        });
      }
    }
    return <String, Object?>{
      'version': 2,
      'updatedAt': updatedAt,
      'items': items,
    };
  }

  /// 将解密后的快照 JSON 解析为 [Favorite] 列表（含墓碑）。
  static List<Favorite> decodeSnapshot(Map<String, Object?> snapshot) {
    final rawItems = snapshot['items'];
    if (rawItems is! List) {
      throw FormatException(MediaStationL10n.t('云端快照缺少 items 列表'));
    }
    final out = <Favorite>[];
    for (var i = 0; i < rawItems.length; i++) {
      final entry = rawItems[i];
      if (entry is! Map) continue;
      final key = (entry['key'] ?? '').toString();
      if (key.isEmpty) continue;
      final deletedAt = _asInt(entry['deletedAt']);
      final rawRecord = entry['record'];

      if (deletedAt != null || rawRecord == null) {
        final parts = key.split(':');
        final platform = parts.isNotEmpty ? parts[0] : '';
        final type = parts.length > 1 ? parts[1] : '';
        out.add(
          Favorite(
            key: key,
            platform: platform,
            type: type,
            title: '',
            createdAt: 0,
            updatedAt: deletedAt ?? 0,
            deletedAt: deletedAt ?? 0,
          ),
        );
      } else if (rawRecord is Map) {
        final map = <String, Object?>{};
        rawRecord.forEach((Object? k, Object? v) {
          if (k != null) map[k.toString()] = v;
        });
        if ((map['key'] ?? '').toString().isEmpty) {
          map['key'] = key;
        }
        out.add(Favorite.fromJson(map));
      }
    }
    out.sort((Favorite a, Favorite b) => a.key.compareTo(b.key));
    return out;
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}
