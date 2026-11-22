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
}
