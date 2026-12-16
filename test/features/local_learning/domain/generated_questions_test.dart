import 'package:flutter_test/flutter_test.dart';

import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/generated_questions.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningWord _word(
  String headword,
  List<String> definitions, {
  String? id,
  String? senseKey,
  List<LearningQuestion> questions = const [],
}) => LearningWord(
  id: id ?? headword,
  headword: headword,
  senseKey: senseKey ?? headword,
  definitions: definitions,
  forms: [LearningForm(key: 'base', text: headword)],
  questions: questions,
);

List<LearningQuestion> _generate(LearningWord word, List<LearningWord> pack) =>
    generateQuestionsForWord(
      word: word,
      languageCode: 'en',
      pool: questionGenerationPoolFromWords(pack),
    ).questions;

List<Object?> _signature(List<LearningQuestion> questions) => [
  for (final q in questions)
    [
      q.id,
      q.type.jsonValue,
      q.formKey,
      q.stem,
      q.options,
      q.answers,
      q.optionWords,
      q.caseSensitive,
    ],
];

const _language = LearningLanguage(code: 'en', name: 'English');

void main() {
  test('generates the fixed three base questions with labels', () {
    final alpha = _word('alpha', const ['甲']);
    final pack = [
      alpha,
      _word('beta', const ['乙']),
      _word('gamma', const ['丙']),
      _word('delta', const ['丁']),
    ];
    final questions = _generate(alpha, pack);

    expect(questions.map((q) => q.type), [
      LearningQuestionType.choice,
      LearningQuestionType.dictation,
      LearningQuestionType.fillBlank,
    ]);

    final choice = questions[0];
    expect(choice.formKey, isNull);
    expect(choice.stem, '请选出 “alpha” 的正确释义。');
    expect(choice.options.length, 4);
    expect(choice.options[0], '甲');
    expect(choice.answers, ['甲']);
    expect(choice.options.toSet(), {'甲', '乙', '丙', '丁'});
    expect(choice.optionWords.length, choice.options.length);
    expect(
      {
        for (var i = 0; i < choice.options.length; i++)
          choice.options[i]: choice.optionWords[i],
      },
      {'甲': 'alpha', '乙': 'beta', '丙': 'gamma', '丁': 'delta'},
    );

    final dictation = questions[1];
    expect(dictation.formKey, 'base');
    expect(dictation.stem, '听写单词：');
    expect(dictation.options, isEmpty);
    expect(dictation.answers, ['alpha']);
    expect(dictation.optionWords, isEmpty);

    final fill = questions[2];
    expect(fill.formKey, 'base');
    expect(fill.stem, '释义：甲。对应的英文单词是 ____。');
    expect(fill.options, isEmpty);
    expect(fill.answers, ['alpha']);
    expect(fill.optionWords, isEmpty);

    for (final question in questions) {
      expect(question.id, canonicalQuestionKey(question));
      expect(question.caseSensitive, isFalse);
    }
  });

  test('is deterministic across calls and pool order', () {
    final alpha = _word('alpha', const ['甲']);
    final pack = [
      alpha,
      _word('beta', const ['乙']),
      _word('gamma', const ['丙']),
      _word('delta', const ['丁']),
    ];
    final first = _generate(alpha, pack);
    final again = _generate(alpha, pack);
    final reversed = _generate(alpha, pack.reversed.toList());

    expect(_signature(again), _signature(first));
    expect(_signature(reversed), _signature(first));
  });

  test('reduces options and leaves labels empty only without distractors', () {
    final alpha = _word('alpha', const ['甲']);

    final solo = _generate(alpha, [alpha]);
    expect(solo, hasLength(3));
    expect(solo[0].options, ['甲', '以上都不是']);
    expect(solo[0].optionWords, isEmpty);

    final deduped = _generate(alpha, [
      alpha,
      _word('beta', const ['乙']),
      _word('gamma', const ['甲']),
    ]);
    expect(deduped[0].options, ['甲', '乙']);
    expect(deduped[0].optionWords, ['alpha', 'beta']);

    final three = _generate(alpha, [
      alpha,
      _word('beta', const ['乙']),
      _word('gamma', const ['丙']),
    ]);
    expect(three[0].options, hasLength(3));
    expect(three[0].optionWords, hasLength(3));
  });

  test('dedupes definitions, keeps the earliest source, and excludes the current identity', () {
    final alpha = _word('alpha', const ['甲']);
    final pool = [
      alpha,
      _word('beta', const ['乙']),
      _word('beta2', const ['乙']),
      _word('gamma', const ['甲']),
      _word('empty', const ['']),
      // Same canonical key as alpha (headword + senseKey), different meaning.
      _word('alpha', const ['戊'], senseKey: 'alpha'),
    ];
    final choice = _generate(alpha, pool)[0];
    expect(choice.options, ['甲', '乙']);
    expect(choice.optionWords, ['alpha', 'beta']);

    final many = _generate(alpha, [
      alpha,
      _word('beta', const ['乙']),
      _word('gamma', const ['丙']),
      _word('delta', const ['丁']),
      _word('epsilon', const ['戊']),
    ])[0];
    expect(many.options, hasLength(4));
    expect(many.options.toSet().length, 4);
    expect(many.optionWords, hasLength(4));
  });

  test('does not collide with the none-of-the-above placeholder', () {
    final solo = _word('solo', const ['以上都不是']);
    final questions = _generate(solo, [solo]);
    final choice = questions.singleWhere(
      (q) => q.type == LearningQuestionType.choice,
    );
    expect(choice.options, hasLength(2));
    expect(choice.options.toSet(), hasLength(2));
    expect(choice.options[1], '以上均不是');
    expect(choice.optionWords, isEmpty);

    final generatedSolo = generateQuestionsForWord(
      word: solo,
      languageCode: 'en',
      pool: questionGenerationPoolFromWords([solo]),
    );
    expect(
      () => encodeLearningContent(
        LearningContentFile(
          packs: [
            LearningPack(
              id: 'p',
              version: 1,
              title: 'P',
              language: _language,
              words: [generatedSolo],
            ),
          ],
        ),
      ),
      returnsNormally,
    );
  });

  test('keeps packs isolated, preserves existing questions, and passes content validation', () {
    final existing = _word(
      'kept',
      const ['保留'],
      questions: const [
        LearningQuestion(
          id: 'kept.choice',
          type: LearningQuestionType.choice,
          stem: '保留题',
          options: ['保留', '其他'],
          answers: ['保留'],
        ),
        LearningQuestion(
          id: 'kept.dictation',
          type: LearningQuestionType.dictation,
          stem: '听写单词：',
          answers: ['kept'],
          formKey: 'base',
        ),
        LearningQuestion(
          id: 'kept.fill',
          type: LearningQuestionType.fillBlank,
          stem: '释义：保留。对应的英文单词是 ____。',
          answers: ['kept'],
          formKey: 'base',
        ),
      ],
    );

    final packA = generateQuestionsForPack(
      LearningPack(
        id: 'a',
        version: 1,
        title: 'A',
        language: _language,
        contentHash: 'hash-a',
        words: [
          _word('alpha', const ['甲']),
          _word('beta', const ['乙']),
        ],
      ),
    );
    final packB = generateQuestionsForPack(
      LearningPack(
        id: 'b',
        version: 1,
        title: 'B',
        language: _language,
        contentHash: 'hash-b',
        words: [
          _word('alpha', const ['甲']),
          _word('gamma', const ['丙']),
        ],
      ),
    );
    final alphaA = packA.words.firstWhere((w) => w.headword == 'alpha');
    final alphaB = packB.words.firstWhere((w) => w.headword == 'alpha');
    expect(alphaA.questions[0].options, ['甲', '乙']);
    expect(alphaB.questions[0].options, ['甲', '丙']);
    expect(packA.contentHash, 'hash-a');
    expect(packB.contentHash, 'hash-b');

    final mixed = LearningPack(
      id: 'mixed',
      version: 2,
      title: 'Mixed',
      description: 'desc',
      language: _language,
      contentHash: 'hash-mixed',
      source: const LearningSourceMetadata(kind: 'file'),
      words: [
        existing,
        _word('alpha', const ['甲']),
      ],
    );
    final generatedMixed = generateQuestionsForPack(mixed);
    expect(generatedMixed.words[0], same(existing));
    expect(generatedMixed.words[1].questions, hasLength(3));
    expect(generatedMixed.contentHash, 'hash-mixed');
    expect(generatedMixed.description, 'desc');
    expect(generatedMixed.source?.kind, 'file');
    expect(generatedMixed.version, 2);
    expect(effectiveQuestionCount(generatedMixed), 6);

    final encoded = encodeLearningContent(
      LearningContentFile(packs: [generatedMixed]),
    );
    expect(encoded, isNotEmpty);
  });

  test(
    'suffixes question IDs when the pool has another sense of the headword',
    () {
      final bankRiver = _word(
        'bank',
        const ['河岸'],
        id: 'bank.river',
        senseKey: 'river-edge',
      );
      final bankFinance = _word(
        'bank',
        const ['银行'],
        id: 'bank.finance',
        senseKey: 'financial',
      );
      final alpha = _word('alpha', const ['甲']);
      final pack = generateQuestionsForPack(
        LearningPack(
          id: 'homographs',
          version: 1,
          title: 'Homographs',
          language: _language,
          words: [bankRiver, bankFinance, alpha],
        ),
      );

      final firstIds = pack.words[0].questions.map((q) => q.id).toList();
      final secondIds = pack.words[1].questions.map((q) => q.id).toList();
      expect(pack.words[0].questions, hasLength(3));
      expect(pack.words[1].questions, hasLength(3));
      final homographIds = [...firstIds, ...secondIds];
      expect(homographIds.every((id) => id.isNotEmpty), isTrue);
      expect(homographIds.toSet(), hasLength(6));
      for (final id in homographIds) {
        expect(id, matches(RegExp(r'^[0-9a-f]{64}:[0-9a-f]{16}$')));
      }
      // Canonical question keys still ignore the disambiguating ID suffix.
      for (final word in pack.words.take(2)) {
        for (final question in word.questions) {
          expect(question.id, startsWith(canonicalQuestionKey(question)));
        }
      }

      // A word without a homograph sense keeps the plain canonical key as ID.
      for (final question in pack.words[2].questions) {
        expect(question.id, canonicalQuestionKey(question));
      }

      // The per-word generation API uses the same rule and stays deterministic.
      final direct = _generate(bankRiver, [alpha, bankFinance, bankRiver]);
      expect(direct.map((q) => q.id).toList(), firstIds);
      expect(direct.map((q) => q.id).toSet(), hasLength(3));

      expect(
        () => encodeLearningContent(LearningContentFile(packs: [pack])),
        returnsNormally,
      );
    },
  );

  test('treats phrase headwords like any word', () {
    final phrase = _word('take off', const ['起飞']);
    final questions = _generate(phrase, [
      phrase,
      _word('land', const ['降落']),
    ]);
    expect(questions, hasLength(3));
    expect(questions.map((q) => q.type), [
      LearningQuestionType.choice,
      LearningQuestionType.dictation,
      LearningQuestionType.fillBlank,
    ]);
    expect(questions[0].stem, '请选出 “take off” 的正确释义。');
    expect(questions[0].options, ['起飞', '降落']);
    expect(questions[0].optionWords, ['take off', 'land']);
    expect(questions[1].answers, ['take off']);
    expect(questions[2].stem, '释义：起飞。对应的英文单词是 ____。');
    expect(questions[2].answers, ['take off']);
  });
}
