import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/generated_pack_summary.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

LearningContentFile buildFile() {
  return LearningContentFile(
    packs: [
      LearningPack(
        id: 'pack.1',
        version: 1,
        title: '生成资料包',
        language: const LearningLanguage(code: 'en', name: '英语'),
        words: [
          LearningWord(
            id: 'w.1',
            headword: 'commute',
            definitions: const ['通勤'],
            senseKey: 'commute|交通|en',
            forms: const [LearningForm(key: 'base', text: 'commute')],
            questions: const [
              LearningQuestion(
                id: 'q.1',
                type: LearningQuestionType.fillBlank,
                stem: 'I ___ by train.',
                answers: ['commute'],
                formKey: 'base',
              ),
              LearningQuestion(
                id: 'q.2',
                type: LearningQuestionType.dictation,
                stem: '听写这个单词。',
                answers: ['commute'],
                formKey: 'base',
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

Widget harness({
  int reviewChangedCount = 3,
  VoidCallback? onViewDiffs,
  int skippedWordCount = 0,
  int skippedChunkCount = 0,
  VoidCallback? onViewSkipped,
  VoidCallback? onRetrySkipped,
  bool retrySkippedDisabled = false,
  double textScale = 1,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: SingleChildScrollView(
          child: GeneratedPackSummary(
            file: buildFile(),
            reviewChangedCount: reviewChangedCount,
            onViewDiffs: onViewDiffs,
            skippedWordCount: skippedWordCount,
            skippedChunkCount: skippedChunkCount,
            onViewSkipped: onViewSkipped,
            onRetrySkipped: onRetrySkipped,
            retrySkippedDisabled: retrySkippedDisabled,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('summary shows how many words the review pass changed', (
    tester,
  ) async {
    await tester.pumpWidget(harness());

    expect(find.text('自动校对修改了 3 个词'), findsOneWidget);
    expect(find.text('已自动校对 3 轮'), findsNothing);
    expect(find.text('领域'), findsNothing);
  });

  testWidgets('summary opens the review diff sheet', (tester) async {
    var taps = 0;
    await tester.pumpWidget(harness(onViewDiffs: () => taps++));

    await tester.tap(find.text('查看校对差异'));
    await tester.pump();

    expect(taps, 1);
  });

  testWidgets('large text stacks review actions below the summary', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      harness(
        textScale: 2,
        onViewDiffs: () {},
        skippedWordCount: 2,
        onViewSkipped: () {},
        onRetrySkipped: () {},
      ),
    );

    expect(find.text('自动校对修改了 3 个词'), findsOneWidget);
    expect(find.text('查看校对差异'), findsOneWidget);
    expect(find.text('2 道题'), findsOneWidget);
    expect(find.text('已跳过 2 个词'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final summaryBottom = tester.getBottomLeft(find.text('自动校对修改了 3 个词')).dy;
    final actionTop = tester.getTopLeft(find.text('查看校对差异')).dy;
    expect(actionTop, greaterThan(summaryBottom));
    expect(
      tester.getTopLeft(find.byKey(const Key('view-skipped-units'))).dy,
      greaterThan(summaryBottom),
    );
  });

  testWidgets('summary hides the skipped banner when nothing was skipped', (
    tester,
  ) async {
    await tester.pumpWidget(harness());

    expect(find.byKey(const Key('skipped-words-banner')), findsNothing);
    expect(find.byKey(const Key('view-skipped-units')), findsNothing);
    expect(find.byKey(const Key('retry-skipped-words')), findsNothing);
  });

  testWidgets('summary exposes skipped words and both follow-up actions', (
    tester,
  ) async {
    var viewed = 0;
    var retried = 0;
    await tester.pumpWidget(
      harness(
        skippedWordCount: 2,
        onViewSkipped: () => viewed++,
        onRetrySkipped: () => retried++,
      ),
    );

    expect(find.byKey(const Key('skipped-words-banner')), findsOneWidget);
    expect(find.text('已跳过 2 个词'), findsOneWidget);

    await tester.tap(find.byKey(const Key('view-skipped-units')));
    await tester.tap(find.byKey(const Key('retry-skipped-words')));

    expect(viewed, 1);
    expect(retried, 1);
  });

  testWidgets('summary disables backfill while it is busy', (tester) async {
    await tester.pumpWidget(
      harness(
        skippedWordCount: 1,
        onRetrySkipped: () {},
        retrySkippedDisabled: true,
      ),
    );

    final button = tester.widget<TextButton>(
      find.byKey(const Key('retry-skipped-words')),
    );
    expect(button.onPressed, isNull);
    expect(find.text('已跳过 1 个词'), findsOneWidget);
  });

  testWidgets('chunk-only gaps show safe text and both follow-up actions', (
    tester,
  ) async {
    var viewed = 0;
    var retried = 0;
    await tester.pumpWidget(
      harness(
        skippedChunkCount: 2,
        onViewSkipped: () => viewed++,
        onRetrySkipped: () => retried++,
      ),
    );

    expect(find.byKey(const Key('skipped-words-banner')), findsOneWidget);
    expect(find.text('已跳过 2 段'), findsOneWidget);
    expect(find.text('已跳过 0 个词'), findsNothing);

    await tester.tap(find.byKey(const Key('view-skipped-units')));
    await tester.tap(find.byKey(const Key('retry-skipped-words')));

    expect(viewed, 1);
    expect(retried, 1);
  });

  testWidgets('word and chunk counts keep the exact scoped copy', (
    tester,
  ) async {
    await tester.pumpWidget(harness(skippedWordCount: 3, skippedChunkCount: 1));

    expect(find.text('已跳过 3 个词'), findsOneWidget);
    expect(find.text('已跳过 1 段'), findsOneWidget);
  });

  testWidgets('summary stacks gap actions below 320px', (tester) async {
    tester.view.physicalSize = const Size(300, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      harness(
        skippedWordCount: 2,
        skippedChunkCount: 1,
        onViewSkipped: () {},
        onRetrySkipped: () {},
      ),
    );

    expect(find.text('已跳过 2 个词'), findsOneWidget);
    expect(find.text('已跳过 1 段'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final summaryBottom = tester.getBottomLeft(find.text('已跳过 2 个词')).dy;
    final actionTop = tester
        .getTopLeft(find.byKey(const Key('view-skipped-units')))
        .dy;
    expect(actionTop, greaterThan(summaryBottom));
  });
}
