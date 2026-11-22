import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'device_file_gateway.dart';
import 'transfer_file_limits.dart';

import 'package:share_plus/share_plus.dart';

/// File pick/share for database snapshot transfer. Kept separate from
/// [DeviceFileGateway] so its fakes stay scoped to snapshot tests.
abstract interface class SnapshotFileGateway {
  Future<PickedDeviceFile?> pickSqliteFile();

  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  });
}

class PluginSnapshotFileGateway implements SnapshotFileGateway {
  PluginSnapshotFileGateway({
    TargetPlatform? platform,
    TransferPlatformFilePicker? picker,
  }) : _platform = platform ?? defaultTargetPlatform,
       _picker = picker ?? FilePicker.pickFile;

  final TargetPlatform _platform;
  final TransferPlatformFilePicker _picker;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async {
    final useAnyType = shouldUseAnyTransferFilePicker(_platform);
    final file = await _picker(
      type: useAnyType ? FileType.any : FileType.custom,
      allowedExtensions: useAnyType ? null : const ['sqlite', 'db'],
    );
    if (file == null) {
      return null;
    }
    final path = file.path;
    if (path != null) {
      final reportedSize = File(path).lengthSync();
      if (reportedSize > maxSnapshotTransferFileBytes) {
        throw TransferFileTooLargeException(
          fileName: file.name,
          byteLength: reportedSize,
          maxBytes: maxSnapshotTransferFileBytes,
        );
      }
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxSnapshotTransferFileBytes) {
      throw TransferFileTooLargeException(
        fileName: file.name,
        byteLength: bytes.length,
        maxBytes: maxSnapshotTransferFileBytes,
      );
    }
    return PickedDeviceFile(fileName: file.name, bytes: bytes);
  }

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(bytes, mimeType: 'application/x-sqlite3')],
        fileNameOverrides: [fileName],
      ),
    );
  }
}
