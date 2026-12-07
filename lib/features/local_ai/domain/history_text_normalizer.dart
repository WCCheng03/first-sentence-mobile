import 'speech_performance_protocol.dart';
import 'tts_provider.dart';

String normalizeHistoryText(String text, TtsProviderKind provider) {
  return switch (provider) {
    TtsProviderKind.mimo => _stripMimoPerformanceTags(text),
    TtsProviderKind.fish => _stripFishCues(text),
  };
}

String _stripMimoPerformanceTags(String text) {
  return text.replaceAll(RegExp(r'\[表演:[^\]\r\n]*\]'), '');
}

String _stripFishCues(String text) {
  var normalized = text;
  for (final cue in fishCueAllowlist) {
    normalized = normalized.replaceAll(cue, '');
  }
  return normalized;
}
