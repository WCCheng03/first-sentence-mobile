/// Supported learning-material source file kinds.
enum LearningMaterialKind {
  pdf('pdf'),
  txt('txt'),
  markdown('md');

  const LearningMaterialKind(this.sourceKind);

  /// Stable value stored in learning-content source metadata.
  final String sourceKind;

  /// Resolves a supported kind from a file name, case-insensitively.
  static LearningMaterialKind? fromFileName(String fileName) {
    final normalized = fileName.toLowerCase();
    final dot = normalized.lastIndexOf('.');
    if (dot < 0 || dot == normalized.length - 1) {
      return null;
    }
    return switch (normalized.substring(dot + 1)) {
      'pdf' => LearningMaterialKind.pdf,
      'txt' => LearningMaterialKind.txt,
      'md' => LearningMaterialKind.markdown,
      _ => null,
    };
  }
}

/// Normalized text extracted from one selected learning-material file.
class ExtractedLearningMaterial {
  const ExtractedLearningMaterial({
    required this.kind,
    required this.fileName,
    required this.text,
    required this.sha256,
    required this.pageCount,
    required this.textBearingPageCount,
  });

  final LearningMaterialKind kind;
  final String fileName;
  final String text;
  final String sha256;
  final int pageCount;
  final int textBearingPageCount;
}
