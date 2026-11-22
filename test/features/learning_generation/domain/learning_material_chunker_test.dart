import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';

void main() {
  test('default chunk bounds keep each model request small', () {
    const chunker = LearningMaterialChunker();
    expect(chunker.targetChars, 6000);
    expect(chunker.maxChars, 8000);
    expect(chunker.overlapChars, 600);
    expect(LearningMaterialChunker.maxChunks, 200);
  });

  test('empty text returns no chunks', () {
    expect(const LearningMaterialChunker().chunk(''), isEmpty);
  });

  test('short text stays in one chunk', () {
    final chunks = const LearningMaterialChunker().chunk('one paragraph');
    expect(chunks, hasLength(1));
    expect(chunks.single.index, 0);
    expect(chunks.single.text, 'one paragraph');
  });

  test('chunker prefers paragraph boundaries', () {
    final text = List.filled(6000, 'paragraph text').join('\n\n');
    final chunks = const LearningMaterialChunker().chunk(text);
    expect(chunks.length, greaterThan(1));
    expect(chunks.every((chunk) => chunk.text.trim().isNotEmpty), isTrue);
    expect(chunks.every((chunk) => chunk.text.length <= 8000), isTrue);
    expect(chunks.first.text.endsWith('\n\n'), isTrue);
  });

  test('chunker falls back to sentence boundaries', () {
    final sentence = '${List.filled(1000, 'a').join()}. ';
    final text = List.filled(30, sentence).join();
    final chunks = const LearningMaterialChunker().chunk(text);
    expect(chunks.length, greaterThan(1));
    expect(chunks.first.text.endsWith('.'), isTrue);
  });

  test('chunker ignores decimals when detecting sentence boundaries', () {
    const chunker = LearningMaterialChunker(
      targetChars: 10,
      maxChars: 18,
      overlapChars: 2,
    );
    final chunks = chunker.chunk('abcde 12.3 fghij. klmno');

    expect(chunks, hasLength(2));
    expect(chunks.first.text, 'abcde 12.3 fghij.');
  });

  test('chunker keeps about 600 characters of overlap', () {
    final text = List.filled(30000, 'a').join();
    final chunks = const LearningMaterialChunker().chunk(text);
    expect(chunks.length, greaterThan(1));
    expect(
      chunks[1].text.startsWith(
        chunks[0].text.substring(chunks[0].text.length - 600),
      ),
      isTrue,
    );
  });

  test('chunker keeps overlap word-aligned when possible', () {
    final text = List.generate(
      10000,
      (index) => index.isEven ? 'word' : 'longer',
    ).join(' ');
    final chunks = const LearningMaterialChunker().chunk(text);
    expect(chunks.length, greaterThan(1));
    expect(chunks[1].text, matches(RegExp(r'^(word|longer) ')));
  });

  test('chunker rejects more than 1,000,000 characters', () {
    final text = List.filled(1000001, 'a').join();
    expect(
      () => const LearningMaterialChunker().chunk(text),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.textTooLong,
        ),
      ),
    );
  });

  test('chunker rejects oversized whitespace-only input', () {
    final text = List.filled(1000001, ' ').join();
    expect(
      () => const LearningMaterialChunker().chunk(text),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.textTooLong,
        ),
      ),
    );
  });

  test('chunker accepts 200 chunks and rejects 201', () {
    const chunker = LearningMaterialChunker(
      targetChars: 10,
      maxChars: 10,
      overlapChars: 0,
    );
    expect(chunker.chunk(List.filled(2000, 'a').join()), hasLength(200));
    expect(
      () => chunker.chunk(List.filled(2001, 'a').join()),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.textTooLong,
        ),
      ),
    );
  });

  test('one million characters stay within the chunk cap', () {
    const limit = 1000000;
    final buffer = StringBuffer();
    while (buffer.length + 5400 <= limit) {
      buffer
        ..write(List.filled(5398, 'a').join())
        ..write('\n\n');
    }
    if (buffer.length < limit) {
      buffer.write(List.filled(limit - buffer.length, 'a').join());
    }

    final chunks = const LearningMaterialChunker().chunk(buffer.toString());
    expect(chunks.length, lessThanOrEqualTo(LearningMaterialChunker.maxChunks));
    expect(chunks.every((chunk) => chunk.text.length <= 8000), isTrue);
  });
}
