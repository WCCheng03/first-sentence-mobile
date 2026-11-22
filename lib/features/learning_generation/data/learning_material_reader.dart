import 'package:crypto/crypto.dart';

import '../../../core/io/device_file_gateway.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_limits.dart';
import '../domain/learning_material_models.dart';
import 'pdf_learning_material_extractor.dart';
import 'text_learning_material_decoder.dart';

/// Reads one selected learning-material file into normalized text.
abstract interface class LearningMaterialReader {
  Future<ExtractedLearningMaterial> read(PickedDeviceFile file);
}

/// Default reader that validates limits before generation can start.
class DefaultLearningMaterialReader implements LearningMaterialReader {
  DefaultLearningMaterialReader({
    PdfLearningMaterialExtractor? pdfExtractor,
    TextLearningMaterialDecoder? textDecoder,
  }) : _pdfExtractor =
           pdfExtractor ?? FlutterPdfTextLearningMaterialExtractor(),
       _textDecoder = textDecoder ?? Utf8TextLearningMaterialDecoder();

  final PdfLearningMaterialExtractor _pdfExtractor;
  final TextLearningMaterialDecoder _textDecoder;

  @override
  Future<ExtractedLearningMaterial> read(PickedDeviceFile file) async {
    final kind = LearningMaterialKind.fromFileName(file.fileName);
    if (kind == null) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.unsupportedFile,
      );
    }
    if (file.bytes.length > maxLearningMaterialBytes) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.fileTooLarge,
      );
    }

    final extracted = kind == LearningMaterialKind.pdf
        ? await _pdfExtractor.extract(file)
        : _textDecoder.decode(file, kind);

    if (extracted.text.length > maxLearningMaterialCharacters) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.textTooLong,
      );
    }
    if (_nonWhitespaceCharacterCount(extracted.text) == 0) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.noExtractableText,
      );
    }
    if (kind == LearningMaterialKind.pdf) {
      _validatePdfText(extracted);
    }

    return ExtractedLearningMaterial(
      kind: kind,
      fileName: file.fileName,
      text: extracted.text,
      sha256: sha256.convert(file.bytes).toString(),
      pageCount: extracted.pageCount,
      textBearingPageCount: extracted.textBearingPageCount,
    );
  }

  void _validatePdfText(ExtractedLearningMaterial extracted) {
    if (extracted.pageCount > maxLearningMaterialPdfPages) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.textTooLong,
      );
    }

    final nonWhitespaceCount = _nonWhitespaceCharacterCount(extracted.text);
    final hasEnoughTotalText =
        nonWhitespaceCount >= minPdfExtractedNonWhitespaceCharacters;
    final hasEnoughTextBearingPages = extracted.pageCount == 1
        ? extracted.textBearingPageCount >= 1
        : extracted.pageCount > 1 &&
              extracted.textBearingPageCount / extracted.pageCount >=
                  minPdfTextBearingPageRatio;

    if (!hasEnoughTotalText || !hasEnoughTextBearingPages) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.noExtractableText,
      );
    }
  }
}

int _nonWhitespaceCharacterCount(String text) {
  return text.runes
      .where((rune) => String.fromCharCode(rune).trim().isNotEmpty)
      .length;
}
