import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_failure_code.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/chat_error_action.dart';

void main() {
  test('maps provider configuration failures to settings', () {
    expect(
      chatErrorActionFor(LocalAiFailureCode.configuration),
      ChatErrorAction.openSettings,
    );
    expect(
      chatErrorActionFor(LocalAiFailureCode.unauthorized),
      ChatErrorAction.openSettings,
    );
    expect(
      chatErrorActionFor(LocalAiFailureCode.modelOrEndpointNotFound),
      ChatErrorAction.openSettings,
    );
  });

  test('maps transient failures to regenerate', () {
    for (final code in const [
      LocalAiFailureCode.rateLimited,
      LocalAiFailureCode.server,
      LocalAiFailureCode.network,
      LocalAiFailureCode.invalidResponse,
      LocalAiFailureCode.cancelled,
    ]) {
      expect(chatErrorActionFor(code), ChatErrorAction.regenerate);
    }
  });

  test('maps non-regenerable failures to none', () {
    for (final code in const [
      LocalAiFailureCode.voiceSaveFailed,
      LocalAiFailureCode.recordingMissing,
      LocalAiFailureCode.recordingUnplayable,
    ]) {
      expect(chatErrorActionFor(code), ChatErrorAction.none);
    }
  });

  test('null is none and the switch is exhaustive', () {
    expect(chatErrorActionFor(null), ChatErrorAction.none);
    for (final code in LocalAiFailureCode.values) {
      expect(chatErrorActionFor(code), isNot(throwsA(anything)));
    }
  });

  test('every historical stored string code resolves to its enum value', () {
    const historicalCodes = [
      'configuration',
      'unauthorized',
      'modelOrEndpointNotFound',
      'rateLimited',
      'server',
      'network',
      'invalidResponse',
      'cancelled',
      'unknown',
      'sessionNotFound',
      'emptyMessage',
      'inputTooLong',
      'voiceSaveFailed',
      'recordingMissing',
      'recordingUnplayable',
      'scopeGuardFailure',
    ];
    expect(
      historicalCodes.toSet(),
      LocalAiFailureCode.values.map((code) => code.name).toSet(),
    );
    for (final name in historicalCodes) {
      expect(LocalAiFailureCode.fromName(name)!.name, name);
    }
    expect(LocalAiFailureCode.fromName('futureUnknownFailure'), isNull);
    expect(LocalAiFailureCode.fromName(null), isNull);
  });

  test('maps every text failure kind to its stored code', () {
    for (final kind in LlmFailureKind.values) {
      expect(LocalAiFailureCode.fromLlmFailureKind(kind).name, kind.name);
    }
  });

  test('maps every voice failure kind to its stored code', () {
    for (final kind in MimoFailureKind.values) {
      expect(LocalAiFailureCode.fromMimoFailureKind(kind).name, kind.name);
    }
  });
}
