import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_model_catalog.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

LlmProfileInput _input({
  LlmProtocol protocol = LlmProtocol.openAiChatCompletions,
  String baseUrl = 'https://api.openai.com/v1',
  String? authHeaderName = 'Authorization',
  String? authValueTemplate = 'Bearer {{apiKey}}',
  String? anthropicVersion,
}) {
  return LlmProfileInput(
    displayName: 'Test',
    protocol: protocol,
    baseUrl: baseUrl,
    endpointPath: 'chat/completions',
    modelId: '',
    authHeaderName: authHeaderName,
    authValueTemplate: authValueTemplate,
    anthropicVersion: anthropicVersion,
  );
}

void main() {
  test('fetches, deduplicates and sorts OpenAI-compatible model ids', () async {
    final adapter = RecordingAdapter((options) async {
      expect(options.method, 'GET');
      expect(options.uri.toString(), 'https://api.openai.com/v1/models');
      expect(options.headers['Authorization'], 'Bearer secret');
      return jsonBody({
        'object': 'list',
        'data': [
          {'id': 'gpt-z'},
          {'id': 'gpt-a'},
          {'id': 'gpt-a'},
        ],
      }, 200);
    });
    final catalog = HttpLlmModelCatalog(testDio(adapter));

    final models = await catalog.fetchModels(input: _input(), apiKey: 'secret');

    expect(models, ['gpt-a', 'gpt-z']);
  });

  test('sends Anthropic auth and version headers to /models', () async {
    final adapter = RecordingAdapter((options) async {
      expect(options.uri.toString(), 'https://api.anthropic.com/v1/models');
      expect(options.headers['x-api-key'], 'secret');
      expect(options.headers['anthropic-version'], '2026-10-21');
      return jsonBody({
        'data': [
          {'id': 'claude-b'},
          {'id': 'claude-a'},
        ],
      }, 200);
    });
    final catalog = HttpLlmModelCatalog(testDio(adapter));

    final models = await catalog.fetchModels(
      input: _input(
        protocol: LlmProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com/v1',
        authHeaderName: 'x-api-key',
        authValueTemplate: '{{apiKey}}',
        anthropicVersion: '2026-10-21',
      ),
      apiKey: 'secret',
    );

    expect(models, ['claude-a', 'claude-b']);
  });

  test('parses string, name and model fallback shapes', () {
    expect(parseLlmModelIds(['b', 'a', 'a']), ['a', 'b']);
    expect(
      parseLlmModelIds({
        'models': [
          {'name': 'models/gemini-b'},
          {'model': 'gemini-a'},
        ],
      }),
      ['gemini-a', 'models/gemini-b'],
    );
  });

  test('maps unauthorized responses to a safe failure', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({
        'error': {'message': 'no'},
      }, 401),
    );
    final catalog = HttpLlmModelCatalog(testDio(adapter));

    await expectLater(
      catalog.fetchModels(input: _input(), apiKey: 'secret'),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.unauthorized,
        ),
      ),
    );
  });

  test('rejects a response without model ids', () async {
    final adapter = RecordingAdapter((_) async => jsonBody({'data': []}, 200));
    final catalog = HttpLlmModelCatalog(testDio(adapter));

    await expectLater(
      catalog.fetchModels(input: _input(), apiKey: 'secret'),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.invalidResponse,
        ),
      ),
    );
  });
}
