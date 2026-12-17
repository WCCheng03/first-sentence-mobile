import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/daily_learning_scheduler.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningQuestion _question(
  String id,
  LearningQuestionType type, {
  List<String> answers = const ['answer'],
  List<String> options = const ['a', 'b'],
  String? formKey,
}) {
  return LearningQuestion(
    id: id,
    type: type,
    stem: 'stem-$id',
    answers: answers,
    options: options,
    formKey: formKey,
  );
}

LearningQuestion _dictationQuestion(String id, {String? formKey = 'base'}) =>
    _question(id, LearningQuestionType.dictation, formKey: formKey);
LearningQuestion _choiceQuestion([String id = 'choice']) =>
    _question(id, LearningQuestionType.choice);
LearningQuestion _fillBlankQuestion([String id = 'fill_blank']) =>
    _question(id, LearningQuestionType.fillBlank);

CanonicalWord _wordWithQuestions(List<LearningQuestion> questions) {
  return CanonicalWord(
    key: 'word-key',
    languageCode: 'en',
    headword: 'apple',
    definitions: const ['fruit'],
    senseKey: 'apple#noun#fruit',
    forms: const [],
    questions: questions,
  );
}

CanonicalWord _wordWithAllTypes() {
  return _wordWithQuestions([
    _dictationQuestion('dictation'),
    _choiceQuestion('choice'),
    _fillBlankQuestion('fill_blank'),
  ]);
}

void main() {
  group('DailyLearningScheduler', () {
    test('initial check prefers dictation', () {
      final scheduler = DailyLearningScheduler(random: Random(1));
      final picked = scheduler.pickInitialCheck(_wordWithAllTypes());
      expect(picked.type, LearningQuestionType.dictation);
    });

    test(
      'initial check synthesizes base dictation for non-base-only content',
      () {
        final word = _wordWithQuestions([
          _dictationQuestion('past', formKey: 'not-base'),
          _choiceQuestion(),
        ]);
        final scheduler = DailyLearningScheduler(random: Random(1));
        final picked = scheduler.pickInitialCheck(word);

        expect(picked.type, LearningQuestionType.dictation);
        expect(picked.formKey, 'base');
        expect(picked.answers, ['apple']);
      },
    );

    test(
      'learning practice chooses only dictation or choice when available',
      () {
        final scheduler = DailyLearningScheduler(random: Random(7));
        for (var i = 0; i < 30; i++) {
          expect(
            scheduler.pickLearningPractice(_wordWithAllTypes()).type,
            anyOf(LearningQuestionType.dictation, LearningQuestionType.choice),
          );
        }
      },
    );

    test('learning practice skips non-base dictation', () {
      final word = _wordWithQuestions([
        _dictationQuestion('past', formKey: 'not-base'),
        _fillBlankQuestion(),
      ]);
      final picked = DailyLearningScheduler(random: Random(7))
          .pickLearningPractice(word);

      expect(picked.id, 'fill_blank');
    });

    test('learning dictation uses existing base dictation', () {
      final picked = DailyLearningScheduler(random: Random(1))
          .pickLearningDictation(_wordWithAllTypes());

      expect(isBaseFormDictationQuestion(picked), isTrue);
      expect(picked.id, 'dictation');
    });

    test(
      'learning dictation synthesizes base question when content has none',
      () {
        final picked = DailyLearningScheduler(random: Random(1))
            .pickLearningDictation(_wordWithQuestions([_choiceQuestion()]));

        expect(picked.type, LearningQuestionType.dictation);
        expect(picked.formKey, 'base');
        expect(picked.answers, ['apple']);
        expect(picked.id, isNotEmpty);
      },
    );

    test('practice omits dictation after dictation already passed', () {
      final picked = DailyLearningScheduler(random: Random(1))
          .pickLearningPractice(_wordWithAllTypes(), includeDictation: false);

      expect(picked.type, isNot(LearningQuestionType.dictation));
      expect(picked.id, 'choice');
    });

    test('practice picks an unpassed fill-in before repeating a choice', () {
      final picked = DailyLearningScheduler(random: Random(1))
          .pickLearningPractice(
            _wordWithAllTypes(),
            includeDictation: false,
            passedQuestionKeys: const {'choice'},
          );

      expect(picked.id, 'fill_blank');
    });

    test('review pair has one dictation and one other type', () {
      final pair = DailyLearningScheduler(random: Random(3))
          .pickReviewQuestions(_wordWithAllTypes());
      expect(pair.dictation.type, LearningQuestionType.dictation);
      expect(pair.other.type, isNot(LearningQuestionType.dictation));
    });

    test('review dictation skips non-base form', () {
      final word = _wordWithQuestions([
        _dictationQuestion('past', formKey: 'not-base'),
        _choiceQuestion('meaning'),
      ]);
      final pair = DailyLearningScheduler(random: Random(3))
          .pickReviewQuestions(word);

      expect(pair.dictation.id, 'meaning');
      expect(pair.other.id, 'meaning');
    });

    test('missing dictation synthesizes without deadlock', () {
      final word = _wordWithQuestions([_choiceQuestion()]);
      final scheduler = DailyLearningScheduler(random: Random(1));
      expect(
        scheduler.pickInitialCheck(word).type,
        LearningQuestionType.dictation,
      );
      final pair = scheduler.pickReviewQuestions(word);
      expect(pair.dictation.id, isNotEmpty);
      expect(pair.other.id, isNotEmpty);
    });

    test('dictation-only word reuses dictation in the other review slot', () {
      final word = _wordWithQuestions([_dictationQuestion('dictation')]);
      final pair = DailyLearningScheduler(random: Random(4))
          .pickReviewQuestions(word);
      expect(pair.dictation.id, 'dictation');
      expect(pair.other.id, 'dictation');
    });
    test('base dictation supports both single-question pickers', () {
      final word = _wordWithQuestions([_dictationQuestion('dictation')]);
      final scheduler = DailyLearningScheduler(random: Random(5));
      expect(scheduler.pickInitialCheck(word).id, 'dictation');
      expect(scheduler.pickLearningPractice(word).id, 'dictation');
    });

    test('same fixed seed repeats the same selection sequence', () {
      final first = DailyLearningScheduler(random: Random(9));
      final second = DailyLearningScheduler(random: Random(9));
      for (var i = 0; i < 10; i++) {
        expect(
          first.pickLearningPractice(_wordWithAllTypes()).id,
          second.pickLearningPractice(_wordWithAllTypes()).id,
        );
      }
    });

    test('shuffled keeps every element and does not modify the input', () {
      final dictation = _dictationQuestion('dictation');
      final choice = _choiceQuestion();
      final fillBlank = _fillBlankQuestion();
      final values = [dictation, choice, fillBlank];
      final shuffled = DailyLearningScheduler(random: Random(2))
          .shuffled(values);

      expect(shuffled, hasLength(3));
      expect(
        shuffled,
        containsAll(<LearningQuestion>[dictation, choice, fillBlank]),
      );
      expect(
        identical(shuffled.firstWhere((q) => q.id == 'dictation'), dictation),
        isTrue,
      );
      expect(
        values,
        orderedEquals(<LearningQuestion>[dictation, choice, fillBlank]),
      );
    });

    test('shuffled rejects empty input', () {
      expect(
        () => DailyLearningScheduler(random: Random(1)).shuffled<int>(const []),
        throwsStateError,
      );
    });

    test('empty question list still supports learning dictation', () {
      final word = _wordWithQuestions(const []);
      final scheduler = DailyLearningScheduler(random: Random(1));
      expect(
        scheduler.pickInitialCheck(word).type,
        LearningQuestionType.dictation,
      );
      expect(() => scheduler.pickLearningPractice(word), throwsStateError);
      expect(() => scheduler.pickReviewQuestions(word), throwsStateError);
    });
  });
}
