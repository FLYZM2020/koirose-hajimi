import 'dart:async';
import 'package:flutter/material.dart';
import 'package:rose_ext/ui.dart';
import '../sources/netease/netease_api.dart';

class NeteaseLoginDialog extends StatefulWidget {
  const NeteaseLoginDialog({super.key, required this.authStore, required this.api});
  final NeteaseAuthStore authStore;
  final NeteaseApi api;
  @override State<NeteaseLoginDialog> createState() => _NeteaseLoginDialogState();
}

class _NeteaseLoginDialogState extends State<NeteaseLoginDialog> {
  final TextEditingController _cookieController = TextEditingController();
  Timer? _pollTimer;
  String? _qrUrl;
  String? _unikey;
  String _statusText = '正在获取二维码…';
  bool _loadingQr = true;
  bool _polling = false;
  bool _submittingCookie = false;

  @override void initState() { super.initState(); _refreshQr(); }
  void _cancelPollTimer() { final Object? r = _pollTimer; _pollTimer = null; if (r is Timer) r.cancel(); }
  @override void dispose() { _cancelPollTimer(); _cookieController.dispose(); super.dispose(); }

  Future<void> _refreshQr() async {
    _cancelPollTimer();
    setState(() { _loadingQr = true; _statusText = '正在获取二维码…'; });
    try {
      final res = await widget.authStore.generateQr(widget.api);
      if (!mounted) return;
      setState(() { _qrUrl = res.qrUrl; _unikey = res.unikey; _loadingQr = false; _statusText = '请使用网易云音乐 App 扫码登录'; });
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (Timer _) => _pollOnce());
    } catch (e) {
      final err = e.toString();
      if (!mounted) return;
      setState(() { _loadingQr = false; _statusText = err; });
    }
  }

  Future<void> _pollOnce() async {
    if (_polling || !mounted || _unikey == null) return;
    _polling = true;
    try {
      final out = await widget.authStore.pollQr(_unikey!, api: widget.api);
      if (!mounted) return;
      if (out.status == NeteaseQrPollStatus.success) { _cancelPollTimer(); Navigator.of(context).pop(); return; }
      if (out.status == NeteaseQrPollStatus.expired) { _polling = false; await _refreshQr(); return; }
      setState(() { _statusText = out.message; });
    } catch (e) {
      final err = e.toString();
      if (!mounted) return;
      setState(() { _statusText = err; });
    } finally { _polling = false; }
  }

  Future<void> _submitCookie() async {
    final raw = _cookieController.text.trim();
    if (raw.isEmpty || _submittingCookie) return;
    setState(() { _submittingCookie = true; });
    try {
      await widget.authStore.loginWithCookieString(raw, api: widget.api);
      if (!mounted) return;
      _cancelPollTimer();
      Navigator.of(context).pop();
    } catch (e) {
      final err = e.toString();
      if (!mounted) return;
      widget.authStore.ui.toast(err);
      setState(() { _submittingCookie = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(color: colors.surfaceContainerLow, borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text('登录会话仅保存在本机扩展私有存储，直接请求网易云官方接口，不经过任何第三方服务器。', style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: _loadingQr
                ? const SizedBox(width: 196, height: 196, child: Center(child: CircularProgressIndicator()))
                : (_qrUrl != null && _qrUrl!.isNotEmpty)
                    ? RoseQrCode(data: _qrUrl!, size: 196)
                    : SizedBox(width: 196, height: 196, child: Center(child: OutlinedButton(onPressed: _refreshQr, child: const Text('重试获取二维码')))),
          ),
          const SizedBox(height: 10),
          Center(child: Text(_statusText, style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant))),
          const SizedBox(height: 6),
          Center(child: TextButton(onPressed: _loadingQr ? null : _refreshQr, child: const Text('刷新二维码'))),
          const SizedBox(height: 8),
          Divider(height: 1, color: colors.outlineVariant),
          const SizedBox(height: 12),
          Text('或粘贴 Cookie', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: colors.onSurface)),
          const SizedBox(height: 8),
          RoseInlineActionField(controller: _cookieController, hintText: 'MUSIC_U=...; __csrf=...', actionLabel: '登录', busy: _submittingCookie, onAction: _submitCookie),
        ],
      ),
    );
  }
}
