import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';

import 'transfer_file_limits.dart';

class PickedDeviceFile {
  const PickedDeviceFile({required this.fileName, required this.bytes});

  final String fileName;
  final Uint8List bytes;
}

abstract interface class DeviceFileGateway {
  Future<PickedDeviceFile?> pickJsonFile();

  Future<PickedDeviceFile?> pickAudioFile();

  Future<void> shareFile({required String fileName, required Uint8List bytes});
}

/// Picks a file whose format is detected from its bytes after selection.
abstract interface class TransferFilePicker {
  Future<PickedDeviceFile?> pickTransferFile();
}

typedef TransferPlatformFilePicker =
    Future<PlatformFile?> Function({
      required FileType type,
      List<String>? allowedExtensions,
    });

Future<PlatformFile?> _pickTransferPlatformFile({
  required FileType type,
  List<String>? allowedExtensions,
}) {
  return FilePicker.pickFile(type: type, allowedExtensions: allowedExtensions);
}

bool shouldUseAnyTransferFilePicker(TargetPlatform platform) {
  return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
}

/// Fallback for gateways that only expose JSON picking.
class GatewayBackedTransferFilePicker implements TransferFilePicker {
  const GatewayBackedTransferFilePicker(this._gateway);

  final DeviceFileGateway _gateway;

  @override
  Future<PickedDeviceFile?> pickTransferFile() => _gateway.pickJsonFile();
}

class PluginDeviceFileGateway implements DeviceFileGateway, TransferFilePicker {
  PluginDeviceFileGateway({
    TargetPlatform? platform,
    TransferPlatformFilePicker? picker,
  }) : _platform = platform ?? defaultTargetPlatform,
       _picker = picker ?? _pickTransferPlatformFile;

  final TargetPlatform _platform;
  final TransferPlatformFilePicker _picker;

  @override
  Future<PickedDeviceFile?> pickTransferFile() async {
    final useAnyType = shouldUseAnyTransferFilePicker(_platform);
    final file = await _picker(
      type: useAnyType ? FileType.any : FileType.custom,
      allowedExtensions: useAnyType ? null : const ['json', 'sqlite', 'db'],
    );
    if (file == null) {
      return null;
    }
    final path = file.path;
    if (path != null) {
      final reportedSize = File(path).lengthSync();
      if (reportedSize > maxTransferFileBytes) {
        throw TransferFileTooLargeException(
          fileName: file.name,
          byteLength: reportedSize,
          maxBytes: maxTransferFileBytes,
        );
      }
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxTransferFileBytes) {
      throw TransferFileTooLargeException(
        fileName: file.name,
        byteLength: bytes.length,
        maxBytes: maxTransferFileBytes,
      );
    }
    return PickedDeviceFile(fileName: file.name, bytes: bytes);
  }

  @override
  Future<PickedDeviceFile?> pickJsonFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (file == null) {
      return null;
    }
    final path = file.path;
    if (path != null) {
      final reportedSize = File(path).lengthSync();
      if (reportedSize > maxJsonTransferFileBytes) {
        throw TransferFileTooLargeException(
          fileName: file.name,
          byteLength: reportedSize,
          maxBytes: maxJsonTransferFileBytes,
        );
      }
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxJsonTransferFileBytes) {
      throw TransferFileTooLargeException(
        fileName: file.name,
        byteLength: bytes.length,
        maxBytes: maxJsonTransferFileBytes,
      );
    }
    return PickedDeviceFile(fileName: file.name, bytes: bytes);
  }

  @override
  Future<PickedDeviceFile?> pickAudioFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['mp3', 'wav'],
    );
    if (file == null) {
      return null;
    }
    return PickedDeviceFile(
      fileName: file.name,
      bytes: await file.readAsBytes(),
    );
  }

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(bytes, mimeType: 'application/json')],
        fileNameOverrides: [fileName],
      ),
    );
  }
}
