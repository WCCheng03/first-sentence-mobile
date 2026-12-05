import '../../domain/local_ai_models.dart';
import '../../domain/tts_provider.dart';

const _legacyFishProfileNames = {'Fish Audio', '旧版音色'};

/// Returns the display name frozen on a Fish session, or a readable fallback
/// for legacy sessions that only persisted the compatibility placeholder.
String fishVoiceNameLabel(LocalSession session) {
  final profileName = session.voiceSnapshot.profileName.trim();
  final nameSource = session.voiceSnapshot.fishVoiceNameSource;
  if (profileName.isNotEmpty &&
      (nameSource == FishVoiceNameSource.userSelected ||
          (nameSource == null &&
              !_legacyFishProfileNames.contains(profileName)))) {
    return profileName;
  }

  final referenceId = session.ttsContext.fishReferenceId?.trim();
  if (referenceId == null || referenceId.isEmpty) {
    return '未知声音';
  }

  return '${String.fromCharCodes(referenceId.runes.take(8))}…';
}

/// Returns the provider badge label shared by AI home and chat headers.
String fishProviderDisplayLabel(LocalSession session) {
  if (session.ttsContext.provider != TtsProviderKind.fish) {
    return 'MiMo';
  }
  return 'Fish Audio · ${fishVoiceNameLabel(session)}';
}
