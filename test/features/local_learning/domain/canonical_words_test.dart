import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  group('canonicalWordKey', () {
    test('normalizes language, headword, and senseKey', () {
      expect(
        canonicalWordKey(
          languageCode: ' EN-US ',
          headword: '  Bank   Account ',
          senseKey: '  River   Edge ',
        ),
        '["en-us","bank account","river edge"]',
      );
    });

    test('encodes exactly three identity parts', () {
      expect(
        canonicalWordKey(
          languageCode: 'en',
          headword: 'Bank',
          senseKey: 'river',
        ),
        canonicalWordKey(
          languageCode: 'EN',
          headword: ' bank ',
          senseKey: 'RIVER',
        ),
      );
      expect(
        canonicalWordKey(
          languageCode: 'en',
          headword: 'Bank',
          senseKey: 'river',
        ),
        '["en","bank","river"]',
      );
    });

    test('changes when senseKey changes', () {
      final first = canonicalWordKey(
        languageCode: 'en',
        headword: 'bank',
        senseKey: 'river-edge',
      );
      final second = canonicalWordKey(
        languageCode: 'en',
        headword: 'bank',
        senseKey: 'financial-institution',
      );

      expect(first, isNot(second));
    });
  });

  group('canonicalQuestionKey', () {
    test('ignores source identity and explanation', () {
      final first = _question(
        id: 'source.a',
        explanation: 'First explanation.',
      );
      final second = _question(
        id: 'source.b',
        explanation: 'Different explanation.',
      );

      expect(canonicalQuestionKey(first), canonicalQuestionKey(second));
    });

    test('includes grading semantics and case sensitivity', () {
      final base = _question();

      expect(canonicalQuestionKey(base), canonicalQuestionKey(_question()));
      expect(
        canonicalQuestionKey(base),
        isNot(canonicalQuestionKey(_question(answers: const ['B']))),
      );
      expect(
        canonicalQuestionKey(base),
        isNot(canonicalQuestionKey(_question(caseSensitive: true))),
      );
    });

    test('includes formKey in the signature', () {
      final base = _question();

      expect(
        canonicalQuestionKey(_question(formKey: 'base')),
        canonicalQuestionKey(_question(formKey: 'base')),
      );
      expect(
        canonicalQuestionKey(base),
        isNot(canonicalQuestionKey(_question(formKey: 'past'))),
      );
    });

    test('canonicalQuestionKey ignores optionWords', () {
      expect(
        canonicalQuestionKey(_question(id: 'a')),
        canonicalQuestionKey(
          _question(id: 'b', optionWords: const ['bank', 'river']),
        ),
      );
    });
  });

  group('study question filtering', () {
    test('preserves senseKey and forms when filtering questions', () {
      final source = _sourceWord(
        senseKey: 'river-edge',
        forms: const [
          LearningForm(key: 'base', text: 'bank'),
          LearningForm(key: 'past', text: 'banked', label: '过去式'),
        ],
      );
      final card = buildCanonicalWords([source]).single;

      final filtered = filterStudyQuestions(card);

      expect(filtered.senseKey, 'river-edge');
      expect(filtered.forms, hasLength(2));
      expect(filtered.forms[1].label, '过去式');
    });

    test('keeps only base-form dictation questions', () {
      final source = _sourceWord(
        questions: [
          _question(
            id: 'q.no-form',
            type: LearningQuestionType.dictation,
            stem: 'dictate the word.',
          ),
          _question(
            id: 'q.base',
            type: LearningQuestionType.dictation,
            formKey: ' base ',
            stem: 'dictate base.',
          ),
          _question(
            id: 'q.past',
            type: LearningQuestionType.dictation,
            formKey: 'past',
            stem: 'dictate past.',
          ),
        ],
      );
      final word = buildCanonicalWords([source]).single;

      final filtered = filterStudyQuestions(word);

      expect(filtered.questions.map((question) => question.stem), [
        'dictate the word.',
        'dictate base.',
      ]);
    });
  });

  group('buildCanonicalWords', () {
    test('merges same language, spelling, and senseKey across materials', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', headword: 'Bank'),
        _sourceWord(packId: 'b', headword: 'bank'),
      ]);

      expect(merged, hasLength(1));
      expect(merged.single.key, '["en","bank","river-edge"]');
      expect(merged.single.headword, 'Bank');
      expect(merged.single.senseKey, 'river-edge');
      expect(merged.single.sources, hasLength(2));
      expect(merged.single.sources.map((source) => source.packId), ['a', 'b']);
    });

    test('merges forms by normalized key', () {
      final merged = buildCanonicalWords([
        _sourceWord(
          packId: 'a',
          forms: const [
            LearningForm(key: 'base', text: 'bank'),
            LearningForm(key: ' past ', text: ' banked ', label: '过去式'),
          ],
        ),
        _sourceWord(
          packId: 'b',
          forms: const [
            LearningForm(key: 'BASE', text: 'bank', label: '原形'),
            LearningForm(key: 'plural', text: 'banks'),
          ],
        ),
      ]);

      final card = merged.single;
      expect(card.forms, hasLength(3));
      expect(card.forms.map((form) => form.key), ['base', 'past', 'plural']);
      expect(card.forms.first.text, 'bank');
      expect(card.forms.first.label, isNull);
      expect(card.forms[1].text, 'banked');
      expect(card.forms[1].label, '过去式');
    });

    test('does not collide when headword contains delimiters', () {
      final firstKey = canonicalWordKey(
        languageCode: 'en',
        headword: 'c',
        senseKey: 's',
      );
      final secondKey = canonicalWordKey(
        languageCode: 'en',
        headword: 'b|c',
        senseKey: 's',
      );

      expect(firstKey, isNot(secondKey));

      final merged = buildCanonicalWords([
        _sourceWord(headword: 'c'),
        _sourceWord(headword: 'b|c'),
      ]);
      expect(merged, hasLength(2));
    });

    test('keeps another language separate', () {
      final merged = buildCanonicalWords([
        _sourceWord(headword: 'bank'),
        _sourceWord(headword: 'bank'),
        _sourceWord(headword: 'bank', languageCode: 'fr'),
      ]);

      expect(merged, hasLength(2));
      expect(merged.first.sources, hasLength(2));
      expect(merged.last.languageCode, 'fr');
    });

    test('merges content in source order and uses first non-empty values', () {
      final sharedQuestion = _question(id: 'question.a');
      final merged = buildCanonicalWords([
        _sourceWord(
          packId: 'a',
          definitions: const ['银行', ' 银行 '],
          examples: const [
            LearningExample(text: 'A bank.', translation: '一家银行。'),
          ],
          questions: [sharedQuestion],
        ),
        _sourceWord(
          packId: 'b',
          reading: '/bæŋk/',
          partOfSpeech: 'noun',
          definitions: const ['金融机构', '银行'],
          examples: const [
            LearningExample(text: ' A  bank. ', translation: ' 一家银行。 '),
            LearningExample(text: 'Bank on it.', translation: '依靠它。'),
          ],
          questions: [
            _question(
              id: 'question.b',
              explanation: 'An institution that holds money.',
            ),
            _question(id: 'question.c', answers: const ['B']),
          ],
        ),
      ]);

      final word = merged.single;
      expect(word.reading, '/bæŋk/');
      expect(word.partOfSpeech, 'noun');
      expect(word.definitions, ['银行', '金融机构']);
      expect(word.examples, hasLength(2));
      expect(word.questions, hasLength(2));
      expect(
        word.questions.first.explanation,
        'An institution that holds money.',
      );
      expect(word.questions.first.id, canonicalQuestionKey(sharedQuestion));
    });

    test('merges a same-POS definition with a trailing annotation', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['n.银行']),
        _sourceWord(packId: 'b', definitions: const ['n.银行（金融机构）']),
      ]);

      expect(merged.single.definitions, ['n.银行（金融机构）']);
    });

    test(
      'keeps the first display when prefixed and bare same-POS text match',
      () {
        final merged = buildCanonicalWords([
          _sourceWord(
            packId: 'a',
            partOfSpeech: 'noun',
            definitions: const ['银行'],
          ),
          _sourceWord(packId: 'b', definitions: const ['n.银行']),
        ]);

        expect(merged.single.definitions, ['银行']);
      },
    );

    test('keeps different parenthetical annotations in the same POS', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['n.银行（金融机构）']),
        _sourceWord(packId: 'b', definitions: const ['n.银行（存贷款机构）']),
      ]);

      expect(merged.single.definitions, ['n.银行（金融机构）', 'n.银行（存贷款机构）']);
    });

    test('keeps distinct meanings in the same POS', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['n.河岸']),
        _sourceWord(packId: 'b', definitions: const ['n.金融市场']),
      ]);

      expect(merged.single.definitions, ['n.河岸', 'n.金融市场']);
    });

    test('keeps identical bodies when their POS families differ', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['n.银行']),
        _sourceWord(packId: 'b', definitions: const ['v.银行']),
      ]);

      expect(merged.single.definitions, ['n.银行', 'v.银行']);
    });

    test('does not fuzzy-merge unknown or missing POS families', () {
      final unknown = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['x.银行']),
        _sourceWord(packId: 'b', definitions: const ['x.银行（金融机构）']),
      ]);
      final unknownWithMetadata = buildCanonicalWords([
        _sourceWord(
          packId: 'a',
          partOfSpeech: 'noun',
          definitions: const ['x.银行'],
        ),
        _sourceWord(
          packId: 'b',
          partOfSpeech: 'noun',
          definitions: const ['x.银行（金融机构）'],
        ),
      ]);
      final missing = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['银行']),
        _sourceWord(packId: 'b', definitions: const ['银行（金融机构）']),
      ]);

      expect(unknown.single.definitions, ['x.银行', 'x.银行（金融机构）']);
      expect(unknownWithMetadata.single.definitions, ['x.银行', 'x.银行（金融机构）']);
      expect(missing.single.definitions, ['银行', '银行（金融机构）']);
    });

    test('ignores terminal punctuation after a trailing annotation', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', definitions: const ['n.银行']),
        _sourceWord(packId: 'b', definitions: const ['n.银行（金融机构）。']),
      ]);

      expect(merged.single.definitions, ['n.银行（金融机构）。']);
    });

    test('keeps an explanation found after an earlier empty explanation', () {
      final merged = buildCanonicalWords([
        _sourceWord(
          packId: 'a',
          questions: [_question(id: 'q.a')],
        ),
        _sourceWord(
          packId: 'b',
          questions: [_question(id: 'q.b', explanation: 'Later explanation.')],
        ),
      ]);

      expect(merged.single.questions.single.explanation, 'Later explanation.');
    });

    test('does not merge questions that differ only by formKey', () {
      final merged = buildCanonicalWords([
        _sourceWord(
          packId: 'a',
          questions: [_question(id: 'q.past', formKey: 'past')],
        ),
        _sourceWord(
          packId: 'b',
          questions: [_question(id: 'q.base', formKey: 'base')],
        ),
      ]);

      expect(merged.single.questions, hasLength(2));
    });

    test('normalizes optionWords with filtered options', () {
      final merged = buildCanonicalWords([
        _sourceWord(
          questions: [
            _question(
              options: const ['A', '  ', 'B'],
              optionWords: const [' alpha ', 'x', 'beta'],
            ),
          ],
        ),
      ]).single;
      expect(merged.questions.single.options, ['A', 'B']);
      expect(merged.questions.single.optionWords, ['alpha', 'beta']);
    });

    test('drops optionWords when the length does not match options', () {
      final merged = buildCanonicalWords([
        _sourceWord(
          questions: [_question(optionWords: const ['only-one'])],
        ),
      ]).single;
      expect(merged.questions.single.optionWords, isEmpty);
    });

    test('merges the first non-empty optionWords from sources', () {
      final merged = buildCanonicalWords([
        _sourceWord(packId: 'a', questions: [_question(id: 'a.q')]),
        _sourceWord(
          packId: 'b',
          questions: [
            _question(id: 'b.q', optionWords: const ['bank', 'river']),
          ],
        ),
        _sourceWord(
          packId: 'c',
          questions: [
            _question(id: 'c.q', optionWords: const ['other', 'x']),
          ],
        ),
      ]).single;
      expect(merged.questions.single.optionWords, ['bank', 'river']);
    });
  });

  group('senseKey and formKey contracts', () {
    test('accepts dotted and hyphenated ASCII sense keys', () {
      expect(isValidSenseKey('river-edge'), isTrue);
      expect(isValidSenseKey('financial-institution'), isTrue);
      expect(isValidSenseKey('sense.2'), isTrue);
      expect(isValidSenseKey('a'), isTrue);
      expect(isValidSenseKey('0'), isTrue);
      expect(isValidSenseKey('a' * 64), isTrue);
    });

    test('rejects sense keys that are not ASCII slugs', () {
      expect(isValidSenseKey(''), isFalse);
      expect(isValidSenseKey(' '), isFalse);
      expect(isValidSenseKey('River-Edge'), isFalse);
      expect(isValidSenseKey('中文'), isFalse);
      expect(isValidSenseKey('river edge'), isFalse);
      expect(isValidSenseKey('-river'), isFalse);
      expect(isValidSenseKey('river_edge!'), isFalse);
      expect(isValidSenseKey('a' * 65), isFalse);
    });

    test('accepts form keys the codecs store', () {
      expect(isValidFormKey('base'), isTrue);
      expect(isValidFormKey('past'), isTrue);
      expect(isValidFormKey('past_participle'), isTrue);
      expect(isValidFormKey('a'), isTrue);
      expect(isValidFormKey('a' * 32), isTrue);
    });

    test('rejects form keys outside the form-key pattern', () {
      expect(isValidFormKey(''), isFalse);
      expect(isValidFormKey('Base'), isFalse);
      expect(isValidFormKey('1st'), isFalse);
      expect(isValidFormKey('past-tense'), isFalse);
      expect(isValidFormKey('past.tense'), isFalse);
      expect(isValidFormKey('past tense'), isFalse);
      expect(isValidFormKey('a' * 33), isFalse);
    });

    test('CanonicalWordIdentity round-trips a canonical word key', () {
      final identity = CanonicalWordIdentity.tryParse(
        canonicalWordKey(
          languageCode: 'en',
          headword: 'bank',
          senseKey: 'river-edge',
        ),
      );

      expect(identity, isNotNull);
      expect(identity!.languageCode, 'en');
      expect(identity.headword, 'bank');
      expect(identity.senseKey, 'river-edge');
    });

    test('CanonicalWordIdentity.tryParse rejects other strings', () {
      expect(CanonicalWordIdentity.tryParse('river-edge'), isNull);
      expect(CanonicalWordIdentity.tryParse('[]'), isNull);
      expect(CanonicalWordIdentity.tryParse('["en","a"]'), isNull);
      expect(CanonicalWordIdentity.tryParse('["en","a","b","c"]'), isNull);
      expect(CanonicalWordIdentity.tryParse('["en","a","b",1]'), isNull);
      expect(CanonicalWordIdentity.tryParse('not json'), isNull);
    });
  });
}

SourceWord _sourceWord({
  String packId = 'pack',
  String languageCode = 'en',
  String headword = 'bank',
  String senseKey = 'river-edge',
  String? reading,
  String? partOfSpeech,
  List<String> definitions = const ['银行'],
  List<LearningExample> examples = const [],
  List<LearningForm> forms = const [LearningForm(key: 'base', text: 'bank')],
  List<LearningQuestion>? questions,
}) {
  return SourceWord(
    packId: packId,
    languageCode: languageCode,
    word: LearningWord(
      id: '$packId.word',
      headword: headword,
      senseKey: senseKey,
      reading: reading,
      partOfSpeech: partOfSpeech,
      definitions: definitions,
      examples: examples,
      forms: forms,
      questions: questions ?? [_question(id: '$packId.question')],
    ),
  );
}

LearningQuestion _question({
  String id = 'question',
  LearningQuestionType type = LearningQuestionType.choice,
  String stem = 'Which meaning matches?',
  List<String> options = const ['A', 'B'],
  List<String> answers = const ['A'],
  String? explanation,
  bool caseSensitive = false,
  String? formKey,
  List<String> optionWords = const [],
}) {
  return LearningQuestion(
    id: id,
    type: type,
    stem: stem,
    options: options,
    answers: answers,
    explanation: explanation,
    caseSensitive: caseSensitive,
    formKey: formKey,
    optionWords: optionWords,
  );
}
