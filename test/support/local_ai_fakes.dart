import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_registry.dart';
import 'package:first_sentence_mobile/features/local_ai/application/asr_recipient_consent_store.dart';
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_input_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/tts_gateway.dart'
    as gateway;
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_asr_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_recorder.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import 'fakes.dart';

class MemorySecureValueStore implements SecureValueStore {
  MemorySecureValueStore([Map<String, String>? initialValues])
    : values = {...?initialValues};

  final Map<String, String> values;
  bool failReads = false;
  bool failWrites = false;
  bool failDeletes = false;
  String failureMessage = 'secure storage unavailable';

  @override
  Future<String?> read(String key) async {
    if (failReads) {
      throw StateError(failureMessage);
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) {
      throw StateError('$failureMessage: $value');
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDeletes) {
      throw StateError(failureMessage);
    }
    values.remove(key);
  }
}

class RecordingAdapter extends FakeAdapter {
  RecordingAdapter(super.handler);

  RequestOptions get lastOptions => requests.last;

  Map<String, dynamic> get lastJsonBody {
    final data = lastOptions.data;
    if (data is Map<String, dynamic>) {
      return data;
    }
    if (data is Map) {
      return data.map((key, value) => MapEntry('$key', value));
    }
    throw StateError('last request body is not a JSON object');
  }
}

class FakeTtsSynthesizer implements MimoTtsSynthesizer {
  FakeTtsSynthesizer(this.responses);

  final List<Object> responses;
  int calls = 0;
  int active = 0;
  int peak = 0;
  final List<String> texts = [];
  final List<VoiceSnapshot> voices = [];
  final List<String?> cloneSamples = [];
  final List<CancelToken?> cancelTokens = [];

  @override
  Future<Uint8List> synthesize({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final index = calls;
    calls++;
    texts.add(text);
    voices.add(voice);
    cloneSamples.add(cloneSampleBase64);
    cancelTokens.add(cancelToken);
    active++;
    if (active > peak) {
      peak = active;
    }
    try {
      if (index >= responses.length) {
        throw StateError('no fake TTS response at index $index');
      }
      final response = responses[index];
      if (response is Uint8List) {
        return response;
      }
      if (response is Future<Uint8List>) {
        return await response;
      }
      if (response is Exception) {
        throw response;
      }
      throw StateError(
        'unsupported fake TTS response: ${response.runtimeType}',
      );
    } finally {
      active--;
    }
  }
}

class FakeGatewayTtsSynthesizer implements gateway.TtsSynthesizer {
  FakeGatewayTtsSynthesizer(this.responses);

  final List<Object> responses;
  int calls = 0;
  int active = 0;
  int peak = 0;
  final List<TtsExecutionContext> contexts = [];
  final List<String> texts = [];
  final List<VoiceSnapshot> voices = [];
  final List<String?> cloneSamples = [];
  final List<CancelToken?> cancelTokens = [];

  @override
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final index = calls;
    calls++;
    contexts.add(context);
    texts.add(text);
    voices.add(voice);
    cloneSamples.add(cloneSampleBase64);
    cancelTokens.add(cancelToken);
    active++;
    if (active > peak) {
      peak = active;
    }
    try {
      if (index >= responses.length) {
        throw StateError('no fake TTS response at index $index');
      }
      final response = responses[index];
      if (response is Uint8List) {
        return response;
      }
      if (response is Future<Uint8List>) {
        return await response;
      }
      if (response is Exception) {
        throw response;
      }
      throw StateError(
        'unsupported fake TTS response: ${response.runtimeType}',
      );
    } finally {
      active--;
    }
  }
}

class RecordingAudioOutput implements AudioOutput {
  RecordingAudioOutput({this.gateFirst = false, Set<String>? failingPaths})
    : failingPaths = failingPaths ?? const {};

  final bool gateFirst;
  final Set<String> failingPaths;
  final List<String> paths = [];
  final List<double> speeds = [];
  final Completer<void> firstStarted = Completer<void>();
  final Completer<void> _firstReleased = Completer<void>();
  int pauseCount = 0;
  int resumeCount = 0;
  int stopCount = 0;

  @override
  Future<void> playFile(String path, {required double speed}) async {
    paths.add(path);
    speeds.add(speed);
    if (gateFirst && paths.length == 1) {
      if (!firstStarted.isCompleted) {
        firstStarted.complete();
      }
      await _firstReleased.future;
    }
    if (failingPaths.contains(path)) {
      throw StateError('fake playback failure for $path');
    }
  }

  @override
  Future<void> pause() async {
    pauseCount++;
  }

  @override
  Future<void> resume() async {
    resumeCount++;
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  void releaseFirst() {
    if (!_firstReleased.isCompleted) {
      _firstReleased.complete();
    }
  }
}

/// Vendor-neutral stand-in for [LlmClient]. Records the request it was handed
/// so tests can assert that the text layer sends a space plus [LlmMessage]s and
/// never a MiMo credential.
class ControllableLlmClient implements LlmClient {
  int calls = 0;
  SpaceId? lastSpace;
  List<LlmMessage> lastMessages = const [];
  CancelToken? lastCancelToken;

  Completer<String>? _completer;

  bool get hasPendingReply => _completer != null;

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) {
    calls++;
    lastSpace = space;
    lastMessages = messages;
    lastCancelToken = cancelToken;
    final completer = Completer<String>();
    _completer = completer;
    return completer.future;
  }

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    try {
      yield await completeReply(
        space: space,
        messages: messages,
        cancelToken: cancelToken,
      );
    } catch (error) {
      _completer = null;
      rethrow;
    }
  }

  void complete(String reply) {
    if (_completer == null) {
      return;
    }
    _completer?.complete(reply);
    _completer = null;
  }

  void emitError(Object error, [StackTrace? stackTrace]) {
    _completer?.completeError(error, stackTrace);
    _completer = null;
  }

  Future<void> close() async {}
}

/// Fails every call with a fixed [LlmException], used for configuration and
/// provider failure paths.
class ThrowingLlmClient implements LlmClient {
  ThrowingLlmClient(this.failure);

  final LlmException failure;
  int calls = 0;
  SpaceId? lastSpace;
  List<LlmMessage> lastMessages = const [];

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    calls++;
    lastSpace = space;
    lastMessages = messages;
    throw failure;
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    calls++;
    lastSpace = space;
    lastMessages = messages;
    throw failure;
  }
}

/// Replays one scripted reply and records the request it received.
class RecordingLlmClient implements LlmClient {
  RecordingLlmClient(this.reply);

  final String reply;
  int calls = 0;
  SpaceId? lastSpace;
  List<LlmMessage> lastMessages = const [];
  CancelToken? lastCancelToken;

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    calls++;
    lastSpace = space;
    lastMessages = messages;
    lastCancelToken = cancelToken;
    yield reply;
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    calls++;
    lastSpace = space;
    lastMessages = messages;
    lastCancelToken = cancelToken;
    return reply;
  }
}

class FakeVoiceRecorder implements VoiceRecorder {
  bool permissionGranted = true;
  bool startFails = false;
  int permissionCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;
  int disposeCalls = 0;
  RecordedVoice? capture = RecordedVoice(
    bytes: Uint8List.fromList(List<int>.filled(4096, 1)),
    mimeType: 'audio/wav',
  );

  @override
  Future<bool> hasPermission() async {
    permissionCalls++;
    return permissionGranted;
  }

  @override
  Future<void> start() async {
    startCalls++;
    if (startFails) {
      throw StateError('microphone unavailable');
    }
  }

  @override
  Future<RecordedVoice?> stop() async {
    stopCalls++;
    return capture;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }
}

class FakeSpeechTranscriber implements SpeechTranscriber {
  FakeSpeechTranscriber({this.result = 'Hello from voice', this.error});

  String result;
  Object? error;
  int calls = 0;
  String? apiKey;
  Uint8List? audio;
  String? mimeType;
  String? language;
  CancelToken? cancelToken;

  @override
  Future<String> transcribe({
    required String apiKey,
    required Uint8List audio,
    required String mimeType,
    String language = 'auto',
    CancelToken? cancelToken,
  }) async {
    calls++;
    this.apiKey = apiKey;
    this.audio = audio;
    this.mimeType = mimeType;
    this.language = language;
    this.cancelToken = cancelToken;
    if (error case final error?) {
      throw error;
    }
    return result;
  }
}

VoiceAsrSessionResolver legacyVoiceAsrResolver({
  required SpaceId space,
  required MimoKeyStore keyStore,
  required SpeechTranscriber transcriber,
}) {
  return _LegacyVoiceAsrResolver(
    space: space,
    keyStore: keyStore,
    transcriber: transcriber,
  );
}

AsrRecipientConsentStore consentedLegacyVoiceConsentStore({SpaceId? space}) {
  final target = space ?? SpaceId.guest();
  final backend = MemorySecureValueStore();
  final endpoint = CloudBuiltInConfigs.mimoAsr(target).endpoint.uri;
  backend.values[AsrRecipientConsentStore.storageKey(endpoint)] = 'true';
  return AsrRecipientConsentStore(backend);
}

class _LegacyVoiceAsrResolver implements VoiceAsrSessionResolver {
  const _LegacyVoiceAsrResolver({
    required this.space,
    required this.keyStore,
    required this.transcriber,
  });

  final SpaceId space;
  final MimoKeyStore keyStore;
  final SpeechTranscriber transcriber;

  @override
  Future<VoiceAsrSession?> resolve() async {
    final config = CloudBuiltInConfigs.mimoAsr(space);
    final snapshot = CloudEngineSnapshot.fromConfig(config);
    return VoiceAsrSession(
      snapshot: snapshot,
      engine: _LegacyVoiceAsrEngine(
        space: space,
        keyStore: keyStore,
        transcriber: transcriber,
      ),
    );
  }
}

class _LegacyVoiceAsrEngine implements AsrEngine {
  const _LegacyVoiceAsrEngine({
    required this.space,
    required this.keyStore,
    required this.transcriber,
  });

  final SpaceId space;
  final MimoKeyStore keyStore;
  final SpeechTranscriber transcriber;

  @override
  Future<String> transcribe({
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    final key = await keyStore.read(space);
    if (key == null || key.trim().isEmpty) {
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: 'MiMo ASR',
        kind: CloudFailureKind.configuration,
        safeMessage: '请先配置语音识别凭证',
      );
    }
    return transcriber.transcribe(
      apiKey: key,
      audio: audio,
      mimeType: mimeType,
      language: language ?? 'auto',
      cancelToken: cancelToken,
    );
  }
}
