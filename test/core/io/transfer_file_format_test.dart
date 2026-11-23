import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/transfer_file_format.dart';

void main() {
  test('detects SQLite files from the header', () {
    final bytes = Uint8List.fromList(<int>[
      0x53,
      0x51,
      0x4c,
      0x69,
      0x74,
      0x65,
      0x20,
      0x66,
      0x6f,
      0x72,
      0x6d,
      0x61,
      0x74,
      0x20,
      0x33,
      0x00,
      1,
      2,
    ]);

    expect(detectTransferFileFormat(bytes), TransferFileFormat.sqlite);
  });

  test('detects JSON files with leading whitespace', () {
    final bytes = Uint8List.fromList('  \n{"format":"x"}'.codeUnits);

    expect(detectTransferFileFormat(bytes), TransferFileFormat.json);
  });

  test('detects JSON files with a UTF-8 BOM', () {
    final bytes = Uint8List.fromList(<int>[
      0xef,
      0xbb,
      0xbf,
      ...'{"format":"x"}'.codeUnits,
    ]);

    expect(detectTransferFileFormat(bytes), TransferFileFormat.json);
  });

  test('rejects unknown content', () {
    expect(
      detectTransferFileFormat(Uint8List.fromList('plain text'.codeUnits)),
      TransferFileFormat.unknown,
    );
  });
}
