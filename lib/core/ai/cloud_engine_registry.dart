import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../features/local_ai/data/anthropic_messages_adapter.dart';
import '../../features/local_ai/data/fish_asr_client.dart';
import '../../features/local_ai/data/fish_tts_client.dart';
import '../../features/local_ai/data/llm_client.dart';
import '../../features/local_ai/data/llm_protocol_adapter.dart';
import '../../features/local_ai/data/mimo_asr_client.dart';
import '../../features/local_ai/data/mimo_tts_client.dart';
import '../../features/local_ai/data/openai_chat_completions_adapter.dart';
import '../../features/local_ai/data/openai_responses_adapter.dart';
import '../../features/local_ai/data/openai_transcription_client.dart';
import '../../features/local_ai/data/structured_llm_completion_runner.dart';
import '../../features/local_ai/data/think_tag_filter.dart';
import '../../features/local_ai/domain/llm_provider_models.dart';
import '../../features/local_ai/domain/fish_asr_model.dart';
import '../../features/local_ai/domain/local_ai_models.dart';
import '../../features/local_ai/domain/mimo_exception.dart';
import '../../features/local_ai/domain/space_id.dart';
import '../../features/local_ai/domain/structured_llm_models.dart';
import '../../features/local_ai/domain/tts_exception.dart';
import '../../features/local_ai/domain/tts_provider.dart';
import 'cloud_credential_store.dart';
import 'cloud_engine_config.dart';
import 'cloud_engine_exception.dart';

abstract interface class AsrEngine {
  Future<String> transcribe({
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  });
}

abstract interface class LlmEngine implements LlmClient, StructuredLlmClient {}

abstract interface class TtsEngine {
  Future<Uint8List> synthesize({
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  });
}

/// Provider-specific request inputs shared by voice adapters.
class CloudVoiceRequestContext {
  const CloudVoiceRequestContext({
    required this.snapshot,
    required this.dio,
    required this.resolveKey,
  });

  final CloudEngineSnapshot snapshot;
  final Dio dio;
  final Future<String?> Function() resolveKey;

  Future<String?> readKey() async {
    try {
      return await resolveKey();
    } catch (_) {
      throw configurationError;
    }
  }

  Map<String, String> buildHeaders(String? apiKey) {
    try {
      return snapshot.auth.buildHeaders(apiKey);
    } on FormatException {
      throw configurationError;
    }
  }

  CloudEngineException get configurationError => CloudEngineException(
    modality: snapshot.modality,
    providerLabel: snapshot.displayName,
    kind: CloudFailureKind.configuration,
  );
}

/// Add one implementation and register it to support another ASR vendor.
abstract interface class CloudAsrAdapter {
  Future<String> transcribe({
    required CloudVoiceRequestContext context,
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  });
}

/// Add one implementation and register it to support another TTS vendor.
abstract interface class CloudTtsAdapter {
  Future<Uint8List> synthesize({
    required CloudVoiceRequestContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  });
}

class CloudEngineRegistry {
  CloudEngineRegistry({
    required this.credentials,
    Map<LlmProtocol, LlmProtocolAdapter>? llmAdapters,
    Map<CloudAdapterType, CloudAsrAdapter>? asrAdapters,
    Map<CloudAdapterType, CloudTtsAdapter>? ttsAdapters,
    Dio? llmDio,
    Dio? asrDio,
    Dio? ttsDio,
  }) : _asrDio = asrDio ?? _defaultDio(),
       _ttsDio = ttsDio ?? _defaultDio(),
       _asrAdapters = Map.unmodifiable(<CloudAdapterType, CloudAsrAdapter>{
         CloudAdapterType.mimoAsr: const _MimoAsrAdapter(),
         CloudAdapterType.fishAsr: const _FishAsrAdapter(),
         CloudAdapterType.openAiTranscription:
             const _OpenAiTranscriptionAdapter(),
         ...?asrAdapters,
       }),
       _ttsAdapters = Map.unmodifiable(<CloudAdapterType, CloudTtsAdapter>{
         CloudAdapterType.mimoTts: const _MimoTtsAdapter(),
         CloudAdapterType.fishTts: const _FishTtsAdapter(),
         ...?ttsAdapters,
       }),
       _llmAdapters = Map.unmodifiable(
         llmAdapters ??
             <LlmProtocol, LlmProtocolAdapter>{
               LlmProtocol.openAiChatCompletions: OpenAiChatCompletionsAdapter(
                 llmDio ?? _defaultDio(),
               ),
               LlmProtocol.anthropicMessages: AnthropicMessagesAdapter(
                 llmDio ?? _defaultDio(),
               ),
               LlmProtocol.openAiResponses: OpenAiResponsesAdapter(
                 llmDio ?? _defaultDio(),
               ),
             },
       );

  final CloudCredentialStore credentials;
  final Dio _asrDio;
  final Dio _ttsDio;
  final Map<CloudAdapterType, CloudAsrAdapter> _asrAdapters;
  final Map<CloudAdapterType, CloudTtsAdapter> _ttsAdapters;
  final Map<LlmProtocol, LlmProtocolAdapter> _llmAdapters;

  AsrEngine asr(CloudEngineSnapshot snapshot) {
    return _PinnedAsrEngine(
      snapshot: snapshot,
      credentials: credentials,
      dio: _asrDio,
      adapters: _asrAdapters,
    );
  }

  LlmEngine llm(CloudEngineSnapshot snapshot) {
    return _PinnedLlmEngine(
      snapshot: snapshot,
      credentials: credentials,
      adapters: _llmAdapters,
    );
  }

  TtsEngine tts(CloudEngineSnapshot snapshot) {
    return _PinnedTtsEngine(
      snapshot: snapshot,
      dio: _ttsDio,
      resolveKey: () => credentials.readFor(snapshot),
      adapters: _ttsAdapters,
    );
  }

  /// A draft audition never falls back to a saved credential. The caller must
  /// provide the key for this one request or use an explicitly unauthenticated
  /// adapter.
  TtsEngine ttsForDraft(CloudEngineSnapshot snapshot, {String? suppliedKey}) {
    return _PinnedTtsEngine(
      snapshot: snapshot,
      dio: _ttsDio,
      resolveKey: () async => suppliedKey,
      adapters: _ttsAdapters,
    );
  }

  static Dio _defaultDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 2),
      followRedirects: false,
    ),
  );
}

class _MimoAsrAdapter implements CloudAsrAdapter {
  const _MimoAsrAdapter();

  @override
  Future<String> transcribe({
    required CloudVoiceRequestContext context,
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    final key = await context.readKey();
    return MimoAsrClient(
      context.dio,
      endpoint: context.snapshot.endpoint.uri,
      modelId: context.snapshot.modelName,
      headers: context.buildHeaders,
    ).transcribe(
      apiKey: key ?? '',
      audio: audio,
      mimeType: mimeType,
      language: language ?? 'auto',
      cancelToken: cancelToken,
    );
  }
}

class _OpenAiTranscriptionAdapter implements CloudAsrAdapter {
  const _OpenAiTranscriptionAdapter();

  @override
  Future<String> transcribe({
    required CloudVoiceRequestContext context,
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    return OpenAiTranscriptionClient(
      context.dio,
      endpoint: context.snapshot.endpoint,
      model: context.snapshot.modelName,
      auth: context.snapshot.auth,
    ).transcribe(
      apiKey: await context.readKey(),
      audio: audio,
      mimeType: mimeType,
      language: language ?? 'auto',
      cancelToken: cancelToken,
    );
  }
}

class _FishAsrAdapter implements CloudAsrAdapter {
  const _FishAsrAdapter();

  @override
  Future<String> transcribe({
    required CloudVoiceRequestContext context,
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    final model = FishAsrModel.tryParse(context.snapshot.modelName);
    if (model == null) {
      throw context.configurationError;
    }
    final key = await context.readKey();
    return FishAsrClient(
      context.dio,
      endpoint: context.snapshot.endpoint,
      auth: context.snapshot.auth,
    ).transcribe(
      apiKey: key,
      audio: audio,
      mimeType: mimeType,
      model: model,
      language: language,
      cancelToken: cancelToken,
    );
  }
}

class _MimoTtsAdapter implements CloudTtsAdapter {
  const _MimoTtsAdapter();

  @override
  Future<Uint8List> synthesize({
    required CloudVoiceRequestContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final key = await context.readKey();
    return MimoTtsClient(
      context.dio,
      endpoint: context.snapshot.endpoint.uri,
      headers: context.buildHeaders,
      modelName: context.snapshot.modelName,
    ).synthesize(
      apiKey: key ?? '',
      voice: voice,
      text: text,
      cloneSampleBase64: cloneSampleBase64,
      cancelToken: cancelToken,
    );
  }
}

class _FishTtsAdapter implements CloudTtsAdapter {
  const _FishTtsAdapter();

  @override
  Future<Uint8List> synthesize({
    required CloudVoiceRequestContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final key = await context.readKey();
    return FishTtsClient(
      context.dio,
      endpoint: context.snapshot.endpoint.uri,
      headers: context.buildHeaders,
    ).synthesize(
      apiKey: key ?? '',
      model:
          FishTtsModel.tryParse(context.snapshot.modelName) ??
          FishTtsModel.s3Pro,
      referenceId: voice.presetVoiceId?.trim() ?? '',
      text: text,
      cancelToken: cancelToken,
    );
  }
}

class _PinnedAsrEngine implements AsrEngine {
  const _PinnedAsrEngine({
    required this.snapshot,
    required this.credentials,
    required this.dio,
    required this.adapters,
  });

  final CloudEngineSnapshot snapshot;
  final CloudCredentialStore credentials;
  final Dio dio;
  final Map<CloudAdapterType, CloudAsrAdapter> adapters;

  @override
  Future<String> transcribe({
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    _ensureSecureEndpoint(AiModality.asr);
    final adapter = adapters[snapshot.adapterType];
    if (adapter != null) {
      return _transcribeWithAdapter(
        adapter,
        audio: audio,
        mimeType: mimeType,
        language: _normalizedLanguage(language),
        cancelToken: cancelToken,
      );
    }
    final key = await _readKey();
    try {
      final normalizedLanguage = _normalizedLanguage(language);
      return await switch (snapshot.adapterType) {
        CloudAdapterType.mimoAsr =>
          MimoAsrClient(
            dio,
            endpoint: snapshot.endpoint.uri,
            modelId: snapshot.modelName,
            headers: _headers,
          ).transcribe(
            apiKey: key ?? '',
            audio: audio,
            mimeType: mimeType,
            language: normalizedLanguage,
            cancelToken: cancelToken,
          ),
        CloudAdapterType.openAiTranscription =>
          OpenAiTranscriptionClient(
            dio,
            endpoint: snapshot.endpoint,
            model: snapshot.modelName,
            auth: snapshot.auth,
          ).transcribe(
            apiKey: key,
            audio: audio,
            mimeType: mimeType,
            language: normalizedLanguage,
            cancelToken: cancelToken,
          ),
        _ => throw _configuration(),
      };
    } on CloudEngineException catch (error) {
      throw _remapAsr(error);
    } on MimoException catch (error) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: _mimoKind(error, cancelToken),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } on LlmException catch (error) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: _llmKind(error),
        statusCode: error.statusCode,
        safeMessage: error.safeMessage,
      );
    } on TtsException catch (error) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: _ttsKind(error),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } catch (_) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: cancelToken?.isCancelled ?? false
            ? CloudFailureKind.cancelled
            : CloudFailureKind.invalidResponse,
      );
    }
  }

  Future<String> _transcribeWithAdapter(
    CloudAsrAdapter adapter, {
    required Uint8List audio,
    required String mimeType,
    required String language,
    CancelToken? cancelToken,
  }) async {
    try {
      return await adapter.transcribe(
        context: CloudVoiceRequestContext(
          snapshot: snapshot,
          dio: dio,
          resolveKey: () => credentials.readFor(snapshot),
        ),
        audio: audio,
        mimeType: mimeType,
        language: language,
        cancelToken: cancelToken,
      );
    } on CloudEngineException catch (error) {
      throw _remapAsr(error);
    } on MimoException catch (error) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: _mimoKind(error, cancelToken),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } on LlmException catch (error) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: _llmKind(error),
        statusCode: error.statusCode,
        safeMessage: error.safeMessage,
      );
    } on TtsException catch (error) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: _ttsKind(error),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } catch (_) {
      throw CloudEngineException(
        modality: AiModality.asr,
        providerLabel: snapshot.displayName,
        kind: cancelToken?.isCancelled ?? false
            ? CloudFailureKind.cancelled
            : CloudFailureKind.invalidResponse,
      );
    }
  }

  Future<String?> _readKey() async {
    try {
      return await credentials.readFor(snapshot);
    } catch (_) {
      throw _configuration();
    }
  }

  Map<String, String> _headers(String apiKey) {
    try {
      return snapshot.auth.buildHeaders(apiKey);
    } on FormatException {
      throw _configuration();
    }
  }

  CloudEngineException _remapAsr(CloudEngineException error) {
    return CloudEngineException(
      modality: AiModality.asr,
      providerLabel: snapshot.displayName,
      kind: error.kind,
      statusCode: error.statusCode,
      safeMessage: error.safeMessage,
    );
  }

  void _ensureSecureEndpoint(AiModality modality) {
    if (snapshot.endpoint.uri.scheme.toLowerCase() != 'https') {
      throw CloudEngineException(
        modality: modality,
        providerLabel: snapshot.displayName,
        kind: CloudFailureKind.configuration,
        safeMessage: '语音识别与语音合成的自定义地址必须使用 HTTPS',
      );
    }
  }

  CloudEngineException _configuration() => CloudEngineException(
    modality: AiModality.asr,
    providerLabel: snapshot.displayName,
    kind: CloudFailureKind.configuration,
  );

  String _normalizedLanguage(String? language) {
    final value = language?.trim();
    return value == null || value.isEmpty ? 'auto' : value;
  }
}

class _PinnedLlmEngine implements LlmEngine {
  // ignore: prefer_initializing_formals
  _PinnedLlmEngine({
    required this.snapshot,
    required this.credentials,
    required Map<LlmProtocol, LlmProtocolAdapter> adapters,
    // ignore: prefer_initializing_formals
  }) : _adapters = adapters,
       _profile = _profileFromSnapshot(snapshot);
  final CloudEngineSnapshot snapshot;
  final CloudCredentialStore credentials;
  final Map<LlmProtocol, LlmProtocolAdapter> _adapters;
  final LlmProfile _profile;

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    final key = await _readKey(space);
    final adapter = _adapter();
    final filter = ThinkTagFilter();
    try {
      await for (final delta in adapter.stream(
        profile: _profile,
        apiKey: key,
        messages: messages,
        cancelToken: cancelToken,
      )) {
        final visible = filter.push(delta);
        if (visible.isNotEmpty) {
          yield visible;
        }
      }
      final tail = filter.flush();
      if (tail.isNotEmpty) {
        yield tail;
      }
    } on LlmException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const LlmException(LlmFailureKind.cancelled);
      }
      throw const LlmException(LlmFailureKind.invalidResponse);
    }
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    final key = await _readKey(space);
    try {
      final reply = await _adapter().complete(
        profile: _profile,
        apiKey: key,
        messages: messages,
        cancelToken: cancelToken,
      );
      final visible = ThinkTagFilter.strip(reply);
      if (visible.isEmpty) {
        throw const LlmException(LlmFailureKind.invalidResponse);
      }
      return visible;
    } on LlmException {
      rethrow;
    } catch (_) {
      throw _unexpectedLlmException(cancelToken);
    }
  }

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    final key = await _readKey(space);
    final cache = StructuredOutputModeCache()
      ..remember(schema.name, StructuredOutputMode.textJson);
    try {
      return await StructuredLlmCompletionRunner(
        profile: _profile,
        apiKey: key,
        adapter: _adapter(),
      ).run(
        messages: messages,
        schema: schema,
        cancelToken: cancelToken,
        onCall: onCall,
        modeCache: cache,
      );
    } on LlmException {
      rethrow;
    } catch (_) {
      throw _unexpectedLlmException(cancelToken);
    }
  }

  LlmProtocolAdapter _adapter() {
    final adapter = _adapters[_profile.protocol];
    if (adapter == null) {
      throw const LlmException(LlmFailureKind.configuration);
    }
    return adapter;
  }

  Future<String?> _readKey(SpaceId space) async {
    if (space != snapshot.ref.space) {
      throw const LlmException(LlmFailureKind.configuration);
    }
    try {
      return await credentials.readFor(snapshot);
    } catch (_) {
      throw const LlmException(LlmFailureKind.configuration);
    }
  }

  LlmException _unexpectedLlmException(CancelToken? cancelToken) =>
      LlmException(
        cancelToken?.isCancelled ?? false
            ? LlmFailureKind.cancelled
            : LlmFailureKind.invalidResponse,
      );
}

class _PinnedTtsEngine implements TtsEngine {
  const _PinnedTtsEngine({
    required this.snapshot,
    required this.dio,
    required this.resolveKey,
    required this.adapters,
  });

  final CloudEngineSnapshot snapshot;
  final Dio dio;
  final Future<String?> Function() resolveKey;
  final Map<CloudAdapterType, CloudTtsAdapter> adapters;

  void _ensureSecureEndpoint(AiModality modality) {
    if (snapshot.endpoint.uri.scheme.toLowerCase() != 'https') {
      throw CloudEngineException(
        modality: modality,
        providerLabel: snapshot.displayName,
        kind: CloudFailureKind.configuration,
        safeMessage: '语音识别与语音合成的自定义地址必须使用 HTTPS',
      );
    }
  }

  @override
  Future<Uint8List> synthesize({
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    _ensureSecureEndpoint(AiModality.tts);
    if (snapshot.adapterType == CloudAdapterType.mimoTts &&
        voice.sourceKind == VoiceSourceKind.clone &&
        snapshot.endpoint.normalizedKey !=
            CloudBuiltInConfigs.mimoEndpoint.normalizedKey) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: CloudFailureKind.configuration,
        safeMessage: '声音克隆样本只能发送到内置 MiMo 地址',
      );
    }
    final adapter = adapters[snapshot.adapterType];
    if (adapter != null) {
      return _synthesizeWithAdapter(
        adapter,
        voice: voice,
        text: text,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
    }
    final key = await _readKey();
    try {
      return await switch (snapshot.adapterType) {
        CloudAdapterType.mimoTts =>
          MimoTtsClient(
            dio,
            endpoint: snapshot.endpoint.uri,
            headers: _headers,
            modelName: snapshot.modelName,
          ).synthesize(
            apiKey: key ?? '',
            voice: voice,
            text: text,
            cloneSampleBase64: cloneSampleBase64,
            cancelToken: cancelToken,
          ),
        CloudAdapterType.fishTts =>
          FishTtsClient(
            dio,
            endpoint: snapshot.endpoint.uri,
            headers: _headers,
          ).synthesize(
            apiKey: key ?? '',
            model:
                FishTtsModel.tryParse(snapshot.modelName) ?? FishTtsModel.s3Pro,
            referenceId: voice.presetVoiceId?.trim() ?? '',
            text: text,
            cancelToken: cancelToken,
          ),
        _ => throw CloudEngineException(
          modality: AiModality.tts,
          providerLabel: snapshot.displayName,
          kind: CloudFailureKind.configuration,
        ),
      };
    } on CloudEngineException catch (error) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: error.kind,
        statusCode: error.statusCode,
        safeMessage: error.safeMessage,
      );
    } on MimoException catch (error) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: _mimoKind(error, cancelToken),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } on TtsException catch (error) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: _ttsKind(error),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } catch (_) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: cancelToken?.isCancelled ?? false
            ? CloudFailureKind.cancelled
            : CloudFailureKind.invalidResponse,
      );
    }
  }

  Future<Uint8List> _synthesizeWithAdapter(
    CloudTtsAdapter adapter, {
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    try {
      return await adapter.synthesize(
        context: CloudVoiceRequestContext(
          snapshot: snapshot,
          dio: dio,
          resolveKey: resolveKey,
        ),
        voice: voice,
        text: text,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
    } on CloudEngineException catch (error) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: error.kind,
        statusCode: error.statusCode,
        safeMessage: error.safeMessage,
      );
    } on MimoException catch (error) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: _mimoKind(error, cancelToken),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } on TtsException catch (error) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: _ttsKind(error),
        statusCode: error.statusCode,
        safeMessage: error.message,
      );
    } catch (_) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: cancelToken?.isCancelled ?? false
            ? CloudFailureKind.cancelled
            : CloudFailureKind.invalidResponse,
      );
    }
  }

  Future<String?> _readKey() async {
    try {
      return await resolveKey();
    } catch (_) {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: CloudFailureKind.configuration,
      );
    }
  }

  Map<String, String> _headers(String apiKey) {
    try {
      return snapshot.auth.buildHeaders(apiKey);
    } on FormatException {
      throw CloudEngineException(
        modality: AiModality.tts,
        providerLabel: snapshot.displayName,
        kind: CloudFailureKind.configuration,
      );
    }
  }
}

LlmProfile _profileFromSnapshot(CloudEngineSnapshot snapshot) {
  final extraHeaders = _stringMap(snapshot.extraParams['extraHeaders']);
  final extraQuery = _stringMap(snapshot.extraParams['extraQuery']);
  final anthropicVersion = snapshot.extraParams['anthropicVersion'];
  final maxOutputTokens = snapshot.extraParams['maxOutputTokens'];
  return LlmProfile(
    id: snapshot.ref.id,
    spaceId: snapshot.ref.space,
    displayName: snapshot.displayName,
    protocol: switch (snapshot.adapterType) {
      CloudAdapterType.anthropicMessages => LlmProtocol.anthropicMessages,
      CloudAdapterType.openAiResponses => LlmProtocol.openAiResponses,
      _ => LlmProtocol.openAiChatCompletions,
    },
    baseUrl: snapshot.endpoint.baseUrl,
    endpointPath: snapshot.endpoint.path,
    modelId: snapshot.modelName,
    authHeaderName: snapshot.auth.headerName,
    authValueTemplate: snapshot.auth.valueTemplate,
    anthropicVersion: anthropicVersion is String ? anthropicVersion : null,
    maxOutputTokens: maxOutputTokens is int && maxOutputTokens > 0
        ? maxOutputTokens
        : defaultMaxOutputTokens,
    extraHeaders: extraHeaders,
    extraQuery: extraQuery,
    createdAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
}

Map<String, String> _stringMap(Object? value) {
  if (value is! Map) {
    return const <String, String>{};
  }
  return <String, String>{
    for (final entry in value.entries)
      if (entry.key is String && entry.value is String)
        entry.key as String: entry.value as String,
  };
}

CloudFailureKind _llmKind(LlmException error) => switch (error.kind) {
  LlmFailureKind.configuration => CloudFailureKind.configuration,
  LlmFailureKind.unauthorized => CloudFailureKind.unauthorized,
  LlmFailureKind.modelOrEndpointNotFound => CloudFailureKind.invalidResponse,
  LlmFailureKind.rateLimited => CloudFailureKind.rateLimited,
  LlmFailureKind.server => CloudFailureKind.server,
  LlmFailureKind.network => CloudFailureKind.network,
  LlmFailureKind.invalidResponse => CloudFailureKind.invalidResponse,
  LlmFailureKind.cancelled => CloudFailureKind.cancelled,
};

CloudFailureKind _mimoKind(MimoException error, CancelToken? cancelToken) {
  if (cancelToken?.isCancelled ?? false) {
    return CloudFailureKind.cancelled;
  }
  return switch (error.kind) {
    MimoFailureKind.unauthorized => CloudFailureKind.unauthorized,
    MimoFailureKind.rateLimited => CloudFailureKind.rateLimited,
    MimoFailureKind.server => CloudFailureKind.server,
    MimoFailureKind.network => CloudFailureKind.network,
    MimoFailureKind.invalidResponse => CloudFailureKind.invalidResponse,
  };
}

CloudFailureKind _ttsKind(TtsException error) => switch (error.kind) {
  TtsFailureKind.notConfigured => CloudFailureKind.configuration,
  TtsFailureKind.unauthorized => CloudFailureKind.unauthorized,
  TtsFailureKind.paymentRequired => CloudFailureKind.rateLimited,
  TtsFailureKind.rateLimited => CloudFailureKind.rateLimited,
  TtsFailureKind.server => CloudFailureKind.server,
  TtsFailureKind.network => CloudFailureKind.network,
  TtsFailureKind.invalidRequest => CloudFailureKind.configuration,
  TtsFailureKind.invalidResponse => CloudFailureKind.invalidResponse,
  TtsFailureKind.cancelled => CloudFailureKind.cancelled,
};
