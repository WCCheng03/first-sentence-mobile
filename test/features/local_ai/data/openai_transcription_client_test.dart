import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_transcription_client.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  test('transcription sends nonstreaming multipart and reads text', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'text': ' hello world '}, 200),
    );
    final client = OpenAiTranscriptionClient(
      testDio(adapter),
      endpoint: const CloudEndpoint(
        baseUrl: 'https://api.example.com/v1',
        path: 'audio/transcriptions',
      ),
      model: 'whisper-test',
      auth: const CloudAuthConfig.header(
        headerName: 'Authorization',
        valueTemplate: 'Bearer {{apiKey}}',
      ),
    );

    final text = await client.transcribe(
      apiKey: 'key-123',
      audio: Uint8List.fromList([1, 2, 3]),
      mimeType: 'audio/wav',
      language: 'en-US',
    );

    expect(text, 'hello world');
    final request = adapter.lastOptions;
    expect(request.method, 'POST');
    expect(
      request.uri.toString(),
      'https://api.example.com/v1/audio/transcriptions',
    );
    expect(request.followRedirects, isFalse);
    final form = request.data as FormData;
    final fields = Map<String, String>.fromEntries(form.fields);
    expect(fields['model'], 'whisper-test');
    expect(fields['language'], 'en-US');
    expect(form.files.single.value.contentType.toString(), 'audio/wav');
  });

  test('automatic language omits the language field', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'text': 'ok'}, 200),
    );
    final client = OpenAiTranscriptionClient(
      testDio(adapter),
      endpoint: const CloudEndpoint(
        baseUrl: 'https://api.example.com/v1',
        path: 'audio/transcriptions',
      ),
      model: 'whisper-test',
      auth: const CloudAuthConfig.none(),
    );

    await client.transcribe(
      apiKey: null,
      audio: Uint8List.fromList([1]),
      mimeType: 'audio/wav',
      language: 'auto',
    );

    final form = adapter.lastOptions.data as FormData;
    expect(form.fields.map((entry) => entry.key), isNot(contains('language')));
    expect(adapter.lastOptions.headers.containsKey('Authorization'), isFalse);
  });

  test('redirect, auth, rate limit, server and bad JSON send once', () async {
    final cases = <int, CloudFailureKind>{
      302: CloudFailureKind.network,
      401: CloudFailureKind.unauthorized,
      429: CloudFailureKind.rateLimited,
      500: CloudFailureKind.server,
    };
    for (final entry in cases.entries) {
      final adapter = RecordingAdapter(
        (_) async => jsonBody({'error': 'provider-body secret-key'}, entry.key),
      );
      final client = OpenAiTranscriptionClient(
        testDio(adapter),
        endpoint: const CloudEndpoint(
          baseUrl: 'https://api.example.com/v1',
          path: 'audio/transcriptions',
        ),
        model: 'whisper-test',
        auth: const CloudAuthConfig.header(
          headerName: 'Authorization',
          valueTemplate: 'Bearer {{apiKey}}',
        ),
      );
      await expectLater(
        client.transcribe(
          apiKey: 'secret-key',
          audio: Uint8List.fromList([1]),
          mimeType: 'audio/wav',
        ),
        throwsA(
          isA<CloudEngineException>()
              .having((error) => error.kind, 'kind', entry.value)
              .having(
                (error) => error.toString(),
                'safe',
                isNot(contains('secret-key')),
              ),
        ),
      );
      expect(adapter.requests, hasLength(1));
    }

    final badJson = RecordingAdapter(
      (_) async => jsonBody({'not_text': true}, 200),
    );
    final client = OpenAiTranscriptionClient(
      testDio(badJson),
      endpoint: const CloudEndpoint(
        baseUrl: 'https://api.example.com/v1',
        path: 'audio/transcriptions',
      ),
      model: 'whisper-test',
      auth: const CloudAuthConfig.none(),
    );
    await expectLater(
      client.transcribe(
        apiKey: null,
        audio: Uint8List.fromList([1]),
        mimeType: 'audio/wav',
      ),
      throwsA(
        isA<CloudEngineException>().having(
          (error) => error.kind,
          'kind',
          CloudFailureKind.invalidResponse,
        ),
      ),
    );
    expect(badJson.requests, hasLength(1));
  });
}
