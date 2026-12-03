import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_providers.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/learning_content_file_gateway.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_backup_service.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/merge_planner.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_session_screen.dart';

import '../../support/fakes.dart';
import '../../support/harness.dart';
import '../../support/learning_generation_fakes.dart';

final class _QueueSnapshotGateway implements SnapshotFileGateway {
  int shareCalls = 0;
  String? sharedName;
  Uint8List? sharedBytes;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
    sharedName = fileName;
    sharedBytes = bytes;
  }
}

final class _RecordingSnapshotService extends DatabaseSnapshotService {
  _RecordingSnapshotService({
    required super.database,
    required super.gateway,
    required this.output,
  });

  final SnapshotFileGateway output;

  @override
  Future<void> exportSnapshot({String? encryptedApiKeyEnvelopeJson}) async {
    await output.shareSqliteFile(
      fileName: 'langrage-snapshot-test.sqlite',
      bytes: Uint8List.fromList(<int>[...'SQLite format 3'.codeUnits, 0x00]),
    );
  }

  @override
  Future<void> exportPartialSnapshot(
    Set<SnapshotSection> sections, {
    String? encryptedApiKeyEnvelopeJson,
  }) =>
      exportSnapshot(encryptedApiKeyEnvelopeJson: encryptedApiKeyEnvelopeJson);
}

final DateTime _now = DateTime.utc(2026, 10, 22, 8);

Uint8List _businessContentBytes() {
  final file = LearningContentFile(
    exportedAt: _now,
    packs: [
      LearningPack(
        id: 'import.business.en',
        version: 3,
        title: '商务英语',
        description: '端到端导入测试使用的商务词集。',
        language: const LearningLanguage(
          code: 'en',
          name: 'English',
          nativeName: 'English',
        ),
        source: const LearningSourceMetadata(
          kind: 'pdf',
          fileName: 'business-content-v3.pdf',
          pageCount: 2,
        ),
        words: [
          LearningWord(
            id: 'business.meeting',
            headword: 'meeting',
            senseKey: 'meeting-event',
            forms: const [LearningForm(key: 'base', text: 'meeting')],
            definitions: const ['会议'],
            questions: const [
              LearningQuestion(
                id: 'business.meeting.general',
                type: LearningQuestionType.choice,
                stem: '“meeting”最接近哪个意思？',
                options: ['会议', '旅行'],
                answers: ['会议'],
              ),
              LearningQuestion(
                id: 'business.meeting.base',
                type: LearningQuestionType.fillBlank,
                stem: 'We have a ___ at nine.',
                formKey: 'base',
                answers: ['meeting'],
              ),
              LearningQuestion(
                id: 'business.meeting.base.two',
                type: LearningQuestionType.dictation,
                stem: '听写：会议',
                formKey: 'base',
                answers: ['meeting'],
              ),
            ],
          ),
          LearningWord(
            id: 'business.email',
            headword: 'email',
            senseKey: 'email-message',
            forms: const [LearningForm(key: 'base', text: 'email')],
            definitions: const ['电子邮件'],
            questions: const [
              LearningQuestion(
                id: 'business.email.general',
                type: LearningQuestionType.fillBlank,
                stem: 'I sent an ___ to the client.',
                answers: ['email'],
              ),
              LearningQuestion(
                id: 'business.email.base',
                type: LearningQuestionType.fillBlank,
                stem: 'Please reply to my ___ today.',
                formKey: 'base',
                answers: ['email'],
              ),
              LearningQuestion(
                id: 'business.email.base.two',
                type: LearningQuestionType.dictation,
                stem: '听写：电子邮件',
                formKey: 'base',
                answers: ['email'],
              ),
            ],
          ),
        ],
      ),
    ],
  );
  return Uint8List.fromList(utf8.encode(encodeLearningContent(file)));
}

/// One v3 word for the "bank" headword with a base and a past form.
///
/// Every form carries two distinct playable questions and one playable
/// general question carries no form key, which is what the v3 content codec
/// requires for a learnable word.
LearningWord _fixtureWord() {
  return const LearningWord(
    id: 'fixture.apple',
    headword: 'apple',
    senseKey: 'fruit',
    definitions: ['苹果'],
    forms: [LearningForm(key: 'base', text: 'apple')],
    questions: [
      LearningQuestion(
        id: 'fixture.apple.general',
        type: LearningQuestionType.choice,
        stem: '“apple”最接近哪个意思？',
        options: ['苹果', '香蕉', '面包', '牛奶'],
        answers: ['苹果'],
      ),
      LearningQuestion(
        id: 'fixture.apple.base',
        type: LearningQuestionType.fillBlank,
        stem: 'I eat an ___ every day.',
        formKey: 'base',
        answers: ['apple'],
      ),
      LearningQuestion(
        id: 'fixture.apple.base.two',
        type: LearningQuestionType.dictation,
        stem: '听写：苹果',
        formKey: 'base',
        answers: ['apple'],
      ),
    ],
  );
}

/// A second word with exactly one dictation and one other study question. The
/// test seeds it as due so the same app instance exercises both daily stages.
LearningWord _dueReviewWord() {
  return const LearningWord(
    id: 'fixture.orange',
    headword: 'orange',
    senseKey: 'fruit',
    definitions: ['橙子'],
    forms: [LearningForm(key: 'base', text: 'orange')],
    questions: [
      LearningQuestion(
        id: 'fixture.orange.general',
        type: LearningQuestionType.choice,
        stem: '“orange”最接近哪个意思？',
        options: ['橙子', '苹果', '面包', '牛奶'],
        answers: ['橙子'],
      ),
      LearningQuestion(
        id: 'fixture.orange.base',
        type: LearningQuestionType.fillBlank,
        stem: 'I drink ___ juice with breakfast.',
        formKey: 'base',
        answers: ['orange'],
      ),
      LearningQuestion(
        id: 'fixture.orange.base.two',
        type: LearningQuestionType.dictation,
        stem: '听写：橙子',
        formKey: 'base',
        answers: ['orange'],
      ),
    ],
  );
}

LearningWord _bankWord({
  required String id,
  required String senseKey,
  required String definition,
  List<LearningExample> examples = const [],
}) {
  const forms = [
    LearningForm(key: 'base', text: 'bank'),
    LearningForm(key: 'past', text: 'banked', label: '过去式'),
  ];
  return LearningWord(
    id: id,
    headword: 'bank',
    senseKey: senseKey,
    definitions: [definition],
    examples: examples,
    forms: forms,
    questions: [
      LearningQuestion(
        id: '$id.general',
        type: LearningQuestionType.choice,
        stem: '“bank”在“$definition”语境里最接近哪个意思？',
        options: [definition, '另一个义项', '桥梁', '道路'],
        answers: [definition],
      ),
      for (final form in forms) ...[
        LearningQuestion(
          id: '$id.${form.key}',
          type: LearningQuestionType.fillBlank,
          stem: 'The village sits on the ___ of the river.',
          formKey: form.key,
          answers: [form.text],
        ),
        if (form.key == 'base')
          LearningQuestion(
            id: '$id.${form.key}.two',
            type: LearningQuestionType.dictation,
            stem: '听写：${form.label ?? form.key}',
            formKey: form.key,
            answers: [form.text],
          )
        else
          LearningQuestion(
            id: '$id.${form.key}.two',
            type: LearningQuestionType.choice,
            stem: '选择 ${form.label ?? form.key} 的拼写。',
            options: [form.text, 'bank', '另一个词形', '无关词形'],
            formKey: form.key,
            answers: [form.text],
          ),
      ],
    ],
  );
}

/// Imports one v3 pack through the production preview/apply path.
Future<void> _importV3Pack({
  required LearningLibraryRepository library,
  required String packId,
  required List<LearningWord> words,
  String? title,
}) async {
  final preview = await library.previewContentImport(
    LearningContentFile(
      exportedAt: _now,
      packs: [
        LearningPack(
          id: packId,
          version: 1,
          title: title ?? packId,
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: words,
        ),
      ],
    ),
  );
  await library.applyContentImport(ContentImportPlan.fromPreview(preview));
}

/// Imports one additional word, then projects it as an already-reviewed card
/// due now. The production queue generator therefore classifies it as review.
Future<void> _seedDueReviewWord({
  required AppDatabase database,
  required LearningLibraryRepository library,
  required LearningPlan plan,
}) async {
  await _importV3Pack(
    library: library,
    packId: 'test.review.en',
    title: '复习词集',
    words: [_dueReviewWord()],
  );
  final refreshedPlan = await library.savePlan(
    languageCode: plan.languageCode,
    materialIds: [...plan.materialIds, 'test.review.en'],
    dailyNewCount: plan.dailyNewCount,
  );
  final canonical = (await library.matchingWords(refreshedPlan))
      .singleWhere((word) => word.headword == 'orange');
  final existingCards = await database.select(database.learningCards).get();
  final nextCardId = existingCards.isEmpty
      ? 1
      : existingCards
                .map((card) => card.cardId)
                .reduce((a, b) => a > b ? a : b) +
            1;
  await database
      .into(database.learningCards)
      .insert(
        LearningCardRow(
          cardId: nextCardId,
          cardKey: cardKeyFor(plan.id, canonical.key),
          planId: plan.id,
          canonicalWordKey: canonical.key,
          stability: 2.5,
          difficulty: 5,
          dueDate: _now.subtract(const Duration(hours: 1)),
          lastReview: _now.subtract(const Duration(days: 2)),
          elapsedDays: 2,
          scheduledDays: 2,
          reps: 1,
          lapses: 0,
          state: LearningCardState.review.wire,
          createdAt: _now.subtract(const Duration(days: 3)),
          updatedAt: _now.subtract(const Duration(days: 2)),
        ),
      );
}

typedef _LearningCounts = ({
  int packs,
  int plans,
  int words,
  int questions,
  int cards,
  int reviewEvents,
  int attempts,
  int total,
  int learned,
  int mastered,
  int due,
  int completedDays,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late FixedLearningClock clock;
  late QueueDeviceFileGateway gateway;
  late LearningPlan samplePlan;

  setUp(() async {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    clock = FixedLearningClock(_now);
    gateway = QueueDeviceFileGateway();

    final library = LearningLibraryRepository(database, clock: clock);
    await _importV3Pack(
      library: library,
      packId: 'test.sample.en',
      title: '测试词集',
      words: [_fixtureWord()],
    );
    samplePlan = await library.savePlan(
      materialIds: const ['test.sample.en'],
      languageCode: 'en',
      dailyNewCount: 1,
    );
  });

  test('existing JSON import remains unchanged', () async {
    final library = LearningLibraryRepository(database, clock: clock);
    final file = decodeLearningContent(utf8.decode(_businessContentBytes()));
    expect(file.schemaVersion, 4);

    final preview = await library.previewContentImport(file);
    expect(preview.conflicts, isEmpty);
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));

    final pack = await library.loadPack('import.business.en');
    expect(pack, isNotNull);
    expect(
      pack!.words.map((word) => word.headword),
      containsAll(['meeting', 'email']),
    );
    expect(
      pack.words.fold<int>(0, (total, word) => total + word.questions.length),
      6,
    );
    expect(pack.source?.kind, 'pdf');
    expect(await library.loadPack('test.sample.en'), isNotNull);
  });

  testWidgets('study flow still starts after generated import', (tester) async {
    useTallSurface(tester);
    final library = LearningLibraryRepository(database, clock: clock);
    final service = LearningGenerationService(
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial(
          'She commutes to work by train.',
          kind: LearningMaterialKind.pdf,
          fileName: 'commute.pdf',
        ),
      ),
      chunker: const LearningMaterialChunker(targetChars: 20),
      generator: FakeLearningMaterialGenerator(chunkMap: oneWordChunkMap()),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: clock,
    );

    final draft = await service.generate(
      file: PickedDeviceFile(
        fileName: 'commute.pdf',
        bytes: Uint8List.fromList(
          utf8.encode('She commutes to work by train.'),
        ),
      ),
      space: SpaceId.guest(),
      onProgress: (_) {},
    );
    expect(draft.hasFailedChunk, isFalse);
    final preview = await library.previewContentImport(draft.file);
    expect(preview.conflicts, isEmpty);
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    expect(
      (await library.loadPack(draft.file.packs.single.id))!.source!.kind,
      'pdf',
    );

    await library.savePlan(
      materialIds: [draft.file.packs.single.id],
      languageCode: 'en',
      dailyNewCount: 1,
    );

    final app = _appWithOverrides(
      database: database,
      clock: clock,
      gateway: gateway,
      samplePlan: samplePlan,
    );
    addTearDown(app.container.dispose);

    await _pumpReadyApp(tester, app);
    final home = await tester.runAsync(
      () => app.container.read(learningHomeReadyProvider.future),
    );
    expect(home!.matchingWordCount, 1);

    await _startToday(tester, app.container);
    expect(find.text('没记住'), findsNothing);
    expect(find.byKey(const Key('remember-word')), findsOneWidget);
    expect(find.text('记住了'), findsOneWidget);
  });

  testWidgets('airplane-mode learning completes fully offline', (tester) async {
    useTallSurface(tester);
    final app = _appWithOverrides(
      database: database,
      clock: clock,
      gateway: gateway,
      samplePlan: samplePlan,
    );
    addTearDown(app.container.dispose);

    await _pumpReadyApp(tester, app);
    expect(find.text('测试词集'), findsWidgets);
    await _startToday(tester, app.container);
    await _completeOneCardAndQuestion(tester);

    expect(find.text('今日结算'), findsWidgets);
  });

  testWidgets(
    'learner completes new words, then due reviews, then sees finished',
    (tester) async {
      useTallSurface(tester);
      final library = LearningLibraryRepository(database, clock: clock);
      await _seedDueReviewWord(
        database: database,
        library: library,
        plan: samplePlan,
      );
      final app = _appWithOverrides(
        database: database,
        clock: clock,
        gateway: gateway,
        samplePlan: samplePlan,
      );
      addTearDown(app.container.dispose);

      await _pumpReadyApp(tester, app);
      await _startToday(tester, app.container);

      await tester.runAsync(
        app.container.read(learningSessionProvider.notifier).remember,
      );
      await tester.pump();
      await _answerCurrentCorrectly(tester, app.container);

      final afterDictation = await tester.runAsync(
        () =>
            (database.select(database.dailyItems)..where(
                  (row) => row.itemType.equals(DailyItemType.newItem.wire),
                ))
                .getSingle(),
      );
      expect(afterDictation!.learningCorrectCount, 0);
      expect(afterDictation.learningDictationPassedAt, isNotNull);
      expect(afterDictation.status, DailyItemStatus.pending.wire);

      for (var answer = 0; answer < 3; answer++) {
        await _answerCurrentCorrectly(tester, app.container);
      }

      expect(find.text('开始强化复习'), findsOneWidget);
      final newItems = await tester.runAsync(
        () =>
            (database.select(database.dailyItems)..where(
                  (row) => row.itemType.equals(DailyItemType.newItem.wire),
                ))
                .get(),
      );
      expect(newItems, hasLength(1));
      expect(newItems!.single.status, DailyItemStatus.done.wire);
      expect(newItems.single.learningCorrectCount, 3);

      await tester.runAsync(
        app.container.read(learningSessionProvider.notifier).beginReinforcement,
      );
      await tester.pump();
      for (var answer = 0; answer < 2; answer++) {
        await _answerCurrentCorrectly(tester, app.container);
      }

      expect(
        app.container.read(learningSessionProvider).phase,
        LearningSessionPhase.finished,
      );
      expect(find.text('今日结算'), findsWidgets);
      final items = await tester.runAsync(
        () => database.select(database.dailyItems).get(),
      );
      expect(items, hasLength(2));
      expect(
        items!.every((item) => item.status == DailyItemStatus.done.wire),
        isTrue,
      );
      final review = items.singleWhere(
        (item) => item.itemType == DailyItemType.review.wire,
      );
      expect(review.reviewDictationQuestionKey, isNotNull);
      expect(review.reviewOtherQuestionKey, isNotNull);
      expect(review.reviewDictationPassedAt, isNotNull);
      expect(review.reviewOtherPassedAt, isNotNull);
    },
  );

  testWidgets('relaunch resumes persisted new-word counts and review choices', (
    tester,
  ) async {
    useTallSurface(tester);
    final library = LearningLibraryRepository(database, clock: clock);
    await _seedDueReviewWord(
      database: database,
      library: library,
      plan: samplePlan,
    );
    final first = _appWithOverrides(
      database: database,
      clock: clock,
      gateway: gateway,
      samplePlan: samplePlan,
    );

    await _pumpReadyApp(tester, first);
    await _startToday(tester, first.container);
    await tester.runAsync(
      first.container.read(learningSessionProvider.notifier).remember,
    );
    await tester.pump();
    await _answerCurrentCorrectly(tester, first.container);

    final study = StudyRepository(database, clock: clock, library: library);
    final loadedDay = await tester.runAsync(
      () => study.loadOrCreateDay(plan: samplePlan, clock: clock),
    );
    var day = loadedDay!;
    final newItem = day.newItems.single.item;
    expect(newItem.learningCorrectCount, 0);
    expect(newItem.learningDictationPassedAt, isNotNull);

    final reviewView = day.reviewItems.single;
    final dictation = reviewView.word.questions.firstWhere(
      (question) => question.type == LearningQuestionType.dictation,
    );
    final other = reviewView.word.questions.firstWhere(
      (question) => question.type != LearningQuestionType.dictation,
    );
    await tester.runAsync(() async {
      await study.saveReviewQuestion(
        planId: samplePlan.id,
        localDate: day.localDate,
        canonicalWordKey: reviewView.wordKey,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictation.id,
        selectedAt: _now,
      );
      await study.saveReviewQuestion(
        planId: samplePlan.id,
        localDate: day.localDate,
        canonicalWordKey: reviewView.wordKey,
        slot: ReviewQuestionSlot.other,
        canonicalQuestionKey: other.id,
        selectedAt: _now,
      );
    });
    day = (await tester.runAsync(
      () => study.loadOrCreateDay(plan: samplePlan, clock: clock),
    ))!;
    final savedReview = day.reviewItems.single.item;
    final savedDictationKey = savedReview.reviewDictationQuestionKey;
    final savedOtherKey = savedReview.reviewOtherQuestionKey;
    expect(savedDictationKey, isNotNull);
    expect(savedOtherKey, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    first.container.dispose();

    final second = _appWithOverrides(
      database: database,
      clock: clock,
      gateway: gateway,
      samplePlan: samplePlan,
    );
    addTearDown(second.container.dispose);
    await _pumpReadyApp(tester, second);
    await _startToday(tester, second.container);

    final resumed = second.container.read(learningSessionProvider);
    expect(resumed.stage, LearningSessionStage.learning);
    expect(resumed.learningCorrectCount, 0);
    expect(resumed.learningDictationPassed, isTrue);
    expect(resumed.currentItem?.wordKey, newItem.canonicalWordKey);

    final resumedDay = await tester.runAsync(
      () => study.loadOrCreateDay(plan: samplePlan, clock: clock),
    );
    final restoredReview = resumedDay!.reviewItems.single.item;
    expect(restoredReview.reviewDictationQuestionKey, savedDictationKey);
    expect(restoredReview.reviewOtherQuestionKey, savedOtherKey);

    for (var answer = 0; answer < 3; answer++) {
      await _answerCurrentCorrectly(tester, second.container);
    }
    await tester.runAsync(
      second.container
          .read(learningSessionProvider.notifier)
          .beginReinforcement,
    );
    await tester.pump();
    final reinforcement = second.container.read(learningSessionProvider);
    expect({
      savedDictationKey,
      savedOtherKey,
    }, contains(reinforcement.question?.id));
    expect(reinforcement.currentReviewSlot, isNotNull);
  });

  testWidgets('no new words and no due reviews finishes immediately', (
    tester,
  ) async {
    useTallSurface(tester);
    await _clearLearningTables(database);
    final emptyLibrary = LearningLibraryRepository(database, clock: clock);
    await _importV3Pack(
      library: emptyLibrary,
      packId: 'empty.pack',
      words: [_fixtureWord()],
    );
    final emptyPlan = await emptyLibrary.savePlan(
      materialIds: const ['empty.pack'],
      languageCode: 'en',
      dailyNewCount: 1,
    );
    await database.delete(database.canonicalWords).go();
    final app = _appWithOverrides(
      database: database,
      clock: clock,
      gateway: gateway,
      samplePlan: emptyPlan,
    );
    addTearDown(app.container.dispose);

    await _pumpReadyApp(tester, app);
    await _startToday(tester, app.container);

    expect(
      app.container.read(learningSessionProvider).phase,
      LearningSessionPhase.finished,
    );
    expect(find.text('今日结算'), findsWidgets);
    final writes = await tester.runAsync(() async {
      return (
        dailyItems: await database.select(database.dailyItems).get(),
        attempts: await database.select(database.attempts).get(),
        reviewEvents: await database.select(database.reviewEvents).get(),
        progress: await database.select(database.questionProgress).get(),
      );
    });
    expect(writes!.dailyItems, isEmpty);
    expect(writes.attempts, isEmpty);
    expect(writes.reviewEvents, isEmpty);
    expect(writes.progress, isEmpty);
  });

  testWidgets('fixture flow reaches stats and exports a DB snapshot offline', (
    tester,
  ) async {
    useTallSurface(tester);
    final snapshotGateway = _QueueSnapshotGateway();
    final app = _appWithOverrides(
      database: database,
      clock: clock,
      gateway: gateway,
      samplePlan: samplePlan,
      snapshotGateway: snapshotGateway,
      snapshotService: _RecordingSnapshotService(
        database: database,
        gateway: snapshotGateway,
        output: snapshotGateway,
      ),
    );
    addTearDown(app.container.dispose);

    await _pumpReadyApp(tester, app);
    await _startToday(tester, app.container);
    await _completeOneCardAndQuestion(tester);

    await tester.tap(find.byKey(const Key('settlement-stats')));
    await _waitForText(tester, '学习统计');
    await _waitForText(tester, 'apple');
    expect(find.text('学习统计'), findsOneWidget);
    expect(find.text('apple'), findsOneWidget);
    expect(find.text('已学'), findsWidgets);

    await tester.tap(find.text('apple'));
    await _waitForText(tester, '学习历史');
    expect(find.text('apple'), findsWidgets);
    expect(find.text('学习历史'), findsOneWidget);
    expect(find.text('答对'), findsWidgets);
    expect(find.text('记得'), findsWidgets);

    await tester.pageBack();
    await _settle(tester);
    expect(find.text('学习统计'), findsOneWidget);

    await tester.pageBack();
    await _settle(tester);
    expect(find.text('今日结算'), findsWidgets);
    await tester.tap(find.byKey(const Key('settlement-home')));
    await _settle(tester);
    await tester.runAsync(
      () => app.container.read(learningHomeReadyProvider.future),
    );
    await _settle(tester);
    expect(find.text('今日任务已完成'), findsOneWidget);

    await tester.tap(find.text('更多').last);
    await _settle(tester);
    await tester.tap(find.text('数据管理'));
    await _settle(tester);
    await tester.runAsync(
      () => app.container.read(learningResourceMaterialsProvider.future),
    );
    await _settle(tester);

    await tester.tap(find.byKey(const Key('export-config-entry')));
    await _settle(tester);
    expect(find.text('导出配置'), findsOneWidget);

    // Keep this offline flow independent of platform secure storage by
    // exporting a partial snapshot without AI services.
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('export-scope-mode')),
        matching: find.text('部分'),
      ),
    );
    await _settle(tester);

    await tester.tap(find.byKey(const Key('snapshot-section-aiServices')));
    await _settle(tester);

    final exportButton = find.byKey(const Key('export-submit'));
    await tester.ensureVisible(exportButton);
    await tester.tap(exportButton);
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 100; attempt++) {
        if (snapshotGateway.shareCalls > 0) return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await _settle(tester);

    expect(snapshotGateway.shareCalls, 1);
    expect(snapshotGateway.sharedName, startsWith('langrage-snapshot-'));
    expect(snapshotGateway.sharedBytes, isNotNull);
    expect(
      String.fromCharCodes(snapshotGateway.sharedBytes!.sublist(0, 15)),
      'SQLite format 3',
    );
  });

  testWidgets(
    'single plan follows imported learning content and material selection',
    (tester) async {
      useTallSurface(tester, size: const Size(1000, 5000));
      final bytes = _businessContentBytes();
      final importedFile = decodeLearningContent(utf8.decode(bytes));
      expect(importedFile.schemaVersion, 4);
      expect(importedFile.packs.single.title, '商务英语');
      final app = _appWithOverrides(
        database: database,
        clock: clock,
        gateway: gateway,
        samplePlan: samplePlan,
        contentGateway: QueueLearningContentFileGateway(
          files: [
            PickedDeviceFile(
              fileName: 'business-content-v3.json',
              bytes: bytes,
            ),
          ],
        ),
      );
      gateway.jsonFiles.add(
        PickedDeviceFile(fileName: 'business-content-v3.json', bytes: bytes),
      );
      addTearDown(app.container.dispose);

      await _pumpReadyApp(tester, app);
      final before = await tester.runAsync(
        () => app.container.read(learningHomeReadyProvider.future),
      );
      expect(before, isNotNull);
      final originalPlanId = before!.plan.id;
      expect(find.text('学习资料库'), findsNothing);
      expect(find.text('资料库'), findsNothing);

      await _startToday(tester, app.container);
      await _completeOneCardAndQuestion(tester);
      expect(find.text('今日结算'), findsWidgets);

      await tester.tap(find.byKey(const Key('settlement-home')));
      await _settle(tester);
      await tester.runAsync(
        () => app.container.read(learningHomeReadyProvider.future),
      );
      await _settle(tester);

      await tester.tap(find.text('更多').last);
      await _settle(tester);
      await tester.tap(find.text('数据管理'));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('add-resource-material')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('import-resource-material')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('pick-resource-material-file')));
      await _settle(tester);
      await _waitForWidgetKey(tester, 'resource-material-import-preview');
      await tester.tap(
        find.byKey(const Key('confirm-resource-material-import')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const Key('complete-resource-material-import')),
      );
      await _settle(tester);
      expect(find.textContaining('商务英语'), findsOneWidget);

      await tester.pageBack();
      await _settle(tester);
      await tester.tap(find.text('学习').first);
      await _settle(tester);
      await tester.runAsync(
        () => app.container.read(learningHomeReadyProvider.future),
      );
      await _settle(tester);

      await tester.tap(find.text('调整计划'));
      await _settle(tester);
      // The restored material catalog streams in over the next frames; wait
      // for the plan editor before interacting with it.
      await _waitForWidgetKey(tester, 'material-clear');
      await tester.tap(find.byKey(const Key('material-clear')));
      await _settle(tester);
      await tester.tap(
        find.byKey(const Key('material-checkbox-import.business.en')),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const Key('save-learning-plan')));
      final savedPlan = app.container
          .read(learningCurrentPlanProvider)
          .valueOrNull!;
      await _waitForEditorIdle(tester, app.container, savedPlan);
      // Preparation runs after the save commits; wait for the reactive home
      // to propagate the new selection before asserting on it.
      await _waitForHomeChange(
        tester,
        app.container,
        (home) => !_sameStrings(home.plan.materialIds, before.plan.materialIds),
        'home plan material refresh',
      );
      final after = await tester.runAsync(
        () => app.container.read(learningHomeReadyProvider.future),
      );
      await _settle(tester);
      expect(after, isNotNull);
      expect(after!.plan.id, originalPlanId);
      expect(after.plan.materialIds, ['import.business.en']);
      expect(after.matchingWordCount, 2);
      final importedItems = after.today.newItems
          .where(
            (item) => item.word.sources.any(
              (source) => source.packId == 'import.business.en',
            ),
          )
          .toList(growable: false);
      expect(after.today.newItems, hasLength(2));
      expect(importedItems, hasLength(1));
      expect(after.today.completedCount, 1);
      expect(find.text('商务英语'), findsWidgets);
      expect(find.text('2 个词'), findsOneWidget);

      await tester.tap(find.text('调整计划'));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('daily-new-count')), '2');
      await tester.tap(find.byKey(const Key('save-learning-plan')));
      final savedPlan2 = app.container
          .read(learningCurrentPlanProvider)
          .valueOrNull!;
      await _waitForEditorIdle(tester, app.container, savedPlan2);
      await _waitForHomeChange(
        tester,
        app.container,
        (home) => home.today.newItems.length != after.today.newItems.length,
        'quota rebalance',
      );
      final afterQuota = await tester.runAsync(
        () => app.container.read(learningHomeReadyProvider.future),
      );
      await _settle(tester);
      expect(afterQuota, isNotNull);
      final importedQuotaItems = afterQuota!.today.newItems
          .where(
            (item) => item.word.sources.any(
              (source) => source.packId == 'import.business.en',
            ),
          )
          .toList(growable: false);
      expect(afterQuota.today.newItems, hasLength(3));
      expect(importedQuotaItems, hasLength(2));
      expect(
        (await database.select(database.learningCards).get()).length,
        greaterThan(0),
      );
      expect((await database.select(database.learningPacks).get()).length, 2);
      expect(
        (await LearningLibraryRepository(database)
                .loadPack('import.business.en'))!
            .words,
        hasLength(2),
      );
    },
  );

  group('v3 full chain', () {
    test(
      'two senses of one headword stay separate and study independently',
      () async {
        final library = LearningLibraryRepository(database, clock: clock);
        await _importV3Pack(
          library: library,
          packId: 'import.bank-senses.en',
          words: [
            _bankWord(id: 'river', senseKey: 'river-edge', definition: '河岸'),
            _bankWord(
              id: 'financial',
              senseKey: 'financial-institution',
              definition: '金融机构',
            ),
          ],
        );

        final plan = await library.savePlan(
          materialIds: const ['import.bank-senses.en'],
          languageCode: 'en',
          dailyNewCount: 2,
        );
        final study = StudyRepository(database);
        final day = await study.loadOrCreateDay(plan: plan, clock: clock);

        expect(day.newItems, hasLength(2));
        expect(day.newItems.map((item) => item.word.senseKey).toSet(), {
          'river-edge',
          'financial-institution',
        });
        expect(
          day.newItems
              .map((item) => item.word.forms)
              .expand((forms) => forms)
              .map((form) => form.key)
              .toSet(),
          {'base', 'past'},
        );

        // Rating one sense leaves the other sense pending and unreviewed.
        final rated = day.newItems.first;
        final pending = day.newItems.last;
        await study.rate(
          plan: plan,
          canonicalWordKey: rated.word.key,
          rating: LearningRating.good,
          reviewedAt: _now,
          localDate: day.localDate,
        );
        final afterRating = await study.loadOrCreateDay(
          plan: plan,
          clock: clock,
        );
        expect(afterRating.newItems, hasLength(2));
        final ratedView = afterRating.newItems.firstWhere(
          (item) => item.word.key == rated.word.key,
        );
        final pendingView = afterRating.newItems.firstWhere(
          (item) => item.word.key == pending.word.key,
        );
        expect(ratedView.item.ratedAt, _now);
        expect(ratedView.card.reps, 1);
        expect(pendingView.item.ratedAt, isNull);
        expect(pendingView.card.reps, 0);
        expect(
          (await database.select(database.reviewEvents).get())
              .map((row) => row.canonicalWordKey)
              .toSet(),
          {rated.word.key},
        );
      },
    );

    test('same sense from a second source enriches one card', () async {
      final library = LearningLibraryRepository(database, clock: clock);
      await _importV3Pack(
        library: library,
        packId: 'first.pdf',
        words: [
          _bankWord(id: 'river', senseKey: 'river-edge', definition: '河岸'),
        ],
      );
      await _importV3Pack(
        library: library,
        packId: 'second.pdf',
        words: [
          _bankWord(
            id: 'river.again',
            senseKey: 'river-edge',
            definition: '河岸',
            examples: const [
              LearningExample(text: 'The river is wide.'),
              LearningExample(text: 'We crossed the river.'),
            ],
          ),
        ],
      );

      final plan = await library.savePlan(
        materialIds: const ['first.pdf', 'second.pdf'],
        languageCode: 'en',
        dailyNewCount: 1,
      );
      final words = await library.matchingWords(plan);
      expect(words, hasLength(1));
      final merged = words.single;
      expect(merged.senseKey, 'river-edge');
      expect(merged.sources.map((source) => source.packId).toSet(), {
        'first.pdf',
        'second.pdf',
      });
      expect(merged.examples, hasLength(2));
      expect(merged.forms.map((form) => form.key).toSet(), {'base', 'past'});
      // Canonicalization merges identical source questions; this is the raw
      // library view, not the learning session's study projection.
      expect(merged.questions.where((q) => q.formKey == null), hasLength(1));
      expect(merged.questions.where((q) => q.formKey == 'base'), hasLength(2));
      expect(merged.questions.where((q) => q.formKey == 'past'), hasLength(2));

      final study = StudyRepository(database);
      final day = await study.loadOrCreateDay(plan: plan, clock: clock);
      expect(day.newItems, hasLength(1));
      final studyQuestions = filterStudyQuestions(day.newItems.single.word)
          .questions;
      for (final question in studyQuestions) {
        final result = await study.submitAnswer(
          plan: plan,
          canonicalWordKey: day.newItems.single.word.key,
          canonicalQuestionKey: question.id,
          localDate: day.localDate,
          answerText: question.type == LearningQuestionType.choice
              ? null
              : question.answers.first,
          optionIndex: question.type == LearningQuestionType.choice
              ? question.options.indexOf(question.answers.first)
              : null,
          answeredAt: _now,
        );
        expect(result.questionPassed, isTrue);
      }
      await study.rate(
        plan: plan,
        canonicalWordKey: day.newItems.single.word.key,
        rating: LearningRating.good,
        reviewedAt: _now,
        localDate: day.localDate,
      );
      final settled = await study.loadOrCreateDay(plan: plan, clock: clock);
      expect(settled.newItems.single.item.status, DailyItemStatus.done);
      expect(settled.newItems.single.item.ratedAt, _now);
      expect(settled.isComplete, isTrue);
    });
  });

  test('backup round-trip restores packs, plans, cards, and stats', () async {
    final library = LearningLibraryRepository(database, clock: clock);
    final study = StudyRepository(database);
    final stats = LearningStatsRepository(database, clock: clock);

    final plan = (await library.currentPlan())!;
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final word = day.newItems.single.word;
    await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: _now,
    );
    for (final question in word.questions) {
      await study.submitAnswer(
        plan: plan,
        canonicalWordKey: word.key,
        canonicalQuestionKey: question.id,
        localDate: day.localDate,
        answerText: question.type == LearningQuestionType.choice
            ? null
            : question.answers.first,
        optionIndex: question.type == LearningQuestionType.choice
            ? question.options.indexOf(question.answers.first)
            : null,
        answeredAt: _now,
      );
    }

    final before = await _counts(database, stats, plan);
    expect(before.learned, 1);
    expect(before.completedDays, 1);

    final backupService = LearningBackupService(
      database: database,
      gateway: gateway,
      studyRepository: study,
      clock: clock,
      appVersion: 'task-14-test',
    );
    final bytes = await backupService.exportBackup(now: _now);
    final backup = decodeLearningBackup(utf8.decode(bytes));
    expect(backup.packs, hasLength(1));
    expect(backup.plans, hasLength(1));

    await _clearLearningTables(database);
    expect((await database.select(database.learningPacks).get()), isEmpty);
    expect((await database.select(database.learningPlans).get()), isEmpty);

    await backupService.restore(backup: backup, mode: RestoreMode.replaceAll);

    final after = await _counts(database, stats, plan);
    expect(after, before);
    expect((await library.currentPlan())!.id, plan.id);
    expect(gateway.shareCalls, 1);
    expect(gateway.sharedName, startsWith('langrage-learning-backup-'));
  });
}

({Widget widget, ProviderContainer container}) _appWithOverrides({
  required AppDatabase database,
  required FixedLearningClock clock,
  required DeviceFileGateway gateway,
  required LearningPlan samplePlan,
  SnapshotFileGateway? snapshotGateway,
  DatabaseSnapshotService? snapshotService,
  LearningContentFileGateway? contentGateway,
}) {
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(database),
      learningClockProvider.overrideWithValue(clock),
      deviceFileGatewayProvider.overrideWithValue(gateway),
      if (snapshotGateway != null)
        snapshotFileGatewayProvider.overrideWithValue(snapshotGateway),
      if (snapshotService != null)
        databaseSnapshotServiceProvider.overrideWithValue(snapshotService),
      if (contentGateway != null)
        learningContentFileGatewayProvider.overrideWithValue(contentGateway),
      // The fixture creates a normal imported source and plan. Widget tests
      // override bootstrap so they do not depend on platform asset reads.
      learningBootstrapProvider.overrideWith((ref) async {}),
      learningCatalogLanguagesProvider.overrideWith(
        (ref) => Stream.value(const <LearningLanguage>[
          LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
        ]),
      ),
      localAiBootstrapProvider.overrideWith(
        (ref) async => const LocalRecoveryReport(
          interruptedMessages: 0,
          missingAudioSegments: 0,
          removedOrphanFiles: 0,
        ),
      ),
      wordPronouncerProvider.overrideWithValue(_NoopWordPronouncer()),
    ],
  );
  return (
    widget: UncontrolledProviderScope(
      container: container,
      child: const FirstSentenceApp(),
    ),
    container: container,
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var frame = 0; frame < 8; frame++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpReadyApp(
  WidgetTester tester,
  ({Widget widget, ProviderContainer container}) app,
) async {
  await tester.pumpWidget(app.widget);
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 100; attempt++) {
      if (!app.container.read(learningHomeProvider).isLoading) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    throw StateError('The learning home did not become ready.');
  });
  await _settle(tester);
}

Future<void> _startToday(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.tap(find.text('开始今日任务'));
  await tester.pump();
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 100; attempt++) {
      final phase = container.read(learningSessionProvider).phase;
      if (phase != LearningSessionPhase.idle &&
          phase != LearningSessionPhase.loading) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('The study session did not start.');
  });
  await tester.pump();
}

Future<void> _completeOneCardAndQuestion(WidgetTester tester) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(LearningSessionScreen)),
  );
  final controller = container.read(learningSessionProvider.notifier);
  await tester.runAsync(controller.remember);
  await tester.pump();

  for (var tick = 0; tick < 20; tick++) {
    if (find.byKey(const Key('settlement-stats')).evaluate().isNotEmpty ||
        find.byKey(const Key('settlement-home')).evaluate().isNotEmpty) {
      return;
    }
    final state = container.read(learningSessionProvider);
    if (state.question != null &&
        state.phase == LearningSessionPhase.answering) {
      await _answerCurrentCorrectly(tester, container);
      continue;
    }
    if (state.phase == LearningSessionPhase.transitioning) {
      await tester.runAsync(
        container.read(learningSessionProvider.notifier).beginReinforcement,
      );
      await tester.pump();
      continue;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }

  if (find.byKey(const Key('settlement-stats')).evaluate().isNotEmpty ||
      find.byKey(const Key('settlement-home')).evaluate().isNotEmpty) {
    return;
  }
  fail('The local sample card did not reach settlement.');
}

/// Answers whichever two-phase question is visible using the persisted
/// controller state, so choice/text slots are handled without depending on the
/// scheduler's random order.
Future<void> _answerCurrentCorrectly(
  WidgetTester tester,
  ProviderContainer container,
) async {
  final state = container.read(learningSessionProvider);
  final question = state.question;
  expect(question, isNotNull);
  final optionIndex = question!.type == LearningQuestionType.choice
      ? question.options.indexWhere(
          (option) => question.answers.any(
            (answer) =>
                answer.trim().toLowerCase() == option.trim().toLowerCase(),
          ),
        )
      : null;
  if (optionIndex != null) {
    expect(optionIndex, isNot(-1));
  }
  await tester.runAsync(
    () => container
        .read(learningSessionProvider.notifier)
        .answer(
          text: question.type == LearningQuestionType.choice
              ? null
              : question.answers.first,
          optionIndex: optionIndex,
        ),
  );
  await tester.pump();
  expect(
    container.read(learningSessionProvider).wrongAnswer,
    isFalse,
    reason: 'Fixture answer ${question.answers.first} should be correct.',
  );
}

Future<void> _waitForWidgetKey(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  for (var attempt = 0; attempt < 100; attempt++) {
    if (finder.evaluate().isNotEmpty) {
      await _settle(tester);
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  fail('Did not find widget with key: $key');
}

Future<void> _waitForEditorIdle(
  WidgetTester tester,
  ProviderContainer container,
  LearningPlan plan,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    final editor = container.read(learningPlanEditorProvider(plan).notifier);
    if (!editor.state.busy) {
      await tester.pump();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  fail('Plan editor did not finish saving.');
}

Future<void> _waitForHomeChange(
  WidgetTester tester,
  ProviderContainer container,
  bool Function(LearningHomeData home) changed,
  String description,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    final home = container.read(learningHomeProvider).valueOrNull;
    if (home != null && changed(home)) {
      await tester.pump();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  fail('Timed out waiting for $description.');
}

bool _sameStrings(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<void> _waitForText(WidgetTester tester, String text) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (find.text(text).evaluate().isNotEmpty) {
      await _settle(tester);
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  fail('Did not find text: $text');
}

Future<_LearningCounts> _counts(
  AppDatabase database,
  LearningStatsRepository stats,
  LearningPlan plan,
) async {
  final overview = await stats.overviewForPlan(plan);
  return (
    packs: (await database.select(database.learningPacks).get()).length,
    plans: (await database.select(database.learningPlans).get()).length,
    words: (await database.select(database.sourceWords).get()).length,
    questions:
        (await database.select(database.canonicalQuestions).get()).length,
    cards: (await database.select(database.learningCards).get()).length,
    reviewEvents: (await database.select(database.reviewEvents).get()).length,
    attempts: (await database.select(database.attempts).get()).length,
    total: overview.totalCount,
    learned: overview.learnedCount,
    mastered: overview.masteredCount,
    due: overview.dueCount,
    completedDays: overview.completedDayCount,
  );
}

Future<void> _clearLearningTables(AppDatabase database) async {
  await database.transaction(() async {
    await database.delete(database.attempts).go();
    await database.delete(database.questionProgress).go();
    await database.delete(database.dailyItems).go();
    await database.delete(database.reviewEvents).go();
    await database.delete(database.learningCards).go();
    await database.delete(database.learningPlans).go();
    await database.delete(database.canonicalWordSources).go();
    await database.delete(database.canonicalQuestions).go();
    await database.delete(database.canonicalWords).go();
    await database.delete(database.sourceWords).go();
    await database.delete(database.learningPacks).go();
  });
}

final class _NoopWordPronouncer implements WordPronouncer {
  @override
  Future<WordPronunciationResult> speak(
    String text, {
    String? languageCode,
  }) async =>
      const WordPronunciationResult(status: WordPronunciationStatus.played);

  @override
  Future<void> stop() async {}
}
