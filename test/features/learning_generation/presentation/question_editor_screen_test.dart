import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/question_editor_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningWord buildWord() => LearningWord(
  id: 'w.commute',
  headword: 'commute',
  definitions: const ['去上班；通勤'],
  senseKey: 'commute|交通|en',
  forms: const [
    LearningForm(key: 'base', text: 'commute'),
    LearningForm(key: 'third_person', text: 'commutes'),
  ],
  questions: const [],
);

LearningQuestion choiceQuestion() => const LearningQuestion(
  id: 'q.0.0',
  wordId: 'w.commute',
  type: LearningQuestionType.choice,
  stem: '“commute”在这里最接近哪个意思？',
  options: ['通勤', '不相关', '错误', '另一个意思'],
  answers: ['通勤'],
  explanation: '原文分段给出的释义。',
);

Widget questionEditorHarness(QuestionFixture fixture) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () async {
              fixture.result = await QuestionEditorScreen.show(
                context,
                word: fixture.word,
                question: fixture.question,
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
}

class QuestionFixture {
  LearningWord word = buildWord();
  LearningQuestion? question = choiceQuestion();
  QuestionEditorResult? result;
}

Future<void> scrollToField(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    160,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void main() {
  Future<QuestionFixture> openEditor(
    WidgetTester tester, {
    bool newQuestion = false,
  }) async {
    final fixture = QuestionFixture();
    fixture.question = newQuestion ? null : choiceQuestion();
    await tester.pumpWidget(questionEditorHarness(fixture));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return fixture;
  }

  testWidgets('question editor edits choice options and answers', (
    tester,
  ) async {
    final fixture = await openEditor(tester);

    await tester.enterText(find.byKey(const Key('question-stem-field')), '新题干');
    await tester.enterText(
      find.byKey(const Key('question-option-field-0')),
      'commute',
    );
    await tester.tap(find.text('保存题目'));
    await tester.pumpAndSettle();

    final result = fixture.result;
    expect(result, isA<QuestionEditorSaved>());
    final saved = (result as QuestionEditorSaved).question;
    expect(saved.stem, '新题干');
    expect(saved.options.first, 'commute');
    // The answer followed the edited option text.
    expect(saved.answers, ['commute']);
    expect(saved.id, 'q.0.0');
  });

  testWidgets('question editor edits explanation and case sensitivity', (
    tester,
  ) async {
    final fixture = await openEditor(tester);

    await scrollToField(
      tester,
      find.byKey(const Key('question-explanation-field')),
    );
    await tester.enterText(
      find.byKey(const Key('question-explanation-field')),
      '新的解析',
    );
    await scrollToField(
      tester,
      find.byKey(const Key('question-case-sensitive-switch')),
    );
    await tester.tap(find.byKey(const Key('question-case-sensitive-switch')));
    await tester.tap(find.text('保存题目'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as QuestionEditorSaved).question;
    expect(saved.explanation, '新的解析');
  });

  testWidgets('question editor switches type and answers freely', (
    tester,
  ) async {
    final fixture = await openEditor(tester);

    await tester.tap(find.byKey(const Key('question-type-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('填空题').last);
    await tester.pumpAndSettle();
    await scrollToField(
      tester,
      find.byKey(const Key('question-answers-field')),
    );
    await tester.enterText(
      find.byKey(const Key('question-answers-field')),
      '通勤|往返',
    );
    await tester.tap(find.text('保存题目'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as QuestionEditorSaved).question;
    expect(saved.type, LearningQuestionType.fillBlank);
    expect(saved.answers, ['通勤', '往返']);
    expect(saved.options, isEmpty);
  });

  testWidgets('a new question gets a generated uuid', (tester) async {
    final fixture = await openEditor(tester, newQuestion: true);

    await tester.enterText(find.byKey(const Key('question-stem-field')), '新题');
    await tester.tap(find.text('保存题目'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as QuestionEditorSaved).question;
    expect(saved.id, isNot(''));
    expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
          .hasMatch(saved.id),
      isTrue,
    );
    expect(saved.wordId, 'w.commute');
  });

  testWidgets('delete returns a deleted result', (tester) async {
    final fixture = await openEditor(tester);

    await scrollToField(tester, find.byKey(const Key('delete-question')));
    await tester.tap(find.byKey(const Key('delete-question')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<QuestionEditorDeleted>());
  });

  testWidgets('cancel keeps the question unchanged', (tester) async {
    final fixture = await openEditor(tester);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<QuestionEditorCancelled>());
  });
  testWidgets('changing the correct option asks before losing edits', (
    tester,
  ) async {
    final fixture = await openEditor(tester);

    await tester.tap(find.byKey(const Key('question-option-checkbox-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(fixture.result, isNull);

    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<QuestionEditorCancelled>());
  });

  testWidgets('dirty question editor asks before losing edits', (tester) async {
    final fixture = await openEditor(tester);

    await tester.enterText(find.byKey(const Key('question-stem-field')), '改');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(fixture.result, isNull);

    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<QuestionEditorCancelled>());
  });
}
