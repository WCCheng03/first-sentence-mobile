class SpeechTextSegment {
  const SpeechTextSegment({required this.rawText, required this.speechText});

  final String rawText;
  final String speechText;
}

class StreamingSentenceSplitter {
  static const Set<String> _immediateTerminators = {
    '。',
    '！',
    '？',
    '!',
    '?',
    '；',
    ';',
  };
  static const Set<String> _closingMarks = {
    '"',
    "'",
    '”',
    '’',
    '」',
    '』',
    '】',
    '）',
    ')',
    ']',
    '}',
    '》',
    '〉',
    '*',
    '_',
    '~',
  };
  static const Set<String> _abbreviations = {
    'mr',
    'mrs',
    'ms',
    'dr',
    'e.g',
    'i.e',
  };

  final StringBuffer _buffer = StringBuffer();

  List<String> add(String delta) {
    return addSegments(delta)
        .map((segment) => segment.speechText)
        .where((text) => text.isNotEmpty)
        .toList(growable: false);
  }

  List<SpeechTextSegment> addSegments(String delta) {
    if (delta.isEmpty) {
      return const [];
    }
    _buffer.write(delta);
    return _drain(flush: false);
  }

  List<String> finish() {
    return finishSegments()
        .map((segment) => segment.speechText)
        .where((text) => text.isNotEmpty)
        .toList(growable: false);
  }

  List<SpeechTextSegment> finishSegments() {
    final emitted = _drain(flush: true);
    _buffer.clear();
    return emitted;
  }

  List<SpeechTextSegment> _drain({required bool flush}) {
    final text = _buffer.toString();
    final emitted = <SpeechTextSegment>[];
    var segmentStart = 0;
    var index = 0;

    while (index < text.length) {
      final character = text[index];
      if (character == '\n' || character == '\r') {
        var end = index + 1;
        if (character == '\r' && end < text.length && text[end] == '\n') {
          end++;
        }
        _emit(text.substring(segmentStart, end), emitted);
        index = end;
        segmentStart = end;
        continue;
      }

      if (_immediateTerminators.contains(character)) {
        final end = _consumeClosingMarks(text, index + 1);
        _emit(text.substring(segmentStart, end), emitted);
        index = end;
        segmentStart = end;
        continue;
      }

      if (character == '.' && _canSplitPeriod(text, index, flush)) {
        final end = _consumeClosingMarks(text, index + 1);
        _emit(text.substring(segmentStart, end), emitted);
        index = end;
        segmentStart = end;
        continue;
      }
      index++;
    }

    if (segmentStart < text.length) {
      final remainder = text.substring(segmentStart);
      _buffer
        ..clear()
        ..write(remainder);
    } else {
      _buffer.clear();
    }

    if (flush) {
      _emit(_buffer.toString(), emitted);
      _buffer.clear();
    }
    return emitted;
  }

  bool _canSplitPeriod(String text, int index, bool flush) {
    if (index + 1 >= text.length) {
      return flush;
    }
    final next = text.codeUnitAt(index + 1);
    if (index > 0 && _isDigit(text.codeUnitAt(index - 1)) && _isDigit(next)) {
      return false;
    }
    if (text[index + 1] == '.' || _isAbbreviationBefore(text, index)) {
      return false;
    }
    if (_isWhitespace(next) || _closingMarks.contains(text[index + 1])) {
      return true;
    }
    return false;
  }

  int _consumeClosingMarks(String text, int index) {
    var end = index;
    while (end < text.length && _closingMarks.contains(text[end])) {
      end++;
    }
    return end;
  }

  bool _isAbbreviationBefore(String text, int index) {
    var start = index;
    while (start > 0 && _isAsciiLetterOrDot(text.codeUnitAt(start - 1))) {
      start--;
    }
    return _abbreviations.contains(text.substring(start, index).toLowerCase());
  }

  bool _isAsciiLetterOrDot(int codeUnit) {
    return (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
        (codeUnit >= 0x61 && codeUnit <= 0x7A) ||
        codeUnit == 0x2E;
  }

  bool _isDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

  bool _isWhitespace(int codeUnit) {
    return codeUnit == 0x20 ||
        codeUnit == 0x09 ||
        codeUnit == 0x0A ||
        codeUnit == 0x0D ||
        codeUnit == 0x3000;
  }

  void _emit(String rawText, List<SpeechTextSegment> emitted) {
    if (rawText.isEmpty) {
      return;
    }
    emitted.add(
      SpeechTextSegment(
        rawText: rawText,
        speechText: cleanTextForSpeech(rawText),
      ),
    );
  }
}

String cleanTextForSpeech(String text) {
  if (text.trim().isEmpty) {
    return '';
  }

  var value = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  value = value.replaceAll(
    RegExp(r'```[\s\S]*?(?:```|$)|~~~[\s\S]*?(?:~~~|$)'),
    ' ',
  );
  value = value.replaceAll(RegExp(r'`[^`\n]*`'), ' ');
  value = value.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (match) => match.group(1) ?? '',
  );
  value = value.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\([^)]*\)'),
    (match) => match.group(1) ?? '',
  );
  value = value.replaceAll(RegExp(r'<https?://[^>]+>'), ' ');
  value = value.replaceAll(RegExp(r'<[^>]+>'), ' ');
  value = value.replaceAllMapped(
    RegExp(r'\\([\\`*{}\[\]()#+\-.!_>])'),
    (match) => match.group(1) ?? '',
  );

  final lines = <String>[];
  for (final rawLine in value.split('\n')) {
    var line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    if (RegExp(r'^(?:-{3,}|\*{3,}|_{3,})$').hasMatch(line)) {
      continue;
    }
    if (RegExp(r'^\|?[\s:|-]+\|?$').hasMatch(line) && line.contains('-')) {
      continue;
    }

    var changed = true;
    while (changed) {
      changed = false;
      for (final pattern in const [
        r'^#{1,6}\s+',
        r'^>\s*',
        r'^(?:[-+*]|\d+[.)])\s+',
        r'^\[[ xX]\]\s*',
      ]) {
        final replaced = line.replaceFirst(RegExp(pattern), '');
        if (replaced != line) {
          line = replaced.trimLeft();
          changed = true;
        }
      }
    }

    line = line.replaceAll('|', ' ');
    line = line.replaceAll(RegExp(r'[*_~]'), '');
    line = line.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.isNotEmpty) {
      lines.add(line);
    }
  }

  final cleaned = lines.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.isEmpty ||
      !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(cleaned)) {
    return '';
  }
  return cleaned;
}
