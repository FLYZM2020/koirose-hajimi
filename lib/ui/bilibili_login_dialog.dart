import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../sources/bilibili/bilibili_api.dart';
import '../sources/bilibili/login.dart';

/// 哔哩哔哩扫码登录与粘贴 Cookie 对话框（由 `host.ui.showModal` 承载，见 §4.2.4）。
///
/// 对话框关闭时（`dispose`）立即停止二维码轮询定时器。
class BilibiliLoginDialog extends StatefulWidget {
  const BilibiliLoginDialog({
    super.key,
    required this.authStore,
    required this.api,
  });

  final BilibiliAuthStore authStore;
  final BilibiliApi api;

  @override
  State<BilibiliLoginDialog> createState() => _BilibiliLoginDialogState();
}

class _BilibiliLoginDialogState extends State<BilibiliLoginDialog> {
  final TextEditingController _cookieController = TextEditingController();
  Timer? _pollTimer;
  String? _qrUrl;
  String? _qrcodeKey;
  String _statusText = '正在获取二维码…';
  bool _loadingQr = true;
  bool _polling = false;
  bool _submittingCookie = false;

  @override
  void initState() {
    super.initState();
    _refreshQr();
  }

  void _cancelPollTimer() {
    final Object? raw = _pollTimer;
    _pollTimer = null;
    if (raw is Timer) {
      raw.cancel();
    }
  }

  @override
  void dispose() {
    _cancelPollTimer();
    _cookieController.dispose();
    super.dispose();
  }

  Future<void> _refreshQr() async {
    _cancelPollTimer();
    setState(() {
      _loadingQr = true;
      _statusText = '正在获取二维码…';
    });
    try {
      final result = await widget.authStore.generateQr();
      if (!mounted) return;
      setState(() {
        _qrUrl = result.url;
        _qrcodeKey = result.qrcodeKey;
        _loadingQr = false;
        _statusText = '请使用哔哩哔哩 App 扫码登录';
      });
      _startPolling();
    } catch (e) {
      final errText = e.toString();
      if (!mounted) return;
      setState(() {
        _loadingQr = false;
        _statusText = errText;
      });
    }
  }

  void _startPolling() {
    _cancelPollTimer();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (Timer _) {
      _pollOnce();
    });
  }

  Future<void> _pollOnce() async {
    if (_polling || !mounted || _qrcodeKey == null) return;
    _polling = true;
    try {
      final outcome = await widget.authStore.pollQr(
        _qrcodeKey!,
        api: widget.api,
      );
      if (!mounted) return;
      if (outcome.status == BiliQrPollStatus.success) {
        _cancelPollTimer();
        Navigator.of(context).pop();
        return;
      }
      if (outcome.status == BiliQrPollStatus.expired ||
          outcome.status == BiliQrPollStatus.refreshed) {
        _polling = false;
        await _refreshQr();
        return;
      }
      setState(() {
        _statusText = outcome.message;
      });
    } catch (e) {
      final errText = e.toString();
      if (!mounted) return;
      setState(() {
        _statusText = errText;
      });
    } finally {
      _polling = false;
    }
  }

  Future<void> _submitCookie() async {
    final raw = _cookieController.text.trim();
    if (raw.isEmpty || _submittingCookie) return;
    setState(() {
      _submittingCookie = true;
    });
    try {
      await widget.authStore.loginWithCookieString(raw, api: widget.api);
      if (!mounted) return;
      _cancelPollTimer();
      Navigator.of(context).pop();
    } catch (e) {
      final errText = e.toString();
      if (!mounted) return;
      widget.authStore.ui.toast(errText);
      setState(() {
        _submittingCookie = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MediaStationL10n.notifier,
      builder: (BuildContext context, Widget? _) {
        final colors = RoseTheme.colorsOf(context);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    MediaStationL10n.t(
                      '登录凭据仅保存在本机扩展私有存储，直接发往哔哩哔哩官方接口，不经过任何第三方服务器，也不会出现在“导出设置”中。',
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Center(
                child: _loadingQr
                    ? const SizedBox(
                        width: 196,
                        height: 196,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : (_qrUrl != null && _qrUrl!.isNotEmpty)
                        ? RoseQrCode(data: _qrUrl!, size: 196)
                        : SizedBox(
                            width: 196,
                            height: 196,
                            child: Center(
                              child: OutlinedButton(
                                onPressed: _refreshQr,
                                child: Text(MediaStationL10n.t('重试获取二维码')),
                              ),
                            ),
                          ),
              ),
              const SizedBox(height: 10),
              Center(
                child: Text(
                  MediaStationL10n.t(_statusText),
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Center(
                child: TextButton(
                  onPressed: _loadingQr ? null : _refreshQr,
                  child: Text(MediaStationL10n.t('刷新二维码')),
                ),
              ),
              const SizedBox(height: 8),
              Divider(height: 1, color: colors.outlineVariant),
              const SizedBox(height: 12),
              Text(
                MediaStationL10n.t('或粘贴 Cookie'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              RoseInlineActionField(
                controller: _cookieController,
                hintText: 'SESSDATA=...; bili_jct=...; DedeUserID=...',
                actionLabel: MediaStationL10n.t('登录'),
                busy: _submittingCookie,
                onAction: _submitCookie,
              ),
            ],
          ),
        );
      },
    );
  }
}
