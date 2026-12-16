import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'learning_library_external_store.dart';
import '../domain/generated_questions.dart';
import '../domain/learning_errors.dart';
import 'learning_mappers.dart';
import '../domain/learning_models.dart';

/// One lightweight headword row read from an external pack.
class ExternalHeadword {
  const ExternalHeadword({
    required this.id,
    required this.headword,
    required this.senseKey,
    required this.sortIndex,
  });

  final String id;
  final String headword;
  final String senseKey;
  final int sortIndex;
}

/// Read-only lazy accessor for one external pack file.
///
/// Every query opens a short-lived read-only connection and closes it again:
/// external pack reads are low-frequency (daily queue candidates and word
/// materialization), so no handle is held across calls. All SQL is
/// parameter-bound; a missing or damaged file is surfaced as a
/// [LearningFormatException] instead of a raw SQLite error.
class ExternalPackReader {
  ExternalPackReader({ExternalPackDirectoryResolver? directoryResolver})
    : _directoryResolver =
          directoryResolver ?? LearningLibraryExternalStore.defaultDirectory;

  final ExternalPackDirectoryResolver _directoryResolver;

  Future<File> _resolveFile(String relativePath) async {
    final directory = await _directoryResolver();
    final file = File(p.join(directory.path, p.basename(relativePath)));
    final recovered = await recoverExternalFileIfNeeded(
      directory,
      p.basename(relativePath),
    );
    if (!recovered) {
      throw const LearningFormatException([
        LearningValidationError(
          path: 'relativePath',
          message: 'The external pack file is missing. Please re-import it.',
        ),
      ]);
    }
    return file;
  }

  Future<List<ExternalHeadword>> orderedHeadwords({
    required String packId,
    required String relativePath,
  }) {
    return _query(
      relativePath,
      (database) => database
          .select(
            'SELECT id, headword, sense_key, sort_index FROM source_words '
            'WHERE pack_id = ? ORDER BY sort_index, rowid',
            [packId],
          )
          .map(
            (row) => ExternalHeadword(
              id: row['id'] as String,
              headword: row['headword'] as String,
              senseKey: row['sense_key'] as String,
              sortIndex: row['sort_index'] as int,
            ),
          )
          .toList(growable: false),
    );
  }

  /// Reads the whole pack's word identities and definitions as a distractor
  /// pool for generated questions, independent of the admission quota.
  Future<List<QuestionGenerationWord>> definitionPool({
    required String packId,
    required String relativePath,
  }) {
    return _query(
      relativePath,
      (database) => database
          .select(
            'SELECT headword, sense_key, sort_index, definitions_json '
            'FROM source_words WHERE pack_id = ? ORDER BY sort_index, rowid',
            [packId],
          )
          .map((row) {
            final decoded = jsonDecode(row['definitions_json'] as String);
            if (decoded is! List ||
                decoded.any((entry) => entry is! String)) {
              throw const FormatException('Invalid definitions_json');
            }
            return QuestionGenerationWord(
              headword: row['headword'] as String,
              senseKey: row['sense_key'] as String,
              definitions: List<String>.unmodifiable(decoded.cast<String>()),
              sortIndex: row['sort_index'] as int,
            );
          })
          .toList(growable: false),
    );
  }

  Future<LearningWord> wordById({
    required String packId,
    required String relativePath,
    required String wordId,
  }) async {
    final words = await _query(
      relativePath,
      (database) => database
          .select(
            'SELECT id, headword, reading, part_of_speech, sense_key, '
            'definitions_json, examples_json, forms_json, questions_json '
            'FROM source_words WHERE pack_id = ? AND id = ?',
            [packId, wordId],
          )
          .map(_wordFromRow)
          .toList(growable: false),
    );
    if (words.isEmpty) {
      throw LearningFormatException([
        LearningValidationError(
          path: 'wordId',
          message: 'Word "$wordId" is missing from the external pack.',
        ),
      ]);
    }
    return words.single;
  }

  Future<List<LearningWord>> wordsByIndexRange({
    required String packId,
    required String relativePath,
    required int start,
    required int count,
  }) {
    return _query(
      relativePath,
      (database) => database
          .select(
            'SELECT id, headword, reading, part_of_speech, sense_key, '
            'definitions_json, examples_json, forms_json, questions_json '
            'FROM source_words WHERE pack_id = ? '
            'ORDER BY sort_index, rowid LIMIT ? OFFSET ?',
            [packId, count, start],
          )
          .map(_wordFromRow)
          .toList(growable: false),
    );
  }

  LearningWord _wordFromRow(Row row) {
    return learningWordFromPersistedColumns(
      id: row['id'] as String,
      headword: row['headword'] as String,
      reading: row['reading'] as String?,
      partOfSpeech: row['part_of_speech'] as String?,
      senseKey: row['sense_key'] as String,
      definitionsJson: row['definitions_json'] as String,
      examplesJson: row['examples_json'] as String,
      formsJson: row['forms_json'] as String,
      questionsJson: row['questions_json'] as String,
    );
  }

  Future<T> _query<T>(
    String relativePath,
    T Function(Database database) body,
  ) async {
    final file = await _resolveFile(relativePath);
    Database? database;
    try {
      database = sqlite3.open(file.path, mode: OpenMode.readOnly);
      return body(database);
    } on LearningFormatException {
      rethrow;
    } on Object {
      throw LearningFormatException([
        LearningValidationError(
          path: relativePath,
          message:
              'The external pack file is damaged or unreadable. '
              'Please re-import it.',
        ),
      ]);
    } finally {
      try {
        database?.close();
      } on Object {
        // Closing must not mask the query result.
      }
    }
  }
}
