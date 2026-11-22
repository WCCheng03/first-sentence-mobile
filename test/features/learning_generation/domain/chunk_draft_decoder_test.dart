import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

void main() {
  group('ChunkDraftDecoder', () {
    test('decoder accepts a domain-free chunk', () {
      final draft = const ChunkDraftDecoder().decode(validChunkJson());

      expect(draft.language.code, 'en');
      expect(draft.words.map((word) => word.headword), [
        'commute',
        'reservation',
      ]);
    });

    test('decoder ignores a legacy word domain key', () {
      final json = validChunkJson();
      for (final raw in json['words']! as List<Object?>) {
        (raw! as Map<String, Object?>)['domain'] = '交通';
      }

      final draft = const ChunkDraftDecoder().decode(json);

      expect(draft.words, hasLength(2));
    });

    test('decoder allows zero words for a chunk', () {
      final draft = const ChunkDraftDecoder().decode(validChunkJson(words: []));

      expect(draft.words, isEmpty);
    });

    test('decoder rejects a word without a general question', () {
      expect(
        () => const ChunkDraftDecoder().decode(
          validChunkJson(omitGeneralQuestion: true),
        ),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects a form with only one playable question', () {
      expect(
        () => const ChunkDraftDecoder().decode(
          validChunkJson(oneQuestionForBase: true),
        ),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder accepts an extra duplicate when a form has two distinct playable questions', () {
      final draft = const ChunkDraftDecoder().decode(
        validChunkJson(duplicateBaseQuestion: true),
      );

      final baseQuestions = draft.words.first.questions.where(
        (question) => question.formKey == 'base',
      );
      expect(baseQuestions, hasLength(3));
    });

    test('decoder maps structured forms to learning forms', () {
      final draft = const ChunkDraftDecoder().decode(structuredChunkJson());

      final forms = draft.words.first.forms;
      expect(forms.map((form) => form.key), ['base', 'third_person']);
      expect(forms.first.text, 'commute');
      expect(forms.last.text, 'commutes');
      expect(forms.last.label, '第三人称单数');
    });

    test('decoder accepts legacy forms when no structured fields exist', () {
      final draft = const ChunkDraftDecoder().decode(validChunkJson());

      expect(draft.words.first.forms.first.key, 'base');
    });

    test('decoder rejects mixed legacy and structured forms', () {
      final json = structuredChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      word['forms'] = <Object?>[];

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects base key in alternateForms', () {
      final json = structuredChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final alternates = word['alternateForms']! as List<Object?>;
      (alternates.first as Map<String, Object?>)['key'] = 'base';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects structured base form that differs from headword', () {
      final json = structuredChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final baseForm = word['baseForm']! as Map<String, Object?>;
      baseForm['text'] = 'different';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder reports a duplicate at a word-qualified path when coverage is short', () {
      try {
        const ChunkDraftDecoder().decode(
          validChunkJson(oneQuestionForBase: true, duplicateBaseQuestion: true),
        );
        fail('Expected duplicate form questions to fail coverage.');
      } on LearningFormatException catch (error) {
        final duplicateError = error.errors.singleWhere(
          (validationError) =>
              validationError.message.contains('Duplicate question signature'),
        );
        expect(duplicateError.path, 'words[0].questions[4]');
        expect(
          duplicateError.message,
          contains('first declared at words[0].questions[1]'),
        );
      }
    });

    test('decoder accepts explicit null formKey for a general question', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final questions = word['questions']! as List<Object?>;
      questions[0] = <String, Object?>{
        ...questions[0]! as Map<String, Object?>,
        'formKey': null,
      };

      final draft = const ChunkDraftDecoder().decode(json);

      expect(draft.words.first.questions.first.formKey, isNull);
    });

    test('decoder accepts explicit null optional question fields', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final questions = word['questions']! as List<Object?>;
      for (var index = 0; index < questions.length; index++) {
        final question = Map<String, Object?>.from(questions[index]! as Map);
        question['explanation'] = null;
        if (question['type'] == 'choice') {
          question['caseSensitive'] = null;
        } else {
          question['options'] = null;
          question['caseSensitive'] = false;
        }
        questions[index] = question;
      }

      final draft = const ChunkDraftDecoder().decode(json);

      expect(draft.words.first.questions, hasLength(5));
      expect(draft.words.first.questions.first.caseSensitive, isFalse);
    });

    test('decoder rejects ids and tags', () {
      for (final field in [
        'id',
        'packId',
        'source',
        'schemaVersion',
        'contentHash',
        'tags',
      ]) {
        expect(
          () => const ChunkDraftDecoder().decode(
            validChunkJson(addUnknownField: field),
          ),
          throwsA(isA<LearningFormatException>()),
          reason: '$field must be rejected',
        );
      }
    });

    test('decoder rejects an uppercase senseKey', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      word['senseKey'] = 'Travel-To-Work';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects uppercase formKey values', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final questions = word['questions']! as List<Object?>;
      final fill = questions[1] as Map<String, Object?>;
      fill['formKey'] = 'Base';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects uppercase forms.key values', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final forms = word['forms']! as List<Object?>;
      final alternate = forms[1] as Map<String, Object?>;
      alternate['key'] = 'Alternate';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder accepts JSON strings inside Markdown fences', () {
      final source = '```json\n${jsonEncode(validChunkJson())}\n```';

      final draft = const ChunkDraftDecoder().decode(source);

      expect(draft.title, '旅行英语');
      expect(draft.words, hasLength(2));
    });

    test('decoder rejects a non-object JSON root', () {
      expect(
        () => const ChunkDraftDecoder().decode('[]'),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects a base form that differs from the headword', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final form =
          (word['forms']! as List<Object?>).first as Map<String, Object?>;
      form['text'] = 'different';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects a choice answer outside its options', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final question =
          (word['questions']! as List<Object?>).first as Map<String, Object?>;
      question['answers'] = const ['不存在'];

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects more than six choice options', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final question =
          (word['questions']! as List<Object?>).first as Map<String, Object?>;
      question['options'] = const ['通勤', '住宿', '出发', '到达', '离开', '返回', '延误'];

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects fill_blank stems without three underscores', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final questions = word['questions']! as List<Object?>;
      final fill = questions[1] as Map<String, Object?>;
      fill['stem'] = 'I commute by train.';

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('unsupported question types are rejected in generated chunks', () {
      final json = validChunkJson();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      final questions = word['questions']! as List<Object?>;
      final dictation = questions[2] as Map<String, Object?>;
      dictation['type'] = 'open_text';
      dictation['answers'] = const ['通勤'];

      expect(
        () => const ChunkDraftDecoder().decode(json),
        throwsA(isA<LearningFormatException>()),
      );
    });
  });
}

Map<String, Object?> validChunkJson({
  List<Map<String, Object?>>? words,
  bool omitGeneralQuestion = false,
  bool oneQuestionForBase = false,
  bool duplicateBaseQuestion = false,
  String? addUnknownField,
}) {
  final json = <String, Object?>{
    'title': '旅行英语',
    'description': '从旅行资料生成的英语学习包',
    'language': const {'code': 'en', 'name': '英语', 'nativeName': 'English'},
    'words':
        words ??
        [
          _wordJson(
            headword: 'commute',
            reading: '/kəˈmjuːt/',
            partOfSpeech: 'verb',
            definitions: const ['通勤；往返于工作地点'],
            alternateText: 'commutes',
          ),
          _wordJson(
            headword: 'reservation',
            definitions: const ['预订；预约'],
            alternateText: 'reservations',
          ),
        ],
  };
  if (addUnknownField != null) {
    json[addUnknownField] = 'not allowed';
  }
  if (omitGeneralQuestion || oneQuestionForBase) {
    final firstWord =
        (json['words']! as List<Object?>).first as Map<String, Object?>;
    final questions = firstWord['questions']! as List<Object?>;
    if (omitGeneralQuestion) {
      questions.removeWhere(
        (question) =>
            !(question! as Map<String, Object?>).containsKey('formKey'),
      );
    }
    if (oneQuestionForBase) {
      final baseQuestions = questions.where(
        (question) => (question! as Map<String, Object?>)['formKey'] == 'base',
      );
      if (baseQuestions.length > 1) {
        questions.remove(baseQuestions.last);
      }
    }
  }
  if (duplicateBaseQuestion) {
    final firstWord =
        (json['words']! as List<Object?>).first as Map<String, Object?>;
    final questions = firstWord['questions']! as List<Object?>;
    questions.add(
      Map<String, Object?>.from(questions[1]! as Map<String, Object?>),
    );
  }
  return json;
}

Map<String, Object?> structuredChunkJson() {
  final json = validChunkJson();
  final firstWord =
      (json['words']! as List<Object?>).first as Map<String, Object?>;
  firstWord.remove('forms');
  firstWord['baseForm'] = <String, Object?>{'text': 'commute', 'label': '原形'};
  firstWord['alternateForms'] = <Map<String, Object?>>[
    {'key': 'third_person', 'text': 'commutes', 'label': '第三人称单数'},
  ];
  final questions = firstWord['questions']! as List<Object?>;
  for (var index = 0; index < questions.length; index++) {
    final question = questions[index] as Map<String, Object?>;
    if (question['formKey'] == 'alternate') {
      questions[index] = <String, Object?>{
        ...question,
        'formKey': 'third_person',
      };
    }
  }
  return json;
}

Map<String, Object?> _wordJson({
  required String headword,
  required List<String> definitions,
  required String alternateText,
  String? reading,
  String? partOfSpeech,
}) => {
  'headword': headword,
  if (reading != null) 'reading': reading,
  if (partOfSpeech != null) 'partOfSpeech': partOfSpeech,
  'definitions': definitions,
  'examples': [
    {
      'text': 'An example uses $headword.',
      'translation': '一个使用 $headword 的例句。',
    },
  ],
  'senseKey': '$headword-sense',
  'forms': [
    {'key': 'base', 'text': headword, 'label': '原形'},
    {'key': 'alternate', 'text': alternateText, 'label': '其他形式'},
  ],
  'questions': <Object?>[
    {
      'type': 'choice',
      'stem': '“$headword”在这里最接近哪个意思？',
      'options': [definitions.first, '不相关', '错误', '另一个意思'],
      'answers': [definitions.first],
      'explanation': '这是该词的语境释义。',
    },
    {
      'type': 'fill_blank',
      'stem': 'I ___ by train every day.',
      'answers': [headword],
      'formKey': 'base',
    },
    {
      'type': 'dictation',
      'stem': '听写这个单词。',
      'answers': [headword],
      'formKey': 'base',
    },
    {
      'type': 'fill_blank',
      'stem': 'She ___ to work.',
      'answers': [alternateText],
      'formKey': 'alternate',
    },
    {
      'type': 'choice',
      'stem': '选择 $headword 的词形。',
      'options': [alternateText, headword, '无关词形', '另一个词形'],
      'answers': [alternateText],
      'formKey': 'alternate',
    },
  ],
};
