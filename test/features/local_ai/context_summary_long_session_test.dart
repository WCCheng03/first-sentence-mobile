import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_prompt_builder.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

void main() {
  test('1000-message conversation keeps the prompt bounded', () {
    final now = DateTime.utc(2026, 12, 7);
    final session = LocalSession(
      id: 's',
      spaceId: SpaceId.guest(),
      title: 'long session',
      mode: LocalChatMode.general,
      voiceSnapshot: VoiceSnapshot.forTest(),
      ttsContext: const TtsExecutionContext.mimo(),
      autoPlay: true,
      status: 'active',
      createdAt: now,
      updatedAt: now,
    );
    final messages = List<LocalMessage>.generate(1000, (index) {
      final seq = index + 1;
      return LocalMessage(
        id: 'm$seq',
        sessionId: 's',
        spaceId: SpaceId.guest(),
        seq: seq,
        role: seq.isOdd ? 'user' : 'assistant',
        text: 'message $seq',
        status: LocalMessageStatus.complete,
        createdAt: now,
        updatedAt: now,
      );
    });
    final summary = LocalContextSummary(
      spaceId: SpaceId.guest(),
      sessionId: 's',
      throughSeq: 900,
      summary: 'x' * 200,
      updatedAt: now,
    );

    final prompt = LocalAiPromptBuilder().build(
      session: session,
      recent: messages,
      currentUserText: 'current',
      summary: summary,
    );

    final totalChars = prompt.fold<int>(
      0,
      (sum, message) => sum + message.content.length,
    );
    expect(totalChars, lessThanOrEqualTo(12000));
    expect(summary.summary.runes.length, lessThanOrEqualTo(200));
    expect(
      prompt.any(
        (message) => message.content.contains('<conversation_summary'),
      ),
      isTrue,
    );
  });
}
