import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/application/spoken_text.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningQuestion _question(LearningQuestionType type, {String? formKey}) {
  return LearningQuestion(
    id: 'question.1',
    wordId: 'word.study',
    type: type,
    stem: 'stem',
    answers: const ['study'],
    formKey: formKey,
  );
}

final CanonicalWord studyWord = buildCanonicalWords([
  SourceWord(
    packId: 'pack.test',
    languageCode: 'en',
    word: LearningWord(
      id: 'word.study',
      headword: 'study',
      senseKey: 'learning',
      forms: const [
        LearningForm(key: 'base', text: 'study'),
        LearningForm(key: 'past', text: 'studied'),
      ],
      definitions: const ['学习', '研究'],
      questions: const [],
    ),
  ),
]).single;

void main() {
  test('word card speaks headword', () {
    expect(spokenTextFor(studyWord, null), 'study');
  });

  test('base dictation speaks the headword', () {
    expect(
      spokenTextFor(
        studyWord,
        _question(LearningQuestionType.dictation, formKey: 'base'),
      ),
      'study',
    );
  });

  test('non-base dictation speaks nothing', () {
    expect(
      spokenTextFor(
        studyWord,
        _question(LearningQuestionType.dictation, formKey: 'past'),
      ),
      isNull,
    );
    expect(
      spokenTextFor(
        studyWord,
        _question(LearningQuestionType.dictation, formKey: 'missing'),
      ),
      isNull,
    );
  });

  test('dictation without formKey speaks the headword', () {
    expect(
      spokenTextFor(studyWord, _question(LearningQuestionType.dictation)),
      'study',
    );
  });

  test('non-dictation questions speak nothing', () {
    for (final type in LearningQuestionType.values) {
      if (type == LearningQuestionType.dictation) {
        continue;
      }
      expect(spokenTextFor(studyWord, _question(type)), isNull);
    }
  });

  test('appearance key includes the appearance id', () {
    expect(
      pronunciationAppearanceKey(
        wordKey: 'word.study',
        questionId: 'q1',
        appearanceId: 1,
      ),
      isNot(
        pronunciationAppearanceKey(
          wordKey: 'word.study',
          questionId: 'q1',
          appearanceId: 2,
        ),
      ),
    );
  });
}
