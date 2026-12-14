import 'package:flutter/material.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../services/sync/sync_manager.dart';

/// 开启云端同步对话框（口令输入 -> 拉取合并预览 -> 确认合并并上传，见 §5.10）。
class SyncSetupDialog extends StatefulWidget {
  const SyncSetupDialog({
    super.key,
    required this.syncManager,
  });

  final SyncManager syncManager;

  @override
  State<SyncSetupDialog> createState() => _SyncSetupDialogState();
}

class _SyncSetupDialogState extends State<SyncSetupDialog> {
  final TextEditingController _passphraseController = TextEditingController();
  bool _loading = false;
  bool _uploading = false;
  String? _error;
  SyncEnablePreview? _preview;

  @override
  void dispose() {
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _fetchPreview() async {
    final pass = _passphraseController.text;
    if (pass.isEmpty || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _preview = null;
    });
    try {
      final preview = await widget.syncManager.previewEnable(pass);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _preview = preview;
      });
    } catch (e) {
      final errText = e.toString();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errText;
      });
    }
  }

  Future<void> _confirmUpload() async {
    final preview = _preview;
    if (preview == null || _uploading) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final ok = await widget.syncManager.confirmEnable(preview);
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _uploading = false;
        });
      }
    } catch (e) {
      final errText = e.toString();
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _error = errText;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MediaStationL10n.notifier,
      builder: (BuildContext context, Widget? _) {
        final colors = RoseTheme.colorsOf(context);
        final preview = _preview;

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
                      '收藏会在本机用 AES-256-GCM 端到端加密后再上传，与网页版点歌台互通。口令不会保存；派生出的本机密钥保存在应用数据目录，可随时通过“忘记本机密钥”清除。',
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                MediaStationL10n.t('同步口令'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              RoseInlineActionField(
                controller: _passphraseController,
                hintText: MediaStationL10n.t('输入同步口令'),
                actionLabel: MediaStationL10n.t('预览'),
                busy: _loading,
                onAction: _fetchPreview,
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 12),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ],
              if (preview != null) ...<Widget>[
                const SizedBox(height: 14),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          preview.hasRemote
                              ? preview.previewText
                              : MediaStationL10n.trf(
                                  '云端尚无数据，将直接上传本地 {count} 项收藏',
                                  <String, String>{
                                    'count': '${preview.localCount}',
                                  },
                                ),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.onSurface,
                          ),
                        ),
                        if (preview.needsReencryptToV2) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            MediaStationL10n.t(
                              '检测到旧版 v1 加密快照，上传时将自动升级为 v2 格式。',
                            ),
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _uploading ? null : _confirmUpload,
                          child: Text(
                            _uploading
                                ? MediaStationL10n.t('正在上传…')
                                : (preview.hasRemote
                                    ? MediaStationL10n.t('合并并上传')
                                    : MediaStationL10n.t('加密并上传')),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
