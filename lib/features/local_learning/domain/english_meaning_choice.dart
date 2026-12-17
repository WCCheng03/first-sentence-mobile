import 'canonical_words.dart';
import 'learning_models.dart';

final _han = RegExp(r'\p{Script=Han}', unicode: true);
final _latin = RegExp(r'\p{Script=Latin}', unicode: true);
final _definitionSeparator = RegExp(r'[、，,；;。/\n]+');
final _partOfSpeech = RegExp(r'^(?:[a-z]+\.)+\s*', caseSensitive: false);

bool isEnglishOption(String text) =>
    _latin.hasMatch(text) && !_han.hasMatch(text);

/// A choice built for the study session from existing bilingual vocabulary.
final class EnglishMeaningChoice extends LearningQuestion {
  EnglishMeaningChoice._(LearningQuestion question, this.optionDefinitions)
    : super(
        id: canonicalQuestionKey(question),
        wordId: question.wordId,
        type: question.type,
        stem: question.stem,
        options: question.options,
        answers: question.answers,
      );

  final List<String> optionDefinitions;

  static EnglishMeaningChoice? forWord(
    CanonicalWord word,
    Iterable<CanonicalWord> studyWords,
  ) {
    if (normalizeLanguageCode(word.languageCode).split('-').first != 'en' ||
        !isEnglishOption(word.headword)) {
      return null;
    }
    final chinese = word.definitions.where(_han.hasMatch).toList();
    if (chinese.isEmpty) return null;

    final options = <String>[word.headword];
    final definitions = <String>[chinese.join('；')];
    final usedHeadwords = {normalizeIdentityText(word.headword)};
    final targetMeanings = chinese.expand(_meaningParts).toSet();
    void add(String headword, String meaning) {
      if (options.length >= 4 ||
          !isEnglishOption(headword) ||
          !_han.hasMatch(meaning) ||
          _meaningParts(meaning).any(targetMeanings.contains) ||
          !usedHeadwords.add(normalizeIdentityText(headword))) {
        return;
      }
      options.add(headword);
      definitions.add(meaning);
    }

    // Prefer the word's own distractors so it can appear in a one-word queue.
    for (final question in word.questions) {
      if (question.optionWords.length != question.options.length) continue;
      for (var index = 0; index < question.optionWords.length; index++) {
        add(question.optionWords[index], question.options[index]);
      }
    }
    for (final candidate in studyWords) {
      if (options.length >= 4) break;
      final meanings = candidate.definitions.where(_han.hasMatch);
      add(candidate.headword, meanings.join('；'));
    }
    if (options.length < 2) return null;

    return EnglishMeaningChoice._(
      LearningQuestion(
        id: '',
        wordId: word.key,
        type: LearningQuestionType.choice,
        stem: definitions.first,
        options: List.unmodifiable(options),
        answers: [word.headword],
      ),
      List.unmodifiable(definitions),
    );
  }

  static Iterable<String> _meaningParts(String text) => text
      .split(_definitionSeparator)
      .map(
        (part) => normalizeIdentityText(part).replaceFirst(_partOfSpeech, ''),
      )
      .where((part) => part.isNotEmpty);
}
