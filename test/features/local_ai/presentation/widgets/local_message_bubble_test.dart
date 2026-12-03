import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/local_message_bubble.dart';

LocalMessage _assistantMessage() {
  final now = DateTime.utc(2026, 12, 3);
  return LocalMessage(
    id: 'assistant-1',
    sessionId: 'session-1',
    spaceId: SpaceId.guest(),
    seq: 2,
    role: 'assistant',
    text: 'Hello.',
    status: LocalMessageStatus.complete,
    createdAt: now,
    updatedAt: now,
  );
}

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('failed audio retry invokes the selected action when enabled', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      _wrap(
        LocalMessageBubble(
          message: _assistantMessage(),
          audioError: '网络连接失败，请检查网络',
          audioErrorAction: MessageAudioErrorAction.retry,
          onAudioErrorAction: () => retries++,
        ),
      ),
    );

    final retry = find.byKey(const Key('chat-audio-retry-assistant-1'));
    expect(retry, findsOneWidget);
    expect(find.text('重试音频'), findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNotNull);

    await tester.tap(retry);

    expect(retries, 1);
  });

  testWidgets('busy failed audio retry is disabled and labeled', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      _wrap(
        LocalMessageBubble(
          message: _assistantMessage(),
          audioError: '正在重新生成音频…',
          audioErrorAction: MessageAudioErrorAction.retry,
          onAudioErrorAction: () => retries++,
          audioErrorActionEnabled: false,
          audioErrorActionBusy: true,
        ),
      ),
    );

    final retry = find.byKey(const Key('chat-audio-retry-assistant-1'));
    expect(find.text('重试中…'), findsOneWidget);
    expect(tester.widget<TextButton>(retry).onPressed, isNull);

    await tester.tap(retry, warnIfMissed: false);

    expect(retries, 0);
  });

  testWidgets(
    'failed audio retry is disabled while another operation is busy',
    (tester) async {
      var retries = 0;
      await tester.pumpWidget(
        _wrap(
          LocalMessageBubble(
            message: _assistantMessage(),
            audioError: '网络连接失败，请检查网络',
            audioErrorAction: MessageAudioErrorAction.retry,
            onAudioErrorAction: () => retries++,
            audioErrorActionEnabled: false,
          ),
        ),
      );

      final retry = find.byKey(const Key('chat-audio-retry-assistant-1'));
      expect(find.text('重试音频'), findsOneWidget);
      expect(tester.widget<TextButton>(retry).onPressed, isNull);

      await tester.tap(retry, warnIfMissed: false);

      expect(retries, 0);
    },
  );
}
