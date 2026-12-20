import 'dart:typed_data';

/// MP4 头部音轨检查结果状态常量（兼容 dart_eval，不使用 enum）。
abstract final class MvHeaderStatus {
  static const int noAudio = 0;
  static const int hasAudio = 1;
  static const int needMoreData = 2;
}

/// MP4 头部检查结果：当 `moov` 被截断时附带其起始与结束字节位置以便二次 Range 补拉。
class MvHeaderProbe {
  const MvHeaderProbe({
    required this.status,
    this.moovOffset,
    this.moovEnd,
  });

  final int status;
  final int? moovOffset;
  final int? moovEnd;
}

// ISO BMFF box lengths include the header. Only inspect metadata, never
// interpret bytes from mdat as track descriptors.
int _word(Uint8List bytes, int offset) =>
    bytes[offset] * 16777216 +
    bytes[offset + 1] * 65536 +
    bytes[offset + 2] * 256 +
    bytes[offset + 3];

/// 解析一个 ISO BMFF box 的头长度和结束位置；无效 box 返回 null。
/// 返回 `[headerLen, boxEnd]`，`boxEnd == -1` 表示延伸到文件尾或超出 32 位范围。
List<int>? _readBoxBounds(Uint8List bytes, int offset, int end) {
  if (offset + 8 > end) return null;
  final rawSize = _word(bytes, offset);
  if (rawSize == 0) {
    return <int>[8, -1];
  }
  if (rawSize == 1) {
    if (offset + 16 > end) return null;
    final hi = _word(bytes, offset + 8);
    final lo = _word(bytes, offset + 12);
    if (hi > 0) {
      return <int>[16, -1];
    }
    if (lo < 16) return null;
    return <int>[16, offset + lo];
  }
  if (rawSize < 8) return null;
  return <int>[8, offset + rawSize];
}

bool _audioHandler(Uint8List bytes, int start, int end, int depth) {
  var offset = start;
  while (offset + 8 <= end) {
    final bounds = _readBoxBounds(bytes, offset, end);
    if (bounds == null) return false;
    final headerLen = bounds[0];
    final boxEnd = bounds[1];
    final type = _word(bytes, offset + 4);
    final limit = (boxEnd < 0 || boxEnd > end) ? end : boxEnd;
    if (depth == 3 &&
        type == 0x68646c72 && // hdlr
        offset + headerLen + 12 <= limit &&
        _word(bytes, offset + headerLen + 8) == 0x736f756e) {
      return true; // soun
    }
    if ((depth == 0 && type == 0x6d6f6f76) || // moov
        (depth == 1 && type == 0x7472616b) || // trak
        (depth == 2 && type == 0x6d646961)) {
      // mdia
      if (_audioHandler(bytes, offset + headerLen, limit, depth + 1)) {
        return true;
      }
    }
    if (boxEnd < 0 || boxEnd <= offset || boxEnd > end) break;
    offset = boxEnd;
  }
  return false;
}

/// 精细探测 MP4 前缀切片：区分「确认有音轨」「确认无音轨/非 MP4」「moov 位于尾部或被截断需补拉」。
MvHeaderProbe inspectMvHeader(Uint8List bytes) {
  if (bytes.length < 24 || _word(bytes, 4) != 0x66747970) {
    return const MvHeaderProbe(status: MvHeaderStatus.noAudio);
  }
  var offset = 0;
  final end = bytes.length;
  var sawCompleteMoov = false;
  while (offset + 8 <= end) {
    final bounds = _readBoxBounds(bytes, offset, end);
    if (bounds == null) {
      if (offset > 0 && offset + 16 > end && _word(bytes, offset) == 1) {
        return const MvHeaderProbe(status: MvHeaderStatus.needMoreData);
      }
      return const MvHeaderProbe(status: MvHeaderStatus.noAudio);
    }
    final headerLen = bounds[0];
    final boxEnd = bounds[1];
    final type = _word(bytes, offset + 4);
    final limit = (boxEnd < 0 || boxEnd > end) ? end : boxEnd;
    if (type == 0x6d6f6f76) {
      // moov
      if (_audioHandler(bytes, offset + headerLen, limit, 1)) {
        return const MvHeaderProbe(status: MvHeaderStatus.hasAudio);
      }
      if (boxEnd < 0 || boxEnd > end) {
        return MvHeaderProbe(
          status: MvHeaderStatus.needMoreData,
          moovOffset: offset,
          moovEnd: boxEnd > 0 ? boxEnd : null,
        );
      }
      sawCompleteMoov = true;
    }
    if (boxEnd < 0 || boxEnd > end) {
      // 若已完整解析过 moov 且无音轨，直接判无音轨；否则 moov 可能位于文件尾部
      return MvHeaderProbe(
        status: sawCompleteMoov
            ? MvHeaderStatus.noAudio
            : MvHeaderStatus.needMoreData,
      );
    }
    if (boxEnd <= offset) {
      return const MvHeaderProbe(status: MvHeaderStatus.noAudio);
    }
    offset = boxEnd;
  }
  return MvHeaderProbe(
    status: sawCompleteMoov
        ? MvHeaderStatus.noAudio
        : MvHeaderStatus.needMoreData,
  );
}

/// 校验从 `moov` 起始位置直接拉取的切片是否包含音轨（用于大 `moov` 二次补拉）。
bool hasMoovBoxAudio(Uint8List bytes) {
  if (bytes.length < 16 || _word(bytes, 4) != 0x6d6f6f76) return false;
  return _audioHandler(bytes, 0, bytes.length, 0);
}

bool _isKnownMoovChild(int type) =>
    type == 0x6d766864 || // mvhd
    type == 0x7472616b || // trak
    type == 0x75647461 || // udta
    type == 0x696f6473 || // iods
    type == 0x6d766578 || // mvex
    type == 0x6d657461; // meta

/// 在文件尾部切片中定位结构合法的 `moov` box 并校验其音轨（用于 `mdat` 在前的非 faststart MP4）。
bool hasTailMoovAudio(Uint8List bytes) {
  final end = bytes.length;
  if (end < 24) return false;
  for (var pos = 4; pos + 12 <= end; pos++) {
    if (bytes[pos] != 0x6d ||
        bytes[pos + 1] != 0x6f ||
        bytes[pos + 2] != 0x6f ||
        bytes[pos + 3] != 0x76) {
      continue;
    }
    final boxStart = pos - 4;
    final bounds = _readBoxBounds(bytes, boxStart, end);
    if (bounds == null) continue;
    final headerLen = bounds[0];
    final boxEnd = bounds[1];
    // 要求 moov 至少完整落在尾部切片内，避免把 mdat 随机字节误认成 moov
    if (boxEnd < 0 || boxEnd > end || boxEnd - boxStart < headerLen + 16) {
      continue;
    }
    final firstChildOffset = boxStart + headerLen;
    final firstChildBounds = _readBoxBounds(bytes, firstChildOffset, boxEnd);
    if (firstChildBounds == null) continue;
    final firstChildType = _word(bytes, firstChildOffset + 4);
    if (!_isKnownMoovChild(firstChildType)) continue;
    if (_audioHandler(bytes, firstChildOffset, boxEnd, 1)) {
      return true;
    }
  }
  return false;
}

bool hasMvAudio(Uint8List bytes) =>
    inspectMvHeader(bytes).status == MvHeaderStatus.hasAudio;

bool hasSongAudio(Uint8List bytes) {
  if (bytes.length < 16) return false;
  if (_word(bytes, 0) == 0x664c6143 || // fLaC
      _word(bytes, 0) == 0x4f676753 || // OggS
      _word(bytes, 0) == 0x52494646 || // RIFF (WAV)
      _word(bytes, 4) == 0x66747970) {
    return true; // FLAC, Ogg, WAV, M4A
  }
  // 兼容部分 MP3 文件开头的零字节填充
  var start = 0;
  final maxSkip = bytes.length - 4 < 64 ? bytes.length - 4 : 64;
  while (start < maxSkip && bytes[start] == 0) {
    start++;
  }
  return (bytes[start] == 73 &&
          bytes[start + 1] == 68 &&
          bytes[start + 2] == 51) || // ID3
      (bytes[start] == 255 && bytes[start + 1] >= 224); // MP3 / ADTS sync
}
