import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';
import 'reviewed_chunk_draft.dart';

/// Pseudo field name used when the review pass introduced a word.
const String wordAddedField = 'wordAdded';

/// Pseudo field name used when the review pass dropped a word.
const String wordRemovedField = 'wordRemoved';

/// One word whose content changed between the initial generation and the
/// automatic review pass.
///
/// [before] and [after] only contain the entries listed in [changedFields];
/// they never include prompts or other raw model context.
class WordReviewDiff {
  const WordReviewDiff({
    required this.wordId,
    required this.headword,
    required this.changedFields,
    required this.before,
    required this.after,
  });

  /// Stable ID of the merged word; synthetic for words the review removed.
  final String wordId;

  /// Headword shown to the user (the merged word's headword when known).
  final String headword;

  /// Field keys that changed; may contain [wordAddedField] or
  /// [wordRemovedField].
  final List<String> changedFields;

  final Map<String, Object?> before;
  final Map<String, Object?> after;

  /// True when the review pass added this word.
  bool get isAdded =>
      changedFields.contains(wordAddedField) &&
      before.isEmpty &&
      after.isNotEmpty;

  /// True when the review pass removed this word.
  bool get isRemoved =>
      changedFields.contains(wordRemovedField) &&
      after.isEmpty &&
      before.isNotEmpty;
}

/// Builds the user-visible differences between the initial chunk drafts and
/// the reviewed result, keyed to the stable word IDs of [mergedFile].
List<WordReviewDiff> buildGeneratedPackReviewDiff({
  required List<ReviewedChunkDraft> reviewedChunks,
  required LearningContentFile mergedFile,
}) {
  final available = <LearningWord>[
    for (final pack in mergedFile.packs) ...pack.words,
  ];
  final diffs = <WordReviewDiff>[];

  void addChanged(ChunkWordDraft initialWord, ChunkWordDraft reviewedWord) {
    final before = _wordSnapshot(initialWord);
    final after = _wordSnapshot(reviewedWord);
    final changedFields = <String>[
      for (final entry in after.entries)
        if (!_deepEquals(before[entry.key], entry.value)) entry.key,
    ];
    if (changedFields.isEmpty) {
      return;
    }
    final headwords = [reviewedWord.headword, initialWord.headword];
    final id = _takeMergedId(available, headwords);
    diffs.add(
      WordReviewDiff(
        wordId: id ?? reviewedWord.headword,
        headword: reviewedWord.headword,
        changedFields: List.unmodifiable(changedFields),
        before: <String, Object?>{
          for (final field in changedFields) field: before[field],
        },
        after: <String, Object?>{
          for (final field in changedFields) field: after[field],
        },
      ),
    );
  }

  for (final chunk in reviewedChunks) {
    final initial = chunk.initial.words;
    final reviewed = List.of(chunk.reviewed.words);
    // Pair words by headword so reordering, insertions and removals keep
    // their identity instead of being misattributed by position.
    for (final initialWord in initial) {
      final matchIndex = reviewed.indexWhere(
        (candidate) => candidate.headword == initialWord.headword,
      );
      if (matchIndex < 0) {
        final word = initialWord;
        diffs.add(
          WordReviewDiff(
            wordId: 'removed:${word.headword}',
            headword: word.headword,
            changedFields: const [wordRemovedField],
            before: Map<String, Object?>.unmodifiable(_wordSnapshot(word)),
            after: const {},
          ),
        );
        continue;
      }
      addChanged(initialWord, reviewed.removeAt(matchIndex));
    }
    for (final word in reviewed) {
      final snapshot = _wordSnapshot(word);
      final id = _takeMergedId(available, [word.headword]);
      diffs.add(
        WordReviewDiff(
          wordId: id ?? 'added:${word.headword}',
          headword: word.headword,
          changedFields: const [wordAddedField],
          before: const {},
          after: Map<String, Object?>.unmodifiable(snapshot),
        ),
      );
    }
  }
  return List.unmodifiable(diffs);
}

/// Takes the merged word ID matching one of [headwords], consuming it so
/// duplicate headwords keep a stable, order-preserving assignment.
String? _takeMergedId(List<LearningWord> available, List<String> headwords) {
  for (final headword in headwords) {
    for (var index = 0; index < available.length; index++) {
      if (available[index].headword == headword) {
        final id = available[index].id;
        available.removeAt(index);
        return id;
      }
    }
  }
  return null;
}

Map<String, Object?> _wordSnapshot(ChunkWordDraft word) {
  return <String, Object?>{
    'headword': word.headword,
    'reading': word.reading,
    'partOfSpeech': word.partOfSpeech,
    'definitions': List<String>.unmodifiable(word.definitions),
    'examples': List.unmodifiable([
      for (final example in word.examples)
        <String, Object?>{
          'text': example.text,
          'translation': example.translation,
        },
    ]),
    'senseKey': word.senseKey,
    'forms': List.unmodifiable([
      for (final form in word.forms)
        <String, Object?>{
          'key': form.key,
          'text': form.text,
          'label': form.label,
        },
    ]),
    'questions': List.unmodifiable([
      for (final question in word.questions)
        <String, Object?>{
          'type': question.type.jsonValue,
          'stem': question.stem,
          'options': List<String>.unmodifiable(question.options),
          'answers': List<String>.unmodifiable(question.answers),
          'explanation': question.explanation,
          'caseSensitive': question.caseSensitive,
          'formKey': question.formKey,
        },
    ]),
  };
}

bool _deepEquals(Object? left, Object? right) {
  if (left is List && right is List) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index++) {
      if (!_deepEquals(left[index], right[index])) {
        return false;
      }
    }
    return true;
  }
  if (left is Map && right is Map) {
    if (left.length != right.length) {
      return false;
    }
    for (final key in left.keys) {
      if (!right.containsKey(key) || !_deepEquals(left[key], right[key])) {
        return false;
      }
    }
    return true;
  }
  return left == right;
}
