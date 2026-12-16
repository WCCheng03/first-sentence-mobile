import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'canonical_words.dart';
import 'learning_errors.dart';
import 'learning_models.dart';

/// Maximum accepted size of a learning content file.
const int maxLearningContentBytes = 25 * 1024 * 1024;

/// Maximum number of packs in one content file.
const int maxLearningPacks = 100;

/// Maximum number of words in one content file.
const int maxLearningWords = 10000;

/// Maximum number of questions in one content file.
const int maxLearningQuestions = 100000;

const Set<String> _rootFields = {
  'format',
  'schemaVersion',
  'exportedAt',
  'packs',
};
const Set<String> _packFields = {
  'id',
  'version',
  'title',
  'description',
  'language',
  'source',
  'words',
};
const Set<String> _sourceFields = {'kind', 'fileName', 'sha256', 'pageCount'};
const Set<String> _formFields = {'key', 'text', 'label'};
const Set<String> _languageFields = {'code', 'name', 'nativeName'};
const Set<String> _wordFields = {
  'id',
  'headword',
  'reading',
  'partOfSpeech',
  'definitions',
  'examples',
  'senseKey',
  'forms',
  'questions',
};
const Set<String> _exampleFields = {'text', 'translation'};
const Set<String> _questionFields = {
  'id',
  'type',
  'stem',
  'options',
  'answers',
  'explanation',
  'caseSensitive',
  'formKey',
};

final RegExp _idPattern = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');
final RegExp _languageCodePattern = RegExp(
  r'^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$',
);
final RegExp _iso8601DateTimePattern = RegExp(
  r'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}'
  r'(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2})$',
);
final RegExp _fillBlankPattern = RegExp(r'_{3,}');
final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

/// Decodes and strictly validates a complete learning content file.
LearningContentFile decodeLearningContent(
  String source, {
  bool enforceLibraryLimits = true,
}) {
  int byteLength;
  try {
    byteLength = utf8.encode(source).length;
  } on ArgumentError {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The file contains invalid UTF-8 text.',
      ),
    ]);
  }
  if (byteLength > maxLearningContentBytes) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content file must not exceed 25 MiB.',
      ),
    ]);
  }

  Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content file is not valid JSON.',
      ),
    ]);
  }

  if (decoded is! Map) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content root must be a JSON object.',
      ),
    ]);
  }

  final root = _asStringKeyedMap(decoded);
  final result = _ContentValidator(
    root,
    enforceLibraryLimits: enforceLibraryLimits,
  ).validate();
  if (result.errors.isNotEmpty) {
    throw LearningFormatException(result.errors);
  }
  return result.file!;
}

/// Encodes and validates a complete learning content file.
String encodeLearningContent(
  LearningContentFile file, {
  bool enforceLibraryLimits = true,
}) {
  final exportedAt = (file.exportedAt ?? DateTime.now()).toUtc();
  final json = _fileToJson(file, exportedAt);
  final result = _ContentValidator(
    json,
    enforceLibraryLimits: enforceLibraryLimits,
  ).validate();
  if (result.errors.isNotEmpty) {
    throw LearningFormatException(result.errors);
  }

  final encoded = const JsonEncoder.withIndent('  ').convert(json);
  if (utf8.encode(encoded).length > maxLearningContentBytes) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content file must not exceed 25 MiB.',
      ),
    ]);
  }
  return encoded;
}

/// Encodes an editable working draft without enforcing v4 import semantics.
///
/// Intermediate editor states are intentionally allowed to be invalid, but
/// the JSON shape remains the canonical learning-content v4 shape so the same
/// model can later pass through the strict import codec.
String encodeLearningContentWorkingDraft(LearningContentFile file) {
  final exportedAt = (file.exportedAt ?? DateTime.now()).toUtc();
  final encoded = const JsonEncoder.withIndent('  ')
      .convert(_fileToJson(file, exportedAt));
  if (utf8.encode(encoded).length > maxLearningContentBytes) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content file must not exceed 25 MiB.',
      ),
    ]);
  }
  return encoded;
}

/// Decodes a working draft while tolerating semantic validation failures.
///
/// This is deliberately separate from [decodeLearningContent]: the latter is
/// the strict import gate. A draft may contain empty question lists, incomplete
/// forms, or other intermediate editor states and still round-trip here.
LearningContentFile decodeLearningContentWorkingDraft(String source) {
  if (utf8.encode(source).length > maxLearningContentBytes) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content file must not exceed 25 MiB.',
      ),
    ]);
  }

  Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content file is not valid JSON.',
      ),
    ]);
  }
  if (decoded is! Map) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The content root must be a JSON object.',
      ),
    ]);
  }

  final root = _asStringKeyedMap(decoded);
  final schemaVersion = root['schemaVersion'];
  if (root['format'] != LearningContentFile.formatValue ||
      (schemaVersion != 3 && schemaVersion != 4)) {
    throw const LearningFormatException([
      LearningValidationError(
        path: r'$',
        message: 'The working draft must use learning-content schema v3 or v4.',
      ),
    ]);
  }

  final result = _ContentValidator(root).validate();
  final file = result.file;
  if (file == null) {
    throw LearningFormatException(
      result.errors.isEmpty
          ? const [
              LearningValidationError(
                path: r'$',
                message: 'The working draft has an invalid JSON shape.',
              ),
            ]
          : result.errors,
    );
  }
  return file;
}

/// Computes a SHA-256 hash over recursively key-sorted pack JSON.
String computeContentHash(LearningPack pack) {
  final canonical = _canonicalize(_packToJson(pack));
  final bytes = utf8.encode(jsonEncode(canonical));
  return sha256.convert(bytes).toString();
}

class _ContentValidationResult {
  const _ContentValidationResult(this.file, this.errors);

  final LearningContentFile? file;
  final List<LearningValidationError> errors;
}

class _ContentValidator {
  _ContentValidator(this.root, {this.enforceLibraryLimits = true});

  final bool enforceLibraryLimits;

  final Map<String, Object?> root;
  final List<LearningValidationError> errors = [];

  _ContentValidationResult validate() {
    _checkAllowedFields(root, _rootFields, '');

    final format = _requiredText(root, 'format', 'format');
    if (format != null && format != LearningContentFile.formatValue) {
      _error(
        'format',
        'Unsupported format. Expected ${LearningContentFile.formatValue}.',
      );
    }

    final schemaVersion = _requiredInteger(
      root,
      'schemaVersion',
      'schemaVersion',
    );
    if (schemaVersion != null && schemaVersion != 3 && schemaVersion != 4) {
      // Older files stop here so the reported error is always the schema
      // version instead of fields those files cannot carry.
      _error(
        'schemaVersion',
        'Unsupported schema version. Expected 3 or '
            '${LearningContentFile.currentSchemaVersion}.',
      );
      return _ContentValidationResult(null, errors);
    }

    final exportedAtText = _requiredText(root, 'exportedAt', 'exportedAt');
    DateTime? exportedAt;
    if (exportedAtText != null) {
      if (!_iso8601DateTimePattern.hasMatch(exportedAtText)) {
        _error('exportedAt', 'Must be an ISO 8601 timestamp with a timezone.');
      } else {
        final parsed = DateTime.tryParse(exportedAtText);
        if (parsed == null) {
          _error('exportedAt', 'Must be a valid ISO 8601 timestamp.');
        } else {
          exportedAt = parsed.toUtc();
        }
      }
    }

    final rawPacks = _requiredList(root, 'packs', 'packs');
    if (rawPacks == null) {
      return _ContentValidationResult(null, errors);
    }
    if (rawPacks.isEmpty) {
      _error('packs', 'Must contain at least one pack.');
    }
    final counts = _aggregateCounts(rawPacks);
    if (enforceLibraryLimits) {
      if (rawPacks.length > maxLearningPacks) {
        _error('packs', 'Must not contain more than $maxLearningPacks packs.');
      }
      if (counts.wordCount > maxLearningWords) {
        _error(
          'packs[*].words',
          'Must not contain more than $maxLearningWords words across all '
              'packs.',
        );
      }
      if (counts.questionCount > maxLearningQuestions) {
        _error(
          'packs[*].words[*].questions',
          'Must not contain more than $maxLearningQuestions questions across '
              'all packs.',
        );
      }
      if (rawPacks.length > maxLearningPacks ||
          counts.wordCount > maxLearningWords ||
          counts.questionCount > maxLearningQuestions) {
        return _ContentValidationResult(null, errors);
      }
    }

    final packs = <LearningPack>[];
    final packIds = <String>{};
    for (var index = 0; index < rawPacks.length; index++) {
      final pack = _parsePack(
        rawPacks[index],
        index,
        packIds,
        schemaVersion: schemaVersion ?? 0,
      );
      if (pack != null) {
        packs.add(pack);
      }
    }

    final file = LearningContentFile(
      packs: packs,
      exportedAt: exportedAt,
      schemaVersion: schemaVersion ?? 0,
    );
    return _ContentValidationResult(file, errors);
  }

  LearningPack? _parsePack(
    Object? raw,
    int index,
    Set<String> packIds, {
    required int schemaVersion,
  }) {
    final path = 'packs[$index]';
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _packFields, path);

    final id = _requiredId(map, 'id', _field(path, 'id'));
    if (id != null && id.isNotEmpty && !packIds.add(id)) {
      _error(_field(path, 'id'), 'Must be unique within the file.');
    }

    final version = _requiredInteger(map, 'version', _field(path, 'version'));
    if (version != null && version < 1) {
      _error(_field(path, 'version'), 'Must be at least 1.');
    }
    final title = _requiredText(map, 'title', _field(path, 'title'));
    final description = _optionalText(
      map,
      'description',
      _field(path, 'description'),
    );
    final language = _parseLanguage(map['language'], _field(path, 'language'));
    final source = _parseSource(
      map['source'],
      _field(path, 'source'),
      present: map.containsKey('source'),
    );

    final rawWords = _requiredList(map, 'words', _field(path, 'words'));
    final words = <LearningWord>[];
    if (rawWords == null) {
      // The required-field error already identifies this path.
    } else if (rawWords.isEmpty) {
      _error(_field(path, 'words'), 'Must contain at least one word.');
    } else {
      final questionIds = <String>{};
      final wordIds = <String>{};
      for (var wordIndex = 0; wordIndex < rawWords.length; wordIndex++) {
        final word = _parseWord(
          rawWords[wordIndex],
          path,
          wordIndex,
          wordIds,
          questionIds,
          language.code,
          schemaVersion: schemaVersion,
        );
        if (word != null) {
          words.add(word);
        }
      }
    }

    final pack = LearningPack(
      id: id ?? '',
      version: version ?? 0,
      title: title ?? '',
      description: description,
      language: language,
      words: words,
      source: source,
    );
    return LearningPack(
      id: pack.id,
      version: pack.version,
      title: pack.title,
      description: pack.description,
      language: pack.language,
      words: pack.words,
      source: pack.source,
      contentHash: computeContentHash(pack),
    );
  }

  LearningLanguage _parseLanguage(Object? raw, String path) {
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
      name: name ?? '',
      nativeName: nativeName,
    );
  }

  LearningWord? _parseWord(
    Object? raw,
    String packPath,
    int index,
    Set<String> wordIds,
    Set<String> questionIds,
    String languageCode, {
    required int schemaVersion,
  }) {
    final path = '$packPath.words[$index]';
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    if (schemaVersion == 3) {
      // v3 carried a word-level domain, but it is not part of the v4 model or
      // identity. Ignore both its value and its historical requiredness.
      map.remove('domain');
    }
    _checkAllowedFields(map, _wordFields, path);

    final id = _requiredId(map, 'id', _field(path, 'id'));
    if (id != null && id.isNotEmpty && !wordIds.add(id)) {
      _error(_field(path, 'id'), 'Must be unique within the pack.');
    }
    final rawHeadword = _requiredText(
      map,
      'headword',
      _field(path, 'headword'),
    );
    final headword = rawHeadword == null
        ? null
        : normalizeDisplayText(rawHeadword);
    final reading = _optionalText(map, 'reading', _field(path, 'reading'));
    final partOfSpeech = _optionalText(
      map,
      'partOfSpeech',
      _field(path, 'partOfSpeech'),
    );
    final definitions = _dedupeNormalizedTexts(
      _requiredStringList(map, 'definitions', _field(path, 'definitions')),
    );
    final examples = _parseExamples(
      map['examples'],
      _field(path, 'examples'),
      present: map.containsKey('examples'),
    );
    final rawSenseKey = _requiredText(
      map,
      'senseKey',
      _field(path, 'senseKey'),
    );
    final senseKey = rawSenseKey == null
        ? null
        : normalizeDisplayText(rawSenseKey);
    if (senseKey != null && !isValidSenseKey(senseKey)) {
      _error(_field(path, 'senseKey'), senseKeyRequirement);
    }
    final forms = _parseForms(
      _requiredList(map, 'forms', _field(path, 'forms')),
      _field(path, 'forms'),
      headword: headword,
    );

    final rawQuestions = _requiredList(
      map,
      'questions',
      _field(path, 'questions'),
    );
    final questions = <LearningQuestion>[];
    final baseOnly = forms.length == 1 && forms.single.key == 'base';
    if (rawQuestions == null) {
      // The required-field error already identifies this path.
    } else if (rawQuestions.isEmpty) {
      if (!baseOnly) {
        _error(
          _field(path, 'questions'),
          'Must contain at least one question.',
        );
      }
    } else {
      final formKeys = forms.map((form) => form.key).toSet();
      for (
        var questionIndex = 0;
        questionIndex < rawQuestions.length;
        questionIndex++
      ) {
        final question = _parseQuestion(
          rawQuestions[questionIndex],
          path,
          questionIndex,
          id ?? '',
          questionIds,
          formKeys,
        );
        if (question != null) {
          questions.add(question);
        }
      }
      if (questions.isNotEmpty) {
        _validateFormQuestionCoverage(
          questions,
          forms,
          _field(path, 'questions'),
        );
      }
    }

    return LearningWord(
      id: id ?? '',
      headword: headword ?? '',
      reading: reading,
      partOfSpeech: partOfSpeech,
      definitions: definitions,
      examples: examples,
      senseKey: senseKey ?? '',
      forms: forms,
      questions: questions,
    );
  }

  /// Parses the required [forms] array and enforces the base-form invariant.
  ///
  /// The base form must exist and its normalized text must equal the
  /// normalized headword so every word keeps one canonical spelling.
  List<LearningForm> _parseForms(
    List<Object?>? rawList,
    String path, {
    required String? headword,
  }) {
    if (rawList == null) {
      // The required-field error already identifies this path.
      return const [];
    }
    if (rawList.isEmpty) {
      _error(path, 'Must contain at least one form.');
      return const [];
    }

    final forms = <LearningForm>[];
    final seenKeys = <String>{};
    for (var index = 0; index < rawList.length; index++) {
      final form = _parseForm(rawList[index], path, index, seenKeys);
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

  LearningForm? _parseForm(
    Object? raw,
    String formsPath,
    int index,
    Set<String> seenKeys,
  ) {
    final path = '$formsPath[$index]';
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

  /// Reads a form key and normalizes it to the identity form used by
  /// [canonicalQuestionKey] and the canonical merge.
  ///
  /// The normalized key must match [formKeyPattern]; uppercase input is
  /// accepted because comparison and storage are identity-normalized.
  String? _requiredFormKey(Map<String, Object?> map, String key, String path) {
    final value = _requiredText(map, key, path);
    if (value == null) {
      return null;
    }
    final normalized = normalizeIdentityText(value);
    if (!isValidFormKey(normalized)) {
      _error(path, formKeyRequirement);
      return null;
    }
    return normalized;
  }

  /// Enforces the learnable-question rules for one word.
  ///
  /// Every word needs at least one playable general question, and every form
  /// needs at least two distinct playable questions. Non-base dictation is
  /// excluded, and general questions never count toward a form.
  void _validateFormQuestionCoverage(
    List<LearningQuestion> questions,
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
        'Must contain at least one playable general question without a '
        'formKey.',
      );
    }
    for (final form in forms) {
      final signatures = <String>{};
      for (final question in questions) {
        if (question.formKey != form.key) {
          continue;
        }
        if (isExcludedStudyQuestionType(
          question.type,
          formKey: question.formKey,
        )) {
          continue;
        }
        signatures.add(canonicalQuestionKey(question));
      }
      if (signatures.length < 2) {
        _error(
          path,
          'Form "${form.key}" needs at least two distinct playable questions.',
        );
      }
    }
  }

  /// Parses the optional pack [source] object.
  ///
  /// Only [LearningSourceMetadata.kind] is required; the sha256, when present,
  /// must be 64 lowercase hexadecimal characters.
  LearningSourceMetadata? _parseSource(
    Object? raw,
    String path, {
    required bool present,
  }) {
    if (!present) {
      return null;
    }
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _sourceFields, path);

    final kind = _requiredText(map, 'kind', _field(path, 'kind'));
    final fileName = _optionalText(map, 'fileName', _field(path, 'fileName'));
    final rawSha256 = _optionalText(map, 'sha256', _field(path, 'sha256'));
    if (rawSha256 != null && !_sha256Pattern.hasMatch(rawSha256)) {
      _error(
        _field(path, 'sha256'),
        'Must be 64 lowercase hexadecimal characters.',
      );
    }
    final pageCount = _optionalInteger(
      map,
      'pageCount',
      _field(path, 'pageCount'),
    );
    if (pageCount != null && pageCount < 1) {
      _error(_field(path, 'pageCount'), 'Must be at least 1.');
    }
    if (kind == null) {
      return null;
    }
    return LearningSourceMetadata(
      kind: kind,
      fileName: fileName,
      sha256: rawSha256,
      pageCount: pageCount,
    );
  }

  int? _optionalInteger(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      return null;
    }
    final value = map[key];
    if (value is! int) {
      _error(path, 'Must be an integer.');
      return null;
    }
    return value;
  }

  List<LearningExample> _parseExamples(
    Object? raw,
    String path, {
    required bool present,
  }) {
    if (!present) {
      return const [];
    }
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
      final map = _asStringKeyedMap(item);
      _checkAllowedFields(map, _exampleFields, itemPath);
      final rawText = _requiredText(map, 'text', _field(itemPath, 'text'));
      final text = rawText == null ? '' : normalizeDisplayText(rawText);
      final rawTranslation = _optionalText(
        map,
        'translation',
        _field(itemPath, 'translation'),
      );
      final translation = rawTranslation == null
          ? null
          : normalizeDisplayText(rawTranslation);
      final signature = '$text\u0000${translation ?? ''}'.toLowerCase();
      if (seen.add(signature)) {
        examples.add(LearningExample(text: text, translation: translation));
      }
    }
    return examples;
  }

  LearningQuestion? _parseQuestion(
    Object? raw,
    String wordPath,
    int index,
    String wordId,
    Set<String> questionIds,
    Set<String> formKeys,
  ) {
    final path = '$wordPath.questions[$index]';
    if (raw is! Map) {
      _error(path, 'Must be an object.');
      return null;
    }
    final map = _asStringKeyedMap(raw);
    _checkAllowedFields(map, _questionFields, path);

    final id = _requiredId(map, 'id', _field(path, 'id'));
    if (id != null && id.isNotEmpty && !questionIds.add(id)) {
      _error(_field(path, 'id'), 'Must be unique within the pack.');
    }

    final rawType = _requiredText(map, 'type', _field(path, 'type'));
    final type = _questionTypeFromJson(rawType);
    if (rawType != null && type == null) {
      _error(_field(path, 'type'), 'Unsupported question type.');
    }

    final rawStem = _requiredText(map, 'stem', _field(path, 'stem'));
    final stem = rawStem == null ? null : normalizeDisplayText(rawStem);
    final options = _optionalStringList(
      map,
      'options',
      _field(path, 'options'),
    );
    final answers = _requiredStringList(
      map,
      'answers',
      _field(path, 'answers'),
      maximum: 20,
    );
    final rawExplanation = _optionalText(
      map,
      'explanation',
      _field(path, 'explanation'),
    );
    final explanation = rawExplanation == null
        ? null
        : normalizeDisplayText(rawExplanation);
    final caseSensitive = _optionalBoolean(
      map,
      'caseSensitive',
      _field(path, 'caseSensitive'),
    );
    final formKey = _optionalFormKey(
      map,
      'formKey',
      _field(path, 'formKey'),
      formKeys,
    );

    if (type == LearningQuestionType.choice) {
      if (options.length < 2) {
        _error(_field(path, 'options'), 'A choice question needs 2-8 options.');
      } else if (options.length > 8) {
        _error(_field(path, 'options'), 'A choice question needs 2-8 options.');
      }
      if (options.toSet().length != options.length) {
        _error(_field(path, 'options'), 'Options must be unique.');
      }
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
      if (map.containsKey('caseSensitive')) {
        _error(
          _field(path, 'caseSensitive'),
          'Only text questions may set caseSensitive.',
        );
      }
    } else if (type != null) {
      if (map.containsKey('options')) {
        _error(
          _field(path, 'options'),
          'Only choice questions may provide options.',
        );
      }

      if (type == LearningQuestionType.fillBlank &&
          stem != null &&
          !_fillBlankPattern.hasMatch(stem)) {
        _error(
          _field(path, 'stem'),
          'A fill_blank stem must contain at least three underscores.',
        );
      }
    }

    return LearningQuestion(
      id: id ?? '',
      wordId: wordId,
      type: type ?? LearningQuestionType.fillBlank,
      stem: stem ?? '',
      options: options,
      answers: answers,
      explanation: explanation,
      caseSensitive: caseSensitive ?? false,
      formKey: formKey,
    );
  }

  /// Reads an optional question form key.
  ///
  /// Absent or null means a general meaning question; an explicitly empty or
  /// whitespace-only value is invalid rather than general. A present key must
  /// reference one of the word's forms.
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
    final normalized = normalizeIdentityText(value);
    if (!isValidFormKey(normalized)) {
      _error(path, formKeyRequirement);
      return null;
    }
    if (!formKeys.contains(normalized)) {
      _error(path, 'Unknown form key.');
      return null;
    }
    return normalized;
  }

  _AggregateCounts _aggregateCounts(List<Object?> rawPacks) {
    var wordCount = 0;
    var questionCount = 0;
    for (final rawPack in rawPacks) {
      if (rawPack is! Map) {
        continue;
      }
      final rawWords = rawPack['words'];
      if (rawWords is! List) {
        continue;
      }
      wordCount += rawWords.length;
      for (final rawWord in rawWords) {
        if (rawWord is! Map) {
          continue;
        }
        final rawQuestions = rawWord['questions'];
        if (rawQuestions is List) {
          questionCount += rawQuestions.length;
        }
      }
    }
    return _AggregateCounts(wordCount: wordCount, questionCount: questionCount);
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
    if (!map.containsKey(key)) {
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

  String? _requiredId(Map<String, Object?> map, String key, String path) {
    final value = _requiredText(map, key, path);
    if (value != null && !_idPattern.hasMatch(value)) {
      _error(
        path,
        'Must be 1-128 characters using letters, numbers, ".", "_", ":", or "-".',
      );
    }
    return value;
  }

  int? _requiredInteger(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
      _error(path, 'Is required.');
      return null;
    }
    final value = map[key];
    if (value is! int) {
      _error(path, 'Must be an integer.');
      return null;
    }
    return value;
  }

  bool? _optionalBoolean(Map<String, Object?> map, String key, String path) {
    if (!map.containsKey(key)) {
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

  List<String> _requiredStringList(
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

  List<String> _optionalStringList(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    if (!map.containsKey(key)) {
      return const [];
    }
    final raw = map[key];
    if (raw is! List) {
      _error(path, 'Must be an array.');
      return const [];
    }

    final result = <String>[];
    for (var index = 0; index < raw.length; index++) {
      final value = raw[index];
      if (value is! String) {
        _error('$path[$index]', 'Must be a string.');
      } else if (value.trim().isEmpty) {
        _error('$path[$index]', 'Must not be empty.');
      } else {
        result.add(normalizeDisplayText(value));
      }
    }
    return result;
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

class _AggregateCounts {
  const _AggregateCounts({
    required this.wordCount,
    required this.questionCount,
  });

  final int wordCount;
  final int questionCount;
}

Map<String, Object?> _fileToJson(
  LearningContentFile file,
  DateTime exportedAt,
) => {
  'format': LearningContentFile.formatValue,
  'schemaVersion': LearningContentFile.currentSchemaVersion,
  'exportedAt': exportedAt.toUtc().toIso8601String(),
  'packs': file.packs.map(_packToJson).toList(growable: false),
};

Map<String, Object?> _packToJson(LearningPack pack) => {
  'id': pack.id,
  'version': pack.version,
  'title': pack.title,
  if (pack.description != null) 'description': pack.description,
  'language': {
    'code': pack.language.code,
    'name': pack.language.name,
    if (pack.language.nativeName != null)
      'nativeName': pack.language.nativeName,
  },
  if (pack.source != null) 'source': _sourceToJson(pack.source!),
  'words': pack.words.map(_wordToJson).toList(growable: false),
};

Map<String, Object?> _sourceToJson(LearningSourceMetadata source) => {
  'kind': source.kind,
  if (source.fileName != null) 'fileName': source.fileName,
  if (source.sha256 != null) 'sha256': source.sha256,
  if (source.pageCount != null) 'pageCount': source.pageCount,
};

Map<String, Object?> _wordToJson(LearningWord word) => {
  'id': word.id,
  'headword': word.headword,
  if (word.reading != null) 'reading': word.reading,
  if (word.partOfSpeech != null) 'partOfSpeech': word.partOfSpeech,
  'definitions': word.definitions,
  if (word.examples.isNotEmpty)
    'examples': word.examples.map(_exampleToJson).toList(growable: false),
  'senseKey': word.senseKey,
  'forms': word.forms.map(_formToJson).toList(growable: false),
  'questions': word.questions.map(_questionToJson).toList(growable: false),
};

Map<String, Object?> _formToJson(LearningForm form) => {
  'key': form.key,
  'text': form.text,
  if (form.label != null) 'label': form.label,
};

Map<String, Object?> _exampleToJson(LearningExample example) => {
  'text': example.text,
  if (example.translation != null) 'translation': example.translation,
};

Map<String, Object?> _questionToJson(LearningQuestion question) => {
  'id': question.id,
  'type': question.type.jsonValue,
  'stem': question.stem,
  if (question.type == LearningQuestionType.choice ||
      question.options.isNotEmpty)
    'options': question.options,
  'answers': question.answers,
  if (question.formKey != null) 'formKey': question.formKey,
  if (question.explanation != null) 'explanation': question.explanation,
  if (question.type != LearningQuestionType.choice || question.caseSensitive)
    'caseSensitive': question.caseSensitive,
};

List<String> _dedupeNormalizedTexts(Iterable<String> values) {
  final result = <String>[];
  final seen = <String>{};
  for (final value in values) {
    final normalized = normalizeDisplayText(value);
    if (normalized.isNotEmpty && seen.add(normalizeIdentityText(normalized))) {
      result.add(normalized);
    }
  }
  return result;
}

Map<String, Object?> _asStringKeyedMap(Map<dynamic, dynamic> source) {
  final result = <String, Object?>{};
  for (final entry in source.entries) {
    result[entry.key.toString()] = entry.value;
  }
  return result;
}

LearningQuestionType? _questionTypeFromJson(String? value) {
  const supported = {
    LearningQuestionType.choice,
    LearningQuestionType.fillBlank,
    LearningQuestionType.dictation,
  };
  for (final type in supported) {
    if (type.jsonValue == value) {
      return type;
    }
  }
  return null;
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return {for (final key in keys) key: _canonicalize(value[key])};
  }
  if (value is List) {
    return value.map(_canonicalize).toList(growable: false);
  }
  return value;
}

String _field(String parent, String name) =>
    parent.isEmpty ? name : '$parent.$name';
