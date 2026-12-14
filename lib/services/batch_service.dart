import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';
import '../model/history_entry.dart';
import '../model/media_item.dart';
import '../sources/bilibili/bilibili_source.dart';
import '../sources/netease/netease_source.dart';
import '../sources/qq/qq_source.dart';
import 'history_store.dart';
import 'request_service.dart';

/// 批量点播任务阶段常量。
abstract final class BatchPhase {
  static const String idle = 'idle';
  static const String preparing = 'preparing';
  static const String running = 'running';
  static const String completed = 'completed';
  static const String stopped = 'stopped';
  static const String failed = 'failed';
}

/// 批量任务当前快照。
class BatchTaskState {
  const BatchTaskState({
    required this.collectionKey,
    required this.title,
    required this.total,
    required this.sent,
    required this.skipped,
    required this.phase,
    this.errorMessage,
  });

  final String collectionKey;
  final String title;
  final int total;
  final int sent;
  final int skipped;
  final String phase;
  final String? errorMessage;

  bool get isActive =>
      phase == BatchPhase.preparing || phase == BatchPhase.running;

  String get headlineText {
    if (phase == BatchPhase.preparing) {
      return MediaStationL10n.trf(
        '正在准备《{title}》',
        <String, String>{'title': title},
      );
    }
    if (phase == BatchPhase.running) {
      return MediaStationL10n.trf(
        '正在点播《{title}》',
        <String, String>{'title': title},
      );
    }
    if (phase == BatchPhase.completed) {
      return MediaStationL10n.trf(
        '已点播完《{title}》',
        <String, String>{'title': title},
      );
    }
    if (phase == BatchPhase.stopped) {
      return MediaStationL10n.trf(
        '已停止《{title}》',
        <String, String>{'title': title},
      );
    }
    if (phase == BatchPhase.failed) {
      return MediaStationL10n.trf(
        '点播失败《{title}》',
        <String, String>{'title': title},
      );
    }
    return '';
  }

  BatchTaskState copyWith({
    int? sent,
    int? skipped,
    String? phase,
    String? errorMessage,
  }) {
    return BatchTaskState(
      collectionKey: collectionKey,
      title: title,
      total: total,
      sent: sent ?? this.sent,
      skipped: skipped ?? this.skipped,
      phase: phase ?? this.phase,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }
}

/// 批量点播服务：去重、Fisher–Yates 洗牌、按项懒解析、节流队列与后台持久进度（见 §5.3、§5.4）。
///
/// 挂在插件生命周期上，关闭对话框后任务继续运行，再次打开即可看到同一份进度。
class BatchService extends ChangeNotifier {
  BatchService({
    required this.host,
    required this.netease,
    required this.bilibili,
    this.qq,
    required this.requestService,
    required this.historyStore,
    int Function()? intervalSecProvider,
    String Function()? announceModeProvider,
    Random? random,
    DateTime Function()? clock,
  })  : _intervalSecProvider = intervalSecProvider,
        _announceModeProvider = announceModeProvider,
        _random = random ?? Random(),
        _clock = clock ?? DateTime.now;

  final RoseHost host;
  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;
  final RequestService requestService;
  final HistoryStore historyStore;
  final int Function()? _intervalSecProvider;
  final String Function()? _announceModeProvider;
  final Random _random;
  final DateTime Function() _clock;

  BatchTaskState? _active;
  MediaBatchHandle? _handle;
  StreamSubscription<int>? _progressSub;
  int _generation = 0;
  bool _stopRequested = false;
  bool _disposed = false;

  BatchTaskState? get activeTask => _active;
  bool get isRunning => _active != null && _active!.isActive;

  int get intervalSec {
    final raw = _intervalSecProvider != null ? _intervalSecProvider() : 2;
    if (raw < 1) return 1;
    if (raw > 10) return 10;
    return raw;
  }

  String get announceMode => _announceModeProvider != null
      ? _announceModeProvider()
      : AnnounceMode.card;

  /// Fisher–Yates 原地等概率洗牌（返回新列表）。
  static List<T> fisherYatesShuffle<T>(List<T> input, Random rng) {
    final list = List<T>.from(input);
    for (var i = list.length - 1; i > 0; i--) {
      final j = rng.nextInt(i + 1);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    return list;
  }

  /// 生成批量任务标题：全选时为集合名，否则为 `<集合名>·所选 N 首`。
  static String buildTaskTitle({
    required String collectionTitle,
    required int selectedCount,
    required bool allPlayableSelected,
  }) {
    if (allPlayableSelected) return collectionTitle;
    return MediaStationL10n.trf(
      '{title}·所选 {count} 首',
      <String, String>{
        'title': collectionTitle,
        'count': '$selectedCount',
      },
    );
  }

  /// 清洗总结消息里的标题与简介：去掉 HTML 标签与换行，并转义 `*`、`_`、反引号。
  static String sanitizeSummaryText(String raw, {int? maxChars}) {
    var text = raw.replaceAll(RegExp(r'<[^>]*>'), '');
    text = text.replaceAll(RegExp(r'[\r\n]+'), ' ');
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    var truncated = false;
    if (maxChars != null && text.length > maxChars) {
      text = text.substring(0, maxChars);
      truncated = true;
    }
    text = text
        .replaceAll('*', r'\*')
        .replaceAll('_', r'\_')
        .replaceAll('`', r'\`');
    if (truncated) {
      text = '$text…';
    }
    return text;
  }

  /// 构造批量点播开始时的公聊总结消息（07-media-station.md §5.5）。
  static String buildSummaryMessage({
    required String title,
    required int total,
    String description = '',
  }) {
    final safeTitle = sanitizeSummaryText(title);
    final safeDesc = sanitizeSummaryText(description, maxChars: 119);
    final lines = <String>[
      r'\\\*',
      MediaStationL10n.trf(
        '🎵 已提交点播 **《{title}》**，共 **{total}** 项',
        <String, String>{
          'title': safeTitle,
          'total': '$total',
        },
      ),
    ];
    if (safeDesc.isNotEmpty) {
      lines.add('> $safeDesc');
    }
    return lines.join('\n');
  }

  /// 构造批量点播未全部提交时的公聊更正消息（三种场景，07-media-station.md §5.5）。
  static String buildCorrectionMessage({
    required String title,
    required int sent,
    required int total,
    required bool stoppedByUser,
  }) {
    final safeTitle = sanitizeSummaryText(title);
    if (sent <= 0) {
      return MediaStationL10n.trf(
        '🎵 《{title}》已取消，未提交曲目',
        <String, String>{'title': safeTitle},
      );
    }
    if (stoppedByUser) {
      return MediaStationL10n.trf(
        '🎵 《{title}》已停止，实际提交 **{sent}** / {total} 项',
        <String, String>{
          'title': safeTitle,
          'sent': '$sent',
          'total': '$total',
        },
      );
    }
    return MediaStationL10n.trf(
      '🎵 《{title}》因错误中断，实际提交 **{sent}** / {total} 项',
      <String, String>{
        'title': safeTitle,
        'sent': '$sent',
        'total': '$total',
      },
    );
  }

  /// 启动一个集合的批量点播任务。
  ///
  /// - 只选了 1 项时等同于单曲点播（§5.3）。
  /// - 同一集合正在进行时提示“这张歌单正在点播中”（§5.4）。
  Future<bool> startBatch({
    required String collectionKey,
    required String collectionTitle,
    required List<MediaItem> selectedTracks,
    required bool allPlayableSelected,
    String description = '',
    bool shuffle = false,
  }) async {
    if (selectedTracks.isEmpty) return false;

    // 只选了一项时等同于单曲点播
    if (selectedTracks.length == 1) {
      return await requestService.requestItem(selectedTracks.first);
    }

    // 去重检查
    if (_active != null && _active!.isActive) {
      if (_active!.collectionKey == collectionKey) {
        host.ui.toast(MediaStationL10n.t('这张歌单正在点播中'));
      } else {
        host.ui.toast(MediaStationL10n.t('已有批量任务正在进行，请先停止'));
      }
      return false;
    }

    // 点播前置检查
    final check = host.media.canRequest;
    if (check.allowed != true) {
      final reason = (check.reason ?? '').toString().trim();
      host.ui.toast(
        reason.isEmpty ? MediaStationL10n.t('当前无法点播') : reason,
      );
      return false;
    }

    final queue = shuffle
        ? fisherYatesShuffle<MediaItem>(selectedTracks, _random)
        : List<MediaItem>.from(selectedTracks);
    final taskTitle = buildTaskTitle(
      collectionTitle: collectionTitle,
      selectedCount: queue.length,
      allPlayableSelected: allPlayableSelected,
    );

    final generation = ++_generation;
    bool cancelled() =>
        _stopRequested || _disposed || generation != _generation;
    _stopRequested = false;
    _active = BatchTaskState(
      collectionKey: collectionKey,
      title: taskTitle,
      total: queue.length,
      sent: 0,
      skipped: 0,
      phase: BatchPhase.preparing,
    );
    _notify();

    final mode = announceMode;
    final itemAnnounce = mode == AnnounceMode.card;
    final useSummary = mode == AnnounceMode.summary;
    var skippedCount = 0;
    var sentCount = 0;
    String? failureReason;

    if (useSummary) {
      try {
        final summaryText = buildSummaryMessage(
          title: taskTitle,
          total: queue.length,
          description: description,
        );
        await host.message.sendPublic(summaryText);
      } catch (_) {
        // 总结消息受限或发送失败时不阻塞曲目点播。
      }
    }

    final handle = host.media.requestBatch(
      queue.length,
      (int index) async {
        if (cancelled()) return null;
        if (index < 0 || index >= queue.length) return null;
        final track = queue[index];
        if (track.noCopyright) {
          skippedCount++;
          _updateActive(skipped: skippedCount);
          return null;
        }
        if (_active != null && _active!.phase == BatchPhase.preparing) {
          _updateActive(phase: BatchPhase.running);
        }
        try {
          final req = await _resolveTrack(track,
              announce: itemAnnounce, cancelled: cancelled);
          if (cancelled()) return null;
          requestService.rememberSelfRequest(req);
          _recordHistoryAsync(track, req);
          return req;
        } catch (e) {
          if (cancelled()) return null;
          if (e is _LinkTimeout || e is QqLinkUnavailable) {
            skippedCount++;
            _updateActive(skipped: skippedCount);
            final reason = e is QqLinkUnavailable ? e.message : '3 秒内未获取到直链';
            host.ui.toast('《${track.title}》$reason，已跳过');
            return null;
          }
          if (e is NoCopyrightTrackException ||
              e.toString().contains('无版权') ||
              e.toString().contains('無版權')) {
            skippedCount++;
            _updateActive(skipped: skippedCount);
            return null;
          }
          failureReason = e.toString();
          _cancelHandle();
          return null;
        }
      },
      interval: Duration(seconds: intervalSec),
    );

    _handle = handle;
    _cancelProgressSubSync();
    _progressSub = handle.progress.listen((int count) {
      sentCount = count;
      _updateActive(phase: BatchPhase.running, sent: count);
    });

    // 后台等待完成（不阻塞调用方关闭对话框）
    _watchCompletion(
      handle: handle,
      taskTitle: taskTitle,
      total: queue.length,
      useSummary: useSummary,
      getSent: () => handle.sent > sentCount ? handle.sent : sentCount,
      getSkipped: () => skippedCount,
      getFailure: () => failureReason,
    );
    return true;
  }

  /// 等待当前任务结束（主要供测试同步等待用）。
  Future<void> get currentDone => _handle?.done ?? Future<void>.value();

  Future<void> _watchCompletion({
    required MediaBatchHandle handle,
    required String taskTitle,
    required int total,
    required bool useSummary,
    required int Function() getSent,
    required int Function() getSkipped,
    required String? Function() getFailure,
  }) async {
    String? runtimeError;
    try {
      await handle.done;
    } catch (e) {
      runtimeError = e.toString();
    }

    await _cancelProgressSubAsync();
    if (identical(_handle, handle)) {
      _handle = null;
    }

    final finalSent = getSent();
    final finalSkipped = getSkipped();
    final err = getFailure() ?? runtimeError;

    String finalPhase;
    String toastMsg;
    if (_stopRequested) {
      finalPhase = BatchPhase.stopped;
      toastMsg = MediaStationL10n.trf(
        '已停止《{title}》',
        <String, String>{'title': taskTitle},
      );
    } else if (err != null) {
      finalPhase = BatchPhase.failed;
      toastMsg = MediaStationL10n.trf(
        '点播失败《{title}》',
        <String, String>{'title': taskTitle},
      );
    } else {
      finalPhase = BatchPhase.completed;
      toastMsg = MediaStationL10n.trf(
        '已点播完《{title}》',
        <String, String>{'title': taskTitle},
      );
    }

    if (useSummary && finalSent < total) {
      final shouldSendCorrection =
          _stopRequested || err != null || finalSent == 0;
      if (shouldSendCorrection) {
        try {
          final correction = buildCorrectionMessage(
            title: taskTitle,
            sent: finalSent,
            total: total,
            stoppedByUser: _stopRequested,
          );
          await host.message.sendPublic(correction);
        } catch (_) {}
      }
    }

    if (_disposed) return;

    _active = _active?.copyWith(
      sent: finalSent,
      skipped: finalSkipped,
      phase: finalPhase,
      errorMessage: err,
    );
    _notify();

    host.ui.toast(toastMsg);
    if (finalSkipped > 0) {
      host.ui.toast(
        MediaStationL10n.trf(
          '已跳过 {count} 首曲目',
          <String, String>{'count': '$finalSkipped'},
        ),
      );
    }
  }

  Future<MediaRequest> _resolveTrack(
    MediaItem track, {
    required bool announce,
    required bool Function() cancelled,
  }) async {
    if (track.source == MediaSourceId.qq && qq != null) {
      return qq!.resolve(track,
          announce: announce,
          cancelled: cancelled,
          linkBudget: const Duration(seconds: 3));
    }
    bool ready = false;
    void linkReady() {
      ready = true;
    }

    final pending = _resolveSource(track, announce, linkReady);
    return pending.timeout(const Duration(seconds: 3), onTimeout: () {
      // Optional lyrics must not cause a playable track to be skipped.
      if (ready) return pending;
      throw const _LinkTimeout();
    });
  }

  Future<MediaRequest> _resolveSource(
      MediaItem track, bool announce, void Function() linkReady) async {
    if (track.source == MediaSourceId.netease) {
      return await netease.resolve(track,
          announce: announce, onLinkReady: linkReady);
    }
    if (track.source == MediaSourceId.bilibili) {
      return await bilibili.resolve(track, announce: announce);
    }
    if (track.directUrl != null && track.directUrl!.isNotEmpty) {
      return MediaRequest(
        url: track.directUrl!,
        title: track.title,
        artist: track.author,
        coverUrl: track.coverUrl,
        durationSec: (track.durationSec ?? 240).toDouble(),
        originUrl:
            track.websiteUrl.isNotEmpty ? track.websiteUrl : track.directUrl,
        platform: track.isVideo ? MediaPlatform.video : MediaPlatform.music,
        isVideo: track.isVideo,
        announce: announce,
      );
    }
    throw StateError(
      MediaStationL10n.trf(
        '不支持的数据源：{source}',
        <String, String>{'source': track.source},
      ),
    );
  }

  void _recordHistoryAsync(MediaItem item, MediaRequest req) {
    historyStore.record(
      HistoryEntry(
        key: RequestService.trackKeyFor(item),
        source: item.source,
        kind: item.kind,
        mediaId: item.mediaId,
        title: req.title,
        artist: req.artist,
        cover: req.coverUrl,
        link: req.originUrl ?? item.websiteUrl,
        duration: req.durationSec.round(),
        at: _clock().millisecondsSinceEpoch,
      ),
    );
  }

  void _cancelHandle() {
    final Object? raw = _handle;
    if (raw is MediaBatchHandle) {
      raw.cancel();
    }
  }

  void _cancelProgressSubSync() {
    final Object? raw = _progressSub;
    _progressSub = null;
    if (raw is StreamSubscription) {
      raw.cancel();
    }
  }

  Future<void> _cancelProgressSubAsync() async {
    final Object? raw = _progressSub;
    _progressSub = null;
    if (raw is StreamSubscription) {
      await raw.cancel();
    }
  }

  /// 立即停止正在进行的批量点播任务，不再发送后续曲目。
  void cancel() {
    if (_active == null || !_active!.isActive) return;
    _stopRequested = true;
    _cancelHandle();
    _updateActive(phase: BatchPhase.stopped);
  }

  void _updateActive({
    int? sent,
    int? skipped,
    String? phase,
    String? errorMessage,
  }) {
    if (_active == null) return;
    _active = _active!.copyWith(
      sent: sent,
      skipped: skipped,
      phase: phase,
      errorMessage: errorMessage,
    );
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopRequested = true;
    _cancelProgressSubSync();
    _cancelHandle();
    _handle = null;
    super.dispose();
  }
}

class _LinkTimeout implements Exception {
  const _LinkTimeout();
}
