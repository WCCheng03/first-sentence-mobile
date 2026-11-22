/// Strips reasoning-model `<think>...</think>` blocks from reply text.
///
/// The mimo endpoint returns the visible answer after a `<think>` block inside
/// the same `content` field. This filter removes those blocks from both whole
/// replies ([strip]) and incremental SSE deltas ([push]/[flush]), so chat UIs,
/// summaries, TTS pipelines and scene designers never see the reasoning.
class ThinkTagFilter {
  static const String _open = '<think>';
  static const String _close = '</think>';

  String _buffer = '';
  bool _insideThink = false;
  bool _trimNext = false;

  /// Removes every `<think>...</think>` block and trims the leading
  /// whitespace left behind, for non-streamed replies. An unterminated
  /// `<think>` block means the reply never got past reasoning, so everything
  /// from the opening tag on is dropped.
  static String strip(String raw) {
    var text = raw.replaceAll(
      RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
      '',
    );
    final openIndex = text.toLowerCase().indexOf(_open);
    if (openIndex >= 0) {
      text = text.substring(0, openIndex);
    }
    return text.trimLeft();
  }

  /// Feeds one streamed delta and returns the visible text it produced.
  /// Holds back a trailing partial tag (for example `<thi`) until the next
  /// delta proves whether it is a tag or a literal `<`.
  String push(String delta) {
    _buffer += delta;
    final out = StringBuffer();
    while (true) {
      if (_insideThink) {
        final closeIndex = _buffer.toLowerCase().indexOf(_close);
        if (closeIndex < 0) {
          // Drop the reasoning text but retain a trailing partial `</think>`
          // so a tag split across deltas is still recognized.
          _drop(_buffer.length - _heldTailLength(_close));
          break;
        }
        _drop(closeIndex + _close.length);
        _insideThink = false;
        _trimNext = true;
        continue;
      }

      if (_trimNext) {
        // The whitespace after a think block may arrive in a later delta,
        // so trim once when the first visible character shows up.
        final match = RegExp(r'^[ \t\r\n]+').firstMatch(_buffer);
        if (match != null) {
          _drop(match.end);
        }
        if (_buffer.isEmpty) {
          break;
        }
        _trimNext = false;
      }

      final ltIndex = _buffer.indexOf('<');
      if (ltIndex < 0) {
        out.write(_takeAll());
        break;
      }
      if (ltIndex > 0) {
        out.write(_take(ltIndex));
        continue;
      }

      // The buffer starts with '<': decide whether it begins a known tag.
      final openMatch = _tagMatch(_open);
      if (openMatch == _TagMatch.full) {
        _drop(_open.length);
        _insideThink = true;
        continue;
      }
      if (openMatch == _TagMatch.partial ||
          _tagMatch(_close) == _TagMatch.partial) {
        // Ambiguous prefix; wait for more data before deciding.
        break;
      }
      if (_tagMatch(_close) == _TagMatch.full) {
        // Stray close tag without an open block: drop it.
        _drop(_close.length);
        continue;
      }
      out.write(_take(1));
    }
    return out.toString();
  }

  /// Flushes the held-back tail when the stream ends. A still-open think
  /// block yields nothing; a held literal partial tag is emitted as-is.
  String flush() {
    if (_insideThink) {
      _buffer = '';
      return '';
    }
    if (_trimNext) {
      final match = RegExp(r'^[ \t\r\n]+').firstMatch(_buffer);
      if (match != null) {
        _drop(match.end);
      }
    }
    return _takeAll();
  }

  /// Length of the trailing suffix that could still grow into [tag]. Prevents
  /// missing a `</think>` whose bytes arrive across several deltas.
  int _heldTailLength(String tag) {
    final lower = _buffer.toLowerCase();
    final maxKeep = tag.length - 1 < lower.length
        ? tag.length - 1
        : lower.length;
    for (var keep = maxKeep; keep >= 1; keep--) {
      if (lower.endsWith(tag.substring(0, keep))) {
        return keep;
      }
    }
    return 0;
  }

  _TagMatch _tagMatch(String tag) {
    final lower = _buffer;
    if (lower.startsWith(tag)) {
      return _TagMatch.full;
    }
    if (lower.length < tag.length && tag.startsWith(lower)) {
      return _TagMatch.partial;
    }
    return _TagMatch.none;
  }

  String _take(int count) {
    final part = _buffer.substring(0, count);
    _drop(count);
    return part;
  }

  String _takeAll() {
    final part = _buffer;
    _buffer = '';
    return part;
  }

  void _drop(int count) {
    if (count <= 0) {
      return;
    }
    _buffer = _buffer.substring(count);
  }
}

enum _TagMatch { full, partial, none }
