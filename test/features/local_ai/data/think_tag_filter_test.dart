import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/think_tag_filter.dart';

/// Feeds [raw] to a fresh filter in chunks of [size] characters, the way SSE
/// deltas split unpredictably, and joins everything the filter emits.
String streamed(String raw, {int size = 3}) {
  final filter = ThinkTagFilter();
  final out = StringBuffer();
  for (var i = 0; i < raw.length; i += size) {
    out.write(
      filter.push(
        raw.substring(i, i + size > raw.length ? raw.length : i + size),
      ),
    );
  }
  out.write(filter.flush());
  return out.toString();
}

void main() {
  group('ThinkTagFilter.strip', () {
    test('removes closed think blocks and leading whitespace', () {
      const raw = '<think>reasoning.</think>\nHi! How is it going?';
      expect(ThinkTagFilter.strip(raw), 'Hi! How is it going?');
    });

    test('cuts an unterminated think block', () {
      expect(ThinkTagFilter.strip('<think>still reasoning'), '');
      expect(ThinkTagFilter.strip('Hi <think>oops</think> there'), 'Hi  there');
    });
  });

  group('ThinkTagFilter streaming', () {
    test('passes plain replies through untouched', () {
      const raw = 'Hello there!';
      expect(streamed(raw), raw);
    });

    test('strips the mimo think block from the user example', () {
      const raw =
          '<think>The user just said "hi". I should respond '
          'warmly.</think>\nHi! How\'s it going?';
      expect(streamed(raw), "Hi! How's it going?");
      expect(streamed(raw, size: 1), "Hi! How's it going?");
      expect(streamed(raw, size: 7), "Hi! How's it going?");
      expect(streamed(raw, size: 100), "Hi! How's it going?");
    });

    test('keeps a tag split across deltas recognizable', () {
      const raw = '<thi';
      // Opening tag arrives split; nothing visible yet.
      expect(ThinkTagFilter().push(raw), '');
      final filter = ThinkTagFilter()..push('<thi');
      expect(filter.push('nk>secret reasoning</thi'), '');
      expect(filter.push('nk>'), '');
      expect(filter.push('Answer!'), 'Answer!');
    });

    test('emits a held literal partial tag at end of stream', () {
      final filter = ThinkTagFilter();
      expect(filter.push('I <3 you'), 'I <3 you');
      final held = ThinkTagFilter();
      expect(held.push('a <t'), 'a ');
      expect(held.flush(), '<t');
    });

    test('keeps literal angle brackets that are not tags', () {
      const raw = 'compare a<b and c < x';
      expect(streamed(raw), raw);
    });

    test('drops a stray close tag without an open block', () {
      expect(streamed('</think>ok'), 'ok');
    });

    test('yields nothing for reasoning-only replies', () {
      final filter = ThinkTagFilter();
      expect(filter.push('<think>all reasoning'), '');
      expect(filter.flush(), '');
    });

    test('trims whitespace after the think block only once', () {
      const raw = '<think>r</think>\n\n\nAnswer';
      expect(streamed(raw), 'Answer');
    });
  });
}
