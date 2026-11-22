import 'dart:math' as math;

import 'learning_generation_errors.dart';
import 'learning_material_limits.dart';

/// One contiguous unit of source text sent through learning generation.
class LearningMaterialChunk {
  const LearningMaterialChunk({required this.index, required this.text});

  final int index;
  final String text;
}

/// Splits normalized learning material into overlapping text chunks.
class LearningMaterialChunker {
  static const int maxChunks = 200;

  const LearningMaterialChunker({
    this.targetChars = 6000,
    this.maxChars = 8000,
    this.overlapChars = 600,
  }) : assert(targetChars > 0),
       assert(maxChars >= targetChars),
       assert(overlapChars >= 0);

  final int targetChars;
  final int maxChars;
  final int overlapChars;

  /// Returns empty chunks for empty input and rejects excessive source text.
  List<LearningMaterialChunk> chunk(String text) {
    if (text.length > maxLearningMaterialCharacters) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.textTooLong,
      );
    }
    if (text.trim().isEmpty) {
      return const <LearningMaterialChunk>[];
    }

    final chunks = <LearningMaterialChunk>[];
    final effectiveOverlap = overlapChars < targetChars ? overlapChars : 0;
    var start = 0;

    while (start < text.length) {
      final idealEnd = math.min(start + targetChars, text.length);
      final end = idealEnd == text.length
          ? text.length
          : _findPreferredEnd(
              text,
              start: start,
              idealEnd: idealEnd,
              overlap: effectiveOverlap,
            );

      chunks.add(
        LearningMaterialChunk(
          index: chunks.length,
          text: text.substring(start, end),
        ),
      );
      if (chunks.length > maxChunks) {
        throw LearningGenerationException(
          LearningGenerationFailureKind.textTooLong,
        );
      }
      if (end >= text.length) {
        break;
      }

      final proposedStart = math.max(start + 1, end - effectiveOverlap);
      start = _alignToWordBoundary(
        text,
        proposedStart: proposedStart,
        limit: end,
        maxShift: effectiveOverlap,
      );
    }

    return List<LearningMaterialChunk>.unmodifiable(chunks);
  }

  int _findPreferredEnd(
    String text, {
    required int start,
    required int idealEnd,
    required int overlap,
  }) {
    final lowerBound = math.max(start + 1, idealEnd - overlap);
    final upperBound = math.min(text.length, start + maxChars);

    final paragraphEnd = _nearestBoundary(
      text,
      lowerBound: lowerBound,
      ideal: idealEnd,
      upperBound: upperBound,
      isBoundaryAt: (index) => text.startsWith('\n\n', index),
      boundaryWidth: 2,
    );
    if (paragraphEnd != null) {
      return paragraphEnd;
    }

    final sentenceEnd = _nearestBoundary(
      text,
      lowerBound: lowerBound,
      ideal: idealEnd,
      upperBound: upperBound,
      isBoundaryAt: (index) => _isSentenceBoundaryAt(text, index),
      boundaryWidth: 1,
    );
    if (sentenceEnd != null) {
      return sentenceEnd;
    }

    final wordEnd = _nearestBoundary(
      text,
      lowerBound: lowerBound,
      ideal: idealEnd,
      upperBound: upperBound,
      isBoundaryAt: (index) => _isWhitespace(text.codeUnitAt(index)),
      boundaryWidth: 1,
    );
    return wordEnd ?? idealEnd;
  }

  int? _nearestBoundary(
    String text, {
    required int lowerBound,
    required int ideal,
    required int upperBound,
    required bool Function(int index) isBoundaryAt,
    required int boundaryWidth,
  }) {
    int? bestEnd;
    var bestDistance = 1 << 62;

    final firstStart = lowerBound - boundaryWidth + 1;
    final lastStart = upperBound - boundaryWidth;
    for (var index = firstStart; index <= lastStart; index++) {
      if (index < 0 || index >= text.length || !isBoundaryAt(index)) {
        continue;
      }
      final candidateEnd = index + boundaryWidth;
      final distance = (candidateEnd - ideal).abs();
      if (distance < bestDistance ||
          (distance == bestDistance &&
              bestEnd != null &&
              candidateEnd < bestEnd)) {
        bestEnd = candidateEnd;
        bestDistance = distance;
      }
    }
    return bestEnd;
  }

  int _alignToWordBoundary(
    String text, {
    required int proposedStart,
    required int limit,
    required int maxShift,
  }) {
    if (proposedStart <= 0 ||
        proposedStart >= limit ||
        !_isWordCharacter(text.codeUnitAt(proposedStart - 1)) ||
        !_isWordCharacter(text.codeUnitAt(proposedStart))) {
      return proposedStart;
    }

    final shiftLimit = math.min(limit, proposedStart + maxShift);
    var cursor = proposedStart;
    while (cursor < shiftLimit && _isWordCharacter(text.codeUnitAt(cursor))) {
      cursor++;
    }
    if (cursor >= limit || _isWordCharacter(text.codeUnitAt(cursor))) {
      // A token longer than the overlap window cannot be avoided without
      // discarding the promised overlap.
      return proposedStart;
    }
    while (cursor < limit && _isWhitespace(text.codeUnitAt(cursor))) {
      cursor++;
    }
    return cursor < limit ? cursor : proposedStart;
  }

  static const Set<String> _unconditionalSentenceEndCharacters = {
    '。',
    '！',
    '？',
  };

  static const Set<String> _spacedSentenceEndCharacters = {'.', '!', '?'};

  static bool _isSentenceBoundaryAt(String text, int index) {
    final character = text[index];
    if (_unconditionalSentenceEndCharacters.contains(character)) {
      return true;
    }
    if (!_spacedSentenceEndCharacters.contains(character)) {
      return false;
    }
    final nextIndex = index + 1;
    return nextIndex == text.length ||
        _isWhitespace(text.codeUnitAt(nextIndex));
  }

  static bool _isWhitespace(int codeUnit) =>
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D;

  static bool _isWordCharacter(int codeUnit) {
    return (codeUnit >= 0x30 && codeUnit <= 0x39) ||
        (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
        (codeUnit >= 0x61 && codeUnit <= 0x7A) ||
        codeUnit == 0x5F ||
        codeUnit == 0x27;
  }
}
