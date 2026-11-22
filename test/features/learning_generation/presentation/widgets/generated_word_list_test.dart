import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/generated_word_list.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningWord _word(String id, String headword) {
  return LearningWord(
    id: id,
    headword: headword,
    definitions: ['$headword 的释义'],
    senseKey: 'sense-$id',
    forms: [LearningForm(key: 'base', text: headword)],
    questions: [
      LearningQuestion(
        id: 'q.$id.0',
        wordId: id,
        type: LearningQuestionType.choice,
        stem: '题干',
        answers: const ['答案'],
        options: const ['答案', '干扰'],
      ),
    ],
  );
}

Widget _harness(
  List<LearningWord> words, {
  Set<String> errorWordIds = const {},
  Set<String> noticeWordIds = const {},
  ValueChanged<LearningWord>? onTap,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: GeneratedWordList(
        words: words,
        errorWordIds: errorWordIds,
        noticeWordIds: noticeWordIds,
        onTap: onTap ?? (_) {},
      ),
    ),
  );
}

void main() {
  testWidgets('renders words in pack order', (tester) async {
    final words = [
      _word('w.a', 'alpha'),
      _word('w.b', 'beta'),
      _word('w.c', 'gamma'),
    ];
    await tester.pumpWidget(_harness(words));
    await tester.pump();

    final alphaTop = tester.getTopLeft(find.text('alpha')).dy;
    final betaTop = tester.getTopLeft(find.text('beta')).dy;
    final gammaTop = tester.getTopLeft(find.text('gamma')).dy;
    expect(alphaTop, lessThan(betaTop));
    expect(betaTop, lessThan(gammaTop));
  });

  testWidgets('shows error and notice markers only for marked words', (
    tester,
  ) async {
    final words = [
      _word('w.a', 'alpha'),
      _word('w.b', 'beta'),
      _word('w.c', 'gamma'),
    ];
    await tester.pumpWidget(
      _harness(words, errorWordIds: {'w.a'}, noticeWordIds: {'w.c'}),
    );
    await tester.pump();

    expect(find.text('校验错误'), findsOneWidget);
    expect(find.text('注意'), findsOneWidget);
  });

  testWidgets('reports the tapped word', (tester) async {
    final words = [_word('w.a', 'alpha'), _word('w.b', 'beta')];
    LearningWord? tapped;
    await tester.pumpWidget(_harness(words, onTap: (word) => tapped = word));
    await tester.pump();

    await tester.tap(find.text('beta'));
    expect(tapped?.id, 'w.b');
  });

  testWidgets('uses a lazy list for large packs', (tester) async {
    final words = [
      for (var index = 0; index < 60; index++) _word('w.$index', 'word$index'),
    ];
    await tester.pumpWidget(_harness(words));
    await tester.pump();

    expect(find.byKey(const Key('generated-word-list')), findsOneWidget);
    expect(find.text('word59'), findsNothing);
  });
}
