import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_asr_client.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  group('MimoAsrRequestBuilder', () {
    test('uses the documented data URL chat-completions request', () {
      final body = MimoAsrRequestBuilder().build(
        audio: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        language: 'zh-CN',
      );

      expect(body.keys.toSet(), {'model', 'messages', 'asr_options'});
      expect(body['model'], 'mimo-v2.5-asr');
      expect(body['asr_options'], {'language': 'zh'});
      expect(body['messages'], [
        {
          'role': 'user',
          'content': [
            {
              'type': 'input_audio',
              'input_audio': {'data': 'data:audio/wav;base64,AQID'},
            },
          ],
        },
      ]);
    });

    test('normalizes mp3 and unsupported languages', () {
      final body = MimoAsrRequestBuilder().build(
        audio: Uint8List.fromList([1]),
        mimeType: 'audio/mp3',
        language: 'ja',
      );

      expect(
        body['messages'][0]['content'][0]['input_audio']['data'],
        startsWith('data:audio/mpeg;base64,'),
      );
      expect(body['asr_options'], {'language': 'auto'});
    });

    test('rejects empty, unsupported and oversized audio', () {
      expect(
        () => MimoAsrRequestBuilder().build(
          audio: Uint8List(0),
          mimeType: 'audio/wav',
          language: 'auto',
        ),
        throwsA(isA<MimoException>()),
      );
      expect(
        () => MimoAsrRequestBuilder().build(
          audio: Uint8List.fromList([1]),
          mimeType: 'audio/m4a',
          language: 'auto',
        ),
        throwsA(isA<MimoException>()),
      );
      expect(
        () => MimoAsrRequestBuilder().build(
          audio: Uint8List((mimoAsrMaxEncodedAudioBytes * 3 ~/ 4) + 2),
          mimeType: 'audio/wav',
          language: 'auto',
        ),
        throwsA(
          isA<MimoException>().having(
            (error) => error.message,
            'message',
            contains('过大'),
          ),
        ),
      );
    });
  });

  group('MimoAsrClient', () {
    test('posts with bearer auth and parses the transcript', () async {
      final adapter = RecordingAdapter(
        (_) async => jsonBody({
          'choices': [
            {
              'message': {'content': '  hello world  '},
            },
          ],
        }, 200),
      );
      final client = MimoAsrClient(testDio(adapter));

      final text = await client.transcribe(
        apiKey: 'key-123',
        audio: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        language: 'en-US',
      );

      expect(text, 'hello world');
      expect(
        adapter.lastOptions.uri.toString(),
        'https://api.xiaomimimo.com/v1/chat/completions',
      );
      expect(adapter.lastOptions.headers['Authorization'], 'Bearer key-123');
      expect(adapter.lastOptions.data['model'], 'mimo-v2.5-asr');
      expect(adapter.lastOptions.data['stream'], isNull);
      expect(adapter.lastOptions.data['asr_options'], {'language': 'en'});
      expect(adapter.lastOptions.responseType, ResponseType.json);
    });

    test('accepts text parts in the message content', () async {
      final adapter = RecordingAdapter(
        (_) async => jsonBody({
          'choices': [
            {
              'message': {
                'content': [
                  {'type': 'text', 'text': '你'},
                  {'type': 'text', 'text': '好'},
                ],
              },
            },
          ],
        }, 200),
      );
      final client = MimoAsrClient(testDio(adapter));

      expect(
        await client.transcribe(
          apiKey: 'key',
          audio: Uint8List.fromList([1]),
          mimeType: 'audio/wav',
        ),
        '你好',
      );
    });

    test(
      'maps auth and malformed responses without exposing the key',
      () async {
        final unauthorized = RecordingAdapter(
          (_) async => jsonBody({
            'error': {'message': 'invalid key key-123'},
          }, 401),
        );
        await expectLater(
          MimoAsrClient(testDio(unauthorized)).transcribe(
            apiKey: 'key-123',
            audio: Uint8List.fromList([1]),
            mimeType: 'audio/wav',
          ),
          throwsA(
            isA<MimoException>()
                .having(
                  (error) => error.kind,
                  'kind',
                  MimoFailureKind.unauthorized,
                )
                .having(
                  (error) => error.toString(),
                  'safe',
                  isNot(contains('key-123')),
                ),
          ),
        );

        for (final body in <Object?>[
          {},
          {'choices': <Object?>[]},
          {
            'choices': [
              {
                'message': {'content': ''},
              },
            ],
          },
        ]) {
          final adapter = RecordingAdapter((_) async => jsonBody(body, 200));
          await expectLater(
            MimoAsrClient(testDio(adapter)).transcribe(
              apiKey: 'secret',
              audio: Uint8List.fromList([1]),
              mimeType: 'audio/wav',
            ),
            throwsA(isA<MimoException>()),
          );
        }
      },
    );
  });
}
