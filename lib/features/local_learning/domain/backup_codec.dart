import 'dart:convert';

import 'canonical_words.dart';
import 'content_codec.dart';
import 'learning_errors.dart';
import 'learning_models.dart';
import 'learning_reminder.dart';
import 'legacy_material_derivation.dart';
import 'study_schedule.dart';

/// Maximum accepted size of a complete learning backup.
const int maxLearningBackupBytes = 100 * 1024 * 1024;

/// Maximum combined number of review events and answer attempts.
const int maxLearningBackupReviewAndAttemptCount = 500000;

/// One global mastered-word mark inside a backup.
class MasteredWordEntry {
  const MasteredWordEntry({
    required this.canonicalWordKey,
    required this.languageCode,
    required this.masteredAt,
  });

  final String canonicalWordKey;
  final String languageCode;
  final DateTime masteredAt;
}

/// A complete, validated local learning backup.
///
/// Cards are deliberately absent because they are a rebuildable projection of
/// [reviewEvents]. Canonical words are included for inspection and validation,
/// but restore always rebuilds them from [sources]. Legacy v3-v5 domain records
/// are validated during decoding and intentionally discarded.
class LearningBackup {
  const LearningBackup({
    required this.createdAt,
    required this.appVersion,
    required this.sources,
    required this.canonicalWords,
    required this.plan,
    required this.reviewEvents,
    required this.attempts,
    required this.dailyItems,
    required this.questionProgress,
    this.languages = const <LearningLanguage>[],
    this.masteredWords = const <MasteredWordEntry>[],
    this.reminder = LearningReminderConfig.defaults,
    this.schemaVersion = currentSchemaVersion,
  });

  static const String format = 'langrage.learning-backup';
  static const String formatValue = format;
  static const int currentSchemaVersion = 10;

  final int schemaVersion;
  final DateTime createdAt;
  final String appVersion;
  final List<LearningPack> sources;
  final List<CanonicalWord> canonicalWords;
  final LearningPlan? plan;
  final List<ReviewEvent> reviewEvents;
  final List<LearningAttempt> attempts;
  final List<DailyItem> dailyItems;
  final List<LearningQuestionProgress> questionProgress;
  final List<LearningLanguage> languages;

  /// Global mastered-word marks captured at export time.
  final List<MasteredWordEntry> masteredWords;
  final LearningReminderConfig reminder;

  /// Temporary UI compatibility while data-management screens are migrated.
  List<LearningPack> get packs => sources;

  /// Temporary UI compatibility for the single optional plan.
  List<LearningPlan> get plans =>
      plan == null ? const <LearningPlan>[] : <LearningPlan>[plan!];

  /// Temporary UI compatibility for the single optional plan.
  String? get selectedPlanId => plan?.id;
}

/// One immutable, locally stored answer attempt.
class LearningAttempt {
  const LearningAttempt({
    required this.id,
    required this.planId,
    String? canonicalWordKey,
    String? wordId,
    String? canonicalQuestionKey,
    String? questionId,
    required this.answeredAt,
    required this.answer,
    required this.correct,
  }) : canonicalWordKey = canonicalWordKey ?? wordId ?? '',
       canonicalQuestionKey = canonicalQuestionKey ?? questionId ?? '',
       assert(canonicalWordKey != null || wordId != null),
       assert(
         canonicalWordKey == null ||
             wordId == null ||
             canonicalWordKey == wordId,
         'canonicalWordKey and wordId must agree.',
       ),
       assert(canonicalQuestionKey != null || questionId != null),
       assert(
         canonicalQuestionKey == null ||
             questionId == null ||
             canonicalQuestionKey == questionId,
         'canonicalQuestionKey and questionId must agree.',
       );

  final String id;
  final String planId;
  final String canonicalWordKey;
  final String canonicalQuestionKey;
  final DateTime answeredAt;

  /// Either `{ "text": ... }` or `{ "optionIndex": ... }`.
  final Map<String, Object?> answer;
  final bool correct;

  String get wordId => canonicalWordKey;
  String get questionId => canonicalQuestionKey;
}

/// One passed canonical question within a frozen daily queue.
class LearningQuestionProgress {
  const LearningQuestionProgress({
    required this.planId,
    required this.localDate,
    String? canonicalWordKey,
    String? wordId,
    String? canonicalQuestionKey,
    String? questionId,
    required this.passedAt,
  }) : canonicalWordKey = canonicalWordKey ?? wordId ?? '',
       canonicalQuestionKey = canonicalQuestionKey ?? questionId ?? '',
       assert(canonicalWordKey != null || wordId != null),
       assert(
         canonicalWordKey == null ||
             wordId == null ||
             canonicalWordKey == wordId,
         'canonicalWordKey and wordId must agree.',
       ),
       assert(canonicalQuestionKey != null || questionId != null),
       assert(
         canonicalQuestionKey == null ||
             questionId == null ||
             canonicalQuestionKey == questionId,
         'canonicalQuestionKey and questionId must agree.',
       );

  final String planId;
  final String localDate;
  final String canonicalWordKey;
  final String canonicalQuestionKey;
  final DateTime passedAt;

  String get wordId => canonicalWordKey;
  String get questionId => canonicalQuestionKey;
}

const Set<String> _rootFields = {
  'format',
  'schemaVersion',
  'createdAt',
  'appVersion',
  'sources',
  'canonicalWords',
  'plan',
  'reviewEvents',
  'attempts',
  'dailyItems',
  'questionProgress',
  'languages',
  'masteredWords',
  'reminder',
};
const Set<String> _v7RootFields = {
  'format',
  'schemaVersion',
  'createdAt',
  'appVersion',
  'sources',
  'canonicalWords',
  'plan',
  'reviewEvents',
  'attempts',
  'dailyItems',
  'questionProgress',
  'languages',
  'masteredWords',
};
// v6 is the current set without the masteredWords extension.
const Set<String> _v6RootFields = {
  'format',
  'schemaVersion',
  'createdAt',
  'appVersion',
  'sources',
  'canonicalWords',
  'plan',
  'reviewEvents',
  'attempts',
  'dailyItems',
  'questionProgress',
  'languages',
};
const Set<String> _legacyRootFields = {..._v6RootFields, 'domains'};
const Set<String> _planFields = {
  'id',
  'languageCode',
  'materialIds',
  'dailyNewCount',
  'createdAt',
  'updatedAt',
};
const Set<String> _legacyPlanFields = {
  'id',
  'languageCode',
  'domain',
  'dailyNewCount',
  'createdAt',
  'updatedAt',
};
const Set<String> _canonicalWordFields = {
  'key',
  'languageCode',
  'headword',
  'reading',
  'partOfSpeech',
  'definitions',
  'examples',
  'senseKey',
  'forms',
  'questions',
};
const Set<String> _legacyCanonicalWordFields = {
  ..._canonicalWordFields,
  'domain',
};
const Set<String> _eventFields = {
  'id',
  'planId',
  'canonicalWordKey',
  'rating',
  'reviewedAt',
  'algorithmVersion',
  'elapsedDays',
  'scheduledDays',
  'stability',
  'difficulty',
  'cardPhase',
  'learningStepIndex',
  'reps',
  'lapses',
  'totalReviews',
};
const Set<String> _attemptFields = {
  'id',
  'planId',
  'canonicalWordKey',
  'canonicalQuestionKey',
  'answeredAt',
  'answer',
  'correct',
};
const Set<String> _dailyItemFields = {
  'planId',
  'localDate',
  'canonicalWordKey',
  'itemType',
  'status',
  'ratedAt',
  'learningStage',
  'learningCorrectCount',
  'learningWrongStreak',
  'learningRelearnCount',
  'learningDictationPassedAt',
  'reviewDictationQuestionKey',
  'reviewOtherQuestionKey',
  'reviewDictationPassedAt',
  'reviewOtherPassedAt',
  'reviewWrongCount',
  'createdAt',
};
const Set<String> _questionProgressFields = {
  'planId',
  'localDate',
  'canonicalWordKey',
  'canonicalQuestionKey',
  'passedAt',
};
const Set<String> _masteredWordFields = {
  'canonicalWordKey',
  'languageCode',
  'masteredAt',
};
const Set<String> _reminderFields = {'enabled', 'minuteOfDay', 'updatedAt'};
const Set<String> _questionFields = {
  'id',
  'type',
  'stem',
  'options',
  'answers',
  'explanation',
  'caseSensitive',
  'formKey',
  'optionWords',
};
const Set<String> _exampleFields = {'text', 'translation'};
const Set<String> _formFields = {'key', 'text', 'label'};

final RegExp _idPattern = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');
final RegExp _languageCodePattern = RegExp(
  r'^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$',
);
final RegExp _localDatePattern = RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$');
final RegExp _iso8601DateTimePattern = RegExp(
  r'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}'
  r'(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2})$',
);
final RegExp _fillBlankPattern = RegExp(r'_{3,}');
final RegExp _contentHashPattern = RegExp(r'^[0-9a-f]{64}$');

/// Decodes and strictly validates a complete v3-v10 local learning backup.
LearningBackup decodeLearningBackup(String source) {
  _checkSourceSize(source);

  Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The backup file is not valid JSON.',
      ),
    ]);
  }
  if (decoded is! Map) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The backup root must be a JSON object.',
      ),
    ]);
  }

  return _BackupValidator(_asStringKeyedMap(decoded)).validate();
}

/// Encodes and validates a complete v10 local learning backup.
String encodeLearningBackup(LearningBackup backup) {
  if (backup.schemaVersion != LearningBackup.currentSchemaVersion) {
    throw const LearningFormatException([
      LearningValidationError(
        path: 'schemaVersion',
        message:
            'Only learning backup schema version '
            '${LearningBackup.currentSchemaVersion} is supported.',
      ),
    ]);
  }

  final json = _backupToJson(backup);
  final validated = _BackupValidator(json).validate();
  final encoded = const JsonEncoder.withIndent('  ')
      .convert(_backupToJson(validated));
  _checkSourceSize(encoded);
  return encoded;
}

void _checkSourceSize(String source) {
  if (source.length > maxLearningBackupBytes) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The backup file must not exceed 100 MiB.',
      ),
    ]);
  }

  int byteLength;
  try {
    byteLength = utf8.encode(source).length;
  } on ArgumentError {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The backup contains invalid UTF-8 text.',
      ),
    ]);
  }
  if (byteLength > maxLearningBackupBytes) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The backup file must not exceed 100 MiB.',
      ),
    ]);
  }
}

class _BackupValidator {
  _BackupValidator(this.root);

  final Map<String, Object?> root;
  final List<LearningValidationError> errors = [];

  LearningBackup validate() {
    final format = _requiredText(root, 'format', 'format');
    if (format != null && format != LearningBackup.formatValue) {
      _error(
        'format',
        'Unsupported format. Expected ${LearningBackup.formatValue}.',
      );
    }
    final schemaVersion = _requiredInteger(
      root,
      'schemaVersion',
      'schemaVersion',
    );
    if (schemaVersion != null &&
        schemaVersion != 3 &&
        schemaVersion != 4 &&
        schemaVersion != 5 &&
        schemaVersion != 6 &&
        schemaVersion != 7 &&
        schemaVersion != 8 &&
        schemaVersion != 9 &&
        schemaVersion != LearningBackup.currentSchemaVersion) {
      _error(
        'schemaVersion',
        'Unsupported schema version. Expected 3, 4, 5, 6, 7, 8, 9, or '
            '${LearningBackup.currentSchemaVersion}.',
      );
    }
    if (schemaVersion != null) {
      _checkAllowedFields(root, switch (schemaVersion) {
        9 || 8 || 10 => _rootFields,
        7 => _v7RootFields,
        6 => _v6RootFields,
        _ => _legacyRootFields,
      }, '');
    }
    final createdAt = _requiredDateTime(root, 'createdAt', 'createdAt');
    final appVersion = _requiredText(root, 'appVersion', 'appVersion');
    final rawSources = _requiredList(root, 'sources', 'sources');
    final rawCanonicalWords = _requiredList(
      root,
      'canonicalWords',
      'canonicalWords',
    );
    final rawEvents = _requiredList(root, 'reviewEvents', 'reviewEvents');
    final rawAttempts = _requiredList(root, 'attempts', 'attempts');
    final rawDailyItems = _requiredList(root, 'dailyItems', 'dailyItems');
    final rawProgress = _requiredList(
      root,
      'questionProgress',
      'questionProgress',
    );
    final rawLanguages = _optionalList(root, 'languages');
    final rawMasteredWords = schemaVersion != null && schemaVersion >= 6
        ? _optionalList(root, 'masteredWords')
        : null;
    final rawReminder = schemaVersion != null && schemaVersion >= 8
        ? root['reminder']
        : null;
    if (schemaVersion != null &&
        schemaVersion >= 8 &&
        !root.containsKey('reminder')) {
      _error('reminder', 'Is required for schema v8.');
    }
    final rawDomains = _optionalList(root, 'domains');
    if (rawEvents != null &&
        rawAttempts != null &&
        rawEvents.length + rawAttempts.length >
            maxLearningBackupReviewAndAttemptCount) {
      _error(
        'reviewEvents',
        'Review events plus attempts must not exceed 500,000 entries.',
      );
    }
    if (!root.containsKey('plan')) {
      _error('plan', 'Is required and may be null.');
    }
    _throwIfErrors();

    final backupSchemaVersion = schemaVersion!;
    final sources = _parseSources(rawSources!, backupSchemaVersion);
    final canonicalWords = _parseCanonicalWords(
      rawCanonicalWords!,
      backupSchemaVersion,
    );
    final plan = _parsePlan(
      root['plan'],
      backupSchemaVersion,
      sources,
      backupSchemaVersion >= 6
          ? const <String, List<String>>{}
          : _legacyPackWordDomains(rawSources, sources),
    );
    final reviewEvents = _parseReviewEvents(rawEvents!, backupSchemaVersion);
    final attempts = _parseAttempts(rawAttempts!, backupSchemaVersion);
    final dailyItems = _parseDailyItems(rawDailyItems!, backupSchemaVersion);
    final questionProgress = _parseQuestionProgress(
      rawProgress!,
      backupSchemaVersion,
    );
    final rebuiltCanonicalWords = _validateCanonicalSnapshot(
      sources,
      canonicalWords,
      schemaVersion: backupSchemaVersion,
    );
    _validateReferences(
      plan: plan,
      reviewEvents: reviewEvents,
      attempts: attempts,
      dailyItems: dailyItems,
      questionProgress: questionProgress,
    );
    _validateLegacyDomains(rawDomains);
    final masteredWords = _parseMasteredWords(rawMasteredWords);
    final reminder = _parseReminder(rawReminder);
    _throwIfErrors();

    return LearningBackup(
      schemaVersion: backupSchemaVersion,
      createdAt: createdAt!,
      appVersion: appVersion!,
      sources: List<LearningPack>.unmodifiable(sources),
      canonicalWords: List<CanonicalWord>.unmodifiable(rebuiltCanonicalWords),
      plan: plan,
      reviewEvents: List<ReviewEvent>.unmodifiable(reviewEvents),
      attempts: List<LearningAttempt>.unmodifiable(attempts),
      dailyItems: List<DailyItem>.unmodifiable(dailyItems),
      questionProgress: List<LearningQuestionProgress>.unmodifiable(
        questionProgress,
      ),
      languages: List<LearningLanguage>.unmodifiable(
        _parseLanguages(rawLanguages),
      ),
      masteredWords: List<MasteredWordEntry>.unmodifiable(masteredWords),
      reminder: reminder,
    );
  }

  List<MasteredWordEntry> _parseMasteredWords(List<Object?>? rawMastered) {
    if (rawMastered == null) return const <MasteredWordEntry>[];
    final entries = <MasteredWordEntry>[];
    for (var index = 0; index < rawMastered.length; index++) {
      final path = 'masteredWords[$index]';
      final raw = rawMastered[index];
      if (raw is! Map) {
        _error(path, 'Must be an object.');
        continue;
      }
      final map = _asStringKeyedMap(raw);
      _checkAllowedFields(map, _masteredWordFields, path);
      final key = _requiredText(
        map,
        'canonicalWordKey',
        '$path.canonicalWordKey',
      );
      final languageCode = _requiredText(
        map,
        'languageCode',
        '$path.languageCode',
      );
      final masteredAt = _requiredDateTime(
        map,
        'masteredAt',
        '$path.masteredAt',
      );
      if (key == null || languageCode == null || masteredAt == null) {
        continue;
      }
      entries.add(
        MasteredWordEntry(
          canonicalWordKey: key,
          languageCode: languageCode,
          masteredAt: masteredAt,
        ),
      );
    }
    return entries;
  }

  LearningReminderConfig _parseReminder(Object? rawReminder) {
    if (rawReminder == null) {
      return LearningReminderConfig.defaults;
    }
    if (rawReminder is! Map) {
      _error('reminder', 'Must be an object.');
      return LearningReminderConfig.defaults;
    }
    final map = _asStringKeyedMap(rawReminder);
    _checkAllowedFields(map, _reminderFields, 'reminder');
    final enabled = _requiredBool(map, 'enabled', 'reminder.enabled');
    final minuteOfDay = _requiredInteger(
      map,
      'minuteOfDay',
      'reminder.minuteOfDay',
    );
    final updatedAt = _requiredDateTime(map, 'updatedAt', 'reminder.updatedAt');
    if (minuteOfDay != null && (minuteOfDay < 0 || minuteOfDay > 1439)) {
      _error('reminder.minuteOfDay', 'Must be between 0 and 1439.');
    }
    return LearningReminderConfig(
      enabled: enabled ?? false,
      minuteOfDay: minuteOfDay ?? defaultLearningReminderMinuteOfDay,
      updatedAt: updatedAt,
    );
  }

  List<Object?>? _optionalList(Map<String, Object?> root, String key) {
    final raw = root[key];
    if (raw == null) return null;
    if (raw is! List) {
      _error(key, 'Must be a list.');
      return null;
    }
    return raw;
  }

  List<LearningLanguage> _parseLanguages(List<Object?>? rawLanguages) {
    if (rawLanguages == null) return const <LearningLanguage>[];
    final languages = <LearningLanguage>[];
    final codes = <String>{};
    for (var index = 0; index < rawLanguages.length; index++) {
      final path = 'languages[$index]';
      final raw = rawLanguages[index];
      if (raw is! Map) {
        _error(path, 'Must be an object.');
        continue;
      }
      final map = _asStringKeyedMap(raw);
      final code = _optionalText(map, 'code', path);
      final name = _optionalText(map, 'name', path);
      if (code == null || name == null) continue;
      if (!codes.add(code)) {
        _error('$path.code', 'Duplicate language code.');
        continue;
      }
      final nativeName = _optionalText(map, 'nativeName', path);
      languages.add(
        LearningLanguage(code: code, name: name, nativeName: nativeName),
      );
    }
    return languages;
  }

  void _validateLegacyDomains(List<Object?>? rawDomains) {
    if (rawDomains == null) return;
    // The records only exist to validate older files. Current backups model
    // domains as resource materials, so never retain this legacy API.
    final keys = <String>{};
    for (var index = 0; index < rawDomains.length; index++) {
      final path = 'domains[$index]';
      final raw = rawDomains[index];
      if (raw is! Map) {
        _error(path, 'Must be an object.');
        continue;
      }
      final map = _asStringKeyedMap(raw);
      final languageCode = _optionalText(map, 'languageCode', path);
      final identity = _optionalText(map, 'identity', path);
      final name = _optionalText(map, 'name', path);
      if (languageCode == null || identity == null || name == null) continue;
      if (!keys.add('$languageCode/$identity')) {
        _error('$path.identity', 'Duplicate domain identity.');
        continue;
      }
    }
  }

  ({
    Map<String, Object?> source,
    String? contentHash,
    Map<String, List<String>> optionWordsByQuestionId,
  })
  _prepareSourceForContentDecoder(
    Object? raw, {
    required int schemaVersion,
    required int index,
  }) {
    const emptyOptionWords = <String, List<String>>{};
    if (raw is! Map) {
      return (
        source: const <String, Object?>{},
        contentHash: null,
        optionWordsByQuestionId: emptyOptionWords,
      );
    }
    final path = 'sources[$index]';
    final source = _asStringKeyedMap(raw);
    final hasContentHash = source.containsKey('contentHash');
    final rawContentHash = source.remove('contentHash');
    String? contentHash;
    if (schemaVersion >= 10) {
      if (!hasContentHash) {
        _error('$path.contentHash', 'Is required.');
      } else if (rawContentHash is! String ||
          !_contentHashPattern.hasMatch(rawContentHash)) {
        _error(
          '$path.contentHash',
          'Must be 64 lowercase hexadecimal characters.',
        );
      } else {
        contentHash = rawContentHash;
      }
    }

    final optionWordsByQuestionId = <String, List<String>>{};
    final rawWords = source['words'];
    if (rawWords is List) {
      final words = <Object?>[];
      for (var wordIndex = 0; wordIndex < rawWords.length; wordIndex++) {
        final rawWord = rawWords[wordIndex];
        if (rawWord is! Map) {
          words.add(rawWord);
          continue;
        }
        final word = _asStringKeyedMap(rawWord);
        if (schemaVersion < 6) {
          word.remove('domain');
        }
        final rawQuestions = word['questions'];
        if (rawQuestions is List) {
          final questions = <Object?>[];
          for (
            var questionIndex = 0;
            questionIndex < rawQuestions.length;
            questionIndex++
          ) {
            final rawQuestion = rawQuestions[questionIndex];
            if (rawQuestion is! Map) {
              questions.add(rawQuestion);
              continue;
            }
            final question = _asStringKeyedMap(rawQuestion);
            if (question.containsKey('optionWords')) {
              final questionPath =
                  '$path.words[$wordIndex].questions[$questionIndex]';
              final parsedOptionWords = _parseOptionWordsField(
                question,
                path: questionPath,
                isChoice:
                    question['type'] == LearningQuestionType.choice.jsonValue,
                options: _rawQuestionOptions(question),
              );
              question.remove('optionWords');
              final id = question['id'];
              if (id is String && id.isNotEmpty) {
                optionWordsByQuestionId[id] = parsedOptionWords;
              }
            }
            questions.add(question);
          }
          word['questions'] = questions;
        }
        words.add(word);
      }
      source['words'] = words;
    }
    return (
      source: source,
      contentHash: contentHash,
      optionWordsByQuestionId: optionWordsByQuestionId,
    );
  }

  List<String> _rawQuestionOptions(Map<String, Object?> question) {
    final raw = question['options'];
    if (raw is! List) return const [];
    return [
      for (final option in raw)
        if (option is String && option.trim().isNotEmpty)
          normalizeDisplayText(option),
    ];
  }

  List<LearningPack> _parseSources(
    List<Object?> rawSources,
    int schemaVersion,
  ) {
    if (rawSources.length > maxLearningPacks) {
      _error(
        'sources',
        'Must not contain more than $maxLearningPacks sources.',
      );
    }
    final sources = <LearningPack>[];
    final ids = <String>{};
    var wordCount = 0;
    var questionCount = 0;
    for (var index = 0; index < rawSources.length; index++) {
      final path = 'sources[$index]';
      final raw = rawSources[index];
      if (raw is! Map) {
        _error(path, 'Must be an object.');
        continue;
      }
      final prepared = _prepareSourceForContentDecoder(
        raw,
        schemaVersion: schemaVersion,
        index: index,
      );
      final wrapper = {
        'format': LearningContentFile.formatValue,
        'schemaVersion': LearningContentFile.currentSchemaVersion,
        'exportedAt': '1970-01-01T00:00:00Z',
        'packs': [prepared.source],
      };
      try {
        final decoded = decodeLearningContent(jsonEncode(wrapper)).packs.single;
        final words = <LearningWord>[];
        for (var wordIndex = 0; wordIndex < decoded.words.length; wordIndex++) {
          final word = decoded.words[wordIndex];
          if (word.questions.isEmpty) {
            _error(
              '$path.words[$wordIndex].questions',
              'Must contain at least one question.',
            );
            words.add(word);
            continue;
          }
          words.add(
            LearningWord(
              id: word.id,
              headword: word.headword,
              reading: word.reading,
              partOfSpeech: word.partOfSpeech,
              definitions: word.definitions,
              examples: word.examples,
              senseKey: word.senseKey,
              forms: word.forms,
              questions: [
                for (final question in word.questions)
                  _withOptionWords(
                    question,
                    prepared.optionWordsByQuestionId[question.id],
                  ),
              ],
            ),
          );
        }
        final pack = LearningPack(
          id: decoded.id,
          version: decoded.version,
          title: decoded.title,
          description: decoded.description,
          language: decoded.language,
          words: words,
          source: decoded.source,
          contentHash: schemaVersion >= 10
              ? prepared.contentHash ?? decoded.contentHash
              : decoded.contentHash,
        );
        if (!ids.add(pack.id)) {
          _error('$path.id', 'Duplicate source ID.');
        }
        wordCount += pack.words.length;
        for (final word in pack.words) {
          questionCount += word.questions.length;
        }
        sources.add(pack);
      } on LearningFormatException catch (error) {
        for (final detail in error.errors) {
          _error(_rebaseSourcePath(detail.path, index), detail.message);
        }
      }
    }
    if (wordCount > maxLearningWords) {
      _error(
        'sources[*].words',
        'Must not contain more than $maxLearningWords words.',
      );
    }
    if (questionCount > maxLearningQuestions) {
      _error(
        'sources[*].words[*].questions',
        'Must not contain more than $maxLearningQuestions questions.',
      );
    }
    return sources;
  }

  LearningQuestion _withOptionWords(
    LearningQuestion question,
    List<String>? optionWords,
  ) {
    if (optionWords == null || optionWords.isEmpty) return question;
    return LearningQuestion(
      id: question.id,
      wordId: question.wordId,
      type: question.type,
      stem: question.stem,
      options: question.options,
      optionWords: optionWords,
      answers: question.answers,
      explanation: question.explanation,
      caseSensitive: question.caseSensitive,
      formKey: question.formKey,
    );
  }

  List<CanonicalWord> _parseCanonicalWords(
    List<Object?> rawWords,
    int schemaVersion,
  ) {
    if (rawWords.length > maxLearningWords) {
      _error(
        'canonicalWords',
        'Must not contain more than $maxLearningWords canonical words.',
      );
    }
    final words = <CanonicalWord>[];
    final keys = <String>{};
    var questionCount = 0;
    for (var index = 0; index < rawWords.length; index++) {
      final path = 'canonicalWords[$index]';
      final map = _requiredObject(rawWords[index], path);
      if (map == null) continue;
      _checkAllowedFields(
        map,
        schemaVersion >= 6 ? _canonicalWordFields : _legacyCanonicalWordFields,
        path,
      );
      final rawKey = _requiredCanonicalWordKey(map, 'key', '$path.key');
      final key = rawKey == null
          ? null
          : _normalizeCanonicalWordKey(rawKey, schemaVersion);
      final duplicateKey = key != null && !keys.add(key);
      if (duplicateKey && schemaVersion >= 6) {
        _error('$path.key', 'Duplicate canonical word key.');
      }
      final languageCode = _requiredText(
        map,
        'languageCode',
        '$path.languageCode',
      );
      if (languageCode != null &&
          !_languageCodePattern.hasMatch(normalizeLanguageCode(languageCode))) {
        _error('$path.languageCode', 'Must be a valid language code.');
      }
      final legacyDomain = schemaVersion >= 6
          ? null
          : _requiredText(map, 'domain', '$path.domain');
      final headword = _requiredText(map, 'headword', '$path.headword');
      final reading = _optionalText(map, 'reading', '$path.reading');
      final partOfSpeech = _optionalText(
        map,
        'partOfSpeech',
        '$path.partOfSpeech',
      );
      final definitions = _requiredStringList(
        map,
        'definitions',
        '$path.definitions',
      );
      if (definitions.isEmpty) {
        _error('$path.definitions', 'Must contain at least one definition.');
      }
      final examples = _parseExamples(map, 'examples', '$path.examples');
      final senseKey = _requiredText(map, 'senseKey', '$path.senseKey');
      if (senseKey != null &&
          !isValidSenseKey(normalizeDisplayText(senseKey))) {
        _error('$path.senseKey', senseKeyRequirement);
      }
      final forms = _parseForms(
        _requiredList(map, 'forms', '$path.forms'),
        '$path.forms',
        headword: headword,
      );
      final rawQuestions = _requiredList(map, 'questions', '$path.questions');
      final questions = <LearningQuestion>[];
      if (rawQuestions != null) {
        questionCount += rawQuestions.length;
        final questionIds = <String>{};
        final formKeys = forms.map((form) => form.key).toSet();
        for (
          var questionIndex = 0;
          questionIndex < rawQuestions.length;
          questionIndex++
        ) {
          final question = _parseQuestion(
            rawQuestions[questionIndex],
            '$path.questions[$questionIndex]',
            key ?? '',
            questionIds,
            formKeys,
          );
          if (question != null) questions.add(question);
        }
        if (rawQuestions.isEmpty) {
          _error('$path.questions', 'Must contain at least one question.');
        }
      }
      if (!duplicateKey &&
          key != null &&
          languageCode != null &&
          (schemaVersion >= 6 || legacyDomain != null) &&
          headword != null) {
        words.add(
          CanonicalWord(
            key: key,
            languageCode: normalizeLanguageCode(languageCode),
            headword: normalizeDisplayText(headword),
            reading: reading == null ? null : normalizeDisplayText(reading),
            partOfSpeech: partOfSpeech == null
                ? null
                : normalizeDisplayText(partOfSpeech),
            definitions: definitions,
            examples: examples,
            senseKey: senseKey == null ? '' : normalizeDisplayText(senseKey),
            forms: forms,
            questions: questions,
          ),
        );
      }
    }
    if (questionCount > maxLearningQuestions) {
      _error(
        'canonicalWords[*].questions',
        'Must not contain more than $maxLearningQuestions questions.',
      );
    }
    return words;
  }

  String _normalizeCanonicalWordKey(String key, int schemaVersion) {
    if (schemaVersion >= 6) return key;
    Object? decoded;
    try {
      decoded = jsonDecode(key);
    } on FormatException {
      return key;
    }
    if (decoded is! List || decoded.any((part) => part is! String)) {
      return key;
    }
    if (decoded.length == 4) {
      return canonicalWordKey(
        languageCode: decoded[0] as String,
        headword: decoded[2] as String,
        senseKey: decoded[3] as String,
      );
    }
    if (decoded.length == 3) {
      return canonicalWordKey(
        languageCode: decoded[0] as String,
        headword: decoded[1] as String,
        senseKey: decoded[2] as String,
      );
    }
    return key;
  }

  LearningPlan? _parsePlan(
    Object? raw,
    int schemaVersion,
    List<LearningPack> sources,
    Map<String, List<String>> packWordDomains,
  ) {
    if (raw == null) return null;
    final path = 'plan';
    final map = _requiredObject(raw, path);
    if (map == null) return null;
    final isCurrent = schemaVersion >= 6;
    _checkAllowedFields(map, isCurrent ? _planFields : _legacyPlanFields, path);
    final id = _requiredId(map, 'id', '$path.id');
    final languageCode = _requiredText(
      map,
      'languageCode',
      '$path.languageCode',
    );
    if (languageCode != null &&
        !_languageCodePattern.hasMatch(normalizeLanguageCode(languageCode))) {
      _error('$path.languageCode', 'Must be a valid language code.');
    }
    final normalizedLanguage = languageCode == null
        ? ''
        : normalizeLanguageCode(languageCode);
    final legacyDomain = isCurrent
        ? null
        : _requiredText(map, 'domain', '$path.domain');
    final scopedPackWordDomains = <String, Iterable<String>>{
      for (final source in sources)
        if (normalizeLanguageCode(source.language.code) == normalizedLanguage)
          source.id: packWordDomains[source.id] ?? const <String>[],
    };
    final materialIds = isCurrent
        ? _parseMaterialIds(map, sources, normalizedLanguage)
        : legacyDomain == null
        ? const <String>[]
        : deriveLegacyPlanMaterialIds(
            languageCode: normalizedLanguage,
            legacyDomain: legacyDomain,
            packWordDomains: scopedPackWordDomains,
          );
    final dailyNewCount = _requiredInteger(
      map,
      'dailyNewCount',
      '$path.dailyNewCount',
    );
    if (dailyNewCount != null && (dailyNewCount < 1 || dailyNewCount > 100)) {
      _error('$path.dailyNewCount', 'Must be between 1 and 100.');
    }
    final createdAt = _requiredDateTime(map, 'createdAt', '$path.createdAt');
    final updatedAt = _requiredDateTime(map, 'updatedAt', '$path.updatedAt');
    if (id == null ||
        languageCode == null ||
        (!isCurrent && legacyDomain == null) ||
        dailyNewCount == null ||
        createdAt == null ||
        updatedAt == null) {
      return null;
    }
    return LearningPlan(
      id: id,
      languageCode: normalizedLanguage,
      materialIds: materialIds,
      dailyNewCount: dailyNewCount,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  List<String> _parseMaterialIds(
    Map<String, Object?> map,
    List<LearningPack> sources,
    String languageCode,
  ) {
    final raw = _requiredList(map, 'materialIds', 'plan.materialIds');
    if (raw == null) return const <String>[];
    final sourcesById = {for (final source in sources) source.id: source};
    final ids = <String>[];
    final seen = <String>{};
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String || !_idPattern.hasMatch(value)) {
        _error('plan.materialIds[$index]', 'Must be a valid material ID.');
        continue;
      }
      if (!seen.add(value)) {
        _error('plan.materialIds[$index]', 'Duplicate material ID.');
        continue;
      }
      final source = sourcesById[value];
      if (source == null) {
        _error('plan.materialIds[$index]', 'Unknown source material.');
        continue;
      }
      if (normalizeLanguageCode(source.language.code) != languageCode) {
        _error(
          'plan.materialIds[$index]',
          'Material must belong to the plan language.',
        );
        continue;
      }
      ids.add(value);
    }
    return ids;
  }

  Map<String, List<String>> _legacyPackWordDomains(
    List<Object?> rawSources,
    List<LearningPack> sources,
  ) {
    final sourceIds = {for (final source in sources) source.id};
    final result = <String, List<String>>{};
    for (final rawSource in rawSources) {
      if (rawSource is! Map) continue;
      final source = _asStringKeyedMap(rawSource);
      final id = source['id'];
      if (id is! String || !sourceIds.contains(id)) continue;
      final domains = <String>[];
      final rawWords = source['words'];
      if (rawWords is List) {
        for (final rawWord in rawWords) {
          if (rawWord is! Map) continue;
          final value = rawWord['domain'];
          domains.add(value is String ? value : '');
        }
      }
      result[id] = domains;
    }
    return result;
  }

  List<ReviewEvent> _parseReviewEvents(
    List<Object?> rawEvents,
    int schemaVersion,
  ) {
    final events = <ReviewEvent>[];
    final ids = <String>{};
    for (var index = 0; index < rawEvents.length; index++) {
      final path = 'reviewEvents[$index]';
      final map = _requiredObject(rawEvents[index], path);
      if (map == null) continue;
      _checkAllowedFields(map, _eventFields, path);
      final id = _requiredId(map, 'id', '$path.id');
      if (id != null && !ids.add(id)) {
        _error('$path.id', 'Duplicate review event ID.');
      }
      final planId = _requiredId(map, 'planId', '$path.planId');
      final rawWordKey = _requiredCanonicalWordKey(
        map,
        'canonicalWordKey',
        '$path.canonicalWordKey',
      );
      final wordKey = rawWordKey == null
          ? null
          : _normalizeCanonicalWordKey(rawWordKey, schemaVersion);
      final rating = _requiredRating(map, 'rating', '$path.rating');
      final reviewedAt = _requiredDateTime(
        map,
        'reviewedAt',
        '$path.reviewedAt',
      );
      final algorithmVersion = _requiredText(
        map,
        'algorithmVersion',
        '$path.algorithmVersion',
      );
      if (algorithmVersion != null &&
          !supportedFsrsAlgorithmVersions.contains(algorithmVersion)) {
        _error('$path.algorithmVersion', 'Unsupported scheduler version.');
      }
      final elapsedDays = _requiredInteger(
        map,
        'elapsedDays',
        '$path.elapsedDays',
      );
      final scheduledDays = _requiredInteger(
        map,
        'scheduledDays',
        '$path.scheduledDays',
      );
      if (elapsedDays != null && elapsedDays < 0) {
        _error('$path.elapsedDays', 'Must not be negative.');
      }
      if (scheduledDays != null && scheduledDays < 0) {
        _error('$path.scheduledDays', 'Must not be negative.');
      }
      final stability = _requiredNumber(map, 'stability', '$path.stability');
      final difficulty = _requiredNumber(map, 'difficulty', '$path.difficulty');
      if (stability != null && stability < 0) {
        _error('$path.stability', 'Must not be negative.');
      }
      if (difficulty != null && difficulty < 0) {
        _error('$path.difficulty', 'Must not be negative.');
      }
      final cardPhase = _requiredCardState(map, 'cardPhase', '$path.cardPhase');
      final learningStepIndex = _optionalInteger(
        map,
        'learningStepIndex',
        '$path.learningStepIndex',
      );
      if (learningStepIndex != null && learningStepIndex < 0) {
        _error('$path.learningStepIndex', 'Must not be negative.');
      }
      final reps = _requiredInteger(map, 'reps', '$path.reps');
      final lapses = _requiredInteger(map, 'lapses', '$path.lapses');
      final totalReviews = _requiredInteger(
        map,
        'totalReviews',
        '$path.totalReviews',
      );
      if (reps != null && reps < 1) _error('$path.reps', 'Must be at least 1.');
      if (lapses != null && lapses < 0) {
        _error('$path.lapses', 'Must not be negative.');
      }
      if (totalReviews != null && totalReviews < 1) {
        _error('$path.totalReviews', 'Must be at least 1.');
      }
      if (id != null &&
          planId != null &&
          wordKey != null &&
          rating != null &&
          reviewedAt != null &&
          algorithmVersion != null &&
          elapsedDays != null &&
          scheduledDays != null &&
          stability != null &&
          difficulty != null &&
          cardPhase != null &&
          reps != null &&
          lapses != null &&
          totalReviews != null) {
        events.add(
          ReviewEvent(
            id: id,
            planId: planId,
            canonicalWordKey: wordKey,
            rating: rating,
            reviewedAt: reviewedAt,
            algorithmVersion: algorithmVersion,
            elapsedDays: elapsedDays,
            scheduledDays: scheduledDays,
            stability: stability,
            difficulty: difficulty,
            cardPhase: cardPhase,
            learningStepIndex: learningStepIndex,
            reps: reps,
            lapses: lapses,
            totalReviews: totalReviews,
          ),
        );
      }
    }
    return events;
  }

  List<LearningAttempt> _parseAttempts(
    List<Object?> rawAttempts,
    int schemaVersion,
  ) {
    final attempts = <LearningAttempt>[];
    final ids = <String>{};
    for (var index = 0; index < rawAttempts.length; index++) {
      final path = 'attempts[$index]';
      final map = _requiredObject(rawAttempts[index], path);
      if (map == null) continue;
      _checkAllowedFields(map, _attemptFields, path);
      final id = _requiredId(map, 'id', '$path.id');
      if (id != null && !ids.add(id)) {
        _error('$path.id', 'Duplicate attempt ID.');
      }
      final planId = _requiredId(map, 'planId', '$path.planId');
      final rawWordKey = _requiredCanonicalWordKey(
        map,
        'canonicalWordKey',
        '$path.canonicalWordKey',
      );
      final wordKey = rawWordKey == null
          ? null
          : _normalizeCanonicalWordKey(rawWordKey, schemaVersion);
      final questionKey = _requiredId(
        map,
        'canonicalQuestionKey',
        '$path.canonicalQuestionKey',
      );
      final answeredAt = _requiredDateTime(
        map,
        'answeredAt',
        '$path.answeredAt',
      );
      final answer = _requiredAnswer(map, 'answer', '$path.answer');
      final correct = _requiredBool(map, 'correct', '$path.correct');
      if (id != null &&
          planId != null &&
          wordKey != null &&
          questionKey != null &&
          answeredAt != null &&
          answer != null &&
          correct != null) {
        attempts.add(
          LearningAttempt(
            id: id,
            planId: planId,
            canonicalWordKey: wordKey,
            canonicalQuestionKey: questionKey,
            answeredAt: answeredAt,
            answer: answer,
            correct: correct,
          ),
        );
      }
    }
    return attempts;
  }

  List<DailyItem> _parseDailyItems(List<Object?> rawItems, int schemaVersion) {
    final items = <DailyItem>[];
    final keys = <String>{};
    final requiresTwoPhaseFields = schemaVersion >= 5;
    for (var index = 0; index < rawItems.length; index++) {
      final path = 'dailyItems[$index]';
      final map = _requiredObject(rawItems[index], path);
      if (map == null) continue;
      _checkAllowedFields(map, _dailyItemFields, path);
      final planId = _requiredId(map, 'planId', '$path.planId');
      final localDate = _requiredLocalDate(map, 'localDate', '$path.localDate');
      final rawWordKey = _requiredCanonicalWordKey(
        map,
        'canonicalWordKey',
        '$path.canonicalWordKey',
      );
      final wordKey = rawWordKey == null
          ? null
          : _normalizeCanonicalWordKey(rawWordKey, schemaVersion);
      final itemType = _requiredItemType(map, 'itemType', '$path.itemType');
      final status = _requiredItemStatus(map, 'status', '$path.status');
      final ratedAt = _requiredNullableDateTime(
        map,
        'ratedAt',
        '$path.ratedAt',
      );
      final learningStage = requiresTwoPhaseFields
          ? _requiredLearningStage(map, 'learningStage', '$path.learningStage')
          : _optionalLearningStage(map, 'learningStage', '$path.learningStage');
      final learningCorrectCount = requiresTwoPhaseFields
          ? _requiredInteger(
              map,
              'learningCorrectCount',
              '$path.learningCorrectCount',
            )
          : _optionalIntegerValue(
              map,
              'learningCorrectCount',
              '$path.learningCorrectCount',
            );
      final learningWrongStreak = requiresTwoPhaseFields
          ? _requiredInteger(
              map,
              'learningWrongStreak',
              '$path.learningWrongStreak',
            )
          : _optionalIntegerValue(
              map,
              'learningWrongStreak',
              '$path.learningWrongStreak',
            );
      final learningRelearnCount = requiresTwoPhaseFields
          ? _requiredInteger(
              map,
              'learningRelearnCount',
              '$path.learningRelearnCount',
            )
          : _optionalIntegerValue(
              map,
              'learningRelearnCount',
              '$path.learningRelearnCount',
            );
      final learningDictationPassedAt = schemaVersion >= 9
          ? _requiredNullableDateTime(
              map,
              'learningDictationPassedAt',
              '$path.learningDictationPassedAt',
            )
          : _optionalNullableDateTime(
              map,
              'learningDictationPassedAt',
              '$path.learningDictationPassedAt',
            );
      final reviewDictationQuestionKey = requiresTwoPhaseFields
          ? _requiredNullableId(
              map,
              'reviewDictationQuestionKey',
              '$path.reviewDictationQuestionKey',
            )
          : _optionalNullableId(
              map,
              'reviewDictationQuestionKey',
              '$path.reviewDictationQuestionKey',
            );
      final reviewOtherQuestionKey = requiresTwoPhaseFields
          ? _requiredNullableId(
              map,
              'reviewOtherQuestionKey',
              '$path.reviewOtherQuestionKey',
            )
          : _optionalNullableId(
              map,
              'reviewOtherQuestionKey',
              '$path.reviewOtherQuestionKey',
            );
      final reviewDictationPassedAt = requiresTwoPhaseFields
          ? _requiredNullableDateTime(
              map,
              'reviewDictationPassedAt',
              '$path.reviewDictationPassedAt',
            )
          : _optionalNullableDateTime(
              map,
              'reviewDictationPassedAt',
              '$path.reviewDictationPassedAt',
            );
      final reviewOtherPassedAt = requiresTwoPhaseFields
          ? _requiredNullableDateTime(
              map,
              'reviewOtherPassedAt',
              '$path.reviewOtherPassedAt',
            )
          : _optionalNullableDateTime(
              map,
              'reviewOtherPassedAt',
              '$path.reviewOtherPassedAt',
            );
      final reviewWrongCount = requiresTwoPhaseFields
          ? _requiredInteger(map, 'reviewWrongCount', '$path.reviewWrongCount')
          : _optionalIntegerValue(
              map,
              'reviewWrongCount',
              '$path.reviewWrongCount',
            );
      if (learningCorrectCount != null &&
          (learningCorrectCount < 0 || learningCorrectCount > 3)) {
        _error('$path.learningCorrectCount', 'Must be between 0 and 3.');
      }
      if (learningWrongStreak != null &&
          (learningWrongStreak < 0 || learningWrongStreak > 2)) {
        _error('$path.learningWrongStreak', 'Must be between 0 and 2.');
      }
      if (learningRelearnCount != null && learningRelearnCount < 0) {
        _error('$path.learningRelearnCount', 'Must not be negative.');
      }
      if (reviewWrongCount != null && reviewWrongCount < 0) {
        _error('$path.reviewWrongCount', 'Must not be negative.');
      }
      final createdAt = _requiredDateTime(map, 'createdAt', '$path.createdAt');
      if (planId != null && localDate != null && wordKey != null) {
        final key = '$planId\u0000$localDate\u0000$wordKey';
        if (!keys.add(key)) {
          _error(path, 'Duplicate daily item business key.');
        }
      }
      if (planId != null &&
          localDate != null &&
          wordKey != null &&
          itemType != null &&
          status != null &&
          createdAt != null) {
        items.add(
          DailyItem(
            planId: planId,
            localDate: localDate,
            canonicalWordKey: wordKey,
            itemType: itemType,
            status: status,
            ratedAt: ratedAt,
            learningStage: learningStage ?? LearningWordStage.card,
            learningCorrectCount: learningCorrectCount ?? 0,
            learningWrongStreak: learningWrongStreak ?? 0,
            learningRelearnCount: learningRelearnCount ?? 0,
            learningDictationPassedAt: learningDictationPassedAt,
            reviewDictationQuestionKey: reviewDictationQuestionKey,
            reviewOtherQuestionKey: reviewOtherQuestionKey,
            reviewDictationPassedAt: reviewDictationPassedAt,
            reviewOtherPassedAt: reviewOtherPassedAt,
            reviewWrongCount: reviewWrongCount ?? 0,
            createdAt: createdAt,
          ),
        );
      }
    }
    return items;
  }

  List<LearningQuestionProgress> _parseQuestionProgress(
    List<Object?> rawProgress,
    int schemaVersion,
  ) {
    final progress = <LearningQuestionProgress>[];
    final keys = <String>{};
    for (var index = 0; index < rawProgress.length; index++) {
      final path = 'questionProgress[$index]';
      final map = _requiredObject(rawProgress[index], path);
      if (map == null) continue;
      _checkAllowedFields(map, _questionProgressFields, path);
      final planId = _requiredId(map, 'planId', '$path.planId');
      final localDate = _requiredLocalDate(map, 'localDate', '$path.localDate');
      final rawWordKey = _requiredCanonicalWordKey(
        map,
        'canonicalWordKey',
        '$path.canonicalWordKey',
      );
      final wordKey = rawWordKey == null
          ? null
          : _normalizeCanonicalWordKey(rawWordKey, schemaVersion);
      final questionKey = _requiredId(
        map,
        'canonicalQuestionKey',
        '$path.canonicalQuestionKey',
      );
      final passedAt = _requiredDateTime(map, 'passedAt', '$path.passedAt');
      if (planId != null &&
          localDate != null &&
          wordKey != null &&
          questionKey != null) {
        final key = '$planId\u0000$localDate\u0000$wordKey\u0000$questionKey';
        if (!keys.add(key)) {
          _error(path, 'Duplicate question progress business key.');
        }
      }
      if (planId != null &&
          localDate != null &&
          wordKey != null &&
          questionKey != null &&
          passedAt != null) {
        progress.add(
          LearningQuestionProgress(
            planId: planId,
            localDate: localDate,
            canonicalWordKey: wordKey,
            canonicalQuestionKey: questionKey,
            passedAt: passedAt,
          ),
        );
      }
    }
    return progress;
  }

  List<CanonicalWord> _validateCanonicalSnapshot(
    List<LearningPack> sources,
    List<CanonicalWord> canonicalWords, {
    required int schemaVersion,
  }) {
    final expected = buildCanonicalWords([
      for (final pack in sources)
        for (final word in pack.words)
          SourceWord(
            packId: pack.id,
            languageCode: pack.language.code,
            word: word,
          ),
    ]);
    // Legacy v3-v5 snapshots were keyed per domain. Normalizing those keys can
    // collapse multiple snapshots into one identity, so sources are the only
    // lossless authority for the merged canonical shape.
    if (schemaVersion != LearningBackup.currentSchemaVersion) {
      return expected;
    }
    final expectedByKey = <String, CanonicalWord>{
      for (final word in expected) word.key: word,
    };
    if (canonicalWords.length != expectedByKey.length) {
      _error(
        'canonicalWords',
        'Must contain the canonical words rebuilt from sources.',
      );
      return expected;
    }
    for (var index = 0; index < canonicalWords.length; index++) {
      final actual = canonicalWords[index];
      final wanted = expectedByKey[actual.key];
      if (wanted == null ||
          jsonEncode(_canonicalWordToJson(actual)) !=
              jsonEncode(_canonicalWordToJson(wanted))) {
        _error(
          'canonicalWords[$index]',
          'Does not match the canonical snapshot rebuilt from sources.',
        );
        return expected;
      }
    }
    return expected;
  }

  void _validateReferences({
    required LearningPlan? plan,
    required List<ReviewEvent> reviewEvents,
    required List<LearningAttempt> attempts,
    required List<DailyItem> dailyItems,
    required List<LearningQuestionProgress> questionProgress,
  }) {
    void validatePlan(String planId, String path) {
      if (plan == null) {
        _error(path, 'Plan does not exist.');
      } else if (plan.id != planId) {
        _error(path, 'Must reference the backup plan.');
      }
    }

    for (var index = 0; index < reviewEvents.length; index++) {
      validatePlan(reviewEvents[index].planId, 'reviewEvents[$index].planId');
    }
    for (var index = 0; index < attempts.length; index++) {
      validatePlan(attempts[index].planId, 'attempts[$index].planId');
    }
    for (var index = 0; index < dailyItems.length; index++) {
      validatePlan(dailyItems[index].planId, 'dailyItems[$index].planId');
    }
    for (var index = 0; index < questionProgress.length; index++) {
      validatePlan(
        questionProgress[index].planId,
        'questionProgress[$index].planId',
      );
    }
  }

  LearningQuestion? _parseQuestion(
    Object? raw,
    String path,
    String wordKey,
    Set<String> questionIds,
    Set<String> formKeys,
  ) {
    final map = _requiredObject(raw, path);
    if (map == null) return null;
    _checkAllowedFields(map, _questionFields, path);
    final id = _requiredId(map, 'id', '$path.id');
    if (id != null && !questionIds.add(id)) {
      _error('$path.id', 'Duplicate question ID within canonical word.');
    }
    final type = _requiredQuestionType(map, 'type', '$path.type');
    final stem = _requiredText(map, 'stem', '$path.stem');
    final options = _optionalStringList(map, 'options', '$path.options');
    final answers = _requiredStringList(map, 'answers', '$path.answers');
    if (answers.isEmpty) {
      _error('$path.answers', 'Must contain at least one answer.');
    }
    final explanation = _optionalText(map, 'explanation', '$path.explanation');
    final caseSensitive = _optionalBool(
      map,
      'caseSensitive',
      '$path.caseSensitive',
    );
    final formKey = _optionalFormKey(map, 'formKey', '$path.formKey', formKeys);
    if (type == LearningQuestionType.choice) {
      if (options.length < 2 || options.length > 8) {
        _error('$path.options', 'A choice question needs 2-8 options.');
      }
      if (options.toSet().length != options.length) {
        _error('$path.options', 'Options must be unique.');
      }
      if (answers.length != 1) {
        _error(
          '$path.answers',
          'A choice question must have exactly one answer.',
        );
      } else if (options.isNotEmpty && !options.contains(answers.single)) {
        _error('$path.answers', 'The answer must equal one of the options.');
      }
      if (map.containsKey('caseSensitive')) {
        _error(
          '$path.caseSensitive',
          'Only text questions may set caseSensitive.',
        );
      }
    } else if (type != null) {
      if (map.containsKey('options')) {
        _error('$path.options', 'Only choice questions may provide options.');
      }
      if (type == LearningQuestionType.fillBlank &&
          stem != null &&
          !_fillBlankPattern.hasMatch(stem)) {
        _error(
          '$path.stem',
          'A fill_blank stem must contain three underscores.',
        );
      }
    }
    final optionWords = _parseOptionWordsField(
      map,
      path: path,
      isChoice: type == LearningQuestionType.choice,
      options: options,
    );
    if (id == null || type == null || stem == null) return null;
    return LearningQuestion(
      id: id,
      wordId: wordKey,
      type: type,
      stem: stem,
      options: options,
      optionWords: optionWords,
      answers: answers,
      explanation: explanation,
      caseSensitive: caseSensitive ?? false,
      formKey: formKey,
    );
  }

  List<String> _parseOptionWordsField(
    Map<String, Object?> map, {
    required String path,
    required bool isChoice,
    required List<String> options,
  }) {
    if (!map.containsKey('optionWords')) return const [];
    final raw = map['optionWords'];
    if (raw is List && raw.isEmpty) return const [];
    if (!isChoice) {
      _error(
        '$path.optionWords',
        'Only choice questions may provide optionWords.',
      );
      return const [];
    }
    if (raw is! List) {
      _error('$path.optionWords', 'Must be an array.');
      return const [];
    }
    final values = <String>[];
    var hadError = false;
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String || value.trim().isEmpty) {
        _error('$path.optionWords[$index]', 'Must be a non-empty string.');
        hadError = true;
        continue;
      }
      values.add(normalizeDisplayText(value));
    }
    if (values.length != options.length) {
      _error('$path.optionWords', 'Must match the option count.');
      return const [];
    }
    if (hadError) return const [];
    return values;
  }

  /// Parses the canonical [forms] array and enforces the base-form invariant.
  ///
  /// The base form must exist and its normalized text must equal the
  /// normalized headword so the snapshot keeps one canonical spelling.
  List<LearningForm> _parseForms(
    List<Object?>? rawList,
    String path, {
    required String? headword,
  }) {
    if (rawList == null) {
      // The required-field error already identifies this path.
      return const [];
    }
    if (rawList.isEmpty) {
      _error(path, 'Must contain at least one form.');
      return const [];
    }

    final forms = <LearningForm>[];
    final seenKeys = <String>{};
    for (var index = 0; index < rawList.length; index++) {
      final itemPath = '$path[$index]';
      final map = _requiredObject(rawList[index], itemPath);
      if (map == null) continue;
      _checkAllowedFields(map, _formFields, itemPath);
      final key = _requiredFormKey(map, 'key', '$itemPath.key');
      if (key == null) {
        continue;
      }
      if (!seenKeys.add(key)) {
        _error('$itemPath.key', 'Must be unique within the word.');
        continue;
      }
      final text = _requiredText(map, 'text', '$itemPath.text');
      final label = _optionalText(map, 'label', '$itemPath.label');
      forms.add(
        LearningForm(
          key: key,
          text: text == null ? '' : normalizeDisplayText(text),
          label: label == null ? null : normalizeDisplayText(label),
        ),
      );
    }

    LearningForm? baseForm;
    for (final form in forms) {
      if (form.key == 'base') {
        baseForm = form;
        break;
      }
    }
    if (baseForm == null) {
      _error(path, 'Must contain a base form with the key "base".');
    } else if (headword != null &&
        normalizeIdentityText(baseForm.text) !=
            normalizeIdentityText(headword)) {
      _error(path, 'The base form text must match the headword.');
    }
    return forms;
  }

  /// Reads a form key and normalizes it to the identity form used by
  /// [canonicalQuestionKey] and the canonical merge.
  String? _requiredFormKey(Map<String, Object?> map, String key, String path) {
    final value = _requiredText(map, key, path);
    if (value == null) {
      return null;
    }
    final normalized = normalizeIdentityText(value);
    if (!isValidFormKey(normalized)) {
      _error(path, formKeyRequirement);
      return null;
    }
    return normalized;
  }

  /// Reads the optional question [formKey] and checks it references one of the
  /// word forms.
  String? _optionalFormKey(
    Map<String, Object?> map,
    String key,
    String path,
    Set<String> formKeys,
  ) {
    if (!map.containsKey(key)) {
      return null;
    }
    final value = _requiredText(map, key, path);
    if (value == null) {
      return null;
    }
    final normalized = normalizeIdentityText(value);
    if (!isValidFormKey(normalized)) {
      _error(path, formKeyRequirement);
      return null;
    }
    if (!formKeys.contains(normalized)) {
      _error(path, 'Must reference one of the word forms.');
      return null;
    }
    return normalized;
  }

  List<LearningExample> _parseExamples(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) return const [];
    final raw = map[key];
    if (raw is! List) {
      _error(path, 'Must be an array.');
      return const [];
    }
    final examples = <LearningExample>[];
    final seen = <String>{};
    for (var index = 0; index < raw.length; index++) {
      final itemPath = '$path[$index]';
      final map = _requiredObject(raw[index], itemPath);
      if (map == null) continue;
      _checkAllowedFields(map, _exampleFields, itemPath);
      final text = _requiredText(map, 'text', '$itemPath.text');
      final translation = _optionalText(
        map,
        'translation',
        '$itemPath.translation',
      );
      if (text != null) {
        final display = normalizeDisplayText(text);
        final signature = jsonEncode([
          normalizeIdentityText(display),
          translation == null ? null : normalizeIdentityText(translation),
        ]);
        if (seen.add(signature)) {
          examples.add(
            LearningExample(
              text: display,
              translation: translation == null
                  ? null
                  : normalizeDisplayText(translation),
            ),
          );
        }
      }
    }
    return examples;
  }

  Map<String, Object?>? _requiredAnswer(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final answer = _requiredObject(map[key], path);
    if (answer == null) return null;
    _checkAllowedFields(answer, const {'text', 'optionIndex'}, path);
    final hasText = answer.containsKey('text');
    final hasOption = answer.containsKey('optionIndex');
    if (hasText == hasOption) {
      _error(path, 'Must contain exactly one of text or optionIndex.');
    }
    if (hasText) {
      final text = answer['text'];
      if (text is! String) {
        _error('$path.text', 'Must be a string.');
      } else if (text.trim().isEmpty) {
        _error('$path.text', 'Must not be empty.');
      }
    }
    if (hasOption) {
      final option = answer['optionIndex'];
      if (option is! int) {
        _error('$path.optionIndex', 'Must be an integer.');
      } else if (option < 0) {
        _error('$path.optionIndex', 'Must not be negative.');
      }
    }
    return Map<String, Object?>.unmodifiable(answer);
  }

  void _throwIfErrors() {
    if (errors.isNotEmpty) {
      throw LearningFormatException(
        List<LearningValidationError>.unmodifiable(errors),
      );
    }
  }

  void _error(String path, String message) {
    errors.add(LearningValidationError(path: path, message: message));
  }

  String? _requiredText(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! String) {
      _error(path, 'Must be a string.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(path, 'Must not be empty.');
      return null;
    }
    return value;
  }

  String? _optionalText(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) return null;
    final value = map[key];
    if (value is! String) {
      _error(path, 'Must be a string.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(path, 'Must not be empty.');
      return null;
    }
    return value;
  }

  String? _requiredId(Map<String, Object?> map, String key, String path) {
    final value = _requiredText(map, key, path);
    if (value != null && !_idPattern.hasMatch(value)) {
      _error(
        path,
        'Must be 1-128 characters using letters, numbers, ".", "_", ":", or "-".',
      );
      return null;
    }
    return value;
  }

  String? _requiredCanonicalWordKey(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value != null && value.length > 4096) {
      _error(path, 'Must not exceed 4096 characters.');
      return null;
    }
    return value;
  }

  int? _requiredInteger(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! int) {
      _error(path, 'Must be an integer.');
      return null;
    }
    return value;
  }

  int? _optionalInteger(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key) || map[key] == null) return null;
    final value = map[key];
    if (value is! int) {
      _error(path, 'Must be an integer or null.');
      return null;
    }
    return value;
  }

  int? _optionalIntegerValue(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) return null;
    final value = map[key];
    if (value is! int) {
      _error(path, 'Must be an integer.');
      return null;
    }
    return value;
  }

  double? _requiredNumber(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! num) {
      _error(path, 'Must be a number.');
      return null;
    }
    return value.toDouble();
  }

  bool? _requiredBool(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! bool) {
      _error(path, 'Must be a boolean.');
      return null;
    }
    return value;
  }

  bool? _optionalBool(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) return null;
    final value = map[key];
    if (value is! bool) {
      _error(path, 'Must be a boolean.');
      return null;
    }
    return value;
  }

  DateTime? _requiredDateTime(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value == null) return null;
    if (!_iso8601DateTimePattern.hasMatch(value)) {
      _error(path, 'Must be an ISO-8601 date-time with a timezone.');
      return null;
    }
    final parsed = DateTime.tryParse(value);
    if (parsed == null) {
      _error(path, 'Must be a valid date-time.');
      return null;
    }
    return parsed.toUtc();
  }

  DateTime? _requiredNullableDateTime(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required and may be null.');
      return null;
    }
    if (map[key] == null) return null;
    return _requiredDateTime(map, key, path);
  }

  DateTime? _optionalNullableDateTime(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key) || map[key] == null) return null;
    return _requiredDateTime(map, key, path);
  }

  String? _requiredNullableId(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required and may be null.');
      return null;
    }
    if (map[key] == null) return null;
    return _requiredId(map, key, path);
  }

  String? _optionalNullableId(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key) || map[key] == null) return null;
    return _requiredId(map, key, path);
  }

  String? _requiredLocalDate(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value != null && !_localDatePattern.hasMatch(value)) {
      _error(path, 'Must use yyyy-MM-dd format.');
      return null;
    }
    if (value != null) {
      final year = int.parse(value.substring(0, 4));
      final month = int.parse(value.substring(5, 7));
      final day = int.parse(value.substring(8, 10));
      final parsed = DateTime.utc(year, month, day);
      if (parsed.year != year || parsed.month != month || parsed.day != day) {
        _error(path, 'Must be a real calendar date.');
        return null;
      }
    }
    return value;
  }

  List<String> _requiredStringList(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final raw = _requiredList(map, key, path);
    return _parseStringList(raw, path);
  }

  List<String> _optionalStringList(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) return const [];
    return _parseStringList(map[key], path);
  }

  List<String> _parseStringList(Object? raw, String path) {
    if (raw is! List) {
      _error(path, 'Must be an array.');
      return const [];
    }
    final values = <String>[];
    final seen = <String>{};
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String || value.trim().isEmpty) {
        _error('$path[$index]', 'Must be a non-empty string.');
        continue;
      }
      final display = normalizeDisplayText(value);
      if (seen.add(normalizeIdentityText(display))) {
        values.add(display);
      }
    }
    return values;
  }

  List<Object?>? _requiredList(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! List) {
      _error(path, 'Must be an array.');
      return null;
    }
    return value.cast<Object?>();
  }

  Map<String, Object?>? _requiredObject(Object? value, String path) {
    if (value is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    return _asStringKeyedMap(value);
  }

  LearningRating? _requiredRating(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value == null) return null;
    for (final rating in LearningRating.values) {
      if (rating.wire == value) return rating;
    }
    _error(path, 'Unsupported rating.');
    return null;
  }

  LearningCardState? _requiredCardState(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value == null) return null;
    for (final state in LearningCardState.values) {
      if (state.wire == value) return state;
    }
    _error(path, 'Unsupported card phase.');
    return null;
  }

  LearningQuestionType? _requiredQuestionType(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value == null) return null;
    const supported = {
      LearningQuestionType.choice,
      LearningQuestionType.fillBlank,
      LearningQuestionType.dictation,
    };
    for (final type in supported) {
      if (type.jsonValue == value) return type;
    }
    _error(path, 'Unsupported question type.');
    return null;
  }

  DailyItemType? _requiredItemType(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value == null) return null;
    for (final type in DailyItemType.values) {
      if (type.wire == value) return type;
    }
    _error(path, 'Unsupported daily item type.');
    return null;
  }

  DailyItemStatus? _requiredItemStatus(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    if (value == null) return null;
    for (final status in DailyItemStatus.values) {
      if (status.wire == value) return status;
    }
    _error(path, 'Unsupported daily item status.');
    return null;
  }

  LearningWordStage? _requiredLearningStage(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = _requiredText(map, key, path);
    return _learningStageFromWire(value, path);
  }

  LearningWordStage? _optionalLearningStage(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) return null;
    final value = _requiredText(map, key, path);
    return _learningStageFromWire(value, path);
  }

  LearningWordStage? _learningStageFromWire(String? value, String path) {
    if (value == null) return null;
    for (final stage in LearningWordStage.values) {
      if (stage.wire == value) return stage;
    }
    _error(path, 'Unsupported learning stage.');
    return null;
  }

  void _checkAllowedFields(
    Map<String, Object?> map,
    Set<String> allowed,
    String path,
  ) {
    for (final key in map.keys) {
      if (!allowed.contains(key)) {
        _error(_field(path, key), 'Unknown field.');
      }
    }
  }
}

Map<String, Object?> _backupToJson(LearningBackup backup) => {
  'format': LearningBackup.formatValue,
  'schemaVersion': backup.schemaVersion,
  'createdAt': backup.createdAt.toUtc().toIso8601String(),
  'appVersion': backup.appVersion,
  'sources': backup.sources.map(_packToJson).toList(growable: false),
  'canonicalWords': backup.canonicalWords
      .map(_canonicalWordToJson)
      .toList(growable: false),
  'plan': backup.plan == null ? null : _planToJson(backup.plan!),
  'reviewEvents': backup.reviewEvents.map(_eventToJson).toList(growable: false),
  'attempts': backup.attempts.map(_attemptToJson).toList(growable: false),
  'dailyItems': backup.dailyItems.map(_dailyItemToJson).toList(growable: false),
  'questionProgress': backup.questionProgress
      .map(_questionProgressToJson)
      .toList(growable: false),
  'languages': backup.languages.map(_languageToJson).toList(growable: false),
  'masteredWords': backup.masteredWords
      .map(_masteredWordToJson)
      .toList(growable: false),
  'reminder': _reminderToJson(backup.reminder, backup.createdAt),
};

Map<String, Object?> _reminderToJson(
  LearningReminderConfig reminder,
  DateTime fallbackUpdatedAt,
) => {
  'enabled': reminder.enabled,
  'minuteOfDay': reminder.minuteOfDay,
  'updatedAt': (reminder.updatedAt ?? fallbackUpdatedAt)
      .toUtc()
      .toIso8601String(),
};

Map<String, Object?> _masteredWordToJson(MasteredWordEntry entry) => {
  'canonicalWordKey': entry.canonicalWordKey,
  'languageCode': entry.languageCode,
  'masteredAt': entry.masteredAt.toUtc().toIso8601String(),
};

Map<String, Object?> _packToJson(LearningPack pack) => {
  'id': pack.id,
  'version': pack.version,
  'title': pack.title,
  if (pack.description != null) 'description': pack.description,
  'language': {
    'code': pack.language.code,
    'name': pack.language.name,
    if (pack.language.nativeName != null)
      'nativeName': pack.language.nativeName,
  },
  if (pack.source != null) 'source': _sourceToJson(pack.source!),
  'contentHash': pack.contentHash,
  'words': pack.words.map(_wordToJson).toList(growable: false),
};

Map<String, Object?> _wordToJson(LearningWord word) => {
  'id': word.id,
  'headword': word.headword,
  if (word.reading != null) 'reading': word.reading,
  if (word.partOfSpeech != null) 'partOfSpeech': word.partOfSpeech,
  'definitions': word.definitions,
  if (word.examples.isNotEmpty)
    'examples': word.examples.map(_exampleToJson).toList(growable: false),
  'senseKey': word.senseKey,
  'forms': word.forms.map(_formToJson).toList(growable: false),
  'questions': word.questions.map(_questionToJson).toList(growable: false),
};

Map<String, Object?> _canonicalWordToJson(CanonicalWord word) => {
  'key': word.key,
  'languageCode': word.languageCode,
  'headword': word.headword,
  if (word.reading != null) 'reading': word.reading,
  if (word.partOfSpeech != null) 'partOfSpeech': word.partOfSpeech,
  'definitions': word.definitions,
  if (word.examples.isNotEmpty)
    'examples': word.examples.map(_exampleToJson).toList(growable: false),
  'senseKey': word.senseKey,
  'forms': word.forms.map(_formToJson).toList(growable: false),
  'questions': word.questions.map(_questionToJson).toList(growable: false),
};

Map<String, Object?> _exampleToJson(LearningExample example) => {
  'text': example.text,
  if (example.translation != null) 'translation': example.translation,
};

Map<String, Object?> _formToJson(LearningForm form) => {
  'key': form.key,
  'text': form.text,
  if (form.label != null) 'label': form.label,
};

Map<String, Object?> _sourceToJson(LearningSourceMetadata source) => {
  'kind': source.kind,
  if (source.fileName != null) 'fileName': source.fileName,
  if (source.sha256 != null) 'sha256': source.sha256,
  if (source.pageCount != null) 'pageCount': source.pageCount,
};

Map<String, Object?> _questionToJson(LearningQuestion question) => {
  'id': question.id,
  'type': question.type.jsonValue,
  'stem': question.stem,
  if (question.type == LearningQuestionType.choice ||
      question.options.isNotEmpty)
    'options': question.options,
  'answers': question.answers,
  if (question.formKey != null) 'formKey': question.formKey,
  if (question.explanation != null) 'explanation': question.explanation,
  if (question.type != LearningQuestionType.choice || question.caseSensitive)
    'caseSensitive': question.caseSensitive,
  if (question.optionWords.isNotEmpty) 'optionWords': question.optionWords,
};

Map<String, Object?> _languageToJson(LearningLanguage language) => {
  'code': language.code,
  'name': language.name,
  if (language.nativeName != null) 'nativeName': language.nativeName,
};

Map<String, Object?> _planToJson(LearningPlan plan) => {
  'id': plan.id,
  'languageCode': plan.languageCode,
  'materialIds': plan.materialIds,
  'dailyNewCount': plan.dailyNewCount,
  'createdAt': plan.createdAt.toUtc().toIso8601String(),
  'updatedAt': plan.updatedAt.toUtc().toIso8601String(),
};

Map<String, Object?> _eventToJson(ReviewEvent event) => {
  'id': event.id,
  'planId': event.planId,
  'canonicalWordKey': event.canonicalWordKey,
  'rating': event.rating.wire,
  'reviewedAt': event.reviewedAt.toUtc().toIso8601String(),
  'algorithmVersion': event.algorithmVersion,
  'elapsedDays': event.elapsedDays,
  'scheduledDays': event.scheduledDays,
  'stability': event.stability,
  'difficulty': event.difficulty,
  'cardPhase': event.cardPhase.wire,
  'learningStepIndex': event.learningStepIndex,
  'reps': event.reps,
  'lapses': event.lapses,
  'totalReviews': event.totalReviews,
};

Map<String, Object?> _attemptToJson(LearningAttempt attempt) => {
  'id': attempt.id,
  'planId': attempt.planId,
  'canonicalWordKey': attempt.canonicalWordKey,
  'canonicalQuestionKey': attempt.canonicalQuestionKey,
  'answeredAt': attempt.answeredAt.toUtc().toIso8601String(),
  'answer': attempt.answer,
  'correct': attempt.correct,
};

Map<String, Object?> _dailyItemToJson(DailyItem item) => {
  'planId': item.planId,
  'localDate': item.localDate,
  'canonicalWordKey': item.canonicalWordKey,
  'itemType': item.itemType.wire,
  'status': item.status.wire,
  'ratedAt': item.ratedAt?.toUtc().toIso8601String(),
  'learningStage': item.learningStage.wire,
  'learningCorrectCount': item.learningCorrectCount,
  'learningWrongStreak': item.learningWrongStreak,
  'learningRelearnCount': item.learningRelearnCount,
  'learningDictationPassedAt': item.learningDictationPassedAt
      ?.toUtc()
      .toIso8601String(),
  'reviewDictationQuestionKey': item.reviewDictationQuestionKey,
  'reviewOtherQuestionKey': item.reviewOtherQuestionKey,
  'reviewDictationPassedAt': item.reviewDictationPassedAt
      ?.toUtc()
      .toIso8601String(),
  'reviewOtherPassedAt': item.reviewOtherPassedAt?.toUtc().toIso8601String(),
  'reviewWrongCount': item.reviewWrongCount,
  'createdAt': item.createdAt.toUtc().toIso8601String(),
};

Map<String, Object?> _questionProgressToJson(
  LearningQuestionProgress progress,
) => {
  'planId': progress.planId,
  'localDate': progress.localDate,
  'canonicalWordKey': progress.canonicalWordKey,
  'canonicalQuestionKey': progress.canonicalQuestionKey,
  'passedAt': progress.passedAt.toUtc().toIso8601String(),
};

String _rebaseSourcePath(String path, int index) {
  if (path == r'$') return 'sources[$index]';
  if (path.startsWith('packs[0]')) {
    return 'sources[$index]${path.substring('packs[0]'.length)}';
  }
  return 'sources[$index].$path';
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  final result = <String, Object?>{};
  for (final entry in source.entries) {
    result[entry.key.toString()] = entry.value;
  }
  return result;
}

String _field(String parent, String name) =>
    parent.isEmpty ? name : '$parent.$name';
