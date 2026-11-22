import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'device_file_gateway.dart';

/// Largest file the platform picker may materialize in memory.
/// Format-specific JSON/SQLite limits are enforced again after the picker.
const int maxPickedLearningContentFileBytes = 64 * 1024 * 1024;

/// Raised before bytes are read when a picked file is too large.
class LearningContentFileTooLargeException implements Exception {
  const LearningContentFileTooLargeException({
    required this.fileName,
    required this.size,
    required this.maxBytes,
  });

  final String fileName;
  final int size;
  final int maxBytes;

  @override
  String toString() =>
      'LearningContentFileTooLargeException: $fileName ($size > $maxBytes)';
}

/// Reads a picked file only after its reported size passes [maxBytes].
Future<PickedDeviceFile> readPickedLearningContentFile(
  PlatformFile file, {
  int maxBytes = maxPickedLearningContentFileBytes,
}) async {
  final size = await file.length();
  if (size != null && size > maxBytes) {
    throw LearningContentFileTooLargeException(
      fileName: file.name,
      size: size,
      maxBytes: maxBytes,
    );
  }
  final bytes = await file.readAsBytes();
  if (bytes.length > maxBytes) {
    throw LearningContentFileTooLargeException(
      fileName: file.name,
      size: bytes.length,
      maxBytes: maxBytes,
    );
  }
  return PickedDeviceFile(fileName: file.name, bytes: bytes);
}

/// File selection boundary for JSON and SQLite learning-material files.
abstract interface class LearningContentFileGateway {
  Future<PickedDeviceFile?> pickLearningContentFile();
}

typedef LearningContentFilePicker = Future<PlatformFile?> Function({
  required FileType type,
  List<String>? allowedExtensions,
});

Future<PlatformFile?> _pickPlatformFile({
  required FileType type,
  List<String>? allowedExtensions,
}) {
  return FilePicker.pickFile(type: type, allowedExtensions: allowedExtensions);
}

/// Plugin-backed learning-material file picker.
class PluginLearningContentFileGateway implements LearningContentFileGateway {
  PluginLearningContentFileGateway({
    TargetPlatform? platform,
    LearningContentFilePicker? picker,
  }) : _platform = platform ?? defaultTargetPlatform,
       _picker = picker ?? _pickPlatformFile;

  final TargetPlatform _platform;
  final LearningContentFilePicker _picker;

  @override
  Future<PickedDeviceFile?> pickLearningContentFile() async {
    // Android maps custom extension lists to MIME types before opening the
    // document picker. `db` and `sqlite` have no standard MIME mapping, so the
    // intent would otherwise be filtered down to JSON only. Selecting any file
    // keeps SQLite visible; the transfer service still rejects unknown or
    // oversized extensions after selection.
    final useAnyType =
        _platform == TargetPlatform.android || _platform == TargetPlatform.iOS;
    final file = await _picker(
      type: useAnyType ? FileType.any : FileType.custom,
      allowedExtensions: useAnyType ? null : const ['json', 'db', 'sqlite'],
    );
    if (file == null) {
      return null;
    }
    return readPickedLearningContentFile(file);
  }
}
