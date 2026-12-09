import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_registry.dart';
import 'package:first_sentence_mobile/features/local_ai/application/asr_recipient_consent_store.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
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
    networkCalls++;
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
