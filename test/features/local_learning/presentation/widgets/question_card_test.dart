import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/widgets/question_card.dart';

final CanonicalWord _word = buildCanonicalWords([
  SourceWord(
    packId: 'pack.test',
    languageCode: 'en',
    word: const LearningWord(
      id: 'word.study',
      headword: 'study',
      senseKey: 'learning',
      forms: [LearningForm(key: 'base', text: 'study')],
      definitions: ['学习'],
      questions: [],
    ),
  ),
]).single;

Widget _card({
  bool busy = false,
  bool regenerating = false,
  String? message,
  VoidCallback? onPlay,
  VoidCallback? onRegenerate,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: QuestionCard(
        word: _word,
        onPlayAudio: onPlay ?? () {},
        onRegenerateAudio: onRegenerate ?? () {},
        audioBusy: busy,
        audioRegenerating: regenerating,
        audioMessage: message,
      ),
    ),
  );
}

void main() {
  testWidgets('shows replay action and disables it while busy', (tester) async {
    await tester.pumpWidget(_card(busy: true));

    expect(find.text('正在生成发音…'), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const Key('study-play-audio')),
    );
    expect(button.onPressed, isNull);
    final regenerateButton = tester.widget<TextButton>(
      find.byKey(const Key('study-regenerate-audio')),
    );
    expect(regenerateButton.onPressed, isNull);
  });

  testWidgets('shows retry action and safe message after failure', (
    tester,
  ) async {
    await tester.pumpWidget(_card(message: '请先在 AI 语音设置中配置 MiMo API Key。'));

    expect(find.text('重试发音'), findsOneWidget);
    expect(find.text('请先在 AI 语音设置中配置 MiMo API Key。'), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const Key('study-play-audio')),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('regenerates pronunciation from the explicit action', (
    tester,
  ) async {
    var regenerated = 0;
    await tester.pumpWidget(_card(onRegenerate: () => regenerated++));

    expect(find.text('重新生成发音'), findsOneWidget);
    await tester.tap(find.byKey(const Key('study-regenerate-audio')));

    expect(regenerated, 1);
  });

  testWidgets('shows regeneration progress on its own action', (tester) async {
    await tester.pumpWidget(_card(busy: true, regenerating: true));

    expect(find.text('正在重新生成…'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.byKey(const Key('study-regenerate-audio')),
    );
    expect(button.onPressed, isNull);
  });
}
