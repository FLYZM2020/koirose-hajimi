import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';

/// 单曲循环控制器（07-media-station.md §5.9）。
///
/// 由每秒定时器驱动，独立于对话框生命周期：
/// - 剩余时间 <= `min(5, max(1, 时长 * 0.25))` 时：有 `canSeek` 则 `seekAbsolute(0)`，否则以 `announce: false` 重播 `lastSelfRequest`。
/// - 当前播放不是自己点播（`!requesterIsSelf`）时进入待机并提示，播完恢复。
/// - 主动切歌（`notifySelfCut`）后 8 秒内检测到曲目结束或切换时立即重播这一首。
/// - 切换房间或断开连接时自动关闭并同步设置。
class LoopController extends ChangeNotifier {
  LoopController({
    required this.host,
    required this.lastSelfRequestProvider,
    this.settings,
    DateTime Function()? clock,
    this.onEnabled,
    this.onStateChanged,
  }) : _clock = clock ?? DateTime.now;

  static const Duration cutWindow = Duration(seconds: 8);
  static const Duration replayCooldown = Duration(seconds: 6);

  final RoseHost host;
  final MediaRequest? Function() lastSelfRequestProvider;
  final RoseSettings? settings;
  final DateTime Function() _clock;
  void Function()? onEnabled;
  void Function(bool enabled)? onStateChanged;

  bool _enabled = false;
  bool _standby = false;
  bool _busy = false;
  bool _disposed = false;
  String? _roomId;
  DateTime? _cutAt;
  DateTime? _lastReplayAt;
  String? _lastPlayedUrl;

  bool get enabled => _enabled;
  bool get isStandby => _standby;

  /// 计算触发续播的剩余时间阈值（秒）：`min(5, max(1, durationSec * 0.25))`。
  static double replayThresholdSec(double durationSec) {
    final quarter = durationSec * 0.25;
    final lower = quarter < 1.0 ? 1.0 : quarter;
    return lower > 5.0 ? 5.0 : lower;
  }

  /// 开启或关闭单曲循环；[syncSetting] 为真时同步写入设置项 `loop`。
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
    _lastReplayAt = null;
    _lastPlayedUrl = null;

    if (value) {
      _roomId = _safeRoomId();
      if (onEnabled != null) onEnabled!();
      if (showToast) {
        host.ui.toast(MediaStationL10n.t('已开启单曲循环'));
      }
    } else {
      _roomId = null;
      if (disableReasonToast != null && disableReasonToast.isNotEmpty) {
        host.ui.toast(disableReasonToast);
      } else if (showToast) {
        host.ui.toast(MediaStationL10n.t('已关闭单曲循环'));
      }
    }

    if (syncSetting && settings != null) {
      try {
        await settings!.set('loop', value);
      } catch (_) {}
    }

    if (onStateChanged != null) onStateChanged!(value);
    _notify();
  }

  /// 记录用户主动切歌（`cutCurrent` 或公聊发送 `cut`），开启 8 秒主动跳过窗口。
  void notifySelfCut() {
    if (!_enabled) return;
    _cutAt = _clock();
    _lastReplayAt = null;
  }

  /// 收到 `room.entered` 事件时调用：若已切换房间则自动关闭。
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
        disableReasonToast: MediaStationL10n.t('已切换房间，单曲循环已关闭'),
      );
    }
  }

  /// 收到 `connection.phase` 事件时调用：断开连接时自动关闭。
  Future<void> handleConnectionPhase(String phase) async {
    if (!_enabled) return;
    if (_isDisconnectedPhase(phase)) {
      await setEnabled(
        false,
        syncSetting: true,
        showToast: false,
        disableReasonToast: MediaStationL10n.t('连接已断开，单曲循环已关闭'),
      );
    }
  }

  /// 每秒驱动一次的循环检查逻辑。
  Future<void> tick() async {
    if (!_enabled || _busy || _disposed) return;

    // 1. 断线与切换房间兜底检查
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

    // 2. 他人点播 -> 进入待机，直到播完恢复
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

    // 3. 主动切歌 8 秒窗口：检测到曲目被切掉（变空或切到其它轨道）后立即重播这一首
    if (_cutAt != null) {
      if (now.difference(_cutAt!) > cutWindow) {
        _cutAt = null;
      } else {
        final lastReq = lastSelfRequestProvider();
        final cutEffectVisible = current == null ||
            (_lastPlayedUrl != null && current.url != _lastPlayedUrl) ||
            current.positionSec < 1.0;
        if (cutEffectVisible && lastReq != null) {
          _cutAt = null;
          await _requestReplay(lastReq, now);
          return;
        }
      }
    }

    if (current == null || current.durationSec <= 0) {
      return;
    }

    _lastPlayedUrl = current.url;
    final remaining = current.durationSec - current.positionSec;
    final threshold = replayThresholdSec(current.durationSec);
    if (remaining > threshold) {
      return;
    }

    // 防重复触发冷却
    if (_lastReplayAt != null &&
        now.difference(_lastReplayAt!) < replayCooldown) {
      return;
    }

    _busy = true;
    try {
      if (_safeCanSeek()) {
        await host.media.seekAbsolute(0);
        _lastReplayAt = now;
      } else {
        final lastReq = lastSelfRequestProvider();
        if (lastReq != null) {
          await host.media.request(_withoutAnnounce(lastReq));
          _lastReplayAt = now;
        }
      }
    } catch (_) {
      // 网络或控制权临时不可用时下个周期再尝试。
    } finally {
      _busy = false;
    }
  }

  Future<void> _requestReplay(MediaRequest lastReq, DateTime now) async {
    _busy = true;
    try {
      await host.media.request(_withoutAnnounce(lastReq));
      _lastReplayAt = now;
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  static MediaRequest _withoutAnnounce(MediaRequest req) {
    return MediaRequest(
      url: req.url,
      title: req.title,
      artist: req.artist,
      coverUrl: req.coverUrl,
      durationSec: req.durationSec,
      originUrl: req.originUrl,
      platform: req.platform,
      isVideo: req.isVideo,
      lyrics: req.lyrics,
      bitRate: req.bitRate,
      colorHex: req.colorHex,
      announce: false,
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

  bool _safeCanSeek() {
    try {
      return host.media.canSeek;
    } catch (_) {
      return false;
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
