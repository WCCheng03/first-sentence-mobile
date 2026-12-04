import '../data/llm_client.dart';
import '../domain/conversation_role.dart';
import '../domain/local_ai_prompt_builder.dart';
import '../domain/space_id.dart';

/// Runs a text-only role audition without creating a chat session or message.
class ConversationRoleAuditionService {
  ConversationRoleAuditionService({
    required this._llm,
    LocalAiPromptBuilder? promptBuilder,
  }) : _promptBuilder = promptBuilder ?? LocalAiPromptBuilder();

  final LlmClient _llm;
  final LocalAiPromptBuilder _promptBuilder;

  Future<String> run({
    required SpaceId space,
    required ConversationRoleSnapshot role,
    required String userText,
  }) async {
    final messages = _promptBuilder.buildAudition(
      role: role,
      userText: userText,
    );
    final reply = await _llm.completeReply(space: space, messages: messages);
    return reply.trim();
  }
}
