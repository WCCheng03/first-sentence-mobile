import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_asr_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/local_message_bubble.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_providers.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_session_controller.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_evaluator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_generator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_content_resolver.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/widgets/sentence_practice_attempt_timeline.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/widgets/sentence_practice_composer.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/widgets/sentence_practice_feedback_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/harness.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  testWidgets('sentence practice voice error retries retained upload', (
    tester,
  ) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    var retries = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SentencePracticeComposer(
            textController: text,
            mode: SentencePracticeInputMode.voice,
            editable: true,
            voiceState: const VoiceInputState(
              errorMessage: '网络连接失败，请检查网络后重试',
              failureAction: VoiceInputFailureAction.retryUpload,
            ),
            showBestEffortNotice: false,
            onChanged: (_) {},
            onModeChanged: (_) {},
            onStartRecording: () {},
            onFinishRecording: () {},
            onCancelRecording: () {},
            onRetryUpload: () => retries++,
          ),
        ),
      ),
    );

    expect(
      find.byKey(const Key('sentence-practice-voice-retry')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('sentence-practice-voice-retry')));
    await tester.pump();
    expect(retries, 1);
  });

  testWidgets('sentence practice can cancel a transcribing upload', (
    tester,
  ) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    var cancels = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SentencePracticeComposer(
            textController: text,
            mode: SentencePracticeInputMode.voice,
            editable: true,
            voiceState: const VoiceInputState(
              status: VoiceInputStatus.transcribing,
            ),
            showBestEffortNotice: false,
            onChanged: (_) {},
            onModeChanged: (_) {},
            onStartRecording: () {},
            onFinishRecording: () {},
            onCancelRecording: () => cancels++,
          ),
        ),
      ),
    );

    expect(
      find.byKey(const Key('sentence-practice-voice-cancel')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('sentence-practice-voice-cancel')));
    await tester.pump();
    expect(cancels, 1);
  });

  testWidgets('changing practice item discards retained voice retry', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(
      questionCount: 2,
      transcriber: FakeSpeechTranscriber(
        error: const CloudEngineException(
          modality: AiModality.asr,
          providerLabel: 'ASR',
          kind: CloudFailureKind.network,
        ),
      ),
    );
    await _pumpPractice(tester, harness);
    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pump();
    await harness.voice.startRecording();
    await harness.voice.finishRecording(delivery: VoiceInputDelivery.text);
    await tester.pumpAndSettle();

    expect(
      harness.voice.state.failureAction,
      VoiceInputFailureAction.retryUpload,
    );

    await harness.controller.selectQuestion(
      harness.controller.state.snapshot!.items[1].id,
    );
    await tester.pumpAndSettle();

    expect(harness.voice.state.errorMessage, isNull);
    expect(harness.voice.state.failureAction, isNull);
    expect(
      find.byKey(const Key('sentence-practice-voice-retry')),
      findsNothing,
    );
  });

  testWidgets('renders target gloss and three feedback sections', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);

    expect(find.text('be supposed to'), findsOneWidget);
    expect(find.text('切题'), findsOneWidget);
    expect(find.text('语法'), findsOneWidget);
    expect(find.text('自然度'), findsOneWidget);
    expect(find.text('查看参考表达'), findsOneWidget);
    expect(find.textContaining('分'), findsNothing);
    expect(find.byType(LocalMessageBubble), findsNothing);
  });

  testWidgets(
    'viewing reference is collapsed by default and marks the attempt',
    (tester) async {
      useTallSurface(tester);
      final harness = await _PracticeHarness.create();
      await harness.gradeCurrentAnswer();

      await _pumpPractice(tester, harness);
      final referenceInFeedback = find.descendant(
        of: find.byType(SentencePracticeFeedbackCard),
        matching: find.text('I was supposed to arrive earlier.'),
      );
      expect(referenceInFeedback, findsNothing);
      expect(harness.controller.state.referenceViewedForNextAttempt, isFalse);

      await tester.tap(find.text('查看参考表达'));
      await tester.pumpAndSettle();

      expect(referenceInFeedback, findsOneWidget);
      expect(harness.controller.state.referenceViewedForNextAttempt, isTrue);
    },
  );

  testWidgets(
    'attempt timeline reference expansion does not leak across items',
    (tester) async {
      final firstItem = _timelineItem(id: 'item-1', sortIndex: 0);
      final secondItem = _timelineItem(id: 'item-2', sortIndex: 1);
      final firstAttempt = _timelineAttempt(
        id: 'attempt-1',
        itemId: firstItem.id,
        referenceAnswer: 'first item reference',
      );
      final secondAttempt = _timelineAttempt(
        id: 'attempt-2',
        itemId: secondItem.id,
        referenceAnswer: 'second item reference',
      );
      var currentIndex = 0;
      late StateSetter updateHost;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                updateHost = setState;
                final item = currentIndex == 0 ? firstItem : secondItem;
                return SentencePracticeAttemptTimeline(
                  item: item,
                  attempts: [currentIndex == 0 ? firstAttempt : secondAttempt],
                  onReferenceViewed: () {},
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('参考表达'));
      await tester.pumpAndSettle();
      expect(find.text('first item reference'), findsOneWidget);

      updateHost(() => currentIndex = 1);
      await tester.pumpAndSettle();

      expect(find.text('second item reference'), findsNothing);
      expect(find.text('参考表达'), findsOneWidget);
    },
  );

  testWidgets('voice transcript is editable and submits as voice', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(
      transcript: 'I was supposed to arrive earlier.',
    );
    await _pumpPractice(tester, harness);

    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pump();
    await harness.voice.startRecording();
    await harness.voice.finishRecording(delivery: VoiceInputDelivery.text);
    await tester.pumpAndSettle();

    expect(find.text('I was supposed to arrive earlier.'), findsOneWidget);
    expect(harness.voice.state.result!.audioBytes, isNull);
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'I was supposed to arrive earlier!',
    );
    await tester.tap(find.text('提交评价'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.inputMode, SentencePracticeInputMode.voice);
    expect(
      harness.controller.state.latestAttempt!.inputMode,
      SentencePracticeInputMode.voice,
    );
  });

  testWidgets('non-English/Chinese target shows best-effort ASR notice', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(languageCode: 'fr');

    await _pumpPractice(tester, harness);

    expect(find.textContaining('识别准确率可能有限'), findsOneWidget);
  });

  testWidgets(
    'missing legacy MiMo key still permits recording and keeps text available',
    (tester) async {
      useTallSurface(tester);
      final harness = await _PracticeHarness.create(hasVoiceKey: false);

      await _pumpPractice(tester, harness);
      await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
      await tester.pumpAndSettle();

      final record = tester.widget<OutlinedButton>(
        find.byKey(const Key('sentence-practice-record-voice')),
      );
      final answer = tester.widget<TextField>(
        find.byKey(const Key('sentence-practice-answer')),
      );
      expect(record.onPressed, isNotNull);
      expect(answer.enabled, isTrue);
    },
  );

  testWidgets('next stays gated until graded without a skip action', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(questionCount: 2);

    await _pumpPractice(tester, harness);
    var next = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '下一题'),
    );
    expect(next.onPressed, isNull);
    expect(find.text('跳过'), findsNothing);

    await harness.gradeCurrentAnswer();
    await tester.pumpAndSettle();

    next = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '下一题'),
    );
    expect(next.onPressed, isNotNull);
    expect(
      harness.controller.state.currentItem!.status,
      SentencePracticeItemStatus.completed,
    );

    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    expect(find.text('would rather'), findsOneWidget);
  });

  testWidgets(
    'shows per-item attempt count and history without card headings',
    (tester) async {
      useTallSurface(tester);
      final harness = await _PracticeHarness.create();
      await harness.gradeCurrentAnswer();
      await harness.controller.retryAnswer();
      await harness.controller.submit('I arrived later than expected.');

      await _pumpPractice(tester, harness);

      expect(find.text('本次练习'), findsNothing);
      expect(find.text('会话信息'), findsNothing);
      expect(find.text('语言：English'), findsNothing);
      expect(find.text('题型：造句'), findsNothing);
      expect(find.text('难度：B1'), findsNothing);
      expect(find.text('题材：旅行'), findsNothing);
      expect(find.text('作答'), findsNothing);
      expect(find.text('会话导航'), findsNothing);
      expect(find.text('本题记录'), findsNothing);
      expect(find.text('文字评价'), findsNothing);
      expect(find.text('题目导航'), findsNothing);
      expect(find.text('你的表达'), findsNothing);
      expect(find.text('本次反馈'), findsNothing);
      expect(find.text('当前题作答记录'), findsNothing);
      expect(find.text('本题目尝试次数：2'), findsOneWidget);
      expect(find.text('尝试 1'), findsOneWidget);
      expect(find.text('尝试 2'), findsOneWidget);
      expect(
        find.text('I arrived later than expected.', findRichText: true),
        findsOneWidget,
      );
    },
  );

  testWidgets('question navigator revisits a graded item', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(questionCount: 3);
    await harness.gradeCurrentAnswer();
    await harness.controller.next();

    await _pumpPractice(tester, harness);

    expect(find.text('题目导航'), findsNothing);
    expect(
      find.byKey(const Key('sentence-practice-question-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('sentence-practice-question-2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('sentence-practice-question-3')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('sentence-practice-question-1')));
    await tester.pumpAndSettle();

    expect(
      harness.controller.state.currentItemId,
      harness.controller.state.snapshot!.items.first.id,
    );
    expect(
      harness.controller.state.currentItem!.status,
      SentencePracticeItemStatus.completed,
    );
    expect(find.text('be supposed to'), findsOneWidget);
  });

  testWidgets('next confirms before discarding a non-empty draft', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create(questionCount: 2);
    await harness.gradeCurrentAnswer();
    await harness.controller.retryAnswer();
    harness.controller.updateDraft('unsubmitted next draft');
    final firstItemId = harness.controller.state.currentItemId;

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();

    expect(find.text('草稿不会保留'), findsOneWidget);
    await tester.tap(find.text('继续作答'));
    await tester.pumpAndSettle();
    expect(harness.controller.state.currentItemId, firstItemId);
    expect(harness.controller.state.draftText, 'unsubmitted next draft');

    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃草稿'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.currentItemId, isNot(firstItemId));
    expect(find.text('would rather'), findsOneWidget);
  });

  testWidgets('ending confirms before discarding a non-empty draft', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await _pumpPractice(tester, harness);
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'unsubmitted draft',
    );
    await tester.tap(find.text('结束练习'));
    await tester.pumpAndSettle();

    expect(find.text('草稿不会保留'), findsOneWidget);
    await tester.tap(find.text('继续作答'));
    await tester.pumpAndSettle();

    expect(
      harness.controller.state.currentItem!.status,
      SentencePracticeItemStatus.pending,
    );
    expect(harness.controller.state.draftText, 'unsubmitted draft');
    expect(harness.controller.state.isCompleted, isFalse);
    await tester.tap(find.text('结束练习'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃草稿'));
    await tester.pumpAndSettle();
    expect(harness.controller.state.isCompleted, isTrue);
    expect(harness.controller.state.snapshot!.attempts, isEmpty);
  });

  testWidgets('replace confirms before discarding a non-empty draft', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await _pumpPractice(tester, harness);
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'unsubmitted replace draft',
    );
    await tester.tap(find.text('换题'));
    await tester.pumpAndSettle();

    expect(find.text('草稿不会保留'), findsOneWidget);
    await tester.tap(find.text('继续作答'));
    await tester.pumpAndSettle();

    expect(harness.llm.questionCalls, 0);
    expect(find.text('be supposed to'), findsOneWidget);
    expect(harness.controller.state.draftText, 'unsubmitted replace draft');
  });

  testWidgets('empty draft returns to previous page immediately', (
    tester,
  ) async {
    final harness = await _PracticeHarness.create();

    await pumpPushed(
      tester,
      SentencePracticeScreen(sessionId: harness.sessionId),
      overrides: harness.overrides,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(find.text('草稿不会保留'), findsNothing);
  });

  testWidgets('confirming discard returns to previous page', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await pumpPushed(
      tester,
      SentencePracticeScreen(sessionId: harness.sessionId),
      overrides: harness.overrides,
    );
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'draft',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('草稿不会保留'), findsOneWidget);

    await tester.tap(find.text('放弃草稿'));
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
  });

  testWidgets('non-empty draft warns before leaving', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await pumpPushed(
      tester,
      SentencePracticeScreen(sessionId: harness.sessionId),
      overrides: harness.overrides,
    );
    await tester.enterText(
      find.byKey(const Key('sentence-practice-answer')),
      'draft',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('草稿不会保留'), findsOneWidget);
  });

  testWidgets('retry answer clears the editable draft', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('再次作答'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.draftText, isEmpty);
    final field = tester.widget<TextField>(
      find.byKey(const Key('sentence-practice-answer')),
    );
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('replace question renders the replacement prompt', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('换题'));
    await tester.pumpAndSettle();

    expect(find.text('replacement expression 11'), findsOneWidget);
    expect(harness.llm.questionCalls, 1);
  });

  testWidgets('voice activity disables pending-item session actions', (
    tester,
  ) async {
    useTallSurface(tester);
    final gated = _GatedSpeechTranscriber();
    final harness = await _PracticeHarness.create(
      questionCount: 2,
      transcriber: gated,
    );

    await _pumpPractice(tester, harness);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交评价'))
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '结束练习'))
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '换题'))
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pump();
    await harness.voice.startRecording();
    await tester.pump();
    _expectPendingActionsDisabled(tester);

    unawaited(harness.voice.finishRecording(delivery: VoiceInputDelivery.text));
    await tester.pump();
    expect(harness.voice.state.status, VoiceInputStatus.transcribing);
    _expectPendingActionsDisabled(tester);

    gated.complete('transcript after transcription');
    await tester.pumpAndSettle();
  });

  testWidgets('voice activity disables next while recording and transcribing', (
    tester,
  ) async {
    useTallSurface(tester);
    final gated = _GatedSpeechTranscriber();
    final harness = await _PracticeHarness.create(
      questionCount: 2,
      transcriber: gated,
    );
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '下一题'))
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pump();
    await harness.voice.startRecording();
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '下一题'))
          .onPressed,
      isNull,
    );

    unawaited(harness.voice.finishRecording(delivery: VoiceInputDelivery.text));
    await tester.pump();
    expect(harness.voice.state.status, VoiceInputStatus.transcribing);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '下一题'))
          .onPressed,
      isNull,
    );

    gated.complete('next remains blocked');
    await tester.pumpAndSettle();
  });

  testWidgets(
    'voice activity disables finishing while recording and transcribing',
    (tester) async {
      useTallSurface(tester);
      final gated = _GatedSpeechTranscriber();
      final harness = await _PracticeHarness.create(transcriber: gated);
      await harness.gradeCurrentAnswer();

      await _pumpPractice(tester, harness);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '结束练习'))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
      await tester.pump();
      await harness.voice.startRecording();
      await tester.pump();
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '结束练习'))
            .onPressed,
        isNull,
      );

      unawaited(
        harness.voice.finishRecording(delivery: VoiceInputDelivery.text),
      );
      await tester.pump();
      expect(harness.voice.state.status, VoiceInputStatus.transcribing);
      expect(
        tester
            .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '结束练习'))
            .onPressed,
        isNull,
      );

      gated.complete('finish remains blocked');
      await tester.pumpAndSettle();
    },
  );

  testWidgets('active voice capture cannot switch to text mode', (
    tester,
  ) async {
    useTallSurface(tester);
    final gated = _GatedSpeechTranscriber();
    final harness = await _PracticeHarness.create(transcriber: gated);

    await _pumpPractice(tester, harness);
    await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
    await tester.pump();
    await harness.voice.startRecording();
    await tester.pump();

    final textMode = tester.widget<ChoiceChip>(
      find.byKey(const Key('sentence-practice-text-mode')),
    );
    expect(textMode.onSelected, isNull);
    await tester.tap(
      find.byKey(const Key('sentence-practice-text-mode')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(harness.controller.state.inputMode, SentencePracticeInputMode.voice);
    expect(find.text('完成并转写'), findsOneWidget);

    unawaited(harness.voice.finishRecording(delivery: VoiceInputDelivery.text));
    await tester.pump();
    expect(harness.voice.state.status, VoiceInputStatus.transcribing);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const Key('sentence-practice-text-mode')),
          )
          .onSelected,
      isNull,
    );

    gated.complete('voice transcript');
    await tester.pumpAndSettle();
  });

  testWidgets(
    'blocked next during recording keeps the late transcript on its question',
    (tester) async {
      useTallSurface(tester);
      final harness = await _PracticeHarness.create(
        questionCount: 2,
        transcript: 'voice owned by question one',
      );
      await harness.gradeCurrentAnswer();
      final originalItemId = harness.controller.state.currentItemId;

      await _pumpPractice(tester, harness);
      await tester.tap(find.byKey(const Key('sentence-practice-voice-mode')));
      await tester.pump();
      await harness.voice.startRecording();
      await tester.pump();
      await tester.tap(find.text('下一题'), warnIfMissed: false);
      await tester.pump();
      await harness.voice.finishRecording(delivery: VoiceInputDelivery.text);
      await tester.pumpAndSettle();

      expect(harness.controller.state.currentItemId, originalItemId);
      expect(harness.controller.state.draftText, 'voice owned by question one');
      expect(find.text('be supposed to'), findsOneWidget);
      final field = tester.widget<TextField>(
        find.byKey(const Key('sentence-practice-answer')),
      );
      expect(field.controller!.text, 'voice owned by question one');
    },
  );

  testWidgets('the session can end after a failed evaluation', (tester) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();

    await _pumpPractice(tester, harness);
    await harness.failCurrentEvaluation();
    await tester.pumpAndSettle();
    expect(
      harness.controller.state.latestAttempt!.status,
      SentencePracticeAttemptStatus.failed,
    );

    final complete = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '结束练习'),
    );
    expect(complete.onPressed, isNotNull);
    await tester.tap(find.text('结束练习'));
    await tester.pumpAndSettle();
    expect(harness.controller.state.isCompleted, isTrue);
    expect(
      harness.controller.state.latestAttempt!.status,
      SentencePracticeAttemptStatus.failed,
    );
    expect(find.text('练习已结束'), findsOneWidget);
  });

  testWidgets('last question offers more questions or an end to the session', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = await _PracticeHarness.create();
    await harness.gradeCurrentAnswer();

    await _pumpPractice(tester, harness);
    await tester.tap(find.text('继续出题'));
    await tester.pumpAndSettle();
    expect(find.text('replacement expression 11'), findsOneWidget);
    expect(find.text('第 2 / 2 题'), findsOneWidget);
    await tester.tap(find.text('结束练习'));
    await tester.pumpAndSettle();

    expect(harness.controller.state.isCompleted, isTrue);
    expect(find.text('练习已结束'), findsOneWidget);
  });
}

Future<void> _pumpPractice(
  WidgetTester tester,
  _PracticeHarness harness,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: harness.overrides,
      child: MaterialApp(
        theme: buildAppTheme(),
        home: SentencePracticeScreen(sessionId: harness.sessionId),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectPendingActionsDisabled(WidgetTester tester) {
  expect(
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '提交评价'))
        .onPressed,
    isNull,
  );
  expect(
    tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '结束练习'))
        .onPressed,
    isNull,
  );
  expect(
    tester
        .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '换题'))
        .onPressed,
    isNull,
  );
}

SentencePracticeItem _timelineItem({
  required String id,
  required int sortIndex,
}) {
  return SentencePracticeItem(
    id: id,
    sessionId: 'timeline-session',
    sortIndex: sortIndex,
    type: SentencePracticeQuestionType.sentence,
    prompt: _prompt(sortIndex + 1),
    status: SentencePracticeItemStatus.completed,
    createdAt: DateTime.utc(2026, 12, 8, 9),
    completedAt: DateTime.utc(2026, 12, 8, 9),
  );
}

SentencePracticeAttempt _timelineAttempt({
  required String id,
  required String itemId,
  required String referenceAnswer,
}) {
  final now = DateTime.utc(2026, 12, 8, 9);
  return SentencePracticeAttempt(
    id: id,
    itemId: itemId,
    attemptNumber: 1,
    inputMode: SentencePracticeInputMode.text,
    answerText: 'answer for $itemId',
    referenceViewedBeforeAttempt: false,
    status: SentencePracticeAttemptStatus.graded,
    feedback: SentencePracticeFeedback(
      taskFit: '切题',
      grammar: '语法正确',
      naturalness: '表达自然',
      referenceAnswer: referenceAnswer,
    ),
    createdAt: now,
    gradedAt: now,
  );
}

class _PracticeHarness {
  _PracticeHarness({
    required this.db,
    required this.controller,
    required this.voice,
    required this.llm,
  });

  final AppDatabase db;
  final SentencePracticeSessionController controller;
  final VoiceInputController voice;
  final _ScriptedPracticeLlm llm;

  String get sessionId => controller.state.snapshot!.session.id;

  List<Override> get overrides => <Override>[
    sentencePracticeSessionControllerProvider(sessionId)
        .overrideWith((ref) => controller),
    voiceInputControllerProvider((
      space: SpaceId.guest(),
      languageCode: controller.state.snapshot!.session.languageCode,
    )).overrideWith((ref) => voice),
    mimoVoiceKeyControllerProvider(SpaceId.guest()).overrideWith((ref) {
      return VoiceKeyController(
        hasKey: () async => voice.state.result != null || llm.voiceKeyAvailable,
        readKey: () async => llm.voiceKeyAvailable ? 'voice-key' : null,
        writeKey: (_) async {},
        clearKey: () async {},
      );
    }),
  ];

  Future<void> gradeCurrentAnswer() async {
    await controller.submit('I was supposed to arrive earlier.');
  }

  Future<void> failCurrentEvaluation() async {
    llm.failNextFeedback = true;
    await controller.submit('This evaluation will fail.');
  }

  static Future<_PracticeHarness> create({
    int questionCount = 1,
    String languageCode = 'en',
    bool hasVoiceKey = true,
    String transcript = 'Hello from voice',
    SpeechTranscriber? transcriber,
  }) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final llm = _ScriptedPracticeLlm(voiceKeyAvailable: hasVoiceKey);
    final repository = SentencePracticeRepository(db);
    final snapshot = await repository.createSession(
      config: SentencePracticeConfig(
        languageCode: languageCode,
        languageName: languageCode == 'fr' ? 'French' : 'English',
        exerciseMode: SentencePracticeExerciseMode.sentence,
        topic: '旅行',
        difficulty: SentencePracticeDifficulty.b1,
        questionCount: questionCount,
      ),
      contentSource: SentencePracticeContentSource.topic,
      sourcePlanId: null,
      prompts: [
        for (var index = 0; index < questionCount; index++) _prompt(index + 1),
      ],
    );
    final controller = SentencePracticeSessionController(
      repository: repository,
      generator: SentencePracticeGenerator(llm: llm),
      evaluator: SentencePracticeEvaluator(llm: llm),
      resolver: SentencePracticeContentResolver(const _EmptyCandidateReader()),
      space: SpaceId.guest(),
    );
    await controller.load(snapshot.session.id);

    final secureValues = MemorySecureValueStore();
    if (hasVoiceKey) {
      await secureValues.write(
        MimoKeyStore.storageKey(SpaceId.guest()),
        'voice-key',
      );
    }
    final resolvedTranscriber =
        transcriber ?? FakeSpeechTranscriber(result: transcript);
    final voice = VoiceInputController(
      space: SpaceId.guest(),
      languageCode: languageCode,
      resolver: legacyVoiceAsrResolver(
        space: SpaceId.guest(),
        keyStore: MimoKeyStore(secureValues),
        transcriber: resolvedTranscriber,
      ),
      consentStore: consentedLegacyVoiceConsentStore(space: SpaceId.guest()),
      recorder: FakeVoiceRecorder(),
      minimumDuration: Duration.zero,
    );
    addTearDown(() async {
      await db.close();
    });
    return _PracticeHarness(
      db: db,
      controller: controller,
      voice: voice,
      llm: llm,
    );
  }
}

SentencePracticeQuestionPrompt _prompt(int index) {
  return SentencePracticeQuestionPrompt.sentence(
    targetExpression: index == 1 ? 'be supposed to' : 'would rather',
    targetExpressionGloss: index == 1 ? '本应该' : '宁愿',
    situation: '情境 $index',
    instruction: '请用该表达写一句英文。',
    suggestedSentenceCount: 1,
  );
}

class _EmptyCandidateReader implements SentencePracticeCandidateReader {
  const _EmptyCandidateReader();

  @override
  Future<List<SentencePracticeCandidateWord>> readLanguageWords(
    String languageCode,
  ) async => const [];

  @override
  Future<String?> readPlanId(String languageCode) async => null;

  @override
  Future<List<SentencePracticeCandidateWord>> readPlanWords(
    String languageCode,
  ) async => const [];
}

class _GatedSpeechTranscriber implements SpeechTranscriber {
  final Completer<String> _transcript = Completer<String>();
  int calls = 0;

  void complete(String value) {
    if (!_transcript.isCompleted) {
      _transcript.complete(value);
    }
  }

  @override
  Future<String> transcribe({
    required String apiKey,
    required Uint8List audio,
    required String mimeType,
    String language = 'auto',
    CancelToken? cancelToken,
  }) {
    calls++;
    return _transcript.future;
  }
}

class _ScriptedPracticeLlm implements StructuredLlmClient {
  _ScriptedPracticeLlm({required this.voiceKeyAvailable});

  final bool voiceKeyAvailable;
  bool failNextFeedback = false;
  int questionCalls = 0;

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    onCall?.call(StructuredLlmCallKind.primary);
    if (schema.name == 'sentence_practice_feedback') {
      if (failNextFeedback) {
        failNextFeedback = false;
        throw const SentencePracticeEvaluationException();
      }
      final value = <String, Object?>{
        'taskFit': '切题。',
        'grammar': '语法正确。',
        'naturalness': '表达自然。',
        'referenceAnswer': 'I was supposed to arrive earlier.',
      };
      return StructuredLlmResult(value: value, rawText: jsonEncode(value));
    }
    if (schema.name == 'sentence_practice_questions') {
      questionCalls++;
      final value = <String, Object?>{
        'questions': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'sentence',
            'targetExpression': 'replacement expression 11',
            'targetExpressionGloss': '替换释义',
            'situation': '替换情境',
            'sourceText': null,
            'instruction': '请用替换表达写一句英文。',
            'suggestedSentenceCount': 2,
          },
        ],
      };
      return StructuredLlmResult(value: value, rawText: jsonEncode(value));
    }
    throw StateError('Unexpected schema ${schema.name}.');
  }
}
