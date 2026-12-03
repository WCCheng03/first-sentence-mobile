import '../domain/speech_performance_protocol.dart';

export '../domain/speech_performance_protocol.dart' show fishCueAllowlist;

const String _removedCueMarker = '\uE000';

/// Keeps exact approved Fish cues and removes every other bracket directive.
String sanitizeFishCues(String text) {
  return _rewriteBracketDirectives(
    text,
    (cue) => fishCueAllowlist.contains(cue) ? cue : _removedCueMarker,
  );
}

/// Removes every bracket directive, including approved and malformed cues.
String stripBracketDirectives(String text) {
  return _rewriteBracketDirectives(text, (_) => _removedCueMarker);
}

String _rewriteBracketDirectives(
  String text,
  String Function(String cue) replacement,
) {
  if (text.isEmpty) {
    return text;
  }

  final output = StringBuffer();
  var index = 0;
  while (index < text.length) {
    if (text[index] != '[') {
      output.write(text[index]);
      index++;
      continue;
    }

    final close = _closingBracket(text, index);
    if (close == null) {
      // An unclosed bracket is never safe to read aloud.
      break;
    }

    final cue = text.substring(index, close + 1);
    output.write(replacement(cue));
    index = close + 1;
  }

  return _resolveRemovedCueBoundaries(output.toString());
}

int? _closingBracket(String text, int open) {
  var depth = 0;
  for (var index = open; index < text.length; index++) {
    if (text[index] == '[') {
      depth++;
    } else if (text[index] == ']') {
      depth--;
      if (depth == 0) {
        return index;
      }
    }
  }
  return null;
}

String _resolveRemovedCueBoundaries(String text) {
  final runes = text.runes.toList(growable: false);
  final result = <int>[];
  var index = 0;
  while (index < runes.length) {
    if (runes[index] != _removedCueMarker.codeUnitAt(0)) {
      result.add(runes[index]);
      index++;
      continue;
    }

    while (index < runes.length &&
        runes[index] == _removedCueMarker.codeUnitAt(0)) {
      index++;
    }
    final left = result.isEmpty ? null : result.last;
    final right = index < runes.length ? runes[index] : null;
    if (left != null && right != null && _needsBoundarySpace(left, right)) {
      result.add(0x20);
    }
  }

  return String.fromCharCodes(result).replaceAll(RegExp(r'[ \t]+'), ' ').trim();
}

bool _needsBoundarySpace(int left, int right) {
  if (_isWhitespace(left) || _isWhitespace(right)) {
    return false;
  }
  if (_isAsciiWord(left) && _isAsciiWord(right)) {
    return true;
  }
  return _isBoundaryEnd(left) && (_isAsciiWord(right) || _isOpeningMark(right));
}

bool _isWhitespace(int rune) =>
    rune == 0x20 || rune == 0x09 || rune == 0x0A || rune == 0x0D;

bool _isAsciiWord(int rune) =>
    (rune >= 0x30 && rune <= 0x39) ||
    (rune >= 0x41 && rune <= 0x5A) ||
    (rune >= 0x61 && rune <= 0x7A);

bool _isOpeningMark(int rune) =>
    rune == 0x22 ||
    rune == 0x27 ||
    rune == 0x28 ||
    rune == 0x5B ||
    rune == 0x2018 ||
    rune == 0x201C;

bool _isBoundaryEnd(int rune) =>
    rune == 0x2E ||
    rune == 0x21 ||
    rune == 0x3F ||
    rune == 0x2C ||
    rune == 0x3B ||
    rune == 0x3A ||
    rune == 0x2026 ||
    rune == 0x3002 ||
    rune == 0xFF01 ||
    rune == 0xFF1F ||
    rune == 0xFF0C ||
    rune == 0xFF1B ||
    rune == 0xFF1A ||
    rune == 0x29 ||
    rune == 0x5D ||
    rune == 0x2019 ||
    rune == 0x201D;
