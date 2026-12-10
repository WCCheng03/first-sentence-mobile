import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_asr_client.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  test(
    'transcribe-2-pro sends clean multipart request and reads text',
    () async {
      final adapter = RecordingAdapter(
        (_) async => jsonBody({'text': ' hello world '}, 200),
      );
      final client = _client(adapter);

      final text = await client.transcribe(
        apiKey: 'fish-key',
        audio: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        model: FishAsrModel.transcribe2Pro,
        language: 'en-US',
      );

      expect(text, 'hello world');
      final request = adapter.lastOptions;
      expect(request.method, 'POST');
      expect(request.uri.toString(), 'https://api.fish.audio/v1/asr');
      expect(request.followRedirects, isFalse);
      expect(request.receiveTimeout, const Duration(minutes: 3));
      expect(request.headers['Authorization'], 'Bearer fish-key');
      expect(request.headers['model'], 'transcribe-2-pro');

      final form = request.data as FormData;
      final fields = Map<String, String>.fromEntries(form.fields);
      expect(fields, {
        'language': 'en-US',
        'ignore_timestamps': 'true',
        'diarize': 'false',
        'tag_audio_events': 'false',
        'verbatim': 'false',
        'text_format': 'written',
      });
      expect(fields.containsKey('model'), isFalse);
      expect(fields.containsKey('keyterms'), isFalse);
      expect(form.files.single.key, 'audio');
      expect(form.files.single.value.filename, 'recording.wav');
      expect(form.files.single.value.contentType.toString(), 'audio/wav');
    },
  );

  test('transcribe-1-pro omits 2-pro-only fields', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'text': 'ok'}, 200),
    );
    final client = _client(adapter);

    await client.transcribe(
      apiKey: 'fish-key',
      audio: Uint8List.fromList([1]),
      mimeType: 'audio/wav',
      model: FishAsrModel.transcribe1Pro,
    );

    final form = adapter.lastOptions.data as FormData;
    final fields = Map<String, String>.fromEntries(form.fields);
    expect(adapter.lastOptions.headers['model'], 'transcribe-1-pro');
    expect(fields.containsKey('language'), isFalse);
    expect(fields.containsKey('verbatim'), isFalse);
    expect(fields.containsKey('text_format'), isFalse);
    expect(fields.containsKey('keyterms'), isFalse);
  });

  test('automatic language is omitted', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'text': 'ok'}, 200),
    );
    final client = _client(adapter);

    await client.transcribe(
      apiKey: 'fish-key',
      audio: Uint8List.fromList([1]),
      mimeType: 'audio/wav',
      model: FishAsrModel.transcribe2Pro,
      language: 'auto',
    );

    final form = adapter.lastOptions.data as FormData;
    expect(form.fields.map((entry) => entry.key), isNot(contains('language')));
  });

  test('normalizes Fish speaker markers and audio events', () {
    expect(
      normalizeFishTranscript(' <|speaker:0|>  你好 [高兴]\n<|speaker:1|> 世界 '),
      '你好 世界',
    );
    expect(normalizeFishTranscript('<|speaker:0|> [laughter]'), isEmpty);
  });

  test('maps status and code failures without provider details', () async {
    final cases =
        <({int status, String? code, CloudFailureKind kind, String safe})>[
          (
            status: 401,
            code: null,
            kind: CloudFailureKind.unauthorized,
            safe: '认证失败，请检查 API Key 是否有效',
          ),
          (
            status: 402,
            code: null,
            kind: CloudFailureKind.configuration,
            safe: 'Fish Audio 余额不足，请充值或切换服务',
          ),
          (
            status: 413,
            code: 'request_too_large',
            kind: CloudFailureKind.invalidResponse,
            safe: '录音文件过大，请缩短后重试',
          ),
          (
            status: 429,
            code: null,
            kind: CloudFailureKind.rateLimited,
            safe: '请求被限流，请稍后再试',
          ),
          (
            status: 500,
            code: 'internal_error',
            kind: CloudFailureKind.server,
            safe: 'Fish Audio 暂时不可用，请稍后重试',
          ),
          (
            status: 400,
            code: 'audio_too_short',
            kind: CloudFailureKind.invalidResponse,
            safe: '录音无法识别或内容过短，请重新录音',
          ),
          (
            status: 400,
            code: 'invalid_audio',
            kind: CloudFailureKind.invalidResponse,
            safe: '录音无法识别或内容过短，请重新录音',
          ),
        ];
    for (final entry in cases) {
      final adapter = RecordingAdapter(
        (_) async => jsonBody({
          'status': entry.status,
          'message': 'provider-body secret-key',
          'code': entry.code,
          'request_id': 'request-secret',
        }, entry.status),
      );
      final client = _client(adapter);

      await expectLater(
        client.transcribe(
          apiKey: 'fish-key',
          audio: Uint8List.fromList([1]),
          mimeType: 'audio/wav',
          model: FishAsrModel.transcribe2Pro,
        ),
        throwsA(
          isA<CloudEngineException>()
              .having((error) => error.kind, 'kind', entry.kind)
              .having((error) => error.safeMessage, 'message', entry.safe)
              .having(
                (error) => error.toString(),
                'safe',
                allOf(
                  isNot(contains('secret-key')),
                  isNot(contains('request-secret')),
                ),
              ),
        ),
      );
      expect(adapter.requests, hasLength(1));
    }
  });

  test('empty audio fails before network', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'text': 'unused'}, 200),
    );
    final client = _client(adapter);

    await expectLater(
      client.transcribe(
        apiKey: 'fish-key',
        audio: Uint8List(0),
        mimeType: 'audio/wav',
        model: FishAsrModel.transcribe2Pro,
      ),
      throwsA(
        isA<CloudEngineException>().having(
          (error) => error.kind,
          'kind',
          CloudFailureKind.invalidResponse,
        ),
      ),
    );
    expect(adapter.requests, isEmpty);
  });

  test('malformed success body is invalid response', () async {
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'not_text': true}, 200),
    );
    final client = _client(adapter);

    await expectLater(
      client.transcribe(
        apiKey: 'fish-key',
        audio: Uint8List.fromList([1]),
        mimeType: 'audio/wav',
        model: FishAsrModel.transcribe2Pro,
      ),
      throwsA(
        isA<CloudEngineException>().having(
          (error) => error.kind,
          'kind',
          CloudFailureKind.invalidResponse,
        ),
      ),
    );
  });

  test('cancelled request maps to cancelled', () async {
    final adapter = RecordingAdapter(
      (request) async => throw DioException(
        requestOptions: request,
        type: DioExceptionType.cancel,
      ),
    );
    final client = _client(adapter);

    await expectLater(
      client.transcribe(
        apiKey: 'fish-key',
        audio: Uint8List.fromList([1]),
        mimeType: 'audio/wav',
        model: FishAsrModel.transcribe2Pro,
      ),
      throwsA(
        isA<CloudEngineException>().having(
          (error) => error.kind,
          'kind',
          CloudFailureKind.cancelled,
        ),
      ),
    );
  });
}

FishAsrClient _client(RecordingAdapter adapter) {
  return FishAsrClient(
    testDio(adapter),
    endpoint: CloudBuiltInConfigs.fishAsrEndpoint,
    auth: CloudBuiltInConfigs.fishAuth,
  );
}
