import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';
import 'word_generation_contracts.dart';

const Set<String> _rootFields = {'questions'};
const Set<String> _questionFields = {
  'type',
  'stem',
  'options',
  'answers',
  'explanation',
  'caseSensitive',
  'formKey',
};

final RegExp _fillBlankPattern = RegExp(r'_{3,}');

/// Decodes one question batch without letting one bad item discard the rest.
///
/// Root-shape failures throw; item failures are returned as path-specific
/// errors in [QuestionBatchDecodeResult.rejected]. All messages are local and
/// fixed, so provider content never reaches diagnostics.
class QuestionBatchDecoder {
  const QuestionBatchDecoder();

  QuestionBatchDecodeResult decode(
    Object? raw, {
    required Set<String> allowedFormKeys,
  }) {
    final root = readWordComponentObject(raw, contractName: 'question batch');
    final rootErrors = <LearningValidationError>[];
    checkWordComponentFields(root, _rootFields, r'$', rootErrors);
    final rawQuestions = _requiredList(
      root,
      'questions',
      'questions',
      rootErrors,
    );
    if (rootErrors.isNotEmpty) {
      throw LearningFormatException(
        List<LearningValidationError>.unmodifiable(rootErrors),
      );
    }

    final allowedKeys = allowedFormKeys.map(normalizeIdentityText).toSet();
    final questions = <ChunkQuestionDraft>[];
    final rejected = <LearningValidationError>[];
    for (var index = 0; index < rawQuestions!.length; index++) {
      final errors = <LearningValidationError>[];
      final question = _parseQuestion(
        rawQuestions[index],
        'questions[$index]',
        allowedKeys,
        errors,
      );
      if (errors.isEmpty) {
        questions.add(question!);
      } else {
        rejected.addAll(errors);
      }
    }
    return QuestionBatchDecodeResult(
      questions: List<ChunkQuestionDraft>.unmodifiable(questions),
      rejected: List<LearningValidationError>.unmodifiable(rejected),
    );
  }

  ChunkQuestionDraft? _parseQuestion(
    Object? raw,
    String path,
    Set<String> allowedFormKeys,
    List<LearningValidationError> errors,
  ) {
    if (raw is! Map) {
      _error(errors, path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    checkWordComponentFields(map, _questionFields, path, errors);

    final rawType = _requiredText(map, 'type', '$path.type', errors);
    final type = _questionTypeFromJson(rawType);
    if (rawType != null && type == null) {
      _error(errors, '$path.type', 'Unsupported question type.');
    }
    final stem = _requiredText(map, 'stem', '$path.stem', errors);
    final answers = _parseStringArray(
      map['answers'],
      '$path.answers',
      errors,
      minimum: 1,
      maximum: 20,
      isRequired: true,
    );

    final hasOptions = map['options'] != null;
    var options = const <String>[];
    if (type == LearningQuestionType.choice) {
      if (!hasOptions) {
        _error(errors, '$path.options', 'A choice question needs 2-6 options.');
      } else {
        options = _parseStringArray(
          map['options'],
          '$path.options',
          errors,
          minimum: 2,
          maximum: 6,
          isRequired: true,
        );
        final seenOptions = <String>{};
        for (var index = 0; index < options.length; index++) {
          if (!seenOptions.add(normalizeIdentityText(options[index]))) {
            _error(errors, '$path.options[$index]', 'Options must be unique.');
          }
        }
      }
    } else if (hasOptions) {
      _error(
        errors,
        '$path.options',
        'Only choice questions may provide options.',
      );
    }

    final explanation = _optionalText(
      map,
      'explanation',
      '$path.explanation',
      errors,
    );
    final caseSensitive = _optionalBoolean(
      map,
      'caseSensitive',
      '$path.caseSensitive',
      errors,
    );
    if (type == LearningQuestionType.choice && map['caseSensitive'] != null) {
      _error(
        errors,
        '$path.caseSensitive',
        'Only text questions may set caseSensitive.',
      );
    }
    final formKey = _optionalFormKey(
      map,
      '$path.formKey',
      allowedFormKeys,
      errors,
    );

    if (type == LearningQuestionType.choice) {
      if (answers.length != 1) {
        _error(
          errors,
          '$path.answers',
          'A choice question must have exactly one answer.',
        );
      } else if (options.isNotEmpty && !options.contains(answers.single)) {
        _error(
          errors,
          '$path.answers',
          'The answer must equal one of the options.',
        );
      }
    }
    if (type == LearningQuestionType.fillBlank &&
        stem != null &&
        !_fillBlankPattern.hasMatch(stem)) {
      _error(
        errors,
        '$path.stem',
        'A fill_blank stem must contain at least three underscores.',
      );
    }

    if (type == null || stem == null) {
      return null;
    }
    return ChunkQuestionDraft(
      type: type,
      stem: normalizeDisplayText(stem),
      answers: List<String>.unmodifiable(answers),
      options: List<String>.unmodifiable(options),
      explanation: explanation == null
          ? null
          : normalizeDisplayText(explanation),
      caseSensitive: caseSensitive ?? false,
      formKey: formKey,
    );
  }

  String? _optionalFormKey(
    Map<String, Object?> map,
    String path,
    Set<String> allowedFormKeys,
    List<LearningValidationError> errors,
  ) {
    final value = map['formKey'];
    if (value == null) {
      return null;
    }
    if (value is! String) {
      _error(errors, path, 'Must be a string or null.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(
        errors,
        path,
        'Must not be empty. Omit the field for a general question.',
      );
      return null;
    }
    if (!isValidFormKey(value)) {
      _error(errors, path, formKeyRequirement);
      return null;
    }
    if (!allowedFormKeys.contains(value)) {
      _error(errors, path, 'Unknown form key.');
      return null;
    }
    return value;
  }

  List<String> _parseStringArray(
    Object? raw,
    String path,
    List<LearningValidationError> errors, {
    required int minimum,
    required int maximum,
    required bool isRequired,
  }) {
    if (isRequired && raw == null) {
      _error(errors, path, 'Is required.');
      return const <String>[];
    }
    if (raw is! List) {
      _error(errors, path, 'Must be an array.');
      return const <String>[];
    }
    if (raw.length < minimum || raw.length > maximum) {
      _error(
        errors,
        path,
        'Must contain between $minimum and $maximum values.',
      );
    }

    final result = <String>[];
    var hasEmpty = false;
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String) {
        _error(errors, '$path[$index]', 'Must be a string.');
      } else if (value.trim().isEmpty) {
        hasEmpty = true;
      } else {
        result.add(normalizeDisplayText(value));
      }
    }
    if (hasEmpty) {
      _error(errors, path, 'Must not contain empty values.');
    }
    return result;
  }

  List<Object?>? _requiredList(
    Map<String, Object?> map,
    String key,
    String path,
    List<LearningValidationError> errors,
  ) {
    if (!map.containsKey(key)) {
      _error(errors, path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! List) {
      _error(errors, path, 'Must be an array.');
      return null;
    }
    return value;
  }

  String? _requiredText(
    Map<String, Object?> map,
    String key,
    String path,
    List<LearningValidationError> errors,
  ) {
    if (!map.containsKey(key)) {
      _error(errors, path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! String) {
      _error(errors, path, 'Must be a string.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(errors, path, 'Must not be empty.');
      return null;
    }
    return value;
  }

  String? _optionalText(
    Map<String, Object?> map,
    String key,
    String path,
    List<LearningValidationError> errors,
  ) {
    final value = map[key];
    if (value == null) {
      return null;
    }
    if (value is! String) {
      _error(errors, path, 'Must be a string.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(errors, path, 'Must not be empty.');
      return null;
    }
    return value;
  }

  bool? _optionalBoolean(
    Map<String, Object?> map,
    String key,
    String path,
    List<LearningValidationError> errors,
  ) {
    final value = map[key];
    if (value == null) {
      return null;
    }
    if (value is! bool) {
      _error(errors, path, 'Must be a boolean.');
      return null;
    }
    return value;
  }

  void _error(
    List<LearningValidationError> errors,
    String path,
    String message,
  ) {
    errors.add(LearningValidationError(path: path, message: message));
  }
}

LearningQuestionType? _questionTypeFromJson(String? value) {
  for (final type in LearningQuestionType.values) {
    if (type.jsonValue == value) {
      return type;
    }
  }
  return null;
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  return <String, Object?>{
    for (final entry in source.entries) entry.key.toString(): entry.value,
  };
}
