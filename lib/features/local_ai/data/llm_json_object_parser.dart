import 'dart:convert';

/// Extracts a JSON object from a provider response.
class LlmJsonObjectParser {
  const LlmJsonObjectParser();

  /// Reasoning-model tags such as `<think>...</think>` may wrap or precede
  /// the answer. They are only stripped when the raw text cannot be decoded
  /// as-is, so valid JSON that legitimately contains a `<think>` literal is
  /// never corrupted.
  static final RegExp _thinkBlock = RegExp(
    r'<think>[\s\S]*?</think>',
    caseSensitive: false,
  );

  /// Returns a JSON object, or null for arrays, scalars and invalid JSON.
  ///
  /// Tolerated shapes, in order:
  /// 1. A leading BOM and surrounding whitespace are ignored.
  /// 2. A bare JSON object, optionally wrapped in a single Markdown code
  ///    fence, with no other non-whitespace text around it.
  /// 3. The same shape after removing `<think>...</think>` blocks.
  /// 4. The highest-scoring balanced JSON object found anywhere else in the
  ///    text, using [expectedRootKeys]. Equal scores select the later object.
  ///
  Map<String, Object?>? parse(
    String raw, {
    Set<String> expectedRootKeys = const {},
  }) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('\uFEFF')) {
      cleaned = cleaned.substring(1).trim();
    }
    final direct = _decodeObject(_stripMarkdownFence(cleaned));
    if (direct != null) {
      return direct;
    }

    final stripped = cleaned.replaceAll(_thinkBlock, '').trim();
    if (stripped != cleaned) {
      final fromStripped = _decodeObject(_stripMarkdownFence(stripped));
      if (fromStripped != null) {
        return fromStripped;
      }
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

  /// Scans [raw] for balanced `{...}` objects, ignoring braces and quotes
  /// inside JSON strings. Candidates that fail to decode are skipped so
  /// scanning can continue past them.
  Map<String, Object?>? _bestEmbeddedObject(
    String raw,
    Set<String> expectedRootKeys,
  ) {
    Map<String, Object?>? best;
    var bestScore = -1;
    var depth = 0;
    var inString = false;
    var escaped = false;
    var start = -1;
    for (var i = 0; i < raw.length; i++) {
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
        if (depth == 0) {
          start = i;
        }
        depth++;
      } else if (char == '}') {
        if (depth == 0) {
          continue;
        }
        depth--;
        if (depth == 0 && start >= 0) {
          final candidate = _decodeObject(raw.substring(start, i + 1));
          if (candidate != null) {
            final score = _expectedKeyScore(candidate, expectedRootKeys);
            if (score >= bestScore) {
              best = candidate;
              bestScore = score;
            }
          }
          start = -1;
        }
      }
    }
    return best;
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
