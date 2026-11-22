import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  group('v3 canonical identity', () {
    test('same spelling with different senseKey creates two cards', () {
      final cards = buildCanonicalWords([
        source(word('bank', senseKey: 'river-edge')),
        source(word('bank', senseKey: 'financial-institution')),
      ]);
      expect(cards, hasLength(2));
      expect(cards.map((card) => card.senseKey).toSet(), {
        'river-edge',
        'financial-institution',
      });
    });

    test('same senseKey across materials creates one card', () {
      expect(
        buildCanonicalWords([
          source(word('bank', senseKey: 'river-edge'), packId: 'pack.a'),
          source(word('bank', senseKey: 'river-edge'), packId: 'pack.b'),
        ]),
        hasLength(1),
      );
    });

    test('canonical question key changes when formKey changes', () {
      expect(
        canonicalQuestionKey(question(formKey: 'past')),
        isNot(canonicalQuestionKey(question(formKey: 'base'))),
      );
    });
  });

  group('learning models', () {
    test('canonicalWordKey normalizes exactly three components', () {
      expect(
        canonicalWordKey(
          languageCode: ' EN-US ',
          headword: '  Bank   Account ',
          senseKey: '  River   Edge ',
        ),
        '["en-us","bank account","river edge"]',
      );
    });

    test('LearningForm is immutable with optional label', () {
      const form = LearningForm(key: 'past', text: 'banked');

      expect(form.key, 'past');
      expect(form.text, 'banked');
      expect(form.label, isNull);

      const labeled = LearningForm(key: 'past', text: 'banked', label: '过去式');
      expect(labeled.label, '过去式');
    });

    test('LearningWord requires senseKey and forms without tags', () {
      const word = LearningWord(
        id: 'word.1',
        headword: 'bank',
        senseKey: 'river-edge',
        definitions: ['河岸'],
        forms: [
          LearningForm(key: 'base', text: 'bank'),
          LearningForm(key: 'past', text: 'banked', label: '过去式'),
        ],
        questions: [],
      );

      expect(word.senseKey, 'river-edge');
      expect(word.forms, hasLength(2));
      expect(word.forms[1].label, '过去式');
    });

    test('LearningQuestion formKey is optional', () {
      final withForm = question(formKey: 'past');
      final withoutForm = question();

      expect(withForm.formKey, 'past');
      expect(withoutForm.formKey, isNull);
    });

    test('LearningPack source metadata is optional', () {
      const language = LearningLanguage(code: 'en', name: 'English');
      final pack = LearningPack(
        id: 'pack.1',
        version: 1,
        title: 'Basics',
        language: language,
        words: const [],
      );
      const sourced = LearningPack(
        id: 'pack.2',
        version: 1,
        title: 'Basics',
        language: language,
        words: [],
        source: LearningSourceMetadata(
          kind: 'pdf',
          fileName: 'basics.pdf',
          sha256: 'abc123',
          pageCount: 42,
        ),
      );

      expect(pack.source, isNull);
      expect(sourced.source?.kind, 'pdf');
      expect(sourced.source?.fileName, 'basics.pdf');
      expect(sourced.source?.sha256, 'abc123');
      expect(sourced.source?.pageCount, 42);
    });

    test('LearningSourceMetadata only requires kind', () {
      const metadata = LearningSourceMetadata(kind: 'pdf');

      expect(metadata.kind, 'pdf');
      expect(metadata.fileName, isNull);
      expect(metadata.sha256, isNull);
      expect(metadata.pageCount, isNull);
    });

    test('LearningPlan has no tag filter', () {
      final plan = LearningPlan(
        id: 'plan.current',
        languageCode: 'en',
        dailyNewCount: 10,
        createdAt: DateTime.utc(2026, 10, 25),
        updatedAt: DateTime.utc(2026, 10, 25),
      );

      expect(plan.languageCode, 'en');
      expect(plan.dailyNewCount, 10);
    });

    test('CanonicalWord keeps required senseKey and forms', () {
      const card = CanonicalWord(
        key: 'key',
        languageCode: 'en',
        headword: 'bank',
        senseKey: 'river-edge',
        definitions: [],
        forms: [LearningForm(key: 'base', text: 'bank')],
      );

      expect(card.senseKey, 'river-edge');
      expect(card.forms, hasLength(1));
      expect(card.forms.single.key, 'base');
    });
  });
}

LearningWord word(String headword, {String senseKey = 'default-sense'}) {
  return LearningWord(
    id: 'word.$headword',
    headword: headword,
    senseKey: senseKey,
    definitions: const ['定义'],
    forms: [LearningForm(key: 'base', text: headword)],
    questions: const [],
  );
}

SourceWord source(
  LearningWord word, {
  String packId = 'pack',
  String languageCode = 'en',
}) {
  return SourceWord(packId: packId, languageCode: languageCode, word: word);
}

LearningQuestion question({
  String id = 'question',
  LearningQuestionType type = LearningQuestionType.choice,
  String stem = 'Which meaning matches?',
  List<String> options = const ['A', 'B'],
  List<String> answers = const ['A'],
  String? explanation,
  bool caseSensitive = false,
  String? formKey,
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
  );
}

LearningPlan plan({String language = 'en'}) {
  return LearningPlan(
    id: 'plan.current',
    languageCode: language,
    dailyNewCount: 10,
    createdAt: DateTime.utc(2026, 10, 25),
    updatedAt: DateTime.utc(2026, 10, 25),
  );
}

CanonicalWord card({
  String language = 'en',
  String headword = 'bank',
  String senseKey = 'default-sense',
}) {
  return CanonicalWord(
    key: canonicalWordKey(
      languageCode: language,
      headword: headword,
      senseKey: senseKey,
    ),
    languageCode: language,
    headword: headword,
    senseKey: senseKey,
    definitions: const ['定义'],
    forms: [LearningForm(key: 'base', text: headword)],
    questions: const [],
  );
}
