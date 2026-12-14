import 'dart:typed_data';

Uint8List mvHeader({bool sound = true}) {
  List<int> box(String name, List<int> data) =>
      [0, 0, 0, data.length + 8, ...name.codeUnits, ...data];
  return Uint8List.fromList([
    ...box('ftyp', 'isom0000'.codeUnits),
    ...box(
        'moov',
        box(
            'trak',
            box(
                'mdia',
                box('hdlr', [
                  ...List.filled(8, 0),
                  ...(sound ? 'soun' : 'vide').codeUnits
                ])))),
    ...box('mdat', 'soun'.codeUnits),
  ]);
}
