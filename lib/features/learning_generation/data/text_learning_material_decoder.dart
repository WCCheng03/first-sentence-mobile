import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/io/device_file_gateway.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_models.dart';

/// Decodes UTF-8 text learning materials.
abstract interface class TextLearningMaterialDecoder {
  ExtractedLearningMaterial decode(
    PickedDeviceFile file,
    LearningMaterialKind kind,
  );
}

/// Strict UTF-8 decoder with BOM removal and text normalization.
class Utf8TextLearningMaterialDecoder implements TextLearningMaterialDecoder {
  @override
  ExtractedLearningMaterial decode(
    PickedDeviceFile file,
    LearningMaterialKind kind,
  ) {
    if (kind != LearningMaterialKind.txt &&
        kind != LearningMaterialKind.markdown) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.unsupportedFile,
      );
    }

    final String decoded;
    try {
      decoded = utf8.decode(file.bytes, allowMalformed: false);
    } on FormatException {
      throw LearningGenerationException(
        LearningGenerationFailureKind.unsupportedEncoding,
      );
    }

    return ExtractedLearningMaterial(
      kind: kind,
      fileName: file.fileName,
      text: normalizeLearningMaterialText(decoded),
      sha256: sha256.convert(file.bytes).toString(),
      pageCount: 0,
      textBearingPageCount: 0,
    );
  }
}

/// Normalizes decoded text while preserving Markdown structure.
String normalizeLearningMaterialText(String text) {
  var normalized = text;
  if (normalized.startsWith('\uFEFF')) {
    normalized = normalized.substring(1);
  }
  normalized = normalized
      .replaceAll('\u0000', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  normalized = normalized
      .split('\n')
      .map((line) => line.replaceFirst(RegExp(r'[ \t]+$'), ''))
      .join('\n');
  normalized = normalized.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return normalized.trim();
}
