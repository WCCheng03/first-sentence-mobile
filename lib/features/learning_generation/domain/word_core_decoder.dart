import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'word_generation_contracts.dart';

const Set<String> _coreFields = {
  'headword',
  'reading',
  'partOfSpeech',
  'definitions',
  'examples',
  'senseKey',
  'baseForm',
  'alternateForms',
};
const Set<String> _exampleFields = {'text', 'translation'};
const Set<String> _baseFormFields = {'text', 'label'};
const Set<String> _alternateFormFields = {'key', 'text', 'label'};

/// Strictly decodes one decomposed word core.
///
/// The decoder reuses the semantic rules already enforced for chunk drafts:
/// canonical sense keys, a base form matching the headword, and unique form
/// keys. It never changes [ChunkDraftDecoder] behavior.
class WordCoreDecoder {
  const WordCoreDecoder();

  WordCoreDraft decode(Object? raw) {
    final root = readWordComponentObject(raw, contractName: 'word core');
    return _WordCoreValidator(root).validate();
  }
}

class _WordCoreValidator {
  _WordCoreValidator(this.root);

  final Map<String, Object?> root;
  final List<LearningValidationError> errors = [];

  WordCoreDraft validate() {
    checkWordComponentFields(root, _coreFields, r'$', errors);

    final headword = _requiredText(root, 'headword', 'headword');
    final reading = _optionalText(root, 'reading', 'reading');
    final partOfSpeech = _optionalText(root, 'partOfSpeech', 'partOfSpeech');
    final definitions = _parseDefinitions();
    final examples = _parseExamples();
    final senseKey = _parseSenseKey();
    final baseForm = _parseBaseForm(headword);
    final alternateForms = _parseAlternateForms();

    if (errors.isNotEmpty) {
      throw LearningFormatException(
        List<LearningValidationError>.unmodifiable(errors),
      );
    }
    return WordCoreDraft(
      headword: normalizeDisplayText(headword!),
      reading: reading == null ? null : normalizeDisplayText(reading),
      partOfSpeech: partOfSpeech == null
          ? null
          : normalizeDisplayText(partOfSpeech),
      definitions: List<String>.unmodifiable(definitions),
      examples: List<LearningExample>.unmodifiable(examples),
      senseKey: senseKey!,
      baseForm: baseForm!,
      alternateForms: List<LearningForm>.unmodifiable(alternateForms),
    );
  }

  List<String> _parseDefinitions() {
    final raw = _requiredList(root, 'definitions', 'definitions');
    if (raw == null) {
      return const <String>[];
    }
    if (raw.isEmpty) {
      _error('definitions', 'Must contain at least one non-empty value.');
      return const <String>[];
    }

    final result = <String>[];
    final seen = <String>{};
    var hasEmpty = false;
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String) {
        _error('definitions[$index]', 'Must be a string.');
      } else if (value.trim().isEmpty) {
        hasEmpty = true;
      } else {
        final display = normalizeDisplayText(value);
        if (seen.add(normalizeIdentityText(display))) {
          result.add(display);
        }
      }
    }
    if (hasEmpty) {
      _error('definitions', 'Must not contain empty values.');
    }
    return result;
  }

  String? _parseSenseKey() {
    final raw = _requiredText(root, 'senseKey', 'senseKey');
    if (raw == null) {
      return null;
    }
    final normalized = normalizeDisplayText(raw);
    if (!isValidSenseKey(normalized)) {
      _error('senseKey', senseKeyRequirement);
      return null;
    }
    return normalized;
  }

  LearningForm? _parseBaseForm(String? headword) {
    const path = 'baseForm';
    if (!root.containsKey(path)) {
      _error(path, 'Is required.');
      return null;
    }
    final raw = root[path];
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    checkWordComponentFields(map, _baseFormFields, path, errors);
    final text = _requiredText(map, 'text', '$path.text');
    final label = _optionalText(map, 'label', '$path.label');
    final normalizedText = text == null ? '' : normalizeDisplayText(text);
    if (headword != null &&
        normalizeIdentityText(normalizedText) !=
            normalizeIdentityText(headword)) {
      _error(path, 'The base form text must match the headword.');
    }
    return LearningForm(
      key: 'base',
      text: normalizedText,
      label: label == null ? null : normalizeDisplayText(label),
    );
  }

  List<LearningForm> _parseAlternateForms() {
    final raw = _requiredList(root, 'alternateForms', 'alternateForms');
    if (raw == null) {
      return const <LearningForm>[];
    }

    final forms = <LearningForm>[];
    final seenKeys = <String>{'base'};
    for (var index = 0; index < raw.length; index++) {
      final path = 'alternateForms[$index]';
      final errorCount = errors.length;
      if (raw[index] is! Map) {
        _error(path, 'Must be an object.');
        continue;
      }
      final map = _asStringKeyedMap(raw[index] as Map);
      checkWordComponentFields(map, _alternateFormFields, path, errors);
      final key = _requiredText(map, 'key', '$path.key');
      if (key != null) {
        if (!isValidFormKey(key)) {
          _error('$path.key', formKeyRequirement);
        } else if (!seenKeys.add(key)) {
          _error('$path.key', 'Must be unique within the word.');
        }
      }
      final text = _requiredText(map, 'text', '$path.text');
      final label = _optionalText(map, 'label', '$path.label');
      if (errors.length == errorCount && key != null && text != null) {
        forms.add(
          LearningForm(
            key: key,
            text: normalizeDisplayText(text),
            label: label == null ? null : normalizeDisplayText(label),
          ),
        );
      }
    }
    return forms;
  }

  List<LearningExample> _parseExamples() {
    if (!root.containsKey('examples')) {
      return const <LearningExample>[];
    }
    final raw = root['examples'];
    if (raw is! List) {
      _error('examples', 'Must be an array.');
      return const <LearningExample>[];
    }

    final examples = <LearningExample>[];
    final seen = <String>{};
    for (var index = 0; index < raw.length; index++) {
      final path = 'examples[$index]';
      final errorCount = errors.length;
      if (raw[index] is! Map) {
        _error(path, 'Must be an object.');
        continue;
      }
      final map = _asStringKeyedMap(raw[index] as Map);
      checkWordComponentFields(map, _exampleFields, path, errors);
      final text = _requiredText(map, 'text', '$path.text');
      final translation = _optionalText(
        map,
        'translation',
        '$path.translation',
      );
      final normalizedText = text == null ? '' : normalizeDisplayText(text);
      final normalizedTranslation = translation == null
          ? null
          : normalizeDisplayText(translation);
      final signature =
          '${normalizeIdentityText(normalizedText)}\u0000'
          '${normalizedTranslation == null ? '' : normalizeIdentityText(normalizedTranslation)}';
      if (errors.length == errorCount && seen.add(signature)) {
        examples.add(
          LearningExample(
            text: normalizedText,
            translation: normalizedTranslation,
          ),
        );
      }
    }
    return examples;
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

  void _error(String path, String message) {
    errors.add(LearningValidationError(path: path, message: message));
  }
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  return <String, Object?>{
    for (final entry in source.entries) entry.key.toString(): entry.value,
  };
}
