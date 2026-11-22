import 'dart:async';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_catalog_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_source_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_mappers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final DateTime _now = DateTime.utc(2026, 11, 9, 8);
const String _localDate = '2026-11-09';
const String _packId = 'reactive.home.pack';
const String _outsidePackId = 'reactive.outside.pack';

List<LearningQuestion> _questions(String wordId, String headword) {
  return [
    LearningQuestion(
      id: '$wordId.general',
      wordId: wordId,
      type: LearningQuestionType.choice,
      stem: 'Choose $headword.',
      options: const ['definition', 'other'],
      answers: const ['definition'],
    ),
    LearningQuestion(
      id: '$wordId.base.fill',
      wordId: wordId,
      type: LearningQuestionType.fillBlank,
      formKey: 'base',
      stem: 'Write the base form: ___',
      answers: [headword],
    ),
    LearningQuestion(
      id: '$wordId.base.dictation',
      wordId: wordId,
      type: LearningQuestionType.dictation,
      formKey: 'base',
      stem: 'Spell the base form.',
      answers: [headword],
    ),
  ];
}

LearningWord _word(String headword) {
  final id = 'reactive.$headword';
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: headword,
    definitions: const ['definition'],
    forms: [LearningForm(key: 'base', text: headword)],
    questions: _questions(id, headword),
  );
}

LearningPack _pack(List<String> headwords, {String id = _packId}) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Pack $id',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [for (final headword in headwords) _word(headword)],
  );
}

final class _CountingLibrary extends LearningLibraryRepository {
  _CountingLibrary(super.database, {super.clock});

  int matchingWordsCalls = 0;
  int matchingWordsIncludingMasteredCalls = 0;
  void resetCalls() {
    matchingWordsCalls = 0;
    matchingWordsIncludingMasteredCalls = 0;
  }

  @override
  Future<List<CanonicalWord>> matchingWords(LearningPlan plan) {
    matchingWordsCalls++;
    return super.matchingWords(plan);
  }

  @override
  Future<List<CanonicalWord>> matchingWordsIncludingMastered(
    LearningPlan plan,
  ) {
    matchingWordsIncludingMasteredCalls++;
    return super.matchingWordsIncludingMastered(plan);
  }
}

final class _CountingStudyRepository extends StudyRepository {
  _CountingStudyRepository(super.database, {super.clock, super.library});

  int preparedDayReads = 0;
  String? lastPreparedLocalDate;

  void resetPreparedDayReads() {
    preparedDayReads = 0;
    lastPreparedLocalDate = null;
  }

  @override
  Future<StudyDay?> loadPreparedDay({
    required LearningPlan plan,
    required String localDate,
  }) {
    preparedDayReads++;
    lastPreparedLocalDate = localDate;
    return super.loadPreparedDay(plan: plan, localDate: localDate);
  }
}

final class _MutableLearningClock extends LearningClock {
  _MutableLearningClock(this._now);

  DateTime _now;

  @override
  Duration get localOffset => Duration.zero;

  @override
  DateTime nowUtc() => _now;

  void advance(Duration duration) {
    _now = _now.add(duration);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _MutableLearningClock clock;
  late LearningLibraryRepository library;
  late StudyRepository study;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    clock = _MutableLearningClock(_now);
    library = LearningLibraryRepository(db, clock: clock);
    study = StudyRepository(db, clock: clock, library: library);
  });

  Future<LearningPlan> importPlan(
    List<String> headwords, {
    int dailyNewCount = 2,
  }) async {
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [_pack(headwords)]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    return library.savePlan(
      languageCode: 'en',
      materialIds: const [_packId],
      dailyNewCount: dailyNewCount,
    );
  }

  Future<LearningPlan> saveEmptyPackPlan({int dailyNewCount = 1}) async {
    await db
        .into(db.learningPacks)
        .insert(
          LearningPacksCompanion.insert(
            id: _packId,
            version: 1,
            title: 'Empty pack',
            languageCode: 'en',
            languageName: 'English',
            contentHash: 'empty-pack-hash',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    return library.savePlan(
      languageCode: 'en',
      materialIds: const [_packId],
      dailyNewCount: dailyNewCount,
    );
  }

  Future<void> appendSourceWord(String packId, LearningWord word) async {
    final existing = await (db.select(
      db.sourceWords,
    )..where((row) => row.packId.equals(packId))).get();
    await db
        .into(db.sourceWords)
        .insert(
          sourceWordToRow(word, packId: packId, sortIndex: existing.length),
        );
    await LearningLibraryCatalogStore(
      db,
      LearningLibrarySourceStore(db),
      clock: clock,
    ).rebuildCatalog();
  }

  ProviderContainer containerFor(
    LearningLibraryRepository repository, {
    StudyRepository? studyRepository,
    LearningClock? testClock,
  }) {
    return ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(testClock ?? clock),
        libraryRepositoryProvider.overrideWithValue(repository),
        if (studyRepository != null)
          studyRepositoryProvider.overrideWithValue(studyRepository),
      ],
    );
  }

  Future<AsyncData<LearningHomeData?>> waitForHome(
    ProviderContainer container,
    bool Function(LearningHomeData? data) predicate,
  ) {
    final completer = Completer<AsyncData<LearningHomeData?>>();
    final subscription = container.listen<AsyncValue<LearningHomeData?>>(
      learningHomeProvider,
      (previous, next) {
        final data = next.asData;
        if (data != null && predicate(data.value) && !completer.isCompleted) {
          completer.complete(data);
        }
      },
      fireImmediately: true,
    );
    addTearDown(subscription.close);
    return completer.future.timeout(const Duration(seconds: 10));
  }

  test('home loads without calling matchingWords', () async {
    final plan = await importPlan(['alpha'], dailyNewCount: 1);
    await study.loadOrCreateDay(plan: plan, clock: clock);
    final counting = _CountingLibrary(db, clock: clock);
    final container = containerFor(counting);
    addTearDown(container.dispose);

    final home = await container.read(learningHomeReadyProvider.future);

    expect(home, isNotNull);
    expect(home!.today.localDate, _localDate);
    expect(counting.matchingWordsCalls, 0);
  });

  test(
    'home total comes from overview SQL scope, including mastered words',
    () async {
      final plan = await importPlan(['alpha', 'beta'], dailyNewCount: 2);
      await study.loadOrCreateDay(plan: plan, clock: clock);
      final words = await library.matchingWordsIncludingMastered(plan);
      final beta = words.singleWhere((word) => word.headword == 'beta');
      await MasteredWordStore(db).markMastered(
        canonicalWordKey: beta.key,
        languageCode: beta.languageCode,
        masteredAt: _now,
      );
      await study.removePendingItemsForWord(beta.key);
      await (db.delete(db.learningCards)..where(
            (row) =>
                row.planId.equals(plan.id) &
                row.canonicalWordKey.equals(beta.key),
          ))
          .go();

      final counting = _CountingLibrary(db, clock: clock);
      final container = containerFor(counting);
      addTearDown(container.dispose);

      final home = await container.read(learningHomeReadyProvider.future);

      expect(home, isNotNull);
      expect(home!.matchingWordCount, 2);
      expect(home.overview.totalCount, 2);
      expect(home.overview.masteredCount, 1);
      expect(home.overview.learnedCount, 1);
      expect(counting.matchingWordsIncludingMasteredCalls, 0);
    },
  );

  test(
    'daily item update emits a new home snapshot without a revision bump',
    () async {
      final plan = await importPlan(['alpha'], dailyNewCount: 1);
      await study.loadOrCreateDay(plan: plan, clock: clock);
      final container = containerFor(library);
      addTearDown(container.dispose);
      final initial = await container.read(learningHomeReadyProvider.future);
      expect(initial, isNotNull);
      expect(initial!.completedCount, 0);
      final revisionBefore = container.read(appDataRevisionProvider);
      final changed = waitForHome(
        container,
        (data) => data?.completedCount == 1,
      );
      final item = initial.today.items.single;

      for (final question in item.word.questions) {
        await study.submitAnswer(
          plan: plan,
          canonicalWordKey: item.wordKey,
          canonicalQuestionKey: question.id,
          localDate: initial.today.localDate,
          answerText: question.type == LearningQuestionType.choice
              ? null
              : question.answers.first,
          optionIndex: question.type == LearningQuestionType.choice
              ? question.options.indexOf(question.answers.first)
              : null,
          answeredAt: _now.add(const Duration(minutes: 1)),
        );
      }

      final snapshot = await changed;
      expect(snapshot.value?.completedCount, 1);
      expect(snapshot.value?.totalCount, 1);
      final readyAgain = await container.read(learningHomeReadyProvider.future);
      expect(readyAgain?.completedCount, 1);
      expect(container.read(appDataRevisionProvider), revisionBefore);
    },
  );
  test('prepared empty day returns an empty StudyDay, not null', () async {
    final plan = await saveEmptyPackPlan();
    await study.loadOrCreateDay(plan: plan, clock: clock);

    final day = await study.loadPreparedDay(plan: plan, localDate: _localDate);

    expect(day, isNotNull);
    expect(day!.localDate, _localDate);
    expect(day.items, isEmpty);
  });

  test(
    'resume revision rebuilds the preparation key after local midnight',
    () async {
      final plan = await saveEmptyPackPlan();
      final container = containerFor(library);
      addTearDown(container.dispose);
      final initial = await container.read(learningHomeReadyProvider.future);
      expect(initial, isNotNull);
      expect(initial!.today.localDate, _localDate);
      final oldKey = LearningPreparationKey.fromPlan(
        plan,
        clock,
        clock.nowUtc(),
      );
      const nextLocalDate = '2026-11-10';
      final changed = waitForHome(
        container,
        (data) => data?.today.localDate == nextLocalDate,
      );

      clock.advance(const Duration(days: 1));
      container.read(appResumeRevisionProvider.notifier).resume();

      final snapshot = await changed;
      final newKey = LearningPreparationKey.fromPlan(
        plan,
        clock,
        clock.nowUtc(),
      );
      final readyAgain = await container.read(learningHomeReadyProvider.future);
      final prepared = await study.loadPreparedDay(
        plan: plan,
        localDate: nextLocalDate,
      );
      expect(newKey, isNot(oldKey));
      expect(snapshot.value?.today.localDate, nextLocalDate);
      expect(readyAgain?.today.localDate, nextLocalDate);
      expect(snapshot.value?.today.items, isEmpty);
      expect(prepared, isNotNull);
      expect(prepared!.items, isEmpty);
    },
  );

  test('stats reloads on resume revision with a fixed clock', () async {
    final plan = await importPlan(['alpha'], dailyNewCount: 1);
    await study.loadOrCreateDay(plan: plan, clock: clock);
    final fixedClock = FixedLearningClock(_now);
    final counting = _CountingLibrary(db, clock: fixedClock);
    final countingStudy = _CountingStudyRepository(
      db,
      clock: fixedClock,
      library: counting,
    );
    final container = containerFor(
      counting,
      studyRepository: countingStudy,
      testClock: fixedClock,
    );
    addTearDown(container.dispose);

    final initial = Completer<LearningStatsData?>();
    final resumed = Completer<LearningStatsData?>();
    final subscription = container.listen<AsyncValue<LearningStatsData?>>(
      learningStatsProvider,
      (_, next) {
        if (!next.hasValue) return;
        if (!initial.isCompleted) {
          initial.complete(next.value);
        } else if (counting.matchingWordsIncludingMasteredCalls > 0 &&
            !resumed.isCompleted) {
          resumed.complete(next.value);
        }
      },
      fireImmediately: true,
    );
    addTearDown(subscription.close);

    final first = await initial.future.timeout(const Duration(seconds: 10));
    expect(first?.plan.id, plan.id);
    expect(first?.now, _now);
    counting.resetCalls();

    container.read(appResumeRevisionProvider.notifier).resume();

    final refreshed = await resumed.future.timeout(const Duration(seconds: 10));
    expect(counting.matchingWordsIncludingMasteredCalls, 1);
    expect(refreshed?.now, _now);
  });

  test('settlement reloads on resume revision with a fixed clock', () async {
    final plan = await saveEmptyPackPlan();
    await study.loadOrCreateDay(plan: plan, clock: clock);
    final fixedClock = FixedLearningClock(_now);
    final countingStudy = _CountingStudyRepository(
      db,
      clock: fixedClock,
      library: library,
    );
    final container = containerFor(
      library,
      studyRepository: countingStudy,
      testClock: fixedClock,
    );
    addTearDown(container.dispose);

    final initial = Completer<LearningSettlementData?>();
    final resumed = Completer<LearningSettlementData?>();
    final subscription = container.listen<AsyncValue<LearningSettlementData?>>(
      learningSettlementProvider,
      (_, next) {
        if (!next.hasValue) return;
        if (!initial.isCompleted) {
          initial.complete(next.value);
        } else if (countingStudy.preparedDayReads > 0 && !resumed.isCompleted) {
          resumed.complete(next.value);
        }
      },
      fireImmediately: true,
    );
    addTearDown(subscription.close);

    final first = await initial.future.timeout(const Duration(seconds: 10));
    expect(first, isNotNull);
    expect(first!.totalCount, 0);
    countingStudy.resetPreparedDayReads();

    container.read(appResumeRevisionProvider.notifier).resume();

    final refreshed = await resumed.future.timeout(const Duration(seconds: 10));
    expect(refreshed, isNotNull);
    expect(countingStudy.preparedDayReads, 1);
    expect(countingStudy.lastPreparedLocalDate, _localDate);
  });

  test('unprepared day returns null', () async {
    final plan = await saveEmptyPackPlan();

    final day = await study.loadPreparedDay(plan: plan, localDate: _localDate);

    expect(day, isNull);
    expect(await db.select(db.dailyItems).get(), isEmpty);
  });

  test(
    'same-plan material content changes do not rebalance today items',
    () async {
      final plan = await importPlan(['alpha', 'beta'], dailyNewCount: 1);
      await study.loadOrCreateDay(plan: plan, clock: clock);
      final counting = _CountingLibrary(db, clock: clock);
      final container = containerFor(counting);
      addTearDown(container.dispose);
      final initial = await container.read(learningHomeReadyProvider.future);
      expect(initial, isNotNull);
      final initialKeys = [
        for (final item in initial!.today.items) item.wordKey,
      ];
      counting.resetCalls();
      final changed = waitForHome(
        container,
        (data) => data?.overview.totalCount == 3,
      );

      await appendSourceWord(plan.materialIds.single, _word('gamma'));

      final snapshot = await changed;
      expect([
        for (final item in snapshot.value!.today.items) item.wordKey,
      ], initialKeys);
      expect(counting.matchingWordsCalls, 0);
    },
  );

  test(
    'prepared day keeps frozen rows when same-plan material removes a word',
    () async {
      final preview = await library.previewContentImport(
        LearningContentFile(
          packs: [
            _pack(['alpha']),
            _pack(['alpha'], id: _outsidePackId),
          ],
        ),
      );
      await library.applyContentImport(ContentImportPlan.fromPreview(preview));
      final plan = await library.savePlan(
        languageCode: 'en',
        materialIds: const [_packId],
        dailyNewCount: 1,
      );
      final initial = await study.loadOrCreateDay(plan: plan, clock: clock);
      final alphaKey = initial.newItems.single.wordKey;

      await (db.delete(db.sourceWords)..where(
            (row) =>
                row.packId.equals(_packId) & row.id.equals('reactive.alpha'),
          ))
          .go();
      await LearningLibraryCatalogStore(
        db,
        LearningLibrarySourceStore(db),
        clock: clock,
      ).rebuildCatalog();

      expect(
        (await library.matchingWords(plan)).map((word) => word.key),
        isNot(contains(alphaKey)),
      );
      final counting = _CountingLibrary(db, clock: clock);
      final countingStudy = StudyRepository(
        db,
        clock: clock,
        library: counting,
      );
      final prepared = await countingStudy.loadPreparedDay(
        plan: plan,
        localDate: _localDate,
      );

      expect(prepared, isNotNull);
      expect(prepared!.newItems.single.wordKey, alphaKey);
      expect(counting.matchingWordsCalls, 0);
      expect(
        (await db.select(db.dailyItems).get()).single.canonicalWordKey,
        alphaKey,
      );
    },
  );

  test(
    'prepared day keeps frozen rows when same-plan material replaces a word',
    () async {
      final preview = await library.previewContentImport(
        LearningContentFile(
          packs: [
            _pack(['alpha']),
            _pack(['alpha'], id: _outsidePackId),
          ],
        ),
      );
      await library.applyContentImport(ContentImportPlan.fromPreview(preview));
      final plan = await library.savePlan(
        languageCode: 'en',
        materialIds: const [_packId],
        dailyNewCount: 1,
      );
      final initial = await study.loadOrCreateDay(plan: plan, clock: clock);
      final alphaKey = initial.newItems.single.wordKey;
      final gamma = _word('gamma');
      final existing = await (db.select(
        db.sourceWords,
      )..where((row) => row.packId.equals(_packId))).get();

      await (db.delete(db.sourceWords)..where(
            (row) =>
                row.packId.equals(_packId) & row.id.equals('reactive.alpha'),
          ))
          .go();
      await db
          .into(db.sourceWords)
          .insert(
            sourceWordToRow(gamma, packId: _packId, sortIndex: existing.length),
          );
      await LearningLibraryCatalogStore(
        db,
        LearningLibrarySourceStore(db),
        clock: clock,
      ).rebuildCatalog();

      final scope = (await library.matchingWords(plan))
          .map((word) => word.key)
          .toSet();
      final gammaKey = canonicalWordKey(
        languageCode: 'en',
        headword: 'gamma',
        senseKey: 'gamma',
      );
      expect(scope, isNot(contains(alphaKey)));
      expect(scope, contains(gammaKey));
      final counting = _CountingLibrary(db, clock: clock);
      final countingStudy = StudyRepository(
        db,
        clock: clock,
        library: counting,
      );
      final prepared = await countingStudy.loadPreparedDay(
        plan: plan,
        localDate: _localDate,
      );

      expect(prepared, isNotNull);
      expect(prepared!.newItems.single.wordKey, alphaKey);
      expect(counting.matchingWordsCalls, 0);
      expect(
        (await db.select(db.dailyItems).get()).single.canonicalWordKey,
        alphaKey,
      );
    },
  );

  test(
    'preparation key normalizes language and keeps sorted immutable materials',
    () {
      final plan = LearningPlan(
        id: 'plan.key',
        languageCode: ' EN ',
        materialIds: const ['pack.b', 'pack.a'],
        dailyNewCount: 7,
        createdAt: _now,
        updatedAt: _now,
      );

      final key = LearningPreparationKey.fromPlan(plan, clock, _now);

      expect(key.languageCode, 'en');
      expect(key.materialIds, const ['pack.a', 'pack.b']);
      expect(() => key.materialIds.add('pack.c'), throwsUnsupportedError);
    },
  );
}
