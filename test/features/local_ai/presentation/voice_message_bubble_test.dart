import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_message_bubble.dart';

LocalMessage _voiceMessage({
  String id = 'm1',
  String text = '你好，今天天气怎么样？',
  int? durationMs = 3200,
}) {
  final now = DateTime.utc(2026, 10, 24);
  return LocalMessage(
    id: id,
    sessionId: 's1',
    spaceId: SpaceId.guest(),
    seq: 1,
    role: 'user',
    text: text,
    status: LocalMessageStatus.complete,
    inputMode: LocalMessageInputMode.voice,
    voiceDurationMs: durationMs,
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
  testWidgets('shows transcript, duration and the voice message key', (
    tester,
  ) async {
    var toggles = 0;
    await tester.pumpWidget(
      _wrap(
        VoiceMessageBubble(
          message: _voiceMessage(),
          playing: false,
          onToggle: () => toggles++,
        ),
      ),
    );

    expect(find.byKey(const ValueKey('voice-message-m1')), findsOneWidget);
    expect(find.text('你好，今天天气怎么样？'), findsOneWidget);
    expect(find.text('3 秒'), findsOneWidget);
    expect(find.byTooltip('播放录音'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    await tester.tap(find.byTooltip('播放录音'));
    expect(toggles, 1);
  });

  testWidgets('playing state switches to the stop affordance', (tester) async {
    await tester.pumpWidget(
      _wrap(
        VoiceMessageBubble(
          message: _voiceMessage(),
          playing: true,
          onToggle: () {},
        ),
      ),
    );

    expect(find.byTooltip('停止播放'), findsOneWidget);
    expect(find.byIcon(Icons.stop_circle_outlined), findsOneWidget);
  });

  testWidgets('paused state offers resuming the same recording', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        VoiceMessageBubble(
          message: _voiceMessage(),
          playing: true,
          paused: true,
          onToggle: () {},
        ),
      ),
    );

    expect(find.byTooltip('继续播放'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
  });

  testWidgets('missing recording files show a disabled error affordance', (
    tester,
  ) async {
    var toggles = 0;
    await tester.pumpWidget(
      _wrap(
        VoiceMessageBubble(
          message: _voiceMessage(),
          playing: false,
          fileMissing: true,
          onToggle: () => toggles++,
        ),
      ),
    );

    expect(find.text('录音文件丢失'), findsOneWidget);
    expect(find.text('3 秒'), findsOneWidget);
    final button = tester.widget<IconButton>(find.byType(IconButton));
    expect(button.onPressed, isNull);
    await tester.tap(
      find.byIcon(Icons.play_arrow_rounded),
      warnIfMissed: false,
    );
    expect(toggles, 0);
  });

  testWidgets('failed playback shows a per-bubble disabled error affordance', (
    tester,
  ) async {
    var toggles = 0;
    await tester.pumpWidget(
      _wrap(
        VoiceMessageBubble(
          message: _voiceMessage(),
          playing: false,
          playbackFailed: true,
          onToggle: () => toggles++,
        ),
      ),
    );

    // A corrupted-but-existing recording reports its own message instead of
    // the missing-file one.
    expect(find.text('录音无法播放'), findsOneWidget);
    expect(find.text('录音文件丢失'), findsNothing);
    expect(find.text('3 秒'), findsOneWidget);
    final button = tester.widget<IconButton>(find.byType(IconButton));
    expect(button.onPressed, isNull);
    await tester.tap(
      find.byIcon(Icons.play_arrow_rounded),
      warnIfMissed: false,
    );
    expect(toggles, 0);
  });

  testWidgets('duration is hidden when it was not persisted', (tester) async {
    await tester.pumpWidget(
      _wrap(
        VoiceMessageBubble(
          message: _voiceMessage(durationMs: null),
          playing: false,
        ),
      ),
    );

    expect(find.text('你好，今天天气怎么样？'), findsOneWidget);
    expect(find.textContaining('秒'), findsNothing);
  });
}
