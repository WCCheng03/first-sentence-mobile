import 'english_word_spacing_repair.dart';
import 'sentence_splitter.dart';

const String _performanceTagPrefix = '[表演:';
const int _maxPerformanceTagsPerSegment = 2;
const Set<String> _forbiddenPerformanceTagCharacters = {
  '\n',
  '\r',
  '[',
  ']',
  '。',
  '！',
  '？',
  '!',
  '?',
  '(',
  ')',
};

String _speechTagMarker(int index) => String.fromCharCode(0xE000 + index);

class PerformanceSentenceSplitter {
  final StreamingSentenceSplitter _sentenceSplitter =
      StreamingSentenceSplitter();
  final _PerformanceTagFilter _tagFilter = _PerformanceTagFilter();
  final _SpeechMarkupNormalizer _markupNormalizer = _SpeechMarkupNormalizer();
  final List<_PerformanceTag> _pendingTags = <_PerformanceTag>[];

  int _visibleOffset = 0;
  int _emittedOffset = 0;
  String _displayTail = '';

  List<SpeechTextSegment> addSegments(String delta) {
    if (delta.isEmpty) {
      return const <SpeechTextSegment>[];
    }

    final normalizedDelta = _markupNormalizer.consume(delta);
    if (normalizedDelta.isEmpty) {
      return const <SpeechTextSegment>[];
    }

    final filtered = _tagFilter.consume(normalizedDelta);
    for (final tag in filtered.tags) {
      _pendingTags.add(
        _PerformanceTag(
          offset: _visibleOffset + tag.offset,
          content: tag.content,
        ),
      );
    }

    final emitted = _sentenceSplitter.addSegments(filtered.visibleText);
    _visibleOffset += filtered.visibleText.length;
    return _decorateSegments(emitted);
  }

  List<SpeechTextSegment> finishSegments() {
    final markupTail = _markupNormalizer.finish();
    if (markupTail.isNotEmpty) {
      final filteredTail = _tagFilter.consume(markupTail);
      for (final tag in filteredTail.tags) {
        _pendingTags.add(
          _PerformanceTag(
            offset: _visibleOffset + tag.offset,
            content: tag.content,
          ),
        );
      }
      _visibleOffset += filteredTail.visibleText.length;
    }

    final visibleTail = _tagFilter.finish();
    final emitted = <SpeechTextSegment>[];
    if (visibleTail.isNotEmpty) {
      emitted.addAll(_sentenceSplitter.addSegments(visibleTail));
      _visibleOffset += visibleTail.length;
    }
    emitted.addAll(_sentenceSplitter.finishSegments());

    final segments = _decorateSegments(emitted);
    _pendingTags.clear();
    _visibleOffset = 0;
    _emittedOffset = 0;
    _displayTail = '';
    return segments;
  }

  List<SpeechTextSegment> _decorateSegments(List<SpeechTextSegment> segments) {
    if (segments.isEmpty) {
      return segments;
    }

    if (_pendingTags.isEmpty) {
      final decorated = <SpeechTextSegment>[];
      for (final segment in segments) {
        var rawText = _insertSpacesAfterAttachedPunctuation(segment.rawText);
        var speechText = _insertSpacesAfterAttachedPunctuation(
          segment.speechText,
        );
        rawText = repairEnglishWordSpacing(rawText);
        speechText = repairEnglishWordSpacing(speechText);
        rawText = _insertCrossSegmentBoundarySpace(rawText);
        _rememberDisplayText(rawText);
        _emittedOffset += segment.rawText.length;
        decorated.add(
          SpeechTextSegment(rawText: rawText, speechText: speechText),
        );
      }
      return decorated;
    }

    final decorated = <SpeechTextSegment>[];
    for (final segment in segments) {
      final segmentStart = _emittedOffset;
      final segmentEnd = segmentStart + segment.rawText.length;
      final insertions = <_PerformanceTag>[];
      final displayBoundaryTags = <_PerformanceTag>[];
      final nextPending = <_PerformanceTag>[];

      for (final tag in _pendingTags) {
        if (tag.offset < segmentStart) {
          continue;
        }
        if (tag.offset >= segmentEnd) {
          nextPending.add(tag);
          continue;
        }

        final relativeOffset = tag.offset - segmentStart;
        final followingText = segment.rawText.substring(relativeOffset);
        if (followingText.trim().isEmpty) {
          nextPending.add(
            _PerformanceTag(offset: segmentEnd, content: tag.content),
          );
          continue;
        }
        displayBoundaryTags.add(tag);
        if (insertions.length < _maxPerformanceTagsPerSegment) {
          insertions.add(tag);
        }
      }

      _pendingTags
        ..clear()
        ..addAll(nextPending);
      _emittedOffset = segmentEnd;

      if (displayBoundaryTags.isEmpty) {
        _rememberDisplayText(segment.rawText);
        decorated.add(segment);
        continue;
      }

      final decoratedRawText = _insertTagMarkers(
        segment.rawText,
        segmentStart,
        displayBoundaryTags,
      );
      var speechText = cleanTextForSpeech(decoratedRawText);
      for (var index = 0; index < displayBoundaryTags.length; index++) {
        final tag = displayBoundaryTags[index];
        final replacement = index < _maxPerformanceTagsPerSegment
            ? '[${tag.content}]'
            : (_needsDisplayBoundarySpace(
                    segment.rawText,
                    tag.offset - segmentStart,
                  )
                  ? ' '
                  : '');
        speechText = speechText.replaceAll(
          _speechTagMarker(index),
          replacement,
        );
      }
      speechText = _normalizeTaggedDisplayText(
        speechText,
        atMessageStart: true,
      );
      speechText = repairEnglishWordSpacing(speechText);
      var displayRawText = _insertWordBoundarySpaces(
        segment.rawText,
        displayBoundaryTags.map((tag) => tag.offset - segmentStart),
      );
      displayRawText = _insertCrossSegmentBoundarySpace(displayRawText);
      displayRawText = _normalizeTaggedDisplayText(
        displayRawText,
        atMessageStart: segmentStart == 0,
      );
      displayRawText = repairEnglishWordSpacing(displayRawText);
      _rememberDisplayText(displayRawText);
      decorated.add(
        SpeechTextSegment(rawText: displayRawText, speechText: speechText),
      );
    }
    return decorated;
  }

  String _insertCrossSegmentBoundarySpace(String displayText) {
    if (_displayTail.isEmpty || displayText.isEmpty) {
      return displayText;
    }
    final combined = '$_displayTail$displayText';
    if (!_needsDisplayBoundarySpace(combined, _displayTail.length)) {
      return displayText;
    }
    return ' $displayText';
  }

  String _normalizeTaggedDisplayText(
    String text, {
    required bool atMessageStart,
  }) {
    var normalized = text.replaceAll(RegExp(r'[ \t\u3000]+'), ' ');
    normalized = normalized.replaceAllMapped(
      RegExp(r'\s+([,.;:!?，。；：！？])'),
      (match) => match.group(1) ?? '',
    );
    normalized = normalized.replaceAllMapped(
      RegExp(r'([A-Za-z])\s*—\s*(?=[A-Za-z])'),
      (match) => '${match.group(1)} — ',
    );
    normalized = _insertSpacesAfterAttachedPunctuation(normalized);
    if (atMessageStart) {
      normalized = normalized.replaceFirst(RegExp(r'^\s+'), '');
    }
    return normalized;
  }

  String _insertSpacesAfterAttachedPunctuation(String text) {
    return text.replaceAllMapped(
      RegExp(r'([,;:!?，。；：！？])(?=[A-Za-z])'),
      (match) => '${match.group(1)} ',
    );
  }

  void _rememberDisplayText(String displayText) {
    if (displayText.isEmpty) {
      return;
    }
    final combined = '$_displayTail$displayText';
    const maxTailLength = 16;
    _displayTail = combined.length <= maxTailLength
        ? combined
        : combined.substring(combined.length - maxTailLength);
  }

  String _insertTagMarkers(
    String rawText,
    int segmentStart,
    List<_PerformanceTag> tags,
  ) {
    final buffer = StringBuffer();
    var cursor = 0;
    for (var index = 0; index < tags.length; index++) {
      final relativeOffset = tags[index].offset - segmentStart;
      buffer
        ..write(rawText.substring(cursor, relativeOffset))
        ..write(_speechTagMarker(index));
      cursor = relativeOffset;
    }
    buffer.write(rawText.substring(cursor));
    return buffer.toString();
  }
}

/// Removes hidden source tags and the converted MiMo labels used for TTS.
String stripPerformanceTags(String text) {
  if (text.isEmpty) {
    return text;
  }

  final markupNormalizer = _SpeechMarkupNormalizer();
  final normalized = StringBuffer()
    ..write(markupNormalizer.consume(text))
    ..write(markupNormalizer.finish());
  final sourceFilter = _PerformanceTagFilter();
  final filtered = sourceFilter.consume(normalized.toString());
  final sourceVisible = StringBuffer()
    ..write(filtered.visibleText)
    ..write(sourceFilter.finish());

  return _stripConvertedPerformanceTags(
    _insertWordBoundarySpaces(
      sourceVisible.toString(),
      filtered.tags.map((tag) => tag.offset),
    ),
  );
}

String _insertWordBoundarySpaces(String text, Iterable<int> offsets) {
  final boundaryOffsets = <int>{};
  for (final offset in offsets) {
    if (_needsDisplayBoundarySpace(text, offset)) {
      boundaryOffsets.add(offset);
    }
  }
  if (boundaryOffsets.isEmpty) {
    return text;
  }

  final sorted = boundaryOffsets.toList()..sort();
  final buffer = StringBuffer();
  var cursor = 0;
  for (final offset in sorted) {
    buffer
      ..write(text.substring(cursor, offset))
      ..write(' ');
    cursor = offset;
  }
  buffer.write(text.substring(cursor));
  return buffer.toString();
}

bool _needsDisplayBoundarySpace(String text, int offset) {
  if (offset <= 0 || offset >= text.length) {
    return false;
  }
  final left = text.codeUnitAt(offset - 1);
  final right = text.codeUnitAt(offset);
  if (_isWhitespace(left) || _isWhitespace(right)) {
    return false;
  }
  if (!_isDisplayTokenStart(text, offset)) {
    return false;
  }
  return _isWordCharacter(left) || _isDisplayBoundaryEnd(text, offset - 1);
}

bool _isDisplayTokenStart(String text, int index) {
  final codeUnit = text.codeUnitAt(index);
  if (_isWordCharacter(codeUnit)) {
    return true;
  }
  if (_isOpeningMark(codeUnit)) {
    return true;
  }
  if (codeUnit == 0x22) {
    return _asciiDoubleQuoteLooksOpening(text, index);
  }
  return false;
}

bool _isDisplayBoundaryEnd(String text, int index) {
  final codeUnit = text.codeUnitAt(index);
  if (_isBoundaryPunctuation(codeUnit) || _isClosingMark(codeUnit)) {
    return true;
  }
  if (codeUnit == 0x22 || codeUnit == 0x27) {
    return _asciiQuoteLooksClosing(text, index);
  }
  return false;
}

bool _asciiDoubleQuoteLooksOpening(String text, int index) {
  if (index + 1 >= text.length) {
    return false;
  }
  final next = text.codeUnitAt(index + 1);
  return _isWordCharacter(next) || _isOpeningMark(next);
}

bool _asciiQuoteLooksClosing(String text, int index) {
  if (index <= 0) {
    return false;
  }
  final previous = text.codeUnitAt(index - 1);
  if (_isWhitespace(previous) || _isOpeningMark(previous)) {
    return false;
  }
  return _isWordCharacter(previous) ||
      _isClosingMark(previous) ||
      _isSentenceTerminal(previous);
}

bool _isWordCharacter(int codeUnit) {
  return _isAsciiLetter(codeUnit) || (codeUnit >= 0x30 && codeUnit <= 0x39);
}

bool _isAsciiLetter(int codeUnit) {
  return (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A);
}

bool _isOpeningMark(int codeUnit) {
  return codeUnit == 0x28 ||
      codeUnit == 0x5B ||
      codeUnit == 0xAB ||
      codeUnit == 0x2018 ||
      codeUnit == 0x201C ||
      codeUnit == 0x3008 ||
      codeUnit == 0x300A ||
      codeUnit == 0x300C ||
      codeUnit == 0x300E ||
      codeUnit == 0x3010 ||
      codeUnit == 0xFF08;
}

bool _isClosingMark(int codeUnit) {
  return codeUnit == 0x29 ||
      codeUnit == 0x5D ||
      codeUnit == 0x7D ||
      codeUnit == 0xBB ||
      codeUnit == 0x2019 ||
      codeUnit == 0x201D ||
      codeUnit == 0x3009 ||
      codeUnit == 0x300B ||
      codeUnit == 0x300D ||
      codeUnit == 0x300F ||
      codeUnit == 0x3011 ||
      codeUnit == 0xFF09;
}

bool _isBoundaryPunctuation(int codeUnit) {
  return _isSentenceTerminal(codeUnit) ||
      codeUnit == 0x2C ||
      codeUnit == 0x3B ||
      codeUnit == 0x3A ||
      codeUnit == 0x2013 ||
      codeUnit == 0x2014 ||
      codeUnit == 0x2026 ||
      codeUnit == 0xFF0C ||
      codeUnit == 0xFF1A ||
      codeUnit == 0xFF1B;
}

bool _isSentenceTerminal(int codeUnit) {
  return codeUnit == 0x2E ||
      codeUnit == 0x21 ||
      codeUnit == 0x3F ||
      codeUnit == 0x3002 ||
      codeUnit == 0xFF01 ||
      codeUnit == 0xFF1F;
}

bool _isWhitespace(int codeUnit) {
  return codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D ||
      codeUnit == 0x3000;
}

String _stripConvertedPerformanceTags(String text) {
  final visible = StringBuffer();
  final removedTagOffsets = <int>{};
  var index = 0;
  while (index < text.length) {
    if (text[index] != '[') {
      visible.write(text[index]);
      index++;
      continue;
    }

    final close = text.indexOf(']', index + 1);
    if (close == -1) {
      visible.write(text.substring(index));
      break;
    }

    final content = text.substring(index + 1, close);
    if (_isValidPerformanceTagContent(content)) {
      removedTagOffsets.add(visible.length);
    } else {
      visible.write(text.substring(index, close + 1));
    }
    index = close + 1;
  }
  return _insertWordBoundarySpaces(visible.toString(), removedTagOffsets);
}

bool _looksLikeMalformedPerformanceTag(String content) {
  final normalized = content
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z ,;\-]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return _isParentheticalPerformanceTag(normalized);
}

String _cleanMalformedPerformanceTag(String content) {
  return content
      .replaceAll(RegExp(r'[^A-Za-z0-9 ,;:\-]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

bool _isParentheticalPerformanceTag(String content) {
  final normalized = content.trim().toLowerCase();
  if (normalized.length < 2 || normalized.length > 40) {
    return false;
  }
  if (!RegExp(r"^[a-z][a-z ,;'\-]*$").hasMatch(normalized)) {
    return false;
  }
  return _parentheticalPerformanceMarkers.any(normalized.contains);
}

bool _isValidPerformanceTagContent(String content) {
  final length = content.runes.length;
  if (length < 2 || length > 40) {
    return false;
  }
  for (final rune in content.runes) {
    if (_forbiddenPerformanceTagCharacters.contains(
      String.fromCharCode(rune),
    )) {
      return false;
    }
  }
  return true;
}

class _SpeechMarkupNormalizer {
  final StringBuffer _tag = StringBuffer();
  bool _insideTag = false;

  String consume(String delta) {
    if (delta.isEmpty) {
      return '';
    }
    final output = StringBuffer();
    for (var index = 0; index < delta.length; index++) {
      final character = delta[index];
      if (!_insideTag) {
        if (character == '<') {
          _insideTag = true;
          _tag.write(character);
        } else {
          output.write(character);
        }
        continue;
      }

      _tag.write(character);
      final tag = _tag.toString();
      if (tag.length == 2 &&
          tag[1] != '/' &&
          !RegExp(r'[A-Za-z]').hasMatch(tag[1])) {
        output.write(tag);
        _tag.clear();
        _insideTag = false;
        continue;
      }
      if (character == '>') {
        output.write(_normalizeTag(tag));
        _tag.clear();
        _insideTag = false;
        continue;
      }
      if (tag.length > 320) {
        _tag.clear();
        _insideTag = false;
      }
    }
    return output.toString();
  }

  String finish() {
    _tag.clear();
    _insideTag = false;
    return '';
  }

  String _normalizeTag(String tag) {
    final lower = tag.toLowerCase();
    if (!RegExp(r'^</?[a-z][^>]*>$').hasMatch(lower)) {
      return tag;
    }
    if (lower.startsWith('</')) {
      return '';
    }
    if (lower.startsWith('<break')) {
      final value = _attribute(lower, 'time');
      return value == null ? '[停顿]' : '[停顿$value]';
    }
    if (lower.startsWith('<prosody')) {
      final value = _attribute(lower, 'rate');
      return value == null ? '[语气]' : '[语速$value]';
    }
    if (lower.startsWith('<emphasis')) {
      final value = _attribute(lower, 'level');
      return value == null ? '[强调]' : '[强调$value]';
    }
    return '';
  }

  String? _attribute(String tag, String name) {
    var index = tag.indexOf(name);
    while (index >= 0) {
      var cursor = index + name.length;
      while (cursor < tag.length &&
          (tag[cursor] == ' ' || tag[cursor] == '\t')) {
        cursor++;
      }
      if (cursor >= tag.length || tag[cursor] != '=') {
        index = tag.indexOf(name, index + name.length);
        continue;
      }
      cursor++;
      while (cursor < tag.length &&
          (tag[cursor] == ' ' || tag[cursor] == '\t')) {
        cursor++;
      }
      if (cursor >= tag.length || (tag[cursor] != '"' && tag[cursor] != "'")) {
        return null;
      }
      final quote = tag[cursor];
      final end = tag.indexOf(quote, cursor + 1);
      if (end < 0) {
        return null;
      }
      return tag.substring(cursor + 1, end).trim();
    }
    return null;
  }
}

const Set<String> _parentheticalPerformanceMarkers = <String>{
  'amaz',
  'blink',
  'breath',
  'bright',
  'calm',
  'chuckle',
  'confident',
  'curious',
  'encourag',
  'excit',
  'expect',
  'eye',
  'frown',
  'gentle',
  'gesture',
  'giggle',
  'glance',
  'grin',
  'happy',
  'head',
  'hesitat',
  'laugh',
  'lean',
  'light',
  'look',
  'loud',
  'nod',
  'pause',
  'play',
  'point',
  'quiet',
  'quick',
  'reliev',
  'sad',
  'sarcas',
  'serious',
  'shoulder',
  'shrug',
  'sigh',
  'slow',
  'smil',
  'smirk',
  'soft',
  'surpr',
  'teas',
  'thought',
  'tilt',
  'usual',
  'wave',
  'warm',
  'whisper',
  'wink',
};

class _PerformanceTagFilter {
  final StringBuffer _candidate = StringBuffer();
  _PerformanceTagFilterState _state = _PerformanceTagFilterState.normal;
  String _closingCharacter = ']';

  _FilteredText consume(String delta) {
    final visible = StringBuffer();
    final tags = <_PerformanceTag>[];

    for (var index = 0; index < delta.length; index++) {
      final character = delta[index];
      switch (_state) {
        case _PerformanceTagFilterState.normal:
          _consumeNormal(character, visible);
        case _PerformanceTagFilterState.candidate:
          _consumeCandidate(character, visible, tags);
        case _PerformanceTagFilterState.discard:
          if (character == _closingCharacter) {
            _state = _PerformanceTagFilterState.normal;
          }
      }
    }

    return _FilteredText(visibleText: visible.toString(), tags: tags);
  }

  String finish() {
    var visible = '';
    if (_state == _PerformanceTagFilterState.candidate) {
      final candidate = _candidate.toString();
      if (candidate == '[' || candidate == '(' || candidate == '*') {
        visible = candidate;
      }
    }
    _candidate.clear();
    _state = _PerformanceTagFilterState.normal;
    return visible;
  }

  void _consumeNormal(String character, StringBuffer visible) {
    if (character == '[' || character == '(' || character == '*') {
      _candidate.write(character);
      _closingCharacter = character == '['
          ? ']'
          : (character == '(' ? ')' : '*');
      _state = _PerformanceTagFilterState.candidate;
      return;
    }
    visible.write(character);
  }

  void _consumeCandidate(
    String character,
    StringBuffer visible,
    List<_PerformanceTag> tags,
  ) {
    if (character != _closingCharacter) {
      _candidate.write(character);
      final candidate = _candidate.toString();
      if (candidate.runes.length > _performanceTagPrefix.length + 40 ||
          character == '\n' ||
          character == '\r') {
        _candidate.clear();
        _state = _PerformanceTagFilterState.discard;
      }
      return;
    }

    final candidate = _candidate.toString();
    _candidate.clear();
    _state = _PerformanceTagFilterState.normal;
    final opening = candidate.isEmpty ? '' : candidate[0];
    final sourceContent =
        opening == '[' && candidate.startsWith(_performanceTagPrefix)
        ? candidate.substring(_performanceTagPrefix.length)
        : null;
    final content = sourceContent ?? candidate.substring(1);
    final hasNestedOpening =
        (opening == '[' && candidate.indexOf('[', 1) >= 0) ||
        (opening == '(' && candidate.indexOf('(', 1) >= 0);
    final valid = switch (opening) {
      '[' => _isValidPerformanceTagContent(content),
      '(' || '*' => _isParentheticalPerformanceTag(content),
      _ => false,
    };
    final malformedPerformanceTag =
        opening == '[' &&
        sourceContent == null &&
        !valid &&
        _looksLikeMalformedPerformanceTag(content);
    if (valid || malformedPerformanceTag) {
      final tagContent = valid
          ? content.trim()
          : _cleanMalformedPerformanceTag(content);
      tags.add(
        _PerformanceTag(
          offset: visible.length,
          content: repairEnglishWordSpacing(tagContent),
        ),
      );
    } else if (sourceContent == null && !hasNestedOpening) {
      visible.write('$candidate$_closingCharacter');
    }
  }
}

enum _PerformanceTagFilterState { normal, candidate, discard }

class _FilteredText {
  const _FilteredText({required this.visibleText, required this.tags});

  final String visibleText;
  final List<_PerformanceTag> tags;
}

class _PerformanceTag {
  const _PerformanceTag({required this.offset, required this.content});

  final int offset;
  final String content;
}
