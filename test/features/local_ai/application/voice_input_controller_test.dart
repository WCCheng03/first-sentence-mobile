import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_asr_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  late MemorySecureValueStore secureStore;
  late MimoKeyStore keyStore;
  late FakeVoiceRecorder recorder;
  late FakeSpeechTranscriber transcriber;

  setUp(() {
    secureStore = MemorySecureValueStore();
    keyStore = MimoKeyStore(secureStore);
    recorder = FakeVoiceRecorder();
    transcriber = FakeSpeechTranscriber();
  });

  VoiceInputController controllerFor({
    String? languageCode,
    Duration minimumDuration = Duration.zero,
    Duration maximumDuration = const Duration(seconds: 120),
    Duration tickInterval = const Duration(milliseconds: 250),
    SpeechTranscriber? transcriberOverride,
  }) {
    return VoiceInputController(
      space: SpaceId.guest(),
      languageCode: languageCode,
      keyStore: keyStore,
      recorder: recorder,
      transcriber: transcriberOverride ?? transcriber,
      minimumDuration: minimumDuration,
      maximumDuration: maximumDuration,
      tickInterval: tickInterval,
    );
  }

  Future<void> waitUntil(bool Function() predicate) async {
    for (var i = 0; i < 500; i++) {
      if (predicate()) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('condition was not reached');
  }

  test(
    'voice delivery emits audio, transcript and delivery metadata',
    () async {
      await keyStore.write(SpaceId.guest(), 'key-123');
      final controller = controllerFor(languageCode: 'en-US');
      addTearDown(controller.dispose);

      await controller.startRecording();
      expect(controller.state.status, VoiceInputStatus.recording);
      expect(recorder.startCalls, 1);

      await Future<void>.delayed(const Duration(milliseconds: 60));
      await controller.finishRecording(delivery: VoiceInputDelivery.voice);

      expect(controller.state.status, VoiceInputStatus.idle);
      final result = controller.state.result;
      expect(result, isNotNull);
      expect(result!.delivery, VoiceInputDelivery.voice);
      expect(result.transcript, 'Hello from voice');
      expect(result.audioBytes, recorder.capture!.bytes);
      expect(result.mimeType, 'audio/wav');
      expect(result.duration.inMilliseconds, greaterThanOrEqualTo(50));
      expect(controller.state.resultSerial, 1);
      expect(recorder.stopCalls, 1);
      expect(transcriber.calls, 1);
      expect(transcriber.apiKey, 'key-123');
      expect(transcriber.mimeType, 'audio/wav');
      expect(transcriber.language, 'en-US');
      expect(transcriber.audio, isNotEmpty);
    },
  );

  test('text delivery emits the transcript without audio bytes', () async {
    await keyStore.write(SpaceId.guest(), 'key-123');
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.status, VoiceInputStatus.idle);
    final result = controller.state.result;
    expect(result, isNotNull);
    expect(result!.delivery, VoiceInputDelivery.text);
    expect(result.transcript, 'Hello from voice');
    expect(result.audioBytes, isNull);
    expect(result.mimeType, 'audio/wav');
    expect(controller.state.resultSerial, 1);
    expect(transcriber.calls, 1);
  });

  test('does not record without a MiMo API key', () async {
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();

    expect(controller.state.status, VoiceInputStatus.idle);
    expect(controller.state.errorCode, 'missingKey');
    expect(recorder.permissionCalls, 0);
    expect(recorder.startCalls, 0);
  });

  test('reports denied microphone permission', () async {
    await keyStore.write(SpaceId.guest(), 'key-123');
    recorder.permissionGranted = false;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();

    expect(controller.state.status, VoiceInputStatus.idle);
    expect(controller.state.errorCode, 'permissionDenied');
    expect(controller.state.result, isNull);
    expect(recorder.startCalls, 0);
    expect(transcriber.calls, 0);
  });

  test('rejects captures shorter than the minimum duration', () async {
    await keyStore.write(SpaceId.guest(), 'key-123');
    final controller = controllerFor(minimumDuration: const Duration(hours: 1));
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.voice);

    expect(controller.state.errorCode, 'recordingTooShort');
    expect(controller.state.result, isNull);
    expect(transcriber.calls, 0);
  });

  test(
    'maps ASR failures to a retryable voice error without a result',
    () async {
      await keyStore.write(SpaceId.guest(), 'key-123');
      transcriber.error = const MimoException(
        MimoFailureKind.rateLimited,
        message: 'MiMo 服务请求过于频繁，请稍后重试',
      );
      final controller = controllerFor();
      addTearDown(controller.dispose);

      await controller.startRecording();
      await controller.finishRecording(delivery: VoiceInputDelivery.voice);

      expect(controller.state.status, VoiceInputStatus.idle);
      expect(controller.state.errorCode, 'asr_rateLimited');
      expect(controller.state.errorMessage, contains('请求过于频繁'));
      expect(controller.state.result, isNull);
      expect(controller.state.resultSerial, 0);
    },
  );

  test('cancel discards the active recording without transcribing', () async {
    await keyStore.write(SpaceId.guest(), 'key-123');
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.cancelRecording();

    expect(controller.state.status, VoiceInputStatus.idle);
    expect(controller.state.result, isNull);
    expect(controller.state.resultSerial, 0);
    expect(recorder.cancelCalls, greaterThanOrEqualTo(1));
    expect(transcriber.calls, 0);
  });

  group('maximum duration with an unknown release zone', () {
    test('stops the capture but defers delivery until the release', () async {
      await keyStore.write(SpaceId.guest(), 'key-123');
      final controller = controllerFor(
        maximumDuration: const Duration(milliseconds: 120),
        tickInterval: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      await controller.startRecording();
      await waitUntil(
        () =>
            controller.state.maximumReached &&
            recorder.stopCalls == 1 &&
            transcriber.calls == 1,
      );

      // The pointer is still down: the state stays recording, the capture
      // stopped exactly once and nothing was emitted or cancelled yet.
      expect(controller.state.status, VoiceInputStatus.recording);
      expect(controller.state.result, isNull);
      expect(controller.state.resultSerial, 0);
      expect(recorder.stopCalls, 1);
      expect(recorder.cancelCalls, 0);
      expect(transcriber.calls, 1);

      // Releasing over the voice zone delivers the held recording once.
      await controller.finishRecording(delivery: VoiceInputDelivery.voice);

      expect(controller.state.status, VoiceInputStatus.idle);
      final result = controller.state.result;
      expect(result, isNotNull);
      expect(result!.delivery, VoiceInputDelivery.voice);
      expect(result.audioBytes, recorder.capture!.bytes);
      expect(result.duration, greaterThanOrEqualTo(controller.maximumDuration));
      expect(controller.state.resultSerial, 1);
      expect(recorder.stopCalls, 1, reason: 'capture must not stop twice');
      expect(transcriber.calls, 1);
    });

    test('text release after maximum converts without audio bytes', () async {
      await keyStore.write(SpaceId.guest(), 'key-123');
      final controller = controllerFor(
        maximumDuration: const Duration(milliseconds: 120),
        tickInterval: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      await controller.startRecording();
      await waitUntil(() => controller.state.maximumReached);
      await controller.finishRecording(delivery: VoiceInputDelivery.text);

      final result = controller.state.result;
      expect(result, isNotNull);
      expect(result!.delivery, VoiceInputDelivery.text);
      expect(result.transcript, 'Hello from voice');
      expect(result.audioBytes, isNull);
      expect(controller.state.resultSerial, 1);
      expect(recorder.stopCalls, 1);
    });

    test('cancel after maximum discards the held capture', () async {
      await keyStore.write(SpaceId.guest(), 'key-123');
      final controller = controllerFor(
        maximumDuration: const Duration(milliseconds: 120),
        tickInterval: const Duration(milliseconds: 20),
      );
      addTearDown(controller.dispose);

      await controller.startRecording();
      await waitUntil(
        () => controller.state.maximumReached && transcriber.calls == 1,
      );
      await controller.cancelRecording();

      expect(controller.state.status, VoiceInputStatus.idle);
      expect(controller.state.maximumReached, isFalse);
      expect(controller.state.result, isNull);
      expect(controller.state.resultSerial, 0);
      expect(recorder.stopCalls, 1);
    });

    test('release during the maximum transcription applies the zone', () async {
      await keyStore.write(SpaceId.guest(), 'key-123');
      final gated = _GatedSpeechTranscriber();
      final controller = controllerFor(
        maximumDuration: const Duration(milliseconds: 120),
        tickInterval: const Duration(milliseconds: 20),
        transcriberOverride: gated,
      );
      addTearDown(controller.dispose);

      await controller.startRecording();
      await waitUntil(() => gated.calls == 1);

      // The user releases while the maximum-stop transcription is still
      // running: the chosen zone must win once it completes.
      final releasing = controller.finishRecording(
        delivery: VoiceInputDelivery.text,
      );
      gated.gate.complete();
      await releasing;

      expect(controller.state.status, VoiceInputStatus.idle);
      final result = controller.state.result;
      expect(result, isNotNull);
      expect(result!.delivery, VoiceInputDelivery.text);
      expect(result.audioBytes, isNull);
      expect(controller.state.resultSerial, 1);
      expect(recorder.stopCalls, 1);
    });

    test(
      'cancel during the maximum transcription discards the late result',
      () async {
        await keyStore.write(SpaceId.guest(), 'key-123');
        final gated = _GatedSpeechTranscriber();
        final controller = controllerFor(
          maximumDuration: const Duration(milliseconds: 120),
          tickInterval: const Duration(milliseconds: 20),
          transcriberOverride: gated,
        );
        addTearDown(controller.dispose);

        await controller.startRecording();
        await waitUntil(() => gated.calls == 1);

        await controller.cancelRecording();
        gated.gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(controller.state.status, VoiceInputStatus.idle);
        expect(controller.state.result, isNull);
        expect(controller.state.resultSerial, 0);
        expect(
          transcriber.calls,
          0,
          reason: 'the fake is replaced by the gate',
        );
      },
    );
  });

  test('repeated finishRecording calls emit the result only once', () async {
    await keyStore.write(SpaceId.guest(), 'key-123');
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await Future.wait([
      controller.finishRecording(delivery: VoiceInputDelivery.voice),
      controller.finishRecording(delivery: VoiceInputDelivery.voice),
    ]);
    // A late extra call must not emit a second result either.
    await controller.finishRecording(delivery: VoiceInputDelivery.voice);

    expect(controller.state.resultSerial, 1);
    expect(transcriber.calls, 1);
    expect(recorder.stopCalls, 1);
  });
}

class _GatedSpeechTranscriber implements SpeechTranscriber {
  final Completer<void> gate = Completer<void>();
  int calls = 0;

  @override
  Future<String> transcribe({
    required String apiKey,
    required Uint8List audio,
    required String mimeType,
    String language = 'auto',
    CancelToken? cancelToken,
  }) async {
    calls++;
    await gate.future;
    return 'Hello from voice';
  }
}
