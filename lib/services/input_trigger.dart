import 'dart:async';

import 'package:rose_ext/rose_ext.dart';

import '../l10n.dart';
import '../sources/link_resolver.dart';
import 'request_service.dart';

/// 输入框触发模式常量（07-media-station.md §5.11）。
abstract final class InputTriggerMode {
  static const String off = 'off';
  static const String link = 'link';
}

/// `@链接` 输入框触发处理器（通过 `message.send` 管线实现，默认关闭，见 §5.11）。
///
/// 规则：
/// - 仅在公聊生效；私聊与弹幕永远放行。
/// - 默认模式 `off` 永远放行。
/// - 以 `@@` 开头的消息永远放行。
/// - 仅当整条消息（去掉首尾空白后）是 `@` 加一个受支持的链接或 `BV` / `av` 号时拦下（返回 `null`）并点播；
///   `@名字` 提及或带有其它文字的消息一律放行。
/// - 同时在公聊发出 `cut` 时通知循环/随机控制器进入 8 秒主动切歌窗口（不拦截 `cut`）。
class InputTriggerService {
  InputTriggerService({
    required this.host,
    required this.resolver,
    required this.requestService,
    required this.modeProvider,
    this.onSelfCut,
  });

  static final RegExp _bareBvidExact = RegExp(
    r'^BV[0-9a-zA-Z]{10}$',
    caseSensitive: false,
  );
  static final RegExp _bareAidExact = RegExp(
    r'^av\d{1,12}$',
    caseSensitive: false,
  );
  static final RegExp _supportedBareHostUrl = RegExp(
    r'^(?:(?:www|m|y|live)\.)?(?:bilibili\.com|b23\.tv|music\.163\.com|163cn\.tv)/\S+$',
    caseSensitive: false,
  );

  final RoseHost host;
  final LinkResolver resolver;
  final RequestService requestService;
  final String Function() modeProvider;
  final void Function()? onSelfCut;

  Future<void>? _lastTriggerFuture;

  /// 供测试等待最近一次异步触发的点播流程完成。
  Future<void> get lastTriggerDone =>
      _lastTriggerFuture ?? Future<void>.value();

  /// 判断单条文本是否符合 `@<受支持链接或BV/av>` 整条匹配规则；符合时返回去掉 `@` 后的目标文本，否则返回 `null`。
  static String? extractTriggerTarget(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.length < 2) return null;
    if (!trimmed.startsWith('@')) return null;
    if (trimmed.startsWith('@@')) return null;

    final candidate = trimmed.substring(1).trim();
    if (candidate.isEmpty) return null;
    // 含空白说明消息带有其它文字，一律放行
    if (RegExp(r'\s').hasMatch(candidate)) return null;

    if (_bareBvidExact.hasMatch(candidate) ||
        _bareAidExact.hasMatch(candidate)) {
      return candidate;
    }

    String normalizedUrl;
    if (candidate.toLowerCase().startsWith('http://') ||
        candidate.toLowerCase().startsWith('https://')) {
      normalizedUrl = candidate;
    } else if (_supportedBareHostUrl.hasMatch(candidate)) {
      normalizedUrl = 'https://$candidate';
    } else {
      return null;
    }

    final uri = Uri.tryParse(normalizedUrl);
    if (uri == null || uri.host.isEmpty) return null;
    final hostLower = uri.host.toLowerCase();

    if (_isSupportedPlatformHost(hostLower)) {
      return normalizedUrl;
    }

    // 直链检查：路径必须以受支持的音频或视频扩展名结尾
    final ext = _extractExtension(uri.path);
    if (ext != null &&
        (LinkResolver.audioExtensions.contains(ext) ||
            LinkResolver.videoExtensions.contains(ext))) {
      return normalizedUrl;
    }

    return null;
  }

  static bool _isSupportedPlatformHost(String hostLower) {
    return hostLower == 'music.163.com' ||
        hostLower.endsWith('.music.163.com') ||
        hostLower == '163cn.tv' ||
        hostLower == 'bilibili.com' ||
        hostLower.endsWith('.bilibili.com') ||
        hostLower == 'b23.tv';
  }

  static String? _extractExtension(String path) {
    final lastSlash = path.lastIndexOf('/');
    final segment = lastSlash >= 0 ? path.substring(lastSlash + 1) : path;
    final dot = segment.lastIndexOf('.');
    if (dot < 0 || dot == segment.length - 1) return null;
    return segment.substring(dot + 1).toLowerCase();
  }

  /// `message.send` 管线处理函数。返回 `null` 表示拦下消息，返回原消息表示放行。
  OutgoingMessage? handleOutgoing(OutgoingMessage message) {
    if (message.target != MessageTarget.public) {
      return message;
    }

    // 观察公聊 `cut` 指令以联动单曲循环/收藏随机 8 秒主动切歌窗口（放行不拦截）
    if (message.text.trim().toLowerCase() == 'cut') {
      if (onSelfCut != null) onSelfCut!();
      return message;
    }

    if (modeProvider() != InputTriggerMode.link) {
      return message;
    }

    final target = extractTriggerTarget(message.text);
    if (target == null) {
      return message;
    }

    // 异步解析与点播，避免阻塞 message.send 管线的 3 秒超时
    _lastTriggerFuture = _resolveAndRequest(target);
    return null;
  }

  Future<void> _resolveAndRequest(String target) async {
    try {
      final resolved = await resolver.resolve(target);
      if (resolved.isCollection) {
        host.ui.toast(MediaStationL10n.t('该链接是歌单或多 P 视频，请打开点播影音选择'));
        return;
      }
      if (resolved.item != null) {
        await requestService.requestItem(
          resolved.item!,
          prebuiltRequest: resolved.directRequest,
        );
      } else {
        host.ui.toast(MediaStationL10n.t('未识别出可点播的条目'));
      }
    } catch (e) {
      host.ui.toast(e.toString());
    }
  }
}
