import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/question_grading.dart';

LearningQuestion _question({
  required LearningQuestionType type,
  List<String> answers = const [],
  List<String> options = const [],
  bool caseSensitive = false,
}) {
  return LearningQuestion(
    id: 'q1',
    type: type,
    stem: 'stem',
    answers: answers,
    options: options,
    caseSensitive: caseSensitive,
  );
}

void main() {
  group('normalizeTextAnswer', () {
    test('defaults to case-insensitive whitespace normalization', () {
      expect(
        normalizeTextAnswer('  New   York ', caseSensitive: false),
        'new york',
      );
    });

    test('preserves case in case-sensitive mode', () {
      expect(
        normalizeTextAnswer('  New   York ', caseSensitive: true),
        'New York',
      );
    });

    test('collapses duplicate whitespace without stripping punctuation', () {
      expect(
        normalizeTextAnswer(" Don't   stop! ", caseSensitive: false),
        "don't stop!",
      );
    });

    test('empty input normalizes to an empty string', () {
      expect(normalizeTextAnswer('   ', caseSensitive: false), '');
    });
  });

  group('gradeAnswer', () {
    test(
      'text answer defaults to case-insensitive whitespace normalization',
      () {
        final result = gradeAnswer(
          _question(
            type: LearningQuestionType.fillBlank,
            answers: ['New York'],
          ),
          answerText: '  new   york ',
        );
        expect(result.correct, isTrue);
        expect(result.userAnswer, 'new york');
      },
    );

    test('choice grades the selected option, not the option index', () {
      final result = gradeAnswer(
        _question(
          type: LearningQuestionType.choice,
          options: ['学习', '旅行'],
          answers: ['旅行'],
        ),
        optionIndex: 1,
      );
      expect(result.correct, isTrue);
    });

    test('wrong text answer exposes the first accepted answer', () {
      final result = gradeAnswer(
        _question(type: LearningQuestionType.fillBlank, answers: ['学习', '研究']),
        answerText: '工作',
      );
      expect(result.correct, isFalse);
      expect(result.referenceAnswer, '学习');
    });

    test('matches any accepted answer for fill_blank', () {
      final result = gradeAnswer(
        _question(
          type: LearningQuestionType.fillBlank,
          answers: ['apples', 'pears'],
        ),
        answerText: 'Pears',
      );
      expect(result.correct, isTrue);
    });

    test('dictation grades text answers', () {
      final correct = gradeAnswer(
        _question(type: LearningQuestionType.dictation, answers: ['hello']),
        answerText: 'HELLO',
      );
      final wrong = gradeAnswer(
        _question(type: LearningQuestionType.dictation, answers: ['hello']),
        answerText: 'jello',
      );
      expect(correct.correct, isTrue);
      expect(wrong.correct, isFalse);
      expect(wrong.referenceAnswer, 'hello');
    });

    test('text answers ignore punctuation even when case-sensitive', () {
      final result = gradeAnswer(
        _question(
          type: LearningQuestionType.fillBlank,
          answers: ['Apple'],
          caseSensitive: true,
        ),
        answerText: 'Apple!',
      );
      expect(result.correct, isTrue);
    });

    test('dictation ignores punctuation and letter case', () {
      final result = gradeAnswer(
        _question(type: LearningQuestionType.dictation, answers: ['Hello!']),
        answerText: '  hello ',
      );
      expect(result.correct, isTrue);
    });

    test('translation ignores sentence-ending punctuation', () {
      final result = gradeAnswer(
        _question(type: LearningQuestionType.fillBlank, answers: ['学习']),
        answerText: '学习。',
      );
      expect(result.correct, isTrue);
    });

    test('translation still rejects a different answer', () {
      final result = gradeAnswer(
        _question(
          type: LearningQuestionType.fillBlank,
          answers: ['Apple'],
          caseSensitive: true,
        ),
        answerText: 'apple',
      );
      expect(result.correct, isFalse);
    });

    test('choice grades option text against the single accepted answer', () {
      final result = gradeAnswer(
        _question(
          type: LearningQuestionType.choice,
          options: ['Dog', 'Cat'],
          answers: ['Dog'],
        ),
        optionIndex: 1,
      );
      expect(result.correct, isFalse);
      expect(result.userAnswer, 'Cat');
      expect(result.referenceAnswer, 'Dog');
    });

    test('empty text answer fails and exposes empty user answer', () {
      final result = gradeAnswer(
        _question(type: LearningQuestionType.fillBlank, answers: ['学习']),
        answerText: '   ',
      );
      expect(result.correct, isFalse);
      expect(result.userAnswer, '');
    });

    test('missing input for a question type fails', () {
      final textResult = gradeAnswer(
        _question(type: LearningQuestionType.dictation, answers: ['hello']),
      );
      final choiceResult = gradeAnswer(
        _question(
          type: LearningQuestionType.choice,
          options: ['学习', '旅行'],
          answers: ['旅行'],
        ),
        answerText: 'ignored for choice',
      );
      final outOfRangeResult = gradeAnswer(
        _question(
          type: LearningQuestionType.choice,
          options: ['学习', '旅行'],
          answers: ['旅行'],
        ),
        optionIndex: 5,
      );
      expect(textResult.correct, isFalse);
      expect(choiceResult.correct, isFalse);
      expect(outOfRangeResult.correct, isFalse);
    });
  });
}
