import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/word_editor_sheet.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningWord buildWord() => LearningWord(
  id: 'w.commute',
  headword: 'commute',
  reading: null,
  partOfSpeech: 'verb',
  definitions: const ['去上班；通勤'],
  examples: const [
    LearningExample(text: 'She commutes by train.', translation: '她坐火车通勤。'),
  ],
  senseKey: 'commute|交通|en',
  forms: const [
    LearningForm(key: 'base', text: 'commute'),
    LearningForm(key: 'third_person', text: 'commutes', label: '三单'),
  ],
  questions: [
    LearningQuestion(
      id: 'q.0.0',
      wordId: 'w.commute',
      type: LearningQuestionType.choice,
      stem: '“commute”在这里最接近哪个意思？',
      options: const ['通勤', '不相关'],
      answers: const ['通勤'],
    ),
    LearningQuestion(
      id: 'q.0.1',
      wordId: 'w.commute',
      type: LearningQuestionType.fillBlank,
      stem: 'She _____ by train. _____。',
      answers: const ['commutes'],
      formKey: 'third_person',
    ),
  ],
);

Widget wordSheetHarness(WordFixture fixture) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () async {
              fixture.result = await WordEditorSheet.show(
                context,
                word: fixture.word,
                sourceExcerpt: 'She commutes by train.',
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
}

class WordFixture {
  LearningWord word = buildWord();
  WordEditorResult? result;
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
  Future<WordFixture> openSheet(WidgetTester tester) async {
    final fixture = WordFixture();
    await tester.pumpWidget(wordSheetHarness(fixture));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return fixture;
  }

  testWidgets('word sheet edits fields and returns a saved result', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    expect(find.byKey(const Key('word-domain-field')), findsNothing);
    await tester.enterText(
      find.byKey(const Key('word-definition-field-0')),
      '新释义',
    );
    await tester.enterText(
      find.byKey(const Key('word-headword-field')),
      'commuted',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final result = fixture.result;
    expect(result, isA<WordEditorSaved>());
    final saved = (result as WordEditorSaved).word;
    expect(saved.definitions.single, '新释义');
    expect(saved.headword, 'commuted');
    expect(saved.senseKey, 'commute|交通|en');
    expect(saved.questions, hasLength(2));
  });

  testWidgets('dirty word editor asks before losing edits', (tester) async {
    final fixture = await openSheet(tester);

    await tester.enterText(
      find.byKey(const Key('word-headword-field')),
      'changed',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(fixture.result, isNull);

    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(fixture.result, isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<WordEditorCancelled>());
  });

  testWidgets('newly added definitions ask before losing edits', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await scrollToField(tester, find.byKey(const Key('add-definition')));
    await tester.tap(find.byKey(const Key('add-definition')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('word-definition-field-1')),
      '补充释义',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);

    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<WordEditorCancelled>());
  });

  testWidgets('clean word editor closes without a confirm dialog', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsNothing);
    expect(fixture.result, isA<WordEditorCancelled>());
  });

  testWidgets('word sheet edits part of speech and example text', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await scrollToField(
      tester,
      find.byKey(const Key('word-part-of-speech-field')),
    );
    await tester.enterText(
      find.byKey(const Key('word-part-of-speech-field')),
      'noun',
    );
    await scrollToField(tester, find.byKey(const Key('word-example-field-0')));
    await tester.enterText(
      find.byKey(const Key('word-example-field-0')),
      'He commutes by bus.',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as WordEditorSaved).word;
    expect(saved.partOfSpeech, 'noun');
    expect(saved.examples.single.text, 'He commutes by bus.');
  });

  testWidgets('word sheet opens the question editor and applies the result', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await scrollToField(tester, find.byKey(const Key('word-question-0')));
    await tester.tap(find.byKey(const Key('word-question-0')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('question-stem-field')),
      '改后的题干',
    );
    await tester.tap(find.text('保存题目'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as WordEditorSaved).word;
    expect(saved.questions[0].stem, '改后的题干');
    expect(saved.questions[1].stem, buildWord().questions[1].stem);
  });

  testWidgets('word sheet edits form key and label and remaps questions', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await scrollToField(
      tester,
      find.byKey(const Key('word-form-key-third_person')),
    );
    await tester.enterText(
      find.byKey(const Key('word-form-key-third_person')),
      'plural',
    );
    await tester.enterText(
      find.byKey(const Key('word-form-label-third_person')),
      '复数',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as WordEditorSaved).word;
    final edited = saved.forms.firstWhere((form) => form.key == 'plural');
    expect(edited.label, '复数');
    expect(saved.questions[1].formKey, 'plural');
  });

  testWidgets('base form cannot be deleted', (tester) async {
    await openSheet(tester);
    await scrollToField(tester, find.byKey(const Key('delete-form-base')));

    final deleteBase = tester.widget<IconButton>(
      find.byKey(const Key('delete-form-base')),
    );
    expect(deleteBase.onPressed, isNull);
  });

  testWidgets('delete form with questions asks for confirmation', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await scrollToField(
      tester,
      find.byKey(const Key('delete-form-third_person')),
    );
    await tester.tap(find.byKey(const Key('delete-form-third_person')));
    await tester.pumpAndSettle();
    expect(find.text('删除词形会同时删除关联题目'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as WordEditorSaved).word;
    expect(saved.forms.map((form) => form.key), ['base']);
    expect(saved.questions, hasLength(1));
  });

  testWidgets('deleting a word returns a deleted result', (tester) async {
    final fixture = await openSheet(tester);

    await tester.tap(find.byKey(const Key('delete-word')));
    await tester.pumpAndSettle();
    expect(find.textContaining('全部题目'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<WordEditorDeleted>());
  });

  testWidgets('re-review asks for cost confirmation first', (tester) async {
    final fixture = await openSheet(tester);

    await tester.tap(find.byKey(const Key('re-review-word')));
    await tester.pumpAndSettle();
    expect(find.textContaining('可能产生费用'), findsOneWidget);

    await tester.tap(find.text('重新校对'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<WordEditorReReviewRequested>());
  });

  testWidgets('dirty editor asks before re-review discards unsaved edits', (
    tester,
  ) async {
    final fixture = await openSheet(tester);

    await tester.enterText(
      find.byKey(const Key('word-headword-field')),
      '手动改名',
    );
    await tester.tap(find.byKey(const Key('re-review-word')));
    await tester.pumpAndSettle();

    // Unsaved edits must be confirmed before the re-review replaces the word.
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(fixture.result, isNull);

    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(fixture.result, isNull);
    expect(find.text('编辑词条'), findsOneWidget);

    // Discarding the edits continues into the cost confirmation.
    await tester.tap(find.byKey(const Key('re-review-word')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.textContaining('可能产生费用'), findsOneWidget);

    await tester.tap(find.text('重新校对'));
    await tester.pumpAndSettle();
    expect(fixture.result, isA<WordEditorReReviewRequested>());
  });
  testWidgets('closing without saving returns cancelled', (tester) async {
    final fixture = await openSheet(tester);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(fixture.result, isA<WordEditorCancelled>());
  });

  testWidgets('word sheet edits form text', (tester) async {
    final fixture = await openSheet(tester);

    await scrollToField(
      tester,
      find.byKey(const Key('word-form-text-third_person')),
    );
    await tester.enterText(
      find.byKey(const Key('word-form-text-third_person')),
      'commuted',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final saved = (fixture.result as WordEditorSaved).word;
    expect(
      saved.forms.firstWhere((form) => form.key == 'third_person').text,
      'commuted',
    );
  });
}
