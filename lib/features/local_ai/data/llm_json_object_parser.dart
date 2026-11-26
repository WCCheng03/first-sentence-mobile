import 'dart:convert';

/// Extracts a JSON object from a provider response.
class LlmJsonObjectParser {
  const LlmJsonObjectParser();

  /// Returns a JSON object, or null for arrays, scalars and invalid JSON.
  ///
  /// Tolerated shapes, in order:
  /// 1. A leading BOM and surrounding whitespace are ignored.
  /// 2. A bare JSON object, optionally wrapped in a single Markdown code
  ///    fence, with no other non-whitespace text around it.
  /// 3. The highest-scoring balanced JSON object found anywhere else in the
  ///    raw text, including prose and think blocks, using [expectedRootKeys].
  ///    Equal scores select the later object.
  Map<String, Object?>? parse(
    String raw, {
    Set<String> expectedRootKeys = const {},
  }) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('\uFEFF')) {
      cleaned = cleaned.substring(1).trim();
    }
    final direct = _decodeObject(_stripMarkdownFence(cleaned));
    if (direct != null &&
        (expectedRootKeys.isEmpty ||
            _expectedKeyScore(direct, expectedRootKeys) > 0)) {
      return direct;
    }

    return _bestEmbeddedObject(cleaned, expectedRootKeys);
  }

  Map<String, Object?>? _decodeObject(String? candidate) {
    if (candidate == null) {
      return null;
    }
    try {
      final decoded = jsonDecode(candidate);
      if (decoded is! Map) {
        return null;
      }
      final value = <String, Object?>{};
      for (final entry in decoded.entries) {
        final key = entry.key;
        if (key is! String) {
          return null;
        }
        value[key] = entry.value;
      }
      return value;
    } catch (_) {
      return null;
    }
  }

  String? _stripMarkdownFence(String raw) {
    if (!raw.startsWith('```')) {
      return raw;
    }

    final openingEnd = raw.indexOf('\n');
    if (openingEnd < 0) {
      return null;
    }
    final opening = raw.substring(0, openingEnd).trim();
    if (!RegExp(r'^```[A-Za-z0-9_-]*$').hasMatch(opening)) {
      return null;
    }

    final closingStart = raw.lastIndexOf('```');
    if (closingStart <= openingEnd ||
        raw.substring(closingStart + 3).trim().isNotEmpty) {
      return null;
    }
    return raw.substring(openingEnd + 1, closingStart).trim();
  }

  /// Scores every decoded candidate in [raw] and returns the best one.
  Map<String, Object?>? _bestEmbeddedObject(
    String raw,
    Set<String> expectedRootKeys,
  ) {
    Map<String, Object?>? best;
    var bestScore = -1;
    final hasExpectedKeys = expectedRootKeys.isNotEmpty;
    for (final candidate in _decodeEmbeddedObjects(
      raw,
      includeNested: hasExpectedKeys,
    )) {
      final score = _expectedKeyScore(candidate.value, expectedRootKeys);
      if (hasExpectedKeys && score == 0) {
        continue;
      }
      if (score >= bestScore) {
        best = candidate.value;
        bestScore = score;
      }
    }
    return best;
  }

  /// Decodes balanced `{...}` objects in [raw], each with its own string
  /// state. A nested candidate is kept only when its enclosing candidate
  /// cannot be decoded, so a malformed object cannot hide a valid one.
  List<_ObjectCandidate> _decodeEmbeddedObjects(
    String raw, {
    bool includeNested = false,
  }) {
    final candidates = <_ObjectCandidate>[];
    for (var start = 0; start < raw.length; start++) {
      if (raw[start] != '{') {
        continue;
      }
      var depth = 0;
      var inString = false;
      var escaped = false;
      for (var i = start; i < raw.length; i++) {
        final char = raw[i];
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (char == r'\') {
            escaped = true;
          } else if (char == '"') {
            inString = false;
          }
          continue;
        }
        if (char == '"') {
          inString = true;
        } else if (char == '{') {
          depth++;
        } else if (char == '}') {
          depth--;
          if (depth == 0) {
            final value = _decodeObject(raw.substring(start, i + 1));
            if (value != null) {
              candidates.add(_ObjectCandidate(start, i + 1, value));
            }
            break;
          }
        }
      }
    }

    if (includeNested) {
      return candidates;
    }
    final topLevel = <_ObjectCandidate>[];
    for (final candidate in candidates) {
      final nested = topLevel.any(
        (accepted) =>
            accepted.start < candidate.start && accepted.end >= candidate.end,
      );
      if (!nested) {
        topLevel.add(candidate);
      }
    }
    return topLevel;
  }

  int _expectedKeyScore(
    Map<String, Object?> candidate,
    Set<String> expectedRootKeys,
  ) {
    var score = 0;
    for (final key in expectedRootKeys) {
      if (candidate.containsKey(key)) {
        score++;
      }
    }
    return score;
  }
}

class _ObjectCandidate {
  const _ObjectCandidate(this.start, this.end, this.value);

  final int start;
  final int end;
  final Map<String, Object?> value;
}
