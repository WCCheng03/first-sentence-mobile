import 'dart:convert';

import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/content_codec.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import 'chunk_draft_models.dart';
import 'generated_pack_models.dart';
import 'learning_generation_errors.dart';
import 'learning_material_models.dart';
import 'reviewed_chunk_draft.dart';

/// Narrow merge boundary used by the foreground-only finalization step.
abstract interface class LearningPackMerger {
  Future<GeneratedPackMergeResult> merge({
    required ExtractedLearningMaterial source,
    required List<ReviewedChunkDraft> chunks,
    required String packId,
    required DateTime exportedAt,
    LearningLanguage? language,
  });
}

/// One normalized form collected while merging chunk drafts.
class _MergedForm {
  _MergedForm(this.key, this.text, this.label);

  final String key;
  final String text;
  final String? label;
}

/// One normalized question collected while merging chunk drafts.
class _MergedQuestion {
  _MergedQuestion(this.key, this.question);

  final String key;
  final LearningQuestion question;
}

/// One word group being assembled from one or more chunk drafts.
class _WordGroup {
  _WordGroup({
    required this.headword,
    required this.senseKey,
    required this.chunkIndex,
  });

  final String headword;
  final String senseKey;
  final int chunkIndex;

  final List<String> definitions = [];
  final Set<String> _definitionKeys = {};
  final List<LearningExample> examples = [];
  final Set<String> _exampleKeys = {};
  final Map<String, _MergedForm> forms = {};
  final Map<String, _MergedQuestion> _questions = {};
  String? reading;
  String? partOfSpeech;

  /// Form keys whose normalized text conflicted across chunk drafts.
  /// An insertion-ordered set keeps one entry per conflicting form key.
  final Set<String> conflictingFormKeys = {};

  void addWord(ChunkWordDraft word) {
    reading ??= _nonEmptyDisplayText(word.reading);
    partOfSpeech ??= _nonEmptyDisplayText(word.partOfSpeech);

    for (final definition in word.definitions) {
      addDefinition(definition);
    }
    for (final example in word.examples) {
      addExample(example);
    }
    for (final form in word.forms) {
      addForm(form);
    }
    for (final question in word.questions) {
      addQuestion(
        LearningQuestion(
          id: '',
          type: question.type,
          stem: question.stem,
          answers: question.answers,
          options: question.options,
          explanation: question.explanation,
          caseSensitive: question.caseSensitive,
          formKey: question.formKey,
        ),
      );
    }
  }

  void addDefinition(String definition) {
    final display = _nonEmptyDisplayText(definition);
    if (display == null) {
      return;
    }
    if (_definitionKeys.add(normalizeIdentityText(display))) {
      definitions.add(display);
    }
  }

  void addExample(LearningExample example) {
    final text = _nonEmptyDisplayText(example.text);
    if (text == null) {
      return;
    }
    final translation = _nonEmptyDisplayText(example.translation);
    final key = jsonEncode([
      normalizeIdentityText(text),
      translation == null ? null : normalizeIdentityText(translation),
    ]);
    if (_exampleKeys.add(key)) {
      examples.add(LearningExample(text: text, translation: translation));
    }
  }

  void addForm(LearningForm form) {
    final key = normalizeIdentityText(form.key);
    if (key.isEmpty) {
      return;
    }
    final text = normalizeDisplayText(form.text);
    final existing = forms[key];
    if (existing == null) {
      forms[key] = _MergedForm(key, text, _nonEmptyDisplayText(form.label));
      return;
    }
    if (normalizeIdentityText(existing.text) != normalizeIdentityText(text)) {
      conflictingFormKeys.add(key);
    }
  }

  void addQuestion(LearningQuestion question) {
    final normalized = _normalizeQuestionDisplay(question);
    final key = canonicalQuestionKey(normalized);
    if (_questions.containsKey(key)) {
      return;
    }
    _questions[key] = _MergedQuestion(key, normalized);
  }

  List<LearningQuestion> get questions =>
      _questions.values.map((entry) => entry.question).toList(growable: false);
}

/// Merges reviewed chunk drafts into one validated generated pack.
///
/// Existing local senses are only used to decide whether a generated senseKey
/// can be reused; no local library content reaches the model.
class GeneratedPackMerger implements LearningPackMerger {
  GeneratedPackMerger({required this.library});

  static const int _idWidth = 4;

  final LearningLibraryRepository library;

  @override
  Future<GeneratedPackMergeResult> merge({
    required ExtractedLearningMaterial source,
    required List<ReviewedChunkDraft> chunks,
    required String packId,
    required DateTime exportedAt,
    LearningLanguage? language,
  }) async {
    if (chunks.isEmpty) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
      );
    }
    final languageCode = normalizeLanguageCode(
      language?.code ?? chunks.first.reviewed.language.code,
    );
    for (final chunk in chunks) {
      if (normalizeLanguageCode(chunk.reviewed.language.code) != languageCode) {
        throw LearningGenerationException(
          LearningGenerationFailureKind.languageConflict,
        );
      }
    }

    // Empty chunks contribute no words; they are ignored for content, but
    // wordChunkIndex still records the original caller's chunk index.
    if (chunks.every((chunk) => chunk.reviewed.words.isEmpty)) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
      );
    }
    final firstChunk = chunks
        .firstWhere((chunk) => chunk.reviewed.words.isNotEmpty)
        .reviewed;

    final draftWordCount = chunks.fold<int>(
      0,
      (total, chunk) => total + chunk.reviewed.words.length,
    );
    if (draftWordCount > maxLearningWords) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
        paths: [r'$'],
      );
    }
    final draftQuestionCount = chunks.fold<int>(
      0,
      (total, chunk) =>
          total +
          chunk.reviewed.words.fold<int>(
            0,
            (wordTotal, word) => wordTotal + word.questions.length,
          ),
    );
    if (draftQuestionCount > maxLearningQuestions) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
        paths: [r'$'],
      );
    }

    if (source.sha256.trim().isEmpty) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
        paths: [r'packs[0].source.sha256'],
      );
    }

    // One local lookup covers every headword; matching happens in memory so no
    // library content is ever sent to the model.
    final existingWords = await library.findCanonicalWordsByHeadwords(
      languageCode: languageCode,
      headwords: {
        for (final chunk in chunks)
          for (final word in chunk.reviewed.words) word.headword,
      },
    );

    final groups = <String, _WordGroup>{};
    final matchedKeys = <String>{};
    for (var chunkIndex = 0; chunkIndex < chunks.length; chunkIndex++) {
      final chunk = chunks[chunkIndex];
      if (chunk.reviewed.words.isEmpty) {
        continue;
      }
      for (final word in chunk.reviewed.words) {
        final headword = normalizeDisplayText(word.headword);
        final headwordKey = normalizeIdentityText(headword);
        final senseKey = normalizeDisplayText(word.senseKey);
        final senseKeyIdentity = normalizeIdentityText(senseKey);
        final key = canonicalWordKey(
          languageCode: languageCode,
          headword: headwordKey,
          senseKey: senseKeyIdentity,
        );
        final hasExistingSense = existingWords.any(
          (existing) =>
              normalizeIdentityText(existing.headword) == headwordKey &&
              normalizeIdentityText(existing.senseKey) == senseKeyIdentity,
        );
        if (hasExistingSense) {
          matchedKeys.add(key);
        }
        final group = groups.putIfAbsent(
          key,
          () => _WordGroup(
            headword: headword,
            senseKey: senseKey,
            chunkIndex: chunkIndex,
          ),
        );
        group.addWord(word);
      }
    }

    final notices = <GeneratedPackNotice>[];
    final words = <LearningWord>[];
    final wordChunkIndex = <String, int>{};
    var questionCount = 0;
    var wordIndex = 0;
    for (final entry in groups.entries) {
      wordIndex++;
      final group = entry.value;
      final ordinal = _formatIndex(wordIndex);
      final wordId = 'w.$ordinal';
      wordChunkIndex[wordId] = group.chunkIndex;
      for (final formKey in group.conflictingFormKeys) {
        notices.add(
          GeneratedPackNotice(
            kind: GeneratedPackNoticeKind.formConflict,
            wordId: wordId,
            message: 'Form key "$formKey" kept the first surface text.',
          ),
        );
      }
      if (matchedKeys.contains(entry.key)) {
        notices.add(
          GeneratedPackNotice(
            kind: GeneratedPackNoticeKind.matchedExistingSense,
            wordId: wordId,
            message: 'Reused the existing senseKey "${group.senseKey}".',
          ),
        );
      }
      final questions = <LearningQuestion>[];
      for (var index = 0; index < group.questions.length; index++) {
        final question = group.questions[index];
        questions.add(
          LearningQuestion(
            id: 'q.$ordinal.${_formatIndex(index + 1)}',
            type: question.type,
            stem: question.stem,
            options: question.options,
            answers: question.answers,
            explanation: question.explanation,
            caseSensitive: question.caseSensitive,
            formKey: question.formKey == null
                ? null
                : normalizeIdentityText(question.formKey!),
          ),
        );
      }
      questionCount += questions.length;
      words.add(
        LearningWord(
          id: wordId,
          headword: group.headword,
          senseKey: group.senseKey,
          reading: group.reading,
          partOfSpeech: group.partOfSpeech,
          definitions: group.definitions,
          examples: group.examples,
          forms: [
            for (final form in group.forms.values)
              LearningForm(key: form.key, text: form.text, label: form.label),
          ],
          questions: questions,
        ),
      );
    }
    if (words.isEmpty || questionCount == 0) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
      );
    }

    final fileName = normalizeDisplayText(source.fileName);
    final builtFile = LearningContentFile(
      exportedAt: exportedAt,
      packs: [
        LearningPack(
          id: packId,
          version: 1,
          title: firstChunk.title,
          description: firstChunk.description,
          language: LearningLanguage(
            code: languageCode,
            name: language?.name ?? firstChunk.language.name,
            nativeName: language?.nativeName ?? firstChunk.language.nativeName,
          ),
          words: words,
          source: LearningSourceMetadata(
            kind: source.kind.sourceKind,
            fileName: fileName.isEmpty ? null : fileName,
            sha256: source.sha256,
            pageCount: source.kind == LearningMaterialKind.pdf
                ? source.pageCount
                : null,
          ),
        ),
      ],
    );

    String encoded;
    try {
      encoded = encodeLearningContent(builtFile);
    } on LearningFormatException catch (error) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
        issues: error.errors,
      );
    }
    final LearningContentFile decoded;
    try {
      decoded = decodeLearningContent(encoded);
    } on LearningFormatException catch (error) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
        issues: error.errors,
      );
    }

    return GeneratedPackMergeResult(
      file: decoded,
      notices: notices,
      wordChunkIndex: wordChunkIndex,
    );
  }

  String _formatIndex(int index) => index.toString().padLeft(_idWidth, '0');
}

/// Normalizes question display text exactly like the v3 canonical builder:
/// whitespace-folded stems, options and answers with empty values dropped.
LearningQuestion _normalizeQuestionDisplay(LearningQuestion question) {
  final stem = _nonEmptyDisplayText(question.stem) ?? '';
  return LearningQuestion(
    id: question.id,
    wordId: question.wordId,
    type: question.type,
    stem: stem,
    options: question.options
        .map(normalizeDisplayText)
        .where((value) => value.isNotEmpty)
        .toList(growable: false),
    answers: question.answers
        .map(normalizeDisplayText)
        .where((value) => value.isNotEmpty)
        .toList(growable: false),
    explanation: _nonEmptyDisplayText(question.explanation),
    caseSensitive: question.caseSensitive,
    formKey: question.formKey,
  );
}

String? _nonEmptyDisplayText(String? value) {
  if (value == null) {
    return null;
  }
  final normalized = normalizeDisplayText(value);
  return normalized.isEmpty ? null : normalized;
}
