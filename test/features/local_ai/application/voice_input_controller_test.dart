import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_registry.dart';
import 'package:first_sentence_mobile/core/diagnostics/performance_tracker.dart';
import 'package:first_sentence_mobile/features/local_ai/application/asr_recipient_consent_store.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  late MemorySecureValueStore secureStore;
  late FakeVoiceRecorder recorder;
  late AsrRecipientConsentStore consentStore;
  late _FakeSessionResolver resolver;

  setUp(() {
    secureStore = MemorySecureValueStore();
    recorder = FakeVoiceRecorder();
    consentStore = AsrRecipientConsentStore(secureStore);
    resolver = _FakeSessionResolver();
  });

  VoiceInputController controllerFor({
    String? languageCode,
    Duration minimumDuration = Duration.zero,
    Duration maximumDuration = const Duration(seconds: 120),
    Duration tickInterval = const Duration(milliseconds: 250),
    PerformanceTraceStarter? onTrace,
  }) {
    return VoiceInputController(
      space: SpaceId.guest(),
      languageCode: languageCode,
      resolver: resolver,
      recorder: recorder,
      consentStore: consentStore,
      minimumDuration: minimumDuration,
      maximumDuration: maximumDuration,
      tickInterval: tickInterval,
      onTrace: onTrace,
    );
  }

  void grantRecipient(VoiceAsrSession session) {
    secureStore.values[AsrRecipientConsentStore.storageKey(session.endpoint)] =
        'true';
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
    'voice delivery emits audio, transcript and receiver metadata',
    () async {
      final session = _session();
      grantRecipient(session);
      resolver.current = session;
      final controller = controllerFor(languageCode: 'en-US');
      addTearDown(controller.dispose);

      await controller.startRecording();
      expect(controller.state.status, VoiceInputStatus.recording);
      expect(controller.state.recipientProvider, 'MiMo ASR A');
      expect(
        controller.state.recipientAddress,
        contains('voice-a.example.com'),
      );

      await Future<void>.delayed(const Duration(milliseconds: 60));
      await controller.finishRecording(delivery: VoiceInputDelivery.voice);

      expect(controller.state.status, VoiceInputStatus.idle);
      final result = controller.state.result!;
      expect(result.delivery, VoiceInputDelivery.voice);
      expect(result.transcript, 'Hello from voice');
      expect(result.audioBytes, recorder.capture!.bytes);
      expect(result.duration.inMilliseconds, greaterThanOrEqualTo(50));
      expect(controller.state.resultSerial, 1);
      expect(session.fakeEngine.networkCalls, 1);
      expect(session.fakeEngine.languages.single, 'en-US');
    },
  );

  test('text delivery emits the transcript without audio bytes', () async {
    final session = _session();
    grantRecipient(session);
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.status, VoiceInputStatus.idle);
    final result = controller.state.result!;
    expect(result.delivery, VoiceInputDelivery.text);
    expect(result.audioBytes, isNull);
    expect(session.fakeEngine.networkCalls, 1);
  });

  test(
    'missing active ASR gives the settings action without recording',
    () async {
      resolver.current = null;
      final controller = controllerFor();
      addTearDown(controller.dispose);

      await controller.startRecording();

      expect(controller.state.errorCode, 'missingConfig');
      expect(
        controller.state.failureAction,
        VoiceInputFailureAction.openSettings,
      );
      expect(recorder.permissionCalls, 0);
    },
  );

  test(
    'first upload requires receiver consent and decline sends nothing',
    () async {
      final session = _session();
      resolver.current = session;
      final controller = controllerFor();
      addTearDown(controller.dispose);

      await controller.startRecording();
      await controller.finishRecording(delivery: VoiceInputDelivery.text);

      expect(controller.state.status, VoiceInputStatus.awaitingConsent);
      expect(controller.state.needsRecipientConsent, isTrue);
      expect(session.fakeEngine.networkCalls, 0);

      await controller.declineRecipient();

      expect(controller.state.status, VoiceInputStatus.idle);
      expect(controller.state.result, isNull);
      expect(session.fakeEngine.networkCalls, 0);
    },
  );

  test('confirming receiver uploads exactly once', () async {
    final session = _session();
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);
    await controller.confirmRecipient();

    expect(controller.state.result?.transcript, 'Hello from voice');
    expect(session.fakeEngine.networkCalls, 1);
    expect(await consentStore.hasConsent(session.endpoint), isTrue);
  });

  test('switching while recording does not redirect upload', () async {
    final a = _session(id: 'a');
    final b = _session(id: 'b');
    grantRecipient(a);
    grantRecipient(b);
    resolver.current = a;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    resolver.current = b;
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(a.fakeEngine.networkCalls, 1);
    expect(b.fakeEngine.networkCalls, 0);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);
    expect(b.fakeEngine.networkCalls, 1);
  });

  test('clearing key before upload stops network', () async {
    final session = _session(requireKey: true);
    grantRecipient(session);
    session.fakeEngine.currentKey = null;
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(session.fakeEngine.networkCalls, 0);
    expect(controller.state.errorCode, 'asr_configuration');
    expect(
      controller.state.failureAction,
      VoiceInputFailureAction.openSettings,
    );
  });

  test('key rotation while recording is read at upload time', () async {
    final session = _session();
    grantRecipient(session);
    session.fakeEngine.currentKey = 'old-key';
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    session.fakeEngine.currentKey = 'rotated-key';
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(session.fakeEngine.keys.single, 'rotated-key');
  });

  test('retry upload reuses original bytes, session and language', () async {
    final a = _session(id: 'a');
    final b = _session(id: 'b');
    grantRecipient(a);
    grantRecipient(b);
    a.fakeEngine.responses.add(
      const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'Fish Audio 语音识别',
        kind: CloudFailureKind.network,
      ),
    );
    resolver.current = a;
    final controller = controllerFor(languageCode: 'en-US');
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.failureAction, VoiceInputFailureAction.retryUpload);
    expect(controller.state.errorMessage, contains('网络'));
    resolver.current = b;

    await controller.retryUpload();

    expect(a.fakeEngine.networkCalls, 2);
    expect(b.fakeEngine.networkCalls, 0);
    expect(a.fakeEngine.audios[0], a.fakeEngine.audios[1]);
    expect(a.fakeEngine.languages, ['en-US', 'en-US']);
    expect(controller.state.result?.transcript, 'Hello from voice');
  });

  test('Fish consent shows receiver endpoint and is shared by model', () async {
    final firstModel = _fishSession(model: FishAsrModel.transcribe2Pro);
    final secondModel = _fishSession(model: FishAsrModel.transcribe1Pro);
    resolver.current = firstModel;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.needsRecipientConsent, isTrue);
    expect(controller.state.recipientProvider, 'Fish Audio 语音识别');
    expect(controller.state.recipientAddress, contains('/v1/asr'));
    await controller.confirmRecipient();
    expect(firstModel.fakeEngine.networkCalls, 1);

    resolver.current = secondModel;
    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.needsRecipientConsent, isFalse);
    expect(secondModel.fakeEngine.networkCalls, 1);
  });

  test('non-retryable ASR failures choose the right next action', () async {
    final unauthorized = _session();
    grantRecipient(unauthorized);
    unauthorized.fakeEngine.responses.add(
      const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'ASR',
        kind: CloudFailureKind.unauthorized,
      ),
    );
    resolver.current = unauthorized;
    final authController = controllerFor();
    addTearDown(authController.dispose);

    await authController.startRecording();
    await authController.finishRecording(delivery: VoiceInputDelivery.text);
    expect(
      authController.state.failureAction,
      VoiceInputFailureAction.openSettings,
    );

    final invalidAudio = _session(id: 'invalid');
    grantRecipient(invalidAudio);
    invalidAudio.fakeEngine.responses.add(
      const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'ASR',
        kind: CloudFailureKind.invalidResponse,
      ),
    );
    resolver.current = invalidAudio;
    final invalidController = controllerFor();
    addTearDown(invalidController.dispose);

    await invalidController.startRecording();
    await invalidController.finishRecording(delivery: VoiceInputDelivery.text);
    expect(
      invalidController.state.failureAction,
      VoiceInputFailureAction.recordAgain,
    );
  });

  test('starting a new recording discards retained retry audio', () async {
    final session = _session();
    grantRecipient(session);
    session.fakeEngine.responses.add(
      const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'ASR',
        kind: CloudFailureKind.server,
      ),
    );
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);
    expect(controller.state.failureAction, VoiceInputFailureAction.retryUpload);

    await controller.startRecording();
    await controller.retryUpload();

    expect(session.fakeEngine.networkCalls, 1);
    await controller.cancelRecording();
  });

  test('discarding a retry error clears retained audio', () async {
    final session = _session();
    grantRecipient(session);
    session.fakeEngine.responses.add(
      const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'ASR',
        kind: CloudFailureKind.network,
      ),
    );
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);
    expect(controller.state.failureAction, VoiceInputFailureAction.retryUpload);

    controller.discardRetry();
    await controller.retryUpload();

    expect(controller.state.errorMessage, isNull);
    expect(controller.state.failureAction, isNull);
    expect(session.fakeEngine.networkCalls, 1);
  });

  test(
    'cancel during transcription cancels token without emitting result',
    () async {
      final session = _session();
      grantRecipient(session);
      session.fakeEngine.pending = Completer<String>();
      resolver.current = session;
      final controller = controllerFor();
      addTearDown(controller.dispose);

      await controller.startRecording();
      final finish = controller.finishRecording(
        delivery: VoiceInputDelivery.text,
      );
      await waitUntil(
        () =>
            session.fakeEngine.networkCalls == 1 &&
            controller.state.status == VoiceInputStatus.transcribing,
      );

      await controller.cancelRecording();
      await finish;

      expect(session.fakeEngine.cancelObserved, isTrue);
      expect(controller.state.result, isNull);
      expect(controller.state.errorMessage, isNull);
    },
  );

  test('cancelled upload does not block a new recording upload', () async {
    final oldSession = _session(id: 'old');
    final newSession = _session(id: 'new');
    grantRecipient(oldSession);
    grantRecipient(newSession);
    oldSession.fakeEngine.pending = Completer<String>();
    oldSession.fakeEngine.completeOnCancel = false;
    resolver.current = oldSession;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    final oldFinish = controller.finishRecording(
      delivery: VoiceInputDelivery.text,
    );
    await waitUntil(
      () =>
          oldSession.fakeEngine.networkCalls == 1 &&
          controller.state.status == VoiceInputStatus.transcribing,
    );
    await controller.cancelRecording();

    resolver.current = newSession;
    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.result?.transcript, 'Hello from voice');
    expect(newSession.fakeEngine.networkCalls, 1);

    oldSession.fakeEngine.pending!.complete('late old result');
    await oldFinish;
    expect(controller.state.result?.transcript, 'Hello from voice');
  });

  test('ASR diagnostics record safe success metadata', () async {
    final traces = <_FakeTraceHandle>[];
    final session = _fishSession();
    grantRecipient(session);
    resolver.current = session;
    final controller = controllerFor(
      languageCode: 'en-US',
      onTrace: (name, context) {
        final trace = _FakeTraceHandle(name, context);
        traces.add(trace);
        return trace;
      },
    );
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    final trace = traces.single;
    expect(trace.name, 'asrTranscribe');
    expect(trace.startedContext, {
      'asrProvider': 'fish_asr',
      'asrModel': 'transcribe-2-pro',
    });
    expect(trace.finishedContext?['failureKind'], 'none');
    expect(trace.cancelled, isFalse);
    expect(
      trace.finishedContext?.keys,
      isNot(containsAll(['audio', 'transcript', 'apiKey', 'requestId'])),
    );
  });

  test('ASR diagnostics record failure kind and status only', () async {
    final traces = <_FakeTraceHandle>[];
    final session = _fishSession();
    grantRecipient(session);
    session.fakeEngine.responses.add(
      const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'Fish Audio 语音识别',
        kind: CloudFailureKind.server,
        statusCode: 503,
        safeMessage: 'private provider message',
      ),
    );
    resolver.current = session;
    final controller = controllerFor(
      onTrace: (name, context) {
        final trace = _FakeTraceHandle(name, context);
        traces.add(trace);
        return trace;
      },
    );
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    final trace = traces.single;
    expect(trace.finishedContext?['failureKind'], 'server');
    expect(trace.finishedContext?['httpStatus'], 503);
    expect(trace.finishedContext, isNot(contains('providerMessage')));
    expect(trace.cancelled, isFalse);
  });

  test('maximum duration and release dispatch once', () async {
    final session = _session();
    grantRecipient(session);
    resolver.current = session;
    final controller = controllerFor(
      maximumDuration: const Duration(milliseconds: 120),
      tickInterval: const Duration(milliseconds: 20),
    );
    addTearDown(controller.dispose);

    await controller.startRecording();
    await waitUntil(() => controller.state.maximumReached);
    await Future.wait([
      controller.finishRecording(delivery: VoiceInputDelivery.text),
      controller.finishRecording(delivery: VoiceInputDelivery.text),
    ]);

    expect(controller.state.resultSerial, 1);
    expect(session.fakeEngine.networkCalls, 1);
    expect(recorder.stopCalls, 1);
  });

  test('cancel while recording sends nothing', () async {
    final session = _session();
    grantRecipient(session);
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await controller.cancelRecording();
    await controller.finishRecording(delivery: VoiceInputDelivery.text);

    expect(controller.state.result, isNull);
    expect(session.fakeEngine.networkCalls, 0);
    expect(recorder.cancelCalls, 1);
  });

  test('repeated finish calls emit one result', () async {
    final session = _session();
    grantRecipient(session);
    resolver.current = session;
    final controller = controllerFor();
    addTearDown(controller.dispose);

    await controller.startRecording();
    await Future.wait([
      controller.finishRecording(delivery: VoiceInputDelivery.voice),
      controller.finishRecording(delivery: VoiceInputDelivery.voice),
    ]);
    await controller.finishRecording(delivery: VoiceInputDelivery.voice);

    expect(controller.state.resultSerial, 1);
    expect(session.fakeEngine.networkCalls, 1);
    expect(recorder.stopCalls, 1);
  });
}

_TestVoiceAsrSession _session({String id = 'a', bool requireKey = false}) {
  final config = CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.asr,
      id: 'asr-$id',
    ),
    adapterType: CloudAdapterType.openAiTranscription,
    displayName: 'MiMo ASR ${id.toUpperCase()}',
    endpoint: CloudEndpoint(
      baseUrl: 'https://voice-$id.example.com/v1',
      path: 'audio/transcriptions',
    ),
    modelName: 'whisper-$id',
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
  );
  final engine = _FakeCloudAsrEngine(requireKey: requireKey);
  return _TestVoiceAsrSession(
    snapshot: CloudEngineSnapshot.fromConfig(config),
    engine: engine,
    fakeEngine: engine,
  );
}

_TestVoiceAsrSession _fishSession({
  FishAsrModel model = FishAsrModel.transcribe2Pro,
}) {
  final config = CloudBuiltInConfigs.fishAsr(SpaceId.guest(), model: model);
  final engine = _FakeCloudAsrEngine(requireKey: false);
  return _TestVoiceAsrSession(
    snapshot: CloudEngineSnapshot.fromConfig(config),
    engine: engine,
    fakeEngine: engine,
  );
}

class _FakeSessionResolver implements VoiceAsrSessionResolver {
  VoiceAsrSession? current;
  int calls = 0;

  @override
  Future<VoiceAsrSession?> resolve() async {
    calls++;
    return current;
  }
}

class _FakeCloudAsrEngine implements AsrEngine {
  _FakeCloudAsrEngine({required this.requireKey});

  final bool requireKey;
  String? currentKey = 'key';
  int networkCalls = 0;
  final List<String> keys = [];
  final List<String> languages = [];
  final List<Uint8List> audios = [];
  final List<Object> responses = [];
  Completer<String>? pending;
  bool completeOnCancel = true;
  bool cancelObserved = false;
  String result = 'Hello from voice';

  @override
  Future<String> transcribe({
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    if (requireKey && (currentKey == null || currentKey!.isEmpty)) {
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'ASR',
        kind: CloudFailureKind.configuration,
        safeMessage: '请填写凭证',
      );
    }
    keys.add(currentKey ?? '');
    languages.add(language ?? 'auto');
    audios.add(Uint8List.fromList(audio));
    networkCalls++;
    final pending = this.pending;
    if (pending != null) {
      cancelToken?.whenCancel.then((_) {
        cancelObserved = true;
        if (completeOnCancel && !pending.isCompleted) {
          pending.completeError(
            const CloudEngineException(
              modality: AiModality.asr,
              providerLabel: 'ASR',
              kind: CloudFailureKind.cancelled,
            ),
          );
        }
      });
      return pending.future;
    }
    if (responses.isNotEmpty) {
      final response = responses.removeAt(0);
      if (response is CloudEngineException) {
        throw response;
      }
      if (response is String) {
        return response;
      }
      throw StateError('unsupported fake ASR response');
    }
    return result;
  }
}

class _TestVoiceAsrSession extends VoiceAsrSession {
  _TestVoiceAsrSession({
    required super.snapshot,
    required super.engine,
    required this.fakeEngine,
  });

  final _FakeCloudAsrEngine fakeEngine;
}

class _FakeTraceHandle implements PerformanceTraceHandle {
  _FakeTraceHandle(this.name, this.startedContext);

  final String name;
  final Map<String, Object?> startedContext;
  Map<String, Object?>? finishedContext;
  bool cancelled = false;

  @override
  void finish({Map<String, Object?> context = const {}}) {
    finishedContext = context;
  }

  @override
  void cancel({Map<String, Object?> context = const {}}) {
    cancelled = true;
    finishedContext = context;
  }
}
