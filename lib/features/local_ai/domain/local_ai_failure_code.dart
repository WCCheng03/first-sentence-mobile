import 'llm_provider_models.dart';
import 'mimo_exception.dart';
import 'tts_exception.dart';

/// Stored error-code contract for chat UI and database `error_code` columns.
///
/// The value names are frozen: they are written to the database with
/// [Object.name] and read back by name, so renaming a value would corrupt
/// stored rows. Both failure-kind enums map onto this one set without
/// merging their semantics.
enum LocalAiFailureCode {
  configuration,
  unauthorized,
  modelOrEndpointNotFound,
  rateLimited,
  server,
  network,
  invalidResponse,
  cancelled,
  unknown,
  sessionNotFound,
  emptyMessage,
  inputTooLong,
  voiceSaveFailed,
  recordingMissing,
  recordingUnplayable,
  scopeGuardFailure;

  /// Resolves a stored code; unknown or null names return null instead of
  /// guessing an action.
  static LocalAiFailureCode? fromName(String? name) {
    if (name == null) {
      return null;
    }
    for (final value in values) {
      if (value.name == name) {
        return value;
      }
    }
    return null;
  }

  static LocalAiFailureCode fromLlmFailureKind(LlmFailureKind kind) {
    return switch (kind) {
      LlmFailureKind.configuration => configuration,
      LlmFailureKind.unauthorized => unauthorized,
      LlmFailureKind.modelOrEndpointNotFound => modelOrEndpointNotFound,
      LlmFailureKind.rateLimited => rateLimited,
      LlmFailureKind.server => server,
      LlmFailureKind.network => network,
      LlmFailureKind.invalidResponse => invalidResponse,
      LlmFailureKind.cancelled => cancelled,
    };
  }

  static LocalAiFailureCode fromMimoFailureKind(MimoFailureKind kind) {
    return switch (kind) {
      MimoFailureKind.unauthorized => unauthorized,
      MimoFailureKind.rateLimited => rateLimited,
      MimoFailureKind.server => server,
      MimoFailureKind.network => network,
      MimoFailureKind.invalidResponse => invalidResponse,
    };
  }

  static LocalAiFailureCode fromTtsFailureKind(TtsFailureKind kind) {
    return switch (kind) {
      TtsFailureKind.notConfigured ||
      TtsFailureKind.paymentRequired ||
      TtsFailureKind.invalidRequest => configuration,
      TtsFailureKind.unauthorized => unauthorized,
      TtsFailureKind.rateLimited => rateLimited,
      TtsFailureKind.server => server,
      TtsFailureKind.network => network,
      TtsFailureKind.invalidResponse => invalidResponse,
      TtsFailureKind.cancelled => cancelled,
    };
  }
}
