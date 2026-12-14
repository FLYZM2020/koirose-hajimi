import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';
import '../model/favorite.dart';
import '../model/media_item.dart';

/// 收藏分类筛选常量（对应“收藏”页签的四个筛选片）。
abstract final class FavoriteFilterGroup {
  static const String all = 'all';
  static const String song = 'song';
  static const String collection = 'collection';
  static const String video = 'video';
}

/// 扩展私有文件 `favorites/<uid>.json` 收藏存储。
///
/// 规格见 07-media-station.md §5.7：
/// - 按当前登录用户 uid 分开存储，未登录/游客回落到 `unknown`。
/// - 删除写墓碑（`deletedAt`）而非物理删除；墓碑 30 天后自动清理。
/// - 写入合并防抖 500 毫秒；支持 `flush()` 立即落盘。
class FavoritesStore extends ChangeNotifier {
  FavoritesStore({
    required this.storage,
    required this.uidProvider,
    this.writeDebounce = const Duration(milliseconds: 500),
    int Function()? nowMsProvider,
    this.onLocalMutated,
  }) : _nowMsProvider =
            nowMsProvider ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const int tombstoneRetentionMs = 30 * 24 * 60 * 60 * 1000;

  final StorageHost storage;
  final String Function() uidProvider;
  final Duration writeDebounce;
  final int Function() _nowMsProvider;

  /// 本地发生增删变化时触发（供第 3 步云同步注册 5 秒上传防抖）。
  void Function()? onLocalMutated;

  final Map<String, Favorite> _records = <String, Favorite>{};
  String? _loadedUid;
  bool _loaded = false;
  bool _dirtyWrite = false;
  bool _disposed = false;
  Timer? _saveTimer;

  bool get isLoaded => _loaded;
  String get currentUid => _normalizeUid(uidProvider());
  String get storagePath => 'favorites/$currentUid.json';

  static String _normalizeUid(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'unknown';
    final safe = trimmed.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return safe.isEmpty ? 'unknown' : safe;
  }

  /// 当前 uid 的全部未删除收藏条数。
  int get activeCount {
    var count = 0;
    for (final fav in _records.values) {
      if (!fav.isDeleted) count++;
    }
    return count;
  }

  /// 当前 uid 的全部记录（含墓碑），按 `key` 升序排列（供云同步快照使用）。
  List<Favorite> get allRecords {
    final list = _records.values.toList();
    list.sort((Favorite a, Favorite b) => a.key.compareTo(b.key));
    return list;
  }

  /// 若尚未加载或当前登录 uid 已切换，重新加载对应的收藏文件。
  Future<void> ensureLoaded() async {
    final uid = currentUid;
    if (_loaded && _loadedUid == uid) return;
    await load();
  }

  /// 从扩展私有文件加载当前 uid 的收藏并清理过期墓碑。
  Future<void> load() async {
    final uid = currentUid;
    if (_dirtyWrite && _loadedUid != null && _loadedUid != uid) {
      await _writeForUid(_loadedUid!);
    }
    _cancelSaveTimer();
    _records.clear();
    _loadedUid = uid;

    try {
      final bytes = await storage.readFile('favorites/$uid.json');
      if (bytes != null && bytes.isNotEmpty) {
        final raw = utf8.decode(bytes);
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (var i = 0; i < decoded.length; i++) {
            final entry = decoded[i];
            if (entry is Map) {
              final map = <String, Object?>{};
              entry.forEach((Object? k, Object? v) {
                if (k != null) map[k.toString()] = v;
              });
              final fav = Favorite.fromJson(map);
              if (fav.key.isNotEmpty) {
                _records[fav.key] = fav;
              }
            }
          }
        }
      }
    } catch (_) {
      // 文件损坏或不可读时从空集合起步，避免阻塞界面。
    }

    if (_disposed) return;
    _loaded = true;
    final purged = purgeExpiredTombstones(notify: false);
    if (purged > 0) {
      _scheduleSave();
    }
    notifyListeners();
  }

  bool has(String key) {
    final rec = _records[key];
    return rec != null && !rec.isDeleted;
  }

  bool hasItem(MediaItem item) => has(Favorite.keyForItem(item));

  Favorite? getByKey(String key) {
    final rec = _records[key];
    if (rec == null || rec.isDeleted) return null;
    return rec;
  }

  Favorite? getRecord(String key) => _records[key];

  /// 添加或恢复收藏（不可收藏类型会抛出 [ArgumentError]）。
  Favorite add(MediaItem item) {
    if (!item.isFavoritable) {
      throw ArgumentError(
        MediaStationL10n.trf(
          '该类型不支持收藏：{source}/{kind}',
          <String, String>{
            'source': item.source,
            'kind': item.kind,
          },
        ),
      );
    }
    final now = _nowMsProvider();
    final fav = Favorite.fromMediaItem(item, nowMs: now);
    final existing = _records[fav.key];
    final next = existing != null && !existing.isDeleted
        ? fav.copyWith(createdAt: existing.createdAt, updatedAt: now, dirty: true)
        : fav;
    _records[next.key] = next;
    _loadedUid ??= currentUid;
    _loaded = true;
    _scheduleSave();
    notifyListeners();
    if (onLocalMutated != null) onLocalMutated!();
    return next;
  }

  /// 删除收藏：写入墓碑而非物理删除。返回是否实际变更。
  bool remove(String key) {
    final existing = _records[key];
    if (existing == null || existing.isDeleted) return false;
    final now = _nowMsProvider();
    _records[key] = existing.copyWith(
      deletedAt: now,
      updatedAt: now,
      dirty: true,
    );
    _loadedUid ??= currentUid;
    _scheduleSave();
    notifyListeners();
    if (onLocalMutated != null) onLocalMutated!();
    return true;
  }

  /// 切换收藏状态；返回切换后是否处于已收藏状态。
  bool toggle(MediaItem item) {
    final key = Favorite.keyForItem(item);
    if (has(key)) {
      remove(key);
      return false;
    }
    add(item);
    return true;
  }

  /// 清理超过 30 天的墓碑记录，返回清理条数。
  int purgeExpiredTombstones({int? nowMs, bool notify = true}) {
    final now = nowMs ?? _nowMsProvider();
    final expiredKeys = <String>[];
    _records.forEach((String key, Favorite fav) {
      if (fav.deletedAt != null && now - fav.deletedAt! > tombstoneRetentionMs) {
        expiredKeys.add(key);
      }
    });
    for (var i = 0; i < expiredKeys.length; i++) {
      _records.remove(expiredKeys[i]);
    }
    if (expiredKeys.isNotEmpty) {
      _scheduleSave();
      if (notify) notifyListeners();
    }
    return expiredKeys.length;
  }

  /// 按平台、类型/分组、关键词查询未删除的收藏，结果按 `createdAt` 降序。
  List<Favorite> query({
    String? platform,
    String? type,
    String? filterGroup,
    String? keyword,
  }) {
    final kw = (keyword ?? '').trim().toLowerCase();
    final out = <Favorite>[];
    for (final fav in _records.values) {
      if (fav.isDeleted) continue;
      if (platform != null && platform.isNotEmpty && fav.platform != platform) {
        continue;
      }
      if (type != null && type.isNotEmpty && fav.type != type) {
        continue;
      }
      if (filterGroup != null &&
          filterGroup.isNotEmpty &&
          filterGroup != FavoriteFilterGroup.all) {
        if (filterGroup == FavoriteFilterGroup.song &&
            fav.type != MediaItemKind.song) {
          continue;
        }
        if (filterGroup == FavoriteFilterGroup.collection &&
            fav.type != MediaItemKind.playlist &&
            fav.type != MediaItemKind.album) {
          continue;
        }
        if (filterGroup == FavoriteFilterGroup.video &&
            fav.type != MediaItemKind.video) {
          continue;
        }
      }
      if (kw.isNotEmpty) {
        final match = fav.title.toLowerCase().contains(kw) ||
            fav.subtitle.toLowerCase().contains(kw) ||
            fav.author.toLowerCase().contains(kw);
        if (!match) continue;
      }
      out.add(fav);
    }
    out.sort((Favorite a, Favorite b) {
      final cmp = b.createdAt.compareTo(a.createdAt);
      if (cmp != 0) return cmp;
      return a.key.compareTo(b.key);
    });
    return out;
  }

  /// 应用云同步合并后的全量记录（不触发 `onLocalMutated` 以免循环上传）。
  Future<void> applySyncedRecords(
    List<Favorite> merged, {
    required int syncedAt,
  }) async {
    _records.clear();
    for (var i = 0; i < merged.length; i++) {
      final rec = merged[i];
      _records[rec.key] = rec.copyWith(dirty: false, syncedAt: syncedAt);
    }
    _loadedUid ??= currentUid;
    _loaded = true;
    purgeExpiredTombstones(notify: false);
    _dirtyWrite = true;
    await flush();
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _cancelSaveTimer() {
    final Object? raw = _saveTimer;
    _saveTimer = null;
    if (raw is Timer) {
      raw.cancel();
    }
  }

  void _scheduleSave() {
    _dirtyWrite = true;
    _cancelSaveTimer();
    if (writeDebounce <= Duration.zero) {
      flush();
      return;
    }
    _saveTimer = Timer(writeDebounce, () {
      flush();
    });
  }

  /// 立即将当前待写入的变更落盘到 `favorites/<uid>.json`。
  Future<void> flush() async {
    _cancelSaveTimer();
    if (!_dirtyWrite) return;
    final uid = _loadedUid ?? currentUid;
    await _writeForUid(uid);
  }

  Future<void> _writeForUid(String uid) async {
    _dirtyWrite = false;
    final list = allRecords.map((Favorite f) => f.toJson()).toList();
    final encoded = utf8.encode(jsonEncode(list));
    await storage.writeFile('favorites/$uid.json', Uint8List.fromList(encoded));
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSaveTimer();
    super.dispose();
  }
}
