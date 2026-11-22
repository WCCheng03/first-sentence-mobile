import 'dart:convert';
import 'dart:typed_data';

enum TransferFileFormat { json, sqlite, unknown }

const List<int> _sqliteHeader = <int>[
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
];

/// Detects a transfer file from its bytes rather than its extension.
TransferFileFormat detectTransferFileFormat(Uint8List bytes) {
  if (bytes.length >= _sqliteHeader.length) {
    var sqliteHeader = true;
    for (var index = 0; index < _sqliteHeader.length; index++) {
      if (bytes[index] != _sqliteHeader[index]) {
        sqliteHeader = false;
        break;
      }
    }
    if (sqliteHeader) return TransferFileFormat.sqlite;
  }

  final probeLength = bytes.length < 64 ? bytes.length : 64;
  final probe = utf8.decode(
    bytes.sublist(0, probeLength),
    allowMalformed: true,
  );
  if (probe.trimLeft().startsWith('{')) return TransferFileFormat.json;
  return TransferFileFormat.unknown;
}
