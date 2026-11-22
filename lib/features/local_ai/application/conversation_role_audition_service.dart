import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../data/llm_client.dart';
import '../data/mimo_key_store.dart';
import '../data/mimo_tts_client.dart';
import '../data/voice_asset_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/local_ai_models.dart';
import '../domain/local_ai_prompt_builder.dart';
import '../domain/mimo_exception.dart';
import '../domain/performance_sentence_splitter.dart';
import '../domain/sentence_splitter.dart';
import '../domain/space_id.dart';

class RoleAuditionSegment {
  const RoleAuditionSegment(this.displayText, this.speechText, this.audioBytes);

  final String displayText;
  final String speechText;
  final Uint8List audioBytes;
}

class RoleAuditionResult {
  const RoleAuditionResult(this.segments);

  final List<RoleAuditionSegment> segments;
}

/// Runs an in-memory role audition without creating a chat session, message,
/// audio file, or session-history entry.
class ConversationRoleAuditionService {
  ConversationRoleAuditionService({
    required this._llm,
    required this._tts,
    required this._assets,
    required this._voiceKeys,
    LocalAiPromptBuilder? promptBuilder,
  }) : _promptBuilder = promptBuilder ?? LocalAiPromptBuilder();

  final LlmClient _llm;
  final TtsSynthesizer _tts;
  final VoiceAssetRepository _assets;
  final MimoKeyStore _voiceKeys;
  final LocalAiPromptBuilder _promptBuilder;

  Future<RoleAuditionResult> run({
    required SpaceId space,
    required ConversationRoleSnapshot role,
    required VoiceSnapshot voice,
    required String userText,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    final apiKey = await _voiceKeys.read(space);
    if (apiKey == null || apiKey.trim().isEmpty) {
      throw const MimoException(
        MimoFailureKind.unauthorized,
        message: '请先配置 MiMo API Key',
      );
    }

    final resolvedCloneSample =
        cloneSampleBase64 ?? await _readCloneSample(space, voice);
    final messages = _promptBuilder.buildAudition(
      role: role,
      userText: userText,
    );
    final splitter = PerformanceSentenceSplitter();
    final speechSegments = <SpeechTextSegment>[];

    await for (final delta in _llm.streamReply(
      space: space,
      messages: messages,
      cancelToken: cancelToken,
    )) {
      speechSegments.addAll(splitter.addSegments(delta));
    }
    speechSegments.addAll(splitter.finishSegments());

    if (voice.sourceKind == VoiceSourceKind.design) {
      final displayText = speechSegments
          .map((segment) => segment.rawText.trim())
          .where((text) => text.isNotEmpty)
          .join(' ');
      final speechText = speechSegments
          .map((segment) => segment.speechText.trim())
          .where((text) => text.isNotEmpty)
          .join(' ');
      if (displayText.isEmpty || speechText.isEmpty) {
        return const RoleAuditionResult(<RoleAuditionSegment>[]);
      }
      final audioBytes = await _synthesize(
        apiKey: apiKey,
        voice: voice,
        text: speechText,
        directorPrompt: role.directorPrompt,
        cloneSampleBase64: resolvedCloneSample,
        cancelToken: cancelToken,
      );
      return RoleAuditionResult(<RoleAuditionSegment>[
        RoleAuditionSegment(displayText, speechText, audioBytes),
      ]);
    }

    final segments = <RoleAuditionSegment>[];
    for (final speechSegment in speechSegments) {
      final audioBytes = await _synthesize(
        apiKey: apiKey,
        voice: voice,
        text: speechSegment.speechText,
        directorPrompt: role.directorPrompt,
        cloneSampleBase64: resolvedCloneSample,
        cancelToken: cancelToken,
      );
      segments.add(
        RoleAuditionSegment(
          speechSegment.rawText.trim(),
          speechSegment.speechText,
          audioBytes,
        ),
      );
    }
    return RoleAuditionResult(List<RoleAuditionSegment>.unmodifiable(segments));
  }

  Future<String?> _readCloneSample(SpaceId space, VoiceSnapshot voice) async {
    if (voice.sourceKind != VoiceSourceKind.clone) {
      return null;
    }

    final sampleAssetId = voice.sampleAssetId?.trim();
    if (sampleAssetId == null || sampleAssetId.isEmpty) {
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: '音色克隆样本无效',
      );
    }
    final sample = await _assets.readCloneSample(space, sampleAssetId);
    if (sample == null || sample.isEmpty) {
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: '音色克隆样本无效',
      );
    }
    return base64Encode(sample);
  }

  Future<Uint8List> _synthesize({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    required String directorPrompt,
    required String? cloneSampleBase64,
    required CancelToken? cancelToken,
  }) async {
    final taglessText = stripPerformanceTags(text);
    try {
      return await _requestAudio(
        apiKey: apiKey,
        voice: voice,
        text: text,
        directorPrompt: directorPrompt,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
    } on MimoException catch (error) {
      if (cancelToken?.isCancelled == true ||
          error.kind != MimoFailureKind.invalidResponse ||
          taglessText == text) {
        rethrow;
      }
      return _requestAudio(
        apiKey: apiKey,
        voice: voice,
        text: taglessText,
        directorPrompt: directorPrompt,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
    }
  }

  Future<Uint8List> _requestAudio({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    required String directorPrompt,
    required String? cloneSampleBase64,
    required CancelToken? cancelToken,
  }) async {
    final bytes = await _tts.synthesize(
      apiKey: apiKey,
      voice: voice,
      text: text,
      directorPrompt: directorPrompt,
      cloneSampleBase64: cloneSampleBase64,
      cancelToken: cancelToken,
    );
    if (bytes.isEmpty) {
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: 'MiMo 返回了空音频',
      );
    }
    return bytes;
  }
}
