import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';
import '../model/favorite.dart';
import '../model/history_entry.dart';
import '../model/media_item.dart';
import '../sources/bilibili/bilibili_source.dart';
import '../sources/netease/netease_source.dart';
import '../sources/qq/qq_source.dart';
import 'favorites_store.dart';
import 'history_store.dart';
import 'request_service.dart';

/// 收藏随机权重模式常量（见 §5.9）。
abstract final class ShuffleWeight {
  /// 每个勾选的条目等概率（先选条目，再在条目内选曲）。
  static const String entry = 'entry';

  /// 所有勾选曲目等概率。
  static const String song = 'song';
}

/// 随机范围中的单个勾选条目。
class ShuffleSelectedItem {
  const ShuffleSelectedItem({
    required this.key,
    this.tracks,
  });

  final String key;

  /// 若非空，表示该歌单/专辑只随机这些曲目 ID；为 `null` 或空表示全部曲目。
  final List<String>? tracks;

  Map<String, Object?> toJson() {
    final map = <String, Object?>{'key': key};
    if (tracks != null && tracks!.isNotEmpty) {
      map['tracks'] = List<String>.from(tracks!);
    }
    return map;
  }

  static ShuffleSelectedItem fromJson(Map<String, Object?> json) {
    final rawTracks = json['tracks'];
    List<String>? tracks;
    if (rawTracks is List) {
      final parsed = <String>[];
      for (var i = 0; i < rawTracks.length; i++) {
        final s = rawTracks[i]?.toString() ?? '';
        if (s.isNotEmpty) parsed.add(s);
      }
      if (parsed.isNotEmpty) tracks = parsed;
    }
    return ShuffleSelectedItem(
      key: (json['key'] ?? '').toString(),
      tracks: tracks,
    );
  }
}

/// 持久化在 `shuffle.selection.<uid>` 中的随机范围配置。
class ShuffleSelection {
  const ShuffleSelection({
    this.weight = ShuffleWeight.entry,
    this.items = const <ShuffleSelectedItem>[],
  });

  final String weight;
  final List<ShuffleSelectedItem> items;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'weight': weight == ShuffleWeight.song
          ? ShuffleWeight.song
          : ShuffleWeight.entry,
      'items': items.map((ShuffleSelectedItem e) => e.toJson()).toList(),
    };
  }

  static ShuffleSelection fromJson(Map<String, Object?> json) {
    final rawWeight = (json['weight'] ?? ShuffleWeight.entry).toString();
    final weight = rawWeight == ShuffleWeight.song
        ? ShuffleWeight.song
        : ShuffleWeight.entry;
    final rawItems = json['items'];
    final items = <ShuffleSelectedItem>[];
    if (rawItems is List) {
      for (var i = 0; i < rawItems.length; i++) {
        final entry = rawItems[i];
        if (entry is Map) {
          final map = <String, Object?>{};
          entry.forEach((Object? k, Object? v) {
            if (k != null) map[k.toString()] = v;
          });
          final parsed = ShuffleSelectedItem.fromJson(map);
          if (parsed.key.isNotEmpty) items.add(parsed);
        }
      }
    }
    return ShuffleSelection(weight: weight, items: items);
  }
}

class _PreparedTrack {
  const _PreparedTrack({
    required this.item,
    required this.request,
  });

  final MediaItem item;
  final MediaRequest request;
}

/// 收藏随机控制器（07-media-station.md §5.9）。
///
/// - 支持 `entry`（条目等权）与 `song`（曲目等权）两种权重。
/// - 剩余 <= 20 秒提前解析下一首，剩余 <= 5 秒无卡片发出；房间空闲时立即发出。
/// - 他人点播时待机、主动切歌 8 秒内换下一首、切换房间/断线关闭、连续 5 次失败停止。
class ShuffleController extends ChangeNotifier {
  ShuffleController({
    required this.host,
    required this.favoritesStore,
    required this.netease,
    required this.bilibili,
    this.qq,
    required this.requestService,
    required this.historyStore,
    this.settings,
    Random? random,
    DateTime Function()? clock,
    this.onEnabled,
    this.onStateChanged,
  })  : _random = random ?? Random(),
        _clock = clock ?? DateTime.now;

  static const double prepareThresholdSec = 20.0;
  static const double sendThresholdSec = 5.0;
  static const int maxConsecutiveFailures = 5;
  static const Duration cutWindow = Duration(seconds: 8);
  static const Duration sendCooldown = Duration(seconds: 6);

  final RoseHost host;
  final FavoritesStore favoritesStore;
  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;
  final RequestService requestService;
  final HistoryStore historyStore;
  final RoseSettings? settings;
  final Random _random;
  final DateTime Function() _clock;
  void Function()? onEnabled;
  void Function(bool enabled)? onStateChanged;

  ShuffleSelection _selection = const ShuffleSelection();
  final Map<String, List<MediaItem>> _collectionTracksCache =
      <String, List<MediaItem>>{};

  bool _enabled = false;
  bool _standby = false;
  bool _busy = false;
  bool _disposed = false;
  int _consecutiveFailures = 0;
  String? _roomId;
  DateTime? _cutAt;
  DateTime? _lastSentAt;
  String? _lastPlayedUrl;
  _PreparedTrack? _prepared;

  bool get enabled => _enabled;
  bool get isStandby => _standby;
  bool get hasPreparedNext => _prepared != null;
  int get consecutiveFailures => _consecutiveFailures;
  ShuffleSelection get selection => _selection;

  String get selectionStorageKey =>
      'shuffle.selection.${favoritesStore.currentUid}';

  /// 从私有存储恢复当前用户的随机范围，并刷新设置页副标题。
  void loadSelection() {
    final raw = host.storage.get<Object?>(selectionStorageKey);
    if (raw is Map) {
      final map = <String, Object?>{};
      raw.forEach((Object? k, Object? v) {
        if (k != null) map[k.toString()] = v;
      });
      _selection = ShuffleSelection.fromJson(map);
    } else {
      _selection = const ShuffleSelection();
    }
    syncRangeDescription();
  }

  /// 保存随机范围配置并刷新设置页副标题。
  Future<void> saveSelection(ShuffleSelection next) async {
    _selection = next;
    _prepared = null;
    await host.storage.set(selectionStorageKey, next.toJson());
    syncRangeDescription();
    _notify();
  }

  /// 估算当前范围内可随机的曲目总数，并更新设置页 `shuffleRange` 副标题。
  int estimateSelectableCount() {
    final active = favoritesStore.query();
    if (active.isEmpty) return 0;

    final byKey = <String, Favorite>{};
    for (var i = 0; i < active.length; i++) {
      byKey[active[i].key] = active[i];
    }

    final useAll = _selection.items.isEmpty;
    var count = 0;
    if (useAll) {
      for (var i = 0; i < active.length; i++) {
        count += _estimateEntryCount(active[i], null);
      }
    } else {
      for (var i = 0; i < _selection.items.length; i++) {
        final sel = _selection.items[i];
        final fav = byKey[sel.key];
        if (fav == null) continue;
        count += _estimateEntryCount(fav, sel.tracks);
      }
    }
    return count;
  }

  int _estimateEntryCount(Favorite fav, List<String>? explicitTracks) {
    if (explicitTracks != null && explicitTracks.isNotEmpty) {
      return explicitTracks.length;
    }
    final cached = _collectionTracksCache[fav.key];
    if (cached != null) return cached.length;
    if (fav.type == MediaItemKind.playlist || fav.type == MediaItemKind.album) {
      final parsed = int.tryParse((fav.trackCount ?? '').trim());
      if (parsed != null && parsed > 0) return parsed;
    }
    return 1;
  }

  void syncRangeDescription() {
    if (settings == null) return;
    final count = estimateSelectableCount();
    settings!.describe(
      'shuffleRange',
      subtitle: MediaStationL10n.trf(
        '共 {count} 首可随机',
        <String, String>{'count': '$count'},
      ),
      buttonLabel: MediaStationL10n.t('选择'),
    );
  }

  /// 写入已展开的集合曲目缓存（供随机范围对话框或测试复用）。
  void cacheCollectionTracks(String favKey, List<MediaItem> tracks) {
    _collectionTracksCache[favKey] = tracks
        .where((MediaItem t) => !t.noCopyright)
        .toList();
    syncRangeDescription();
  }

  /// 开启或关闭收藏随机。
  Future<void> setEnabled(
    bool value, {
    bool syncSetting = true,
    bool showToast = true,
    String? disableReasonToast,
  }) async {
    if (_enabled == value) return;
    _enabled = value;
    _standby = false;
    _cutAt = null;
    _lastSentAt = null;
    _lastPlayedUrl = null;
    _prepared = null;
    _consecutiveFailures = 0;

    if (value) {
      _roomId = _safeRoomId();
      if (onEnabled != null) onEnabled!();
      if (showToast) {
        host.ui.toast(MediaStationL10n.t('已开启收藏随机'));
      }
    } else {
      _roomId = null;
      if (disableReasonToast != null && disableReasonToast.isNotEmpty) {
        host.ui.toast(disableReasonToast);
      } else if (showToast) {
        host.ui.toast(MediaStationL10n.t('已关闭收藏随机'));
      }
    }

    if (syncSetting && settings != null) {
      try {
        await settings!.set('shuffle', value);
      } catch (_) {}
    }

    if (onStateChanged != null) onStateChanged!(value);
    _notify();
  }

  /// 记录用户主动切歌，8 秒窗口内立即切到下一首随机曲目。
  void notifySelfCut() {
    if (!_enabled) return;
    _cutAt = _clock();
    _lastSentAt = null;
  }

  Future<void> handleRoomEntered(String? newRoomId) async {
    if (!_enabled) return;
    final next = (newRoomId ?? '').trim();
    if (_roomId == null || _roomId!.isEmpty) {
      _roomId = next;
      return;
    }
    if (next.isNotEmpty && next != _roomId) {
      await setEnabled(
        false,
        syncSetting: true,
        showToast: false,
        disableReasonToast: MediaStationL10n.t('已切换房间，收藏随机已关闭'),
      );
    }
  }

  Future<void> handleConnectionPhase(String phase) async {
    if (!_enabled) return;
    if (_isDisconnectedPhase(phase)) {
      await setEnabled(
        false,
        syncSetting: true,
        showToast: false,
        disableReasonToast: MediaStationL10n.t('连接已断开，收藏随机已关闭'),
      );
    }
  }

  /// 从当前有效随机范围内按 `entry` 或 `song` 权重抽取一首可点播条目。
  Future<MediaItem?> pickNextItem() async {
    final active = favoritesStore.query();
    if (active.isEmpty) return null;

    final byKey = <String, Favorite>{};
    for (var i = 0; i < active.length; i++) {
      byKey[active[i].key] = active[i];
    }

    final entries = <ShuffleSelectedItem>[];
    if (_selection.items.isEmpty) {
      for (var i = 0; i < active.length; i++) {
        entries.add(ShuffleSelectedItem(key: active[i].key));
      }
    } else {
      for (var i = 0; i < _selection.items.length; i++) {
        final sel = _selection.items[i];
        if (byKey.containsKey(sel.key)) {
          entries.add(sel);
        }
      }
    }
    if (entries.isEmpty) return null;

    if (_selection.weight == ShuffleWeight.song) {
      final allTracks = <MediaItem>[];
      for (var i = 0; i < entries.length; i++) {
        final sel = entries[i];
        final fav = byKey[sel.key]!;
        final tracks = await _expandTracksForFavorite(fav, sel.tracks);
        allTracks.addAll(tracks);
      }
      if (allTracks.isEmpty) return null;
      return allTracks[_random.nextInt(allTracks.length)];
    }

    // entry 权重：先等概率选一个条目，再在条目内等概率选曲
    final chosenEntry = entries[_random.nextInt(entries.length)];
    final fav = byKey[chosenEntry.key]!;
    final tracks = await _expandTracksForFavorite(fav, chosenEntry.tracks);
    if (tracks.isEmpty) return null;
    return tracks[_random.nextInt(tracks.length)];
  }

  Future<List<MediaItem>> _expandTracksForFavorite(
    Favorite fav,
    List<String>? explicitTrackIds,
  ) async {
    final item = fav.toMediaItem();
    final isCollection = fav.type == MediaItemKind.playlist ||
        fav.type == MediaItemKind.album ||
        item.isCollection;
    if (!isCollection) {
      return item.noCopyright ? const <MediaItem>[] : <MediaItem>[item];
    }

    var tracks = _collectionTracksCache[fav.key];
    if (tracks == null) {
      final detail = fav.platform == MediaSourceId.bilibili
          ? await bilibili.drillDown(item)
          : (fav.platform == MediaSourceId.qq && qq != null
              ? await qq!.drillDown(item)
              : await netease.drillDown(item));
      tracks = detail.tracks.where((MediaItem t) => !t.noCopyright).toList();
      _collectionTracksCache[fav.key] = tracks;
      syncRangeDescription();
    }

    if (explicitTrackIds == null || explicitTrackIds.isEmpty) {
      return tracks;
    }
    final allowed = explicitTrackIds.toSet();
    final filtered = <MediaItem>[];
    for (var i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      if (allowed.contains(t.mediaId) ||
          allowed.contains(RequestService.trackKeyFor(t))) {
        filtered.add(t);
      }
    }
    return filtered;
  }

  /// 每秒驱动一次的随机续播状态机。
  Future<void> tick() async {
    if (!_enabled || _busy || _disposed) return;

    final phase = _safeConnectionPhase();
    if (_isDisconnectedPhase(phase)) {
      await handleConnectionPhase(phase);
      return;
    }
    final currentRoomId = _safeRoomId();
    if (currentRoomId != null && currentRoomId.isNotEmpty) {
      if (_roomId == null || _roomId!.isEmpty) {
        _roomId = currentRoomId;
      } else if (currentRoomId != _roomId) {
        await handleRoomEntered(currentRoomId);
        return;
      }
    }

    final now = _clock();
    final current = _safeCurrentMedia();

    // 他人点播 -> 待机
    if (current != null && !current.requesterIsSelf) {
      if (!_standby) {
        _standby = true;
        host.ui.toast(MediaStationL10n.t('当前曲目由他人点播，暂不自动续播'));
        _notify();
      }
      return;
    }

    if (_standby) {
      _standby = false;
      _notify();
    }

    // 主动切歌 8 秒窗口 -> 立即换下一首
    if (_cutAt != null) {
      if (now.difference(_cutAt!) > cutWindow) {
        _cutAt = null;
      } else {
        final cutEffectVisible = current == null ||
            (_lastPlayedUrl != null && current.url != _lastPlayedUrl) ||
            current.positionSec < 1.0;
        if (cutEffectVisible) {
          _cutAt = null;
          await _sendNextNow(now);
          return;
        }
      }
    }

    // 房间空闲 -> 立即发出下一首
    if (current == null) {
      if (_lastSentAt != null && now.difference(_lastSentAt!) < sendCooldown) {
        return;
      }
      await _sendNextNow(now);
      return;
    }

    if (current.durationSec <= 0) return;

    _lastPlayedUrl = current.url;
    final remaining = current.durationSec - current.positionSec;

    // 剩余 <= 20 秒提前准备下一首
    if (remaining <= prepareThresholdSec && _prepared == null) {
      await _prepareNext();
      if (!_enabled) return;
    }

    // 剩余 <= 5 秒发出下一首
    if (remaining <= sendThresholdSec) {
      if (_lastSentAt != null && now.difference(_lastSentAt!) < sendCooldown) {
        return;
      }
      await _sendNextNow(now);
    }
  }

  Future<bool> _prepareNext() async {
    _busy = true;
    try {
      final nextItem = await pickNextItem();
      if (nextItem == null) {
        await _recordFailure();
        return false;
      }
      final req = await _resolveItem(nextItem);
      _prepared = _PreparedTrack(item: nextItem, request: req);
      return true;
    } catch (_) {
      await _recordFailure();
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<void> _sendNextNow(DateTime now) async {
    if (_prepared == null) {
      final ok = await _prepareNext();
      if (!ok || _prepared == null || !_enabled) return;
    }
    final ready = _prepared!;
    _prepared = null;
    _busy = true;
    try {
      await host.media.request(ready.request);
      _consecutiveFailures = 0;
      _lastSentAt = now;
      requestService.rememberSelfRequest(ready.request);
      await historyStore.record(
        HistoryEntry(
          key: RequestService.trackKeyFor(ready.item),
          source: ready.item.source,
          kind: ready.item.kind,
          mediaId: ready.item.mediaId,
          title: ready.request.title,
          artist: ready.request.artist,
          cover: ready.request.coverUrl,
          link: ready.request.originUrl ?? ready.item.websiteUrl,
          duration: ready.request.durationSec.round(),
          at: now.millisecondsSinceEpoch,
        ),
      );
    } catch (_) {
      await _recordFailure();
    } finally {
      _busy = false;
    }
  }

  Future<void> _recordFailure() async {
    _consecutiveFailures++;
    if (_consecutiveFailures >= maxConsecutiveFailures) {
      _prepared = null;
      await setEnabled(
        false,
        syncSetting: true,
        showToast: false,
        disableReasonToast: MediaStationL10n.t('连续 5 首无法播放，已停止随机'),
      );
    }
  }

  Future<MediaRequest> _resolveItem(MediaItem item) async {
    if (item.source == MediaSourceId.netease) {
      return await netease.resolve(item, announce: false);
    }
    if (item.source == MediaSourceId.bilibili) {
      return await bilibili.resolve(item, announce: false);
    }
    if (item.source == MediaSourceId.qq && qq != null) {
      return await qq!.resolve(item, announce: false);
    }
    throw StateError(
      MediaStationL10n.trf(
        '不支持随机播放的来源：{source}',
        <String, String>{'source': item.source},
      ),
    );
  }

  static bool _isDisconnectedPhase(String phase) {
    final p = phase.trim().toLowerCase();
    return p == 'disconnected' || p == 'offline' || p == 'closed' || p == 'error';
  }

  String? _safeRoomId() {
    try {
      return host.room.current?.id;
    } catch (_) {
      return null;
    }
  }

  String _safeConnectionPhase() {
    try {
      return host.room.connectionPhase;
    } catch (_) {
      return 'connected';
    }
  }

  RoseMedia? _safeCurrentMedia() {
    try {
      return host.media.current;
    } catch (_) {
      return null;
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
