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
  /// 1. A bare JSON object, optionally wrapped in a single Markdown code
  ///    fence, with no other non-whitespace text around it.
  /// 2. The same shape after removing `<think>...</think>` blocks.
  /// 3. When `<think>` tags are present but the above still fails, the first
  ///    balanced JSON object found anywhere in the raw text (for example the
  ///    answer embedded inside a think block or fenced after stray prose).
  ///
  /// Prose-wrapped JSON without any `<think>` tag is still rejected.
  Map<String, Object?>? parse(String raw) {
    final trimmed = raw.trim();
    final direct = _decodeObject(_stripMarkdownFence(trimmed));
    if (direct != null) {
      return direct;
    }
    if (!RegExp('<think>', caseSensitive: false).hasMatch(trimmed)) {
      return null;
    }

    final stripped = trimmed.replaceAll(_thinkBlock, '').trim();
    final fromStripped = _decodeObject(_stripMarkdownFence(stripped));
    if (fromStripped != null) {
      return fromStripped;
    }

    // The model kept its answer inside a think block (or interleaved it with
    // reasoning), so scan the original text for the first complete object.
    return _firstEmbeddedObject(trimmed);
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

  /// Scans [raw] for the first balanced `{...}` object, ignoring braces and
  /// quotes inside JSON strings, and returns it decoded. Candidates that fail
  /// to decode are skipped so scanning can continue past them.
  Map<String, Object?>? _firstEmbeddedObject(String raw) {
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
          final value = _decodeObject(raw.substring(start, i + 1));
          if (value != null) {
            return value;
          }
          start = -1;
        }
      }
    }
    return null;
  }
}
