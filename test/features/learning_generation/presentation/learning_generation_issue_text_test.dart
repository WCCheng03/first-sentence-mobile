import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_issue_text.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

void main() {
  test('formats known word and question paths', () {
    expect(
      readableLearningIssueLocation('packs[0].words[3].questions[1].answers'),
      '第 4 个单词 · 第 2 道题 · 答案',
    );
  });

  test('formats the root path as the whole material', () {
    expect(readableLearningIssueLocation(r'$'), '整份学习资料');
  });

  test('keeps unknown path segments verbatim', () {
    expect(
      readableLearningIssueLocation('words[0].customField'),
      contains('customField'),
    );
  });

  test('formats attempt counters', () {
    expect(
      learningIssueAttemptLabel(
        generationAttempts: 1,
        reviewAttempts: 2,
        repairAttempts: 3,
      ),
      '已尝试：生成 1 次 · 审校 2 次 · 修复 3 次',
    );
  });

  test('formats the two-stage per-word attempt totals', () {
    // The two-stage pipeline counts one generation and one review attempt per
    // word into the chunk-level counters the failure sheet renders.
    expect(
      learningIssueAttemptLabel(
        generationAttempts: 2,
        reviewAttempts: 2,
        repairAttempts: 0,
      ),
      '已尝试：生成 2 次 · 审校 2 次 · 修复 0 次',
    );
  });

  test('builds copyable issue details with readable and raw locations', () {
    final text = learningIssueDetailsText(
      safeMessage: '模型返回内容不符合学习资料格式',
      context: '校验阶段 · 本段 2/2',
      issues: const [
        LearningValidationError(
          path: 'packs[0].words[1].questions[0].answers',
          message: '选择题必须恰好一个答案',
        ),
      ],
    );

    expect(text, contains('模型返回内容不符合学习资料格式'));
    expect(text, contains('校验阶段 · 本段 2/2'));
    expect(text, contains('可读位置：第 2 个单词 · 第 1 道题 · 答案'));
    expect(text, contains('具体原因：选择题必须恰好一个答案'));
    expect(text, contains('技术路径：packs[0].words[1].questions[0].answers'));
  });
}
