import 'package:flutter/material.dart';
import 'package:rose_ext/rose_ext.dart';
import 'package:rose_ext/ui.dart';

import '../l10n.dart';
import '../model/media_item.dart';
import '../services/request_service.dart';

/// 搜索与收藏列表通用结果行（音频 56px / 40×40 封面；视频 64px / 72×44 横向缩略图）。
class MediaResultRow extends StatelessWidget {
  const MediaResultRow({
    super.key,
    required this.item,
    required this.requestStatus,
    required this.onPrimaryTap,
    this.showDivider = false,
    this.showKindBadge = false,
    this.showSourceBadge = false,
    this.showFavoriteButton = false,
    this.isFavorite = false,
    this.onToggleFavorite,
  });

  final MediaItem item;
  final String requestStatus;
  final void Function() onPrimaryTap;
  final bool showDivider;
  final bool showKindBadge;
  final bool showSourceBadge;
  final bool showFavoriteButton;
  final bool isFavorite;
  final void Function()? onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final colors = RoseTheme.colorsOf(context);
    final isVideoRow =
        item.isVideo || item.kind == MediaItemKind.video || item.kind == MediaItemKind.live;
    final rowHeight = isVideoRow ? 64.0 : 56.0;
    final thumbW = isVideoRow ? 72.0 : 40.0;
    final thumbH = isVideoRow ? 44.0 : 40.0;

    final subtitleParts = <String>[];
    if (item.author.isNotEmpty) subtitleParts.add(item.author);
    final durText = formatDurationSec(item.durationSec);
    if (durText.isNotEmpty) subtitleParts.add(durText);
    if (item.trackCount != null && item.trackCount! > 0) {
      subtitleParts.add(
        MediaStationL10n.trf(
          '{count} 首',
          <String, String>{'count': '${item.trackCount}'},
        ),
      );
    } else if (item.pageCount != null && item.pageCount! > 1) {
      subtitleParts.add(
        MediaStationL10n.trf(
          '共 {count}P',
          <String, String>{'count': '${item.pageCount}'},
        ),
      );
    }
    final subtitleText = subtitleParts.join(' · ');

    final Widget thumb = ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: thumbW,
        height: thumbH,
        child: item.coverUrl.isNotEmpty
            ? RoseCachedImage(
                url: item.coverUrl,
                width: thumbW,
                height: thumbH,
                borderRadius: BorderRadius.circular(8),
              )
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                ),
                child: Center(
                  child: Icon(
                    isVideoRow ? RoseIcons.videocam : RoseIcons.musicNote,
                    size: 18,
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
      ),
    );

    final Widget primaryAction = _buildPrimaryAction(colors);
    final showVip = item.source == MediaSourceId.qq &&
        item.kind == MediaItemKind.song &&
        item.fee > 0;
    final sourceLabel = _sourceLabel(item.source);

    final Widget mainContent = Row(
      children: <Widget>[
        thumb,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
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
                  if (showSourceBadge && sourceLabel.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 6),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        child: Text(
                          sourceLabel,
                          style: TextStyle(
                            fontSize: 10,
                            color: colors.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (showKindBadge) ...<Widget>[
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
                          _kindLabel(item.kind),
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (subtitleText.isNotEmpty) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  subtitleText,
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
      ],
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (showDivider) Divider(height: 1, color: colors.outlineVariant),
        SizedBox(
          height: rowHeight,
          child: Row(
            children: <Widget>[
              Expanded(
                child: item.isCollection
                    ? InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: onPrimaryTap,
                        child: SizedBox(
                          height: rowHeight,
                          child: mainContent,
                        ),
                      )
                    : mainContent,
              ),
              if (showFavoriteButton &&
                  item.isFavoritable &&
                  onToggleFavorite != null) ...<Widget>[
                Tooltip(
                  message: isFavorite
                      ? MediaStationL10n.t('取消收藏')
                      : MediaStationL10n.t('收藏'),
                  child: IconButton(
                    icon: Icon(
                      isFavorite ? RoseIcons.star : RoseIcons.starBorder,
                      size: 18,
                      color: isFavorite ? colors.primary : colors.onSurfaceVariant,
                    ),
                    onPressed: onToggleFavorite,
                  ),
                ),
              ],
              const SizedBox(width: 4),
              primaryAction,
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPrimaryAction(RoseColors colors) {
    if (requestStatus == RequestStatus.busy) {
      return const SizedBox(
        width: 40,
        height: 40,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    // 多 P 视频：显示“选集”按钮
    if (item.kind == MediaItemKind.video &&
        item.pageCount != null &&
        item.pageCount! > 1 &&
        item.pageNumber == null) {
      return OutlinedButton(
        onPressed: onPrimaryTap,
        child: Text(MediaStationL10n.t('选集')),
      );
    }

    // 歌单或专辑：显示进入内页箭头按钮
    if (item.kind == MediaItemKind.playlist ||
        item.kind == MediaItemKind.album) {
      return Tooltip(
        message: MediaStationL10n.trf(
          '打开{title}',
          <String, String>{'title': item.title},
        ),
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
                RoseIcons.chevronRight,
                size: 18,
                color: colors.onSurface,
              ),
              onPressed: onPrimaryTap,
            ),
          ),
        ),
      );
    }

    // 可直接点播条目：40px 实心圆形点播按钮
    final isErr = requestStatus == RequestStatus.error;
    return Tooltip(
      message: MediaStationL10n.trf(
        '点播{title}',
        <String, String>{'title': item.title},
      ),
      child: SizedBox(
        width: 40,
        height: 40,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: isErr ? colors.errorContainer : colors.primary,
            borderRadius: BorderRadius.circular(999),
          ),
          child: IconButton(
            icon: Icon(
              isErr ? RoseIcons.error : RoseIcons.playArrow,
              size: 18,
              color: isErr ? colors.onErrorContainer : colors.onPrimary,
            ),
            onPressed: onPrimaryTap,
          ),
        ),
      ),
    );
  }

  static String _kindLabel(String kind) {
    if (kind == MediaItemKind.playlist) return MediaStationL10n.t('歌单');
    if (kind == MediaItemKind.album) return MediaStationL10n.t('专辑');
    if (kind == MediaItemKind.video || kind == MediaItemKind.mv) {
      return MediaStationL10n.t('视频');
    }
    if (kind == MediaItemKind.live) return MediaStationL10n.t('直播');
    return MediaStationL10n.t('单曲');
  }

  static String _sourceLabel(String source) {
    if (source == MediaSourceId.netease) return MediaStationL10n.t('网易云');
    if (source == MediaSourceId.bilibili) return 'B站';
    if (source == MediaSourceId.qq) return 'QQ';
    return '';
  }
}
