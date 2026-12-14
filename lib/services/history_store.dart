import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../model/history_entry.dart';

/// 点播历史存储（最多 50 条，按 `key` 去重并置顶，存于键值存储 `history`）。
class HistoryStore extends ChangeNotifier {
  HistoryStore({
    required this.storage,
    this.maxEntries = 50,
  });

  static const String storageKey = 'history';

  final StorageHost storage;
  final int maxEntries;

  List<HistoryEntry> _entries = <HistoryEntry>[];

  List<HistoryEntry> get entries => List<HistoryEntry>.unmodifiable(_entries);

  /// 从扩展私有存储恢复历史列表。
  void load() {
    final raw = storage.get(storageKey);
    final parsed = <HistoryEntry>[];
    if (raw is List) {
      for (var i = 0; i < raw.length; i++) {
        final item = HistoryEntry.fromJson(raw[i]);
        if (item != null) parsed.add(item);
      }
    }
    if (parsed.length > maxEntries) {
      _entries = parsed.sublist(0, maxEntries);
    } else {
      _entries = parsed;
    }
    notifyListeners();
  }

  /// 写入一条历史：相同 `key` 去重并移到最前，超出上限裁剪最旧条目。
  Future<void> record(HistoryEntry entry) async {
    final next = <HistoryEntry>[entry];
    for (var i = 0; i < _entries.length; i++) {
      if (_entries[i].key != entry.key) {
        next.add(_entries[i]);
      }
      if (next.length >= maxEntries) break;
    }
    _entries = next;
    notifyListeners();
    await _persist();
  }

  Future<void> clear() async {
    _entries = <HistoryEntry>[];
    notifyListeners();
    await storage.remove(storageKey);
  }

  Future<void> _persist() async {
    final serialized = <Map<String, Object?>>[];
    for (var i = 0; i < _entries.length; i++) {
      serialized.add(_entries[i].toJson());
    }
    await storage.set(storageKey, serialized);
  }
}
