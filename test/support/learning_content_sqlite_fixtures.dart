import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Builds a real snapshot using the current app schema from learning packs.
///
/// The repository produces the same rows as the app's content importer so the
/// decoder tests exercise the persisted column contract rather than a
/// hand-written fixture that can drift from production.
Future<Uint8List> buildLearningContentSqlite({
  required List<LearningPack> packs,
  bool includePlan = false,
}) async {
  final database = AppDatabase.forTesting(NativeDatabase.memory());
  final directory = await Directory.systemTemp.createTemp(
    'langrage-content-fixture-',
  );
  final path = p.join(directory.path, 'content.sqlite');
  try {
    final repository = LearningLibraryRepository(database);
    await repository.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: packs)),
    );
    if (includePlan && packs.isNotEmpty) {
      await repository.savePlan(
        languageCode: packs.first.language.code,
        materialIds: packs.map((pack) => pack.id).toList(growable: false),
        dailyNewCount: 5,
      );
    }
    await database.customStatement('VACUUM INTO ?', [path]);
    return Uint8List.fromList(await File(path).readAsBytes());
  } finally {
    await database.close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

/// Pads [bytes] with zeroes. SQLite ignores trailing pages after the database
/// header's page count, so the result remains openable while crossing a byte
/// limit.
Uint8List padSqliteTo(Uint8List bytes, int targetLength) {
  if (bytes.length >= targetLength) return bytes;
  final padded = Uint8List(targetLength);
  padded.setRange(0, bytes.length, bytes);
  return padded;
}

/// Empties `questions_json` in a copy of a built snapshot.
Uint8List clearSqliteQuestions(Uint8List bytes) {
  final directory = Directory.systemTemp.createTempSync(
    'langrage-empty-questions-',
  );
  final path = p.join(directory.path, 'content.sqlite');
  try {
    File(path).writeAsBytesSync(bytes, flush: true);
    final database = sqlite3.open(path);
    try {
      database.execute("UPDATE source_words SET questions_json = '[]'");
    } finally {
      database.close();
    }
    return Uint8List.fromList(File(path).readAsBytesSync());
  } finally {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

/// Rewrites `PRAGMA user_version` in a copied database file.
Uint8List rewriteSqliteUserVersion(Uint8List bytes, int version) {
  final directory = Directory.systemTemp.createTempSync(
    'langrage-content-version-',
  );
  final path = p.join(directory.path, 'content.sqlite');
  try {
    File(path).writeAsBytesSync(bytes, flush: true);
    final database = sqlite3.open(path);
    try {
      database.execute('PRAGMA user_version = $version');
    } finally {
      database.close();
    }
    return Uint8List.fromList(File(path).readAsBytesSync());
  } finally {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  }
}

/// Builds a lean snapshot containing only `learning_packs` and `source_words`.
///
/// Mirrors the local lean-library conversion: a distribution db drops every
/// app table except the two learning tables while keeping the row contract.
Future<Uint8List> buildLeanContentSqlite({
  required List<LearningPack> packs,
}) async {
  final full = await buildLearningContentSqlite(packs: packs);
  final directory = await Directory.systemTemp.createTemp(
    'langrage-lean-fixture-',
  );
  final sourcePath = p.join(directory.path, 'full.sqlite');
  final leanPath = p.join(directory.path, 'lean.sqlite');
  try {
    await File(sourcePath).writeAsBytes(full, flush: true);
    final database = sqlite3.open(sourcePath);
    try {
      const keep = {'learning_packs', 'source_words'};
      final tables = database
          .select(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name NOT LIKE 'sqlite_%'",
          )
          .map((row) => row['name'] as String)
          .toSet();
      for (final table in tables.difference(keep)) {
        database.execute('DROP TABLE "$table"');
      }
      database.execute('VACUUM INTO ?', [leanPath]);
    } finally {
      database.close();
    }
    return Uint8List.fromList(await File(leanPath).readAsBytes());
  } finally {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}
