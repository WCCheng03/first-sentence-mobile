import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../../core/io/device_file_gateway.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_limits.dart';
import '../domain/learning_material_models.dart';
import 'text_learning_material_decoder.dart';

/// Extracts normalized text from a PDF.
abstract interface class PdfLearningMaterialExtractor {
  Future<ExtractedLearningMaterial> extract(PickedDeviceFile file);
}

/// Android PDF text extractor backed by PDFBox.
class FlutterPdfTextLearningMaterialExtractor
    implements PdfLearningMaterialExtractor {
  FlutterPdfTextLearningMaterialExtractor({
    PdfTextPlatform? platform,
    Future<Directory> Function()? tempDirectoryFactory,
  }) : _platform = platform ?? MethodChannelPdfTextPlatform(),
       _tempDirectoryFactory =
           tempDirectoryFactory ??
           (() => Directory.systemTemp.createTemp('langrage_pdf_'));

  final PdfTextPlatform _platform;
  final Future<Directory> Function() _tempDirectoryFactory;

  @override
  Future<ExtractedLearningMaterial> extract(PickedDeviceFile file) async {
    if (pdfBytesContainEncryptionDictionary(file.bytes)) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.encryptedPdf,
      );
    }
    final tempDir = await _tempDirectoryFactory();
    final safeName = file.fileName.replaceAll(RegExp(r'[/\:*?"<>|]'), '_');
    final tempFile = File('${tempDir.path}/$safeName');
    try {
      await tempFile.writeAsBytes(file.bytes, flush: true);
      final pageCount = await _platform.pageCount(tempFile.path);
      if (pageCount < 0) {
        throw const FormatException('PDF page count must not be negative.');
      }
      if (pageCount > maxLearningMaterialPdfPages) {
        throw LearningGenerationException(
          LearningGenerationFailureKind.textTooLong,
        );
      }

      final text = StringBuffer();
      var textBearingPageCount = 0;
      for (var pageNumber = 1; pageNumber <= pageCount; pageNumber++) {
        final pageText = await _platform.readPage(tempFile.path, pageNumber);
        if (_nonWhitespaceCharacterCount(pageText) >=
            minPdfTextBearingCharactersPerPage) {
          textBearingPageCount++;
        }
        text
          ..write(pageText)
          ..write('\n\n');
        if (text.length > maxLearningMaterialCharacters) {
          throw LearningGenerationException(
            LearningGenerationFailureKind.textTooLong,
          );
        }
      }

      return ExtractedLearningMaterial(
        kind: LearningMaterialKind.pdf,
        fileName: file.fileName,
        text: normalizeLearningMaterialText(text.toString()),
        sha256: sha256.convert(file.bytes).toString(),
        pageCount: pageCount,
        textBearingPageCount: textBearingPageCount,
      );
    } on LearningGenerationException {
      rethrow;
    } on Exception {
      if (pdfBytesContainEncryptionDictionary(file.bytes)) {
        throw LearningGenerationException(
          LearningGenerationFailureKind.encryptedPdf,
        );
      }
      throw LearningGenerationException(
        LearningGenerationFailureKind.corruptPdf,
      );
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup; never mask the extraction error.
      }
    }
  }
}

abstract interface class PdfTextPlatform {
  Future<int> pageCount(String path);

  Future<String> readPage(String path, int pageNumber);
}

/// Minimal wrapper around the app-owned `pdf_text` Android channel.
///
/// The package's Dart wrapper eagerly allocates one object per PDF page before
/// callers can enforce a page limit. This adapter reads only the page count
/// first and then requests pages one at a time.
class MethodChannelPdfTextPlatform implements PdfTextPlatform {
  static const MethodChannel _channel = MethodChannel('pdf_text');

  @override
  Future<int> pageCount(String path) async {
    final result = await _channel.invokeMethod<Object?>('initDoc', {
      'path': path,
      'password': '',
    });
    if (result is! Map || result['length'] is! int) {
      throw const FormatException('PDF page metadata is invalid.');
    }
    return result['length']! as int;
  }

  @override
  Future<String> readPage(String path, int pageNumber) async {
    final String? text;
    try {
      text = await _channel.invokeMethod<String>('getDocPageText', {
        'path': path,
        'number': pageNumber,
        'password': '',
      });
    } on PlatformException catch (error) {
      if (error.code == 'TEXT_TOO_LONG') {
        throw LearningGenerationException(
          LearningGenerationFailureKind.textTooLong,
        );
      }
      rethrow;
    }
    if (text == null) {
      throw const FormatException('PDF page text is missing.');
    }
    return text;
  }
}

/// Whether [bytes] contain a PDF encryption dictionary reference.
///
/// Native PDF errors do not distinguish password-protected documents from
/// other load failures. Inspecting the encryption entry keeps corrupt PDFs
/// classified as corrupt while still recognizing documents that require a
/// password.
bool pdfBytesContainEncryptionDictionary(Uint8List bytes) {
  return _pdfEncryptionDictionaryPattern.hasMatch(latin1.decode(bytes));
}

final _pdfEncryptionDictionaryPattern = RegExp(
  r'(?:^|[^A-Za-z0-9_/])/Encrypt\s+(?:\d+\s+\d+\s+R|<<)',
);

int _nonWhitespaceCharacterCount(String text) {
  return text.runes
      .where((rune) => String.fromCharCode(rune).trim().isNotEmpty)
      .length;
}
