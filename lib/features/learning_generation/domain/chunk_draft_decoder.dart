import 'dart:convert';

import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';

const Set<String> _rootFields = {'title', 'description', 'language', 'words'};
const Set<String> _languageFields = {'code', 'name', 'nativeName'};
const Set<String> _wordFields = {
  'headword',
  // Legacy drafts may still contain this key; new output never uses it.
  'domain',
  'reading',
  'partOfSpeech',
  'definitions',
  'examples',
  'senseKey',
  'baseForm',
  'alternateForms',
  // Legacy task snapshots still persist forms instead of the structured pair.
  'forms',
  'questions',
};
const Set<String> _exampleFields = {'text', 'translation'};
const Set<String> _baseFormFields = {'text', 'label'};
const Set<String> _formFields = {'key', 'text', 'label'};
const Set<String> _questionFields = {
  'type',
  'stem',
  'options',
  'answers',
  'explanation',
  'caseSensitive',
  'formKey',
};

final RegExp _languageCodePattern = RegExp(
  r'^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$',
);
final RegExp _fillBlankPattern = RegExp(r'_{3,}');
final RegExp _fencedJsonPattern = RegExp(
  r'^```(?:json)?\s*([\s\S]*?)\s*```$',
  caseSensitive: false,
);

/// Typed marker for model output that is not a JSON object.
class InvalidChunkJsonException extends LearningFormatException {
  const InvalidChunkJsonException(super.errors);
}

/// Strictly decodes model output into one strongly typed chunk draft.
///
/// The decoder accepts either a JSON string or a map. JSON strings may be
/// wrapped in one Markdown code fence, but the decoded root must be an object.
/// Any shape, range, key or question-coverage violation is reported through a
/// [LearningFormatException].
class ChunkDraftDecoder {
  const ChunkDraftDecoder();

  ChunkDraft decode(Object? raw) {
    final root = _readRoot(raw);
    return _ChunkDraftValidator(root).validate();
  }

  Map<String, Object?> _readRoot(Object? raw) {
    if (raw is Map) {
      return _asStringKeyedMap(raw);
    }
    if (raw is! String) {
      throw const LearningFormatException([
        LearningValidationError(
          path: r'$',
          message: 'The chunk draft must be a JSON object or JSON string.',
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
      throw const InvalidChunkJsonException([
        LearningValidationError(
          path: r'$',
          message: 'The chunk draft is not valid JSON.',
        ),
      ]);
    }
    if (decoded is! Map) {
      throw const InvalidChunkJsonException([
        LearningValidationError(
          path: r'$',
          message: 'The chunk draft root must be a JSON object.',
        ),
      ]);
    }
    return _asStringKeyedMap(decoded);
  }
}

class _ChunkDraftValidator {
  _ChunkDraftValidator(this.root);

  final Map<String, Object?> root;
  final List<LearningValidationError> errors = [];

  ChunkDraft validate() {
    _checkAllowedFields(root, _rootFields, '');

    final title = _requiredText(root, 'title', 'title');
    final description = _requiredText(root, 'description', 'description');
    final language = _parseLanguage(
      root['language'],
      'language',
      present: root.containsKey('language'),
    );
    final rawWords = _requiredList(root, 'words', 'words');
    final words = rawWords == null
        ? const <ChunkWordDraft>[]
        : _parseWords(rawWords, language.code);

    if (errors.isNotEmpty) {
      throw LearningFormatException(
        List<LearningValidationError>.unmodifiable(errors),
      );
    }
    return ChunkDraft(
      title: normalizeDisplayText(title!),
      description: normalizeDisplayText(description!),
      language: language,
      words: List<ChunkWordDraft>.unmodifiable(words),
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

  List<ChunkWordDraft> _parseWords(
    List<Object?> rawWords,
    String languageCode,
  ) {
    final words = <ChunkWordDraft>[];
    final identities = <String, String>{};
    for (var index = 0; index < rawWords.length; index++) {
      final path = 'words[$index]';
      final word = _parseWord(rawWords[index], path, languageCode);
      if (word == null) {
        continue;
      }
      if (word.headword.isNotEmpty && word.senseKey.isNotEmpty) {
        final identity = jsonEncode([
          normalizeIdentityText(word.headword),
          normalizeIdentityText(word.senseKey),
        ]);
        final previousPath = identities[identity];
        if (previousPath == null) {
          identities[identity] = path;
        } else {
          _error(
            _field(path, 'senseKey'),
            'Duplicate word sense. Already declared at $previousPath.',
          );
        }
      }
      words.add(word);
    }
    return words;
  }

  ChunkWordDraft? _parseWord(Object? raw, String path, String languageCode) {
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _wordFields, path);

    final headword = _requiredText(map, 'headword', _field(path, 'headword'));
    final reading = _optionalText(map, 'reading', _field(path, 'reading'));
    final partOfSpeech = _optionalText(
      map,
      'partOfSpeech',
      _field(path, 'partOfSpeech'),
    );
    final definitions = _parseDefinitions(map, path);
    final examples = _parseExamples(map, path);
    final senseKey = _parseSenseKey(map, path);

    final forms = _parseWordForms(map, path, headword: headword);
    final formKeys = forms.map((form) => form.key).toSet();

    final rawQuestions = _requiredList(
      map,
      'questions',
      _field(path, 'questions'),
    );
    final questions = rawQuestions == null
        ? const <ChunkQuestionDraft>[]
        : _parseQuestions(rawQuestions, path, formKeys, languageCode);
    if (rawQuestions != null) {
      _validateCoverage(questions, forms, _field(path, 'questions'));
    }

    final normalizedHeadword = headword == null
        ? ''
        : normalizeDisplayText(headword);
    return ChunkWordDraft(
      headword: normalizedHeadword,
      reading: reading == null ? null : normalizeDisplayText(reading),
      partOfSpeech: partOfSpeech == null
          ? null
          : normalizeDisplayText(partOfSpeech),
      definitions: List<String>.unmodifiable(definitions),
      examples: List<LearningExample>.unmodifiable(examples),
      senseKey: senseKey ?? '',
      forms: List<LearningForm>.unmodifiable(forms),
      questions: List<ChunkQuestionDraft>.unmodifiable(questions),
    );
  }

  List<String> _parseDefinitions(Map<String, Object?> map, String wordPath) {
    final values = _requiredStringArray(
      map,
      'definitions',
      _field(wordPath, 'definitions'),
    );
    final result = <String>[];
    final seen = <String>{};
    for (final value in values) {
      final display = normalizeDisplayText(value);
      if (seen.add(normalizeIdentityText(display))) {
        result.add(display);
      }
    }
    return result;
  }

  String? _parseSenseKey(Map<String, Object?> map, String wordPath) {
    final raw = _requiredText(map, 'senseKey', _field(wordPath, 'senseKey'));
    if (raw == null) {
      return null;
    }
    final normalized = normalizeDisplayText(raw);
    if (!isValidSenseKey(normalized)) {
      _error(_field(wordPath, 'senseKey'), senseKeyRequirement);
      return null;
    }
    return normalized;
  }

  List<LearningForm> _parseForms(
    List<Object?> rawForms,
    String wordPath, {
    required String? headword,
  }) {
    final path = _field(wordPath, 'forms');
    if (rawForms.isEmpty) {
      _error(path, 'Must contain at least one form.');
      return const [];
    }

    final forms = <LearningForm>[];
    final seenKeys = <String>{};
    for (var index = 0; index < rawForms.length; index++) {
      final form = _parseForm(rawForms[index], '$path[$index]', seenKeys);
      if (form != null) {
        forms.add(form);
      }
    }

    LearningForm? baseForm;
    for (final form in forms) {
      if (form.key == 'base') {
        baseForm = form;
        break;
      }
    }
    if (baseForm == null) {
      _error(path, 'Must contain a base form with the key "base".');
    } else if (headword != null &&
        normalizeIdentityText(baseForm.text) !=
            normalizeIdentityText(headword)) {
      _error(path, 'The base form text must match the headword.');
    }
    return forms;
  }

  List<LearningForm> _parseWordForms(
    Map<String, Object?> word,
    String wordPath, {
    required String? headword,
  }) {
    final hasLegacy = word.containsKey('forms');
    final hasStructured =
        word.containsKey('baseForm') || word.containsKey('alternateForms');
    if (hasLegacy && hasStructured) {
      _error(
        _field(wordPath, 'forms'),
        'Must not be combined with baseForm or alternateForms.',
      );
      return const [];
    }
    if (hasLegacy) {
      final rawForms = _requiredList(word, 'forms', _field(wordPath, 'forms'));
      return rawForms == null
          ? const <LearningForm>[]
          : _parseForms(rawForms, wordPath, headword: headword);
    }
    return _parseStructuredForms(word, wordPath, headword: headword);
  }

  List<LearningForm> _parseStructuredForms(
    Map<String, Object?> word,
    String wordPath, {
    required String? headword,
  }) {
    final forms = <LearningForm>[];
    final baseForm = _parseBaseForm(
      word,
      _field(wordPath, 'baseForm'),
      headword: headword,
    );
    if (baseForm != null) {
      forms.add(baseForm);
    }

    final rawAlternates = _requiredList(
      word,
      'alternateForms',
      _field(wordPath, 'alternateForms'),
    );
    if (rawAlternates != null) {
      final path = _field(wordPath, 'alternateForms');
      final seenKeys = <String>{'base'};
      for (var index = 0; index < rawAlternates.length; index++) {
        final form = _parseForm(
          rawAlternates[index],
          '$path[$index]',
          seenKeys,
        );
        if (form != null) {
          forms.add(form);
        }
      }
    }
    return forms;
  }

  LearningForm? _parseBaseForm(
    Map<String, Object?> word,
    String path, {
    required String? headword,
  }) {
    if (!word.containsKey('baseForm')) {
      _error(path, 'Is required.');
      return null;
    }
    final raw = word['baseForm'];
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _baseFormFields, path);
    final text = _requiredText(map, 'text', _field(path, 'text'));
    final label = _optionalText(map, 'label', _field(path, 'label'));
    final normalizedText = text == null ? '' : normalizeDisplayText(text);
    final normalizedLabel = label == null ? null : normalizeDisplayText(label);
    if (headword != null &&
        normalizeIdentityText(normalizedText) !=
            normalizeIdentityText(headword)) {
      _error(path, 'The base form text must match the headword.');
    }
    return LearningForm(
      key: 'base',
      text: normalizedText,
      label: normalizedLabel,
    );
  }

  LearningForm? _parseForm(Object? raw, String path, Set<String> seenKeys) {
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _formFields, path);

    final key = _requiredFormKey(map, 'key', _field(path, 'key'));
    if (key == null) {
      return null;
    }
    if (!seenKeys.add(key)) {
      _error(_field(path, 'key'), 'Must be unique within the word.');
      return null;
    }
    final text = _requiredText(map, 'text', _field(path, 'text'));
    final label = _optionalText(map, 'label', _field(path, 'label'));
    return LearningForm(
      key: key,
      text: text == null ? '' : normalizeDisplayText(text),
      label: label == null ? null : normalizeDisplayText(label),
    );
  }

  String? _requiredFormKey(Map<String, Object?> map, String key, String path) {
    final value = _requiredText(map, key, path);
    if (value == null) {
      return null;
    }
    if (!isValidFormKey(value)) {
      _error(path, formKeyRequirement);
      return null;
    }
    return value;
  }

  List<ChunkQuestionDraft> _parseQuestions(
    List<Object?> rawQuestions,
    String wordPath,
    Set<String> formKeys,
    String languageCode,
  ) {
    final path = _field(wordPath, 'questions');
    if (rawQuestions.isEmpty) {
      _error(path, 'Must contain at least one question.');
      return const [];
    }

    final questions = <ChunkQuestionDraft>[];
    for (var index = 0; index < rawQuestions.length; index++) {
      final question = _parseQuestion(
        rawQuestions[index],
        '$path[$index]',
        formKeys,
      );
      if (question != null) {
        questions.add(question);
      }
    }
    return questions;
  }

  ChunkQuestionDraft? _parseQuestion(
    Object? raw,
    String path,
    Set<String> formKeys,
  ) {
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _questionFields, path);

    final rawType = _requiredText(map, 'type', _field(path, 'type'));
    final type = _questionTypeFromJson(rawType);
    if (rawType != null && type == null) {
      _error(_field(path, 'type'), 'Unsupported question type.');
    }

    final stem = _requiredText(map, 'stem', _field(path, 'stem'));
    final answers = _requiredStringArray(
      map,
      'answers',
      _field(path, 'answers'),
      maximum: 20,
    );

    var options = <String>[];
    final hasOptions = map['options'] != null;
    if (type == LearningQuestionType.choice) {
      if (!hasOptions) {
        _error(_field(path, 'options'), 'A choice question needs 2-6 options.');
      } else {
        options = _requiredStringArray(
          map,
          'options',
          _field(path, 'options'),
          maximum: 6,
        );
        if (options.length < 2 || options.length > 6) {
          _error(
            _field(path, 'options'),
            'A choice question needs 2-6 options.',
          );
        }
        final optionKeys = <String>{};
        for (var index = 0; index < options.length; index++) {
          if (!optionKeys.add(normalizeIdentityText(options[index]))) {
            _error(
              '${_field(path, 'options')}[$index]',
              'Options must be unique.',
            );
          }
        }
      }
    } else if (hasOptions) {
      _error(
        _field(path, 'options'),
        'Only choice questions may provide options.',
      );
    }

    final explanation = _optionalText(
      map,
      'explanation',
      _field(path, 'explanation'),
    );
    final caseSensitive =
        _optionalBoolean(map, 'caseSensitive', _field(path, 'caseSensitive')) ??
        false;
    if (type == LearningQuestionType.choice && map['caseSensitive'] != null) {
      _error(
        _field(path, 'caseSensitive'),
        'Only text questions may set caseSensitive.',
      );
    }
    final formKey = _optionalFormKey(
      map,
      'formKey',
      _field(path, 'formKey'),
      formKeys,
    );

    if (type == LearningQuestionType.choice) {
      if (answers.length != 1) {
        _error(
          _field(path, 'answers'),
          'A choice question must have exactly one answer.',
        );
      } else if (options.isNotEmpty && !options.contains(answers.single)) {
        _error(
          _field(path, 'answers'),
          'The answer must equal one of the options.',
        );
      }
    }
    if (type == LearningQuestionType.fillBlank &&
        stem != null &&
        !_fillBlankPattern.hasMatch(stem)) {
      _error(
        _field(path, 'stem'),
        'A fill_blank stem must contain at least three underscores.',
      );
    }

    return ChunkQuestionDraft(
      type: type ?? LearningQuestionType.choice,
      stem: stem == null ? '' : normalizeDisplayText(stem),
      answers: List<String>.unmodifiable(answers),
      options: List<String>.unmodifiable(options),
      explanation: explanation == null
          ? null
          : normalizeDisplayText(explanation),
      caseSensitive: caseSensitive,
      formKey: formKey,
    );
  }

  String? _optionalFormKey(
    Map<String, Object?> map,
    String key,
    String path,
    Set<String> formKeys,
  ) {
    if (!map.containsKey(key) || map[key] == null) {
      return null;
    }
    final value = map[key];
    if (value is! String) {
      _error(path, 'Must be a string or null.');
      return null;
    }
    if (value.trim().isEmpty) {
      _error(path, 'Must not be empty. Omit the field for a general question.');
      return null;
    }
    if (!isValidFormKey(value)) {
      _error(path, formKeyRequirement);
      return null;
    }
    if (!formKeys.contains(value)) {
      _error(path, 'Unknown form key.');
      return null;
    }
    return value;
  }

  List<LearningExample> _parseExamples(
    Map<String, Object?> map,
    String wordPath,
  ) {
    final path = _field(wordPath, 'examples');
    if (!map.containsKey('examples')) {
      return const [];
    }
    final raw = map['examples'];
    if (raw is! List) {
      _error(path, 'Must be an array.');
      return const [];
    }

    final examples = <LearningExample>[];
    final seen = <String>{};
    for (var index = 0; index < raw.length; index++) {
      final itemPath = '$path[$index]';
      final item = raw[index];
      if (item is! Map) {
        _error(itemPath, 'Must be an object.');
        continue;
      }
      final itemMap = _asStringKeyedMap(item);
      _checkAllowedFields(itemMap, _exampleFields, itemPath);
      final text = _requiredText(itemMap, 'text', _field(itemPath, 'text'));
      final translation = _optionalText(
        itemMap,
        'translation',
        _field(itemPath, 'translation'),
      );
      final normalizedText = text == null ? '' : normalizeDisplayText(text);
      final normalizedTranslation = translation == null
          ? null
          : normalizeDisplayText(translation);
      final signature = jsonEncode([
        normalizeIdentityText(normalizedText),
        normalizedTranslation == null
            ? null
            : normalizeIdentityText(normalizedTranslation),
      ]);
      if (seen.add(signature)) {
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

  void _validateCoverage(
    List<ChunkQuestionDraft> questions,
    List<LearningForm> forms,
    String path,
  ) {
    final hasPlayableGeneralQuestion = questions.any(
      (question) =>
          question.formKey == null &&
          !isExcludedStudyQuestionType(
            question.type,
            formKey: question.formKey,
          ),
    );
    if (!hasPlayableGeneralQuestion) {
      _error(
        path,
        'Must contain at least one playable general question without a formKey.',
      );
    }

    for (final form in forms) {
      final signatures = <String>{};
      final firstIndexBySignature = <String, int>{};
      int? duplicateIndex;
      int? duplicateFirstIndex;
      for (var index = 0; index < questions.length; index++) {
        final question = questions[index];
        if (question.formKey != form.key) {
          continue;
        }
        if (isExcludedStudyQuestionType(
          question.type,
          formKey: question.formKey,
        )) {
          continue;
        }
        final signature = canonicalQuestionKey(_learningQuestion(question));
        if (signatures.add(signature)) {
          firstIndexBySignature[signature] = index;
        } else {
          duplicateIndex ??= index;
          duplicateFirstIndex ??= firstIndexBySignature[signature];
        }
      }
      if (signatures.length < 2) {
        if (duplicateIndex != null) {
          final duplicatePath = '$path[$duplicateIndex]';
          _error(
            duplicatePath,
            'Form "${form.key}" needs at least two distinct playable '
            'questions. Duplicate question signature at $duplicatePath; '
            'first declared at $path[$duplicateFirstIndex].',
          );
        } else {
          _error(
            path,
            'Form "${form.key}" needs at least two distinct playable questions.',
          );
        }
      }
    }
  }

  LearningQuestion _learningQuestion(ChunkQuestionDraft question) =>
      LearningQuestion(
        id: '',
        type: question.type,
        stem: question.stem,
        answers: question.answers,
        options: question.options,
        explanation: question.explanation,
        caseSensitive: question.caseSensitive,
        formKey: question.formKey,
      );

  List<String> _requiredStringArray(
    Map<String, Object?> map,
    String key,
    String path, {
    int? maximum,
  }) {
    final raw = _requiredList(map, key, path);
    if (raw == null) {
      return const [];
    }
    if (raw.isEmpty) {
      _error(path, 'Must contain at least one non-empty value.');
      return const [];
    }
    if (maximum != null && raw.length > maximum) {
      _error(path, 'Must not contain more than $maximum values.');
    }

    final result = <String>[];
    var hasEmptyValue = false;
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String) {
        _error('$path[$index]', 'Must be a string.');
      } else if (value.trim().isEmpty) {
        hasEmptyValue = true;
      } else {
        result.add(normalizeDisplayText(value));
      }
    }
    if (hasEmptyValue) {
      _error(path, 'Must not contain empty values.');
    }
    return result;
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

  bool? _optionalBoolean(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key) || map[key] == null) {
      return null;
    }
    final value = map[key];
    if (value is! bool) {
      _error(path, 'Must be a boolean.');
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

LearningQuestionType? _questionTypeFromJson(String? value) {
  const allowed = {
    LearningQuestionType.choice,
    LearningQuestionType.fillBlank,
    LearningQuestionType.dictation,
  };
  for (final type in allowed) {
    if (type.jsonValue == value) {
      return type;
    }
  }
  return null;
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
