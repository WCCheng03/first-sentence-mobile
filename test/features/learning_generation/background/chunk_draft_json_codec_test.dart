import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/chunk_draft_json_codec.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  test('chunk draft JSON round-trips all contract fields', () {
    const draft = ChunkDraft(
      title: '测试标题',
      description: '测试描述',
      language: LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
      words: [
        ChunkWordDraft(
          headword: 'commute',
          reading: null,
          partOfSpeech: 'verb',
          definitions: ['通勤'],
          examples: [LearningExample(text: 'I commute.', translation: null)],
          senseKey: 'commute',
          forms: [
            LearningForm(key: 'base', text: 'commute', label: null),
            LearningForm(key: 'plural', text: 'commutes', label: '三单'),
          ],
          questions: [
            ChunkQuestionDraft(
              type: LearningQuestionType.choice,
              stem: 'commute 的意思？',
              options: ['通勤', '住宿'],
              answers: ['通勤'],
              explanation: null,
              caseSensitive: false,
              formKey: null,
            ),
            ChunkQuestionDraft(
              type: LearningQuestionType.fillBlank,
              stem: 'I ___ by train.',
              options: [],
              answers: ['commute'],
              explanation: '原句',
              caseSensitive: false,
              formKey: 'base',
            ),
            ChunkQuestionDraft(
              type: LearningQuestionType.dictation,
              stem: '听写。',
              options: [],
              answers: ['commute'],
              explanation: null,
              caseSensitive: false,
              formKey: 'base',
            ),
            ChunkQuestionDraft(
              type: LearningQuestionType.fillBlank,
              stem: 'She ___ by train.',
              options: [],
              answers: ['commutes'],
              explanation: null,
              caseSensitive: false,
              formKey: 'plural',
            ),
            ChunkQuestionDraft(
              type: LearningQuestionType.choice,
              stem: '选择三单形式。',
              options: ['commutes', 'commute'],
              answers: ['commutes'],
              explanation: null,
              caseSensitive: false,
              formKey: 'plural',
            ),
          ],
        ),
      ],
    );

    final codec = const ChunkDraftJsonCodec();
    final json = codec.encode(draft);
    final decoded = codec.decode(json);

    final encoded = jsonEncode(json);
    expect(encoded, contains('title'));
    expect(encoded, contains('description'));
    expect(encoded, contains('language'));
    expect(encoded, contains('words'));
    expect(encoded, contains('questions'));
    expect(encoded, contains('formKey'));
    expect(encoded, contains('"forms"'));
    expect(encoded, isNot(contains('"baseForm"')));
    expect(encoded, isNot(contains('"alternateForms"')));
    expect(decoded.title, draft.title);
    expect(decoded.words.single.questions, hasLength(5));
    expect(decoded.words.single.forms[1].label, '三单');
  });
}
