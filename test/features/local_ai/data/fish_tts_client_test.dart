import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

// MPEG-1 Layer III, 128 kbps, 44.1 kHz, no padding:
// floor(144 * 128000 / 44100) = 417 bytes.
const int _validMp3FrameLength = 417;
final Uint8List _validMp3Frame = Uint8List(_validMp3FrameLength)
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
  group('FishTtsClient', () {
    test('sends the fixed Fish request and returns MP3 bytes', () async {
      final adapter = RecordingAdapter((_) async => _audioBody(_validMp3Bytes));
      final client = FishTtsClient(testDio(adapter));

      final bytes = await client.synthesize(
        apiKey: 'fish-key',
        model: FishTtsModel.s21Pro,
        referenceId: 'voice-ref',
        text: '[soft tone]Hello.',
      );

      expect(bytes, _validMp3Bytes);
      final request = adapter.lastOptions;
      expect(request.method, 'POST');
      expect(request.uri.toString(), 'https://api.fish.audio/v1/tts');
      expect(request.headers['Authorization'], 'Bearer fish-key');
      expect(request.headers['model'], 's2.1-pro');
      expect(request.data, {
        'text': '[soft tone]Hello.',
        'reference_id': 'voice-ref',
        'format': 'mp3',
        'sample_rate': 44100,
        'mp3_bitrate': 128,
        'latency': 'balanced',
        'normalize': true,
      });
      expect(request.responseType, ResponseType.bytes);
      expect(request.followRedirects, isFalse);
      expect(request.contentType, Headers.jsonContentType);
    });

    test('maps HTTP failures to provider-neutral kinds', () async {
      final cases = <int, TtsFailureKind>{
        400: TtsFailureKind.invalidRequest,
        401: TtsFailureKind.unauthorized,
        402: TtsFailureKind.paymentRequired,
        403: TtsFailureKind.unauthorized,
        418: TtsFailureKind.invalidResponse,
        422: TtsFailureKind.invalidRequest,
        429: TtsFailureKind.rateLimited,
        500: TtsFailureKind.server,
        503: TtsFailureKind.server,
      };

      for (final entry in cases.entries) {
        final adapter = RecordingAdapter(
          (_) async => _audioBody(
            utf8.encode('provider-body secret-key'),
            statusCode: entry.key,
            contentType: 'application/json',
          ),
        );
        final client = FishTtsClient(testDio(adapter));

        await expectLater(
          client.synthesize(
            apiKey: 'secret-key',
            model: FishTtsModel.s3Pro,
            referenceId: 'voice-ref',
            text: 'Hello.',
          ),
          _ttsFailure(entry.value, statusCode: entry.key),
          reason: 'status ${entry.key}',
        );
        expect(adapter.requests, hasLength(1));
      }
    });

    test(
      'invalid requests name the selected model without provider body',
      () async {
        for (final statusCode in [400, 422]) {
          final adapter = RecordingAdapter(
            (_) async => _audioBody(
              utf8.encode('provider-body secret-key'),
              statusCode: statusCode,
              contentType: 'application/json',
            ),
          );
          final client = FishTtsClient(testDio(adapter));

          try {
            await client.synthesize(
              apiKey: '[密钥]',
              model: FishTtsModel.s21Pro,
              referenceId: 'voice-ref',
              text: 'Hello.',
            );
            fail('expected a TtsException for status $statusCode');
          } on TtsException catch (error) {
            expect(error.kind, TtsFailureKind.invalidRequest);
            expect(error.message, contains('S2.1 Pro'));
            expect(error.message, contains('s2.1-pro'));
            expect(error.message, isNot(contains('provider-body')));
            expect(error.message, isNot(contains('secret-key')));
          }
        }
      },
    );

    test('accepts only HTTP 200 as a successful Fish response', () async {
      for (final statusCode in [201, 204]) {
        final adapter = RecordingAdapter(
          (_) async => statusCode == 201
              ? _audioBody(_validMp3Bytes, statusCode: statusCode)
              : _audioBody([], statusCode: statusCode),
        );
        final client = FishTtsClient(testDio(adapter));

        await expectLater(
          client.synthesize(
            apiKey: '[密钥]',
            model: FishTtsModel.s3Pro,
            referenceId: 'voice-ref',
            text: 'Hello.',
          ),
          _ttsFailure(TtsFailureKind.invalidResponse, statusCode: statusCode),
          reason: 'status $statusCode',
        );
        expect(adapter.requests, hasLength(1));
      }
    });

    test('provider response bodies do not leak through error text', () async {
      final adapter = RecordingAdapter(
        (_) async => _audioBody(
          utf8.encode('provider-body secret-key'),
          statusCode: 400,
          contentType: 'application/json',
        ),
      );
      final client = FishTtsClient(testDio(adapter));

      try {
        await client.synthesize(
          apiKey: 'secret-key',
          model: FishTtsModel.s3Pro,
          referenceId: 'voice-ref',
          text: 'Hello.',
        );
        fail('expected a TtsException');
      } on TtsException catch (error) {
        expect(error.kind, TtsFailureKind.invalidRequest);
        expect(error.toString(), isNot(contains('provider-body')));
        expect(error.toString(), isNot(contains('secret-key')));
      }
    });

    test('maps transport failures to network without retrying', () async {
      for (final type in [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.badCertificate,
        DioExceptionType.unknown,
        DioExceptionType.transformTimeout,
      ]) {
        final adapter = RecordingAdapter(
          (options) async =>
              throw DioException(requestOptions: options, type: type),
        );
        final client = FishTtsClient(testDio(adapter));

        await expectLater(
          client.synthesize(
            apiKey: 'fish-key',
            model: FishTtsModel.s3Pro,
            referenceId: 'voice-ref',
            text: 'Hello.',
          ),
          _ttsFailure(TtsFailureKind.network),
          reason: type.name,
        );
        expect(adapter.requests, hasLength(1));
      }
    });

    test('maps cancellation to cancelled and forwards the token', () async {
      final cancelToken = CancelToken();
      final successfulAdapter = RecordingAdapter(
        (_) async => _audioBody(_validMp3Bytes),
      );
      final successfulClient = FishTtsClient(testDio(successfulAdapter));

      await successfulClient.synthesize(
        apiKey: 'fish-key',
        model: FishTtsModel.s3Pro,
        referenceId: 'voice-ref',
        text: 'Hello.',
        cancelToken: cancelToken,
      );

      expect(successfulAdapter.lastOptions.cancelToken, same(cancelToken));

      final cancelledAdapter = RecordingAdapter(
        (options) async => throw DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
        ),
      );
      final cancelledClient = FishTtsClient(testDio(cancelledAdapter));

      await expectLater(
        cancelledClient.synthesize(
          apiKey: 'fish-key',
          model: FishTtsModel.s3Pro,
          referenceId: 'voice-ref',
          text: 'Hello.',
          cancelToken: CancelToken(),
        ),
        _ttsFailure(TtsFailureKind.cancelled),
      );
      expect(cancelledAdapter.requests, hasLength(1));
    });

    test('rejects empty audio and non-audio bytes without retrying', () async {
      final invalidBodies = [
        Uint8List(0),
        utf8.encode('this is not an mp3'),
        Uint8List.fromList([0xff]),
      ];

      for (final body in invalidBodies) {
        final adapter = RecordingAdapter(
          (_) async => _audioBody(body, contentType: 'audio/mpeg'),
        );
        final client = FishTtsClient(testDio(adapter));

        await expectLater(
          client.synthesize(
            apiKey: 'fish-key',
            model: FishTtsModel.s3Pro,
            referenceId: 'voice-ref',
            text: 'Hello.',
          ),
          _ttsFailure(TtsFailureKind.invalidResponse),
        );
        expect(adapter.requests, hasLength(1));
      }
    });

    test('rejects a frame header truncated before the frame length', () async {
      final truncatedFrame = Uint8List.fromList(
        _validMp3Frame.sublist(0, _validMp3FrameLength - 1),
      );
      final adapter = RecordingAdapter((_) async => _audioBody(truncatedFrame));
      final client = FishTtsClient(testDio(adapter));

      await expectLater(
        client.synthesize(
          apiKey: '[密钥]',
          model: FishTtsModel.s3Pro,
          referenceId: 'voice-ref',
          text: 'Hello.',
        ),
        _ttsFailure(TtsFailureKind.invalidResponse),
      );
      expect(adapter.requests, hasLength(1));
    });

    test('rejects an empty API key before the network', () async {
      final adapter = RecordingAdapter((_) async => _audioBody(_validMp3Bytes));
      final client = FishTtsClient(testDio(adapter));

      await expectLater(
        client.synthesize(
          apiKey: '  ',
          model: FishTtsModel.s3Pro,
          referenceId: 'voice-ref',
          text: 'Hello.',
        ),
        _ttsFailure(TtsFailureKind.notConfigured),
      );
      expect(adapter.requests, isEmpty);
    });

    test('rejects empty text and reference ID before the network', () async {
      final adapter = RecordingAdapter((_) async => _audioBody(_validMp3Bytes));
      final client = FishTtsClient(testDio(adapter));

      await expectLater(
        client.synthesize(
          apiKey: 'fish-key',
          model: FishTtsModel.s3Pro,
          referenceId: 'voice-ref',
          text: '  ',
        ),
        _ttsFailure(TtsFailureKind.invalidRequest),
      );
      await expectLater(
        client.synthesize(
          apiKey: 'fish-key',
          model: FishTtsModel.s3Pro,
          referenceId: '  ',
          text: 'Hello.',
        ),
        _ttsFailure(TtsFailureKind.invalidRequest),
      );

      expect(adapter.requests, isEmpty);
    });
  });

  group('MimoException TTS adapter', () {
    test('maps every MiMo TTS failure kind to neutral TTS failures', () {
      final cases = <MimoFailureKind, TtsFailureKind>{
        MimoFailureKind.unauthorized: TtsFailureKind.unauthorized,
        MimoFailureKind.rateLimited: TtsFailureKind.rateLimited,
        MimoFailureKind.server: TtsFailureKind.server,
        MimoFailureKind.network: TtsFailureKind.network,
        MimoFailureKind.invalidResponse: TtsFailureKind.invalidResponse,
      };

      for (final entry in cases.entries) {
        final adapted = MimoException(
          entry.key,
          statusCode: 499,
          message: 'safe MiMo copy',
        ).toTtsException();

        expect(adapted.kind, entry.value, reason: entry.key.name);
        expect(adapted.statusCode, 499);
        expect(adapted.message, 'safe MiMo copy');
      }
    });
  });
}
