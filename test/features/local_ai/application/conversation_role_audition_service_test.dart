import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_audition_service.dart';
import 'package:first_sentence_mobile/features/local_ai/application/tts_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../support/local_ai_fakes.dart';

const _role = ConversationRoleSnapshot(
  roleId: 'role-1',
  name: 'Mia',
  tagline: '在伦敦读设计的学生',
  directorPrompt: '保持同龄室友的自然口吻，句子短，情绪有层次。',
  templateId: 'peer_roommate',
  revision: 1,
);

final class _RecordingTts implements TtsSynthesizer {
  final List<String> calls = <String>[];

  @override
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    calls.add(text);
    throw StateError('role audition must not call TTS');
  }
}

void main() {
  test(
    'role audition returns text without constructing a TTS request',
    () async {
      final llm = RecordingLlmClient('你好，最近怎么样？');
      final tts = _RecordingTts();
      final service = ConversationRoleAuditionService(llm: llm);

      final text = await service.run(
        space: SpaceId.guest(),
        role: _role,
        userText: '你好',
      );

      expect(text, '你好，最近怎么样？');
      expect(tts.calls, isEmpty);
      expect(llm.calls, 1);
      expect(llm.lastSpace, SpaceId.guest());
      expect(llm.lastMessages, hasLength(3));
      expect(llm.lastMessages[1].content, contains(_role.directorPrompt));
      expect(llm.lastMessages[2].content, '你好');
      expect(llm.lastCancelToken, isNull);
    },
  );

  test('missing text configuration propagates the typed LLM failure', () async {
    final llm = ThrowingLlmClient(
      const LlmException(LlmFailureKind.configuration),
    );
    final service = ConversationRoleAuditionService(llm: llm);

    await expectLater(
      service.run(space: SpaceId.guest(), role: _role, userText: 'hello'),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.configuration,
        ),
      ),
    );

    expect(llm.calls, 1);
  });
}
