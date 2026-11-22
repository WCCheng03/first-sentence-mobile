import '../../local_learning/domain/learning_models.dart';

/// Pure in-memory editor for one validated v3 content file.
///
/// The editor never talks to a model or the database: it only rewrites the
/// existing pack/word/question structure so the confirm page can apply manual
/// edits to the generated draft.
class GeneratedPackEditor {
  const GeneratedPackEditor();

  /// Edits pack-level metadata. `null` keeps the current value; an empty
  /// [sourceFileName] clears the recorded file name.
  LearningContentFile updatePack(
    LearningContentFile file, {
    String? title,
    String? description,
    LearningLanguage? language,
    String? sourceFileName,
  }) {
    final pack = file.packs.single;
    final source = pack.source;
    return _withPack(
      file,
      LearningPack(
        id: pack.id,
        version: pack.version,
        title: title ?? pack.title,
        description: description ?? pack.description,
        language: language ?? pack.language,
        words: pack.words,
        contentHash: pack.contentHash,
        source: sourceFileName == null
            ? source
            : LearningSourceMetadata(
                kind: source?.kind ?? 'txt',
                fileName: sourceFileName.isEmpty ? null : sourceFileName,
                sha256: source?.sha256,
                pageCount: source?.pageCount,
              ),
      ),
    );
  }

  /// Replaces the word at [wordIndex], keeping every other word untouched.
  LearningContentFile updateWord(
    LearningContentFile file,
    int wordIndex,
    LearningWord word,
  ) {
    return _editWords(file, wordIndex, (words) {
      return [
        for (var index = 0; index < words.length; index++)
          index == wordIndex ? word : words[index],
      ];
    });
  }

  /// Deletes the word at [wordIndex] together with all of its questions.
  LearningContentFile deleteWord(LearningContentFile file, int wordIndex) {
    return _editWords(file, wordIndex, (words) {
      return [
        for (var index = 0; index < words.length; index++)
          if (index != wordIndex) words[index],
      ];
    });
  }

  /// Replaces the question at [questionIndex] inside the word at [wordIndex].
  LearningContentFile updateQuestion(
    LearningContentFile file,
    int wordIndex,
    int questionIndex,
    LearningQuestion question,
  ) {
    return _editWord(file, wordIndex, (word) {
      _requireIndex(questionIndex, word.questions.length, 'questionIndex');
      return _withQuestions(word, [
        for (var index = 0; index < word.questions.length; index++)
          index == questionIndex ? question : word.questions[index],
      ]);
    });
  }

  /// Appends [question] to the word at [wordIndex].
  ///
  /// The caller owns the `question.id`; new questions pass a UUID.
  LearningContentFile addQuestion(
    LearningContentFile file,
    int wordIndex,
    LearningQuestion question,
  ) {
    return _editWord(file, wordIndex, (word) {
      return _withQuestions(word, [...word.questions, question]);
    });
  }

  /// Deletes the question at [questionIndex] inside the word at [wordIndex].
  LearningContentFile deleteQuestion(
    LearningContentFile file,
    int wordIndex,
    int questionIndex,
  ) {
    return _editWord(file, wordIndex, (word) {
      _requireIndex(questionIndex, word.questions.length, 'questionIndex');
      return _withQuestions(word, [
        for (var index = 0; index < word.questions.length; index++)
          if (index != questionIndex) word.questions[index],
      ]);
    });
  }

  /// Deletes the form [formKey] of the word at [wordIndex] and removes every
  /// question bound to that form.
  LearningContentFile deleteForm(
    LearningContentFile file,
    int wordIndex,
    String formKey,
  ) {
    return _editWord(file, wordIndex, (word) {
      return _withQuestions(
        _withForms(word, [
          for (final form in word.forms)
            if (form.key != formKey) form,
        ]),
        [
          for (final question in word.questions)
            if (question.formKey != formKey) question,
        ],
      );
    });
  }

  LearningContentFile _editWord(
    LearningContentFile file,
    int wordIndex,
    LearningWord Function(LearningWord word) edit,
  ) {
    final pack = file.packs.single;
    _requireIndex(wordIndex, pack.words.length, 'wordIndex');
    return _withPack(
      file,
      _withWords(pack, [
        for (var index = 0; index < pack.words.length; index++)
          index == wordIndex ? edit(pack.words[index]) : pack.words[index],
      ]),
    );
  }

  LearningContentFile _editWords(
    LearningContentFile file,
    int wordIndex,
    List<LearningWord> Function(List<LearningWord> words) edit,
  ) {
    final pack = file.packs.single;
    _requireIndex(wordIndex, pack.words.length, 'wordIndex');
    return _withPack(file, _withWords(pack, edit(pack.words)));
  }

  static LearningContentFile _withPack(
    LearningContentFile file,
    LearningPack pack,
  ) {
    return LearningContentFile(
      exportedAt: file.exportedAt,
      schemaVersion: file.schemaVersion,
      packs: [pack],
    );
  }

  static LearningWord _withQuestions(
    LearningWord word,
    List<LearningQuestion> questions,
  ) {
    return LearningWord(
      id: word.id,
      headword: word.headword,
      definitions: word.definitions,
      questions: questions,
      reading: word.reading,
      partOfSpeech: word.partOfSpeech,
      examples: word.examples,
      senseKey: word.senseKey,
      forms: word.forms,
    );
  }

  static LearningWord _withForms(LearningWord word, List<LearningForm> forms) {
    return LearningWord(
      id: word.id,
      headword: word.headword,
      definitions: word.definitions,
      questions: word.questions,
      reading: word.reading,
      partOfSpeech: word.partOfSpeech,
      examples: word.examples,
      senseKey: word.senseKey,
      forms: forms,
    );
  }

  static LearningPack _withWords(LearningPack pack, List<LearningWord> words) {
    return LearningPack(
      id: pack.id,
      version: pack.version,
      title: pack.title,
      description: pack.description,
      language: pack.language,
      words: words,
      contentHash: pack.contentHash,
      source: pack.source,
    );
  }

  static void _requireIndex(int index, int length, String name) {
    if (index < 0 || index >= length) {
      throw RangeError.index(index, null, name, null, length);
    }
  }
}
