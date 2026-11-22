import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

List<LearningValidationError> decodeErrors(Object? raw) {
  try {
    const WordExtractionDecoder().decode(raw);
  } on LearningFormatException catch (error) {
    return error.errors;
  }
  throw StateError('Expected decoding to fail.');
}

void expectError(
  List<LearningValidationError> errors, {
  required String path,
  required String message,
}) {
  expect(
    errors.any((error) => error.path == path && error.message == message),
    isTrue,
    reason:
        'Expected $path: $message in ${errors.map((error) => error.toString())}',
  );
}

Map<String, Object?> validExtractionMap({List<Object?>? words}) {
  return <String, Object?>{
    'title': '  旅行英语   包  ',
    'description': '从旅行资料生成的英语学习包',
    'language': <String, Object?>{
      'code': ' EN ',
      'name': '英语',
      'nativeName': 'English',
    },
    'words':
        words ??
        <Object?>[
          <String, Object?>{
            'headword': 'commute',
            'senseHint': '通勤；往返于工作地点',
            'formHint': 'commutes',
          },
          <String, Object?>{
            'headword': 'reservation',
            'senseHint': '预订',
            'formHint': null,
          },
        ],
  };
}

List<Object?> wordMapsWithCount(int count) {
  return List<Object?>.generate(count, (index) {
    return <String, Object?>{
      'headword': 'word$index',
      'senseHint': null,
      'formHint': null,
    };
  });
}

void main() {
  group('WordExtractionDecoder', () {
    test('decoder accepts a populated extraction', () {
      final extraction = const WordExtractionDecoder().decode(
        validExtractionMap(),
      );

      expect(extraction.title, '旅行英语 包');
      expect(extraction.description, '从旅行资料生成的英语学习包');
      expect(extraction.language.code, 'en');
      expect(extraction.language.name, '英语');
      expect(extraction.language.nativeName, 'English');
      expect(extraction.words, hasLength(2));
      expect(extraction.words.first.headword, 'commute');
      expect(extraction.words.first.senseHint, '通勤；往返于工作地点');
      expect(extraction.words.first.formHint, 'commutes');
      expect(extraction.words.last.senseHint, '预订');
      expect(extraction.words.last.formHint, isNull);
    });

    test('decoder normalizes the language code', () {
      final extraction = const WordExtractionDecoder().decode(
        validExtractionMap(),
      );

      expect(extraction.language.code, 'en');
    });

    test('decoder accepts zero words', () {
      final extraction = const WordExtractionDecoder().decode(
        validExtractionMap(words: <Object?>[]),
      );

      expect(extraction.words, isEmpty);
    });

    test('decoder accepts exactly 20 words', () {
      final extraction = const WordExtractionDecoder().decode(
        validExtractionMap(words: wordMapsWithCount(20)),
      );

      expect(extraction.words, hasLength(20));
    });

    test('decoder rejects more than 20 words', () {
      final errors = decodeErrors(
        validExtractionMap(words: wordMapsWithCount(21)),
      );

      expectError(
        errors,
        path: 'words',
        message: 'Must contain at most 20 words.',
      );
    });

    test('decoder rejects an unknown root field', () {
      final json = validExtractionMap()..['schemaVersion'] = 1;

      final errors = decodeErrors(json);

      expectError(errors, path: 'schemaVersion', message: 'Unknown field.');
    });

    test('decoder rejects an unknown word field', () {
      final json = validExtractionMap();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      word['reading'] = '/kəmjuːt/';

      final errors = decodeErrors(json);

      expectError(errors, path: 'words[0].reading', message: 'Unknown field.');
    });

    test('decoder rejects an empty headword', () {
      final json = validExtractionMap();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      word['headword'] = '   ';

      final errors = decodeErrors(json);

      expectError(
        errors,
        path: 'words[0].headword',
        message: 'Must not be empty.',
      );
    });

    test('decoder rejects empty senseHint and formHint strings', () {
      final json = validExtractionMap();
      final word =
          (json['words']! as List<Object?>).first as Map<String, Object?>;
      word['senseHint'] = '';
      word['formHint'] = '   ';

      final errors = decodeErrors(json);

      expect(
        errors.where((error) => error.message == 'Must not be empty.'),
        hasLength(2),
      );
    });

    test('decoder decodes a fenced JSON string', () {
      final raw =
          '''```json
${jsonEncode(validExtractionMap())}
```''';

      final extraction = const WordExtractionDecoder().decode(raw);

      expect(extraction.words, hasLength(2));
    });

    test('decoder normalizes title and description whitespace', () {
      final extraction = const WordExtractionDecoder().decode(
        validExtractionMap(),
      );

      expect(extraction.title, '旅行英语 包');
    });

    test('decoder rejects an invalid language code', () {
      final json = validExtractionMap();
      (json['language']! as Map<String, Object?>)['code'] = 'not a code';

      final errors = decodeErrors(json);

      expectError(
        errors,
        path: 'language.code',
        message: 'Must be a valid language code.',
      );
    });
  });
}
