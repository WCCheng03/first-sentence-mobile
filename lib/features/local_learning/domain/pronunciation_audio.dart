import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../local_ai/domain/local_ai_models.dart';
import 'canonical_words.dart';

const String pronunciationCacheFormat = 'langrage.word-pronunciation.v1';
const String pronunciationModelId = 'mimo-v2.5-tts';
const String pronunciationDirectorPrompt = '请清晰、自然地朗读这个单词，不要添加解释、例句或额外内容。';
const VoiceStyle pronunciationVoiceStyle = VoiceStyle(
  customInstruction: pronunciationDirectorPrompt,
);

const String _pronunciationInstructionVersion = '1';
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
String pronunciationVoiceFingerprint({
  required String voiceId,
  CloudEngineSnapshot? snapshot,
}) {
  if (snapshot != null && !_isLegacyMimoRecipe(snapshot, voiceId)) {
    return _sha256Json({'voiceId': voiceId, 'snapshot': snapshot.toJson()});
  }
  return _sha256Json({
    'voiceSourceKind': VoiceSourceKind.presetCopy.name,
    'voiceId': voiceId,
    'style': pronunciationVoiceStyle.toJson(),
    'instructionVersion': _pronunciationInstructionVersion,
    'model': pronunciationModelId,
  });
}

/// Stable cache identity for one generated pronunciation file.
String pronunciationCacheKey({
  required String text,
  required String? languageCode,
  required String voiceId,
  CloudEngineSnapshot? snapshot,
}) {
  if (snapshot != null && !_isLegacyMimoRecipe(snapshot, voiceId)) {
    return _sha256Json({
      'cacheFormat': 'langrage.word-pronunciation.v2',
      'text': text.trim(),
      'languageCode': normalizeLanguageCode(languageCode ?? ''),
      'voiceId': voiceId,
      'snapshot': snapshot.toJson(),
      'audioFormat': 'mp3',
    });
  }
  return _sha256Json({
    'cacheFormat': pronunciationCacheFormat,
    'text': text.trim(),
    'languageCode': normalizeLanguageCode(languageCode ?? ''),
    'voiceId': voiceId,
    'voiceFingerprint': pronunciationVoiceFingerprint(voiceId: voiceId),
    'model': pronunciationModelId,
    'audioFormat': 'mp3',
  });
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
      snapshot.modelName == pronunciationModelId &&
      voiceId.isNotEmpty;
}
