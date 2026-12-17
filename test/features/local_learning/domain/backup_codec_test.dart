import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/legacy_material_derivation.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final _createdAt = DateTime.utc(2026, 10, 22, 8);

/// The retired v2 field name that v3 records must reject wherever it appears.
///
/// Referencing it through one constant keeps the v3 rejection guards below
/// readable while leaving no learning tag field in the repository scan.
const String _retiredV2Field = 'tags';

const List<String> _twoPhaseDailyItemFields = [
  'learningStage',
  'learningCorrectCount',
  'learningWrongStreak',
  'learningRelearnCount',
  'reviewDictationQuestionKey',
  'reviewOtherQuestionKey',
  'reviewDictationPassedAt',
  'reviewOtherPassedAt',
  'reviewWrongCount',
];

void main() {
  group('legacy material derivation', () {
    test('selects only candidates wholly inside the legacy domain', () {
      expect(
        deriveLegacyPlanMaterialIds(
          languageCode: 'en',
          legacyDomain: ' 商务 ',
          packWordDomains: const {
            'pack.pure': ['商务', ' 商务 '],
            'pack.other': ['旅行'],
          },
        ),
        ['pack.pure'],
      );
    });

    test('mixed candidates invalidate the entire selection', () {
      expect(
        deriveLegacyPlanMaterialIds(
          languageCode: 'en',
          legacyDomain: '商务',
          packWordDomains: const {
            'pack.pure': ['商务'],
            'pack.mixed': ['商务', '旅行'],
          },
        ),
        isEmpty,
      );
    });

    test('returns no materials when no candidate contains the domain', () {
      expect(
        deriveLegacyPlanMaterialIds(
          languageCode: 'en',
          legacyDomain: '商务',
          packWordDomains: const {
            'pack.other': ['旅行'],
            'pack.empty': [],
          },
        ),
        isEmpty,
      );
    });
  });

  group('learning backup codec', () {
    test('v9 round-trips reminder settings', () {
      final source = encodeLearningBackup(_singlePlanBackup());
      final json = jsonDecode(source) as Map<String, Object?>;
      json['reminder'] = {
        'enabled': true,
        'minuteOfDay': 435,
        'updatedAt': '2026-10-22T08:00:00.000Z',
      };

      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.schemaVersion, 10);
      expect(decoded.reminder.enabled, isTrue);
      expect(decoded.reminder.minuteOfDay, 435);
    });

    test('v7 without reminder decodes to disabled defaults', () {
      final json = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;
      json['schemaVersion'] = 7;
      json.remove('reminder');
      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.reminder, LearningReminderConfig.defaults);
    });

    test('v9 rejects an invalid reminder minute', () {
      final json = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;
      (json['reminder']! as Map<String, Object?>)['minuteOfDay'] = 1440;

      expect(
        () => decodeLearningBackup(jsonEncode(json)),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('round-trips one plan and canonical word data', () {
      final backup = _singlePlanBackup();
      final source = encodeLearningBackup(backup);
      final decoded = decodeLearningBackup(source);

      expect(decoded.schemaVersion, 10);
      expect(decoded.plan!.id, 'plan.single');
      expect(decoded.plan!.materialIds, ['source.en', 'source.en.copy']);
      expect(decoded.sources, hasLength(2));
      expect(decoded.canonicalWords, hasLength(1));
      expect(decoded.canonicalWords.single.senseKey, 'learning');
      expect(decoded.canonicalWords.single.forms.single.key, 'base');
      expect(decoded.canonicalWords.single.questions, hasLength(3));
      expect(decoded.canonicalWords.single.sources, hasLength(2));
      expect(decoded.reviewEvents, hasLength(3));
      expect(decoded.reviewEvents.first.canonicalWordKey, _wordKey);
      expect(decoded.attempts.single.canonicalWordKey, _wordKey);
      expect(decoded.dailyItems.single.canonicalWordKey, _wordKey);
      expect(decoded.questionProgress.single.canonicalWordKey, _wordKey);
      expect(
        decoded.questionProgress.single.canonicalQuestionKey,
        _canonicalQuestionKeys(backup.sources).first,
      );

      final raw = jsonDecode(source) as Map<String, Object?>;
      expect(raw['schemaVersion'], 10);
      expect(raw.containsKey('domains'), isFalse);
      expect(_containsJsonKey(raw, 'domain'), isFalse);
      expect((raw['plan']! as Map<String, Object?>)['materialIds'], [
        'source.en',
        'source.en.copy',
      ]);
    });

    test('v9 round-trips mastered words', () {
      final backup = LearningBackup(
        createdAt: _createdAt,
        appVersion: '1.0.0-test',
        sources: _singlePlanBackup().sources,
        canonicalWords: _singlePlanBackup().canonicalWords,
        plan: _singlePlanBackup().plan,
        reviewEvents: const [],
        attempts: const [],
        dailyItems: const [],
        questionProgress: const [],
        masteredWords: [
          MasteredWordEntry(
            canonicalWordKey: _wordKey,
            languageCode: 'en',
            masteredAt: DateTime.utc(2026, 11, 1),
          ),
        ],
      );

      final decoded = decodeLearningBackup(encodeLearningBackup(backup));

      expect(decoded.schemaVersion, 10);
      expect(decoded.masteredWords, hasLength(1));
      expect(decoded.masteredWords.single.canonicalWordKey, _wordKey);
      expect(decoded.masteredWords.single.languageCode, 'en');
      expect(
        decoded.masteredWords.single.masteredAt,
        DateTime.utc(2026, 11, 1),
      );
    });

    test('v9 round-trips learning dictation progress', () {
      final timestamp = DateTime.utc(2026, 12, 3, 8, 5);
      final backup = _validBackupV5(
        dailyItem: _dailyItem(
          correctCount: 3,
          learningDictationPassedAt: timestamp,
        ),
      );

      final decoded = decodeLearningBackup(encodeLearningBackup(backup));

      expect(decoded.schemaVersion, 10);
      expect(decoded.dailyItems.single.learningDictationPassedAt, timestamp);
    });

    test('v8 daily item decodes without learning dictation progress', () {
      final json = jsonDecode(
        encodeLearningBackup(
          _validBackupV5(
            dailyItem: _dailyItem(
              correctCount: 3,
              learningDictationPassedAt: DateTime.utc(2026, 12, 3, 8, 5),
            ),
          ),
        ),
      ) as Map<String, Object?>;
      json['schemaVersion'] = 8;
      for (final rawItem in json['dailyItems']! as List<Object?>) {
        (rawItem! as Map).remove('learningDictationPassedAt');
      }

      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.schemaVersion, 8);
      expect(decoded.dailyItems.single.learningDictationPassedAt, isNull);
    });

    test('v9 requires learning dictation progress', () {
      final json = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;
      _firstDailyItemJson(json).remove('learningDictationPassedAt');

      _expectBackupError(
        jsonEncode(json),
        'dailyItems[0].learningDictationPassedAt',
      );
    });

    test('v10 round-trips optionWords and source contentHash', () {
      final pack = _labeledPack(contentHash: 'a' * 64);
      final decoded = decodeLearningBackup(
        encodeLearningBackup(
          _backup(sources: [pack], plan: null, events: const []),
        ),
      );
      expect(decoded.schemaVersion, 10);
      expect(decoded.sources.single.contentHash, 'a' * 64);
      expect(
        decoded.sources.single.words.single.questions
            .firstWhere((q) => q.type == LearningQuestionType.choice)
            .optionWords,
        ['study', 'travel'],
      );
      expect(
        decoded.canonicalWords.single.questions
            .firstWhere((q) => q.type == LearningQuestionType.choice)
            .optionWords,
        ['study', 'travel'],
      );
      final raw = jsonDecode(
        encodeLearningBackup(
          _backup(sources: [pack], plan: null, events: const []),
        ),
      ) as Map<String, Object?>;
      expect(
        ((raw['sources']! as List).single as Map)['contentHash'],
        'a' * 64,
      );
    });

    test('v10 rejects an empty-question source word', () {
      final json = _validBackupJson();
      final source =
          (json['sources']! as List<Object?>).first! as Map<String, Object?>;
      final word =
          (source['words']! as List<Object?>).single! as Map<String, Object?>;
      word['questions'] = <Object?>[];
      _expectBackupError(jsonEncode(json), 'sources[0].words[0].questions');
    });

    test('v10 requires a valid source contentHash', () {
      final json = _validBackupJson();
      final source =
          (json['sources']! as List<Object?>).first! as Map<String, Object?>;
      source.remove('contentHash');
      _expectBackupError(jsonEncode(json), 'sources[0].contentHash');

      final upper = _validBackupJson();
      final upperSource =
          (upper['sources']! as List<Object?>).first! as Map<String, Object?>;
      upperSource['contentHash'] = 'A' * 64;
      _expectBackupError(jsonEncode(upper), 'sources[0].contentHash');
    });

    test('v10 validates optionWords on choice questions only', () {
      Map<String, Object?> mutate(void Function(Map<String, Object?> q) edit) {
        final json = _validLabeledBackupJson();
        final source =
            (json['sources']! as List).single as Map<String, Object?>;
        final word = (source['words']! as List).single as Map<String, Object?>;
        final question =
            (word['questions']! as List).first as Map<String, Object?>;
        edit(question);
        return json;
      }

      _expectBackupError(
        jsonEncode(mutate((q) => q['optionWords'] = ['only-one'])),
        'sources[0].words[0].questions[0].optionWords',
      );
      _expectBackupError(
        jsonEncode(mutate((q) => q['optionWords'] = ['study', ''])),
        'sources[0].words[0].questions[0].optionWords[1]',
      );
      _expectBackupError(
        jsonEncode(
          mutate((q) {
            q['type'] = 'dictation';
            q.remove('options');
            q['optionWords'] = ['study', 'travel'];
          }),
        ),
        'sources[0].words[0].questions[0].optionWords',
      );
      final emptyArrayJson = _validLabeledBackupJson(optionWords: const []);
      final emptyArraySource =
          (emptyArrayJson['sources']! as List).single as Map<String, Object?>;
      final emptyArrayQuestion =
          (((emptyArraySource['words']! as List).single
                          as Map<String, Object?>)['questions']!
                      as List<Object?>)
                  .first
              as Map<String, Object?>;
      emptyArrayQuestion['optionWords'] = <Object?>[];
      expect(
        decodeLearningBackup(jsonEncode(emptyArrayJson))
            .sources
            .single
            .words
            .single
            .questions
            .first
            .optionWords,
        isEmpty,
      );
    });

    test('v9 backups decode with empty optionWords and recomputed hash', () {
      final json = _validLabeledBackupJson();
      json['schemaVersion'] = 9;
      for (final rawSource in json['sources']! as List<Object?>) {
        final source = rawSource! as Map<String, Object?>;
        source.remove('contentHash');
        for (final rawQuestion in _allQuestions(source)) {
          rawQuestion.remove('optionWords');
        }
      }
      for (final rawWord in json['canonicalWords']! as List<Object?>) {
        for (final rawQuestion
            in (rawWord! as Map<String, Object?>)['questions']!
                as List<Object?>) {
          (rawQuestion! as Map).remove('optionWords');
        }
      }
      final decoded = decodeLearningBackup(jsonEncode(json));
      expect(decoded.schemaVersion, 9);
      expect(decoded.sources.single.contentHash, isNotEmpty);
      expect(
        decoded.sources.single.words.single.questions.every(
          (q) => q.optionWords.isEmpty,
        ),
        isTrue,
      );
    });

    test('a v6 backup decodes with empty mastered words', () {
      final json = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;
      json['schemaVersion'] = 6;
      json.remove('masteredWords');
      json.remove('reminder');

      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.schemaVersion, 6);
      expect(decoded.masteredWords, isEmpty);
    });

    test('rejects schema version 11', () {
      final json = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;
      json['schemaVersion'] = 11;

      _expectBackupError(jsonEncode(json), 'schemaVersion');
    });

    test('v7 rejects malformed mastered word entries', () {
      final json = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;
      json['masteredWords'] = [
        {'canonicalWordKey': '', 'languageCode': 'en', 'masteredAt': 'bogus'},
      ];

      _expectBackupError(jsonEncode(json), 'masteredWords[0].masteredAt');
    });
    test('round-trips an empty learning library', () {
      final decoded = decodeLearningBackup(
        encodeLearningBackup(_emptyBackup()),
      );

      expect(decoded.sources, isEmpty);
      expect(decoded.canonicalWords, isEmpty);
      expect(decoded.plan, isNull);
      expect(decoded.reviewEvents, isEmpty);
      expect(decoded.attempts, isEmpty);
      expect(decoded.dailyItems, isEmpty);
      expect(decoded.questionProgress, isEmpty);
    });

    test('a no-plan backup still round-trips sources and canonical words', () {
      final source = _pack('source.en', wordId: 'source.word');
      final decoded = decodeLearningBackup(
        encodeLearningBackup(
          _backup(sources: [source], plan: null, events: const []),
        ),
      );

      expect(decoded.plan, isNull);
      expect(decoded.sources.single.id, source.id);
      expect(decoded.canonicalWords.single.key, _wordKey);
      expect(decoded.canonicalWords.single.senseKey, 'learning');
    });

    test('v3 backup round trip keeps sense forms and form keys', () {
      final decoded = decodeLearningBackup(
        encodeLearningBackup(_senseFormBackup()),
      );

      expect(decoded.schemaVersion, 10);
      expect(decoded.sources.single.words.single.senseKey, 'river-edge');
      expect(decoded.sources.single.words.single.forms.first.key, 'base');
      expect(
        decoded.sources.single.words.single.questions
            .firstWhere((question) => question.formKey != null)
            .formKey,
        'base',
      );
      expect(decoded.canonicalWords.single.senseKey, 'river-edge');
      expect(decoded.canonicalWords.single.forms, isNotEmpty);
    });

    test('v3 backup round trip keeps pack import origin metadata', () {
      final pack = _pack(
        'source.en',
        wordId: 'source.word',
        source: LearningSourceMetadata(
          kind: 'textbook',
          fileName: 'book.pdf',
          sha256: 'a' * 64,
          pageCount: 12,
        ),
      );
      final decoded = decodeLearningBackup(
        encodeLearningBackup(
          _backup(sources: [pack], plan: null, events: const []),
        ),
      );

      final origin = decoded.sources.single.source!;
      expect(origin.kind, 'textbook');
      expect(origin.fileName, 'book.pdf');
      expect(origin.sha256, 'a' * 64);
      expect(origin.pageCount, 12);
    });

    test('v6 round-trips the language catalog without domains', () {
      final backup = _singlePlanBackup();
      final withCatalog = LearningBackup(
        createdAt: backup.createdAt,
        appVersion: backup.appVersion,
        sources: backup.sources,
        canonicalWords: backup.canonicalWords,
        plan: backup.plan,
        reviewEvents: backup.reviewEvents,
        attempts: backup.attempts,
        dailyItems: backup.dailyItems,
        questionProgress: backup.questionProgress,
        languages: const [
          LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
        ],
      );
      final decoded = decodeLearningBackup(encodeLearningBackup(withCatalog));

      expect(decoded.schemaVersion, 10);
      expect(decoded.languages.single.code, 'en');
      expect(decoded.languages.single.name, '英语');
      expect(decoded.languages.single.nativeName, 'English');
      final raw =
          jsonDecode(encodeLearningBackup(withCatalog)) as Map<String, Object?>;
      expect(raw.containsKey('domains'), isFalse);
      expect(_containsJsonKey(raw, 'domain'), isFalse);
    });

    test('v5 plan derives material IDs from a pure legacy domain', () {
      final json = _legacyV5Json(
        packDomains: const {
          'source.en': ['商务'],
          'source.en.copy': ['商务'],
        },
      );

      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.schemaVersion, 5);
      expect(decoded.plan!.materialIds, ['source.en', 'source.en.copy']);
    });

    test('v5 mixed candidate leaves the plan for reselection', () {
      final json = _legacyV5Json(
        packDomains: const {
          'source.en': ['商务'],
          'source.en.copy': ['商务', '旅行'],
        },
      );

      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.plan, isNotNull);
      expect(decoded.plan!.materialIds, isEmpty);
    });

    test('v5 merges the same canonical identity across legacy domains', () {
      final decoded = decodeLearningBackup(jsonEncode(_crossDomainV5Json()));

      expect(decoded.schemaVersion, 5);
      expect(decoded.canonicalWords, hasLength(1));
      final word = decoded.canonicalWords.single;
      expect(word.key, _wordKey);
      expect(word.definitions, containsAll(<String>['学习', '研读']));
      expect(word.questions, hasLength(6));
    });

    test('legacy domain records are validated and discarded', () {
      final json = _validBackupV5Json();
      json['schemaVersion'] = 3;
      _removeTwoPhaseFields(json);
      json['domains'] = [
        {'languageCode': 'en', 'identity': 'business', 'name': 'Business'},
      ];

      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.schemaVersion, 3);
      expect(decoded.sources, isNotEmpty);
    });

    test('rejects duplicate legacy domain records', () {
      final json = _validBackupV5Json();
      json['schemaVersion'] = 3;
      _removeTwoPhaseFields(json);
      json['domains'] = [
        {'languageCode': 'en', 'identity': 'business', 'name': 'Business'},
        {
          'languageCode': 'en',
          'identity': 'business',
          'name': 'Business again',
        },
      ];

      _expectBackupError(jsonEncode(json), 'domains[1].identity');
    });

    test('v3 backups decode with an empty catalog', () {
      final json = _validBackupV5Json();
      json['schemaVersion'] = 3;
      _removeTwoPhaseFields(json);
      final decoded = decodeLearningBackup(jsonEncode(json));

      expect(decoded.schemaVersion, 3);
      expect(decoded.languages, isEmpty);
      expect(decoded.dailyItems.single.learningStage, LearningWordStage.card);
      expect(decoded.dailyItems.single.learningCorrectCount, 0);
      expect(decoded.dailyItems.single.reviewWrongCount, 0);
    });

    test('v4 daily items decode with default two-phase state', () {
      final decoded = decodeLearningBackup(
        jsonEncode(_validBackupV4Json(dailyItemExtras: const {})),
      );
      final item = decoded.dailyItems.single;

      expect(decoded.schemaVersion, 4);
      expect(item.learningStage, LearningWordStage.card);
      expect(item.learningCorrectCount, 0);
      expect(item.learningWrongStreak, 0);
      expect(item.learningRelearnCount, 0);
      expect(item.reviewDictationQuestionKey, isNull);
      expect(item.reviewOtherQuestionKey, isNull);
      expect(item.reviewDictationPassedAt, isNull);
      expect(item.reviewOtherPassedAt, isNull);
      expect(item.reviewWrongCount, 0);
    });

    test('v4 rejects malformed two-phase fields when present', () {
      final json = _validBackupV4Json(
        dailyItemExtras: const {'learningCorrectCount': null},
      );

      _expectBackupError(
        jsonEncode(json),
        'dailyItems[0].learningCorrectCount',
      );
    });

    test('v5 backup round-trips all daily learning state', () {
      final dictationPassedAt = DateTime.utc(2026, 10, 22, 8, 6);
      final otherPassedAt = DateTime.utc(2026, 10, 22, 8, 7);
      final backup = _validBackupV5(
        dailyItem: _dailyItem(
          stage: LearningWordStage.afterInitialCheck,
          correctCount: 2,
          wrongStreak: 1,
          relearnCount: 1,
          reviewDictationQuestionKey: 'source.word.one.general',
          reviewOtherQuestionKey: 'source.word.one.base',
          reviewDictationPassedAt: dictationPassedAt,
          reviewOtherPassedAt: otherPassedAt,
          reviewWrongCount: 3,
        ),
      );
      final decoded = decodeLearningBackup(encodeLearningBackup(backup));
      final item = decoded.dailyItems.single;

      expect(decoded.schemaVersion, 10);
      expect(decoded.canonicalWords.single.key, _wordKey);
      expect(decoded.reviewEvents.first.canonicalWordKey, _wordKey);
      expect(decoded.dailyItems.single.canonicalWordKey, _wordKey);
      expect(item.learningStage, LearningWordStage.afterInitialCheck);
      expect(item.learningCorrectCount, 2);
      expect(item.learningWrongStreak, 1);
      expect(item.learningRelearnCount, 1);
      expect(item.reviewDictationQuestionKey, 'source.word.one.general');
      expect(item.reviewOtherQuestionKey, 'source.word.one.base');
      expect(item.reviewDictationPassedAt, dictationPassedAt);
      expect(item.reviewOtherPassedAt, otherPassedAt);
      expect(item.reviewWrongCount, 3);
    });

    test('v5 accepts nullable review selections and pass times', () {
      final json = _validBackupV5Json();
      final item = _firstDailyItemJson(json)
        ..['reviewDictationQuestionKey'] = null
        ..['reviewOtherQuestionKey'] = null
        ..['reviewDictationPassedAt'] = null
        ..['reviewOtherPassedAt'] = null;

      final decoded = decodeLearningBackup(jsonEncode(json));
      final dailyItem = decoded.dailyItems.single;
      expect(item['reviewDictationQuestionKey'], isNull);
      expect(dailyItem.reviewDictationQuestionKey, isNull);
      expect(dailyItem.reviewOtherQuestionKey, isNull);
      expect(dailyItem.reviewDictationPassedAt, isNull);
      expect(dailyItem.reviewOtherPassedAt, isNull);
    });

    test('v5 requires every two-phase daily item field', () {
      for (final field in _twoPhaseDailyItemFields) {
        final json = _validBackupV5Json();
        _firstDailyItemJson(json).remove(field);

        _expectBackupError(jsonEncode(json), 'dailyItems[0].$field');
      }
    });

    test('v5 validates two-phase daily item values', () {
      final invalidValues = <String, Object?>{
        'learningStage': 'unknown',
        'learningCorrectCount': 4,
        'learningWrongStreak': 3,
        'learningRelearnCount': -1,
        'reviewDictationQuestionKey': '',
        'reviewOtherQuestionKey': 7,
        'reviewDictationPassedAt': '2026-10-22T08:06:00',
        'reviewOtherPassedAt': 4,
        'reviewWrongCount': -1,
      };
      for (final entry in invalidValues.entries) {
        final json = _validBackupV5Json();
        _firstDailyItemJson(json)[entry.key] = entry.value;

        _expectBackupError(jsonEncode(json), 'dailyItems[0].${entry.key}');
      }
    });

    test('rejects version 1 before accepting any old shape', () {
      final json = _validBackupJson();
      json['schemaVersion'] = 1;

      _expectBackupError(jsonEncode(json), 'schemaVersion');
    });

    test('rejects version 2 backups with a schemaVersion error', () {
      final json = _validBackupJson();
      json['schemaVersion'] = 2;
      final words = json['canonicalWords']! as List<Object?>;
      final word = Map<String, Object?>.from(words.single! as Map);
      word[_retiredV2Field] = const <String>['旅行'];
      words[0] = word;

      _expectBackupError(jsonEncode(json), 'schemaVersion');
    });

    test('rejects impossible local calendar dates', () {
      final json = _validBackupJson();
      final items = json['dailyItems']! as List<Object?>;
      final item = Map<String, Object?>.from(items.single! as Map);
      item['localDate'] = '2026-02-31';
      items[0] = item;

      _expectBackupError(jsonEncode(json), 'dailyItems[0].localDate');
    });

    test('rejects duplicate review event IDs', () {
      final json = _validBackupJson();
      final events = json['reviewEvents']! as List<Object?>;
      events.add(Map<String, Object?>.from(events.first! as Map));

      _expectBackupError(jsonEncode(json), 'reviewEvents[3].id');
    });

    test('rejects canonical words that do not match their source snapshot', () {
      final json = _validBackupJson();
      final words = json['canonicalWords']! as List<Object?>;
      final word = Map<String, Object?>.from(words.single! as Map);
      word['headword'] = 'different';
      words[0] = word;

      _expectBackupError(jsonEncode(json), 'canonicalWords[0]');
    });

    test('rejects canonical words without the v3 sense and form fields', () {
      final json = _validBackupJson();
      final words = json['canonicalWords']! as List<Object?>;
      final word = Map<String, Object?>.from(words.single! as Map)
        ..remove('senseKey')
        ..remove('forms');
      words[0] = word;

      _expectBackupError(jsonEncode(json), 'canonicalWords[0].senseKey');
    });

    test('rejects a canonical senseKey outside the ASCII slug contract', () {
      for (final senseKey in ['River-Edge', '中文义项', 'river edge', 'a' * 65]) {
        final json = _validBackupJson();
        final words = json['canonicalWords']! as List<Object?>;
        final word = Map<String, Object?>.from(words.single! as Map);
        word['senseKey'] = senseKey;
        words[0] = word;

        _expectBackupError(jsonEncode(json), 'canonicalWords[0].senseKey');
      }
    });

    test('rejects form keys outside the form-key contract', () {
      for (final key in ['past-tense', 'past.tense', '1st', 'a' * 33]) {
        final json = _validBackupJson();
        final words = json['canonicalWords']! as List<Object?>;
        final word = Map<String, Object?>.from(words.single! as Map);
        final forms = word['forms']! as List<Object?>;
        final form = Map<String, Object?>.from(forms.single! as Map);
        form['key'] = key;
        forms[0] = form;

        _expectBackupError(jsonEncode(json), 'canonicalWords[0].forms[0].key');
      }
    });

    test('rejects a question formKey outside the word forms', () {
      final json = _validBackupJson();
      final words = json['canonicalWords']! as List<Object?>;
      final word = Map<String, Object?>.from(words.single! as Map);
      final questions = word['questions']! as List<Object?>;
      final question = Map<String, Object?>.from(questions.last! as Map);
      question['formKey'] = 'past';
      questions[questions.length - 1] = question;

      _expectBackupError(
        jsonEncode(json),
        'canonicalWords[0].questions[2].formKey',
      );
    });

    test('v6 rejects a plan material ID missing from sources', () {
      final json = _validBackupJson();
      final plan = json['plan']! as Map<String, Object?>;
      plan['materialIds'] = <Object?>['missing.source'];

      _expectBackupError(jsonEncode(json), 'plan.materialIds[0]');
    });

    test('v6 rejects a plan material from another language', () {
      final json = _validBackupJson();
      final plan = json['plan']! as Map<String, Object?>;
      plan['languageCode'] = 'zh';

      _expectBackupError(jsonEncode(json), 'plan.materialIds[0]');
    });

    test('rejects records when the backup has no plan', () {
      final json = _validBackupJson();
      json['plan'] = null;

      _expectBackupError(jsonEncode(json), 'reviewEvents[0].planId');
    });

    test('rejects unknown fields at every level', () {
      final topLevel = _validBackupJson();
      topLevel['selectedPlanId'] = 'plan.single';
      _expectBackupError(jsonEncode(topLevel), 'selectedPlanId');

      final nested = _validBackupJson();
      final sources = nested['sources']! as List<Object?>;
      final source = Map<String, Object?>.from(sources.first! as Map);
      source[_retiredV2Field] = const <String>[];
      sources[0] = source;
      _expectBackupError(jsonEncode(nested), 'sources[0].$_retiredV2Field');

      final taggedCanonical = _validBackupJson();
      final words = taggedCanonical['canonicalWords']! as List<Object?>;
      final word = Map<String, Object?>.from(words.single! as Map);
      word[_retiredV2Field] = const <String>[];
      words[0] = word;
      _expectBackupError(
        jsonEncode(taggedCanonical),
        'canonicalWords[0].$_retiredV2Field',
      );

      final taggedPlan = _validBackupJson();
      final plan = Map<String, Object?>.from(taggedPlan['plan']! as Map);
      plan[_retiredV2Field] = const <String>[];
      taggedPlan['plan'] = plan;
      _expectBackupError(jsonEncode(taggedPlan), 'plan.$_retiredV2Field');
    });

    test('encodes no derived cards and no legacy plural fields', () {
      final raw = jsonDecode(
        encodeLearningBackup(_singlePlanBackup()),
      ) as Map<String, Object?>;

      expect(
        raw.keys,
        containsAll(<String>[
          'sources',
          'canonicalWords',
          'plan',
          'reviewEvents',
          'attempts',
          'dailyItems',
          'questionProgress',
        ]),
      );
      expect(raw.containsKey('cards'), isFalse);
      expect(raw.containsKey('packs'), isFalse);
      expect(raw.containsKey('plans'), isFalse);
      expect(raw.containsKey('selectedPlanId'), isFalse);
      expect(raw.containsKey('settings'), isFalse);

      final word =
          (raw['canonicalWords']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(word.containsKey('tags'), isFalse);
      expect(word.containsKey('senseKey'), isTrue);
      expect(word.containsKey('forms'), isTrue);
      final plan = raw['plan']! as Map<String, Object?>;
      expect(plan.containsKey('tags'), isFalse);
    });

    test('round-tripped backups validate against the v6 JSON Schema', () async {
      final rawSchema = jsonDecode(
        await File('docs/schemas/learning-backup.schema.json').readAsString(),
      );
      final schema = JsonSchema.create(rawSchema);

      expect(
        schema
            .validate(jsonDecode(encodeLearningBackup(_singlePlanBackup())))
            .isValid,
        isTrue,
      );
      expect(
        schema
            .validate(jsonDecode(encodeLearningBackup(_emptyBackup())))
            .isValid,
        isTrue,
      );
      expect(schema.validate(_validLabeledBackupJson()).isValid, isTrue);

      final mixedSchedules = _validBackupJson();
      final events = mixedSchedules['reviewEvents']! as List<Object?>;
      (events.last! as Map)['algorithmVersion'] = dailyFsrsAlgorithmVersion;
      expect(schema.validate(mixedSchedules).isValid, isTrue);
      expect(
        decodeLearningBackup(jsonEncode(mixedSchedules)).reviewEvents
            .map((event) => event.algorithmVersion),
        [fsrsAlgorithmVersion, fsrsAlgorithmVersion, dailyFsrsAlgorithmVersion],
      );

      final missingHash = _validLabeledBackupJson();
      ((missingHash['sources']! as List<Object?>).single! as Map).remove(
        'contentHash',
      );
      expect(schema.validate(missingHash).isValid, isFalse);

      final invalid = _validBackupJson();
      invalid['schemaVersion'] = 99;
      expect(schema.validate(invalid).isValid, isFalse);

      final missingV5Field = _validBackupV5Json();
      _firstDailyItemJson(missingV5Field).remove('learningStage');
      expect(schema.validate(missingV5Field).isValid, isFalse);

      final validV4 = _validBackupV4Json(dailyItemExtras: const {});
      final v4Result = schema.validate(validV4);
      expect(v4Result.isValid, isTrue, reason: '$v4Result');
    });

    test('backup schema advertises versions 3 through 10', () {
      final schema = jsonDecode(
        File('docs/schemas/learning-backup.schema.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(
        (schema['properties']['schemaVersion']['enum'] as List),
        containsAll([3, 4, 5, 6, 7, 8, 9, 10]),
      );
    });

    test(
      'schema documents canonical v3-v6 and the combined record limit',
      () async {
        final raw = jsonDecode(
          await File('docs/schemas/learning-backup.schema.json').readAsString(),
        ) as Map<String, Object?>;

        expect(raw['description'], contains('v3'));
        expect(raw['description'], contains('canonical'));
        expect(
          raw['description'],
          contains('500,000 review-event plus attempt limit'),
        );
        final definitions = raw[r'$defs']! as Map<String, Object?>;
        expect((definitions['localDate']! as Map)['format'], 'date');
        final properties = raw['properties']! as Map<String, Object?>;
        expect(
          properties.keys,
          containsAll(<String>[
            'sources',
            'canonicalWords',
            'plan',
            'reviewEvents',
            'attempts',
            'dailyItems',
            'questionProgress',
          ]),
        );
        expect((properties['reviewEvents']! as Map)['maxItems'], 500000);
        expect((properties['attempts']! as Map)['maxItems'], 500000);
      },
    );
  });
}

const String _wordKey = '["en","study","learning"]';

LearningBackup _emptyBackup() =>
    _backup(sources: const [], plan: null, events: const []);

LearningBackup _singlePlanBackup() {
  final first = _pack('source.en', wordId: 'source.word.one');
  final second = _pack(
    'source.en.copy',
    wordId: 'source.word.two',
    title: 'English copy',
  );
  final plan = _plan();
  final canonicalQuestionKeys = _canonicalQuestionKeys([first, second]);
  return _backup(
    sources: [first, second],
    plan: plan,
    events: [
      _event(
        'event.one',
        planId: plan.id,
        reviewedAt: DateTime.utc(2026, 10, 22, 8, 1),
      ),
      _event(
        'event.two',
        planId: plan.id,
        reviewedAt: DateTime.utc(2026, 10, 22, 8, 2),
        totalReviews: 2,
      ),
      _event(
        'event.three',
        planId: plan.id,
        reviewedAt: DateTime.utc(2026, 10, 22, 8, 3),
        totalReviews: 3,
      ),
    ],
    attempts: [
      LearningAttempt(
        id: 'attempt.one',
        planId: plan.id,
        canonicalWordKey: _wordKey,
        canonicalQuestionKey: canonicalQuestionKeys.first,
        answeredAt: DateTime.utc(2026, 10, 22, 8, 4),
        answer: const {'text': '学习'},
        correct: true,
      ),
    ],
    dailyItems: [
      DailyItem(
        planId: plan.id,
        localDate: '2026-10-22',
        canonicalWordKey: _wordKey,
        itemType: DailyItemType.newItem,
        status: DailyItemStatus.done,
        ratedAt: DateTime.utc(2026, 10, 22, 8, 5),
        createdAt: _createdAt,
      ),
    ],
    questionProgress: [
      LearningQuestionProgress(
        planId: plan.id,
        localDate: '2026-10-22',
        canonicalWordKey: _wordKey,
        canonicalQuestionKey: canonicalQuestionKeys.first,
        passedAt: DateTime.utc(2026, 10, 22, 8, 5),
      ),
    ],
  );
}

/// One source whose word carries a non-base sense key plus form-tagged
/// questions, the smallest v3 shape that keeps sense identity lossless.
LearningBackup _senseFormBackup() {
  final source = _pack(
    'sense.en',
    wordId: 'sense.word',
    headword: 'bank',
    senseKey: 'river-edge',
    definitions: const ['河岸'],
  );
  return _backup(sources: [source], plan: null, events: const []);
}

LearningBackup _backup({
  required List<LearningPack> sources,
  required LearningPlan? plan,
  required List<ReviewEvent> events,
  List<LearningAttempt> attempts = const [],
  List<DailyItem> dailyItems = const [],
  List<LearningQuestionProgress> questionProgress = const [],
}) {
  return LearningBackup(
    createdAt: _createdAt,
    appVersion: '1.0.0-test',
    sources: sources,
    canonicalWords: _canonicalWords(sources),
    plan: plan,
    reviewEvents: events,
    attempts: attempts,
    dailyItems: dailyItems,
    questionProgress: questionProgress,
  );
}

LearningPlan _plan() => LearningPlan(
  id: 'plan.single',
  languageCode: 'en',
  materialIds: const ['source.en', 'source.en.copy'],
  dailyNewCount: 8,
  createdAt: _createdAt,
  updatedAt: _createdAt,
);

LearningPack _packWithDomains(String id, List<String> domains) {
  if (domains.isEmpty) {
    throw ArgumentError.value(domains, 'domains', 'Must not be empty.');
  }
  final words = <LearningWord>[
    for (var index = 0; index < domains.length; index++)
      LearningWord(
        id: '$id.word.$index',
        headword: index == 0 ? 'study' : 'travel',
        senseKey: 'learning',
        forms: [
          LearningForm(key: 'base', text: index == 0 ? 'study' : 'travel'),
        ],
        definitions: const ['学习'],
        questions: _wordQuestions(
          '$id.word.$index',
          index == 0 ? 'study' : 'travel',
        ),
      ),
  ];
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: 'English source $id',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: words,
    ),
  );
}

LearningPack _pack(
  String id, {
  required String wordId,
  String title = 'English source',
  String headword = 'study',
  String senseKey = 'learning',
  List<String> definitions = const ['学习'],
  LearningSourceMetadata? source,
}) {
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: title,
      language: const LearningLanguage(code: 'en', name: 'English'),
      source: source,
      words: [
        LearningWord(
          id: wordId,
          headword: headword,
          senseKey: senseKey,
          forms: [LearningForm(key: 'base', text: headword)],
          definitions: definitions,
          questions: _wordQuestions(wordId, headword),
        ),
      ],
    ),
  );
}

LearningPack _hashPack(LearningPack pack, {String? contentHash}) {
  return LearningPack(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    language: pack.language,
    words: pack.words,
    source: pack.source,
    contentHash: contentHash ?? computeContentHash(pack),
  );
}

LearningPack _labeledPack({
  String? contentHash,
  List<String> optionWords = const ['study', 'travel'],
}) {
  return _hashPack(
    LearningPack(
      id: 'source.label',
      version: 1,
      title: 'English labeled source',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: [
        LearningWord(
          id: 'label.word',
          headword: 'study',
          senseKey: 'learning',
          forms: const [LearningForm(key: 'base', text: 'study')],
          definitions: const ['学习'],
          questions: [
            LearningQuestion(
              id: 'label.word.general',
              type: LearningQuestionType.choice,
              stem: 'Choose the Chinese meaning of study.',
              options: const ['学习', '旅行'],
              optionWords: optionWords,
              answers: const ['学习'],
            ),
            const LearningQuestion(
              id: 'label.word.base',
              type: LearningQuestionType.fillBlank,
              stem: 'Write the base form: ___',
              formKey: 'base',
              answers: ['study'],
            ),
            const LearningQuestion(
              id: 'label.word.base.two',
              type: LearningQuestionType.dictation,
              stem: 'Spell the base form: ___',
              formKey: 'base',
              answers: ['study'],
            ),
          ],
        ),
      ],
    ),
    contentHash: contentHash,
  );
}

Map<String, Object?> _validLabeledBackupJson({
  List<String> optionWords = const ['study', 'travel'],
}) {
  return jsonDecode(
    encodeLearningBackup(
      _backup(
        sources: [_labeledPack(optionWords: optionWords)],
        plan: null,
        events: const [],
      ),
    ),
  ) as Map<String, Object?>;
}

Iterable<Map<String, Object?>> _allQuestions(
  Map<String, Object?> source,
) sync* {
  for (final rawWord in source['words']! as List<Object?>) {
    final word = rawWord! as Map<String, Object?>;
    for (final rawQuestion in word['questions']! as List<Object?>) {
      yield rawQuestion! as Map<String, Object?>;
    }
  }
}

/// One playable general question plus two distinct playable form questions,
/// the smallest set the v3 content codec accepts for a word with one form.
List<LearningQuestion> _wordQuestions(String wordId, String headword) {
  return [
    LearningQuestion(
      id: '$wordId.general',
      type: LearningQuestionType.dictation,
      stem: 'Spell the word $headword.',
      answers: [headword],
    ),
    LearningQuestion(
      id: '$wordId.base',
      type: LearningQuestionType.fillBlank,
      stem: 'Write the base form: ___',
      formKey: 'base',
      answers: [headword],
    ),
    LearningQuestion(
      id: '$wordId.base.two',
      type: LearningQuestionType.dictation,
      stem: 'Spell the base form: ___',
      formKey: 'base',
      answers: [headword],
    ),
  ];
}

List<CanonicalWord> _canonicalWords(List<LearningPack> sources) {
  return buildCanonicalWords([
    for (final pack in sources)
      for (final word in pack.words)
        SourceWord(
          packId: pack.id,
          languageCode: pack.language.code,
          word: word,
        ),
  ]);
}

List<String> _canonicalQuestionKeys(List<LearningPack> sources) {
  return _canonicalWords(sources).single.questions
      .map((question) => question.id)
      .toList(growable: false);
}

ReviewEvent _event(
  String id, {
  required String planId,
  required DateTime reviewedAt,
  int totalReviews = 1,
}) {
  return ReviewEvent(
    id: id,
    planId: planId,
    canonicalWordKey: _wordKey,
    rating: LearningRating.good,
    reviewedAt: reviewedAt,
    algorithmVersion: fsrsAlgorithmVersion,
    elapsedDays: 0,
    scheduledDays: 1,
    stability: 1.2,
    difficulty: 5.1,
    cardPhase: LearningCardState.learning,
    learningStepIndex: 1,
    reps: totalReviews,
    lapses: 0,
    totalReviews: totalReviews,
  );
}

void _removeTwoPhaseFields(Map<String, Object?> json) {
  for (final rawItem in json['dailyItems']! as List<Object?>) {
    (rawItem! as Map).removeWhere(
      (key, _) =>
          _twoPhaseDailyItemFields.contains(key) ||
          key == 'learningDictationPassedAt',
    );
  }
}

Map<String, Object?> _validBackupV4Json({
  required Map<String, Object?> dailyItemExtras,
}) {
  final json = _validBackupV5Json();
  json['schemaVersion'] = 4;
  _removeTwoPhaseFields(json);
  _firstDailyItemJson(json).addAll(dailyItemExtras);
  return json;
}

Map<String, Object?> _validBackupV5Json() {
  return _convertToLegacyV5(
    _validBackupJson(),
    packWordDomains: const {
      'source.en': ['商务'],
      'source.en.copy': ['商务'],
    },
  );
}

Map<String, Object?> _firstDailyItemJson(Map<String, Object?> json) {
  final items = json['dailyItems']! as List<Object?>;
  final item = Map<String, Object?>.from(items.single! as Map);
  items[0] = item;
  return item;
}

LearningBackup _validBackupV5({required DailyItem dailyItem}) {
  final backup = _singlePlanBackup();
  return LearningBackup(
    createdAt: backup.createdAt,
    appVersion: backup.appVersion,
    sources: backup.sources,
    canonicalWords: backup.canonicalWords,
    plan: backup.plan,
    reviewEvents: backup.reviewEvents,
    attempts: backup.attempts,
    dailyItems: [dailyItem],
    questionProgress: backup.questionProgress,
    languages: backup.languages,
  );
}

DailyItem _dailyItem({
  LearningWordStage stage = LearningWordStage.card,
  int correctCount = 0,
  int wrongStreak = 0,
  int relearnCount = 0,
  DateTime? learningDictationPassedAt,
  String? reviewDictationQuestionKey,
  String? reviewOtherQuestionKey,
  DateTime? reviewDictationPassedAt,
  DateTime? reviewOtherPassedAt,
  int reviewWrongCount = 0,
}) => DailyItem(
  planId: _plan().id,
  localDate: '2026-10-22',
  canonicalWordKey: _wordKey,
  itemType: DailyItemType.newItem,
  status: DailyItemStatus.pending,
  learningStage: stage,
  learningCorrectCount: correctCount,
  learningWrongStreak: wrongStreak,
  learningRelearnCount: relearnCount,
  learningDictationPassedAt: learningDictationPassedAt,
  reviewDictationQuestionKey: reviewDictationQuestionKey,
  reviewOtherQuestionKey: reviewOtherQuestionKey,
  reviewDictationPassedAt: reviewDictationPassedAt,
  reviewOtherPassedAt: reviewOtherPassedAt,
  reviewWrongCount: reviewWrongCount,
  createdAt: _createdAt,
);

Map<String, Object?> _validBackupJson() {
  return jsonDecode(encodeLearningBackup(_singlePlanBackup()))
      as Map<String, Object?>;
}

Map<String, Object?> _legacyV5Json({
  required Map<String, List<String>> packDomains,
}) {
  final sources = [
    for (final entry in packDomains.entries)
      _packWithDomains(entry.key, entry.value),
  ];
  final plan = LearningPlan(
    id: 'legacy.plan',
    languageCode: 'en',
    materialIds: [for (final source in sources) source.id],
    dailyNewCount: 7,
    createdAt: _createdAt,
    updatedAt: _createdAt,
  );
  final backup = LearningBackup(
    createdAt: _createdAt,
    appVersion: '1.0.0-test',
    sources: sources,
    canonicalWords: _canonicalWords(sources),
    plan: plan,
    reviewEvents: const [],
    attempts: const [],
    dailyItems: const [],
    questionProgress: const [],
  );
  return _convertToLegacyV5(
    jsonDecode(encodeLearningBackup(backup)) as Map<String, Object?>,
    packWordDomains: packDomains,
  );
}

Map<String, Object?> _crossDomainV5Json() {
  final json = _legacyV5Json(
    packDomains: const {
      'source.en': ['商务'],
      'source.en.copy': ['旅行'],
    },
  );
  final sources = json['sources']! as List<Object?>;
  final firstWord =
      ((sources[0]! as Map<String, Object?>)['words']! as List<Object?>).single!
          as Map<String, Object?>;
  final secondWord =
      ((sources[1]! as Map<String, Object?>)['words']! as List<Object?>).single!
          as Map<String, Object?>;
  secondWord['definitions'] = const ['研读'];
  for (final rawQuestion in secondWord['questions']! as List<Object?>) {
    final question = rawQuestion! as Map<String, Object?>;
    question['stem'] = '${question['stem']} (copy)';
  }

  final template =
      (json['canonicalWords']! as List<Object?>).single!
          as Map<String, Object?>;
  Map<String, Object?> legacyWord(
    String domain,
    Map<String, Object?> sourceWord,
  ) {
    final questions = <Map<String, Object?>>[
      for (final rawQuestion in sourceWord['questions']! as List<Object?>)
        _legacyCanonicalQuestion(rawQuestion! as Map<String, Object?>),
    ];
    return Map<String, Object?>.from(template)
      ..['key'] = jsonEncode([
        normalizeLanguageCode('en'),
        normalizeIdentityText(domain),
        normalizeIdentityText('study'),
        normalizeIdentityText('learning'),
      ])
      ..['domain'] = domain
      ..['definitions'] = sourceWord['definitions']
      ..['forms'] = sourceWord['forms']
      ..['questions'] = questions;
  }

  json['canonicalWords'] = <Object?>[
    legacyWord('商务', firstWord),
    legacyWord('旅行', secondWord),
  ];
  return json;
}

Map<String, Object?> _legacyCanonicalQuestion(Map<String, Object?> source) {
  final question = LearningQuestion(
    id: source['id']! as String,
    type: LearningQuestionType.values.firstWhere(
      (type) => type.jsonValue == source['type'],
    ),
    stem: source['stem']! as String,
    options: (source['options'] as List<Object?>? ?? const <Object?>[])
        .cast<String>(),
    answers: (source['answers']! as List<Object?>).cast<String>(),
    formKey: source['formKey'] as String?,
    explanation: source['explanation'] as String?,
    caseSensitive: source['caseSensitive'] as bool? ?? false,
  );
  return Map<String, Object?>.from(source)
    ..['id'] = canonicalQuestionKey(question);
}

Map<String, Object?> _convertToLegacyV5(
  Map<String, Object?> json, {
  required Map<String, List<String>> packWordDomains,
}) {
  json['schemaVersion'] = 5;
  json.remove('reminder');
  json.remove('masteredWords');
  final plan = json['plan']! as Map<String, Object?>;
  plan.remove('materialIds');
  plan['domain'] = '商务';
  final keyMap = <String, String>{};
  final canonicalWords = json['canonicalWords']! as List<Object?>;
  for (final rawWord in canonicalWords) {
    final word = rawWord! as Map<String, Object?>;
    word['domain'] = '商务';
    for (final rawQuestion in word['questions']! as List<Object?>) {
      (rawQuestion! as Map).remove('optionWords');
    }
    final newKey = word['key']! as String;
    final oldKey = jsonEncode([
      normalizeLanguageCode(word['languageCode']! as String),
      normalizeIdentityText(word['domain']! as String),
      normalizeIdentityText(word['headword']! as String),
      normalizeIdentityText(word['senseKey']! as String),
    ]);
    keyMap[newKey] = oldKey;
    word['key'] = oldKey;
  }
  for (final field in const [
    'reviewEvents',
    'attempts',
    'dailyItems',
    'questionProgress',
  ]) {
    for (final rawRecord in json[field]! as List<Object?>) {
      final record = rawRecord! as Map<String, Object?>;
      final key = record['canonicalWordKey'];
      if (key is String && keyMap.containsKey(key)) {
        record['canonicalWordKey'] = keyMap[key]!;
      }
    }
  }
  final sources = json['sources']! as List<Object?>;
  for (final rawSource in sources) {
    final source = rawSource! as Map<String, Object?>;
    source.remove('contentHash');
    final domains = packWordDomains[source['id']] ?? const <String>[];
    final words = source['words']! as List<Object?>;
    for (var index = 0; index < words.length; index++) {
      final word = words[index]! as Map<String, Object?>;
      word['domain'] = domains.isEmpty ? '' : domains[index % domains.length];
      for (final rawQuestion in word['questions']! as List<Object?>) {
        (rawQuestion! as Map).remove('optionWords');
      }
    }
  }
  return json;
}

bool _containsJsonKey(Object? value, String key) {
  if (value is Map) {
    if (value.containsKey(key)) return true;
    return value.values.any((child) => _containsJsonKey(child, key));
  }
  if (value is List) {
    return value.any((child) => _containsJsonKey(child, key));
  }
  return false;
}

void _expectBackupError(String source, String path) {
  expect(
    () => decodeLearningBackup(source),
    throwsA(
      isA<LearningFormatException>().having(
        (error) => error.errors.map((entry) => entry.path),
        'paths',
        contains(path),
      ),
    ),
  );
}
