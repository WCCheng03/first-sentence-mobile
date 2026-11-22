import '../../local_learning/domain/learning_models.dart';

/// Maximum number of words one extraction call may propose for a chunk.
const int maxExtractedWordsPerChunk = 20;

/// One word proposed by the extraction stage.
///
/// The extraction stage deliberately stays minimal: it names the word and
/// optionally hints at the intended sense or surface forms. Full word data is
/// generated per word in the second stage.
class ExtractedWord {
  const ExtractedWord({required this.headword, this.senseHint, this.formHint});

  final String headword;

  /// Optional hint disambiguating the intended sense of the headword.
  final String? senseHint;

  /// Optional hint about relevant surface forms of the headword.
  final String? formHint;
}

/// One strict extraction result produced from a material chunk.
///
/// Application-owned metadata such as IDs, source information, hashes and
/// schema versions deliberately do not live on this model.
class WordExtraction {
  const WordExtraction({
    required this.title,
    required this.description,
    required this.language,
    required this.words,
  });

  final String title;
  final String description;
  final LearningLanguage language;
  final List<ExtractedWord> words;
}
