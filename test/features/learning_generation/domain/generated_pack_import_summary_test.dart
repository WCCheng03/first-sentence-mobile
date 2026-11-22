import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_import_summary.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningWord _word(String id) {
  return LearningWord(
    id: id,
    headword: 'word-$id',
    definitions: const ['释义'],
    senseKey: 'sense-$id',
    forms: [LearningForm(key: 'base', text: 'word-$id')],
    questions: [
      LearningQuestion(
        id: 'q.$id.0',
        type: LearningQuestionType.choice,
        stem: '题干',
        answers: const ['答案'],
      ),
    ],
  );
}

LearningPack packWithWords(int count) {
  return LearningPack(
    id: 'pack.coverage',
    version: 1,
    title: '覆盖测试',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [for (var index = 0; index < count; index++) _word('w.$index')],
  );
}

LearningPlan planFor(List<String> materialIds) {
  return LearningPlan(
    id: 'plan.1',
    languageCode: 'en',
    materialIds: materialIds,
    dailyNewCount: 10,
    createdAt: DateTime.utc(2026, 10, 27),
    updatedAt: DateTime.utc(2026, 10, 27),
  );
}

void main() {
  test('plan coverage distinguishes all and none by selected material', () {
    expect(
      GeneratedPackImportSummary.fromPack(
        packWithWords(2),
        planFor(['pack.coverage']),
      ).coverage,
      GeneratedPackPlanCoverage.all,
    );
    expect(
      GeneratedPackImportSummary.fromPack(
        packWithWords(2),
        planFor(['pack.other']),
      ).coverage,
      GeneratedPackPlanCoverage.none,
    );
  });

  test('a null plan maps to none coverage', () {
    final summary = GeneratedPackImportSummary.fromPack(packWithWords(1), null);

    expect(summary.coverage, GeneratedPackPlanCoverage.none);
    expect(summary.matchingWordCount, 0);
  });

  test('skipped conflict packs are not counted as imported', () {
    final summary = GeneratedPackImportSummary.fromPack(
      packWithWords(2),
      planFor(['pack.coverage']),
      skippedPackIds: const {'pack.coverage'},
    );

    expect(summary.wordCount, 0);
    expect(summary.questionCount, 0);
    expect(summary.matchingWordCount, 0);
    expect(summary.coverage, GeneratedPackPlanCoverage.none);
  });

  test('skip choices for other packs do not affect this summary', () {
    final summary = GeneratedPackImportSummary.fromPack(
      packWithWords(1),
      planFor(['pack.coverage']),
      skippedPackIds: const {'pack.other'},
    );

    expect(summary.wordCount, 1);
    expect(summary.coverage, GeneratedPackPlanCoverage.all);
  });
  test('summary carries pack counts and matching words', () {
    final summary = GeneratedPackImportSummary.fromPack(
      packWithWords(2),
      planFor(['pack.coverage']),
    );

    expect(summary.packId, 'pack.coverage');
    expect(summary.title, '覆盖测试');
    expect(summary.languageCode, 'en');
    expect(summary.wordCount, 2);
    expect(summary.questionCount, 2);
    expect(summary.matchingWordCount, 2);
  });
}
