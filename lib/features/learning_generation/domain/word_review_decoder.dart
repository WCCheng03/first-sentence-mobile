import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_errors.dart';
import 'word_generation_contracts.dart';

/// Maximum number of findings one word review may return.
const int maxWordReviewFindings = 20;

const Set<String> _rootFields = {'verdict', 'findings'};
const Set<String> _findingFields = {'code', 'formKey', 'questionIndex'};

const Map<String, WordReviewFindingCode> _findingCodes = {
  'meaningMismatch': WordReviewFindingCode.meaningMismatch,
  'formMismatch': WordReviewFindingCode.formMismatch,
  'questionCoverage': WordReviewFindingCode.questionCoverage,
  'answerMismatch': WordReviewFindingCode.answerMismatch,
  'contextMismatch': WordReviewFindingCode.contextMismatch,
  'other': WordReviewFindingCode.other,
};

/// Strictly decodes an issue-only word review.
///
/// Only fixed verdicts and finding codes are accepted. A revised word is not
/// part of the contract and is rejected like any other unknown field.
class WordReviewDecoder {
  const WordReviewDecoder();

  WordReviewResult decode(Object? raw) {
    final root = readWordComponentObject(raw, contractName: 'word review');
    final errors = <LearningValidationError>[];
    checkWordComponentFields(root, _rootFields, r'$', errors);

    final verdict = _parseVerdict(root, errors);
    final findings = _parseFindings(root, errors);
    if (errors.isNotEmpty) {
      throw LearningFormatException(
        List<LearningValidationError>.unmodifiable(errors),
      );
    }
    return WordReviewResult(
      verdict: verdict!,
      findings: List<WordReviewFinding>.unmodifiable(findings),
    );
  }

  WordReviewVerdict? _parseVerdict(
    Map<String, Object?> root,
    List<LearningValidationError> errors,
  ) {
    if (!root.containsKey('verdict')) {
      _error(errors, 'verdict', 'Is required.');
      return null;
    }
    final value = root['verdict'];
    if (value == 'ok') {
      return WordReviewVerdict.ok;
    }
    if (value == 'fixable') {
      return WordReviewVerdict.fixable;
    }
    _error(errors, 'verdict', 'Unsupported review verdict.');
    return null;
  }

  List<WordReviewFinding> _parseFindings(
    Map<String, Object?> root,
    List<LearningValidationError> errors,
  ) {
    if (!root.containsKey('findings')) {
      _error(errors, 'findings', 'Is required.');
      return const <WordReviewFinding>[];
    }
    final raw = root['findings'];
    if (raw is! List) {
      _error(errors, 'findings', 'Must be an array.');
      return const <WordReviewFinding>[];
    }
    if (raw.length > maxWordReviewFindings) {
      _error(
        errors,
        'findings',
        'Must not contain more than $maxWordReviewFindings findings.',
      );
    }

    final findings = <WordReviewFinding>[];
    for (var index = 0; index < raw.length; index++) {
      final path = 'findings[$index]';
      final errorCount = errors.length;
      if (raw[index] is! Map) {
        _error(errors, path, 'Must be an object.');
        continue;
      }
      final map = _asStringKeyedMap(raw[index] as Map);
      checkWordComponentFields(map, _findingFields, path, errors);

      final codeValue = _requiredText(map, 'code', '$path.code', errors);
      final code = _findingCodes[codeValue];
      if (codeValue != null && code == null) {
        _error(errors, '$path.code', 'Unsupported finding code.');
      }
      final formKey = _optionalFormKey(map, '$path.formKey', errors);
      final questionIndex = _optionalQuestionIndex(
        map,
        '$path.questionIndex',
        errors,
      );
      if (errors.length == errorCount && code != null) {
        findings.add(
          WordReviewFinding(
            code: code,
            formKey: formKey,
            questionIndex: questionIndex,
          ),
        );
      }
    }
    return findings;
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

  String? _optionalFormKey(
    Map<String, Object?> map,
    String path,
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
    if (!isValidFormKey(value)) {
      _error(errors, path, formKeyRequirement);
      return null;
    }
    return value;
  }

  int? _optionalQuestionIndex(
    Map<String, Object?> map,
    String path,
    List<LearningValidationError> errors,
  ) {
    final value = map['questionIndex'];
    if (value == null) {
      return null;
    }
    if (value is! int || value < 0) {
      _error(errors, path, 'Must be a non-negative integer or null.');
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

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  return <String, Object?>{
    for (final entry in source.entries) entry.key.toString(): entry.value,
  };
}
