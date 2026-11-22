import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import 'learning_mappers.dart';

/// Maximum accepted size of a learning-material SQLite snapshot.
const int maxLearningSqliteBytes = 64 * 1024 * 1024;

const List<int> _sqliteHeader = [
  0x53,
  0x51,
  0x4c,
  0x69,
  0x74,
  0x65,
  0x20,
  0x66,
  0x6f,
  0x72,
  0x6d,
  0x61,
  0x74,
  0x20,
  0x33,
  0x00,
];

const Map<String, Set<String>> _requiredColumns = {
  'learning_packs': {
    'id',
    'version',
    'title',
    'description',
    'language_code',
    'language_name',
    'language_native_name',
    'source_kind',
    'source_file_name',
    'source_sha256',
    'source_page_count',
  },
  'source_words': {
    'pack_id',
    'id',
    'sort_index',
    'headword',
    'reading',
    'part_of_speech',
    'sense_key',
    'definitions_json',
    'examples_json',
    'forms_json',
    'questions_json',
  },
};

/// Creates the temporary directory used while inspecting a picked database.
typedef LearningContentTempDirectoryFactory = Future<Directory> Function();

/// Reads learning materials from a First Sentence SQLite snapshot.
///
/// The picked bytes are copied to a temporary database opened read-only. Only
/// `learning_packs` and `source_words` are read; plans, progress, configuration
/// and chat tables are deliberately ignored.
Future<LearningContentFile> decodeLearningContentSqlite(
  Uint8List bytes, {
  required int currentDatabaseSchemaVersion,
  LearningContentTempDirectoryFactory? tempDirectoryFactory,
}) async {
  _checkHeader(bytes);

  Directory? directory;
  Database? database;
  try {
    try {
      directory =
          await (tempDirectoryFactory ??
              () => Directory.systemTemp.createTemp(
                'langrage-content-sqlite-',
              ))();
      final file = File(p.join(directory.path, 'content.sqlite'));
      await file.writeAsBytes(bytes, flush: true);
      try {
        database = sqlite3.open(file.path, mode: OpenMode.readOnly);
      } on Object {
        throw _format('The SQLite database is damaged and cannot be read.');
      }
    } on LearningFormatException {
      rethrow;
    } on Object {
      throw _format('The SQLite file could not be prepared for import.');
    }

    try {
      _validateIntegrity(database);
      _validateVersion(database, currentDatabaseSchemaVersion);
      _validateSchema(database);
      return LearningContentFile(packs: _readPacks(database));
    } on LearningFormatException {
      rethrow;
    } on Object catch (error) {
      throw _format('The SQLite learning data is invalid: $error');
    }
  } finally {
    try {
      database?.close();
    } on Object {
      // Cleanup must not mask the decoder's real error.
    }
    try {
      if (directory != null && await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } on Object {
      // The OS may retain a short-lived handle; the temp directory is harmless.
    }
  }
}

void _checkHeader(Uint8List bytes) {
  if (bytes.length < _sqliteHeader.length) {
    throw _format('The selected file is not a SQLite database.');
  }
  for (var index = 0; index < _sqliteHeader.length; index++) {
    if (bytes[index] != _sqliteHeader[index]) {
      throw _format('The selected file is not a SQLite database.');
    }
  }
}

void _validateIntegrity(Database database) {
  final result = database.select('PRAGMA integrity_check');
  final verdict = result.isEmpty ? null : result.first.values.first;
  if (verdict != 'ok') {
    throw _format('The SQLite database is damaged and cannot be read.');
  }
}

void _validateVersion(Database database, int currentDatabaseSchemaVersion) {
  final result = database.select('PRAGMA user_version');
  final value = result.isEmpty ? null : result.first.values.first;
  if (value is! int || value <= 0) {
    throw _format('The selected file is not a First Sentence app database.');
  }
  if (value > currentDatabaseSchemaVersion) {
    throw _format(
      'The SQLite database was created by a newer app version '
      '(schema v$value). Update the app before importing it.',
    );
  }
}

void _validateSchema(Database database) {
  final tableNames = database
      .select("SELECT name FROM sqlite_master WHERE type = 'table'")
      .map((row) => row['name'])
      .whereType<String>()
      .toSet();

  for (final entry in _requiredColumns.entries) {
    final table = entry.key;
    if (!tableNames.contains(table)) {
      throw _format(
        'The SQLite database is missing required learning tables: $table.',
      );
    }
    final columns = database
        .select('PRAGMA table_info("$table")')
        .map((row) => row['name'])
        .whereType<String>()
        .toSet();
    final missing = entry.value.difference(columns);
    if (missing.isNotEmpty) {
      throw _format(
        'The SQLite database is missing required columns in $table: '
        '${missing.toList()..sort()}.',
      );
    }
  }
}

List<LearningPack> _readPacks(Database database) {
  final rows = database.select(
    'SELECT id, version, title, description, language_code, language_name, '
    'language_native_name, source_kind, source_file_name, source_sha256, '
    'source_page_count FROM learning_packs ORDER BY rowid',
  );
  if (rows.isEmpty) {
    throw _format('The SQLite database does not contain learning materials.');
  }

  return [for (final row in rows) _packFromRow(database, row)];
}

LearningPack _packFromRow(Database database, Row row) {
  final packId = _requiredString(row['id'], 'learning_packs.id');
  final words = database
      .select(
        'SELECT id, headword, reading, part_of_speech, sense_key, '
        'definitions_json, examples_json, forms_json, questions_json '
        'FROM source_words WHERE pack_id = ? '
        'ORDER BY sort_index, rowid',
        [packId],
      )
      .map(_wordFromRow)
      .toList(growable: false);

  final sourceKind = _optionalString(
    row['source_kind'],
    'learning_packs.source_kind',
  );
  return LearningPack(
    id: packId,
    version: _requiredInt(row['version'], 'learning_packs.version'),
    title: _requiredString(row['title'], 'learning_packs.title'),
    description: _optionalString(
      row['description'],
      'learning_packs.description',
    ),
    language: LearningLanguage(
      code: _requiredString(
        row['language_code'],
        'learning_packs.language_code',
      ),
      name: _requiredString(
        row['language_name'],
        'learning_packs.language_name',
      ),
      nativeName: _optionalString(
        row['language_native_name'],
        'learning_packs.language_native_name',
      ),
    ),
    source: sourceKind == null
        ? null
        : LearningSourceMetadata(
            kind: sourceKind,
            fileName: _optionalString(
              row['source_file_name'],
              'learning_packs.source_file_name',
            ),
            sha256: _optionalString(
              row['source_sha256'],
              'learning_packs.source_sha256',
            ),
            pageCount: _optionalInt(
              row['source_page_count'],
              'learning_packs.source_page_count',
            ),
          ),
    words: words,
  );
}

LearningWord _wordFromRow(Row row) {
  return learningWordFromPersistedColumns(
    id: _requiredString(row['id'], 'source_words.id'),
    headword: _requiredString(row['headword'], 'source_words.headword'),
    reading: _optionalString(row['reading'], 'source_words.reading'),
    partOfSpeech: _optionalString(
      row['part_of_speech'],
      'source_words.part_of_speech',
    ),
    senseKey: _requiredString(row['sense_key'], 'source_words.sense_key'),
    definitionsJson: _requiredString(
      row['definitions_json'],
      'source_words.definitions_json',
    ),
    examplesJson: _requiredString(
      row['examples_json'],
      'source_words.examples_json',
    ),
    formsJson: _requiredString(row['forms_json'], 'source_words.forms_json'),
    questionsJson: _requiredString(
      row['questions_json'],
      'source_words.questions_json',
    ),
  );
}

String _requiredString(Object? value, String column) {
  if (value is String) return value;
  throw _format('The SQLite learning data is invalid: $column is not text.');
}

String? _optionalString(Object? value, String column) {
  if (value == null || value is String) return value as String?;
  throw _format('The SQLite learning data is invalid: $column is not text.');
}

int _requiredInt(Object? value, String column) {
  if (value is int) return value;
  throw _format(
    'The SQLite learning data is invalid: $column is not an integer.',
  );
}

int? _optionalInt(Object? value, String column) {
  if (value == null || value is int) return value as int?;
  throw _format(
    'The SQLite learning data is invalid: $column is not an integer.',
  );
}

LearningFormatException _format(String message) {
  return LearningFormatException([
    LearningValidationError(path: r'$', message: message),
  ]);
}
