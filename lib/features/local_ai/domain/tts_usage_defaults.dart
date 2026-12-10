import '../../../core/ai/cloud_engine_config.dart';

enum CloudTtsUsage { chat, pronunciation }

class TtsUsageDefaults {
  const TtsUsageDefaults({this.chat, this.pronunciation});

  final CloudAdapterType? chat;
  final CloudAdapterType? pronunciation;

  CloudAdapterType? forUsage(CloudTtsUsage usage) {
    return switch (usage) {
      CloudTtsUsage.chat => chat,
      CloudTtsUsage.pronunciation => pronunciation,
    };
  }
}
