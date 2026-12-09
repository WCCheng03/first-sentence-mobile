import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/features/local_ai/application/tts_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart'
    as mimo;
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

// MPEG-1 Layer III, 128 kbps, 44.1 kHz, no padding: 417 bytes.
final Uint8List _validMp3Frame = Uint8List(417)
  ..setRange(0, 4, [0xff, 0xfb, 0x90, 0x64]);
final Uint8List _validMp3Bytes = Uint8List.fromList([
  0x49,
  0x44,
  0x33,
  0x04,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  ..._validMp3Frame,
]);

ResponseBody _audioBody(
  List<int> bytes, {
  int statusCode = 200,
  String contentType = 'audio/mpeg',
}) {
  return ResponseBody.fromBytes(
    bytes,
    statusCode,
    headers: {
      Headers.contentTypeHeader: [contentType],
    },
  );
}

ResponseBody _mimoBody(List<int> bytes, {int statusCode = 200}) {
  return jsonBody({
    'choices': [
      {
        'message': {
          'audio': {'data': base64Encode(bytes)},
        },
      },
    ],
  }, statusCode);
}

final VoiceSnapshot _voice = VoiceSnapshot.forTest();
const TtsExecutionContext _mimoContext = TtsExecutionContext.mimo();
const TtsExecutionContext _fishContext = TtsExecutionContext.fish(
  model: FishTtsModel.s3Pro,
  referenceId: 'fish-reference',
);

({
  TtsGateway gateway,
  RecordingAdapter mimoAdapter,
  RecordingAdapter fishAdapter,
})
_createGateway(
  MemorySecureValueStore secure, {
  RecordingAdapter? mimoAdapter,
  RecordingAdapter? fishAdapter,
  bool allowFishCueRetry = true,
}) {
  final resolvedMimoAdapter =
      mimoAdapter ?? RecordingAdapter((_) async => _mimoBody([1, 2, 3]));
  final resolvedFishAdapter =
      fishAdapter ?? RecordingAdapter((_) async => _audioBody(_validMp3Bytes));
  final gateway = TtsGateway(
    space: SpaceId.guest(),
    mimoTts: mimo.MimoTtsClient(testDio(resolvedMimoAdapter)),
    fishTts: FishTtsClient(testDio(resolvedFishAdapter)),
    mimoKeys: MimoKeyStore(secure),
    fishKeys: FishTtsKeyStore(secure),
    allowFishCueRetry: allowFishCueRetry,
  );
  return (
    gateway: gateway,
    mimoAdapter: resolvedMimoAdapter,
    fishAdapter: resolvedFishAdapter,
  );
}

MemorySecureValueStore _secureStore({bool mimo = true, bool fish = true}) {
  return MemorySecureValueStore({
    if (mimo) MimoKeyStore.storageKey(SpaceId.guest()): 'mimo-key',
    if (fish) FishTtsKeyStore.storageKey(SpaceId.guest()): 'fish-key',
  });
}

Matcher _ttsFailure(TtsFailureKind kind, {int? statusCode}) {
  var matcher = isA<TtsException>().having((error) => error.kind, 'kind', kind);
  if (statusCode != null) {
    matcher = matcher.having(
      (error) => error.statusCode,
      'statusCode',
      statusCode,
    );
  }
  return throwsA(matcher);
}

void main() {
  group('TtsGateway', () {
    test(
      'MiMo context reads only the MiMo key and passes voice data',
      () async {
        final fixture = _createGateway(_secureStore());

        final bytes = await fixture.gateway.synthesize(
          context: _mimoContext,
          voice: _voice,
          text: 'MiMo hello.',
          cloneSampleBase64: 'ignored-for-preset',
        );

        expect(bytes, [1, 2, 3]);
        expect(fixture.mimoAdapter.requests, hasLength(1));
        expect(fixture.fishAdapter.requests, isEmpty);
        final request = fixture.mimoAdapter.lastOptions;
        expect(request.headers['Authorization'], 'Bearer mimo-key');
        expect(request.data['audio']['voice'], _voice.presetVoiceId);
        expect(request.data['messages'], [
          {'role': 'assistant', 'content': 'MiMo hello.'},
        ]);
      },
    );

    test(
      'Fish context reads only the Fish key and model/reference ID',
      () async {
        final fixture = _createGateway(_secureStore());

        final bytes = await fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: 'Fish hello.',
          cloneSampleBase64: 'must not reach Fish',
        );

        expect(bytes, _validMp3Bytes);
        expect(fixture.fishAdapter.requests, hasLength(1));
        expect(fixture.mimoAdapter.requests, isEmpty);
        final request = fixture.fishAdapter.lastOptions;
        expect(request.headers['Authorization'], 'Bearer fish-key');
        expect(request.headers['model'], 's3-pro');
        expect(request.data['reference_id'], 'fish-reference');
        expect(request.data['text'], 'Fish hello.');
        expect(request.data.toString(), isNot(contains('must not reach Fish')));
      },
    );

    test('Fish removes unsupported cues before the first request', () async {
      final fixture = _createGateway(_secureStore());

      await fixture.gateway.synthesize(
        context: _fishContext,
        voice: _voice,
        text: '[happy]Hello [smile]world.',
      );

      expect(
        fixture.fishAdapter.lastOptions.data['text'],
        '[happy]Hello world.',
      );
    });

    test('Fish retries an unusable 200 once with every cue removed', () async {
      var calls = 0;
      final fishAdapter = RecordingAdapter((_) async {
        calls++;
        return calls == 1 ? _audioBody([1, 2, 3]) : _audioBody(_validMp3Bytes);
      });
      final fixture = _createGateway(_secureStore(), fishAdapter: fishAdapter);

      final bytes = await fixture.gateway.synthesize(
        context: _fishContext,
        voice: _voice,
        text: '[happy]Hello [x] [smile]world.',
      );

      expect(bytes, _validMp3Bytes);
      expect(fixture.fishAdapter.requests, hasLength(2));
      expect(
        fixture.fishAdapter.requests[0].data['text'],
        '[happy]Hello world.',
      );
      final retryText = fixture.fishAdapter.requests[1].data['text'] as String;
      expect(retryText, 'Hello world.');
      expect(retryText, isNot(contains('[')));
      expect(retryText, isNot(contains(']')));
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('Fish retries an empty 200 once', () async {
      var calls = 0;
      final fishAdapter = RecordingAdapter((_) async {
        calls++;
        return calls == 1 ? _audioBody([]) : _audioBody(_validMp3Bytes);
      });
      final fixture = _createGateway(_secureStore(), fishAdapter: fishAdapter);

      final bytes = await fixture.gateway.synthesize(
        context: _fishContext,
        voice: _voice,
        text: '[happy]Hello.',
      );

      expect(bytes, _validMp3Bytes);
      expect(fixture.fishAdapter.requests, hasLength(2));
      expect(fixture.fishAdapter.requests[1].data['text'], 'Hello.');
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('Fish never retries more than once', () async {
      final fixture = _createGateway(
        _secureStore(),
        fishAdapter: RecordingAdapter((_) async => _audioBody([1, 2, 3])),
      );

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: '[happy]Hello.',
        ),
        _ttsFailure(TtsFailureKind.invalidResponse),
      );

      expect(fixture.fishAdapter.requests, hasLength(2));
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('foreground Fish failure sends exactly one request', () async {
      final fixture = _createGateway(
        _secureStore(),
        allowFishCueRetry: false,
        fishAdapter: RecordingAdapter((_) async => _audioBody([1, 2, 3])),
      );

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: '[happy]Hello.',
        ),
        _ttsFailure(TtsFailureKind.invalidResponse),
      );
      expect(fixture.fishAdapter.requests, hasLength(1));
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('Fish does not retry an untagged unusable 200', () async {
      final fixture = _createGateway(
        _secureStore(),
        fishAdapter: RecordingAdapter((_) async => _audioBody([1, 2, 3])),
      );

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: 'Hello.',
        ),
        _ttsFailure(TtsFailureKind.invalidResponse),
      );

      expect(fixture.fishAdapter.requests, hasLength(1));
    });

    test('Fish does not retry HTTP failures', () async {
      final fixture = _createGateway(
        _secureStore(),
        fishAdapter: RecordingAdapter(
          (_) async => _audioBody(
            utf8.encode('provider failure'),
            statusCode: 500,
            contentType: 'application/json',
          ),
        ),
      );

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: '[happy]Hello.',
        ),
        _ttsFailure(TtsFailureKind.server, statusCode: 500),
      );

      expect(fixture.fishAdapter.requests, hasLength(1));
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('Fish does not retry non-success 4xx and non-200 2xx', () async {
      const cases = [
        (status: 400, kind: TtsFailureKind.invalidRequest),
        (status: 401, kind: TtsFailureKind.unauthorized),
        (status: 402, kind: TtsFailureKind.paymentRequired),
        (status: 422, kind: TtsFailureKind.invalidRequest),
        (status: 429, kind: TtsFailureKind.rateLimited),
        (status: 201, kind: TtsFailureKind.invalidResponse),
        (status: 204, kind: TtsFailureKind.invalidResponse),
      ];

      for (final testCase in cases) {
        final fishAdapter = RecordingAdapter((_) async {
          if (testCase.status == 201) {
            return _audioBody(_validMp3Bytes, statusCode: 201);
          }
          if (testCase.status == 204) {
            return _audioBody([], statusCode: 204);
          }
          return _audioBody(
            utf8.encode('provider failure'),
            statusCode: testCase.status,
            contentType: 'application/json',
          );
        });
        final fixture = _createGateway(
          _secureStore(),
          fishAdapter: fishAdapter,
        );

        await expectLater(
          fixture.gateway.synthesize(
            context: _fishContext,
            voice: _voice,
            text: '[happy]Hello.',
          ),
          _ttsFailure(testCase.kind, statusCode: testCase.status),
          reason: 'status ${testCase.status}',
        );

        expect(
          fixture.fishAdapter.requests,
          hasLength(1),
          reason: 'status ${testCase.status}',
        );
        expect(fixture.mimoAdapter.requests, isEmpty);
      }
    });

    test('Fish does not retry cancellation', () async {
      final fishAdapter = RecordingAdapter(
        (options) async => throw DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
        ),
      );
      final fixture = _createGateway(_secureStore(), fishAdapter: fishAdapter);

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: '[happy]Hello.',
          cancelToken: CancelToken(),
        ),
        _ttsFailure(TtsFailureKind.cancelled),
      );

      expect(fixture.fishAdapter.requests, hasLength(1));
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('Fish does not retry transport failures', () async {
      final fixture = _createGateway(
        _secureStore(),
        fishAdapter: RecordingAdapter(
          (options) async => throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          ),
        ),
      );

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: '[happy]Hello.',
        ),
        _ttsFailure(TtsFailureKind.network),
      );

      expect(fixture.fishAdapter.requests, hasLength(1));
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('missing Fish key fails without consulting MiMo', () async {
      final fixture = _createGateway(_secureStore(fish: false));

      await expectLater(
        fixture.gateway.synthesize(
          context: _fishContext,
          voice: _voice,
          text: 'Hello.',
        ),
        throwsA(
          isA<TtsException>()
              .having(
                (error) => error.kind,
                'kind',
                TtsFailureKind.notConfigured,
              )
              .having(
                (error) => error.message,
                'message',
                '请先在 AI 语音设置中配置 Fish Audio API Key。',
              ),
        ),
      );

      expect(fixture.fishAdapter.requests, isEmpty);
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('missing Fish model fails without consulting MiMo', () async {
      final fixture = _createGateway(_secureStore());

      await expectLater(
        fixture.gateway.synthesize(
          context: TtsExecutionContext.fromStored(
            provider: 'fish',
            fishModel: null,
            fishReferenceId: 'fish-reference',
          ),
          voice: _voice,
          text: 'Hello.',
        ),
        _ttsFailure(TtsFailureKind.invalidRequest),
      );

      expect(fixture.fishAdapter.requests, isEmpty);
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('missing Fish reference ID fails without consulting MiMo', () async {
      final fixture = _createGateway(_secureStore());

      await expectLater(
        fixture.gateway.synthesize(
          context: TtsExecutionContext.fromStored(
            provider: 'fish',
            fishModel: FishTtsModel.s3Pro.wireId,
            fishReferenceId: null,
          ),
          voice: _voice,
          text: 'Hello.',
        ),
        throwsA(
          isA<TtsException>()
              .having(
                (error) => error.kind,
                'kind',
                TtsFailureKind.invalidRequest,
              )
              .having(
                (error) => error.message,
                'message',
                '请先在 AI 语音设置中填写 Fish Audio reference_id。',
              ),
        ),
      );

      expect(fixture.fishAdapter.requests, isEmpty);
      expect(fixture.mimoAdapter.requests, isEmpty);
    });

    test('MiMo failures are translated to neutral TTS failures', () async {
      final fixture = _createGateway(
        _secureStore(),
        mimoAdapter: RecordingAdapter(
          (_) async => _mimoBody([], statusCode: 401),
        ),
      );

      await expectLater(
        fixture.gateway.synthesize(
          context: _mimoContext,
          voice: _voice,
          text: 'Hello.',
        ),
        _ttsFailure(TtsFailureKind.unauthorized, statusCode: 401),
      );

      expect(fixture.mimoAdapter.requests, hasLength(1));
      expect(fixture.fishAdapter.requests, isEmpty);
    });
  });
}
