import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_pdf_text/flutter_pdf_text.dart';

import '../../../core/io/device_file_gateway.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_limits.dart';
import '../domain/learning_material_models.dart';
import 'text_learning_material_decoder.dart';

/// Extracts normalized text from a PDF.
abstract interface class PdfLearningMaterialExtractor {
  Future<ExtractedLearningMaterial> extract(PickedDeviceFile file);
}

/// Android/iOS PDF text extractor backed by PDFBox and PDFKit.
class FlutterPdfTextLearningMaterialExtractor
    implements PdfLearningMaterialExtractor {
  @override
  Future<ExtractedLearningMaterial> extract(PickedDeviceFile file) async {
    if (pdfBytesContainEncryptionDictionary(file.bytes)) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.encryptedPdf,
      );
    }
    final tempDir = await Directory.systemTemp.createTemp('langrage_pdf_');
    final safeName = file.fileName.replaceAll(RegExp(r'[/\:*?"<>|]'), '_');
    final tempFile = File('${tempDir.path}/$safeName');
    try {
      await tempFile.writeAsBytes(file.bytes, flush: true);
      final document = await PDFDoc.fromFile(tempFile);
      final pageCount = document.length;
      if (pageCount > maxLearningMaterialPdfPages) {
        throw LearningGenerationException(
          LearningGenerationFailureKind.textTooLong,
        );
      }

      final pageTexts = <String>[];
      var textBearingPageCount = 0;
      for (final page in document.pages) {
        final pageText = await page.text;
        if (_nonWhitespaceCharacterCount(pageText) >=
            minPdfTextBearingCharactersPerPage) {
          textBearingPageCount++;
        }
        pageTexts.add(pageText);
      }

      return ExtractedLearningMaterial(
        kind: LearningMaterialKind.pdf,
        fileName: file.fileName,
        text: normalizeLearningMaterialText(pageTexts.join('\n\n')),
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

/// Whether [bytes] contain a PDF encryption dictionary reference.
///
/// Plugin error messages are not reliable for this decision: Android's
/// `flutter_pdf_text` reports every PDF load failure with a password-oriented
/// message. Inspecting the encryption entry keeps corrupt PDFs classified as
/// corrupt while still recognizing documents that require a password.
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
