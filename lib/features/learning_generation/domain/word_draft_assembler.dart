import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'learning_generation_errors.dart';
import 'chunk_draft_models.dart';
import 'word_generation_contracts.dart';
import 'word_question_coverage.dart';

export 'word_question_coverage.dart';

final RegExp _fillBlankPattern = RegExp(r'_{3,}');

/// Local result of combining one word core with decoded question drafts.
class WordDraftAssembly {
  WordDraftAssembly({
    this.word,
    required List<QuestionGap> gaps,
    required List<LearningValidationError> issues,
  }) : gaps = List<QuestionGap>.unmodifiable(gaps),
       issues = List<LearningValidationError>.unmodifiable(issues);

  /// Null when the word core itself is not safe to assemble.
  final ChunkWordDraft? word;

  /// Playable-question shortfalls. These are recoverable gaps, not issues.
  final List<QuestionGap> gaps;

  /// Fixed, local validation issues. Provider text is never included.
  final List<LearningValidationError> issues;

  bool get isComplete => word != null && gaps.isEmpty && issues.isEmpty;
}

/// Assembles one word locally without throwing for recoverable question gaps.
WordDraftAssembly assembleWordDraft({
  required WordCoreDraft core,
  required List<ChunkQuestionDraft> questions,
}) {
  final coreIssues = <LearningValidationError>[];
  _validateCore(core, coreIssues);

  final forms = <LearningForm>[core.baseForm, ...core.alternateForms];
  final deduplicated = deduplicateQuestions(questions);
  final questionIssues = <LearningValidationError>[];
  final validQuestions = <ChunkQuestionDraft>[];
  for (var index = 0; index < deduplicated.length; index++) {
    final question = deduplicated[index];
    final issueCount = questionIssues.length;
    _validateQuestion(question, index, forms, questionIssues);
    if (questionIssues.length == issueCount) {
      validQuestions.add(question);
    }
  }

  final gaps = questionGaps(forms: forms, questions: validQuestions);
  final word = coreIssues.isEmpty
      ? ChunkWordDraft(
          headword: core.headword,
          reading: core.reading,
          partOfSpeech: core.partOfSpeech,
          definitions: List<String>.unmodifiable(core.definitions),
          examples: List<LearningExample>.unmodifiable(core.examples),
          senseKey: core.senseKey,
          forms: List<LearningForm>.unmodifiable(forms),
          questions: List<ChunkQuestionDraft>.unmodifiable(validQuestions),
        )
      : null;

  return WordDraftAssembly(
    word: word,
    gaps: gaps,
    issues: normalizeLearningGenerationIssues([
      ...coreIssues,
      ...questionIssues,
    ]),
  );
}

void _validateCore(WordCoreDraft core, List<LearningValidationError> issues) {
  if (core.headword.trim().isEmpty) {
    _issue(issues, 'headword', 'Must not be empty.');
  }
  if (core.definitions.isEmpty) {
    _issue(issues, 'definitions', 'Must contain at least one non-empty value.');
  }
  for (var index = 0; index < core.definitions.length; index++) {
    if (core.definitions[index].trim().isEmpty) {
      _issue(issues, 'definitions[$index]', 'Must not be empty.');
    }
  }
  if (!isValidSenseKey(core.senseKey)) {
    _issue(issues, 'senseKey', senseKeyRequirement);
  }

  if (!isValidFormKey(core.baseForm.key) || core.baseForm.key != 'base') {
    _issue(issues, 'baseForm.key', 'Must be the base form key.');
  }
  if (core.baseForm.text.trim().isEmpty) {
    _issue(issues, 'baseForm.text', 'Must not be empty.');
  } else if (core.headword.trim().isNotEmpty &&
      normalizeIdentityText(core.baseForm.text) !=
          normalizeIdentityText(core.headword)) {
    _issue(issues, 'baseForm', 'The base form text must match the headword.');
  }
  _validateLabel('baseForm.label', core.baseForm.label, issues);

  final seenKeys = <String>{'base'};
  for (var index = 0; index < core.alternateForms.length; index++) {
    final form = core.alternateForms[index];
    final keyPath = 'alternateForms[$index].key';
    if (!isValidFormKey(form.key)) {
      _issue(issues, keyPath, formKeyRequirement);
    } else if (!seenKeys.add(form.key)) {
      _issue(issues, keyPath, 'Must be unique within the word.');
    }
    if (form.text.trim().isEmpty) {
      _issue(issues, 'alternateForms[$index].text', 'Must not be empty.');
    }
    _validateLabel('alternateForms[$index].label', form.label, issues);
  }
}

void _validateLabel(
  String path,
  String? label,
  List<LearningValidationError> issues,
) {
  if (label != null && label.trim().isEmpty) {
    _issue(issues, path, 'Must not be empty.');
  }
}

void _validateQuestion(
  ChunkQuestionDraft question,
  int index,
  List<LearningForm> forms,
  List<LearningValidationError> issues,
) {
  final path = 'questions[$index]';
  if (question.stem.trim().isEmpty) {
    _issue(issues, '$path.stem', 'Must not be empty.');
  }
  if (question.answers.isEmpty) {
    _issue(
      issues,
      '$path.answers',
      'Must contain at least one non-empty value.',
    );
  } else if (question.answers.any((answer) => answer.trim().isEmpty)) {
    _issue(issues, '$path.answers', 'Must not contain empty values.');
  }
  if (question.explanation != null && question.explanation!.trim().isEmpty) {
    _issue(issues, '$path.explanation', 'Must not be empty.');
  }

  switch (question.type) {
    case LearningQuestionType.choice:
      _validateChoiceQuestion(question, path, issues);
    case LearningQuestionType.fillBlank:
      _validateTextOnlyQuestion(question, path, issues);
      if (!_fillBlankPattern.hasMatch(question.stem)) {
        _issue(
          issues,
          '$path.stem',
          'A fill_blank stem must contain at least three underscores.',
        );
      }
    case LearningQuestionType.dictation:
      _validateTextOnlyQuestion(question, path, issues);
  }

  final formKey = question.formKey;
  if (formKey != null) {
    if (!isValidFormKey(formKey)) {
      _issue(issues, '$path.formKey', formKeyRequirement);
    } else if (!forms.any((form) => form.key == formKey)) {
      _issue(issues, '$path.formKey', 'Unknown form key.');
    }
  }
}

void _validateChoiceQuestion(
  ChunkQuestionDraft question,
  String path,
  List<LearningValidationError> issues,
) {
  final options = question.options;
  if (options.length < 2 || options.length > 6) {
    _issue(issues, '$path.options', 'A choice question needs 2-6 options.');
  }
  if (options.any((option) => option.trim().isEmpty)) {
    _issue(issues, '$path.options', 'Must not contain empty values.');
  }
  final normalized = options.map(normalizeIdentityText).toSet();
  if (normalized.length != options.length) {
    _issue(issues, '$path.options', 'Options must be unique.');
  }
  if (question.answers.length != 1) {
    _issue(
      issues,
      '$path.answers',
      'A choice question must have exactly one answer.',
    );
  } else if (options.isNotEmpty && !options.contains(question.answers.single)) {
    _issue(
      issues,
      '$path.answers',
      'The answer must equal one of the options.',
    );
  }
  if (question.caseSensitive) {
    _issue(
      issues,
      '$path.caseSensitive',
      'Only text questions may set caseSensitive.',
    );
  }
}

void _validateTextOnlyQuestion(
  ChunkQuestionDraft question,
  String path,
  List<LearningValidationError> issues,
) {
  if (question.options.isNotEmpty) {
    _issue(
      issues,
      '$path.options',
      'Only choice questions may provide options.',
    );
  }
}

void _issue(List<LearningValidationError> issues, String path, String message) {
  issues.add(LearningValidationError(path: path, message: message));
}
