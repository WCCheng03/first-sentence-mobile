import '../domain/canonical_words.dart';
import '../domain/learning_models.dart';

/// Resolves the text that should be spoken for the current study step.
///
/// - Word card (question == null): the headword.
/// - Dictation: the base form. Other dictation forms are never spoken.
/// - Any other question type: null — nothing should be spoken automatically.
String? spokenTextFor(CanonicalWord word, LearningQuestion? question) {
  if (question == null) {
    return word.headword;
  }
  if (question.type != LearningQuestionType.dictation) {
    return null;
  }
  return isBaseFormDictationQuestion(question) ? word.headword : null;
}

/// Stable identity for one visible word or question occurrence.
///
/// The same queue item can be shown again after a wrong answer, so the word
/// and question ids alone are not enough to decide whether auto-play should
/// run. [appearanceId] changes for each newly presented occurrence.
String pronunciationAppearanceKey({
  required String wordKey,
  String? questionId,
  required int appearanceId,
}) {
  return '$wordKey|${questionId ?? ''}|$appearanceId';
}
