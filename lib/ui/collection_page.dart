import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/media_item.dart';
import '../services/batch_service.dart';
import '../services/request_service.dart';

/// 歌单、专辑与多 P 视频共用的内页（07-media-station.md §5.3、§5.4，设计图“歌单内页与批量点播”）。
class CollectionPage extends StatefulWidget {
  const CollectionPage({
    super.key,
    required this.detail,
    required this.requestService,
    required this.batchService,
    required this.onBack,
    this.onLoadMoreTracks,
    this.onRefresh,
    this.showFavoriteButton = false,
    this.isFavorite = false,
    this.onToggleFavorite,
  });

  final MediaCollectionDetail detail;
  final RequestService requestService;
  final BatchService batchService;
  final void Function() onBack;
  final Future<List<MediaItem>> Function(List<String> ids)? onLoadMoreTracks;
  final void Function()? onRefresh;
  final bool showFavoriteButton;
  final bool isFavorite;
  final void Function()? onToggleFavorite;

  @override
  State<CollectionPage> createState() => _CollectionPageState();
}

class _CollectionPageState extends State<CollectionPage> {
  late List<MediaItem> _tracks;
  final Set<String> _selectedKeys = <String>{};
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';
  bool _shuffle = false;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _tracks = List<MediaItem>.from(widget.detail.tracks);
    for (var i = 0; i < _tracks.length; i++) {
      final t = _tracks[i];
      if (!t.noCopyright) {
        _selectedKeys.add(RequestService.trackKeyFor(t));
      }
    }
  }

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  List<MediaItem> get _visibleTracks {
    final kw = _filterQuery.trim().toLowerCase();
    if (kw.isEmpty) return _tracks;
    final out = <MediaItem>[];
    for (var i = 0; i < _tracks.length; i++) {
      final t = _tracks[i];
      if (t.title.toLowerCase().contains(kw) ||
          t.author.toLowerCase().contains(kw) ||
          t.subtitle.toLowerCase().contains(kw)) {
        out.add(t);
      }
    }
    return out;
  }

  List<String> get _remainingIds {
    final loadedIds = <String>{};
    for (var i = 0; i < _tracks.length; i++) {
      loadedIds.add(_tracks[i].mediaId);
    }
    final remaining = <String>[];
    for (var i = 0; i < widget.detail.trackIds.length; i++) {
      final id = widget.detail.trackIds[i];
      if (!loadedIds.contains(id)) {
        remaining.add(id);
      }
    }
    return remaining;
  }

  List<MediaItem> get _playableTracks {
    final out = <MediaItem>[];
    for (var i = 0; i < _tracks.length; i++) {
      if (!_tracks[i].noCopyright) out.add(_tracks[i]);
    }
    return out;
  }

  List<MediaItem> get _selectedTracks {
    final out = <MediaItem>[];
    for (var i = 0; i < _tracks.length; i++) {
      final t = _tracks[i];
      if (!t.noCopyright &&
          _selectedKeys.contains(RequestService.trackKeyFor(t))) {
        out.add(t);
      }
    }
    return out;
  }

  bool get _allPlayableSelected {
    final playable = _playableTracks;
    if (playable.isEmpty) return false;
    return _selectedTracks.length == playable.length;
  }

  void _toggleTrack(MediaItem track) {
    if (track.noCopyright) return;
    final key = RequestService.trackKeyFor(track);
    setState(() {
      if (_selectedKeys.contains(key)) {
        _selectedKeys.remove(key);
      } else {
        _selectedKeys.add(key);
      }
    });
  }

  void _toggleSelectAll() {
    final playable = _playableTracks;
    setState(() {
      if (_allPlayableSelected) {
        _selectedKeys.clear();
      } else {
        for (var i = 0; i < playable.length; i++) {
          _selectedKeys.add(RequestService.trackKeyFor(playable[i]));
        }
      }
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || widget.onLoadMoreTracks == null) return;
    final remaining = _remainingIds;
    if (remaining.isEmpty) return;
    final batch =
        remaining.length > 100 ? remaining.sublist(0, 100) : remaining;
    setState(() {
      _loadingMore = true;
    });
    try {
      final fetched = await widget.onLoadMoreTracks!(batch);
      if (!mounted) return;
      setState(() {
        _tracks.addAll(fetched);
        for (var i = 0; i < fetched.length; i++) {
          final t = fetched[i];
          if (!t.noCopyright) {
            _selectedKeys.add(RequestService.trackKeyFor(t));
          }
        }
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
      });
    }
  }

  void _startSelected() {
    final selected = _selectedTracks;
    if (selected.isEmpty) return;
    widget.batchService.startBatch(
      collectionKey: widget.detail.item.key,
      collectionTitle: widget.detail.item.title,
      selectedTracks: selected,
      allPlayableSelected: _allPlayableSelected && _remainingIds.isEmpty,
      description: widget.detail.description,
      shuffle: _shuffle,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    final item = widget.detail.item;
    final isVideo = item.kind == MediaItemKind.video;
    final kindText = isVideo
        ? MediaStationL10n.t('多 P 视频')
        : (item.kind == MediaItemKind.album
            ? MediaStationL10n.t('专辑')
            : MediaStationL10n.t('歌单'));
    final totalNum = item.trackCount ??
        (widget.detail.trackIds.isNotEmpty
            ? widget.detail.trackIds.length
            : _tracks.length);
    final countText = isVideo
        ? MediaStationL10n.trf(
            '共 {count} P',
            <String, String>{'count': '$totalNum'},
          )
        : MediaStationL10n.trf(
            '{count} 首',
            <String, String>{'count': '$totalNum'},
          );
    final metaParts = <String>[kindText];
    if (item.author.isNotEmpty) metaParts.add(item.author);
    metaParts.add(countText);

    final remaining = _remainingIds;
    final selectedCount = _selectedTracks.length;
    final allSelected = _allPlayableSelected;
    final visible = _visibleTracks;
    final isFiltering = _filterQuery.trim().isNotEmpty;
    if (isFiltering) {
      metaParts.add('筛选 ${visible.length}/${_tracks.length}');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: Row(
            children: <Widget>[
              Tooltip(
                message: MediaStationL10n.t('返回搜索结果'),
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: IconButton(
                      icon: Icon(
                        RoseIcons.arrowBack,
                        size: 18,
                        color: colors.onSurface,
                      ),
                      onPressed: widget.onBack,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: item.coverUrl.isNotEmpty
                      ? RoseCachedImage(
                          url: item.coverUrl,
                          width: 48,
                          height: 48,
                          borderRadius: BorderRadius.circular(10),
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                          ),
                          child: Center(
                            child: Icon(
                              isVideo ? RoseIcons.videocam : RoseIcons.musicNote,
                              size: 20,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      metaParts.join(' · '),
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
              if (widget.onRefresh != null)
                Tooltip(
                  message: '刷新',
                  child: IconButton(
                    icon: Icon(
                      RoseIcons.refresh,
                      size: 20,
                      color: colors.onSurfaceVariant,
                    ),
                    onPressed: widget.onRefresh,
                  ),
                ),
              if (widget.showFavoriteButton && widget.onToggleFavorite != null)
                Tooltip(
                  message: widget.isFavorite
                      ? MediaStationL10n.t('取消收藏')
                      : MediaStationL10n.t('收藏'),
                  child: IconButton(
                    icon: Icon(
                      widget.isFavorite ? RoseIcons.star : RoseIcons.starBorder,
                      size: 20,
                      color: widget.isFavorite
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                    onPressed: widget.onToggleFavorite,
                  ),
                ),
            ],
          ),
        ),
        if (_tracks.length > 6)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: RoseSearchField(
              controller: _filterController,
              hintText: isVideo ? '搜索分 P 标题…' : '搜索歌单内的歌名或歌手…',
              onChanged: (String v) {
                setState(() {
                  _filterQuery = v;
                });
              },
              onClear: () {
                setState(() {
                  _filterQuery = '';
                });
              },
            ),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
              ),
              child: visible.isEmpty
                  ? RoseEmptyState(
                      icon: RoseIcons.search,
                      title: isFiltering
                          ? '当前列表内未找到“${_filterQuery.trim()}”'
                          : '歌单暂无曲目',
                    )
                  : ListenableBuilder(
                      listenable: widget.requestService,
                      builder: (BuildContext context, Widget? _) {
                        final showLoadMore = !isFiltering &&
                            remaining.isNotEmpty &&
                            widget.onLoadMoreTracks != null;
                        return ListView.builder(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          itemCount: visible.length + (showLoadMore ? 1 : 0),
                          itemBuilder: (BuildContext context, int index) {
                            if (index >= visible.length) {
                              return Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 8),
                                child: Center(
                                  child: _loadingMore
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : TextButton(
                                          onPressed: _loadMore,
                                          child: Text(
                                            MediaStationL10n.trf(
                                              '加载更多（剩余 {count} 首）',
                                              <String, String>{
                                                'count': '${remaining.length}',
                                              },
                                            ),
                                          ),
                                        ),
                                ),
                              );
                            }
                            final track = visible[index];
                            final selected = !track.noCopyright &&
                                _selectedKeys
                                    .contains(RequestService.trackKeyFor(track));
                            return _SelectableTrackRow(
                              track: track,
                              selected: selected,
                              requestStatus:
                                  widget.requestService.statusOf(track),
                              showDivider: index > 0,
                              onToggle: () => _toggleTrack(track),
                              onQuickRequest: () {
                                widget.requestService.requestItem(track);
                              },
                            );
                          },
                        );
                      },
                    ),
            ),
          ),
        ),
        ListenableBuilder(
          listenable: widget.batchService,
          builder: (BuildContext context, Widget? _) {
            if (widget.batchService.isRunning &&
                widget.batchService.activeTask != null) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: BatchProgressBanner(
                  task: widget.batchService.activeTask!,
                  onStop: widget.batchService.cancel,
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      MediaStationL10n.trf(
                        '已选 {count} 首',
                        <String, String>{'count': '$selectedCount'},
                      ),
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _playableTracks.isEmpty ? null : _toggleSelectAll,
                    child: Text(
                      allSelected
                          ? MediaStationL10n.t('取消全选')
                          : MediaStationL10n.t('全选'),
                    ),
                  ),
                  const SizedBox(width: 4),
                  _OrderToggle(
                    shuffle: _shuffle,
                    onChanged: (bool value) {
                      setState(() {
                        _shuffle = value;
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: selectedCount == 0 ? null : _startSelected,
                    child: Text(MediaStationL10n.t('点播所选')),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

/// 批量任务进行中横幅（同时用于内页底部和对话框页签下方）。
class BatchProgressBanner extends StatelessWidget {
  const BatchProgressBanner({
    super.key,
    required this.task,
    required this.onStop,
  });

  final BatchTaskState task;
  final void Function() onStop;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    final double? progress = task.total > 0
        ? (task.phase == BatchPhase.preparing ? null : task.sent / task.total)
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    task.headlineText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${task.sent} / ${task.total}',
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                TextButton(
                  onPressed: onStop,
                  child: Text(MediaStationL10n.t('停止')),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: LinearProgressIndicator(value: progress),
            ),
            const SizedBox(height: 6),
            Text(
              MediaStationL10n.t('可以关闭窗口，点播会在后台继续。'),
              style: TextStyle(
                fontSize: 12,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectableTrackRow extends StatelessWidget {
  const _SelectableTrackRow({
    required this.track,
    required this.selected,
    required this.requestStatus,
    required this.showDivider,
    required this.onToggle,
    required this.onQuickRequest,
  });

  final MediaItem track;
  final bool selected;
  final String requestStatus;
  final bool showDivider;
  final void Function() onToggle;
  final void Function() onQuickRequest;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    final dur = formatDurationSec(track.durationSec);
    final subParts = <String>[];
    if (track.author.isNotEmpty) subParts.add(track.author);
    if (track.subtitle.isNotEmpty && track.subtitle != track.title) {
      subParts.add(track.subtitle);
    }
    final subText = subParts.join(' · ');
    final showVip = track.source == MediaSourceId.qq &&
        track.kind == MediaItemKind.song &&
        track.fee > 0;
    final isBusy = requestStatus == RequestStatus.busy;
    final isErr = requestStatus == RequestStatus.error;

    final Widget row = SizedBox(
      height: subText.isNotEmpty ? 54 : 46,
      child: Row(
        children: <Widget>[
          Checkbox(
            value: selected,
            onChanged: track.noCopyright ? null : (bool? _) => onToggle(),
          ),
          Expanded(
            child: InkWell(
              onTap: track.noCopyright ? null : onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                        if (showVip) ...<Widget>[
                          const SizedBox(width: 6),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.tertiaryContainer,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              child: Text(
                                'VIP',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: colors.onTertiaryContainer,
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (track.noCopyright) ...<Widget>[
                          const SizedBox(width: 6),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              child: Text(
                                MediaStationL10n.t('无版权'),
                                style: TextStyle(
                                  fontSize: 10,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subText.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 1),
                      Text(
                        subText,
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
            ),
          ),
          if (dur.isNotEmpty) ...<Widget>[
            const SizedBox(width: 6),
            Text(
              dur,
              style: TextStyle(
                fontSize: 12,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          if (!track.noCopyright) ...<Widget>[
            const SizedBox(width: 4),
            isBusy
                ? const SizedBox(
                    width: 34,
                    height: 34,
                    child: Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : Tooltip(
                    message: MediaStationL10n.trf(
                      '点播{title}',
                      <String, String>{'title': track.title},
                    ),
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          isErr ? RoseIcons.error : RoseIcons.playArrow,
                          size: 18,
                          color: isErr ? colors.error : colors.primary,
                        ),
                        onPressed: onQuickRequest,
                      ),
                    ),
                  ),
          ],
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (showDivider) Divider(height: 1, color: colors.outlineVariant),
        track.noCopyright ? Opacity(opacity: 0.5, child: row) : row,
      ],
    );
  }
}

class _OrderToggle extends StatelessWidget {
  const _OrderToggle({
    required this.shuffle,
    required this.onChanged,
  });

  final bool shuffle;
  final void Function(bool shuffle) onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _OrderOption(
              label: MediaStationL10n.t('顺序'),
              selected: !shuffle,
              onTap: () => onChanged(false),
            ),
            _OrderOption(
              label: MediaStationL10n.t('乱序'),
              selected: shuffle,
              onTap: () => onChanged(true),
            ),
          ],
        ),
      ),
    );
  }
}

class _OrderOption extends StatelessWidget {
  const _OrderOption({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final void Function() onTap;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return InkWell(
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected ? colors.secondaryContainer : Colors.transparent,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected
                  ? colors.onSecondaryContainer
                  : colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
