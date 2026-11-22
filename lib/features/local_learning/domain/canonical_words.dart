import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'learning_models.dart';

final RegExp _whitespace = RegExp(r'\s+');

/// Normalizes a language code for identity and filtering.
String normalizeLanguageCode(String value) => value.trim().toLowerCase();

/// Trims and folds whitespace while preserving the source's display casing.
String normalizeDisplayText(String value) =>
    value.trim().replaceAll(_whitespace, ' ');

/// Normalizes text used in case-insensitive identity and dedupe keys.
String normalizeIdentityText(String value) =>
    normalizeDisplayText(value).toLowerCase();

/// Stable identity for one language + spelling + sense.
String canonicalWordKey({
  required String languageCode,
  required String headword,
  required String senseKey,
}) {
  return jsonEncode([
    normalizeLanguageCode(languageCode),
    normalizeIdentityText(headword),
    normalizeIdentityText(senseKey),
  ]);
}

/// Pattern every senseKey must match.
///
/// Sense keys are identity, never display text, so the design contract keeps
/// them to 1-64 characters of lowercase ASCII letters, digits, dots,
/// underscores and hyphens, starting with a letter or a digit.
final RegExp senseKeyPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$');

/// Pattern every form key must match once identity-normalized.
///
/// Form keys stay short because questions and rotation reference them: 1-32
/// characters starting with a letter, then lowercase letters, digits or
/// underscores.
final RegExp formKeyPattern = RegExp(r'^[a-z][a-z0-9_]{0,31}$');

/// Message reported when a senseKey breaks [senseKeyPattern].
const String senseKeyRequirement =
    'Must be 1-64 characters of lowercase letters, numbers, ".", "_" or '
    '"-", starting with a letter or number.';

/// Message reported when a form key breaks [formKeyPattern].
const String formKeyRequirement =
    'Must be 1-32 characters starting with a letter, then lowercase '
    'letters, numbers or "_".';

/// Whether [value] is a senseKey the content and backup codecs accept.
bool isValidSenseKey(String value) => senseKeyPattern.hasMatch(value);

/// Whether [value] is a form key the content and backup codecs accept.
///
/// Both codecs compare and store form keys identity-normalized, so callers
/// pass the normalized key.
bool isValidFormKey(String value) => formKeyPattern.hasMatch(value);

/// The three identity parts encoded by a [canonicalWordKey].
class CanonicalWordIdentity {
  const CanonicalWordIdentity({
    required this.languageCode,
    required this.headword,
    required this.senseKey,
  });

  /// Decodes a [canonicalWordKey]; returns null when [key] is not one.
  static CanonicalWordIdentity? tryParse(String key) {
    Object? decoded;
    try {
      decoded = jsonDecode(key);
    } on FormatException {
      return null;
    }
    if (decoded is! List || decoded.length != 3) {
      return null;
    }
    if (decoded.any((part) => part is! String)) {
      return null;
    }
    return CanonicalWordIdentity(
      languageCode: decoded[0] as String,
      headword: decoded[1] as String,
      senseKey: decoded[2] as String,
    );
  }

  final String languageCode;
  final String headword;
  final String senseKey;
}

/// Whether a dictation question targets an excluded inflected form.
bool isExcludedStudyQuestionType(LearningQuestionType type, {String? formKey}) {
  return type == LearningQuestionType.dictation &&
      formKey != null &&
      normalizeIdentityText(formKey) != 'base';
}

/// Returns [word] without non-base-form dictation questions.
///
/// The source content is left untouched so imports, exports and backups remain
/// lossless. This projection is only used by the learning session.
CanonicalWord filterStudyQuestions(CanonicalWord word) {
  final questions = <LearningQuestion>[
    for (final question in word.questions)
      if (!isExcludedStudyQuestionType(
        question.type,
        formKey: question.formKey,
      ))
        question,
  ];
  if (questions.length == word.questions.length) {
    return word;
  }
  return CanonicalWord(
    key: word.key,
    languageCode: word.languageCode,
    headword: word.headword,
    senseKey: word.senseKey,
    reading: word.reading,
    partOfSpeech: word.partOfSpeech,
    definitions: word.definitions,
    examples: word.examples,
    forms: word.forms,
    questions: List<LearningQuestion>.unmodifiable(questions),
    sources: word.sources,
  );
}

/// Whether a question is usable as the required base-form dictation.
///
/// Learning content can declare dictation for inflected forms, but the study
/// flow intentionally checks only the headword's base form.
bool isBaseFormDictationQuestion(LearningQuestion question) =>
    question.type == LearningQuestionType.dictation &&
    (question.formKey == null ||
        question.formKey!.trim().toLowerCase() == 'base');

/// Stable grading key for a question.
///
/// Source IDs, word IDs, and explanations are deliberately excluded so the
/// same question from multiple packs shares one progress stream.
/// The targeted word form ([LearningQuestion.formKey]) is part of the
/// signature so questions for different forms keep separate progress.
String canonicalQuestionKey(LearningQuestion question) {
  final signature = <Object?>[
    question.type.jsonValue,
    normalizeIdentityText(question.formKey ?? ''),
    normalizeIdentityText(question.stem),
    question.options
        .map(normalizeIdentityText)
        .where((value) => value.isNotEmpty)
        .toList(growable: false),
    question.answers
        .map(
          (answer) => question.caseSensitive
              ? normalizeDisplayText(answer)
              : normalizeIdentityText(answer),
        )
        .where((value) => value.isNotEmpty)
        .toList(growable: false),
    question.caseSensitive,
  ];
  final bytes = utf8.encode(jsonEncode(signature));
  return sha256.convert(bytes).toString();
}

/// Merges source words by canonical identity.
///
/// Source order is significant: the first non-empty reading, part of speech,
/// and explanation win, while merged collections preserve first-seen order.
List<CanonicalWord> buildCanonicalWords(List<SourceWord> sources) {
  final builders = <String, _CanonicalWordBuilder>{};
  for (final source in sources) {
    final word = source.word;
    final key = canonicalWordKey(
      languageCode: source.languageCode,
      headword: word.headword,
      senseKey: word.senseKey,
    );
    final builder = builders.putIfAbsent(
      key,
      () => _CanonicalWordBuilder(key: key, source: source),
    );
    builder.add(source);
  }
  return builders.values
      .map((builder) => builder.build())
      .toList(growable: false);
}

class _CanonicalWordBuilder {
  _CanonicalWordBuilder({required this.key, required SourceWord source})
    : languageCode = normalizeLanguageCode(source.languageCode),
      headword = normalizeDisplayText(source.word.headword),
      senseKey = normalizeDisplayText(source.word.senseKey);

  final String key;
  final String languageCode;
  final String headword;
  final String senseKey;
  final List<String> definitions = [];
  final Set<String> _definitionKeys = {};
  final List<LearningExample> examples = [];
  final Set<String> _exampleKeys = {};
  final List<LearningForm> forms = [];
  final Set<String> _formKeys = {};
  final Map<String, _CanonicalQuestionBuilder> _questions = {};
  final List<SourceWord> sources = [];

  String? reading;
  String? partOfSpeech;

  void add(SourceWord source) {
    sources.add(source);
    final word = source.word;

    reading ??= _nonEmptyDisplayText(word.reading);
    partOfSpeech ??= _nonEmptyDisplayText(word.partOfSpeech);

    for (final definition in word.definitions) {
      _addUniqueText(definitions, _definitionKeys, definition);
    }
    for (final example in word.examples) {
      _addExample(example);
    }
    for (final form in word.forms) {
      _addForm(form);
    }
    for (final question in word.questions) {
      final questionKey = canonicalQuestionKey(question);
      final builder = _questions.putIfAbsent(
        questionKey,
        () => _CanonicalQuestionBuilder(
          key: questionKey,
          question: _normalizeQuestion(question),
        ),
      );
      builder.addExplanation(question.explanation);
    }
  }

  void _addForm(LearningForm form) {
    final key = normalizeIdentityText(form.key);
    if (key.isEmpty || !_formKeys.add(key)) {
      return;
    }
    forms.add(
      LearningForm(
        key: key,
        text: normalizeDisplayText(form.text),
        label: _nonEmptyDisplayText(form.label),
      ),
    );
  }

  void _addExample(LearningExample example) {
    final text = _nonEmptyDisplayText(example.text);
    if (text == null) {
      return;
    }
    final translation = _nonEmptyDisplayText(example.translation);
    final exampleKey = jsonEncode([
      normalizeIdentityText(text),
      translation == null ? null : normalizeIdentityText(translation),
    ]);
    if (_exampleKeys.add(exampleKey)) {
      examples.add(LearningExample(text: text, translation: translation));
    }
  }

  CanonicalWord build() {
    return CanonicalWord(
      key: key,
      languageCode: languageCode,
      headword: headword,
      senseKey: senseKey,
      reading: reading,
      partOfSpeech: partOfSpeech,
      definitions: List<String>.unmodifiable(definitions),
      examples: List<LearningExample>.unmodifiable(examples),
      forms: List<LearningForm>.unmodifiable(forms),
      questions: List<LearningQuestion>.unmodifiable(
        _questions.values.map((builder) => builder.build(key)),
      ),
      sources: List<SourceWord>.unmodifiable(sources),
    );
  }
}

class _CanonicalQuestionBuilder {
  _CanonicalQuestionBuilder({required this.key, required this.question})
    : explanation = _nonEmptyDisplayText(question.explanation);

  final String key;
  final LearningQuestion question;
  String? explanation;

  void addExplanation(String? candidate) {
    if (explanation != null) {
      return;
    }
    explanation = _nonEmptyDisplayText(candidate);
  }

  LearningQuestion build(String wordKey) {
    return LearningQuestion(
      id: key,
      wordId: wordKey,
      type: question.type,
      stem: question.stem,
      options: List<String>.unmodifiable(question.options),
      answers: List<String>.unmodifiable(question.answers),
      explanation: explanation,
      caseSensitive: question.caseSensitive,
      formKey: question.formKey,
    );
  }
}

LearningQuestion _normalizeQuestion(LearningQuestion question) {
  final stem = _nonEmptyDisplayText(question.stem) ?? '';
  final options = question.options
      .map(normalizeDisplayText)
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  final answers = question.answers
      .map(normalizeDisplayText)
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  return LearningQuestion(
    id: question.id,
    wordId: question.wordId,
    type: question.type,
    stem: stem,
    options: options,
    answers: answers,
    explanation: _nonEmptyDisplayText(question.explanation),
    caseSensitive: question.caseSensitive,
    formKey: question.formKey,
  );
}

void _addUniqueText(List<String> values, Set<String> keys, String value) {
  final display = _nonEmptyDisplayText(value);
  if (display == null) {
    return;
  }
  if (keys.add(normalizeIdentityText(display))) {
    values.add(display);
  }
}

String? _nonEmptyDisplayText(String? value) {
  if (value == null) {
    return null;
  }
  final normalized = normalizeDisplayText(value);
  return normalized.isEmpty ? null : normalized;
}
