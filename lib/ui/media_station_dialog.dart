import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/media_item.dart';
import '../services/batch_service.dart';
import '../services/favorites_store.dart';
import '../services/history_store.dart';
import '../services/request_service.dart';
import '../services/search_controller.dart';
import '../services/sync/sync_manager.dart';
import '../sources/bilibili/bilibili_source.dart';
import '../sources/bilibili/login.dart';
import '../sources/link_resolver.dart';
import '../sources/netease/netease_api.dart';
import '../sources/netease/netease_source.dart';
import '../sources/qq/qq_auth.dart';
import '../sources/qq/qq_source.dart';
import 'bilibili_login_dialog.dart';
import 'collection_page.dart';
import 'favorites_tab.dart';
import 'link_tab.dart';
import 'netease_login_dialog.dart';
import 'qq_login_dialog.dart';
import 'search_tab.dart';

/// 点歌台主对话框内容区（由宿主 `showRoseAdaptiveModal` 承载外壳）。
///
/// 包含“搜索”“收藏”“链接”三个页签，以及歌单/专辑/多 P 原地内页。
class MediaStationDialog extends StatefulWidget {
  const MediaStationDialog({
    super.key,
    required this.ctx,
    required this.netease,
    required this.bilibili,
    this.qq,
    required this.linkResolver,
    required this.requestService,
    required this.batchService,
    required this.historyStore,
    required this.favoritesStore,
    this.neteaseAuth,
    this.biliAuth,
    this.qqAuth,
    this.syncManager,
  });

  final RoseContext ctx;
  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;
  final LinkResolver linkResolver;
  final RequestService requestService;
  final BatchService batchService;
  final HistoryStore historyStore;
  final FavoritesStore favoritesStore;
  final NeteaseAuthStore? neteaseAuth;
  final BilibiliAuthStore? biliAuth;
  final QqAuthStore? qqAuth;
  final SyncManager? syncManager;

  @override
  State<MediaStationDialog> createState() => _MediaStationDialogState();
}

class _MediaStationDialogState extends State<MediaStationDialog> {
  late final MediaSearchController _searchController;
  int _tabIndex = 0;
  String? _pendingLink;
  MediaCollectionDetail? _activeCollection;
  bool _openingCollection = false;
  String _openingTitle = '';
  int _openSeq = 0;

  @override
  void initState() {
    super.initState();
    _searchController = MediaSearchController(
      netease: widget.netease,
      bilibili: widget.bilibili,
      qq: widget.qq,
    );
    widget.favoritesStore.ensureLoaded();
    widget.syncManager?.onDialogOpened();
  }

  @override
  void dispose() {
    widget.syncManager?.onDialogClosed();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _handleItemPrimaryTap(MediaItem item) async {
    if (item.kind == MediaItemKind.playlist ||
        item.kind == MediaItemKind.album) {
      await _openCollectionFor(item);
      return;
    }

    if (item.source == MediaSourceId.bilibili &&
        item.kind == MediaItemKind.video &&
        item.pageNumber == null &&
        !item.isKetang) {
      setState(() {
        _openingCollection = true;
      });
      try {
        final decision = await widget.bilibili.decide(item);
        if (!mounted) return;
        setState(() {
          _openingCollection = false;
        });
        if (decision.shouldOpenCollection && decision.collection != null) {
          setState(() {
            _activeCollection = decision.collection;
          });
          return;
        }
        if (decision.directItem != null) {
          await widget.requestService.requestItem(decision.directItem!);
        }
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _openingCollection = false;
        });
        widget.ctx.host.ui.toast(e.toString());
      }
      return;
    }

    try {
      await widget.requestService.requestItem(item);
    } catch (e) {
      if (!mounted) return;
      widget.ctx.host.ui.toast(e.toString());
    }
  }

  Future<void> _openCollectionFor(MediaItem item) async {
    final seq = ++_openSeq;
    setState(() {
      _openingCollection = true;
      _openingTitle = item.title;
    });
    try {
      final detail = item.source == MediaSourceId.bilibili
          ? await widget.bilibili.drillDown(item)
          : (item.source == MediaSourceId.qq && widget.qq != null
              ? await widget.qq!.drillDown(item)
              : await widget.netease.drillDown(item));
      if (!mounted || seq != _openSeq) return;
      setState(() {
        _openingCollection = false;
        _openingTitle = '';
        _activeCollection = detail;
      });
    } catch (e) {
      if (!mounted || seq != _openSeq) return;
      setState(() {
        _openingCollection = false;
        _openingTitle = '';
      });
      widget.ctx.host.ui.toast(e.toString());
    }
  }

  Widget _buildOpeningOverlay(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    final label = _openingTitle.isNotEmpty
        ? '正在加载《$_openingTitle》…'
        : '正在加载歌单曲目…';
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const CircularProgressIndicator(),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () {
              _openSeq++;
              setState(() {
                _openingCollection = false;
                _openingTitle = '';
              });
            },
            child: Text(MediaStationL10n.t('返回')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MediaStationL10n.notifier,
      builder: (BuildContext context, Widget? _) {
        return SizedBox(
          height: 540,
          child: _openingCollection
              ? _buildOpeningOverlay(context)
              : _activeCollection != null
                  ? ListenableBuilder(
                      listenable: widget.favoritesStore,
                      builder: (BuildContext context, Widget? _) {
                        final col = _activeCollection!;
                        final isQqDaily =
                            col.item.source == MediaSourceId.qq &&
                                col.item.mediaId ==
                                    QqMusicSource.dailyRecommendId;
                        return CollectionPage(
                          key: const Key('media_station_collection'),
                          detail: col,
                          requestService: widget.requestService,
                          batchService: widget.batchService,
                          showFavoriteButton: col.item.isFavoritable,
                          isFavorite: widget.favoritesStore.hasItem(col.item),
                          onToggleFavorite: () => _toggleFavorite(col.item),
                          onRefresh: isQqDaily
                              ? () => _openCollectionFor(
                                    QqMusicSource.dailyRecommendPlaceholder(),
                                  )
                              : null,
                          onBack: () {
                            setState(() {
                              _activeCollection = null;
                            });
                          },
                          onLoadMoreTracks:
                              col.item.source == MediaSourceId.netease
                                  ? (List<String> ids) {
                                      return widget.netease
                                          .loadTracksByIds(ids);
                                    }
                                  : null,
                        );
                      },
                    )
                  : Column(
                      key: const Key('media_station_tabs'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                          child: RoseTabBar(
                            selectedIndex: _tabIndex,
                            onChanged: (int index) {
                              setState(() {
                                _tabIndex = index;
                              });
                            },
                            items: <RoseTabItem>[
                              RoseTabItem(
                                label: MediaStationL10n.t('搜索'),
                                icon: RoseIcons.search,
                              ),
                              RoseTabItem(
                                label: MediaStationL10n.t('收藏'),
                                icon: RoseIcons.star,
                              ),
                              RoseTabItem(
                                label: MediaStationL10n.t('链接'),
                                icon: RoseIcons.link,
                              ),
                            ],
                          ),
                        ),
                        ListenableBuilder(
                          listenable: widget.batchService,
                          builder: (BuildContext context, Widget? _) {
                            if (!widget.batchService.isRunning ||
                                widget.batchService.activeTask == null) {
                              return const SizedBox.shrink();
                            }
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                              child: BatchProgressBanner(
                                task: widget.batchService.activeTask!,
                                onStop: widget.batchService.cancel,
                              ),
                            );
                          },
                        ),
                        Expanded(
                          child: _tabIndex == 0
                              ? ListenableBuilder(
                                  listenable: widget.favoritesStore,
                                  builder: (BuildContext context, Widget? _) {
                                    final neteaseAuth = widget.neteaseAuth;
                                    final biliAuth = widget.biliAuth;
                                    final qqAuth = widget.qqAuth;
                                    Widget buildWithQq(bool neIn, void Function()? onNe, bool biliIn, void Function()? onBili) {
                                      if (qqAuth == null) return _buildSearchTab(context, neIn, onNe, biliIn, onBili, false, null);
                                      return ListenableBuilder(
                                        listenable: qqAuth,
                                        builder: (BuildContext context, Widget? _) => _buildSearchTab(context, neIn, onNe, biliIn, onBili, qqAuth.isLoggedIn, () => _openQqLogin(context)),
                                      );
                                    }
                                    Widget buildWithBili(bool neIn, void Function()? onNe) {
                                      if (biliAuth == null) return buildWithQq(neIn, onNe, false, null);
                                      return ListenableBuilder(
                                        listenable: biliAuth,
                                        builder: (BuildContext context, Widget? _) => buildWithQq(neIn, onNe, biliAuth.isLoggedIn, () => _openBilibiliLogin(context)),
                                      );
                                    }
                                    if (neteaseAuth == null) return buildWithBili(false, null);
                                    return ListenableBuilder(
                                      listenable: neteaseAuth,
                                      builder: (BuildContext context, Widget? _) => buildWithBili(neteaseAuth.isLoggedIn, () => _openNeteaseLogin(context)),
                                    );
                                  },
                                )
                              : _tabIndex == 1
                                  ? FavoritesTab(
                                      key: const Key(
                                        'media_station_tab_favorites',
                                      ),
                                      favoritesStore: widget.favoritesStore,
                                      requestService: widget.requestService,
                                      onItemPrimaryTap: _handleItemPrimaryTap,
                                    )
                                  : LinkTab(
                                      key: const Key('media_station_tab_link'),
                                      resolver: widget.linkResolver,
                                      requestService: widget.requestService,
                                      historyStore: widget.historyStore,
                                      initialLink: _pendingLink,
                                      onOpenCollection:
                                          (MediaCollectionDetail detail) {
                                        setState(() {
                                          _activeCollection = detail;
                                        });
                                      },
                                    ),
                        ),
                      ],
                    ),
        );
      },
    );
  }

  Widget _buildSearchTab(
    BuildContext context,
    bool isNeteaseLoggedIn,
    void Function()? onTapNeteaseLogin,
    bool isBiliLoggedIn,
    void Function()? onTapBiliLogin,
    bool isQqLoggedIn,
    void Function()? onTapQqLogin,
  ) {
    final neAuth = widget.neteaseAuth;
    final bAuth = widget.biliAuth;
    return SearchTab(
      key: const Key('media_station_tab_search'),
      controller: _searchController,
      requestService: widget.requestService,
      isNeteaseLoggedIn: isNeteaseLoggedIn,
      onTapNeteaseLogin: onTapNeteaseLogin,
      onLoadMyNeteasePlaylists: neAuth == null ? null : () => _searchController.loadMyNeteasePlaylists(neAuth.userId),
      isBilibiliLoggedIn: isBiliLoggedIn,
      onTapBilibiliLogin: onTapBiliLogin,
      onLoadMyBiliFavorites: bAuth == null ? null : () => _searchController.loadMyBiliFavorites(mid: bAuth.account?.dedeUserId, uname: bAuth.uname),
      isQqLoggedIn: isQqLoggedIn,
      onTapQqLogin: onTapQqLogin,
      onOpenQqDailyRecommend: widget.qq == null
          ? null
          : () => _openCollectionFor(
                QqMusicSource.dailyRecommendPlaceholder(),
              ),
      showFavoriteButton: true,
      isFavoriteFn: (MediaItem item) => widget.favoritesStore.hasItem(item),
      onToggleFavorite: _toggleFavorite,
      onItemPrimaryTap: _handleItemPrimaryTap,
      onDetectLink: (String link) {
        setState(() {
          _pendingLink = link;
          _tabIndex = 2;
        });
      },
    );
  }

  Future<void> _openNeteaseLogin(BuildContext context) async {
    final auth = widget.neteaseAuth;
    if (auth == null) return;
    await widget.ctx.host.ui.showModal<void>(
      context,
      title: '登录网易云音乐',
      builder: (BuildContext _) => NeteaseLoginDialog(authStore: auth, api: widget.netease.api),
    );
  }

  Future<void> _openBilibiliLogin(BuildContext context) async {
    final auth = widget.biliAuth;
    if (auth == null) return;
    await widget.ctx.host.ui.showModal<void>(
      context,
      title: MediaStationL10n.t('登录哔哩哔哩'),
      builder: (BuildContext _) => BilibiliLoginDialog(
        authStore: auth,
        api: widget.bilibili.api,
      ),
    );
  }

  Future<void> _openQqLogin(BuildContext context) async {
    final auth = widget.qqAuth;
    if (auth == null) return;
    await widget.ctx.host.ui.showModal<void>(
      context,
      title: '登录 QQ 音乐',
      builder: (BuildContext _) => QqLoginDialog(
        authStore: auth,
      ),
    );
  }

  void _toggleFavorite(MediaItem item) {
    if (!item.isFavoritable) return;
    final added = widget.favoritesStore.toggle(item);
    widget.ctx.host.ui.toast(
      MediaStationL10n.trf(
        added ? '已收藏《{title}》' : '已取消收藏《{title}》',
        <String, String>{'title': item.title},
      ),
    );
  }
}
