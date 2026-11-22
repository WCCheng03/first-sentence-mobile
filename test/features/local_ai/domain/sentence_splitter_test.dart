import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/sentence_splitter.dart';

void main() {
  test('segments retain the raw text needed for the visible message', () {
    final splitter = StreamingSentenceSplitter();
    final segments = [
      ...splitter.addSegments('First line\nSecond **sentence**. Tail'),
      ...splitter.finishSegments(),
    ];

    expect(
      segments.map((segment) => segment.rawText).join(),
      'First line\nSecond **sentence**. Tail',
    );
    expect(segments.map((segment) => segment.speechText).toList(), [
      'First line',
      'Second sentence.',
      'Tail',
    ]);
  });
  test('Chinese terminal punctuation emits complete sentences', () {
    final splitter = StreamingSentenceSplitter();
    expect(splitter.add('你好。今天'), ['你好。']);
    expect(splitter.add('好吗？'), ['今天好吗？']);
    expect(splitter.finish(), isEmpty);
  });

  test('English period waits for the following character', () {
    final splitter = StreamingSentenceSplitter();
    expect(splitter.add('Hello.'), isEmpty);
    expect(splitter.add(' Next'), ['Hello.']);
  });

  test('decimal and common abbreviation do not split', () {
    final splitter = StreamingSentenceSplitter();
    final emitted = [
      ...splitter.add('Pi is 3.14 and Mr.'),
      ...splitter.add(' Smith is here. Done.'),
      ...splitter.finish(),
    ];
    expect(emitted, ['Pi is 3.14 and Mr. Smith is here.', 'Done.']);
  });

  test('newline emits and EOF flushes a non-empty tail', () {
    final a = StreamingSentenceSplitter();
    expect(a.add('line one\nline two'), ['line one']);
    expect(a.finish(), ['line two']);
    expect(a.finish(), isEmpty);
  });

  test('speech cleaner strips Markdown but keeps words', () {
    expect(
      cleanTextForSpeech(
        '- **Hello** [there](https://x.test).\n```dart\ncode\n```',
      ),
      'Hello there.',
    );
  });

  test('punctuation-only and Markdown-only fragments are dropped', () {
    final splitter = StreamingSentenceSplitter();
    expect(splitter.add('---\n'), isEmpty);
    expect(splitter.finish(), isEmpty);
  });

  test('multiple immediate sentences and semicolons are split', () {
    final splitter = StreamingSentenceSplitter();
    expect(splitter.add('第一句！第二句？第三句；'), ['第一句！', '第二句？', '第三句；']);
  });

  test('periods followed by closing quotes split after the quote', () {
    final splitter = StreamingSentenceSplitter();
    expect(splitter.add('He said "Hello." Next'), ['He said "Hello."']);
    expect(splitter.finish(), ['Next']);
  });

  test('e.g. and i.e. are not treated as sentence-ending abbreviations', () {
    final splitter = StreamingSentenceSplitter();
    final emitted = [
      ...splitter.add('Use e.g. this and i.e.'),
      ...splitter.add(' that. Done.'),
      ...splitter.finish(),
    ];
    expect(emitted, ['Use e.g. this and i.e. that.', 'Done.']);
  });

  test('cleaner removes headings, inline code and code fences', () {
    expect(
      cleanTextForSpeech(
        '# Title\n> quote\n`ignore()`\n1. **keep** this\n~~~\nignored\n~~~',
      ),
      'Title quote keep this',
    );
  });

  test('a period at the start of the buffer is safe and dropped', () {
    final splitter = StreamingSentenceSplitter();
    expect(splitter.add('.'), isEmpty);
    expect(splitter.add(' Hi'), isEmpty);
    expect(splitter.finish(), ['Hi']);
  });
}
