/// Failure kinds surfaced by the language catalog repository.
enum LearningLanguageErrorKind {
  /// The language code or normalized display name already exists.
  duplicate,

  /// The single current learning plan still references the language.
  planInUse,

  /// Canonical words still reference the language and force was not set.
  wordsExist,

  /// The language holds builtin sample material that can never be deleted.
  builtinContent,
}

/// Thrown by [LearningLanguageRepository] mutations; [wordCount] carries the
/// number of affected words for wordsExist so the UI can quote exact copy.
class LearningLanguageException implements Exception {
  const LearningLanguageException(this.kind, {this.wordCount = 0});

  final LearningLanguageErrorKind kind;
  final int wordCount;

  @override
  String toString() =>
      'LearningLanguageException(${kind.name}, wordCount: $wordCount)';
}
