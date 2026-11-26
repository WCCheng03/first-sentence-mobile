import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_draft_assembler.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  group('questionGaps', () {
    test(
      'reports missing questions by form without rejecting valid questions',
      () {
        final gaps = questionGaps(
          forms: _forms(),
          questions: [
            _generalChoice(),
            _baseFillBlank(),
            _baseDictation(),
            _pastFillBlank(),
          ],
        );

        expect(gaps, hasLength(1));
        expect(gaps.single.formKey, 'past');
        expect(gaps.single.presentCount, 1);
        expect(gaps.single.missingCount, 1);
      },
    );

    test('reports a general coverage gap with the empty general form key', () {
      final gaps = questionGaps(
        forms: _forms(),
        questions: [
          _baseFillBlank(),
          _baseDictation(),
          _pastFillBlank(),
          _pastChoice(),
        ],
      );

      expect(
        gaps
            .where((gap) => gap.formKey.isEmpty)
            .map((gap) => (gap.presentCount, gap.missingCount)),
        [(0, 1)],
      );
    });

    test('marks only the general sentinel gap as a general gap', () {
      final gaps = questionGaps(
        forms: _forms(),
        questions: [
          _baseFillBlank(),
          _baseDictation(),
          _pastFillBlank(),
          _pastChoice(),
        ],
      );

      final generalGap = gaps.singleWhere((gap) => gap.formKey.isEmpty);
      expect(generalGap.isGeneralGap, isTrue);
      expect(generalGap.formKey, '');
      expect(generalGap.presentCount, 0);
      expect(generalGap.missingCount, 1);
    });

    test('keeps form-bound gaps distinguishable from the general gap', () {
      final gaps = questionGaps(
        forms: _forms(),
        questions: [
          _generalChoice(),
          _baseFillBlank(),
          _baseDictation(),
          _pastFillBlank(),
        ],
      );

      final formGap = gaps.singleWhere((gap) => gap.formKey == 'past');
      expect(formGap.isGeneralGap, isFalse);
      expect(formGap.formKey, 'past');
      expect(formGap.presentCount, 1);
      expect(formGap.missingCount, 1);
    });

    test('does not count non-base dictation toward form coverage', () {
      final gaps = questionGaps(
        forms: _forms(),
        questions: [
          _generalChoice(),
          _baseFillBlank(),
          _baseDictation(),
          _pastDictation(),
        ],
      );

      final pastGap = gaps.singleWhere((gap) => gap.formKey == 'past');
      expect(pastGap.presentCount, 0);
      expect(pastGap.missingCount, 2);
    });

    test('counts distinct canonical signatures for each form', () {
      final duplicate = ChunkQuestionDraft(
        type: LearningQuestionType.fillBlank,
        stem: 'I ___ by train every day.',
        answers: const ['commute'],
        explanation: 'A different explanation must not create coverage.',
        formKey: 'base',
      );
      final gaps = questionGaps(
        forms: _forms(),
        questions: [
          _generalChoice(),
          _baseFillBlank(),
          duplicate,
          _pastFillBlank(),
          _pastChoice(),
        ],
      );

      final baseGap = gaps.where((gap) => gap.formKey == 'base');
      expect(baseGap.map((gap) => gap.missingCount), [1]);
    });
  });

  group('deduplicateQuestions', () {
    test('keeps the first question for each canonical signature', () {
      final questions = deduplicateQuestions([
        _generalChoice(),
        ChunkQuestionDraft(
          type: _generalChoice().type,
          stem: _generalChoice().stem,
          answers: _generalChoice().answers,
          options: _generalChoice().options,
          explanation: 'Ignored by the canonical signature.',
        ),
        _baseFillBlank(),
      ]);

      expect(questions.map((question) => question.stem), [
        'Which meaning fits commute?',
        'I ___ by train every day.',
      ]);
      expect(questions.first.explanation, 'The closest meaning.');
    });
  });

  group('assembleWordDraft', () {
    test('assembles a complete word when coverage is valid', () {
      final assembly = assembleWordDraft(
        core: _core(),
        questions: _completeQuestions(),
      );

      expect(assembly.isComplete, isTrue);
      expect(assembly.word?.headword, 'commute');
      expect(assembly.word?.forms.map((form) => form.key), ['base', 'past']);
      expect(assembly.word?.questions, hasLength(5));
      expect(assembly.issues, isEmpty);
      expect(assembly.gaps, isEmpty);
    });

    test('returns gap details instead of throwing for missing questions', () {
      final assembly = assembleWordDraft(
        core: _core(),
        questions: [
          _generalChoice(),
          _baseFillBlank(),
          _baseDictation(),
          _pastFillBlank(),
        ],
      );

      expect(assembly.isComplete, isFalse);
      expect(assembly.word?.headword, 'commute');
      expect(assembly.issues, isEmpty);
      expect(assembly.gaps.single.formKey, 'past');
      expect(assembly.gaps.single.presentCount, 1);
      expect(assembly.gaps.single.missingCount, 1);
    });

    test('removes canonical duplicates from the assembled word', () {
      final duplicate = ChunkQuestionDraft(
        type: LearningQuestionType.dictation,
        stem: '听写这个单词。',
        answers: const ['commute'],
        formKey: 'base',
      );
      final assembly = assembleWordDraft(
        core: _core(),
        questions: [..._completeQuestions(), duplicate],
      );

      expect(assembly.isComplete, isTrue);
      expect(assembly.word?.questions, hasLength(5));
    });

    test('reports local question issues without echoing question content', () {
      final assembly = assembleWordDraft(
        core: _core(),
        questions: [
          ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: 'TOP SECRET STEM',
            answers: const ['TOP SECRET ANSWER'],
            formKey: 'missing_form',
          ),
        ],
      );

      expect(assembly.isComplete, isFalse);
      expect(
        assembly.issues.map((issue) => issue.path),
        contains('questions[0].formKey'),
      );
      final diagnostics = assembly.issues.map((issue) => '$issue').join('\n');
      expect(diagnostics, isNot(contains('TOP SECRET')));
    });

    test('reports invalid form content without echoing provider text', () {
      final core = WordCoreDraft(
        headword: 'commute',
        definitions: const ['to travel regularly'],
        examples: const [],
        senseKey: 'commute-sense',
        baseForm: const LearningForm(key: 'base', text: 'WRONG HEADWORD'),
        alternateForms: const [
          LearningForm(key: 'past', text: 'commuted'),
          LearningForm(key: 'past', text: 'commuted again'),
        ],
      );
      final assembly = assembleWordDraft(
        core: core,
        questions: _completeQuestions(),
      );

      expect(assembly.isComplete, isFalse);
      expect(assembly.word, isNull);
      expect(
        assembly.issues.map((issue) => issue.path),
        containsAll(['baseForm', 'alternateForms[1].key']),
      );
      final diagnostics = assembly.issues.map((issue) => '$issue').join('\n');
      expect(diagnostics, isNot(contains('WRONG HEADWORD')));
      expect(diagnostics, isNot(contains('commuted again')));
    });
  });
}

WordCoreDraft _core() => WordCoreDraft(
  headword: 'commute',
  reading: '/kəˈmjuːt/',
  partOfSpeech: 'verb',
  definitions: const ['to travel regularly between home and work'],
  examples: const [
    LearningExample(text: 'I commute by train.', translation: '我坐火车通勤。'),
  ],
  senseKey: 'commute-sense',
  baseForm: const LearningForm(key: 'base', text: 'commute', label: '原形'),
  alternateForms: const [
    LearningForm(key: 'past', text: 'commuted', label: '过去式'),
  ],
);

List<LearningForm> _forms() => const [
  LearningForm(key: 'base', text: 'commute'),
  LearningForm(key: 'past', text: 'commuted'),
];

List<ChunkQuestionDraft> _completeQuestions() => [
  _generalChoice(),
  _baseFillBlank(),
  _baseDictation(),
  _pastFillBlank(),
  _pastChoice(),
];

ChunkQuestionDraft _generalChoice() => ChunkQuestionDraft(
  type: LearningQuestionType.choice,
  stem: 'Which meaning fits commute?',
  options: const ['to travel', 'to rest', 'to buy', 'to sell'],
  answers: const ['to travel'],
  explanation: 'The closest meaning.',
);

ChunkQuestionDraft _baseFillBlank() => const ChunkQuestionDraft(
  type: LearningQuestionType.fillBlank,
  stem: 'I ___ by train every day.',
  answers: ['commute'],
  formKey: 'base',
);

ChunkQuestionDraft _baseDictation() => const ChunkQuestionDraft(
  type: LearningQuestionType.dictation,
  stem: '听写这个单词。',
  answers: ['commute'],
  formKey: 'base',
);

ChunkQuestionDraft _pastFillBlank() => const ChunkQuestionDraft(
  type: LearningQuestionType.fillBlank,
  stem: 'She ___ to work yesterday.',
  answers: ['commuted'],
  formKey: 'past',
);

ChunkQuestionDraft _pastChoice() => const ChunkQuestionDraft(
  type: LearningQuestionType.choice,
  stem: 'Which form is the past tense?',
  options: ['commuted', 'commute', 'commuter', 'commuting'],
  answers: ['commuted'],
  formKey: 'past',
);

ChunkQuestionDraft _pastDictation() => const ChunkQuestionDraft(
  type: LearningQuestionType.dictation,
  stem: '听写这个过去式。',
  answers: ['commuted'],
  formKey: 'past',
);
