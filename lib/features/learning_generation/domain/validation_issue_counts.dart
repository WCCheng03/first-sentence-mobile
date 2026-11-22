import '../../local_learning/domain/learning_errors.dart';

/// Fixed, content-free labels for decoder validation failures.
///
/// Only these labels ever reach diagnostics. The decoder message and the JSON
/// path stay local: they can contain generated text, so neither is exported.
enum ValidationIssueCategory {
  invalidJson,
  missingField,
  invalidType,
  questionFormat,
  questionCoverage,
  keyFormat,
  language,
  wordCount,
  other,
}

/// Maps one decoder error to a stable label.
///
/// The rules intentionally match the decoder's fixed English messages rather
/// than echoing them. Unknown messages fall back to [ValidationIssueCategory
/// .other], so a new decoder message can never leak content into diagnostics.
ValidationIssueCategory validationIssueCategoryOf(
  LearningValidationError error,
) {
  final message = error.message.toLowerCase();
  final path = error.path.toLowerCase();

  if (message.contains('valid json') ||
      message.contains('json object') ||
      message.contains('json string') ||
      message.contains('not parseable')) {
    return ValidationIssueCategory.invalidJson;
  }
  if (message.contains('at most 20 words') ||
      message.contains('exactly one word') ||
      message.contains('too many words')) {
    return ValidationIssueCategory.wordCount;
  }
  if (message.contains('language code') ||
      message.contains('fixed language') ||
      path.contains('language')) {
    return ValidationIssueCategory.language;
  }
  if (message.contains('playable general question') ||
      message.contains('at least two') ||
      message.contains('question coverage') ||
      message.contains('at least one question') ||
      message.contains('at least one form') ||
      message.contains('base form')) {
    return ValidationIssueCategory.questionCoverage;
  }
  if (message.contains('options') ||
      message.contains('casesensitive') ||
      message.contains('underscore') ||
      message.contains('exactly one answer') ||
      message.contains('answer must equal') ||
      message.contains('only text questions') ||
      message.contains('only choice questions') ||
      message.contains('unsupported question type')) {
    return ValidationIssueCategory.questionFormat;
  }
  if (message.contains('sensekey') ||
      message.contains('formkey') ||
      path.contains('sensekey') ||
      path.contains('formkey') ||
      message.contains('lowercase') ||
      message.contains('invalid key')) {
    return ValidationIssueCategory.keyFormat;
  }
  if (message.contains('must not be empty') ||
      message.contains('non-empty value') ||
      message.contains('must contain') ||
      message.contains('must be unique') ||
      message.contains('must be provided')) {
    return ValidationIssueCategory.missingField;
  }
  if (message.contains('must be an object') ||
      message.contains('must be an array') ||
      message.contains('must be a string') ||
      message.contains('must be a boolean') ||
      message.contains('must be an integer') ||
      message.contains('unsupported')) {
    return ValidationIssueCategory.invalidType;
  }
  return ValidationIssueCategory.other;
}

/// Immutable, redacted tally of the validation errors that triggered repairs.
///
/// Persisted with the task snapshot so counts survive a restart and can be
/// compared before/after prompt changes. This is the data source for the
/// baseline described in docs/learning-generation-followups.md.
class ValidationIssueCounts {
  const ValidationIssueCounts() : _counts = const {};

  ValidationIssueCounts._(this._counts);

  final Map<ValidationIssueCategory, int> _counts;

  int get total => _counts.values.fold<int>(0, (sum, count) => sum + count);

  int countFor(ValidationIssueCategory category) => _counts[category] ?? 0;

  /// Categories ordered by descending count, then by declaration order.
  List<MapEntry<ValidationIssueCategory, int>> get sortedByCount {
    final entries = _counts.entries.toList(growable: false);
    entries.sort((a, b) {
      final byCount = b.value.compareTo(a.value);
      return byCount != 0 ? byCount : a.key.index.compareTo(b.key.index);
    });
    return List<MapEntry<ValidationIssueCategory, int>>.unmodifiable(entries);
  }

  ValidationIssueCategory? get topCategory =>
      sortedByCount.isEmpty ? null : sortedByCount.first.key;

  ValidationIssueCounts record(Iterable<LearningValidationError> errors) {
    if (errors.isEmpty) return this;
    final next = <ValidationIssueCategory, int>{..._counts};
    for (final error in errors) {
      final category = validationIssueCategoryOf(error);
      next[category] = (next[category] ?? 0) + 1;
    }
    return ValidationIssueCounts._(Map.unmodifiable(next));
  }

  Map<String, Object?> toJson() => <String, Object?>{
    for (final entry in _counts.entries) entry.key.name: entry.value,
  };

  factory ValidationIssueCounts.fromJson(Map<String, Object?> json) {
    final counts = <ValidationIssueCategory, int>{};
    for (final category in ValidationIssueCategory.values) {
      final value = json[category.name];
      if (value is int && value > 0) counts[category] = value;
    }
    return ValidationIssueCounts._(Map.unmodifiable(counts));
  }

  /// Flat allow-listed keys only: AppDiagnostics drops maps and lists, and
  /// truncates string labels to 40 characters.
  Map<String, Object?> toDiagnosticMap() {
    final result = <String, Object?>{'validationIssueTotal': total};
    final ranked = sortedByCount;
    if (ranked.isEmpty) return result;
    result['validationIssueTop'] = ranked.first.key.name;
    result['validationIssueTopCount'] = ranked.first.value;
    final breakdown = ranked
        .take(3)
        .map((entry) => '${entry.key.name}:${entry.value}')
        .join('-');
    result['validationIssueBreakdown'] = breakdown.length <= 40
        ? breakdown
        : breakdown.substring(0, 40);
    return result;
  }
}
