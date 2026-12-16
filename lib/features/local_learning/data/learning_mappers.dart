import 'dart:convert';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_models.dart';

/// Maps learning objects to Drift rows and back.
LearningPack packFromRows({
  required LearningPackRow pack,
  required List<SourceWordRow> words,
}) {
  final orderedWords = [...words]
    ..sort((left, right) => left.sortIndex.compareTo(right.sortIndex));
  return LearningPack(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    language: LearningLanguage(
      code: pack.languageCode,
      name: pack.languageName,
      nativeName: pack.languageNativeName,
    ),
    contentHash: pack.contentHash,
    source: _sourceFromRow(pack),
    words: orderedWords
        .map(
          (word) =>
              sourceWordFromRow(word, languageCode: pack.languageCode).word,
        )
        .toList(growable: false),
  );
}

SourceWord sourceWordFromRow(
  SourceWordRow row, {
  required String languageCode,
}) {
  return SourceWord(
    packId: row.packId,
    languageCode: languageCode,
    word: learningWordFromPersistedColumns(
      id: row.id,
      headword: row.headword,
      reading: row.reading,
      partOfSpeech: row.partOfSpeech,
      senseKey: row.senseKey,
      definitionsJson: row.definitionsJson,
      examplesJson: row.examplesJson,
      formsJson: row.formsJson,
      questionsJson: row.questionsJson,
    ),
  );
}

/// Rebuilds one source word from the persisted column values shared by Drift
/// and read-only SQLite snapshot imports.
LearningWord learningWordFromPersistedColumns({
  required String id,
  required String headword,
  String? reading,
  String? partOfSpeech,
  required String senseKey,
  required String definitionsJson,
  required String examplesJson,
  required String formsJson,
  required String questionsJson,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    reading: reading,
    partOfSpeech: partOfSpeech,
    definitions: _stringList(definitionsJson),
    examples: _learningExamples(examplesJson),
    senseKey: senseKey,
    forms: _formsFromJson(formsJson),
    questions: _questionsFromJson(questionsJson, wordId: id),
  );
}

/// Rebuilds the optional import origin from the nullable pack columns.
LearningSourceMetadata? _sourceFromRow(LearningPackRow row) {
  final kind = row.sourceKind;
  if (kind == null) {
    return null;
  }
  return LearningSourceMetadata(
    kind: kind,
    fileName: row.sourceFileName,
    sha256: row.sourceSha256,
    pageCount: row.sourcePageCount,
  );
}

LearningPlan planFromRow(
  LearningPlanRow row, {
  List<String> materialIds = const [],
}) => LearningPlan(
  id: row.id,
  languageCode: normalizeLanguageCode(row.languageCode),
  materialIds: materialIds,
  dailyNewCount: row.dailyNewCount,
  createdAt: row.createdAt.toUtc(),
  updatedAt: row.updatedAt.toUtc(),
);

DailyItem dailyItemFromRow(DailyItemRow row) => DailyItem(
  planId: row.planId,
  localDate: row.localDate,
  canonicalWordKey: row.canonicalWordKey,
  itemType: DailyItemType.fromWire(row.itemType),
  status: DailyItemStatus.fromWire(row.status),
  ratedAt: row.ratedAt?.toUtc(),
  learningStage: LearningWordStage.fromWire(row.learningStage),
  learningCorrectCount: row.learningCorrectCount,
  learningWrongStreak: row.learningWrongStreak,
  learningRelearnCount: row.learningRelearnCount,
  learningDictationPassedAt: row.learningDictationPassedAt?.toUtc(),
  reviewDictationQuestionKey: row.reviewDictationQuestionKey,
  reviewOtherQuestionKey: row.reviewOtherQuestionKey,
  reviewDictationPassedAt: row.reviewDictationPassedAt?.toUtc(),
  reviewOtherPassedAt: row.reviewOtherPassedAt?.toUtc(),
  reviewWrongCount: row.reviewWrongCount,
  createdAt: row.createdAt.toUtc(),
);

DailyItemRow dailyItemToRow(DailyItem item) => DailyItemRow(
  planId: item.planId,
  localDate: item.localDate,
  canonicalWordKey: item.canonicalWordKey,
  itemType: item.itemType.wire,
  status: item.status.wire,
  ratedAt: item.ratedAt?.toUtc(),
  learningStage: item.learningStage.wire,
  learningCorrectCount: item.learningCorrectCount,
  learningWrongStreak: item.learningWrongStreak,
  learningRelearnCount: item.learningRelearnCount,
  learningDictationPassedAt: item.learningDictationPassedAt?.toUtc(),
  reviewDictationQuestionKey: item.reviewDictationQuestionKey,
  reviewOtherQuestionKey: item.reviewOtherQuestionKey,
  reviewDictationPassedAt: item.reviewDictationPassedAt?.toUtc(),
  reviewOtherPassedAt: item.reviewOtherPassedAt?.toUtc(),
  reviewWrongCount: item.reviewWrongCount,
  createdAt: item.createdAt.toUtc(),
);

LearningPackRow packToRow(
  LearningPack pack, {
  required bool isBuiltin,
  required DateTime createdAt,
  required DateTime updatedAt,
  String? storageKind,
  String? relativePath,
  int? externalWordCount,
  int? externalQuestionCount,
}) {
  return LearningPackRow(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    languageCode: normalizeLanguageCode(pack.language.code),
    languageName: pack.language.name,
    languageNativeName: pack.language.nativeName,
    contentHash: pack.contentHash,
    isBuiltin: isBuiltin,
    sourceKind: pack.source == null
        ? null
        : normalizeDisplayText(pack.source!.kind),
    sourceFileName: _nullableDisplayText(pack.source?.fileName),
    sourceSha256: _nullableDisplayText(pack.source?.sha256),
    sourcePageCount: pack.source?.pageCount,
    storageKind: storageKind,
    relativePath: relativePath,
    wordCount: externalWordCount,
    questionCount: externalQuestionCount,
    createdAt: createdAt.toUtc(),
    updatedAt: updatedAt.toUtc(),
  );
}

SourceWordRow sourceWordToRow(
  LearningWord word, {
  required String packId,
  required int sortIndex,
}) {
  return SourceWordRow(
    packId: packId,
    id: word.id,
    sortIndex: sortIndex,
    headword: normalizeDisplayText(word.headword),
    reading: _nullableDisplayText(word.reading),
    partOfSpeech: _nullableDisplayText(word.partOfSpeech),
    senseKey: normalizeDisplayText(word.senseKey),
    definitionsJson: jsonEncode(_dedupeTexts(word.definitions)),
    examplesJson: jsonEncode([
      for (final example in word.examples)
        {
          'text': normalizeDisplayText(example.text),
          if (_nullableDisplayText(example.translation) case final translation?)
            'translation': translation,
        },
    ]),
    formsJson: _formsToJson(word.forms),
    questionsJson: jsonEncode([
      for (final question in word.questions) _questionToJson(question),
    ]),
  );
}

CanonicalWord canonicalWordFromRows({
  required CanonicalWordRow row,
  required List<CanonicalQuestionRow> questions,
  required List<SourceWord> sources,
}) {
  final orderedQuestions = [...questions]
    ..sort((left, right) => left.sortIndex.compareTo(right.sortIndex));
  return CanonicalWord(
    key: row.key,
    languageCode: row.languageCode,
    headword: row.headword,
    reading: row.reading,
    partOfSpeech: row.partOfSpeech,
    definitions: _stringList(row.definitionsJson),
    examples: _learningExamples(row.examplesJson),
    senseKey: row.senseKey,
    forms: _formsFromJson(row.formsJson),
    questions: List<LearningQuestion>.unmodifiable([
      for (final question in orderedQuestions)
        if (_questionTypeFromJson(question.type)
            case final LearningQuestionType type?)
          _canonicalQuestionFromRow(question, wordKey: row.key, type: type),
    ]),
    sources: List<SourceWord>.unmodifiable(sources),
  );
}

CanonicalWordRow canonicalWordToRow(CanonicalWord word) => CanonicalWordRow(
  key: word.key,
  languageCode: normalizeLanguageCode(word.languageCode),
  headword: normalizeDisplayText(word.headword),
  reading: _nullableDisplayText(word.reading),
  partOfSpeech: _nullableDisplayText(word.partOfSpeech),
  senseKey: normalizeDisplayText(word.senseKey),
  definitionsJson: jsonEncode(word.definitions),
  examplesJson: jsonEncode([
    for (final example in word.examples)
      {
        'text': normalizeDisplayText(example.text),
        if (example.translation != null)
          'translation': normalizeDisplayText(example.translation!),
      },
  ]),
  formsJson: _formsToJson(word.forms),
);

CanonicalQuestionRow canonicalQuestionToRow({
  required String canonicalWordKey,
  required LearningQuestion question,
  required int sortIndex,
}) => CanonicalQuestionRow(
  canonicalWordKey: canonicalWordKey,
  key: canonicalQuestionKey(question),
  sortIndex: sortIndex,
  type: question.type.jsonValue,
  formKey: question.formKey == null
      ? null
      : normalizeIdentityText(question.formKey!),
  stem: normalizeDisplayText(question.stem),
  optionsJson: jsonEncode(
    question.options.map(normalizeDisplayText).toList(growable: false),
  ),
  optionWordsJson: jsonEncode(
    question.optionWords.map(normalizeDisplayText).toList(growable: false),
  ),
  answersJson: jsonEncode(
    question.answers.map(normalizeDisplayText).toList(growable: false),
  ),
  explanation: _nullableDisplayText(question.explanation),
  caseSensitive: question.caseSensitive,
);

CanonicalWordSourceRow canonicalWordSourceToRow({
  required String canonicalWordKey,
  required SourceWord source,
}) => CanonicalWordSourceRow(
  canonicalWordKey: canonicalWordKey,
  packId: source.packId,
  sourceWordId: source.word.id,
);

Map<String, Object?> _questionToJson(LearningQuestion question) => {
  'id': question.id,
  'type': question.type.jsonValue,
  if (question.formKey case final formKey?) 'formKey': formKey,
  'stem': normalizeDisplayText(question.stem),
  'options': question.options.map(normalizeDisplayText).toList(),
  if (question.optionWords.isNotEmpty)
    'optionWords': question.optionWords
        .map(normalizeDisplayText)
        .toList(growable: false),
  'answers': question.answers.map(normalizeDisplayText).toList(),
  if (_nullableDisplayText(question.explanation) case final explanation?)
    'explanation': explanation,
  'caseSensitive': question.caseSensitive,
};

/// Parses persisted option word labels leniently.
///
/// Malformed JSON, non-string entries, blank labels or a length that does not
/// match [optionsLength] all fall back to an empty list so generated labels
/// never block study.
List<String> optionWordsFromJson(String source, {required int optionsLength}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    return const [];
  }
  return _optionWordsFromValue(decoded, optionsLength: optionsLength);
}

List<String> _optionWordsFromValue(
  Object? value, {
  required int optionsLength,
}) {
  if (value is! List || value.length != optionsLength) {
    return const [];
  }
  final result = <String>[];
  for (final item in value) {
    if (item is! String || item.trim().isEmpty) {
      return const [];
    }
    result.add(normalizeDisplayText(item));
  }
  return result;
}

List<LearningQuestion> _questionsFromJson(
  String source, {
  required String wordId,
}) {
  final decoded = jsonDecode(source);
  if (decoded is! List) {
    throw StateError('Expected a persisted JSON question array.');
  }
  return [
    for (final value in decoded)
      if (value is Map)
        ..._parsePersistedQuestion(
          Map<String, Object?>.from(value),
          wordId: wordId,
        ),
  ];
}

List<LearningQuestion> _parsePersistedQuestion(
  Map<String, Object?> map, {
  required String wordId,
}) {
  final id = map['id'];
  final rawType = map['type'];
  final stem = map['stem'];
  if (id is! String || rawType is! String || stem is! String) {
    throw StateError('Persisted question is missing identity fields.');
  }
  final type = _questionTypeFromJson(rawType);
  if (type == null) {
    return const [];
  }
  final rawOptions = map['options'];
  final options = rawOptions == null
      ? const <String>[]
      : _stringList(jsonEncode(rawOptions));
  final answers = map['answers'];
  final formKey = map['formKey'];
  return [
    LearningQuestion(
      id: id,
      wordId: wordId,
      type: type,
      formKey: formKey is String ? normalizeIdentityText(formKey) : null,
      stem: stem,
      options: options,
      // Non-choice questions cannot carry option labels in any export format,
      // so drop any locally persisted labels instead of failing a later
      // backup encode.
      optionWords: type == LearningQuestionType.choice
          ? _optionWordsFromValue(
              map['optionWords'],
              optionsLength: options.length,
            )
          : const [],
      answers: answers == null ? const [] : _stringList(jsonEncode(answers)),
      explanation: map['explanation'] as String?,
      caseSensitive: map['caseSensitive'] == true,
    ),
  ];
}

LearningQuestion _canonicalQuestionFromRow(
  CanonicalQuestionRow question, {
  required String wordKey,
  required LearningQuestionType type,
}) {
  final options = _stringList(question.optionsJson);
  return LearningQuestion(
    id: question.key,
    wordId: wordKey,
    type: type,
    formKey: question.formKey,
    stem: question.stem,
    options: options,
    optionWords: type == LearningQuestionType.choice
        ? optionWordsFromJson(
            question.optionWordsJson,
            optionsLength: options.length,
          )
        : const [],
    answers: _stringList(question.answersJson),
    explanation: question.explanation,
    caseSensitive: question.caseSensitive,
  );
}

LearningQuestionType? _questionTypeFromJson(String value) {
  const supported = {
    LearningQuestionType.choice,
    LearningQuestionType.fillBlank,
    LearningQuestionType.dictation,
  };
  for (final type in supported) {
    if (type.jsonValue == value) return type;
  }
  return null;
}

String _formsToJson(List<LearningForm> forms) => jsonEncode([
  for (final form in forms)
    {
      'key': normalizeIdentityText(form.key),
      'text': normalizeDisplayText(form.text),
      if (_nullableDisplayText(form.label) case final label?) 'label': label,
    },
]);

List<LearningForm> _formsFromJson(String source) {
  final decoded = jsonDecode(source);
  if (decoded is! List) {
    throw StateError('Expected a persisted JSON form array.');
  }
  return decoded
      .map((value) {
        if (value is! Map) {
          throw StateError('Expected an object in a persisted form array.');
        }
        final map = Map<String, Object?>.from(value);
        final key = map['key'];
        final text = map['text'];
        if (key is! String || text is! String) {
          throw StateError('Persisted form is missing identity fields.');
        }
        return LearningForm(
          key: key,
          text: text,
          label: map['label'] as String?,
        );
      })
      .toList(growable: false);
}

List<String> _stringList(String source) {
  final decoded = jsonDecode(source);
  if (decoded is! List || decoded.any((value) => value is! String)) {
    throw StateError('Expected a persisted JSON string array.');
  }
  return decoded.cast<String>().toList(growable: false);
}

List<LearningExample> _learningExamples(String source) {
  final decoded = jsonDecode(source);
  if (decoded is! List) {
    throw StateError('Expected a persisted JSON example array.');
  }
  return decoded
      .map((value) {
        if (value is! Map) {
          throw StateError('Expected an object in a persisted example array.');
        }
        final map = Map<String, Object?>.from(value);
        final text = map['text'];
        if (text is! String) {
          throw StateError(
            'Expected example text in persisted learning content.',
          );
        }
        final translation = map['translation'];
        return LearningExample(
          text: text,
          translation: translation is String ? translation : null,
        );
      })
      .toList(growable: false);
}

List<String> _dedupeTexts(Iterable<String> values) {
  final result = <String>[];
  final seen = <String>{};
  for (final value in values) {
    final normalized = normalizeDisplayText(value);
    if (normalized.isNotEmpty && seen.add(normalizeIdentityText(normalized))) {
      result.add(normalized);
    }
  }
  return result;
}

String? _nullableDisplayText(String? value) {
  if (value == null) return null;
  final normalized = normalizeDisplayText(value);
  return normalized.isEmpty ? null : normalized;
}
