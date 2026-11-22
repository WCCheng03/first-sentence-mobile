import 'dart:convert';

import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'word_extraction_models.dart';

const Set<String> _rootFields = {'title', 'description', 'language', 'words'};
const Set<String> _languageFields = {'code', 'name', 'nativeName'};
const Set<String> _wordFields = {'headword', 'senseHint', 'formHint'};

final RegExp _languageCodePattern = RegExp(
  r'^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$',
);
final RegExp _fencedJsonPattern = RegExp(
  r'^```(?:json)?\s*([\s\S]*?)\s*```$',
  caseSensitive: false,
);

/// Typed marker for extraction output that is not a JSON object.
class InvalidWordExtractionJsonException extends LearningFormatException {
  const InvalidWordExtractionJsonException(super.errors);
}

/// Strictly decodes model output into one strongly typed word extraction.
///
/// The decoder accepts either a JSON string or a map. JSON strings may be
/// wrapped in one Markdown code fence, but the decoded root must be an object.
/// Any shape, range or field violation is reported through a
/// [LearningFormatException].
class WordExtractionDecoder {
  const WordExtractionDecoder();

  WordExtraction decode(Object? raw) {
    final root = _readRoot(raw);
    return _WordExtractionValidator(root).validate();
  }

  Map<String, Object?> _readRoot(Object? raw) {
    if (raw is Map) {
      return _asStringKeyedMap(raw);
    }
    if (raw is! String) {
      throw const InvalidWordExtractionJsonException([
        LearningValidationError(
          path: r'$',
          message: 'The word extraction must be a JSON object or JSON string.',
        ),
      ]);
    }

    var source = raw.trim();
    final fenced = _fencedJsonPattern.firstMatch(source);
    if (fenced != null) {
      source = fenced.group(1)!.trim();
    }

    Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException {
      throw const InvalidWordExtractionJsonException([
        LearningValidationError(
          path: r'$',
          message: 'The word extraction is not valid JSON.',
        ),
      ]);
    }
    if (decoded is! Map) {
      throw const InvalidWordExtractionJsonException([
        LearningValidationError(
          path: r'$',
          message: 'The word extraction root must be a JSON object.',
        ),
      ]);
    }
    return _asStringKeyedMap(decoded);
  }
}

class _WordExtractionValidator {
  _WordExtractionValidator(this.root);

  final Map<String, Object?> root;
  final List<LearningValidationError> errors = [];

  WordExtraction validate() {
    _checkAllowedFields(root, _rootFields, '');

    final title = _requiredText(root, 'title', 'title');
    final description = _requiredText(root, 'description', 'description');
    final language = _parseLanguage(
      root['language'],
      'language',
      present: root.containsKey('language'),
    );
    final rawWords = _requiredList(root, 'words', 'words');
    final words = rawWords == null ? null : _parseWords(rawWords);

    if (errors.isNotEmpty) {
      throw LearningFormatException(
        List<LearningValidationError>.unmodifiable(errors),
      );
    }
    return WordExtraction(
      title: normalizeDisplayText(title!),
      description: normalizeDisplayText(description!),
      language: language,
      words: List<ExtractedWord>.unmodifiable(words!),
    );
  }

  LearningLanguage _parseLanguage(
    Object? raw,
    String path, {
    required bool present,
  }) {
    if (!present) {
      _error(path, 'Is required.');
      return const LearningLanguage(code: '', name: '');
    }
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return const LearningLanguage(code: '', name: '');
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _languageFields, path);

    final rawCode = _requiredText(map, 'code', _field(path, 'code'));
    final code = rawCode == null ? null : normalizeLanguageCode(rawCode);
    if (code != null && !_languageCodePattern.hasMatch(code)) {
      _error(_field(path, 'code'), 'Must be a valid language code.');
    }
    final name = _requiredText(map, 'name', _field(path, 'name'));
    final nativeName = _optionalText(
      map,
      'nativeName',
      _field(path, 'nativeName'),
    );

    return LearningLanguage(
      code: code ?? '',
      name: name == null ? '' : normalizeDisplayText(name),
      nativeName: nativeName == null ? null : normalizeDisplayText(nativeName),
    );
  }

  List<ExtractedWord> _parseWords(List<Object?> rawWords) {
    if (rawWords.length > maxExtractedWordsPerChunk) {
      _error('words', 'Must contain at most $maxExtractedWordsPerChunk words.');
    }
    final words = <ExtractedWord>[];
    for (var index = 0; index < rawWords.length; index++) {
      final path = 'words[$index]';
      final word = _parseWord(rawWords[index], path);
      if (word != null) {
        words.add(word);
      }
    }
    return words;
  }

  ExtractedWord? _parseWord(Object? raw, String path) {
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _wordFields, path);

    final headword = _requiredText(map, 'headword', _field(path, 'headword'));
    final senseHint = _optionalText(
      map,
      'senseHint',
      _field(path, 'senseHint'),
    );
    final formHint = _optionalText(map, 'formHint', _field(path, 'formHint'));

    return ExtractedWord(
      headword: headword == null ? '' : normalizeDisplayText(headword),
      senseHint: senseHint == null ? null : normalizeDisplayText(senseHint),
      formHint: formHint == null ? null : normalizeDisplayText(formHint),
    );
  }

  String? _requiredText(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! String) {
      _error(path, 'Must be a string.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(path, 'Must not be empty.');
      return null;
    }
    return value;
  }

  String? _optionalText(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key) || map[key] == null) {
      return null;
    }
    final value = map[key];
    if (value is! String) {
      _error(path, 'Must be a string.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(path, 'Must not be empty.');
      return null;
    }
    return value;
  }

  List<Object?>? _requiredList(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! List) {
      _error(path, 'Must be an array.');
      return null;
    }
    return value;
  }

  void _checkAllowedFields(
    Map<String, Object?> map,
    Set<String> allowed,
    String path,
  ) {
    final unknownFields =
        map.keys.where((key) => !allowed.contains(key)).toList()..sort();
    for (final field in unknownFields) {
      _error(_field(path, field), 'Unknown field.');
    }
  }

  void _error(String path, String message) {
    errors.add(LearningValidationError(path: path, message: message));
  }
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  final result = <String, Object?>{};
  for (final entry in source.entries) {
    result[entry.key.toString()] = entry.value;
  }
  return result;
}

String _field(String parent, String name) =>
    parent.isEmpty ? name : '$parent.$name';
