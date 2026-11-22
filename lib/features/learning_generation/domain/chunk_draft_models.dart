import '../../local_learning/domain/learning_models.dart';

/// One strict, application-ready draft generated from a material chunk.
///
/// Application-owned metadata such as IDs, source information, hashes and
/// schema versions deliberately do not live on this model.
class ChunkDraft {
  const ChunkDraft({
    required this.title,
    required this.description,
    required this.language,
    required this.words,
  });

  final String title;
  final String description;
  final LearningLanguage language;
  final List<ChunkWordDraft> words;
}

/// A word proposed by one chunk draft generation.
class ChunkWordDraft {
  const ChunkWordDraft({
    required this.headword,
    required this.definitions,
    required this.senseKey,
    required this.forms,
    required this.questions,
    this.reading,
    this.partOfSpeech,
    this.examples = const [],
  });

  final String headword;
  final List<String> definitions;
  final String senseKey;
  final List<LearningForm> forms;
  final List<ChunkQuestionDraft> questions;
  final String? reading;
  final String? partOfSpeech;
  final List<LearningExample> examples;
}

/// A question proposed by one chunk draft generation.
class ChunkQuestionDraft {
  const ChunkQuestionDraft({
    required this.type,
    required this.stem,
    required this.answers,
    this.options = const [],
    this.explanation,
    this.caseSensitive = false,
    this.formKey,
  });

  final LearningQuestionType type;
  final String stem;
  final List<String> answers;
  final List<String> options;
  final String? explanation;
  final bool caseSensitive;
  final String? formKey;
}
