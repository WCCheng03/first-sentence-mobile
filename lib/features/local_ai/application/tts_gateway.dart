import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../core/ai/cloud_engine_exception.dart';
import '../../../core/ai/cloud_engine_registry.dart';
import '../data/fish_cue_validator.dart';
import '../data/fish_tts_client.dart';
import '../data/fish_tts_key_store.dart';
import '../data/mimo_key_store.dart';
import '../data/mimo_tts_client.dart' as mimo;
import '../domain/local_ai_models.dart';
import '../domain/mimo_exception.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';

/// App-facing synthesis contract. Callers never pass provider API keys.
abstract interface class TtsSynthesizer {
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  });
}

/// Resolves provider credentials and routes one synthesis request.
class TtsGateway implements TtsSynthesizer {
  factory TtsGateway({
    required SpaceId space,
    required mimo.MimoTtsSynthesizer mimoTts,
    required FishTtsClient fishTts,
    required MimoKeyStore mimoKeys,
    required FishTtsKeyStore fishKeys,
    CloudEngineRegistry? cloudEngines,
    bool allowFishCueRetry = true,
  }) {
    return TtsGateway._(
      space: space,
      mimoTts: mimoTts,
      fishTts: fishTts,
      mimoKeys: mimoKeys,
      fishKeys: fishKeys,
      cloudEngines: cloudEngines,
      allowFishCueRetry: allowFishCueRetry,
    );
  }

  TtsGateway._({
    required this.space,
    required this._mimoTts,
    required this._fishTts,
    required this._mimoKeys,
    required this._fishKeys,
    required this._cloudEngines,
    required this.allowFishCueRetry,
  });

  final SpaceId space;
  final mimo.MimoTtsSynthesizer _mimoTts;
  final FishTtsClient _fishTts;
  final MimoKeyStore _mimoKeys;
  final FishTtsKeyStore _fishKeys;
  final CloudEngineRegistry? _cloudEngines;
  final bool allowFishCueRetry;

  @override
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final snapshot = context.engineSnapshot;
    final cloudEngines = _cloudEngines;
    if (snapshot != null && cloudEngines != null) {
      try {
        final bytes = await cloudEngines
            .tts(snapshot)
            .synthesize(
              voice: voice,
              text: text,
              cloneSampleBase64: cloneSampleBase64,
              cancelToken: cancelToken,
            );
        if (bytes.isEmpty) {
          throw const TtsException(TtsFailureKind.invalidResponse);
        }
        return bytes;
      } on CloudEngineException catch (error) {
        throw TtsException(
          _ttsKind(error.kind),
          statusCode: error.statusCode,
          message: error.safeMessage,
        );
      }
    }
    return switch (context.provider) {
      TtsProviderKind.mimo => _synthesizeMimo(
        voice: voice,
        text: text,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      ),
      TtsProviderKind.fish => _synthesizeFish(
        context: context,
        text: text,
        cancelToken: cancelToken,
      ),
    };
  }

  Future<Uint8List> _synthesizeMimo({
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final String? apiKey;
    try {
      apiKey = await _mimoKeys.read(space);
    } on MimoKeyStorageException {
      throw _mimoNotConfigured();
    }
    if (apiKey == null || apiKey.trim().isEmpty) {
      throw _mimoNotConfigured();
    }

    try {
      final bytes = await _mimoTts.synthesize(
        apiKey: apiKey,
        voice: voice,
        text: text,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
      if (bytes.isEmpty) {
        throw const TtsException(TtsFailureKind.invalidResponse);
      }
      return bytes;
    } on MimoException catch (error) {
      throw error.toTtsException();
    }
  }

  Future<Uint8List> _synthesizeFish({
    required TtsExecutionContext context,
    required String text,
    CancelToken? cancelToken,
  }) async {
    final model = context.fishModel;
    if (model == null) {
      throw const TtsException(
        TtsFailureKind.invalidRequest,
        message: 'Fish Audio 模型配置无效。',
      );
    }
    final referenceId = context.fishReferenceId?.trim();
    if (referenceId == null || referenceId.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidRequest,
        message: '请先在 AI 语音设置中填写 Fish Audio reference_id。',
      );
    }

    final String? apiKey;
    try {
      apiKey = await _fishKeys.read(space);
    } on FishTtsKeyStorageException {
      throw _fishNotConfigured();
    }
    if (apiKey == null || apiKey.trim().isEmpty) {
      throw _fishNotConfigured();
    }

    final sanitizedText = sanitizeFishCues(text);
    final taglessText = stripBracketDirectives(sanitizedText);
    if (!allowFishCueRetry) {
      return _fishTts.synthesize(
        apiKey: apiKey,
        model: model,
        referenceId: referenceId,
        text: sanitizedText,
        cancelToken: cancelToken,
      );
    }
    try {
      return await _fishTts.synthesize(
        apiKey: apiKey,
        model: model,
        referenceId: referenceId,
        text: sanitizedText,
        cancelToken: cancelToken,
      );
    } on TtsException catch (error) {
      if (!_isUnusableSuccessfulResponse(error) ||
          taglessText == sanitizedText ||
          cancelToken?.isCancelled == true) {
        rethrow;
      }
      return _fishTts.synthesize(
        apiKey: apiKey,
        model: model,
        referenceId: referenceId,
        text: taglessText,
        cancelToken: cancelToken,
      );
    }
  }

  static bool _isUnusableSuccessfulResponse(TtsException error) {
    return error.kind == TtsFailureKind.invalidResponse &&
        error.statusCode == null;
  }

  static TtsException _mimoNotConfigured() {
    return const TtsException(
      TtsFailureKind.notConfigured,
      message: '请先在 AI 语音设置中配置 MiMo API Key。',
    );
  }

  static TtsException _fishNotConfigured() {
    return const TtsException(
      TtsFailureKind.notConfigured,
      message: '请先在 AI 语音设置中配置 Fish Audio API Key。',
    );
  }
}

TtsFailureKind _ttsKind(CloudFailureKind kind) => switch (kind) {
  CloudFailureKind.configuration => TtsFailureKind.notConfigured,
  CloudFailureKind.unauthorized => TtsFailureKind.unauthorized,
  CloudFailureKind.rateLimited => TtsFailureKind.rateLimited,
  CloudFailureKind.server => TtsFailureKind.server,
  CloudFailureKind.network => TtsFailureKind.network,
  CloudFailureKind.invalidResponse => TtsFailureKind.invalidResponse,
  CloudFailureKind.cancelled => TtsFailureKind.cancelled,
};
