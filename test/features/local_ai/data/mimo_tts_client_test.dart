import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

const _style = VoiceStyle(
  playbackRate: 1.25,
  pace: VoicePace.slow,
  emotion: '温和耐心',
  accent: '标准美式英语',
  role: '老师',
  customInstruction: '句尾自然一些',
);

ResponseBody _audioBody(String data, {int statusCode = 200}) => jsonBody({
  'choices': [
    {
      'message': {
        'audio': {'data': data},
      },
    },
  ],
}, statusCode);

String _repeat(String value, int count) => List.filled(count, value).join();

void main() {
  group('MimoTtsRequestBuilder', () {
    test('preset request uses only voice audioDirection', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: '独立书店老板',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: 'Mia',
          style: _style,
        ),
        text: '[低声]Hello there.',
      );
      final serialized = jsonEncode(body);

      expect(body.keys.toSet(), {'model', 'messages', 'audio'});
      expect(body['model'], 'mimo-v2.5-tts');
      expect(body['audio'], {'voice': 'Mia', 'format': 'mp3'});
      expect(body['messages'][0]['role'], 'user');
      final userContent = body['messages'][0]['content'] as String;
      expect(userContent, contains('句尾自然一些'));
      expect(userContent, contains('温和耐心'));
      expect(serialized, isNot(contains('独立书店老板')));
      expect(body['messages'].last, {
        'role': 'assistant',
        'content': '[低声]Hello there.',
      });
      expect(body.toString(), isNot(contains('speed')));
      expect(body.toString(), isNot(contains('modalities')));
    });

    test('preset request sends custom voice direction', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: 'Mia',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: 'Mia',
          style: VoiceStyle(customInstruction: '句尾放轻'),
        ),
        text: '[低声]Hello.',
      );

      expect(body['messages'], [
        {'role': 'user', 'content': '请自然、清晰地朗读。句尾放轻'},
        {'role': 'assistant', 'content': '[低声]Hello.'},
      ]);
    });

    test('preset request uses configured model when provided', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: 'Mia',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: 'Mia',
        ),
        text: 'Hello.',
        modelName: 'mimo-v2.5-tts-next',
      );

      expect(body['model'], 'mimo-v2.5-tts-next');
    });

    test('preset request includes structured voice style', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: 'Mia',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: 'Mia',
          style: _style,
        ),
        text: 'Hello.',
      );

      expect(body['messages'][0]['role'], 'user');
      final userContent = body['messages'][0]['content'] as String;
      expect(userContent, contains('温和耐心'));
      expect(userContent, contains('标准美式英语'));
      expect(userContent, contains('句尾自然一些'));
      expect(body['messages'].last, {'role': 'assistant', 'content': 'Hello.'});
    });

    test('preset omits the user message when voice style is empty', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: 'Mia',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: 'Mia',
        ),
        text: 'Hello.',
      );

      expect(body['messages'], [
        {'role': 'assistant', 'content': 'Hello.'},
      ]);
    });

    test('design request combines description and voice audioDirection', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: '课堂',
          sourceKind: VoiceSourceKind.design,
          designPrompt: '年轻、清晰、像老师',
          style: _style,
        ),
        text: 'Open your books.',
      );

      expect(body['model'], 'mimo-v2.5-tts-voicedesign');
      expect(body['audio'], {'format': 'mp3', 'optimize_text_preview': false});
      expect(body['messages'][0]['role'], 'user');
      final userContent = body['messages'][0]['content'] as String;
      expect(userContent, startsWith('【音色】年轻、清晰、像老师'));
      expect(userContent, contains('朗读要求：'));
      expect(userContent, contains('温和耐心'));
      expect(userContent, contains('句尾自然一些'));
      expect(body['messages'].last, {
        'role': 'assistant',
        'content': 'Open your books.',
      });
    });

    test('design request includes default audioDirection', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: '课堂',
          sourceKind: VoiceSourceKind.design,
          designPrompt: '年轻、清晰、像老师',
        ),
        text: 'Open your books.',
      );

      final userContent = body['messages'][0]['content'] as String;
      expect(userContent, startsWith('【音色】年轻、清晰、像老师'));
      expect(userContent, contains('朗读要求：请自然、清晰地朗读。'));
    });

    test('clone request sends only voice audioDirection', () {
      final body = MimoTtsRequestBuilder().build(
        voice: const VoiceSnapshot(
          profileName: '我的声音',
          sourceKind: VoiceSourceKind.clone,
          sampleAssetId: 'a1',
          sampleSha256: 'hash',
          style: _style,
        ),
        cloneSampleBase64: 'QUJD',
        text: 'Hello.',
      );

      expect(body['model'], 'mimo-v2.5-tts-voiceclone');
      expect(body['audio'], {
        'voice': 'data:audio/mpeg;base64,QUJD',
        'format': 'mp3',
      });
      expect(body['messages'][0]['role'], 'user');
      final userContent = body['messages'][0]['content'] as String;
      expect(userContent, contains('温和耐心'));
      expect(userContent, contains('句尾自然一些'));
      expect(body['messages'].last, {'role': 'assistant', 'content': 'Hello.'});
    });

    test('clone detects WAV samples and omits an empty user message', () {
      final wavHeader = base64Encode([
        ...ascii.encode('RIFF'),
        0,
        0,
        0,
        0,
        ...ascii.encode('WAVE'),
      ]);
      final body = MimoTtsRequestBuilder().build(
        voice: VoiceSnapshot.forTest(sourceKind: VoiceSourceKind.clone),
        cloneSampleBase64: wavHeader,
        text: 'Hello.',
      );

      expect(body['audio']['voice'], 'data:audio/wav;base64,$wavHeader');
      expect(body['messages'], [
        {'role': 'assistant', 'content': 'Hello.'},
      ]);
    });

    test('clone rejects empty and over-limit samples', () {
      final builder = MimoTtsRequestBuilder();
      final cloneVoice = VoiceSnapshot.forTest(
        sourceKind: VoiceSourceKind.clone,
      );

      expect(
        () => builder.build(voice: cloneVoice, text: 'Hi'),
        throwsA(isA<MimoException>()),
      );
      expect(
        () =>
            builder.build(voice: cloneVoice, text: 'Hi', cloneSampleBase64: ''),
        throwsA(isA<MimoException>()),
      );
      expect(
        () => builder.build(
          voice: cloneVoice,
          text: 'Hi',
          cloneSampleBase64: _repeat('A', 10 * 1024 * 1024 + 1),
        ),
        throwsA(
          isA<MimoException>().having(
            (error) => error.kind,
            'kind',
            MimoFailureKind.invalidResponse,
          ),
        ),
      );
    });
  });

  group('MimoTtsClient', () {
    test('extracts and decodes choices[0].message.audio.data', () async {
      final adapter = RecordingAdapter(
        (_) async => _audioBody(base64Encode([1, 2, 3])),
      );
      final client = MimoTtsClient(testDio(adapter));
      final bytes = await client.synthesize(
        apiKey: 'k',
        voice: const VoiceSnapshot(
          profileName: 'Mia',
          sourceKind: VoiceSourceKind.presetCopy,
          presetVoiceId: 'Mia',
          style: VoiceStyle(customInstruction: '句尾放轻'),
        ),
        text: 'Hi',
      );

      expect(bytes, [1, 2, 3]);
      expect(adapter.lastOptions.headers['Authorization'], 'Bearer k');
      expect(
        adapter.lastOptions.uri.toString(),
        'https://api.xiaomimimo.com/v1/chat/completions',
      );
      expect(adapter.lastOptions.data, {
        'model': 'mimo-v2.5-tts',
        'messages': [
          {'role': 'user', 'content': '请自然、清晰地朗读。句尾放轻'},
          {'role': 'assistant', 'content': 'Hi'},
        ],
        'audio': {'voice': 'Mia', 'format': 'mp3'},
      });
    });

    test('client sends its configured model for preset voices', () async {
      final adapter = RecordingAdapter(
        (_) async => _audioBody(base64Encode([1])),
      );
      final client = MimoTtsClient(
        testDio(adapter),
        modelName: 'mimo-v2.5-tts-next',
      );

      await client.synthesize(
        apiKey: 'k',
        voice: VoiceSnapshot.forTest(),
        text: 'Hi',
      );

      expect(adapter.lastOptions.data['model'], 'mimo-v2.5-tts-next');
    });

    test('empty audio is invalidResponse', () async {
      final client = MimoTtsClient(
        testDio(RecordingAdapter((_) async => _audioBody(''))),
      );

      await expectLater(
        client.synthesize(
          apiKey: 'k',
          voice: VoiceSnapshot.forTest(),
          text: 'Hi',
        ),
        throwsA(
          isA<MimoException>().having(
            (error) => error.kind,
            'kind',
            MimoFailureKind.invalidResponse,
          ),
        ),
      );
    });

    test(
      'invalid base64 and invalid response shapes are invalidResponse',
      () async {
        for (final response in [
          _audioBody('not-base64!'),
          jsonBody({
            'choices': [
              {'message': {}},
            ],
          }, 200),
          jsonBody({'choices': []}, 200),
        ]) {
          final client = MimoTtsClient(
            testDio(RecordingAdapter((_) async => response)),
          );

          await expectLater(
            client.synthesize(
              apiKey: 'k',
              voice: VoiceSnapshot.forTest(),
              text: 'Hi',
            ),
            throwsA(
              isA<MimoException>().having(
                (error) => error.kind,
                'kind',
                MimoFailureKind.invalidResponse,
              ),
            ),
          );
        }
      },
    );

    test('HTTP failures map to fixed failure kinds', () async {
      final cases = {
        401: MimoFailureKind.unauthorized,
        403: MimoFailureKind.unauthorized,
        429: MimoFailureKind.rateLimited,
        503: MimoFailureKind.server,
        400: MimoFailureKind.invalidResponse,
      };

      for (final entry in cases.entries) {
        final client = MimoTtsClient(
          testDio(
            RecordingAdapter(
              (_) async => jsonBody({
                'error': {'message': 'provider body'},
              }, entry.key),
            ),
          ),
        );

        await expectLater(
          client.synthesize(
            apiKey: 'secret',
            voice: VoiceSnapshot.forTest(),
            text: 'Hi',
          ),
          throwsA(
            isA<MimoException>().having(
              (error) => error.kind,
              'kind',
              entry.value,
            ),
          ),
        );
      }
    });

    test('network errors are safe and do not expose key or sample', () async {
      final adapter = RecordingAdapter(
        (options) async => throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ),
      );
      final client = MimoTtsClient(testDio(adapter));

      await expectLater(
        client.synthesize(
          apiKey: 'secret-key',
          voice: const VoiceSnapshot(
            profileName: 'Clone',
            sourceKind: VoiceSourceKind.clone,
            style: VoiceStyle(),
          ),
          text: 'Hi',
          cloneSampleBase64: 'c2FtcGxlLXNlY3JldA==',
        ),
        throwsA(
          isA<MimoException>()
              .having((error) => error.kind, 'kind', MimoFailureKind.network)
              .having(
                (error) => error.toString(),
                'safe',
                allOf(
                  isNot(contains('secret-key')),
                  isNot(contains('sample-secret')),
                ),
              ),
        ),
      );
    });

    test('oversized clone is rejected before network', () async {
      final adapter = RecordingAdapter((_) async => _audioBody('AA=='));
      final client = MimoTtsClient(testDio(adapter));

      await expectLater(
        client.synthesize(
          apiKey: 'k',
          voice: VoiceSnapshot.forTest(sourceKind: VoiceSourceKind.clone),
          text: 'Hi',
          cloneSampleBase64: _repeat('A', 10 * 1024 * 1024 + 1),
        ),
        throwsA(isA<MimoException>()),
      );
      expect(adapter.requests, isEmpty);
    });

    test('the cancel token reaches Dio unchanged', () async {
      final cancelToken = CancelToken();
      final adapter = RecordingAdapter(
        (_) async => _audioBody(base64Encode([1])),
      );
      final client = MimoTtsClient(testDio(adapter));

      await client.synthesize(
        apiKey: 'k',
        voice: VoiceSnapshot.forTest(),
        text: 'Hi',
        cancelToken: cancelToken,
      );

      expect(adapter.lastOptions.cancelToken, same(cancelToken));
    });
  });
}
