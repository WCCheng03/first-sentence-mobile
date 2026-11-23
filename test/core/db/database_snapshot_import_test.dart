import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:sqlite3/sqlite3.dart';

final DateTime _now = DateTime.utc(2026, 11, 5);

Future<void> _resetLiveFile() async {
  final liveFile = await resolveDatabaseFile();
  for (final path in [liveFile.path, '-wal', '-shm']) {
    final file = File(path);
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late DatabaseSnapshotService service;

  setUp(() async {
    await _resetLiveFile();

    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    service = DatabaseSnapshotService(
      database: db,
      gateway: _NoopSnapshotFileGateway(),
    );
  });

  Future<Uint8List> exportBytesFrom(AppDatabase database) async {
    final liveFile = await resolveDatabaseFile();
    final tempPath = '${liveFile.path}.test-export';
    final tempFile = File(tempPath);
    if (tempFile.existsSync()) {
      tempFile.deleteSync();
    }
    await database.customStatement('VACUUM INTO ?', [tempPath]);
    final bytes = tempFile.readAsBytesSync();
    tempFile.deleteSync();
    return bytes;
  }

  Future<void> seedLanguage(AppDatabase database, String code, String name) {
    return database
        .into(database.learningLanguages)
        .insert(
          LearningLanguagesCompanion.insert(
            code: code,
            name: name,
            nativeName: Value(name),
            createdAt: _now,
            updatedAt: _now,
          ),
        );
  }

  test('validateSnapshot accepts a freshly exported snapshot', () async {
    await seedLanguage(db, 'en', 'English');
    final bytes = await exportBytesFrom(db);
    await service.validateSnapshot(
      bytes,
      currentSchemaVersion: db.schemaVersion,
    );
  });

  test(
    'inspectSnapshot reports schema version and transferable sections',
    () async {
      await seedLanguage(db, 'en', 'English');
      final bytes = await exportBytesFrom(db);

      final preview = await service.inspectSnapshot(
        bytes,
        currentSchemaVersion: db.schemaVersion,
      );

      expect(preview.schemaVersion, db.schemaVersion);
      expect(preview.availableSections, SnapshotSection.values.toSet());
    },
  );

  test('inspectSnapshot rejects an unrelated sqlite file', () async {
    final tempDir = await Directory.systemTemp.createTemp('snapshot-foreign-');
    addTearDown(() => tempDir.delete(recursive: true));
    final database = sqlite3.open('${tempDir.path}/foreign.sqlite');
    database.execute('PRAGMA user_version = ${db.schemaVersion}');
    database.execute('CREATE TABLE learning_languages (code TEXT)');
    database.execute('CREATE TABLE unrelated (id INTEGER PRIMARY KEY)');
    database.close();
    final bytes = File('${tempDir.path}/foreign.sqlite').readAsBytesSync();

    await expectLater(
      service.inspectSnapshot(bytes, currentSchemaVersion: db.schemaVersion),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test(
    'inspectSnapshot rejects files above the configured size limit',
    () async {
      final limited = DatabaseSnapshotService(
        database: db,
        gateway: _NoopSnapshotFileGateway(),
        maxBytes: 16,
      );

      await expectLater(
        limited.inspectSnapshot(
          Uint8List(32),
          currentSchemaVersion: db.schemaVersion,
        ),
        throwsA(
          isA<SnapshotFormatException>().having(
            (error) => error.code,
            'code',
            SnapshotFormatException.fileTooLargeCode,
          ),
        ),
      );
    },
  );

  test('inspectSnapshot rejects an invalid schema version', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-v0-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/v0.sqlite')..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute('PRAGMA user_version = 0');
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test('inspectSnapshot rejects triggers', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-trigger-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/trigger.sqlite')
      ..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute(
      'CREATE TRIGGER snapshot_test_trigger AFTER INSERT ON learning_languages '
      'BEGIN SELECT 1; END',
    );
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test('inspectSnapshot rejects views', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-view-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/view.sqlite')..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute(
      'CREATE VIEW snapshot_test_view AS SELECT code FROM learning_languages',
    );
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test(
    'inspectSnapshot rejects a current-schema table with missing columns',
    () async {
      final bytes = await exportBytesFrom(db);
      final tempDir = await Directory.systemTemp.createTemp(
        'snapshot-columns-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final file = File('${tempDir.path}/columns.sqlite')
        ..writeAsBytesSync(bytes);
      final raw = sqlite3.open(file.path);
      raw.execute('ALTER TABLE learning_packs DROP COLUMN relative_path');
      raw.close();

      await expectLater(
        service.inspectSnapshot(
          file.readAsBytesSync(),
          currentSchemaVersion: db.schemaVersion,
        ),
        throwsA(
          isA<SnapshotFormatException>().having(
            (error) => error.code,
            'code',
            SnapshotFormatException.notAppSnapshotCode,
          ),
        ),
      );
    },
  );

  test('validateSnapshot rejects non-sqlite payloads', () async {
    await expectLater(
      service.validateSnapshot(
        Uint8List.fromList('not a database'.codeUnits),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>()
            .having(
              (error) => error.code,
              'code',
              SnapshotFormatException.notSqliteCode,
            )
            .having((error) => error.toString(), 'toString', '所选文件不是数据库快照文件。'),
      ),
    );
  });

  test('validateSnapshot rejects snapshots from a newer schema', () async {
    final tempDir = await Directory.systemTemp.createTemp('snapshot-ver-');
    addTearDown(() => tempDir.delete(recursive: true));
    final probe = sqlite3.open('${tempDir.path}/newer.sqlite');
    probe.execute('PRAGMA user_version = 999999');
    probe.close();
    await expectLater(
      service.validateSnapshot(
        File('${tempDir.path}/newer.sqlite').readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.newerSchemaCode,
        ),
      ),
    );
  });

  test('replaceDatabaseFile swaps the file for a valid snapshot', () async {
    final liveFile = await resolveDatabaseFile();
    final opened = AppDatabase.forTesting(NativeDatabase(liveFile));
    addTearDown(opened.close);
    await seedLanguage(opened, 'en', 'English');
    final bytes = await exportBytesFrom(opened);

    await seedLanguage(opened, 'fr', 'French');
    await opened.close();
    await service.replaceDatabaseFile(bytes);

    final reopened = AppDatabase.forTesting(NativeDatabase(liveFile));
    addTearDown(reopened.close);
    final codes = await reopened
        .select(reopened.learningLanguages)
        .get()
        .then((rows) => rows.map((row) => row.code).toSet());
    expect(codes, {'en'});
  });

  test(
    'replaceDatabaseFile restores the previous file when the swap fails',
    () async {
      final liveFile = await resolveDatabaseFile();
      final opened = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(opened.close);
      await seedLanguage(opened, 'en', 'English');
      final bytes = await exportBytesFrom(opened);
      await opened.close();

      final renames = <String>[];
      service.renameOverride = (fromPath, toPath) async {
        renames.add('$fromPath -> $toPath');
        if (renames.length == 2) {
          throw FileSystemException('injected swap failure', toPath);
        }
        await File(fromPath).rename(toPath);
      };

      await expectLater(
        service.replaceDatabaseFile(bytes),
        throwsA(isA<FileSystemException>()),
      );
      // live->backup, incoming->live (injected failure), backup->live restore.
      expect(renames, hasLength(3));

      // The previous database is restored and still holds its data.
      final reopened = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(reopened.close);
      final codes = await reopened
          .select(reopened.learningLanguages)
          .get()
          .then((rows) => rows.map((row) => row.code).toSet());
      expect(codes, {'en'});
    },
  );
}

final class _NoopSnapshotFileGateway implements SnapshotFileGateway {
  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}
