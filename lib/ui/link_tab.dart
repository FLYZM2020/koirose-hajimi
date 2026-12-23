import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/history_entry.dart';
import '../model/media_item.dart';
import '../services/history_store.dart';
import '../services/request_service.dart';
import '../sources/link_resolver.dart';

/// 链接页签：粘贴识别链接、直链确认卡片、最近点播列表（见 §4.4、§5.1、§5.8、§7）。
class LinkTab extends StatefulWidget {
  const LinkTab({
    super.key,
    required this.resolver,
    required this.requestService,
    required this.historyStore,
    required this.onOpenCollection,
    this.initialLink,
  });

  final LinkResolver resolver;
  final RequestService requestService;
  final HistoryStore historyStore;
  final void Function(MediaCollectionDetail detail) onOpenCollection;
  final String? initialLink;

  @override
  State<LinkTab> createState() => _LinkTabState();
}

class _LinkTabState extends State<LinkTab> {
  late final TextEditingController _urlController;
  late final TextEditingController _durationController;

  bool _resolving = false;
  String? _error;
  ResolvedLink? _resolved;
  int _resolveSeq = 0;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.initialLink ?? '');
    _durationController = TextEditingController(text: '240');
    if (widget.initialLink != null && widget.initialLink!.trim().isNotEmpty) {
      _resolve(widget.initialLink!);
    }
  }

  @override
  void didUpdateWidget(covariant LinkTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialLink != null &&
        widget.initialLink != oldWidget.initialLink &&
        widget.initialLink!.trim().isNotEmpty) {
      _urlController.text = widget.initialLink!;
      _resolve(widget.initialLink!);
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    _durationController.dispose();
    super.dispose();
  }

  Future<void> _resolve(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) {
      setState(() {
        _error = null;
        _resolved = null;
      });
      return;
    }

    final seq = ++_resolveSeq;
    setState(() {
      _resolving = true;
      _error = null;
      _resolved = null;
    });

    try {
      final result = await widget.resolver.resolve(text);
      if (!mounted || seq != _resolveSeq) return;
      if (result.needsManualDuration) {
        _durationController.text = '240';
      }
      setState(() {
        _resolving = false;
        _resolved = result;
      });
    } catch (e) {
      if (!mounted || seq != _resolveSeq) return;
      final rawMsg = e.toString();
      final msg = (rawMsg == '暂不支持这个网站的链接' ||
              rawMsg == MediaStationL10n.t('暂不支持这个网站的链接'))
          ? '暂不支持这个网站的链接。支持网易云、QQ 音乐、哔哩哔哩与媒体直链'
          : rawMsg;
      setState(() {
        _resolving = false;
        _error = msg;
      });
    }
  }

  Future<void> _submitResolved() async {
    final res = _resolved;
    if (res == null) return;
    if (res.isCollection && res.collection != null) {
      widget.onOpenCollection(res.collection!);
      return;
    }
    if (res.isDirect && res.directRequest != null && res.item != null) {
      final base = res.directRequest!;
      final parsedDur = res.needsManualDuration
          ? (double.tryParse(_durationController.text.trim()) ?? 240.0)
          : base.durationSec;
      final adjusted = MediaRequest(
        url: base.url,
        title: base.title,
        artist: base.artist,
        coverUrl: base.coverUrl,
        durationSec: parsedDur > 0 ? parsedDur : 240.0,
        originUrl: base.originUrl,
        platform: base.platform,
        isVideo: base.isVideo,
      );
      await widget.requestService.requestItem(
        res.item!,
        prebuiltRequest: adjusted,
      );
      return;
    }
    if (res.item != null) {
      await widget.requestService.requestItem(res.item!);
    }
  }

  Future<void> _replayHistory(HistoryEntry entry) async {
    if (entry.source == MediaSourceId.direct) {
      final item = entry.toMediaItem();
      await widget.requestService.requestItem(item);
      return;
    }
    final item = entry.toMediaItem();
    await widget.requestService.requestItem(item);
  }

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: RoseInlineActionField(
            controller: _urlController,
            autofocus: true,
            hintText: '粘贴网易云、QQ 音乐、哔哩哔哩链接或媒体直链',
            actionLabel: MediaStationL10n.t('识别'),
            busy: _resolving,
            onAction: () => _resolve(_urlController.text),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.errorContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  _error!,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onErrorContainer,
                  ),
                ),
              ),
            ),
          ),
        if (_resolved != null) _buildResolvedCard(colors, _resolved!),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Text(
            '支持：网易云与 QQ 音乐（单曲、歌单、MV、短链）；哔哩哔哩视频与直播；mp3、mp4、m3u8 等直链。',
            style: TextStyle(
              fontSize: 12,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        ListenableBuilder(
          listenable: widget.historyStore,
          builder: (BuildContext context, Widget? _) {
            final count = widget.historyStore.entries.length;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 12, 6),
              child: Row(
                children: <Widget>[
                  Icon(
                    RoseIcons.history,
                    size: 14,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      count > 0
                          ? '${MediaStationL10n.t('最近点播')}（$count）'
                          : MediaStationL10n.t('最近点播'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (count > 0)
                    TextButton(
                      onPressed: () {
                        widget.historyStore.clear();
                      },
                      child: const Text('清空'),
                    ),
                ],
              ),
            );
          },
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: ListenableBuilder(
              listenable: widget.historyStore,
              builder: (BuildContext context, Widget? _) {
                final entries = widget.historyStore.entries;
                if (entries.isEmpty) {
                  return RoseEmptyState(
                    icon: RoseIcons.history,
                    title: MediaStationL10n.t('点播过的内容会出现在这里'),
                  );
                }
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    itemCount: entries.length,
                    itemBuilder: (BuildContext context, int index) {
                      final entry = entries[index];
                      return _HistoryRow(
                        entry: entry,
                        showDivider: index > 0,
                        onReplay: () => _replayHistory(entry),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildResolvedCard(RoseColors colors, ResolvedLink resolved) {
    final item = resolved.item;
    final title = item?.title ?? resolved.directRequest?.title ?? '';
    final subParts = <String>[];
    if (item != null && item.author.isNotEmpty) subParts.add(item.author);
    final dur = formatDurationSec(item?.durationSec);
    if (dur.isNotEmpty) subParts.add(dur);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          MediaStationL10n.trf(
                            '已识别 · {label}',
                            <String, String>{'label': resolved.label},
                          ),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colors.primary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.onSurface,
                          ),
                        ),
                        if (subParts.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            subParts.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _submitResolved,
                    child: Text(
                      resolved.isCollection
                          ? MediaStationL10n.t('查看列表')
                          : MediaStationL10n.t('点播'),
                    ),
                  ),
                ],
              ),
              if (resolved.needsManualDuration) ...<Widget>[
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Text(
                      MediaStationL10n.t('时长（秒）：'),
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 96,
                      child: TextField(
                        controller: _durationController,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.showDivider,
    required this.onReplay,
  });

  final HistoryEntry entry;
  final bool showDivider;
  final void Function() onReplay;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    final isVideo = entry.kind == MediaItemKind.video ||
        entry.kind == MediaItemKind.mv ||
        entry.kind == MediaItemKind.live;
    final sourceName = entry.source == MediaSourceId.netease
        ? MediaStationL10n.t('网易云')
        : (entry.source == MediaSourceId.bilibili
            ? MediaStationL10n.t('哔哩哔哩')
            : (entry.source == MediaSourceId.qq
                ? 'QQ 音乐'
                : (entry.source == MediaSourceId.radio
                    ? MediaStationL10n.t('电台')
                    : MediaStationL10n.t('直链'))));

    final metaText = entry.artist.isNotEmpty
        ? '$sourceName · ${entry.artist}'
        : sourceName;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (showDivider) Divider(height: 1, color: colors.outlineVariant),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onReplay,
          child: SizedBox(
            height: 52,
            child: Row(
              children: <Widget>[
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: Center(
                      child: Icon(
                        isVideo ? RoseIcons.videocam : RoseIcons.musicNote,
                        size: 16,
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: colors.onSurface),
                      ),
                      Text(
                        metaText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: MediaStationL10n.trf(
                    '再次点播{title}',
                    <String, String>{'title': entry.title},
                  ),
                  child: IconButton(
                    icon: Icon(
                      RoseIcons.playArrow,
                      size: 18,
                      color: colors.primary,
                    ),
                    onPressed: onReplay,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
