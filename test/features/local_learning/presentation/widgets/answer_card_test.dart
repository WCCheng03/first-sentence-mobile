import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/widgets/answer_card.dart';

const _question = LearningQuestion(
  id: 'q.choice',
  type: LearningQuestionType.choice,
  stem: 'Choose one.',
  options: ['first', 'second'],
  answers: ['first'],
);

class _ZeroRandom implements Random {
  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;

  @override
  int nextInt(int max) => 0;
}

Widget _card({
  required LearningQuestion question,
  bool enabled = true,
  bool wrongAnswer = false,
  String? attemptId,
  String? referenceAnswer,
  int? selectedOptionIndex,
  Random? random,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: AnswerCard(
        question: question,
        enabled: enabled,
        wrongAnswer: wrongAnswer,
        attemptId: attemptId,
        referenceAnswer: referenceAnswer,
        selectedOptionIndex: selectedOptionIndex,
        onChoice: (_) {},
        onText: (_) {},
        onContinue: () async {},
        random: random,
      ),
    ),
  );
}

int _displayIndexOf(WidgetTester tester, String optionText) {
  for (var index = 0; ; index++) {
    final option = find.byKey(Key('choice-option-$index'));
    if (option.evaluate().isEmpty) {
      fail('No option found with text "$optionText"');
    }
    final hasText = find
        .descendant(of: option, matching: find.byType(Text))
        .evaluate()
        .any((element) => (element.widget as Text).data == optionText);
    if (hasText) {
      return index;
    }
  }
}

BoxDecoration _decoration(WidgetTester tester, int displayIndex) {
  final container = tester.widget<Container>(
    find
        .descendant(
          of: find.byKey(Key('choice-option-$displayIndex')),
          matching: find.byType(Container),
        )
        .first,
  );
  return container.decoration! as BoxDecoration;
}

void main() {
  testWidgets('choice options expose selected radio semantics', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: AnswerCard(
            question: _question,
            enabled: true,
            wrongAnswer: false,
            attemptId: null,
            onChoice: (_) {},
            onText: (_) {},
            onContinue: () async {},
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('choice-option-1')));
    await tester.pump();

    final selected = tester.getSemantics(
      find.byKey(const Key('choice-option-1')),
    );
    expect(selected.flagsCollection.isButton, isTrue);
    expect(selected.flagsCollection.isSelected.name, 'isTrue');
    expect(selected.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
    semantics.dispose();
  });

  testWidgets('choice options shuffle and map back to canonical indexes', (
    tester,
  ) async {
    int? submittedChoice;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: AnswerCard(
            question: _question,
            enabled: true,
            wrongAnswer: false,
            attemptId: null,
            random: _ZeroRandom(),
            onChoice: (choice) => submittedChoice = choice,
            onText: (_) {},
            onContinue: () async {},
          ),
        ),
      ),
    );

    expect(
      tester.getTopLeft(find.text('second')).dy,
      lessThan(tester.getTopLeft(find.text('first')).dy),
    );
    await tester.tap(find.byKey(const Key('choice-option-0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pump();
    expect(submittedChoice, 1);
  });

  testWidgets(
    'wrong choice colors correct and selected options and shows its word',
    (tester) async {
      await tester.pumpWidget(
        _card(
          question: const LearningQuestion(
            id: 'q.choice',
            type: LearningQuestionType.choice,
            stem: 'Choose one.',
            options: ['first', 'second', 'third'],
            answers: ['first'],
            optionWords: ['study', 'travel', 'music'],
          ),
          wrongAnswer: true,
          attemptId: 'attempt.1',
          referenceAnswer: 'first',
          selectedOptionIndex: 1,
          random: _ZeroRandom(),
        ),
      );
      await tester.pump();
      final tokens = tester.element(find.byType(AnswerCard)).tokens;
      final correctIndex = _displayIndexOf(tester, 'first');
      final wrongIndex = _displayIndexOf(tester, 'second');
      final otherIndex = _displayIndexOf(tester, 'third');

      expect(
        _decoration(tester, correctIndex).color,
        Color.alphaBlend(tokens.green.withValues(alpha: 0.12), tokens.paper),
      );
      expect(
        _decoration(tester, wrongIndex).color,
        Color.alphaBlend(tokens.red.withValues(alpha: 0.12), tokens.paper),
      );
      expect(_decoration(tester, otherIndex).color, tokens.paper);
      expect(find.text('travel'), findsOneWidget);
      expect(find.text('study'), findsNothing);
      expect(find.text('music'), findsNothing);
    },
  );

  testWidgets('wrong choice without matching optionWords only colors options', (
    tester,
  ) async {
    await tester.pumpWidget(
      _card(
        question: _question,
        wrongAnswer: true,
        attemptId: 'attempt.1',
        referenceAnswer: 'first',
        selectedOptionIndex: 1,
        random: _ZeroRandom(),
      ),
    );
    await tester.pump();
    final tokens = tester.element(find.byType(AnswerCard)).tokens;
    expect(
      _decoration(tester, _displayIndexOf(tester, 'second')).color,
      Color.alphaBlend(tokens.red.withValues(alpha: 0.12), tokens.paper),
    );
    expect(find.byKey(const Key('choice-option-word-0')), findsNothing);
    expect(find.byKey(const Key('choice-option-word-1')), findsNothing);
  });

  testWidgets('wrong choice ignores out-of-range selected indices', (
    tester,
  ) async {
    await tester.pumpWidget(
      _card(
        question: _question,
        wrongAnswer: true,
        attemptId: 'attempt.1',
        referenceAnswer: 'first',
        selectedOptionIndex: 9,
      ),
    );
    await tester.pump();
    final tokens = tester.element(find.byType(AnswerCard)).tokens;
    expect(
      _decoration(tester, _displayIndexOf(tester, 'first')).color,
      Color.alphaBlend(tokens.green.withValues(alpha: 0.12), tokens.paper),
    );
    expect(
      _decoration(tester, _displayIndexOf(tester, 'second')).color,
      tokens.paper,
    );
  });

  testWidgets('wrong choice semantics announce correct and selected states', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _card(
        question: const LearningQuestion(
          id: 'q.choice',
          type: LearningQuestionType.choice,
          stem: 'Choose one.',
          options: ['first', 'second'],
          answers: ['first'],
          optionWords: ['study', 'travel'],
        ),
        wrongAnswer: true,
        attemptId: 'attempt.1',
        referenceAnswer: 'first',
        selectedOptionIndex: 1,
        random: _ZeroRandom(),
      ),
    );
    await tester.pump();
    final correct = tester
        .getSemantics(
          find.byKey(Key('choice-option-${_displayIndexOf(tester, 'first')}')),
        )
        .getSemanticsData();
    final wrong = tester
        .getSemantics(
          find.byKey(Key('choice-option-${_displayIndexOf(tester, 'second')}')),
        )
        .getSemanticsData();
    expect(correct.label, contains('正确答案'));
    expect(wrong.label, contains('你的选择，对应 travel'));
    expect(wrong.flagsCollection.isSelected.name, 'isTrue');
    semantics.dispose();
  });
}
