/// 网易云歌词显示选项常量（与设置 `lyricOption` 一致）。
abstract final class LyricOption {
  static const String off = 'off';
  static const String original = 'original';
  static const String translated = 'translated';
  static const String both = 'both';
}

/// 网易云原文歌词与翻译歌词合并工具（见 07-media-station.md 第 4.1 节）。
abstract final class NeteaseLyricMerge {
  static final RegExp _timeTagRegex = RegExp(r'\[(\d{1,3}:\d{2}(?:\.\d{1,3})?)\]');

  /// 按 [option] 合并 [original] 与 [translated]：
  /// - `off`：始终返回 `null`；
  /// - `original`：返回原文（为空则 `null`）；
  /// - `translated`：优先译文，无译文时退回原文；
  /// - `both`（默认）：原文每一行若译文有时间戳完全相同的行，则在行尾追加 ` | 译文`。
  static String? merge({
    required String option,
    required String original,
    required String translated,
  }) {
    if (option == LyricOption.off) {
      return null;
    }

    final orig = original.trim();
    final trans = translated.trim();

    if (option == LyricOption.original) {
      return orig.isEmpty ? null : orig;
    }

    if (option == LyricOption.translated) {
      if (trans.isNotEmpty) return trans;
      return orig.isEmpty ? null : orig;
    }

    // both
    if (orig.isEmpty) {
      return trans.isEmpty ? null : trans;
    }
    if (trans.isEmpty) {
      return orig;
    }

    final transByTag = _indexByTimestamp(trans);
    if (transByTag.isEmpty) {
      return orig;
    }

    final origLines = orig.replaceAll('\r\n', '\n').split('\n');
    final out = <String>[];
    for (var i = 0; i < origLines.length; i++) {
      final line = origLines[i];
      final matches = _timeTagRegex.allMatches(line).toList();
      if (matches.isEmpty) {
        out.add(line);
        continue;
      }

      // 取最后一个时间戳之后的正文
      final lastMatch = matches.last;
      final body = line.substring(lastMatch.end).trim();
      if (body.isEmpty) {
        out.add(line);
        continue;
      }

      if (matches.length == 1) {
        final tag = matches.first.group(0)!;
        final tText = transByTag[tag];
        if (tText != null && tText.isNotEmpty) {
          out.add('$line | $tText');
        } else {
          out.add(line);
        }
      } else {
        // 多时间戳行拆开逐一匹配，避免漏掉不同时间点对应的译文
        for (var j = 0; j < matches.length; j++) {
          final tag = matches[j].group(0)!;
          final tText = transByTag[tag];
          if (tText != null && tText.isNotEmpty) {
            out.add('$tag$body | $tText');
          } else {
            out.add('$tag$body');
          }
        }
      }
    }

    return out.join('\n');
  }

  static Map<String, String> _indexByTimestamp(String lrc) {
    final map = <String, String>{};
    final lines = lrc.replaceAll('\r\n', '\n').split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final matches = _timeTagRegex.allMatches(line).toList();
      if (matches.isEmpty) continue;
      final body = line.substring(matches.last.end).trim();
      if (body.isEmpty) continue;
      for (var j = 0; j < matches.length; j++) {
        final tag = matches[j].group(0)!;
        map[tag] = body;
      }
    }
    return map;
  }
}
