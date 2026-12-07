/// A local input or configuration error in the sentence-practice domain.
class SentencePracticeValidationException implements Exception {
  const SentencePracticeValidationException(this.message);

  final String message;

  @override
  String toString() => 'SentencePracticeValidationException: $message';
}

/// The requested operation is not valid for the current persisted state.
class SentencePracticeStateException implements Exception {
  const SentencePracticeStateException(this.message);

  final String message;

  @override
  String toString() => 'SentencePracticeStateException: $message';
}
