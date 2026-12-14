import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/favorite.dart';
import '../model/media_item.dart';
import '../services/favorites_store.dart';
import '../services/shuffle_controller.dart';
import '../sources/bilibili/bilibili_source.dart';
import '../sources/netease/netease_source.dart';
import '../sources/qq/qq_source.dart';

/// 收藏随机范围选择对话框（由 `host.ui.showModal` 承载，见 §5.9、§8）。
///
/// 支持切换权重（条目等权 / 曲目等权）、勾选收藏项、以及展开歌单/专辑单独勾选部分曲目。
class ShuffleRangeDialog extends StatefulWidget {
  const ShuffleRangeDialog({
    super.key,
    required this.favoritesStore,
    required this.shuffleController,
    required this.netease,
    required this.bilibili,
    this.qq,
  });

  final FavoritesStore favoritesStore;
  final ShuffleController shuffleController;
  final NeteaseSource netease;
  final BilibiliSource bilibili;
  final QqMusicSource? qq;

  @override
  State<ShuffleRangeDialog> createState() => _ShuffleRangeDialogState();
}

class _ShuffleRangeDialogState extends State<ShuffleRangeDialog> {
  late String _weight;
  final Set<String> _selectedKeys = <String>{};
  final Map<String, Set<String>> _selectedSubTracks = <String, Set<String>>{};
  final Map<String, List<MediaItem>> _expandedTracks = <String, List<MediaItem>>{};
  final Set<String> _loadingCollections = <String>{};
  late List<Favorite> _favorites;

  @override
  void initState() {
    super.initState();
    _favorites = widget.favoritesStore.query();
    final current = widget.shuffleController.selection;
    _weight = current.weight;
    if (current.items.isEmpty) {
      for (var i = 0; i < _favorites.length; i++) {
        _selectedKeys.add(_favorites[i].key);
      }
    } else {
      for (var i = 0; i < current.items.length; i++) {
        final sel = current.items[i];
        _selectedKeys.add(sel.key);
        if (sel.tracks != null && sel.tracks!.isNotEmpty) {
          _selectedSubTracks[sel.key] = Set<String>.from(sel.tracks!);
        }
      }
    }
  }

  Future<void> _toggleExpandCollection(Favorite fav) async {
    if (_expandedTracks.containsKey(fav.key)) {
      setState(() {
        _expandedTracks.remove(fav.key);
      });
      return;
    }
    if (_loadingCollections.contains(fav.key)) return;
    setState(() {
      _loadingCollections.add(fav.key);
    });
    try {
      final item = fav.toMediaItem();
      final detail = fav.platform == MediaSourceId.bilibili
          ? await widget.bilibili.drillDown(item)
          : (fav.platform == MediaSourceId.qq && widget.qq != null
              ? await widget.qq!.drillDown(item)
              : await widget.netease.drillDown(item));
      final playable =
          detail.tracks.where((MediaItem t) => !t.noCopyright).toList();
      widget.shuffleController.cacheCollectionTracks(fav.key, playable);
      if (!mounted) return;
      setState(() {
        _loadingCollections.remove(fav.key);
        _expandedTracks[fav.key] = playable;
        if (!_selectedSubTracks.containsKey(fav.key) &&
            _selectedKeys.contains(fav.key)) {
          _selectedSubTracks[fav.key] =
              playable.map((MediaItem t) => t.mediaId).toSet();
        }
      });
    } catch (e) {
      final errText = e.toString();
      if (!mounted) return;
      setState(() {
        _loadingCollections.remove(fav.key);
      });
      widget.shuffleController.host.ui.toast(errText);
    }
  }

  Future<void> _saveAndClose() async {
    final items = <ShuffleSelectedItem>[];
    for (var i = 0; i < _favorites.length; i++) {
      final fav = _favorites[i];
      if (!_selectedKeys.contains(fav.key)) continue;
      final sub = _selectedSubTracks[fav.key];
      final loaded = _expandedTracks[fav.key];
      List<String>? explicitTracks;
      if (sub != null && sub.isNotEmpty) {
        if (loaded == null || sub.length < loaded.length) {
          explicitTracks = sub.toList();
        }
      }
      items.add(ShuffleSelectedItem(key: fav.key, tracks: explicitTracks));
    }
    await widget.shuffleController.saveSelection(
      ShuffleSelection(weight: _weight, items: items),
    );
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: MediaStationL10n.notifier,
      builder: (BuildContext context, Widget? _) {
        final colors = RoseTheme.colorsOf(context);
        final allSelected =
            _favorites.isNotEmpty && _selectedKeys.length == _favorites.length;

        return SizedBox(
          height: 480,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: Row(
                  children: <Widget>[
                    Text(
                      MediaStationL10n.t('随机权重'),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(width: 10),
                    ChoiceChip(
                      label: Text(MediaStationL10n.t('按条目等权')),
                      selected: _weight == ShuffleWeight.entry,
                      onSelected: (bool v) {
                        if (v) {
                          setState(() {
                            _weight = ShuffleWeight.entry;
                          });
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    ChoiceChip(
                      label: Text(MediaStationL10n.t('按曲目等权')),
                      selected: _weight == ShuffleWeight.song,
                      onSelected: (bool v) {
                        if (v) {
                          setState(() {
                            _weight = ShuffleWeight.song;
                          });
                        }
                      },
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _favorites.isEmpty
                      ? RoseEmptyState(
                          icon: RoseIcons.starBorder,
                          title: MediaStationL10n.t(
                            '还没有收藏。在搜索结果上点星标，它们会出现在这里',
                          ),
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            itemCount: _favorites.length,
                            itemBuilder: (BuildContext context, int index) {
                              final fav = _favorites[index];
                              final checked = _selectedKeys.contains(fav.key);
                              final isCollection =
                                  fav.type == MediaItemKind.playlist ||
                                      fav.type == MediaItemKind.album;
                              final expanded = _expandedTracks[fav.key];
                              final loading =
                                  _loadingCollections.contains(fav.key);

                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  if (index > 0)
                                    Divider(
                                      height: 1,
                                      color: colors.outlineVariant,
                                    ),
                                  Row(
                                    children: <Widget>[
                                      Checkbox(
                                        value: checked,
                                        onChanged: (bool? v) {
                                          setState(() {
                                            if (v == true) {
                                              _selectedKeys.add(fav.key);
                                            } else {
                                              _selectedKeys.remove(fav.key);
                                            }
                                          });
                                        },
                                      ),
                                      Expanded(
                                        child: Text(
                                          fav.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            color: colors.onSurface,
                                          ),
                                        ),
                                      ),
                                      if (isCollection)
                                        loading
                                            ? const Padding(
                                                padding: EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                ),
                                                child: SizedBox(
                                                  width: 16,
                                                  height: 16,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  ),
                                                ),
                                              )
                                            : TextButton(
                                                onPressed: () =>
                                                    _toggleExpandCollection(
                                                  fav,
                                                ),
                                                child: Text(
                                                  expanded != null
                                                      ? MediaStationL10n.t('收起')
                                                      : MediaStationL10n.t(
                                                          '选曲',
                                                        ),
                                                ),
                                              ),
                                    ],
                                  ),
                                  if (expanded != null)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        left: 28,
                                        bottom: 6,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: _buildSubTrackRows(
                                          colors,
                                          fav.key,
                                          expanded,
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Row(
                  children: <Widget>[
                    TextButton(
                      onPressed: _favorites.isEmpty
                          ? null
                          : () {
                              setState(() {
                                if (allSelected) {
                                  _selectedKeys.clear();
                                } else {
                                  for (var i = 0; i < _favorites.length; i++) {
                                    _selectedKeys.add(_favorites[i].key);
                                  }
                                }
                              });
                            },
                      child: Text(
                        allSelected
                            ? MediaStationL10n.t('取消全选')
                            : MediaStationL10n.t('全选'),
                      ),
                    ),
                    const Expanded(child: SizedBox.shrink()),
                    FilledButton(
                      onPressed: _saveAndClose,
                      child: Text(MediaStationL10n.t('确定')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _buildSubTrackRows(
    RoseColors colors,
    String favKey,
    List<MediaItem> tracks,
  ) {
    final chosen = _selectedSubTracks[favKey] ?? <String>{};
    final out = <Widget>[];
    for (var i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      final isChosen = chosen.contains(t.mediaId);
      out.add(
        Row(
          children: <Widget>[
            Checkbox(
              value: isChosen,
              onChanged: (bool? v) {
                setState(() {
                  final next = Set<String>.from(chosen);
                  if (v == true) {
                    next.add(t.mediaId);
                    _selectedKeys.add(favKey);
                  } else {
                    next.remove(t.mediaId);
                  }
                  _selectedSubTracks[favKey] = next;
                });
              },
            ),
            Expanded(
              child: Text(
                t.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }
    return out;
  }
}
