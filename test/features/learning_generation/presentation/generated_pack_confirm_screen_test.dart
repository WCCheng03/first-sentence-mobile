import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide VoiceProfile, ConversationRole;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_review_diff.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/generated_pack_confirm_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_issue_text.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/generated_pack_import_conflict_sheet.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/generated_pack_review_diff_sheet.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/generated_skipped_units_sheet.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/pack_metadata_sheet.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_background_fakes.dart';
import '../../../support/learning_generation_fakes.dart';

LearningWord _word({
  required String id,
  required String headword,
  int questionCount = 3,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    definitions: ['$headword 的第一条释义'],
    senseKey: 'sense-$id',
    forms: [LearningForm(key: 'base', text: headword)],
    questions: [
      for (var index = 0; index < questionCount; index++)
        LearningQuestion(
          id: 'q.$id.$index',
          wordId: id,
          type: LearningQuestionType.choice,
          stem: '选择 $headword 的正确释义 $index',
          answers: const ['正确释义'],
          options: const ['正确释义', '干扰释义'],
        ),
      // The base form needs two playable questions to pass v3 validation.
      LearningQuestion(
        id: '$id.base.fill',
        wordId: id,
        type: LearningQuestionType.fillBlank,
        stem: 'Complete: ___ in the city.',
        answers: [headword],
        formKey: 'base',
      ),
      LearningQuestion(
        id: '$id.base.dictation',
        wordId: id,
        type: LearningQuestionType.dictation,
        stem: '听写这个单词。',
        answers: [headword],
        formKey: 'base',
      ),
    ],
  );
}

final LearningWord commute = _word(id: 'w.commute', headword: 'commute');
final LearningWord reservation = _word(
  id: 'w.reservation',
  headword: 'reservation',
);

List<LearningWord> get manyWords => [
  for (var index = 0; index < 60; index++)
    _word(id: 'w.$index', headword: 'word$index', questionCount: 1),
];

final List<SkippedGeneratedWord> skippedWordsFixture = [
  const SkippedGeneratedWord(
    headword: 'commute',
    chunkIndex: 1,
    stage: LearningGenerationStage.generating,
    reason: WordSkipReason.questionCoverageInvalid,
  ),
  const SkippedGeneratedWord(
    headword: 'reservation',
    chunkIndex: 2,
    stage: LearningGenerationStage.generating,
    reason: WordSkipReason.coreInvalid,
  ),
];

class _GatedBackfillService extends FakeLearningGenerationBackgroundService {
  final Completer<void> startGate = Completer<void>();

  @override
  Future<void> start(String taskId) async {
    await startGate.future;
    await super.start(taskId);
  }
}

LearningGenerationTaskSnapshot _readyGapSnapshot() {
  return fakeTaskSnapshot(
    phase: LearningGenerationTaskPhase.ready,
    completedChunks: 2,
    totalChunks: 2,
    activeChunks: 0,
  ).copyWith(skippedWords: skippedWordsFixture);
}

class _FakeConfirmController extends LearningGenerationController {
  _FakeConfirmController(AppDatabase database)
    : super(
        service: LearningGenerationService(
          reader: FakeLearningMaterialReader(
            extracted: fakeExtractedMaterial(
              'She commutes by train. I have a reservation.',
            ),
          ),
          chunker: const LearningMaterialChunker(),
          generator: FakeLearningMaterialGenerator(),
          merger: GeneratedPackMerger(
            library: FakeLearningLibraryRepository(database),
          ),
          uuid: SequentialUuid(),
          clock: FixedLearningClock(DateTime.utc(2026, 10, 27)),
        ),
        library: FakeLearningLibraryRepository(database),
        onLibraryChanged: () {},
      );

  PackMetadataEdit? updatedMetadata;
  int? updatedWordIndex;
  LearningWord? updatedWord;
  int? deletedWordIndex;
  int? reReviewedIndex;
  int flushDraftCalls = 0;
  int discardCalls = 0;
  int reReviewCalls = 0;
  bool reReviewFails = false;
  Object? flushError;

  FakeLearningLibraryRepository get fakeLibrary =>
      library as FakeLearningLibraryRepository;
  @override
  void updateWord(int wordIndex, LearningWord word) {
    updatedWordIndex = wordIndex;
    updatedWord = word;
  }

  @override
  void deleteWord(int wordIndex) {
    deletedWordIndex = wordIndex;
  }

  @override
  Future<void> reReviewWord(int wordIndex) async {
    reReviewCalls++;
    reReviewedIndex = wordIndex;
    if (reReviewFails) {
      state = state.copyWith(
        draftFailure: LearningGenerationFailureKind.network,
        busy: false,
      );
      return;
    }
    state = state.copyWith(clearDraftFailure: true, busy: false);
  }

  @override
  Future<void> flushDraft() async {
    flushDraftCalls++;
    final error = flushError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> discard() async {
    discardCalls++;
  }

  @override
  void updatePackMetadata({
    String? title,
    String? description,
    LearningLanguage? language,
    String? sourceFileName,
  }) {
    updatedMetadata = PackMetadataEdit(
      title: title ?? '',
      description: description ?? '',
      language: language ?? const LearningLanguage(code: 'ja', name: '日语'),
      sourceFileName: sourceFileName,
    );
  }
}

Widget confirmHarness({
  List<LearningWord>? words,
  List<LearningValidationError> validationIssues = const [],
  int reviewChangedCount = 1,
  List<WordReviewDiff> reviewDiffs = const [],
  List<SkippedGeneratedWord> skippedWords = const [],
  List<SkippedGeneratedChunk> skippedChunks = const [],
  FakeLearningGenerationTaskController? taskController,
}) {
  final database = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(database.close);
  final controller = _FakeConfirmController(database);
  final packWords = words ?? [commute, reservation];
  final sourceText = 'She commutes by train. I have a reservation.';
  controller.state = LearningGenerationState(
    phase: LearningGenerationPhase.ready,
    draft: LearningGenerationDraft(
      source: fakeExtractedMaterial(sourceText),
      chunks: [LearningMaterialChunk(index: 0, text: sourceText)],
      reviewedChunks: const [],
      file: LearningContentFile(
        exportedAt: DateTime.utc(2026, 10, 27),
        packs: [
          LearningPack(
            id: 'pack.generated',
            version: 1,
            title: '生成资料包',
            description: '用于确认页测试',
            language: const LearningLanguage(code: 'ja', name: '日语'),
            words: packWords,
            contentHash: '',
            source: const LearningSourceMetadata(
              kind: 'txt',
              fileName: 'notes.txt',
            ),
          ),
        ],
      ),
      notices: const [],
      wordChunkIndex: {for (final word in packWords) word.id: 0},
      reviewChangedCount: reviewChangedCount,
      skippedWords: skippedWords,
      skippedChunks: skippedChunks,
    ),
    validationIssues: validationIssues,
    reviewChangedCount: reviewChangedCount,
    reviewDiffs: reviewDiffs,
  );
  final router = GoRouter(
    initialLocation: '/learning/generate/confirm',
    routes: [
      GoRoute(
        path: '/learning/generate/confirm',
        builder: (_, __) => const GeneratedPackConfirmScreen(),
      ),
      GoRoute(
        path: '/learning/generate/success',
        builder: (_, __) => const Scaffold(body: Text('导入成功页')),
      ),
      GoRoute(
        path: '/learning/generate',
        builder: (_, __) => const Scaffold(body: Text('来源页')),
      ),
      GoRoute(
        path: '/learning/data',
        builder: (_, __) => const Scaffold(body: Text('数据管理页')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      learningGenerationControllerProvider.overrideWith((ref) => controller),
      learningGenerationTaskControllerProvider.overrideWith(
        (ref) => taskController ?? FakeLearningGenerationTaskController(),
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

FakeLearningGenerationTaskController _taskControllerOf(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(GeneratedPackConfirmScreen)),
  );
  return container.read(learningGenerationTaskControllerProvider.notifier)
      as FakeLearningGenerationTaskController;
}

_FakeConfirmController _controllerOf(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(GeneratedPackConfirmScreen)),
  );
  return container.read(learningGenerationControllerProvider.notifier)
      as _FakeConfirmController;
}

void main() {
  testWidgets('confirmation shows skipped count and backfill action', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness(skippedWords: skippedWordsFixture));
    await tester.pump();

    expect(find.byKey(const Key('skipped-words-banner')), findsOneWidget);
    expect(find.text('已跳过 2 个词'), findsOneWidget);
    expect(find.byKey(const Key('view-skipped-units')), findsOneWidget);
    expect(find.byKey(const Key('retry-skipped-words')), findsOneWidget);
  });

  testWidgets('skipped sheet lists words and failure stages', (tester) async {
    await tester.pumpWidget(
      confirmHarness(
        skippedWords: skippedWordsFixture,
        skippedChunks: const [
          SkippedGeneratedChunk(
            chunkIndex: 2,
            stage: LearningGenerationStage.extracting,
            reason: defaultSkippedChunkReason,
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('view-skipped-units')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(GeneratedSkippedUnitsSheet),
        matching: find.text('已跳过 2 个词'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(GeneratedSkippedUnitsSheet),
        matching: find.text('commute'),
      ),
      findsOneWidget,
    );
    expect(find.text('题目覆盖不足'), findsWidgets);
    expect(
      find.descendant(
        of: find.byType(GeneratedSkippedUnitsSheet),
        matching: find.text('提取内容不足'),
      ),
      findsOneWidget,
    );
    expect(find.text('第 3 段'), findsOneWidget);
    final headword = tester.widget<Text>(
      find.descendant(
        of: find.byType(GeneratedSkippedUnitsSheet),
        matching: find.text('commute'),
      ),
    );
    expect(headword.maxLines, 1);
    expect(headword.overflow, TextOverflow.ellipsis);
    expect(find.textContaining('packs['), findsNothing);
  });

  testWidgets('chunk-only gaps expose the summary and backfill action', (
    tester,
  ) async {
    final chunks = const [
      SkippedGeneratedChunk(
        chunkIndex: 1,
        stage: LearningGenerationStage.extracting,
        reason: defaultSkippedChunkReason,
      ),
    ];
    final taskController = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.ready,
        completedChunks: 1,
        totalChunks: 2,
        activeChunks: 0,
      ).copyWith(skippedChunks: chunks),
    );
    await tester.pumpWidget(
      confirmHarness(
        skippedChunks: chunks,
        taskController: taskController,
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('skipped-words-banner')), findsOneWidget);
    expect(find.text('已跳过 1 段'), findsOneWidget);
    expect(find.byKey(const Key('retry-skipped-words')), findsOneWidget);

    await tester.tap(find.byKey(const Key('retry-skipped-words')));
    await tester.pumpAndSettle();

    expect(find.text('补生成跳过的词？'), findsOneWidget);
    expect(find.textContaining('生成跳过的 1 段'), findsOneWidget);
    expect(find.textContaining('0 个词'), findsNothing);
  });

  testWidgets('backfill asks for model-cost confirmation and keeps the draft', (
    tester,
  ) async {
    final background = _GatedBackfillService();
    final taskController = FakeLearningGenerationTaskController(
      backgroundService: background,
      initialSnapshot: _readyGapSnapshot(),
    );
    await tester.pumpWidget(
      confirmHarness(
        skippedWords: skippedWordsFixture,
        taskController: taskController,
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('retry-skipped-words')));
    await tester.pumpAndSettle();

    expect(find.text('补生成跳过的词？'), findsOneWidget);
    expect(find.textContaining('生成跳过的 2 个词'), findsOneWidget);
    expect(find.textContaining('可能产生费用'), findsOneWidget);
    expect(background.startedTaskIds, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, '重新生成'));
    await tester.pumpAndSettle();

    expect(find.text('commute'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.byKey(const Key('retry-skipped-words')),
    );
    expect(button.onPressed, isNull);
    final importButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认导入'),
    );
    expect(importButton.onPressed, isNotNull);

    background.startGate.complete();
    await tester.pumpAndSettle();
    expect(background.startedTaskIds, ['learning.test']);
  });

  testWidgets('cancelling backfill leaves the draft untouched', (tester) async {
    final background = FakeLearningGenerationBackgroundService();
    final taskController = FakeLearningGenerationTaskController(
      backgroundService: background,
      initialSnapshot: _readyGapSnapshot(),
    );
    await tester.pumpWidget(
      confirmHarness(
        skippedWords: skippedWordsFixture,
        taskController: taskController,
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('retry-skipped-words')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(background.startedTaskIds, isEmpty);
    expect(find.text('commute'), findsOneWidget);
  });

  testWidgets('confirmation without skipped words omits the banner', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    expect(find.byKey(const Key('skipped-words-banner')), findsNothing);
    expect(find.byKey(const Key('retry-skipped-words')), findsNothing);
  });

  testWidgets('corrupt draft fallback shows a safe restore notice', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    // Drive the real restore path: the task controller calls restoreDraft
    // with the backup flag after the encrypted work draft was unreadable.
    controller.restoreDraft(
      LearningGenerationDraft(
        source: fakeExtractedMaterial('restored source'),
        chunks: const [
          LearningMaterialChunk(index: 0, text: 'restored source'),
        ],
        reviewedChunks: const [],
        file: LearningContentFile(
          exportedAt: DateTime.utc(2026, 10, 27),
          packs: [
            LearningPack(
              id: 'pack.restored',
              version: 1,
              title: '恢复的资料包',
              language: const LearningLanguage(code: 'ja', name: '日语'),
              words: const [],
            ),
          ],
        ),
        notices: const [],
        wordChunkIndex: const {},
        reviewChangedCount: 0,
      ),
      draftRestoredFromBackup: true,
    );
    await tester.pump();

    expect(controller.state.draftRestoredFromBackup, isTrue);
    expect(find.textContaining('工作草稿损坏'), findsOneWidget);
    expect(find.textContaining('已恢复为最近的有效版本'), findsOneWidget);
  });
  testWidgets('confirmation page lists all words without domain filters', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness(words: [commute, reservation]));
    await tester.pump();

    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('交通'), findsNothing);
    expect(find.text('住宿'), findsNothing);
    expect(find.text('commute'), findsOneWidget);
    expect(find.text('reservation'), findsOneWidget);
  });

  testWidgets('confirmation page shows counts and auto review banner', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness(words: [commute, reservation]));
    await tester.pump();

    expect(find.text('2'), findsWidgets);
    expect(find.text('自动校对修改了 1 个词'), findsOneWidget);
    expect(find.text('10 道题'), findsOneWidget);
  });

  testWidgets('confirmation page uses a lazy list', (tester) async {
    await tester.pumpWidget(confirmHarness(words: manyWords));
    await tester.pump();

    expect(find.byKey(const Key('generated-word-list')), findsOneWidget);
    // Lazy list only materializes rows near the viewport.
    expect(find.text('word59'), findsNothing);
  });

  testWidgets('validation failure disables import and shows error count', (
    tester,
  ) async {
    await tester.pumpWidget(
      confirmHarness(
        validationIssues: [
          const LearningValidationError(
            path: 'packs[0].words[1].questions[0]',
            message: '问题缺少答案',
          ),
        ],
      ),
    );
    await tester.pump();

    expect(find.textContaining('本地校验未通过'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认导入'),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('error list jumps to the affected word', (tester) async {
    await tester.pumpWidget(
      confirmHarness(
        validationIssues: [
          const LearningValidationError(
            path: 'packs[0].words[1].questions[0]',
            message: '问题缺少答案',
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.text('查看问题'));
    await tester.pumpAndSettle();
    expect(find.textContaining('问题缺少答案'), findsOneWidget);

    await tester.tap(find.textContaining('问题缺少答案'));
    await tester.pumpAndSettle();
    expect(find.text('reservation'), findsOneWidget);
  });

  testWidgets('error list shows readable location and copies every issue', (
    tester,
  ) async {
    final clipboardWrites = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final arguments = call.arguments as Map<Object?, Object?>;
        clipboardWrites.add(arguments['text']! as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    const issue = LearningValidationError(
      path: 'packs[0].words[1].questions[0]',
      message: '问题缺少答案',
    );

    await tester.pumpWidget(confirmHarness(validationIssues: [issue]));
    await tester.pump();
    await tester.tap(find.text('查看问题'));
    await tester.pumpAndSettle();

    expect(
      find.text(readableLearningIssueLocation(issue.path)),
      findsOneWidget,
    );
    expect(find.text('问题缺少答案'), findsOneWidget);
    expect(find.text(issue.path), findsOneWidget);

    await tester.tap(find.text('复制全部问题'));
    await tester.pumpAndSettle();

    expect(clipboardWrites, hasLength(1));
    expect(clipboardWrites.single, contains('问题缺少答案'));
    expect(clipboardWrites.single, contains(issue.path));
  });

  testWidgets('pack metadata sheet edits title language and filename', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.byKey(const Key('edit-pack-metadata')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pack-title-field')), '新标题');
    await tester.enterText(
      find.byKey(const Key('pack-language-code-field')),
      'en',
    );
    await tester.enterText(find.byKey(const Key('pack-source-file-field')), '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final controller = _controllerOf(tester);
    expect(controller.updatedMetadata?.title, '新标题');
    expect(controller.updatedMetadata?.language.code, 'en');
    expect(controller.updatedMetadata?.sourceFileName, isEmpty);
  });

  testWidgets('same-file warning is visible', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    expect(find.textContaining('再次生成同一文件会新增资料包'), findsOneWidget);
  });
  testWidgets('back saves the draft instead of discarding it', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    expect(controller.state.draft, isNotNull);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(controller.flushDraftCalls, 1);
    expect(controller.discardCalls, 0);
    expect(find.textContaining('草稿已保存'), findsOneWidget);
    expect(find.text('来源页'), findsOneWidget);
    expect(controller.state.draft, isNotNull);
  });

  testWidgets('save failure on back blocks the exit and offers a choice', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    controller.flushError = StateError('save failed');

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.textContaining('草稿保存失败'), findsOneWidget);
    expect(find.text('重试保存'), findsOneWidget);
    expect(find.text('放弃草稿'), findsOneWidget);
    expect(find.text('来源页'), findsNothing);

    await tester.tap(find.text('放弃草稿'));
    await tester.pumpAndSettle();

    // Discarding a draft is destructive and needs a second confirmation that
    // routes through the task controller discard.
    expect(controller.discardCalls, 0);
    final taskController = _taskControllerOf(tester);
    expect(taskController.discardCalls, 0);
    expect(find.text('放弃草稿？'), findsOneWidget);
    expect(find.textContaining('将删除原文、分段和模型结果'), findsOneWidget);

    await tester.tap(find.text('确认放弃'));
    await tester.pumpAndSettle();

    expect(taskController.discardCalls, 1);
    expect(controller.discardCalls, 1);
    expect(find.text('来源页'), findsOneWidget);
  });

  testWidgets('discarding a draft can be cancelled in the second dialog', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    controller.flushError = StateError('save failed');

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃草稿'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(controller.discardCalls, 0);
    expect(_taskControllerOf(tester).discardCalls, 0);
    expect(find.textContaining('草稿保存失败'), findsOneWidget);
  });

  testWidgets('save failure retry saves and then leaves', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    controller.flushError = StateError('save failed');

    await tester.pageBack();
    await tester.pumpAndSettle();
    controller.flushError = null;

    await tester.tap(find.text('重试保存'));
    await tester.pumpAndSettle();

    expect(controller.discardCalls, 0);
    expect(find.textContaining('草稿已保存'), findsOneWidget);
    expect(find.text('来源页'), findsOneWidget);
  });

  testWidgets('re-review failure shows an inline draft failure and retry', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    controller.reReviewFails = true;

    await tester.tap(find.text('commute'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('re-review-word')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新校对'));
    await tester.pumpAndSettle();

    expect(
      controller.state.draftFailure,
      LearningGenerationFailureKind.network,
    );
    expect(find.textContaining('重新校对失败'), findsOneWidget);
    expect(find.textContaining('网络连接失败'), findsOneWidget);
    expect(find.text('重试校对'), findsOneWidget);

    controller.reReviewFails = false;
    await tester.tap(find.text('重试校对'));
    await tester.pumpAndSettle();

    expect(controller.reReviewCalls, 2);
    expect(controller.state.draftFailure, isNull);
    expect(find.textContaining('重新校对失败'), findsNothing);
  });

  testWidgets('review diff sheet lists changed words and fields', (
    tester,
  ) async {
    await tester.pumpWidget(
      confirmHarness(
        reviewDiffs: [
          WordReviewDiff(
            wordId: 'w.commute',
            headword: 'commute',
            changedFields: const ['definitions', 'examples'],
            before: const {
              'definitions': ['去上班'],
            },
            after: const {
              'definitions': ['去上班；通勤'],
            },
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.text('查看校对差异'));
    await tester.pumpAndSettle();

    expect(find.text('校对差异'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GeneratedPackReviewDiffSheet),
        matching: find.text('commute'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('释义、例句'), findsOneWidget);
  });

  testWidgets('import button imports through the controller', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    final controller = _controllerOf(tester);
    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();

    expect(controller.fakeLibrary.previewCalls, 1);
    expect(controller.fakeLibrary.applyCalls, 1);
    expect(controller.state.phase, LearningGenerationPhase.success);
    expect(controller.state.importSummary, isNotNull);
    expect(controller.state.importSummary!.packId, 'pack.generated');
    // The draft is kept until the success screen leaves.
    expect(controller.state.draft, isNotNull);
    expect(controller.discardCalls, 0);
    expect(find.text('导入成功页'), findsOneWidget);
  });

  testWidgets('import success does not auto-redirect on a timer', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('导入成功页'), findsOneWidget);
    expect(find.text('数据管理页'), findsNothing);
    expect(find.textContaining('草稿已保存'), findsNothing);
  });

  testWidgets('conflict flow shows the sheet and applies choices', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    final pack = controller.state.draft!.file.packs.single;
    controller.fakeLibrary.preview = ContentImportPreview(
      file: controller.state.draft!.file,
      conflicts: [
        PackImportConflict(
          pack: pack,
          existing: null,
          hasProgress: false,
          isBuiltin: false,
          allowedChoices: const {
            PackConflictChoice.replace,
            PackConflictChoice.keepBoth,
            PackConflictChoice.skip,
          },
        ),
      ],
    );

    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();

    expect(
      controller.state.phase,
      LearningGenerationPhase.awaitingImportConflicts,
    );
    expect(
      find.byKey(const Key('generated-import-conflict-sheet')),
      findsOneWidget,
    );
    expect(controller.fakeLibrary.applyCalls, 0);

    await tester.tap(find.byKey(Key('import-conflict-${pack.id}-replace')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-import-conflicts')));
    await tester.pumpAndSettle();

    expect(
      controller.fakeLibrary.lastChoices[pack.id],
      PackConflictChoice.replace,
    );
    expect(controller.state.phase, LearningGenerationPhase.success);
    await tester.pumpAndSettle();
    expect(find.text('导入成功页'), findsOneWidget);
  });

  testWidgets('dismissing the conflict sheet returns to a retryable import', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    final pack = controller.state.draft!.file.packs.single;
    controller.fakeLibrary.preview = ContentImportPreview(
      file: controller.state.draft!.file,
      conflicts: [
        PackImportConflict(
          pack: pack,
          existing: null,
          hasProgress: false,
          isBuiltin: false,
          allowedChoices: const {
            PackConflictChoice.replace,
            PackConflictChoice.keepBoth,
            PackConflictChoice.skip,
          },
        ),
      ],
    );

    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    expect(
      controller.state.phase,
      LearningGenerationPhase.awaitingImportConflicts,
    );

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    expect(controller.state.phase, LearningGenerationPhase.ready);
    final importButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认导入'),
    );
    expect(importButton.onPressed, isNotNull);
  });

  testWidgets('reset-and-replace requires explicit confirmation', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    final pack = controller.state.draft!.file.packs.single;
    controller.fakeLibrary.preview = ContentImportPreview(
      file: controller.state.draft!.file,
      conflicts: [
        PackImportConflict(
          pack: pack,
          existing: LearningPackSummary(
            id: pack.id,
            title: pack.title,
            languageCode: pack.language.code,
            languageName: pack.language.name,
            wordCount: pack.words.length,
            questionCount: pack.words.fold<int>(
              0,
              (count, word) => count + word.questions.length,
            ),
            isBuiltin: false,
            contentHash: pack.contentHash,
            createdAt: DateTime.utc(2026, 10, 26),
            updatedAt: DateTime.utc(2026, 10, 26),
          ),
          hasProgress: true,
          isBuiltin: false,
          allowedChoices: const {
            PackConflictChoice.resetAndReplace,
            PackConflictChoice.keepBoth,
            PackConflictChoice.skip,
          },
        ),
      ],
    );

    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();

    expect(find.text('确认重置并替换？'), findsNothing);

    await tester.tap(
      find.byKey(Key('import-conflict-${pack.id}-resetAndReplace')),
    );
    await tester.pumpAndSettle();

    // The destructive action opens the same confirmation dialog as the
    // file-import preview and is not committed before it is confirmed.
    expect(find.text('确认重置并替换？'), findsOneWidget);
    var confirmButton = tester.widget<FilledButton>(
      find.byKey(const Key('confirm-import-conflicts')),
    );
    expect(confirmButton.onPressed, isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('确认重置并替换？'), findsNothing);
    confirmButton = tester.widget<FilledButton>(
      find.byKey(const Key('confirm-import-conflicts')),
    );
    expect(confirmButton.onPressed, isNull);

    await tester.tap(
      find.byKey(Key('import-conflict-${pack.id}-resetAndReplace')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认重置并替换'));
    await tester.pumpAndSettle();

    confirmButton = tester.widget<FilledButton>(
      find.byKey(const Key('confirm-import-conflicts')),
    );
    expect(confirmButton.onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('confirm-import-conflicts')));
    await tester.pumpAndSettle();

    expect(
      controller.fakeLibrary.lastChoices[pack.id],
      PackConflictChoice.resetAndReplace,
    );
    expect(controller.state.phase, LearningGenerationPhase.success);
    await tester.pumpAndSettle();
    expect(find.text('导入成功页'), findsOneWidget);
  });

  testWidgets('reset confirmation offers export-first safety actions', (
    tester,
  ) async {
    final pack = LearningPack(
      id: 'pack.conflict',
      version: 1,
      title: '冲突词集',
      description: '导出安全阀测试',
      language: const LearningLanguage(code: 'ja', name: '日语'),
      words: [commute],
      contentHash: 'hash-conflict',
      source: const LearningSourceMetadata(kind: 'txt', fileName: 'notes.txt'),
    );
    final preview = ContentImportPreview(
      file: LearningContentFile(
        exportedAt: DateTime.utc(2026, 10, 27),
        packs: [pack],
      ),
      conflicts: [
        PackImportConflict(
          pack: pack,
          existing: LearningPackSummary(
            id: pack.id,
            title: pack.title,
            languageCode: pack.language.code,
            languageName: pack.language.name,
            wordCount: pack.words.length,
            questionCount: pack.words.single.questions.length,
            isBuiltin: false,
            contentHash: pack.contentHash,
            createdAt: DateTime.utc(2026, 10, 26),
            updatedAt: DateTime.utc(2026, 10, 26),
          ),
          hasProgress: true,
          isBuiltin: false,
          allowedChoices: const {
            PackConflictChoice.resetAndReplace,
            PackConflictChoice.keepBoth,
            PackConflictChoice.skip,
          },
        ),
      ],
    );
    final exportedPacks = <String>[];
    var backupExports = 0;
    Future<Map<String, PackConflictChoice>?>? sheetResult;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () {
                  sheetResult = GeneratedPackImportConflictSheet.show(
                    context,
                    preview,
                    exportPackForSafety: (packId) async {
                      exportedPacks.add(packId);
                      return true;
                    },
                    exportBackup: () async {
                      backupExports++;
                      return true;
                    },
                  );
                },
                child: const Text('打开冲突'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开冲突'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('generated-import-conflict-sheet')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const Key('import-conflict-pack.conflict-resetAndReplace')),
    );
    await tester.pumpAndSettle();
    expect(find.text('确认重置并替换？'), findsOneWidget);

    await tester.tap(find.text('先导出学习资料'));
    await tester.pumpAndSettle();
    expect(exportedPacks, ['pack.conflict']);
    expect(find.text('学习资料已导出，请再次确认重置。'), findsOneWidget);
    // The dialog loops back so the reset still needs an explicit confirm.
    expect(find.text('确认重置并替换？'), findsOneWidget);

    await tester.tap(find.text('先导出完整备份'));
    await tester.pumpAndSettle();
    expect(backupExports, 1);
    // The success snackbar for the backup export is queued behind the first
    // one; the dialog looping back is the observable signal here.
    expect(find.text('确认重置并替换？'), findsOneWidget);

    await tester.tap(find.text('确认重置并替换'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-import-conflicts')));
    await tester.pumpAndSettle();

    expect(await sheetResult, {pack.id: PackConflictChoice.resetAndReplace});
  });

  testWidgets('import failure keeps the draft and offers retry import', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final controller = _controllerOf(tester);
    controller.fakeLibrary.failApply = true;

    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();

    // The failed import stays recoverable: ready draft, safe error, and an
    // explicit retry-import action instead of a terminal failure body.
    expect(controller.state.phase, LearningGenerationPhase.ready);
    expect(controller.state.draft, isNotNull);
    expect(controller.state.canImport, isTrue);
    expect(find.textContaining('学习资料导入失败'), findsOneWidget);
    expect(find.text('重试导入'), findsOneWidget);

    controller.fakeLibrary.failApply = false;
    await tester.tap(find.text('重试导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入成功页'), findsOneWidget);
  });

  testWidgets('empty title keeps the old pack title', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.byKey(const Key('edit-pack-metadata')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pack-title-field')), '   ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).updatedMetadata?.title, '生成资料包');
  });

  testWidgets('word row opens the word editor sheet', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.text('commute'));
    await tester.pumpAndSettle();

    expect(find.text('编辑词条'), findsOneWidget);
    expect(find.byKey(const Key('word-headword-field')), findsOneWidget);
  });

  testWidgets('word editor save updates the word in the controller', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.text('commute'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('word-headword-field')),
      'commuted',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final controller = _controllerOf(tester);
    expect(controller.updatedWordIndex, 0);
    expect(controller.updatedWord?.headword, 'commuted');
  });

  testWidgets('re-review asks for cost confirmation and calls the controller', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.text('commute'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('re-review-word')));
    await tester.pumpAndSettle();
    expect(find.textContaining('可能产生费用'), findsOneWidget);

    await tester.tap(find.text('重新校对'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).reReviewedIndex, 0);
  });

  testWidgets('delete word from the editor removes the word', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.text('commute'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('delete-word')));
    await tester.pumpAndSettle();
    expect(find.textContaining('全部题目'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).deletedWordIndex, 0);
  });

  testWidgets('restoreDraft displays the persisted background result', (
    tester,
  ) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();
    final restoredWord = _word(id: 'w.restored', headword: 'restored');
    final controller = _controllerOf(tester);

    controller.restoreDraft(
      LearningGenerationDraft(
        source: fakeExtractedMaterial('restored source'),
        chunks: const [
          LearningMaterialChunk(index: 0, text: 'restored source'),
        ],
        reviewedChunks: const [],
        file: LearningContentFile(
          exportedAt: DateTime.utc(2026, 10, 28),
          packs: [
            LearningPack(
              id: 'pack.restored',
              version: 1,
              title: '恢复的资料包',
              language: const LearningLanguage(code: 'en', name: '英语'),
              words: [restoredWord],
            ),
          ],
        ),
        notices: const [
          GeneratedPackNotice(
            kind: GeneratedPackNoticeKind.possibleDuplicate,
            wordId: 'w.restored',
            message: '恢复的提示',
          ),
        ],
        wordChunkIndex: const {'w.restored': 0},
        reviewChangedCount: 3,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('restored'), findsOneWidget);
    expect(find.text('restored 的第一条释义'), findsOneWidget);
    expect(controller.state.phase, LearningGenerationPhase.ready);
    expect(controller.state.draft!.notices.single.message, '恢复的提示');
  });
  testWidgets('dirty metadata sheet asks before losing edits', (tester) async {
    await tester.pumpWidget(confirmHarness());
    await tester.pump();

    await tester.tap(find.byKey(const Key('edit-pack-metadata')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('pack-title-field')), '新标题');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(_controllerOf(tester).updatedMetadata, isNull);

    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).updatedMetadata, isNull);
    expect(find.text('编辑资料包信息'), findsNothing);
  });
}
