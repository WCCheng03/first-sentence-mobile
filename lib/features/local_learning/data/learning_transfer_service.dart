// ignore_for_file: prefer_initializing_formals

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../../core/io/device_file_gateway.dart';
import '../../../core/io/learning_content_file_gateway.dart';
import '../domain/content_codec.dart';
import 'learning_content_sqlite_decoder.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';

/// One picked and decoded learning-content file plus its raw source.
///
/// [source] remembers how the file was picked; SQLite picks import their words
/// directly into the main database without the inline library limits.
class PickedLearningContent {
  const PickedLearningContent({required this.file, required this.source});

  final LearningContentFile file;
  final PickedDeviceFile source;

  bool get fromSqlite {
    final extension = p.extension(source.fileName).toLowerCase();
    return extension == '.db' || extension == '.sqlite';
  }
}

/// Picks, validates, encodes and shares learning content files.
///
/// The service is deliberately stateless: importing the picked file remains the
/// responsibility of the learning library repository so conflict decisions can be
/// previewed before anything is written.
class LearningTransferService {
  LearningTransferService({
    required DeviceFileGateway gateway,
    required LearningContentFileGateway contentGateway,
    required int currentDatabaseSchemaVersion,
  }) : _gateway = gateway,
       _contentGateway = contentGateway,
       _currentDatabaseSchemaVersion = currentDatabaseSchemaVersion;

  final DeviceFileGateway _gateway;
  final LearningContentFileGateway _contentGateway;
  final int _currentDatabaseSchemaVersion;

  /// Picks a JSON or SQLite learning-material file and decodes it away from
  /// the UI isolate.
  ///
  /// Returns null when the platform picker is cancelled. Invalid, damaged or
  /// unsupported files throw [LearningFormatException] without touching local
  /// data.
  Future<PickedLearningContent?> pickContent() async {
    PickedDeviceFile? picked;
    try {
      picked = await _contentGateway.pickLearningContentFile();
    } on LearningContentFileTooLargeException catch (error) {
      final isJson = p.extension(error.fileName).toLowerCase() == '.json';
      final maxMiB = isJson ? 25 : 64;
      throw LearningFormatException([
        LearningValidationError(
          path: r'$',
          message: 'The selected file must not exceed $maxMiB MiB.',
        ),
      ]);
    }
    if (picked == null) {
      return null;
    }

    final extension = p.extension(picked.fileName).toLowerCase();
    switch (extension) {
      case '.json':
        if (picked.bytes.length > maxLearningContentBytes) {
          throw const LearningFormatException([
            LearningValidationError(
              path: r'$',
              message: 'The content file must not exceed 25 MiB.',
            ),
          ]);
        }
        final bytes = picked.bytes;
        final file = await Isolate.run(() {
          final source = _decodeUtf8Content(bytes);
          return decodeLearningContent(source);
        });
        return PickedLearningContent(file: file, source: picked);
      case '.db':
      case '.sqlite':
        if (picked.bytes.length > maxLearningSqliteBytes) {
          throw const LearningFormatException([
            LearningValidationError(
              path: r'$',
              message: 'The SQLite file must not exceed 64 MiB.',
            ),
          ]);
        }
        final bytes = picked.bytes;
        final file = await Isolate.run(
          () => decodeLearningContentSqlite(
            bytes,
            currentDatabaseSchemaVersion: _currentDatabaseSchemaVersion,
          ),
        );
        return PickedLearningContent(file: file, source: picked);
      default:
        throw const LearningFormatException([
          LearningValidationError(
            path: r'$',
            message: 'unsupported learning material file type.',
          ),
        ]);
    }
  }

  /// Encodes [packs] as a content-only file and hands it to the share sheet.
  ///
  /// The returned bytes are the exact bytes shared and are useful to callers
  /// that want to show a completed export without rereading the file.
  Future<Uint8List> shareContent({
    required List<LearningPack> packs,
    required DateTime now,
  }) async {
    final bytes = await encodeContentForTest(packs, now: now);
    await _gateway.shareFile(
      fileName: _fileName('langrage-learning-content', now),
      bytes: bytes,
    );
    return bytes;
  }

  /// Encodes and validates content without launching the share sheet.
  ///
  /// This is public so transfer tests can inspect the exact file contract while
  /// still exercising the same isolated encoder used by [shareContent].
  Future<Uint8List> encodeContentForTest(
    List<LearningPack> packs, {
    DateTime? now,
  }) {
    final file = LearningContentFile(
      exportedAt: (now ?? DateTime.now()).toUtc(),
      packs: packs,
    );
    return Isolate.run(() {
      final source = encodeLearningContent(file);
      return Uint8List.fromList(utf8.encode(source));
    });
  }
}

String _decodeUtf8Content(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The file contains invalid UTF-8 text.',
      ),
    ]);
  }
}

String _fileName(String prefix, DateTime at) {
  final utc = at.toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  return '$prefix-${utc.year}${two(utc.month)}${two(utc.day)}-'
      '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}.json';
}
