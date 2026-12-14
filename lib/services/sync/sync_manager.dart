import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../../l10n.dart';
import '../../model/favorite.dart';
import '../favorites_store.dart';
import 'sync_client.dart';
import 'sync_crypto.dart';
import 'sync_merge.dart';

/// 开启同步时的合并预览结果。
class SyncEnablePreview {
  const SyncEnablePreview({
    required this.uid,
    required this.hasRemote,
    required this.remoteCount,
    required this.localCount,
    required this.mergedCount,
    required this.mergedRecords,
    required this.keyMaterial,
    required this.needsReencryptToV2,
    this.remoteRev,
  });

  final String uid;
  final bool hasRemote;
  final int remoteCount;
  final int localCount;
  final int mergedCount;
  final List<Favorite> mergedRecords;
  final SyncKeyMaterial keyMaterial;
  final bool needsReencryptToV2;
  final String? remoteRev;

  String get previewText => MediaStationL10n.trf(
        '合并预览：云端 {remote} / 本地 {local} / 合并后 {merged}',
        <String, String>{
          'remote': '$remoteCount',
          'local': '$localCount',
          'merged': '$mergedCount',
        },
      );
}

/// 收藏云同步管理器（07-media-station.md §5.10）。
///
/// - 口令不保存；派生 DEK、salt、iter、wrapped 存在私有存储 `sync.key.<uid>`。
/// - 本地收藏变化后 5 秒防抖上传；打开对话框时拉取（60 秒节流）；打开期间每 5 分钟拉取。
/// - PUT 409 冲突时拉取合并重试一次，再冲突则提示并停止。
class SyncManager extends ChangeNotifier {
  SyncManager({
    required this.storage,
    required this.ui,
    required this.favoritesStore,
    required this.client,
    required this.crypto,
    this.settings,
    this.uploadDebounce = const Duration(seconds: 5),
    this.openPullThrottle = const Duration(seconds: 60),
    this.periodicPullInterval = const Duration(minutes: 5),
    this.kdfIterations = SyncCrypto.defaultIterations,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const String writerStorageKey = 'sync.writer';

  final StorageHost storage;
  final UiHost ui;
  final FavoritesStore favoritesStore;
  final SyncClient client;
  final SyncCrypto crypto;
  final RoseSettings? settings;
  final Duration uploadDebounce;
  final Duration openPullThrottle;
  final Duration periodicPullInterval;
  final int kdfIterations;
  final DateTime Function() _clock;

  bool _enabled = false;
  bool _syncing = false;
  bool _disposed = false;
  String? _rev;
  int? _lastSyncAtMs;
  DateTime? _lastPullAt;
  String? _writer;
  SyncKeyMaterial? _cachedKey;
  Timer? _uploadTimer;
  Timer? _periodicTimer;

  bool get enabled => _enabled;
  bool get syncing => _syncing;
  String? get rev => _rev;
  int? get lastSyncAtMs => _lastSyncAtMs;
  bool get hasLocalKey => _cachedKey != null;

  String get currentUid => favoritesStore.currentUid;
  String _keyStorageKey(String uid) => 'sync.key.$uid';
  String _metaStorageKey(String uid) => 'sync.meta.$uid';

  /// 从私有存储恢复当前 uid 的同步状态与本机密钥缓存。
  void load() {
    final uid = currentUid;
    final rawWriter = storage.get<Object?>(writerStorageKey)?.toString() ?? '';
    if (SyncCrypto.writerRegex.hasMatch(rawWriter)) {
      _writer = rawWriter;
    }

    _cachedKey = _readKeyMaterial(uid);
    final rawMeta = storage.get<Object?>(_metaStorageKey(uid));
    if (rawMeta is Map) {
      _enabled = rawMeta['enabled'] == true && _cachedKey != null;
      _rev = rawMeta['rev']?.toString();
      final last = rawMeta['lastSyncAt'];
      if (last is int) _lastSyncAtMs = last;
      if (last is num) _lastSyncAtMs = last.toInt();
    } else {
      _enabled = false;
      _rev = null;
      _lastSyncAtMs = null;
    }

    syncSettingsDescription();
  }

  /// 开启同步第 1 步：用口令拉取云端并试合并，产出预览（绝不修改云端或本地数据）。
  Future<SyncEnablePreview> previewEnable(String passphrase) async {
    if (passphrase.isEmpty) {
      throw FormatException(MediaStationL10n.t('请输入同步口令'));
    }
    await favoritesStore.ensureLoaded();
    final uid = currentUid;
    final localRecords = favoritesStore.allRecords;
    final localActive = SyncMerge.countActive(localRecords);

    final fetched = await client.fetch(uid);
    if (fetched.envelope == null) {
      final freshKey = await crypto.createKeyMaterial(
        uid: uid,
        passphrase: passphrase,
        iterations: kdfIterations,
      );
      return SyncEnablePreview(
        uid: uid,
        hasRemote: false,
        remoteCount: 0,
        localCount: localActive,
        mergedCount: localActive,
        mergedRecords: localRecords,
        keyMaterial: freshKey,
        needsReencryptToV2: false,
        remoteRev: fetched.rev,
      );
    }

    final decrypted = await crypto.decryptWithPassphrase(
      uid: uid,
      envelope: fetched.envelope!,
      passphrase: passphrase,
      nowMs: _clock().millisecondsSinceEpoch,
    );
    final merged = SyncMerge.merge(localRecords, decrypted.records);
    return SyncEnablePreview(
      uid: uid,
      hasRemote: true,
      remoteCount: SyncMerge.countActive(decrypted.records),
      localCount: localActive,
      mergedCount: SyncMerge.countActive(merged),
      mergedRecords: merged,
      keyMaterial: decrypted.keyMaterial,
      needsReencryptToV2: decrypted.needsReencryptToV2,
      remoteRev: fetched.rev,
    );
  }

  /// 开启同步第 2 步：应用合并结果、上传 v2 快照并缓存本机 DEK（不保存口令）。
  Future<bool> confirmEnable(SyncEnablePreview preview) async {
    final uid = preview.uid;
    final writer = await _ensureWriter();
    final nowMs = _clock().millisecondsSinceEpoch;

    _cachedKey = preview.keyMaterial;
    _rev = preview.remoteRev;

    final uploaded = await _uploadWithSingleConflictRetry(
      uid: uid,
      records: preview.mergedRecords,
      keyMaterial: preview.keyMaterial,
      writer: writer,
      nowMs: nowMs,
    );
    if (!uploaded) return false;

    await storage.set(_keyStorageKey(uid), preview.keyMaterial.toJson());
    _enabled = true;
    _lastSyncAtMs = _clock().millisecondsSinceEpoch;
    _lastPullAt = _clock();
    await _persistMeta(uid);
    syncSettingsDescription();
    _notify();
    ui.toast(MediaStationL10n.t('已开启云端同步'));
    return true;
  }

  void _cancelUploadTimer() {
    final Object? raw = _uploadTimer;
    _uploadTimer = null;
    if (raw is Timer) {
      raw.cancel();
    }
  }

  void _cancelPeriodicTimer() {
    final Object? raw = _periodicTimer;
    _periodicTimer = null;
    if (raw is Timer) {
      raw.cancel();
    }
  }

  /// 本地收藏变化时触发 5 秒防抖上传。
  void scheduleUploadOnLocalChange() {
    if (!_enabled || _disposed) return;
    _cancelUploadTimer();
    if (uploadDebounce <= Duration.zero) {
      syncNow(silent: true, forceUpload: true);
      return;
    }
    _uploadTimer = Timer(uploadDebounce, () {
      syncNow(silent: true, forceUpload: true);
    });
  }

  /// 对话框打开时拉取（距上次不足 60 秒跳过）并启动 5 分钟定时拉取。
  void onDialogOpened() {
    if (!_enabled || _disposed) return;
    final now = _clock();
    final shouldPull = _lastPullAt == null ||
        now.difference(_lastPullAt!) >= openPullThrottle;
    if (shouldPull) {
      syncNow(silent: true);
    }
    _cancelPeriodicTimer();
    if (periodicPullInterval > Duration.zero) {
      _periodicTimer = Timer.periodic(periodicPullInterval, (Timer _) {
        if (_enabled && !_disposed) {
          syncNow(silent: true);
        }
      });
    }
  }

  /// 对话框关闭时停止 5 分钟定时拉取。
  void onDialogClosed() {
    _cancelPeriodicTimer();
  }

  /// 立即执行一次拉取、合并与（需要时）上传。
  Future<bool> syncNow({
    bool silent = false,
    bool forceUpload = false,
  }) async {
    if (!_enabled || _syncing || _disposed) return false;
    final key = _cachedKey ?? _readKeyMaterial(currentUid);
    if (key == null) {
      if (!silent) {
        ui.toast(MediaStationL10n.t('缺少本机同步密钥，请重新开启云端同步'));
      }
      return false;
    }
    _cachedKey = key;

    _syncing = true;
    _notify();
    try {
      await favoritesStore.ensureLoaded();
      final uid = currentUid;
      final writer = await _ensureWriter();
      final nowMs = _clock().millisecondsSinceEpoch;
      final localRecords = favoritesStore.allRecords;
      final hasLocalDirty = forceUpload || _hasDirtyRecords(localRecords);

      final fetched = await client.fetch(uid, ifNoneMatch: _rev);
      _lastPullAt = _clock();

      List<Favorite> merged = localRecords;
      var needUpload = hasLocalDirty;

      if (!fetched.notModified) {
        _rev = fetched.rev ?? _rev;
        if (fetched.envelope == null) {
          needUpload = localRecords.isNotEmpty || hasLocalDirty;
        } else {
          final decrypted = await crypto.decryptWithKeyMaterial(
            uid: uid,
            envelope: fetched.envelope!,
            keyMaterial: key,
            nowMs: nowMs,
          );
          merged = SyncMerge.merge(localRecords, decrypted.records);
          await favoritesStore.applySyncedRecords(merged, syncedAt: nowMs);
          if (decrypted.needsReencryptToV2 ||
              !_sameRecordList(merged, decrypted.records)) {
            needUpload = true;
          }
        }
      }

      if (needUpload) {
        final ok = await _uploadWithSingleConflictRetry(
          uid: uid,
          records: merged,
          keyMaterial: key,
          writer: writer,
          nowMs: nowMs,
        );
        if (!ok) return false;
      }

      _lastSyncAtMs = _clock().millisecondsSinceEpoch;
      await _persistMeta(uid);
      syncSettingsDescription();
      if (!silent) {
        ui.toast(MediaStationL10n.t('云端同步完成'));
      }
      return true;
    } catch (e) {
      if (!silent) {
        ui.toast(e.toString());
      }
      return false;
    } finally {
      _syncing = false;
      _notify();
    }
  }

  /// 上传快照并在遇到 HTTP 409 冲突时拉取、合并、再试一次。
  Future<bool> _uploadWithSingleConflictRetry({
    required String uid,
    required List<Favorite> records,
    required SyncKeyMaterial keyMaterial,
    required String writer,
    required int nowMs,
  }) async {
    var currentRecords = records;
    var stamp = nowMs;

    for (var attempt = 0; attempt < 2; attempt++) {
      final envelope = await crypto.encryptEnvelope(
        uid: uid,
        records: currentRecords,
        keyMaterial: keyMaterial,
        writer: writer,
        updatedAt: stamp,
      );
      try {
        final putRes = await client.upload(uid, envelope);
        _rev = putRes.rev ?? _rev;
        await favoritesStore.applySyncedRecords(currentRecords, syncedAt: stamp);
        return true;
      } catch (e) {
        if (e is SyncConflictException) {
          if (attempt == 1) {
            ui.toast(MediaStationL10n.t('云端快照更新过于频繁，本次同步未完成，请稍后再试'));
            return false;
          }
          // 首次 409：重新拉取云端、合并、更新时间戳并重试一次
          final fetched = await client.fetch(uid);
          _rev = fetched.rev ?? _rev;
          if (fetched.envelope != null) {
            final decrypted = await crypto.decryptWithKeyMaterial(
              uid: uid,
              envelope: fetched.envelope!,
              keyMaterial: keyMaterial,
              nowMs: _clock().millisecondsSinceEpoch,
            );
            currentRecords = SyncMerge.merge(currentRecords, decrypted.records);
          }
          final remoteUpdated = e.remoteUpdatedAt ?? 0;
          final nextNow = _clock().millisecondsSinceEpoch;
          stamp = nextNow > remoteUpdated ? nextNow : remoteUpdated + 1;
          continue;
        }
        rethrow;
      }
    }
    return false;
  }

  /// 关闭云同步（保留本机收藏，停止自动上传与拉取）。
  Future<void> disableSync() async {
    _cancelUploadTimer();
    _cancelPeriodicTimer();
    _enabled = false;
    await _persistMeta(currentUid);
    syncSettingsDescription();
    _notify();
    ui.toast(MediaStationL10n.t('已关闭云端同步'));
  }

  /// 清空云端快照（DELETE）。
  Future<void> clearCloud() async {
    final uid = currentUid;
    await client.clear(uid);
    _rev = null;
    await _persistMeta(uid);
    syncSettingsDescription();
    _notify();
    ui.toast(MediaStationL10n.t('已清空云端收藏快照'));
  }

  /// 忘记本机同步密钥：删除 `sync.key.<uid>` 并关闭同步。
  Future<void> forgetLocalKey() async {
    final uid = currentUid;
    _cancelUploadTimer();
    _cancelPeriodicTimer();
    _cachedKey = null;
    _enabled = false;
    await storage.remove(_keyStorageKey(uid));
    await _persistMeta(uid);
    syncSettingsDescription();
    _notify();
    ui.toast(MediaStationL10n.t('已忘记本机同步密钥'));
  }

  Future<String> _ensureWriter() async {
    if (_writer != null && SyncCrypto.writerRegex.hasMatch(_writer!)) {
      return _writer!;
    }
    final generated = crypto.generateWriterId();
    _writer = generated;
    await storage.set(writerStorageKey, generated);
    return generated;
  }

  SyncKeyMaterial? _readKeyMaterial(String uid) {
    final raw = storage.get<Object?>(_keyStorageKey(uid));
    if (raw is! Map) return null;
    final map = <String, Object?>{};
    raw.forEach((Object? k, Object? v) {
      if (k != null) map[k.toString()] = v;
    });
    return SyncKeyMaterial.fromJson(map);
  }

  Future<void> _persistMeta(String uid) async {
    await storage.set(_metaStorageKey(uid), <String, Object?>{
      'enabled': _enabled,
      'rev': _rev,
      'lastSyncAt': _lastSyncAtMs,
    });
  }

  void syncSettingsDescription() {
    if (settings == null) return;
    if (_enabled) {
      final timeText = _lastSyncAtMs != null
          ? _formatSyncTime(DateTime.fromMillisecondsSinceEpoch(_lastSyncAtMs!))
          : MediaStationL10n.t('尚未同步');
      settings!.describe(
        'syncEnabled',
        subtitle: MediaStationL10n.trf(
          '已开启 · 上次同步：{time} · 本机密钥保存在应用数据目录',
          <String, String>{'time': timeText},
        ),
        buttonLabel: MediaStationL10n.syncDisableButtonLabel,
      );
    } else {
      settings!.describe(
        'syncEnabled',
        subtitle: MediaStationL10n.t('未开启 · 本机密钥保存在应用数据目录'),
        buttonLabel: MediaStationL10n.t('开启'),
      );
    }
  }

  static String _formatSyncTime(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$m-$d $hh:$mm';
  }

  static bool _hasDirtyRecords(List<Favorite> list) {
    for (var i = 0; i < list.length; i++) {
      if (list[i].dirty) return true;
    }
    return false;
  }

  static bool _sameRecordList(List<Favorite> a, List<Favorite> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].key != b[i].key ||
          a[i].deletedAt != b[i].deletedAt ||
          a[i].createdAt != b[i].createdAt) {
        return false;
      }
    }
    return true;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelUploadTimer();
    _cancelPeriodicTimer();
    super.dispose();
  }
}
