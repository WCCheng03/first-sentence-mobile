import 'package:first_sentence_mobile/features/local_ai/data/llm_json_object_parser.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LlmJsonObjectParser', () {
    test('selects the schema-shaped object after surrounding prose', () {
      const parser = LlmJsonObjectParser();
      const raw = '''
  Here is an example: {"example": true}
  Final answer:
  {"headword":"commute","definitions":["travel regularly"]}
  ''';

      final parsed = parser.parse(
        raw,
        expectedRootKeys: {'headword', 'definitions'},
      );

      expect(parsed?['headword'], 'commute');
      expect(parsed?.containsKey('example'), isFalse);
    });

    test('finds an object after unmatched prose quotes', () {
      const parser = LlmJsonObjectParser();
      const raw = 'Unclosed quote: "then {"headword":"commute"}';

      final parsed = parser.parse(raw, expectedRootKeys: {'headword'});

      expect(parsed, {'headword': 'commute'});
    });

    test('recovers from a malformed string in a failed candidate', () {
      const parser = LlmJsonObjectParser();
      const raw = '{"draft":"broken {"headword":"commute"}';

      final parsed = parser.parse(raw, expectedRootKeys: {'headword'});

      expect(parsed, {'headword': 'commute'});
    });

    test('scores think-block objects in the same candidate pass', () {
      const parser = LlmJsonObjectParser();
      const raw =
          '<think>{"headword":"inside","definitions":["travel"]}</think>\n'
          '{"headword":"outside"}';

      final parsed = parser.parse(
        raw,
        expectedRootKeys: {'headword', 'definitions'},
      );

      expect(parsed?['headword'], 'inside');
      expect(parsed?.containsKey('definitions'), isTrue);
    });

    test('strips a BOM before decoding a fenced object', () {
      const parser = LlmJsonObjectParser();

      expect(parser.parse('\uFEFF```json\n{"title":"bom"}\n```'), {
        'title': 'bom',
      });
    });

    test('prefers a candidate with more expected root keys', () {
      const parser = LlmJsonObjectParser();
      const raw =
          '{"headword":"first","definitions":[]} '
          '{"headword":"second"} '
          '{"other":true}';

      final parsed = parser.parse(
        raw,
        expectedRootKeys: {'headword', 'definitions'},
      );

      expect(parsed?['headword'], 'first');
    });

    test('keeps a schema-shaped nested object inside a decodable wrapper', () {
      const parser = LlmJsonObjectParser();
      const raw =
          '{"wrapper":{"headword":"nested","definitions":["travel"]},"note":"outer"}';

      final parsed = parser.parse(
        raw,
        expectedRootKeys: {'headword', 'definitions'},
      );

      expect(parsed, {
        'headword': 'nested',
        'definitions': ['travel'],
      });
    });

    test(
      'does not return a score-zero candidate when root keys are expected',
      () {
        const parser = LlmJsonObjectParser();
        const raw = '{"other":true} {"another":false}';

        expect(parser.parse(raw, expectedRootKeys: {'headword'}), isNull);
      },
    );

    test('breaks equal candidate scores by selecting the later object', () {
      const parser = LlmJsonObjectParser();
      const raw = '{"headword":"first"} {"headword":"second"}';

      final parsed = parser.parse(raw, expectedRootKeys: {'headword'});

      expect(parsed?['headword'], 'second');
    });

    test('parses plain and fenced JSON objects', () {
      const parser = LlmJsonObjectParser();
      expect(parser.parse('  {"title":"plain"}  '), {'title': 'plain'});
      expect(parser.parse('```json\n{"title":"fenced"}\n```'), {
        'title': 'fenced',
      });
    });

    test('extracts JSON after think blocks', () {
      const parser = LlmJsonObjectParser();
      expect(parser.parse('<think>Let me think.</think>{"title":"bare"}'), {
        'title': 'bare',
      });
      expect(
        parser.parse(
          '<think>Reasoning with {braces} and "quotes".</think>\n'
          '\n```json\n{"title":"fenced"}\n```',
        ),
        {'title': 'fenced'},
      );
      expect(
        parser.parse(
          '<think>First.</think><think>Second {"x":1}.</think>\n'
          '{"title":"plain"}',
        ),
        {'title': 'plain'},
      );
      expect(
        parser.parse('<THINK>case-insensitive</THINK>\n\n{"title":"upper"}'),
        {'title': 'upper'},
      );
    });

    test('extracts JSON embedded inside an unterminated think block', () {
      const parser = LlmJsonObjectParser();
      expect(
        parser.parse('<think>reasoning {"title":"inside"} still thinking'),
        {'title': 'inside'},
      );
      expect(parser.parse('<think>no json here</think>'), isNull);
      expect(parser.parse('<think>truncated without closing'), isNull);
    });

    test('rejects arrays, scalars, and truncated JSON', () {
      const parser = LlmJsonObjectParser();
      for (final raw in ['[]', '"value"', '42', '{"title":']) {
        expect(parser.parse(raw), isNull, reason: raw);
      }
    });
  });

  test('structured result defaults to text mode and unknown finish reason', () {
    const result = StructuredLlmResult(value: {}, rawText: '{}');

    expect(result.outputMode, StructuredOutputMode.textJson);
    expect(result.finishReason, StructuredLlmFinishReason.unknown);
  });
}
