import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'canonical_words.dart';
import 'learning_models.dart';

/// Minimal word context used to pick distractor definitions.
///
/// Only the pack's own words belong in the pool so generated questions stay
/// isolated per pack and deterministic across imports.
class QuestionGenerationWord {
  const QuestionGenerationWord({
    required this.headword,
    required this.senseKey,
    required this.definitions,
    required this.sortIndex,
  });

  final String headword;
  final String senseKey;
  final List<String> definitions;
  final int sortIndex;
}

/// Number of questions generated for a word that has no questions yet.
const int generatedQuestionCount = 3;

const String _defaultNotAvailablePlaceholder = '以上都不是';
const String _alternateNotAvailablePlaceholder = '以上均不是';
const String _baseFormKey = 'base';

/// Counts the questions a pack will have once empty-question words are
/// generated.
///
/// This is intentionally a cheap count without hashing and is used by previews
/// and library limits.
int effectiveQuestionCount(LearningPack pack) {
  var total = 0;
  for (final word in pack.words) {
    total += word.questions.isEmpty
        ? generatedQuestionCount
        : word.questions.length;
  }
  return total;
}

/// Builds a distractor pool from [words], using their list order as
/// `sortIndex`.
List<QuestionGenerationWord> questionGenerationPoolFromWords(
  List<LearningWord> words,
) {
  return [
    for (var index = 0; index < words.length; index++)
      QuestionGenerationWord(
        headword: words[index].headword,
        senseKey: words[index].senseKey,
        definitions: words[index].definitions,
        sortIndex: index,
      ),
  ];
}

/// Returns [word] unchanged when it already has questions; otherwise generates
/// the fixed choice, dictation and fill-blank questions.
LearningWord generateQuestionsForWord({
  required LearningWord word,
  required String languageCode,
  required List<QuestionGenerationWord> pool,
}) {
  if (word.questions.isNotEmpty) {
    return word;
  }
  final candidates = _prepareCandidates(pool, languageCode);
  return _generateWord(
    word,
    languageCode,
    candidates,
    _questionIdSuffixFor(
      word: word,
      languageCode: languageCode,
      canonicalKeysByHeadword: _canonicalKeysByHeadword(pool, languageCode),
    ),
  );
}

/// Returns [pack] with empty-question words replaced by generated ones.
///
/// All pack metadata, including [LearningPack.contentHash], is preserved so the
/// generated questions never change the pack's source identity.
LearningPack generateQuestionsForPack(
  LearningPack pack, {
  List<List<int>>? distractorIndexes,
}) {
  final needsGeneration = pack.words.any((word) => word.questions.isEmpty);
  if (!needsGeneration) {
    return pack;
  }
  final languageCode = pack.language.code;
  final pool = questionGenerationPoolFromWords(pack.words);
  final candidates = _prepareCandidates(pool, languageCode);
  final candidatesByIndex = {
    for (final candidate in candidates) candidate.sortIndex: candidate,
  };
  final indexes =
      distractorIndexes != null &&
          distractorIndexes.length == pack.words.length &&
          distractorIndexes.every(
            (row) =>
                row.length <= 3 && row.every(candidatesByIndex.containsKey),
          )
      ? distractorIndexes
      : null;
  final canonicalKeysByHeadword = _canonicalKeysByHeadword(pool, languageCode);
  final words = <LearningWord>[
    for (final (index, word) in pack.words.indexed)
      word.questions.isNotEmpty
          ? word
          : _generateWord(
              word,
              languageCode,
              candidates,
              _questionIdSuffixFor(
                word: word,
                languageCode: languageCode,
                canonicalKeysByHeadword: canonicalKeysByHeadword,
              ),
              rankedDistractors: indexes == null
                  ? null
                  : [
                      for (final selected in indexes[index])
                        candidatesByIndex[selected]!,
                    ],
            ),
  ];
  return LearningPack(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    language: pack.language,
    words: List<LearningWord>.unmodifiable(words),
    contentHash: pack.contentHash,
    source: pack.source,
  );
}

/// Builds the per-word indexes shipped with bundled packs.
List<List<int>> buildQuestionDistractorIndexes(LearningPack pack) {
  final languageCode = pack.language.code;
  final candidates = _prepareCandidates(
    questionGenerationPoolFromWords(pack.words),
    languageCode,
  );
  return [
    for (final word in pack.words)
      _rankDistractors(
        word,
        languageCode,
        candidates,
      ).map((candidate) => candidate.sortIndex).toList(growable: false),
  ];
}

class _Candidate {
  const _Candidate({
    required this.canonicalKey,
    required this.headword,
    required this.definitionText,
    required this.identity,
    required this.sortIndex,
  });

  final String canonicalKey;
  final String headword;
  final String definitionText;
  final String identity;
  final int sortIndex;
}

Map<String, Set<String>> _canonicalKeysByHeadword(
  List<QuestionGenerationWord> pool,
  String languageCode,
) {
  final result = <String, Set<String>>{};
  for (final entry in pool) {
    result
        .putIfAbsent(normalizeIdentityText(entry.headword), () => <String>{})
        .add(
          canonicalWordKey(
            languageCode: languageCode,
            headword: entry.headword,
            senseKey: entry.senseKey,
          ),
        );
  }
  return result;
}

/// Returns the generated question ID suffix for one word.
///
/// Two distinct canonical words can share a normalized headword (homograph
/// senses). Their generated stems, options and answers can then be identical,
/// so [canonicalQuestionKey] alone would produce duplicate question IDs within
/// one pack. Such words get a deterministic `:` plus 16 hexadecimal characters
/// derived from their own canonical word key. Every other word keeps the plain
/// canonical question key as its ID.
String _questionIdSuffixFor({
  required LearningWord word,
  required String languageCode,
  required Map<String, Set<String>> canonicalKeysByHeadword,
}) {
  final currentKey = canonicalWordKey(
    languageCode: languageCode,
    headword: word.headword,
    senseKey: word.senseKey,
  );
  final keys = canonicalKeysByHeadword[normalizeIdentityText(word.headword)];
  if (keys == null || !keys.any((key) => key != currentKey)) {
    return '';
  }
  final digest = sha256.convert(utf8.encode(currentKey)).toString();
  return ':${digest.substring(0, 16)}';
}

List<_Candidate> _prepareCandidates(
  List<QuestionGenerationWord> pool,
  String languageCode,
) {
  final sorted =
      <_Candidate>[
        for (final entry in pool)
          _Candidate(
            canonicalKey: canonicalWordKey(
              languageCode: languageCode,
              headword: entry.headword,
              senseKey: entry.senseKey,
            ),
            headword: normalizeDisplayText(entry.headword),
            definitionText: normalizeDisplayText(entry.definitions.join('')),
            identity: normalizeIdentityText(entry.definitions.join('')),
            sortIndex: entry.sortIndex,
          ),
      ]..sort((left, right) {
        final bySortIndex = left.sortIndex.compareTo(right.sortIndex);
        if (bySortIndex != 0) {
          return bySortIndex;
        }
        final byKey = left.canonicalKey.compareTo(right.canonicalKey);
        if (byKey != 0) {
          return byKey;
        }
        return left.headword.compareTo(right.headword);
      });

  final seenIdentities = <String>{};
  final prepared = <_Candidate>[];
  for (final candidate in sorted) {
    if (candidate.identity.isEmpty) {
      continue;
    }
    if (seenIdentities.add(candidate.identity)) {
      prepared.add(candidate);
    }
  }
  return prepared;
}

List<_Candidate> _rankDistractors(
  LearningWord word,
  String languageCode,
  List<_Candidate> candidates,
) {
  final correctIdentity = normalizeIdentityText(word.definitions.join(''));
  final currentKey = canonicalWordKey(
    languageCode: languageCode,
    headword: word.headword,
    senseKey: word.senseKey,
  );

  final ranked =
      <({_Candidate candidate, String seed})>[
        for (final candidate in candidates)
          if (candidate.canonicalKey != currentKey &&
              candidate.identity != correctIdentity)
            (
              candidate: candidate,
              seed: sha256
                  .convert(
                    utf8.encode('$currentKey\u0000${candidate.canonicalKey}'),
                  )
                  .toString(),
            ),
      ]..sort((left, right) {
        final bySeed = left.seed.compareTo(right.seed);
        if (bySeed != 0) {
          return bySeed;
        }
        final byKey = left.candidate.canonicalKey.compareTo(
          right.candidate.canonicalKey,
        );
        if (byKey != 0) {
          return byKey;
        }
        return left.candidate.sortIndex.compareTo(right.candidate.sortIndex);
      });
  return ranked.take(3).map((entry) => entry.candidate).toList(growable: false);
}

LearningWord _generateWord(
  LearningWord word,
  String languageCode,
  List<_Candidate> candidates,
  String questionIdSuffix, {
  List<_Candidate>? rankedDistractors,
}) {
  final headword = normalizeDisplayText(word.headword);
  final definitionText = normalizeDisplayText(word.definitions.join(''));
  final correctIdentity = normalizeIdentityText(definitionText);
  final distractors =
      rankedDistractors ?? _rankDistractors(word, languageCode, candidates);

  final List<String> options;
  final List<String> optionWords;
  if (distractors.isEmpty) {
    final placeholder =
        correctIdentity ==
            normalizeIdentityText(_defaultNotAvailablePlaceholder)
        ? _alternateNotAvailablePlaceholder
        : _defaultNotAvailablePlaceholder;
    options = List<String>.unmodifiable([definitionText, placeholder]);
    optionWords = const [];
  } else {
    options = List<String>.unmodifiable([
      definitionText,
      for (final distractor in distractors) distractor.definitionText,
    ]);
    optionWords = List<String>.unmodifiable([
      headword,
      for (final distractor in distractors) distractor.headword,
    ]);
  }

  final choice = _withCanonicalId(
    LearningQuestion(
      id: '',
      wordId: word.id,
      type: LearningQuestionType.choice,
      stem: normalizeDisplayText('请选出 “$headword” 的正确释义。'),
      options: options,
      optionWords: optionWords,
      answers: List<String>.unmodifiable([definitionText]),
    ),
    idSuffix: questionIdSuffix,
  );
  final dictation = _withCanonicalId(
    LearningQuestion(
      id: '',
      wordId: word.id,
      type: LearningQuestionType.dictation,
      formKey: _baseFormKey,
      stem: '听写单词：',
      answers: List<String>.unmodifiable([headword]),
    ),
    idSuffix: questionIdSuffix,
  );
  final fillBlank = _withCanonicalId(
    LearningQuestion(
      id: '',
      wordId: word.id,
      type: LearningQuestionType.fillBlank,
      formKey: _baseFormKey,
      stem: normalizeDisplayText('释义：$definitionText。对应的英文单词是 ____。'),
      answers: List<String>.unmodifiable([headword]),
    ),
    idSuffix: questionIdSuffix,
  );

  return LearningWord(
    id: word.id,
    headword: word.headword,
    reading: word.reading,
    partOfSpeech: word.partOfSpeech,
    definitions: word.definitions,
    examples: word.examples,
    senseKey: word.senseKey,
    forms: word.forms,
    questions: List<LearningQuestion>.unmodifiable([
      choice,
      dictation,
      fillBlank,
    ]),
  );
}

LearningQuestion _withCanonicalId(
  LearningQuestion question, {
  required String idSuffix,
}) {
  return LearningQuestion(
    id: '${canonicalQuestionKey(question)}$idSuffix',
    wordId: question.wordId,
    type: question.type,
    stem: question.stem,
    options: question.options,
    optionWords: question.optionWords,
    answers: question.answers,
    explanation: question.explanation,
    caseSensitive: question.caseSensitive,
    formKey: question.formKey,
  );
}
