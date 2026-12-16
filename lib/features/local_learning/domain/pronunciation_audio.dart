import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../local_ai/domain/local_ai_models.dart';
import '../../local_ai/domain/space_id.dart';
import 'canonical_words.dart';

const String pronunciationCacheFormat = 'langrage.word-pronunciation.v1';
const String pronunciationModelId = 'mimo-v2.5-tts';
const String pronunciationDirectorPrompt = '只读这一个单词，不要解释、例句或额外内容。';
const VoiceStyle pronunciationVoiceStyle = VoiceStyle(
  customInstruction: pronunciationDirectorPrompt,
);

const String _pronunciationInstructionVersion = '2';
const String _pronunciationMimeType = 'audio/mpeg';

/// Fixed MiMo preset voice for a learning language.
String pronunciationVoiceIdFor(String? languageCode) {
  final code = normalizeLanguageCode(languageCode ?? '');
  if (code == 'en' || code.startsWith('en-')) {
    return 'Mia';
  }
  if (code == 'zh' || code.startsWith('zh-')) {
    return '冰糖';
  }
  return 'mimo_default';
}

/// Fingerprint of every request dimension that can change the generated audio
/// for one preset voice.
///
/// Only fields that actually reach the provider are included. Display names,
/// config ids and auth header templates do not change the audio, so renaming
/// a config or re-saving its credential must not invalidate cached files.
String pronunciationVoiceFingerprint({
  required String voiceId,
  CloudEngineSnapshot? snapshot,
}) {
  if (snapshot != null && !_isLegacyMimoRecipe(snapshot, voiceId)) {
    return _sha256Json({
      'voiceSourceKind': VoiceSourceKind.presetCopy.name,
      'voiceId': voiceId,
      'recipe': _snapshotRecipe(snapshot, voiceId),
    });
  }
  return _sha256Json(_legacyMimoRecipe(voiceId));
}

/// Stable cache identity for one generated pronunciation file.
String pronunciationCacheKey({
  required String text,
  required String? languageCode,
  required String voiceId,
  CloudEngineSnapshot? snapshot,
  SpaceId? space,
}) {
  final normalizedSpace = space == null || space == SpaceId.guest()
      ? null
      : space.value;
  if (snapshot != null && !_isLegacyMimoRecipe(snapshot, voiceId)) {
    return _sha256Json({
      'cacheFormat': 'langrage.word-pronunciation.v2',
      'text': text.trim(),
      'languageCode': normalizeLanguageCode(languageCode ?? ''),
      'voiceId': voiceId,
      'recipe': _snapshotRecipe(snapshot, voiceId),
      if (normalizedSpace != null) 'space': normalizedSpace,
      'audioFormat': 'mp3',
    });
  }
  return _sha256Json({
    'cacheFormat': pronunciationCacheFormat,
    'text': text.trim(),
    'languageCode': normalizeLanguageCode(languageCode ?? ''),
    'voiceId': voiceId,
    'voiceFingerprint': _sha256Json(_legacyMimoRecipe(voiceId)),
    'model': pronunciationModelId,
    if (normalizedSpace != null) 'space': normalizedSpace,
    'audioFormat': 'mp3',
  });
}

Map<String, Object?> _legacyMimoRecipe(String voiceId) {
  return {
    'voiceSourceKind': VoiceSourceKind.presetCopy.name,
    'voiceId': voiceId,
    'style': pronunciationVoiceStyle.toJson(),
    'instructionVersion': _pronunciationInstructionVersion,
    'model': pronunciationModelId,
  };
}

/// The provider-visible dimensions of a non-legacy cloud TTS configuration.
/// Extra params such as `defaultVoiceId` are already represented by [voiceId].
Map<String, Object?> _snapshotRecipe(
  CloudEngineSnapshot snapshot,
  String voiceId,
) {
  final modelName = snapshot.modelName.trim();
  return {
    'adapterType': snapshot.adapterType.wire,
    'endpoint': snapshot.endpoint.normalizedKey,
    'model': modelName.isEmpty ? pronunciationModelId : modelName,
    'voiceId': voiceId,
    if (snapshot.adapterType == CloudAdapterType.mimoTts)
      'style': pronunciationVoiceStyle.toJson(),
    if (snapshot.adapterType == CloudAdapterType.mimoTts)
      'instructionVersion': _pronunciationInstructionVersion,
  };
}

String _sha256Json(Map<String, Object?> value) {
  return sha256.convert(utf8.encode(jsonEncode(value))).toString();
}

/// Metadata for one pronunciation file in the application-private cache.
class PronunciationAudioRecord {
  const PronunciationAudioRecord({
    required this.cacheKey,
    required this.text,
    required this.languageCode,
    required this.voiceId,
    required this.voiceFingerprint,
    required this.relativePath,
    this.mimeType = _pronunciationMimeType,
    required this.byteSize,
    required this.sha256,
    required this.createdAt,
    required this.lastUsedAt,
  });

  final String cacheKey;
  final String text;
  final String? languageCode;
  final String voiceId;
  final String voiceFingerprint;
  final String relativePath;
  final String mimeType;
  final int byteSize;
  final String sha256;
  final DateTime createdAt;
  final DateTime lastUsedAt;
}

bool _isLegacyMimoRecipe(CloudEngineSnapshot snapshot, String voiceId) {
  return snapshot.adapterType == CloudAdapterType.mimoTts &&
      snapshot.endpoint.normalizedKey ==
          CloudBuiltInConfigs.mimoEndpoint.normalizedKey &&
      (snapshot.modelName.trim().isEmpty ||
          snapshot.modelName.trim() == pronunciationModelId) &&
      voiceId.isNotEmpty;
}
