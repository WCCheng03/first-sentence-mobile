import 'dart:convert';

/// One provider-agnostic Server-Sent Events frame.
///
/// [event] is null when the provider omitted the `event:` field. [data] is the
/// unmodified data payload (apart from joining multiple `data:` lines with a
/// newline), so protocol adapters remain responsible for JSON interpretation.
final class LlmSseEvent {
  const LlmSseEvent(this.event, this.data);

  final String? event;
  final String data;
}

/// Decodes SSE frames without interpreting provider-specific payloads.
class LlmSseDecoder {
  const LlmSseDecoder();

  Stream<LlmSseEvent> decode(Stream<List<int>> bytes) async* {
    final dataLines = <String>[];
    String? eventName;
    var isFirstLine = true;

    final lines = bytes
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());

    await for (final rawLine in lines) {
      var line = rawLine;
      if (isFirstLine) {
        isFirstLine = false;
        if (line.startsWith('\uFEFF')) {
          line = line.substring(1);
        }
      }

      if (line.isEmpty) {
        final frame = _finishFrame(eventName, dataLines);
        eventName = null;
        dataLines.clear();
        if (frame != null) {
          yield frame;
        }
        continue;
      }

      if (line.startsWith(':')) {
        continue;
      }

      final colon = line.indexOf(':');
      final field = colon < 0 ? line : line.substring(0, colon);
      var value = colon < 0 ? '' : line.substring(colon + 1);
      if (value.startsWith(' ')) {
        value = value.substring(1);
      }

      switch (field) {
        case 'event':
          eventName = value;
        case 'data':
          dataLines.add(value);
      }
    }

    final trailing = _finishFrame(eventName, dataLines);
    if (trailing != null) {
      yield trailing;
    }
  }

  static LlmSseEvent? _finishFrame(String? eventName, List<String> dataLines) {
    if (dataLines.isEmpty) {
      return null;
    }
    return LlmSseEvent(eventName, dataLines.join('\n'));
  }
}
