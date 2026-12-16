import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/merge_planner.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final _createdAt = DateTime.utc(2026, 10, 22, 8);
const _wordKey = '["en","study","learning"]';

void main() {
  group('learning restore planner v3', () {
    test('merge modes choose the correct plan filters', () {
      final local = _local(plan: _plan(id: 'plan.local'));
      final backup = _backup(plan: _plan(id: 'plan.backup'));

      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.replaceAll,
        ).finalPlan!.materialIds,
        ['backup.pack'],
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeKeepLocal,
        ).finalPlan!.materialIds,
        ['local.pack'],
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeUseBackup,
        ).finalPlan!.materialIds,
        ['backup.pack'],
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeRecords,
        ).finalPlan!.materialIds,
        ['local.pack'],
      );
    });

    test('a missing local plan follows section 15.2 for every mode', () {
      final local = _local(planIncluded: false);
      final backup = _backup(plan: _plan(id: 'plan.backup'));

      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.replaceAll,
        ).finalPlan!.id,
        'plan.backup',
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeKeepLocal,
        ).finalPlan,
        isNull,
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeUseBackup,
        ).finalPlan!.id,
        'plan.backup',
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeRecords,
        ).finalPlan!.id,
        'plan.backup',
      );
    });

    test('a missing backup plan follows section 15.2 for every mode', () {
      final local = _local(plan: _plan(id: 'plan.local'));
      final backup = _backup(planIncluded: false);

      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.replaceAll,
        ).finalPlan!.id,
        'plan.local',
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeKeepLocal,
        ).finalPlan!.id,
        'plan.local',
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeUseBackup,
        ).finalPlan!.id,
        'plan.local',
      );
      expect(
        buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeRecords,
        ).finalPlan!.id,
        'plan.local',
      );
    });

    test(
      'plan-less backup keeps local plan and local records under replace-all',
      () {
        final local = _local(
          plan: _plan(id: 'plan.local'),
          events: [
            _event(
              'event.local',
              planId: 'plan.local',
              reviewedAt: DateTime.utc(2026, 10, 22, 8),
            ),
          ],
          dailyItems: [
            _dailyItem(planId: 'plan.local', status: DailyItemStatus.pending),
          ],
        );
        final backup = _backup(planIncluded: false);

        final plan = buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.replaceAll,
        );

        expect(plan.finalPlan!.id, 'plan.local');
        expect(plan.reviewEvents, hasLength(1));
        expect(plan.reviewEvents.single.planId, 'plan.local');
        expect(plan.dailyItems, isNotEmpty);
      },
    );
    test('source modes replace, keep local, use backup or merge records', () {
      final local = _local(
        packs: [
          _pack('shared.pack', title: 'Local shared'),
          _pack('local.only', title: 'Local only'),
        ],
      );
      final backup = _backup(
        sources: [
          _pack('shared.pack', title: 'Backup shared'),
          _pack('backup.only', title: 'Backup only'),
        ],
      );

      final replaced = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.replaceAll,
      );
      expect(replaced.sources.map((source) => source.id), [
        'shared.pack',
        'backup.only',
      ]);

      final kept = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeKeepLocal,
      );
      expect(kept.sources.map((source) => source.id), [
        'shared.pack',
        'local.only',
        'backup.only',
      ]);
      expect(
        kept.sources.firstWhere((source) => source.id == 'shared.pack').title,
        'Local shared',
      );

      final usedBackup = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeUseBackup,
      );
      expect(usedBackup.sources.map((source) => source.id), [
        'shared.pack',
        'backup.only',
        'local.only',
      ]);
      expect(
        usedBackup.sources
            .firstWhere((source) => source.id == 'shared.pack')
            .title,
        'Backup shared',
      );

      final records = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );
      expect(records.sources.map((source) => source.id), [
        'shared.pack',
        'local.only',
        'backup.only',
      ]);
      expect(
        records.sources
            .firstWhere((source) => source.id == 'shared.pack')
            .title,
        'Local shared',
      );
    });

    test('persisted source order puts the built-in source first', () {
      final plan = buildRestorePlan(
        incoming: _backup(
          sources: [_pack('user.pack'), _pack('builtin.sample.en.a1')],
        ),
        local: _local(),
        mode: RestoreMode.replaceAll,
      );

      expect(plan.sources.map((source) => source.id), [
        'builtin.sample.en.a1',
        'user.pack',
      ]);
    });

    test('rebuilds canonical words from merged sources', () {
      final local = _local(
        packs: [
          _pack(
            'local.pack',
            wordId: 'local.word',
            definitions: const ['本机释义'],
          ),
        ],
      );
      final backup = _backup(
        sources: [
          _pack(
            'backup.pack',
            wordId: 'backup.word',
            definitions: const ['备份释义'],
          ),
        ],
      );

      final plan = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeUseBackup,
      );

      expect(plan.canonicalWords, hasLength(1));
      expect(plan.canonicalWords.single.key, _wordKey);
      expect(plan.canonicalWords.single.sources, hasLength(2));
      expect(plan.canonicalWords.single.definitions, ['备份释义', '本机释义']);
    });

    test('restore merges same sense identity without duplicate cards', () {
      const bankSenseKey = 'river-edge';
      final bankWordKey = canonicalWordKey(
        languageCode: 'en',
        headword: 'bank',
        senseKey: bankSenseKey,
      );
      final local = _local(
        packs: [
          _pack(
            'local.pack',
            wordId: 'local.bank',
            headword: 'bank',
            senseKey: bankSenseKey,
            definitions: const ['河岸'],
          ),
        ],
      );
      final backup = _backup(
        sources: [
          _pack(
            'backup.pack',
            wordId: 'backup.bank',
            headword: 'bank',
            senseKey: bankSenseKey,
            definitions: const ['河岸'],
          ),
        ],
        plan: _plan(id: 'plan.backup'),
        events: [
          _event(
            'shared.event',
            planId: 'plan.backup',
            wordKey: bankWordKey,
            reviewedAt: DateTime.utc(2026, 10, 22, 8),
          ),
        ],
      );

      final planned = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );

      expect(planned.canonicalWords, hasLength(1));
      expect(planned.canonicalWords.single.senseKey, bankSenseKey);
      expect(planned.canonicalWords.single.headword, 'bank');
      expect(planned.canonicalWords.single.sources, hasLength(2));
      expect(planned.reviewEvents, hasLength(1));
      expect(planned.reviewEvents.single.canonicalWordKey, bankWordKey);
    });

    test('different sense keys stay separate canonical words', () {
      final local = _local(
        packs: [
          _pack(
            'local.pack',
            wordId: 'local.bank',
            headword: 'bank',
            senseKey: 'river-edge',
            definitions: const ['河岸'],
          ),
        ],
      );
      final backup = _backup(
        sources: [
          _pack(
            'backup.pack',
            wordId: 'backup.bank',
            headword: 'bank',
            senseKey: 'finance',
            definitions: const ['银行'],
          ),
        ],
      );

      final planned = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );

      expect(planned.canonicalWords, hasLength(2));
      expect(planned.canonicalWords.map((word) => word.senseKey).toSet(), {
        'river-edge',
        'finance',
      });
    });

    test(
      'merge records remaps IDs, deduplicates and orders every record type',
      () {
        final localKey = canonicalWordKey(
          languageCode: 'en',
          headword: 'study',
          senseKey: 'learning',
        );
        final questionKey = _canonicalWords([_pack('local.pack')])
            .single
            .questions
            .first
            .id;
        final local = _local(
          plan: _plan(id: 'plan.local', dailyNewCount: 7),
          events: [
            _event(
              'same.event',
              planId: 'plan.local',
              reviewedAt: DateTime.utc(2026, 10, 22, 8),
            ),
            _event(
              'local.event',
              planId: 'plan.local',
              reviewedAt: DateTime.utc(2026, 10, 22, 10),
            ),
          ],
          attempts: [_attempt('same.attempt', planId: 'plan.local')],
          dailyItems: [
            _dailyItem(planId: 'plan.local', status: DailyItemStatus.done),
          ],
          questionProgress: [
            _progress(
              planId: 'plan.local',
              questionKey: questionKey,
              passedAt: DateTime.utc(2026, 10, 22, 9),
            ),
          ],
        );
        final backup = _backup(
          plan: _plan(id: 'plan.backup', dailyNewCount: 3),
          events: [
            _event(
              'same.event',
              planId: 'plan.backup',
              reviewedAt: DateTime.utc(2026, 10, 22, 7),
            ),
            _event(
              'backup.event',
              planId: 'plan.backup',
              reviewedAt: DateTime.utc(2026, 10, 22, 9),
            ),
          ],
          attempts: [
            _attempt('same.attempt', planId: 'plan.backup'),
            _attempt('backup.attempt', planId: 'plan.backup'),
          ],
          dailyItems: [
            _dailyItem(planId: 'plan.backup', status: DailyItemStatus.pending),
          ],
          questionProgress: [
            _progress(
              planId: 'plan.backup',
              questionKey: questionKey,
              passedAt: DateTime.utc(2026, 10, 22, 8),
            ),
          ],
        );

        final plan = buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeRecords,
        );

        expect(plan.finalPlan!.id, 'plan.local');
        expect(plan.finalPlan!.dailyNewCount, 7);
        expect(plan.planIdMapping, {
          'plan.backup': 'plan.local',
          'plan.local': 'plan.local',
        });
        expect(plan.reviewEvents.map((event) => event.id), [
          'same.event',
          'backup.event',
          'local.event',
        ]);
        expect(
          plan.reviewEvents.every((event) => event.planId == 'plan.local'),
          isTrue,
        );
        expect(
          plan.reviewEvents.first.reviewedAt,
          DateTime.utc(2026, 10, 22, 8),
        );
        expect(
          plan.attempts.map((attempt) => attempt.id),
          containsAll(<String>['same.attempt', 'backup.attempt']),
        );
        expect(
          plan.attempts.every((attempt) => attempt.planId == 'plan.local'),
          isTrue,
        );
        expect(plan.dailyItems, hasLength(1));
        // A completed item is authoritative even when older backups lack all
        // question-progress rows; restore must not reopen it.
        expect(plan.dailyItems.single.status, DailyItemStatus.done);
        expect(plan.questionProgress, hasLength(1));
        expect(
          plan.questionProgress.single.passedAt,
          DateTime.utc(2026, 10, 22, 8),
        );
        expect(
          plan.questionProgress.every(
            (progress) => progress.canonicalWordKey == localKey,
          ),
          isTrue,
        );
      },
    );

    test(
      'merge records completes a day from combined canonical question passes',
      () {
        final pack = _pack('complete.pack', wordId: 'complete.word');
        final canonical = _canonicalWords([pack]).single;
        final questionKeys = canonical.questions
            .map((question) => question.id)
            .toList();
        final local = _local(
          packs: [pack],
          events: const [],
          dailyItems: [
            _dailyItem(planId: 'plan.local', status: DailyItemStatus.pending),
          ],
          questionProgress: [
            _progress(
              planId: 'plan.local',
              questionKey: questionKeys[0],
              passedAt: DateTime.utc(2026, 10, 22, 8),
            ),
            _progress(
              planId: 'plan.local',
              questionKey: questionKeys[1],
              passedAt: DateTime.utc(2026, 10, 22, 8, 30),
            ),
          ],
        );
        final backup = _backup(
          sources: [pack],
          plan: _plan(id: 'plan.backup'),
          events: const [],
          dailyItems: [
            _dailyItem(planId: 'plan.backup', status: DailyItemStatus.pending),
          ],
          questionProgress: [
            _progress(
              planId: 'plan.backup',
              questionKey: questionKeys[2],
              passedAt: DateTime.utc(2026, 10, 22, 9),
            ),
          ],
        );

        final plan = buildRestorePlan(
          incoming: backup,
          local: local,
          mode: RestoreMode.mergeRecords,
        );

        expect(plan.dailyItems.single.status, DailyItemStatus.done);
        expect(plan.dailyItems.single.ratedAt, DateTime.utc(2026, 10, 22, 8));
        expect(plan.questionProgress, hasLength(3));
      },
    );

    test('merge records keeps a coherent new-word stage and counters', () {
      final local = _local(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.local',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.initialCheck,
            wrongStreak: 1,
          ),
        ],
      );
      final backup = _backup(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.backup',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.practice,
            correctCount: 2,
            relearnCount: 1,
          ),
        ],
      );

      final plan = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );
      final item = plan.dailyItems.single;

      expect(item.learningStage, LearningWordStage.practice);
      expect(item.learningCorrectCount, 2);
      expect(item.learningWrongStreak, 0);
      expect(item.learningRelearnCount, 1);
    });

    test('merge modes preserve their selected learning dictation state', () {
      final backupDictationAt = DateTime.utc(2026, 10, 22, 8, 30);
      final local = _local(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.local',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.practice,
            correctCount: 2,
          ),
        ],
      );
      final backup = _backup(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.backup',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.practice,
            correctCount: 2,
            learningDictationPassedAt: backupDictationAt,
          ),
        ],
      );

      final keepLocal = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeKeepLocal,
      );
      final useBackup = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeUseBackup,
      );
      final mergeRecords = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );

      expect(keepLocal.dailyItems.single.learningDictationPassedAt, isNull);
      expect(
        useBackup.dailyItems.single.learningDictationPassedAt,
        backupDictationAt,
      );
      expect(
        mergeRecords.dailyItems.single.learningDictationPassedAt,
        backupDictationAt,
      );
    });

    test('restore keeps completed legacy items without question progress', () {
      final backup = _backup(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.backup',
            status: DailyItemStatus.done,
            stage: LearningWordStage.card,
          ),
        ],
      );

      for (final mode in [RestoreMode.replaceAll, RestoreMode.mergeRecords]) {
        final plan = buildRestorePlan(
          incoming: backup,
          local: _local(events: const []),
          mode: mode,
        );

        expect(
          plan.dailyItems.single.status,
          DailyItemStatus.done,
          reason: mode.name,
        );
        expect(plan.dailyItems.single.ratedAt, isNotNull, reason: mode.name);
      }
    });

    test('replace all preserves ratedAt on a pending legacy item', () {
      final ratedAt = DateTime.utc(2026, 10, 22, 8, 15);
      final plan = buildRestorePlan(
        incoming: _backup(
          dailyItems: [
            _dailyItem(
              planId: 'plan.backup',
              status: DailyItemStatus.pending,
              ratedAt: ratedAt,
            ),
          ],
        ),
        local: _local(),
        mode: RestoreMode.replaceAll,
      );

      expect(plan.dailyItems.single.status, DailyItemStatus.pending);
      expect(plan.dailyItems.single.ratedAt, ratedAt);
    });

    test('merge records coalesces ratedAt onto the winning record', () {
      final ratedAt = DateTime.utc(2026, 10, 22, 8, 15);
      final local = _local(
        dailyItems: [
          _dailyItem(
            planId: 'plan.local',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.practice,
            correctCount: 2,
          ),
        ],
      );
      final backup = _backup(
        dailyItems: [
          _dailyItem(
            planId: 'plan.backup',
            status: DailyItemStatus.pending,
            ratedAt: ratedAt,
          ),
        ],
      );

      final plan = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );
      final item = plan.dailyItems.single;

      expect(item.learningStage, LearningWordStage.practice);
      expect(item.learningCorrectCount, 2);
      expect(item.ratedAt, ratedAt);
    });

    test('merge records keeps a review key with its matching pass time', () {
      final localPassedAt = DateTime.utc(2026, 10, 22, 10);
      final incomingPassedAt = DateTime.utc(2026, 10, 22, 9);
      final local = _local(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.local',
            status: DailyItemStatus.pending,
            itemType: DailyItemType.review,
            dictationQuestionKey: 'local.dictation',
            dictationPassedAt: localPassedAt,
          ),
        ],
      );
      final backup = _backup(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.backup',
            status: DailyItemStatus.pending,
            itemType: DailyItemType.review,
            dictationQuestionKey: 'backup.dictation',
            dictationPassedAt: incomingPassedAt,
          ),
        ],
      );

      final plan = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );
      final item = plan.dailyItems.single;

      expect(item.reviewDictationQuestionKey, 'local.dictation');
      expect(item.reviewDictationPassedAt, localPassedAt);
    });

    test('merge records does not combine equal counters across sources', () {
      final local = _local(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.local',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.practice,
            correctCount: 2,
            relearnCount: 1,
          ),
        ],
      );
      final backup = _backup(
        events: const [],
        dailyItems: [
          _dailyItem(
            planId: 'plan.backup',
            status: DailyItemStatus.pending,
            stage: LearningWordStage.practice,
            correctCount: 2,
            wrongStreak: 2,
            relearnCount: 3,
          ),
        ],
      );

      final plan = buildRestorePlan(
        incoming: backup,
        local: local,
        mode: RestoreMode.mergeRecords,
      );
      final item = plan.dailyItems.single;

      expect(item.learningCorrectCount, 2);
      expect(item.learningWrongStreak, 0);
      expect(item.learningRelearnCount, 1);
    });

    test('a day stays pending while a canonical question is unpassed', () {
      final pack = _pack('partial.pack', wordId: 'partial.word');
      final canonical = _canonicalWords([pack]).single;
      final questionKeys = canonical.questions
          .map((question) => question.id)
          .toList();
      final local = _local(
        packs: [pack],
        events: const [],
        dailyItems: [
          _dailyItem(planId: 'plan.local', status: DailyItemStatus.pending),
        ],
        questionProgress: [
          _progress(
            planId: 'plan.local',
            questionKey: questionKeys[0],
            passedAt: DateTime.utc(2026, 10, 22, 8),
          ),
        ],
      );

      final plan = buildRestorePlan(
        incoming: _backup(
          sources: [pack],
          plan: _plan(id: 'plan.backup'),
          events: const [],
        ),
        local: local,
        mode: RestoreMode.mergeRecords,
      );

      expect(plan.dailyItems.single.status, DailyItemStatus.pending);
    });

    test('incoming plan IDs must resolve even for replace-all', () {
      final backup = _backup(
        plan: _plan(id: 'plan.backup'),
        events: [
          _event(
            'event.backup',
            planId: 'missing.plan',
            reviewedAt: DateTime.utc(2026, 10, 22, 8),
          ),
        ],
      );

      expect(
        () => buildRestorePlan(
          incoming: backup,
          local: _local(),
          mode: RestoreMode.replaceAll,
        ),
        throwsA(isA<LearningFormatException>()),
      );
    });
  });
}

LearningBackup _backup({
  bool planIncluded = true,
  LearningPlan? plan,
  List<LearningPack>? sources,
  List<ReviewEvent>? events,
  List<LearningAttempt> attempts = const [],
  List<DailyItem> dailyItems = const [],
  List<LearningQuestionProgress> questionProgress = const [],
}) {
  final resolvedSources = sources ?? [_pack('backup.pack')];
  final resolvedPlan = planIncluded
      ? _withSourceMaterials(plan ?? _plan(id: 'plan.backup'), resolvedSources)
      : null;
  return LearningBackup(
    createdAt: _createdAt,
    appVersion: '1.0.0-test',
    sources: resolvedSources,
    canonicalWords: _canonicalWords(resolvedSources),
    plan: resolvedPlan,
    reviewEvents: events ?? const [],
    attempts: attempts,
    dailyItems: dailyItems,
    questionProgress: questionProgress,
  );
}

LocalLearningSnapshot _local({
  bool planIncluded = true,
  LearningPlan? plan,
  List<LearningPack>? packs,
  List<ReviewEvent> events = const [],
  List<LearningAttempt> attempts = const [],
  List<DailyItem> dailyItems = const [],
  List<LearningQuestionProgress> questionProgress = const [],
}) {
  final resolvedPacks = packs ?? [_pack('local.pack')];
  return LocalLearningSnapshot(
    sources: resolvedPacks,
    plan: planIncluded
        ? _withSourceMaterials(plan ?? _plan(id: 'plan.local'), resolvedPacks)
        : null,
    reviewEvents: events,
    attempts: attempts,
    dailyItems: dailyItems,
    questionProgress: questionProgress,
  );
}

LearningPack _pack(
  String id, {
  String? wordId,
  String title = 'English source',
  String headword = 'study',
  String senseKey = 'learning',
  List<String> definitions = const ['学习'],
}) {
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: title,
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: [
        LearningWord(
          id: wordId ?? '$id.word',
          headword: headword,
          senseKey: senseKey,
          forms: [LearningForm(key: 'base', text: headword)],
          definitions: definitions,
          questions: _wordQuestions(wordId ?? '$id.word', headword),
        ),
      ],
    ),
  );
}

LearningPack _hashPack(LearningPack pack) {
  return LearningPack(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    language: pack.language,
    words: pack.words,
    source: pack.source,
    contentHash: computeContentHash(pack),
  );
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

LearningPlan _withSourceMaterials(
  LearningPlan plan,
  List<LearningPack> sources,
) {
  return plan.copyWith(
    materialIds: [
      for (final source in sources)
        if (normalizeLanguageCode(source.language.code) ==
            normalizeLanguageCode(plan.languageCode))
          source.id,
    ],
  );
}

LearningPlan _plan({required String id, int dailyNewCount = 5}) => LearningPlan(
  id: id,
  languageCode: 'en',
  materialIds: id == 'plan.local'
      ? const ['local.pack']
      : const ['backup.pack'],
  dailyNewCount: dailyNewCount,
  createdAt: _createdAt,
  updatedAt: _createdAt,
);

List<CanonicalWord> _canonicalWords(List<LearningPack> packs) {
  return buildCanonicalWords([
    for (final pack in packs)
      for (final word in pack.words)
        SourceWord(
          packId: pack.id,
          languageCode: pack.language.code,
          word: word,
        ),
  ]);
}

ReviewEvent _event(
  String id, {
  required String planId,
  String wordKey = _wordKey,
  required DateTime reviewedAt,
}) => ReviewEvent(
  id: id,
  planId: planId,
  canonicalWordKey: wordKey,
  rating: LearningRating.good,
  reviewedAt: reviewedAt,
  algorithmVersion: fsrsAlgorithmVersion,
  elapsedDays: 0,
  scheduledDays: 1,
  stability: 1.2,
  difficulty: 5.1,
  cardPhase: LearningCardState.learning,
  learningStepIndex: 1,
  reps: 1,
  lapses: 0,
  totalReviews: 1,
);

LearningAttempt _attempt(String id, {required String planId}) =>
    LearningAttempt(
      id: id,
      planId: planId,
      canonicalWordKey: _wordKey,
      canonicalQuestionKey: 'question.key',
      answeredAt: DateTime.utc(2026, 10, 22, 8, 12),
      answer: const {'text': 'study'},
      correct: true,
    );

DailyItem _dailyItem({
  required String planId,
  required DailyItemStatus status,
  DailyItemType itemType = DailyItemType.newItem,
  LearningWordStage stage = LearningWordStage.card,
  int correctCount = 0,
  int wrongStreak = 0,
  int relearnCount = 0,
  DateTime? learningDictationPassedAt,
  String? dictationQuestionKey,
  String? otherQuestionKey,
  DateTime? dictationPassedAt,
  DateTime? otherPassedAt,
  int reviewWrongCount = 0,
  DateTime? ratedAt,
}) => DailyItem(
  planId: planId,
  localDate: '2026-10-22',
  canonicalWordKey: _wordKey,
  itemType: itemType,
  status: status,
  ratedAt:
      ratedAt ??
      (status == DailyItemStatus.done
          ? DateTime.utc(2026, 10, 22, 8, 15)
          : null),
  learningStage: stage,
  learningCorrectCount: correctCount,
  learningWrongStreak: wrongStreak,
  learningRelearnCount: relearnCount,
  learningDictationPassedAt: learningDictationPassedAt,
  reviewDictationQuestionKey: dictationQuestionKey,
  reviewOtherQuestionKey: otherQuestionKey,
  reviewDictationPassedAt: dictationPassedAt,
  reviewOtherPassedAt: otherPassedAt,
  reviewWrongCount: reviewWrongCount,
  createdAt: _createdAt,
);

LearningQuestionProgress _progress({
  required String planId,
  String questionKey = 'question.key',
  required DateTime passedAt,
}) => LearningQuestionProgress(
  planId: planId,
  localDate: '2026-10-22',
  canonicalWordKey: _wordKey,
  canonicalQuestionKey: questionKey,
  passedAt: passedAt,
);
