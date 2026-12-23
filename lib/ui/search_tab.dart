import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/media_item.dart';
import '../services/request_service.dart';
import '../services/search_controller.dart';
import '../sources/link_resolver.dart';
import 'result_row.dart';

/// 搜索页签：搜索框、网易云/哔哩哔哩切换、类型筛选、分页列表与空状态（见 §5.1、§7）。
class SearchTab extends StatefulWidget {
  const SearchTab({
    super.key,
    required this.controller,
    required this.requestService,
    required this.onItemPrimaryTap,
    required this.onDetectLink,
    this.isNeteaseLoggedIn = false,
    this.onTapNeteaseLogin,
    this.onLoadMyNeteasePlaylists,
    this.isBilibiliLoggedIn = false,
    this.onTapBilibiliLogin,
    this.onLoadMyBiliFavorites,
    this.isQqLoggedIn = false,
    this.onTapQqLogin,
    this.onOpenQqDailyRecommend,
    this.showFavoriteButton = false,
    this.isFavoriteFn,
    this.onToggleFavorite,
  });

  final MediaSearchController controller;
  final RequestService requestService;
  final void Function(MediaItem item) onItemPrimaryTap;
  final void Function(String linkText) onDetectLink;
  final bool isNeteaseLoggedIn;
  final void Function()? onTapNeteaseLogin;
  final void Function()? onLoadMyNeteasePlaylists;
  final bool isBilibiliLoggedIn;
  final void Function()? onTapBilibiliLogin;
  final void Function()? onLoadMyBiliFavorites;
  final bool isQqLoggedIn;
  final void Function()? onTapQqLogin;
  final void Function()? onOpenQqDailyRecommend;
  final bool showFavoriteButton;
  final bool Function(MediaItem item)? isFavoriteFn;
  final void Function(MediaItem item)? onToggleFavorite;

  @override
  State<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<SearchTab> {
  late final TextEditingController _inputController;

  @override
  void initState() {
    super.initState();
    _inputController = TextEditingController(text: widget.controller.keyword);
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _handleInputChanged(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    if (LinkResolver.looksLikeBilibiliInput(trimmed) &&
        widget.controller.source != MediaSourceId.bilibili) {
      widget.controller.setSource(MediaSourceId.bilibili);
    }
  }

  void _handleSubmit(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    if (LinkResolver.looksLikeSupportedLink(trimmed)) {
      widget.onDetectLink(trimmed);
      return;
    }
    if (LinkResolver.looksLikeBilibiliInput(trimmed) &&
        widget.controller.source != MediaSourceId.bilibili) {
      widget.controller.setSource(MediaSourceId.bilibili);
    }
    widget.controller.search(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (BuildContext context, Widget? _) {
        final ctrl = widget.controller;
        final isNetease = ctrl.source == MediaSourceId.netease;
        final isBili = ctrl.source == MediaSourceId.bilibili;
        final isQq = ctrl.source == MediaSourceId.qq;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: RoseSearchField(
                controller: _inputController,
                autofocus: true,
                hintText: isBili
                    ? MediaStationL10n.t('搜索，或粘贴链接、BV 号')
                    : MediaStationL10n.t('搜索，或粘贴链接'),
                onChanged: _handleInputChanged,
                onSubmitted: _handleSubmit,
                onClear: () => ctrl.search(''),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Row(
                children: <Widget>[
                  _SourceSegment(
                    source: ctrl.source,
                    onChanged: (String s) {
                      ctrl.setSource(s);
                    },
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: _buildQuickActions(
                          ctrl,
                          isNetease: isNetease,
                          isBili: isBili,
                          isQq: isQq,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ctrl.isPersonalListMode
                  ? _buildPersonalListBar(colors, ctrl)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: _buildTypeChips(ctrl),
                      ),
                    ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _buildBody(colors, ctrl),
              ),
            ),
            if (isNetease && !widget.isNeteaseLoggedIn && widget.onTapNeteaseLogin != null)
              _buildNeteaseUnloggedHint(colors),
            if (isBili && !widget.isBilibiliLoggedIn)
              _buildUnloggedHint(colors),
            if (isQq && !widget.isQqLoggedIn)
              _buildQqUnloggedHint(colors),
            if (ctrl.hasSearched && ctrl.currentPageItems.isNotEmpty)
              _buildPagination(colors, ctrl),
          ],
        );
      },
    );
  }

  List<Widget> _buildQuickActions(
    MediaSearchController ctrl, {
    required bool isNetease,
    required bool isBili,
    required bool isQq,
  }) {
    final actions = <Widget>[];
    if (isNetease &&
        widget.isNeteaseLoggedIn &&
        widget.onLoadMyNeteasePlaylists != null) {
      actions.add(
        FilledButton.tonal(
          onPressed: ctrl.loading ? null : widget.onLoadMyNeteasePlaylists,
          child: const Text('我的歌单'),
        ),
      );
    }
    if (isBili &&
        widget.isBilibiliLoggedIn &&
        widget.onLoadMyBiliFavorites != null) {
      actions.add(
        FilledButton.tonal(
          onPressed: ctrl.loading ? null : widget.onLoadMyBiliFavorites,
          child: const Text('我的收藏'),
        ),
      );
    }
    if (isQq && widget.isQqLoggedIn) {
      actions.add(
        FilledButton.tonal(
          onPressed: ctrl.loading ? null : ctrl.loadMyQqPlaylists,
          child: const Text('我的歌单'),
        ),
      );
      if (widget.onOpenQqDailyRecommend != null) {
        actions.add(const SizedBox(width: 6));
        actions.add(
          FilledButton.tonal(
            onPressed: ctrl.loading ? null : widget.onOpenQqDailyRecommend,
            child: const Text('每日推荐'),
          ),
        );
      }
    }
    return actions;
  }

  Widget _buildPersonalListBar(RoseColors colors, MediaSearchController ctrl) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: <Widget>[
            Icon(
              RoseIcons.libraryMusic,
              size: 16,
              color: colors.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                ctrl.loading
                    ? '${ctrl.listModeLabel} · 加载中…'
                    : '${ctrl.listModeLabel} · 共 ${ctrl.totalCount} 项',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurface,
                ),
              ),
            ),
            Tooltip(
              message: '刷新',
              child: IconButton(
                icon: Icon(
                  RoseIcons.refresh,
                  size: 16,
                  color: colors.onSurfaceVariant,
                ),
                onPressed: ctrl.loading ? null : ctrl.retry,
              ),
            ),
            TextButton(
              onPressed: ctrl.clearPersonalList,
              child: const Text('返回搜索'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildTypeChips(MediaSearchController ctrl) {
    final specs = ctrl.source == MediaSourceId.bilibili
        ? const <List<String>>[
            <String>[MediaItemKind.video, '视频'],
            <String>[MediaItemKind.live, '直播'],
          ]
        : (ctrl.source == MediaSourceId.qq
            ? const <List<String>>[
                <String>[MediaItemKind.song, '单曲'],
                <String>[MediaItemKind.playlist, '歌单'],
                <String>[MediaItemKind.mv, 'MV'],
              ]
            : const <List<String>>[
                <String>[MediaItemKind.song, '单曲'],
                <String>[MediaItemKind.album, '专辑'],
                <String>[MediaItemKind.playlist, '歌单'],
                <String>[MediaItemKind.mv, 'MV'],
              ]);

    final out = <Widget>[];
    for (var i = 0; i < specs.length; i++) {
      final kind = specs[i][0];
      final label = MediaStationL10n.t(specs[i][1]);
      if (i > 0) out.add(const SizedBox(width: 6));
      out.add(
        ChoiceChip(
          label: Text(label),
          selected: ctrl.kind == kind,
          onSelected: (bool selected) {
            if (selected) ctrl.setKind(kind);
          },
        ),
      );
    }
    return out;
  }

  Widget _buildBody(RoseColors colors, MediaSearchController ctrl) {
    if (ctrl.loading && ctrl.currentPageItems.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (ctrl.error != null) {
      return RoseEmptyState(
        icon: RoseIcons.warning,
        title: ctrl.error!,
        action: OutlinedButton(
          onPressed: ctrl.retry,
          child: Text(MediaStationL10n.t('重试')),
        ),
      );
    }

    if (!ctrl.hasSearched) {
      final quickButtons = _buildQuickActions(
        ctrl,
        isNetease: ctrl.source == MediaSourceId.netease,
        isBili: ctrl.source == MediaSourceId.bilibili,
        isQq: ctrl.source == MediaSourceId.qq,
      );
      return RoseEmptyState(
        icon: RoseIcons.search,
        title: MediaStationL10n.t('搜索歌曲、专辑、歌单或 MV，也可以直接粘贴链接'),
        action: quickButtons.isEmpty
            ? null
            : Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: quickButtons,
              ),
      );
    }

    final items = ctrl.currentPageItems;
    if (items.isEmpty) {
      return RoseEmptyState(
        icon: ctrl.isPersonalListMode ? RoseIcons.libraryMusic : RoseIcons.search,
        title: ctrl.isPersonalListMode
            ? '暂未拉取到个人歌单或收藏内容'
            : MediaStationL10n.trf(
                '没有找到“{keyword}”。换个关键词，或换一个来源试试',
                <String, String>{'keyword': ctrl.keyword},
              ),
        action: ctrl.isPersonalListMode
            ? OutlinedButton(
                onPressed: ctrl.retry,
                child: Text(MediaStationL10n.t('重试')),
              )
            : null,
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
            itemCount: items.length,
            itemBuilder: (BuildContext context, int index) {
              final item = items[index];
              final fav = widget.isFavoriteFn != null
                  ? widget.isFavoriteFn!(item)
                  : false;
              return MediaResultRow(
                item: item,
                requestStatus: widget.requestService.statusOf(item),
                showDivider: index > 0,
                showFavoriteButton: widget.showFavoriteButton,
                isFavorite: fav,
                onToggleFavorite: widget.onToggleFavorite == null
                    ? null
                    : () => widget.onToggleFavorite!(item),
                onPrimaryTap: () => widget.onItemPrimaryTap(item),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildNeteaseUnloggedHint(RoseColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: DecoratedBox(
        decoration: BoxDecoration(color: colors.tertiaryContainer, borderRadius: BorderRadius.circular(12)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: <Widget>[
            Icon(RoseIcons.info, size: 16, color: colors.onTertiaryContainer),
            const SizedBox(width: 8),
            Expanded(child: Text('未登录网易云音乐，登录后可直接拉取个人与收藏歌单。', style: TextStyle(fontSize: 12, color: colors.onTertiaryContainer))),
            TextButton(onPressed: widget.onTapNeteaseLogin, child: Text(MediaStationL10n.t('去登录'))),
          ]),
        ),
      ),
    );
  }

  Widget _buildUnloggedHint(RoseColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.tertiaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: <Widget>[
              Icon(
                RoseIcons.warning,
                size: 16,
                color: colors.onTertiaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  MediaStationL10n.t('未登录哔哩哔哩，最高 480P。'),
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onTertiaryContainer,
                  ),
                ),
              ),
              if (widget.onTapBilibiliLogin != null)
                TextButton(
                  onPressed: widget.onTapBilibiliLogin,
                  child: Text(MediaStationL10n.t('去登录')),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQqUnloggedHint(RoseColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.tertiaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: <Widget>[
              Icon(
                RoseIcons.warning,
                size: 16,
                color: colors.onTertiaryContainer,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '未登录 QQ 音乐，会员曲目受限且无法同步个人歌单。',
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onTertiaryContainer,
                  ),
                ),
              ),
              if (widget.onTapQqLogin != null)
                TextButton(
                  onPressed: widget.onTapQqLogin,
                  child: Text(MediaStationL10n.t('去登录')),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPagination(RoseColors colors, MediaSearchController ctrl) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              MediaStationL10n.trf(
                '第 {page} / {total} 页',
                <String, String>{
                  'page': '${ctrl.page}',
                  'total': '${ctrl.totalPages}',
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
              onPressed: ctrl.canGoPrev ? ctrl.prevPage : null,
            ),
          ),
          Tooltip(
            message: MediaStationL10n.t('下一页'),
            child: IconButton(
              icon: const Icon(RoseIcons.chevronRight, size: 18),
              onPressed: ctrl.canGoNext ? ctrl.nextPage : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceSegment extends StatelessWidget {
  const _SourceSegment({
    required this.source,
    required this.onChanged,
  });

  final String source;
  final void Function(String source) onChanged;

  Widget _buildSegmentItem(
    RoseColors colors,
    String id,
    String label,
  ) {
    final selected = source == id;
    return InkWell(
      onTap: () => onChanged(id),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        color: selected ? colors.secondaryContainer : Colors.transparent,
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected
                ? colors.onSecondaryContainer
                : colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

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
            _buildSegmentItem(
              colors,
              MediaSourceId.netease,
              MediaStationL10n.t('网易云'),
            ),
            _buildSegmentItem(
              colors,
              MediaSourceId.bilibili,
              MediaStationL10n.t('哔哩哔哩'),
            ),
            _buildSegmentItem(
              colors,
              MediaSourceId.qq,
              'QQ 音乐',
            ),
          ],
        ),
      ),
    );
  }
}
