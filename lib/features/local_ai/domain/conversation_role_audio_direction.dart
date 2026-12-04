import 'local_ai_models.dart';

const String _performanceHeading = '【表演】';
const String _legacyStylePrefix = '旧版声音设定：';

/// Extracts only the legacy performance section and audio fields.
///
/// Text persona sections intentionally stay in the conversation role and are
/// never copied into a voice profile's custom instruction.
String legacyAudioDirectionFrom({
  required String directorPrompt,
  required VoiceStyle style,
}) {
  final performance = _sectionBody(directorPrompt, _performanceHeading);
  final legacyStyle = _legacyStyleDirection(style);
  return [
    if (performance.isNotEmpty) performance,
    if (legacyStyle.isNotEmpty) '$_legacyStylePrefix$legacyStyle',
  ].join('\n');
}

String _sectionBody(String prompt, String heading) {
  final normalized = prompt.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final body = <String>[];
  var insideSection = false;

  for (final line in lines) {
    final trimmed = line.trim();
    if (!insideSection) {
      if (trimmed == heading) {
        insideSection = true;
      }
      continue;
    }

    if (trimmed.startsWith('【') && trimmed.endsWith('】')) {
      break;
    }
    body.add(line);
  }

  return body.join('\n').trim();
}

String _legacyStyleDirection(VoiceStyle style) {
  final parts = <String>[
    if (style.emotion.trim().isNotEmpty) '情绪：${style.emotion.trim()}',
    if (style.pace != VoicePace.natural) '语速：${style.pace.label}',
    if (style.accent.trim().isNotEmpty) '口音：${style.accent.trim()}',
    if (style.role.trim().isNotEmpty) '声音角色：${style.role.trim()}',
    if (style.customInstruction.trim().isNotEmpty)
      '补充要求：${style.customInstruction.trim()}',
  ];
  return parts.isEmpty ? '' : '${parts.join('；')}。';
}
