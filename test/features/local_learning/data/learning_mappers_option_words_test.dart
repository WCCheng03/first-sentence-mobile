import 'dart:convert';

import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_mappers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('source word rows round-trip optionWords and omit them when empty', () {
    final labeled = _word(
      questions: [
        _choice(
          options: const ['学习', '旅行'],
          optionWords: const ['study', 'travel'],
        ),
      ],
    );
    final row = sourceWordToRow(labeled, packId: 'p', sortIndex: 0);
    expect(jsonDecode(row.questionsJson).first['optionWords'], [
      'study',
      'travel',
    ]);
    expect(
      sourceWordFromRow(
        row,
        languageCode: 'en',
      ).word.questions.single.optionWords,
      ['study', 'travel'],
    );

    final plain = sourceWordToRow(
      _word(
        questions: [
          _choice(options: const ['学习', '旅行']),
        ],
      ),
      packId: 'p',
      sortIndex: 0,
    );
    expect(
      (jsonDecode(plain.questionsJson).first as Map).containsKey('optionWords'),
      isFalse,
    );
  });

  test('lenient optionWords parsing drops malformed or misaligned values', () {
    expect(optionWordsFromJson('["a"]', optionsLength: 2), isEmpty);
    expect(optionWordsFromJson('["a", 1]', optionsLength: 2), isEmpty);
    expect(optionWordsFromJson('not-json', optionsLength: 2), isEmpty);
    expect(optionWordsFromJson('[]', optionsLength: 2), isEmpty);
  });

  test('canonical question rows persist and restore optionWords', () {
    final question = _choice(
      options: const ['学习', '旅行'],
      optionWords: const ['study', 'travel'],
    );
    final row = canonicalQuestionToRow(
      canonicalWordKey: 'word',
      question: question,
      sortIndex: 0,
    );
    expect(jsonDecode(row.optionWordsJson), ['study', 'travel']);

    final word = canonicalWordFromRows(
      row: CanonicalWordRow(
        key: 'word',
        languageCode: 'en',
        headword: 'study',
        senseKey: 'study',
        definitionsJson: '["学习"]',
        examplesJson: '[]',
        formsJson: '[]',
      ),
      questions: [row],
      sources: const [],
    );
    expect(word.questions.single.optionWords, ['study', 'travel']);
  });
}

LearningWord _word({List<LearningQuestion> questions = const []}) =>
    LearningWord(
      id: 'study',
      headword: 'study',
      definitions: const ['学习'],
      senseKey: 'study',
      forms: const [LearningForm(key: 'base', text: 'study')],
      questions: questions,
    );

LearningQuestion _choice({
  List<String> options = const ['学习', '旅行'],
  List<String> optionWords = const [],
}) => LearningQuestion(
  id: 'study.choice',
  type: LearningQuestionType.choice,
  stem: 'Which meaning matches?',
  options: options,
  optionWords: optionWords,
  answers: const ['学习'],
);
