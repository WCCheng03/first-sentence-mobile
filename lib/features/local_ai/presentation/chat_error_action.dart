import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_failure_code.dart';

/// What the chat page should offer after a failed turn.
enum ChatErrorAction { openSettings, regenerate, none }

/// Maps the controller's typed error code to the user's next action. The
/// switch is exhaustive: adding a [LocalAiFailureCode] breaks compilation
/// here instead of silently falling into a guess.
ChatErrorAction chatErrorActionFor(LocalAiFailureCode? code) {
  if (code == null) {
    return ChatErrorAction.none;
  }
  return switch (code) {
    LocalAiFailureCode.configuration ||
    LocalAiFailureCode.unauthorized ||
    LocalAiFailureCode.modelOrEndpointNotFound => ChatErrorAction.openSettings,
    LocalAiFailureCode.voiceSaveFailed ||
    LocalAiFailureCode.recordingMissing ||
    LocalAiFailureCode.recordingUnplayable => ChatErrorAction.none,
    _ => ChatErrorAction.regenerate,
  };
}
