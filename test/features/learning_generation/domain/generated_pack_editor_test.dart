import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_editor.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningQuestion question({
  required String id,
  String? formKey,
  String stem = '题干',
}) {
  final isFormQuestion = formKey != null;
  return LearningQuestion(
    id: id,
    wordId: 'w.commute',
    type: isFormQuestion
        ? LearningQuestionType.fillBlank
        : LearningQuestionType.choice,
    stem: isFormQuestion ? '$stem _____。' : stem,
    answers: isFormQuestion ? const ['commutes'] : const ['通勤'],
    options: isFormQuestion ? const [] : const ['通勤', '不相关'],
    formKey: formKey,
  );
}

LearningWord commute() => LearningWord(
  id: 'w.commute',
  headword: 'commute',
  definitions: const ['去上班；通勤'],
  senseKey: 'commute|交通|en',
  forms: const [
    LearningForm(key: 'base', text: 'commute'),
    LearningForm(key: 'third_person', text: 'commutes', label: '三单'),
  ],
  questions: [
    question(id: 'q.0.0'),
    question(id: 'q.0.1'),
    question(id: 'q.0.2', formKey: 'third_person'),
  ],
);

LearningWord reservation() => LearningWord(
  id: 'w.reservation',
  headword: 'reservation',
  definitions: const ['预订'],
  senseKey: 'reservation|住宿|en',
  forms: const [LearningForm(key: 'base', text: 'reservation')],
  questions: [question(id: 'q.1.0', stem: '预订题')],
);

LearningContentFile file() => LearningContentFile(
  exportedAt: DateTime.utc(2026, 10, 27),
  packs: [
    LearningPack(
      id: 'pack.generated',
      version: 1,
      title: '通勤英语',
      description: '测试资料包',
      language: const LearningLanguage(code: 'en', name: '英语'),
      words: [commute(), reservation()],
      contentHash: 'hash',
      source: LearningSourceMetadata(
        kind: 'txt',
        fileName: 'notes.txt',
        sha256: 'a' * 64,
      ),
    ),
  ],
);

LearningQuestion newQuestion() => question(id: 'q.0.3', stem: '新增题');

void main() {
  const editor = GeneratedPackEditor();

  test('editing a word replaces only that word', () {
    final edited = LearningWord(
      id: 'w.commute',
      headword: 'commute',
      definitions: const ['通勤'],
      senseKey: 'commute|交通|en',
      forms: commute().forms,
      questions: commute().questions,
    );

    final updated = editor.updateWord(file(), 0, edited);

    expect(updated.packs.single.words[0].definitions, ['通勤']);
    expect(updated.packs.single.words[1].headword, 'reservation');
    // The input file stays untouched.
    expect(file().packs.single.words[0].definitions, ['去上班；通勤']);
  });

  test('updatePack edits metadata and keeps words', () {
    final updated = editor.updatePack(
      file(),
      title: '新标题',
      description: '新描述',
      language: const LearningLanguage(code: 'ja', name: '日语'),
      sourceFileName: 'other.md',
    );

    final pack = updated.packs.single;
    expect(pack.title, '新标题');
    expect(pack.description, '新描述');
    expect(pack.language.code, 'ja');
    expect(pack.source?.fileName, 'other.md');
    expect(pack.source?.kind, 'txt');
    expect(pack.words, hasLength(2));
  });

  test('empty source file name clears the recorded file name', () {
    final updated = editor.updatePack(file(), sourceFileName: '');

    expect(updated.packs.single.source?.fileName, isNull);
  });

  test('adding and deleting a question preserves other questions', () {
    final added = editor.addQuestion(file(), 0, newQuestion());
    expect(added.packs.single.words[0].questions, hasLength(4));
    expect(added.packs.single.words[0].questions.last.id, 'q.0.3');

    final deleted = editor.deleteQuestion(added, 0, 0);
    expect(deleted.packs.single.words[0].questions, hasLength(3));
    expect(deleted.packs.single.words[0].questions.map((item) => item.id), [
      'q.0.1',
      'q.0.2',
      'q.0.3',
    ]);
  });

  test('updateQuestion replaces only the target question', () {
    final edited = question(id: 'q.0.1', stem: '改后的题干');
    final updated = editor.updateQuestion(file(), 0, 1, edited);

    expect(updated.packs.single.words[0].questions[1].stem, '改后的题干');
    expect(updated.packs.single.words[0].questions[0].stem, '题干');
  });

  test('deleting a word removes all of its questions', () {
    final updated = editor.deleteWord(file(), 0);

    expect(updated.packs.single.words.map((word) => word.headword), [
      'reservation',
    ]);
  });

  test('deleting a form removes questions bound to that form', () {
    final updated = editor.deleteForm(file(), 0, 'third_person');

    expect(updated.packs.single.words[0].forms.map((form) => form.key), [
      'base',
    ]);
    expect(updated.packs.single.words[0].questions.map((item) => item.id), [
      'q.0.0',
      'q.0.1',
    ]);
  });

  test('out-of-range indexes throw', () {
    expect(() => editor.updateWord(file(), 5, commute()), throwsRangeError);
    expect(() => editor.deleteQuestion(file(), 0, 9), throwsRangeError);
  });
}
