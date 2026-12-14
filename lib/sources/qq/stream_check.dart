import 'dart:typed_data';

// ISO BMFF box lengths include the header. Only inspect metadata, never
// interpret bytes from mdat as track descriptors.
int _word(Uint8List bytes, int offset) =>
    bytes[offset] * 16777216 +
    bytes[offset + 1] * 65536 +
    bytes[offset + 2] * 256 +
    bytes[offset + 3];

bool _audioHandler(Uint8List bytes, int start, int end, int depth) {
  var offset = start;
  while (offset + 8 <= end) {
    final size = _word(bytes, offset);
    if (size < 8) return false;
    final type = _word(bytes, offset + 4);
    final limit = offset + size < end ? offset + size : end;
    if (depth == 3 &&
        type == 0x68646c72 &&
        offset + 20 <= limit &&
        _word(bytes, offset + 16) == 0x736f756e) return true; // hdlr: soun
    if ((depth == 0 && type == 0x6d6f6f76) || // moov
        (depth == 1 && type == 0x7472616b) || // trak
        (depth == 2 && type == 0x6d646961)) {
      // mdia
      if (_audioHandler(bytes, offset + 8, limit, depth + 1)) return true;
    }
    offset += size;
  }
  return false;
}

bool hasMvAudio(Uint8List bytes) =>
    bytes.length >= 24 &&
    _word(bytes, 4) == 0x66747970 &&
    _audioHandler(bytes, 0, bytes.length, 0);

bool hasSongAudio(Uint8List bytes) {
  if (bytes.length < 16) return false;
  if (_word(bytes, 0) == 0x664c6143 ||
      _word(bytes, 0) == 0x4f676753 ||
      _word(bytes, 4) == 0x66747970) return true; // FLAC, Ogg, M4A
  return (bytes[0] == 73 && bytes[1] == 68 && bytes[2] == 51) ||
      (bytes[0] == 255 && bytes[1] >= 224);
}
