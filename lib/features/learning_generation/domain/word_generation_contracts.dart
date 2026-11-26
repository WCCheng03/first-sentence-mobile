import 'dart:convert';

import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';

/// The application-ready core of one generated word.
///
/// Questions are deliberately absent: they are generated and validated as a
/// separate batch so a bad question never has to discard valid word content.
class WordCoreDraft {
  const WordCoreDraft({
    required this.headword,
    this.reading,
    this.partOfSpeech,
    required this.definitions,
    required this.examples,
    required this.senseKey,
    required this.baseForm,
    required this.alternateForms,
  });

  final String headword;
  final String? reading;
  final String? partOfSpeech;
  final List<String> definitions;
  final List<LearningExample> examples;
  final String senseKey;
  final LearningForm baseForm;
  final List<LearningForm> alternateForms;
}

/// Valid questions from one batch together with its rejected item errors.
class QuestionBatchDecodeResult {
  const QuestionBatchDecodeResult({
    required this.questions,
    required this.rejected,
  });

  final List<ChunkQuestionDraft> questions;
  final List<LearningValidationError> rejected;
}

/// Overall outcome of a bounded word review.
enum WordReviewVerdict { ok, fixable }

/// Fixed issue categories accepted from the word review component.
enum WordReviewFindingCode {
  meaningMismatch,
  formMismatch,
  questionCoverage,
  answerMismatch,
  contextMismatch,
  other,
}

/// One bounded issue without any replacement word content.
class WordReviewFinding {
  const WordReviewFinding({
    required this.code,
    this.formKey,
    this.questionIndex,
  });

  final WordReviewFindingCode code;
  final String? formKey;
  final int? questionIndex;
}

/// Issue-only review result. A review can never replace the reviewed word.
class WordReviewResult {
  const WordReviewResult({required this.verdict, required this.findings});

  final WordReviewVerdict verdict;
  final List<WordReviewFinding> findings;
}

final RegExp _fencedJsonPattern = RegExp(
  r'^```(?:json)?\s*([\s\S]*?)\s*```$',
  caseSensitive: false,
);

/// Reads a model output object from a map or one fenced/unfenced JSON string.
///
/// Only [contractName] and structural field names reach diagnostics: provider
/// text is parsed locally and never copied into an error message.
Map<String, Object?> readWordComponentObject(
  Object? raw, {
  required String contractName,
}) {
  if (raw is Map) {
    return _asStringKeyedMap(raw);
  }
  if (raw is! String) {
    throw LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The $contractName must be a JSON object or JSON string.',
      ),
    ]);
  }

  var source = raw.trim();
  final fenced = _fencedJsonPattern.firstMatch(source);
  if (fenced != null) {
    source = fenced.group(1)!.trim();
  }

  Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    throw LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The $contractName is not valid JSON.',
      ),
    ]);
  }
  if (decoded is! Map) {
    throw LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The $contractName root must be a JSON object.',
      ),
    ]);
  }
  return _asStringKeyedMap(decoded);
}

/// Reports one unknown-field error at [path] without echoing the field name.
void checkWordComponentFields(
  Map<String, Object?> map,
  Set<String> allowed,
  String path,
  List<LearningValidationError> errors,
) {
  if (map.keys.any((key) => !allowed.contains(key))) {
    errors.add(LearningValidationError(path: path, message: 'Unknown field.'));
  }
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  return <String, Object?>{
    for (final entry in source.entries) entry.key.toString(): entry.value,
  };
}
