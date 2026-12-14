import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';
import '../model/history_entry.dart';
import '../model/media_item.dart';
import '../sources/bilibili/bilibili_source.dart';
import '../sources/netease/netease_source.dart';
import '../sources/qq/qq_source.dart';
import 'history_store.dart';

/// 点播播报方式常量（与设置 `announceMode` 一致）。
abstract final class AnnounceMode {
  static const String card = 'card';
  static const String silent = 'silent';
  static const String summary = 'summary';
}

/// 单条目点播按钮状态常量。
abstract final class RequestStatus {
  static const String idle = 'idle';
  static const String busy = 'busy';
  static const String error = 'error';
}

/// 单次点播服务：前置检查、每条目请求状态机、播报方式、历史记录（见 §5.2、§5.5、§5.8）。
class RequestService extends ChangeNotifier {
  RequestService({
    required this.host,
    required this.netease,
    required this.bilibili,
    this.qq,
    required this.historyStore,
    String Function()? announceModeProvider,
    DateTime Function()? clock,
    this.errorDisplayDuration = const Duration(seconds: 3),
  })  : _announceModeProvider = announceModeProvider,
        _clock = clock ?? DateTime.now;

  final RoseHost host;
  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;
  final HistoryStore historyStore;
  final String Function()? _announceModeProvider;
  final DateTime Function() _clock;
  final Duration errorDisplayDuration;

  final Map<String, String> _states = <String, String>{};
  final Map<String, Timer> _errorTimers = <String, Timer>{};

  MediaRequest? _lastSelfRequest;
  MediaRequest? get lastSelfRequest => _lastSelfRequest;

  String get announceMode => _announceModeProvider != null
      ? _announceModeProvider()
      : AnnounceMode.card;

  /// 计算条目的状态追踪键（区分同一视频的不同分 P）。
  static String trackKeyFor(MediaItem item) {
    if (item.pageNumber != null && item.pageNumber! > 0) {
      return '${item.key}#p${item.pageNumber}';
    }
    return item.key;
  }

  /// 读取某条目的当前按钮状态（`idle` / `busy` / `error`）。
  String statusOf(MediaItem item) {
    return _states[trackKeyFor(item)] ?? RequestStatus.idle;
  }

  bool isBusy(MediaItem item) => statusOf(item) == RequestStatus.busy;

  /// 点播单个条目；返回是否提交成功。
  Future<bool> requestItem(
    MediaItem item, {
    MediaRequest? prebuiltRequest,
    bool? announceOverride,
    bool recordHistory = true,
    bool showSuccessToast = true,
  }) async {
    final trackKey = trackKeyFor(item);
    if (_states[trackKey] == RequestStatus.busy) {
      return false;
    }

    // 1. 点播前置检查
    final check = host.media.canRequest;
    if (check.allowed != true) {
      final reason = (check.reason ?? '').toString().trim();
      host.ui.toast(
        reason.isEmpty ? MediaStationL10n.t('当前无法点播') : reason,
      );
      return false;
    }

    // 2. 进入处理中状态
    _cancelErrorTimer(trackKey);
    _states[trackKey] = RequestStatus.busy;
    notifyListeners();

    final announce = announceOverride ?? (announceMode != AnnounceMode.silent);

    try {
      MediaRequest req;
      if (prebuiltRequest != null) {
        req = MediaRequest(
          url: prebuiltRequest.url,
          title: prebuiltRequest.title,
          artist: prebuiltRequest.artist,
          coverUrl: prebuiltRequest.coverUrl,
          durationSec: prebuiltRequest.durationSec,
          originUrl: prebuiltRequest.originUrl,
          platform: prebuiltRequest.platform,
          isVideo: prebuiltRequest.isVideo,
          lyrics: prebuiltRequest.lyrics,
          bitRate: prebuiltRequest.bitRate,
          colorHex: prebuiltRequest.colorHex,
          announce: announce,
        );
      } else if (item.source == MediaSourceId.netease) {
        req = await netease.resolve(item, announce: announce);
      } else if (item.source == MediaSourceId.bilibili) {
        req = await bilibili.resolve(item, announce: announce);
      } else if (item.source == MediaSourceId.qq && qq != null) {
        req = await qq!.resolve(item, announce: announce);
      } else if (item.directUrl != null && item.directUrl!.isNotEmpty) {
        req = MediaRequest(
          url: item.directUrl!,
          title: item.title,
          artist: item.author,
          coverUrl: item.coverUrl,
          durationSec: (item.durationSec ?? 240).toDouble(),
          originUrl: item.websiteUrl.isNotEmpty ? item.websiteUrl : item.directUrl,
          platform: item.isVideo ? MediaPlatform.video : MediaPlatform.music,
          isVideo: item.isVideo,
          announce: announce,
        );
      } else {
        throw StateError(
          MediaStationL10n.trf(
            '不支持的数据源：{source}',
            <String, String>{'source': item.source},
          ),
        );
      }

      await host.media.request(req);
      _lastSelfRequest = req;

      if (recordHistory) {
        await historyStore.record(
          HistoryEntry(
            key: trackKey,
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

      _states[trackKey] = RequestStatus.idle;
      notifyListeners();
      if (showSuccessToast) {
        host.ui.toast(
          MediaStationL10n.trf(
            '已点播《{title}》',
            <String, String>{'title': req.title},
          ),
        );
      }
      return true;
    } catch (error) {
      _states[trackKey] = RequestStatus.error;
      notifyListeners();
      host.ui.toast(error.toString());

      _errorTimers[trackKey] = Timer(errorDisplayDuration, () {
        _errorTimers.remove(trackKey);
        if (_states[trackKey] == RequestStatus.error) {
          _states[trackKey] = RequestStatus.idle;
          notifyListeners();
        }
      });
      return false;
    }
  }

  /// 直接记录最近一次自己点播的请求（供批量点播或电台复用）。
  void rememberSelfRequest(MediaRequest req) {
    _lastSelfRequest = req;
  }

  void _cancelErrorTimer(String trackKey) {
    if (!_errorTimers.containsKey(trackKey)) return;
    final Object? raw = _errorTimers.remove(trackKey);
    if (raw is Timer) {
      raw.cancel();
    }
  }

  @override
  void dispose() {
    _errorTimers.forEach((String _, Timer t) {
      final Object? raw = t;
      if (raw is Timer) {
        raw.cancel();
      }
    });
    _errorTimers.clear();
    super.dispose();
  }
}
