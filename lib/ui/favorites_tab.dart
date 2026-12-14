import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/favorite.dart';
import '../model/media_item.dart';
import '../services/favorites_store.dart';
import '../services/request_service.dart';
import 'result_row.dart';

/// 收藏页签（07-media-station.md §5.7，设计图“收藏与链接”）。
///
/// 按类型筛选（全部 / 单曲 / 歌单与专辑 / 视频），每页 10 条；
/// 单曲与视频直接点播，歌单与专辑进入内页。
class FavoritesTab extends StatefulWidget {
  const FavoritesTab({
    super.key,
    required this.favoritesStore,
    required this.requestService,
    required this.onItemPrimaryTap,
  });

  final FavoritesStore favoritesStore;
  final RequestService requestService;
  final void Function(MediaItem item) onItemPrimaryTap;

  @override
  State<FavoritesTab> createState() => _FavoritesTabState();
}

class _FavoritesTabState extends State<FavoritesTab> {
  static const int _pageSize = 10;

  String _filterGroup = FavoriteFilterGroup.all;
  int _page = 1;

  @override
  void initState() {
    super.initState();
    widget.favoritesStore.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return ListenableBuilder(
      listenable: widget.favoritesStore,
      builder: (BuildContext context, Widget? _) {
        final totalActive = widget.favoritesStore.activeCount;
        final filtered = widget.favoritesStore.query(filterGroup: _filterGroup);
        final totalPages = filtered.isEmpty
            ? 1
            : ((filtered.length + _pageSize - 1) ~/ _pageSize);
        final safePage = _page > totalPages ? totalPages : (_page < 1 ? 1 : _page);
        final start = (safePage - 1) * _pageSize;
        final end = start + _pageSize > filtered.length
            ? filtered.length
            : start + _pageSize;
        final pageItems = start < filtered.length
            ? filtered.sublist(start, end)
            : const <Favorite>[];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: _buildFilterChips(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    MediaStationL10n.trf(
                      '{count} 项',
                      <String, String>{'count': '${filtered.length}'},
                    ),
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _buildBody(colors, totalActive, pageItems),
              ),
            ),
            if (filtered.isNotEmpty)
              _buildPagination(colors, safePage, totalPages),
          ],
        );
      },
    );
  }

  List<Widget> _buildFilterChips() {
    const specs = <List<String>>[
      <String>[FavoriteFilterGroup.all, '全部'],
      <String>[FavoriteFilterGroup.song, '单曲'],
      <String>[FavoriteFilterGroup.collection, '歌单与专辑'],
      <String>[FavoriteFilterGroup.video, '视频'],
    ];
    final out = <Widget>[];
    for (var i = 0; i < specs.length; i++) {
      final group = specs[i][0];
      final label = MediaStationL10n.t(specs[i][1]);
      if (i > 0) out.add(const SizedBox(width: 6));
      out.add(
        ChoiceChip(
          label: Text(label),
          selected: _filterGroup == group,
          onSelected: (bool selected) {
            if (!selected) return;
            setState(() {
              _filterGroup = group;
              _page = 1;
            });
          },
        ),
      );
    }
    return out;
  }

  Widget _buildBody(
    RoseColors colors,
    int totalActive,
    List<Favorite> pageItems,
  ) {
    if (totalActive == 0) {
      return RoseEmptyState(
        icon: RoseIcons.starBorder,
        title: MediaStationL10n.t('还没有收藏。在搜索结果上点星标，它们会出现在这里'),
      );
    }

    if (pageItems.isEmpty) {
      return RoseEmptyState(
        icon: RoseIcons.starBorder,
        title: MediaStationL10n.t('当前分类下还没有收藏'),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: ListenableBuilder(
        listenable: widget.requestService,
        builder: (BuildContext context, Widget? _) {
          return ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            itemCount: pageItems.length,
            itemBuilder: (BuildContext context, int index) {
              final fav = pageItems[index];
              final item = fav.toMediaItem();
              return MediaResultRow(
                item: item,
                requestStatus: widget.requestService.statusOf(item),
                showDivider: index > 0,
                showKindBadge: true,
                showFavoriteButton: true,
                isFavorite: true,
                onToggleFavorite: () {
                  widget.favoritesStore.remove(fav.key);
                },
                onPrimaryTap: () => widget.onItemPrimaryTap(item),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildPagination(RoseColors colors, int page, int totalPages) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              MediaStationL10n.trf(
                '第 {page} / {total} 页',
                <String, String>{
                  'page': '$page',
                  'total': '$totalPages',
                },
              ),
              style: TextStyle(
                fontSize: 12,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          Tooltip(
            message: MediaStationL10n.t('上一页'),
            child: IconButton(
              icon: const Icon(RoseIcons.arrowBack, size: 18),
              onPressed: page > 1
                  ? () {
                      setState(() {
                        _page = page - 1;
                      });
                    }
                  : null,
            ),
          ),
          Tooltip(
            message: MediaStationL10n.t('下一页'),
            child: IconButton(
              icon: const Icon(RoseIcons.chevronRight, size: 18),
              onPressed: page < totalPages
                  ? () {
                      setState(() {
                        _page = page + 1;
                      });
                    }
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
