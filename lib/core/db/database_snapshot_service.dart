import 'dart:io';

import 'package:drift/drift.dart';
import 'package:sqlite3/sqlite3.dart';

import 'app_database.dart';
import '../io/snapshot_file_gateway.dart';
import '../io/transfer_file_limits.dart';

/// Thrown when a picked snapshot file is not a usable app database.
class SnapshotFormatException implements Exception {
  const SnapshotFormatException(this.code, this.message);

  static const String notSqliteCode = 'notSqlite';
  static const String corruptCode = 'corrupt';
  static const String newerSchemaCode = 'newerSchema';
  static const String notAppSnapshotCode = 'notAppSnapshot';
  static const String fileTooLargeCode = 'fileTooLarge';

  final String code;
  final String message;

  @override
  // Surfaces only the localized message: this lands in the UI via
  // '$error' in the snapshot controller.
  String toString() => message;
}

/// Categories a partial snapshot can cover. [SnapshotSection.values] is the
/// FK-safe processing order (catalog-style categories may be added ahead of
/// dependents when cross-category constraints appear).
enum SnapshotSection {
  learningMaterials,
  languageCatalog,
  aiServices,
  conversationRoles,
  voicePreferences,
  chatRecords,
}

/// Read-only metadata shown before a snapshot is restored.
class SnapshotPreview {
  const SnapshotPreview({
    required this.schemaVersion,
    required this.availableSections,
    this.encryptedApiKeyEnvelopeJson,
  });

  final int schemaVersion;
  final Set<SnapshotSection> availableSections;
  final String? encryptedApiKeyEnvelopeJson;

  bool get hasEncryptedApiKeys => encryptedApiKeyEnvelopeJson != null;
}

/// Tables introduced in the latest schema; older snapshots may omit them.
const Set<String> _optionalTablesForOlderSnapshots = <String>{
  'learning_reminder_settings',
  'local_ai_activity_days',
  'tts_settings',
};

const String apiKeyTableName = 'langrage_transfer_api_keys';
const String apiKeyEnvelopeFormat = 'langrage.api-key-envelope.v1';
const String _apiKeyRowId = 'api_keys';

/// Exports and imports database snapshot files.
///
/// A full snapshot contains every table of the running database (learning
/// data and progress, AI settings, roles, voices, chats, all spaces). A
/// partial snapshot copies only the selected categories into a fresh schema.
/// On-disk voice audio files and API keys from the secure store are never
/// part of a snapshot.
class DatabaseSnapshotService {
  DatabaseSnapshotService({
    required this._database,
    required this._gateway,
    DateTime Function()? clock,
    this.maxBytes = maxSnapshotTransferFileBytes,
  }) : _clock = clock ?? DateTime.now;

  final AppDatabase _database;
  final SnapshotFileGateway _gateway;
  final DateTime Function() _clock;
  final int maxBytes;

  /// Test hook: overrides the two renames of [replaceDatabaseFile]
  /// (live->backup, incoming->live) to inject swap failures.
  /// Test hook: overrides the two renames of [replaceDatabaseFile]
  /// (live->backup, incoming->live) to inject swap failures.
  Future<void> Function(String fromPath, String toPath)? renameOverride;

  /// Writes a consistent snapshot of the live database with `VACUUM INTO`
  /// and shares it.
  Future<void> exportSnapshot({String? encryptedApiKeyEnvelopeJson}) async {
    final liveFile = await resolveDatabaseFile();
    final tempPath = _tempPath(liveFile.path, 'snapshot-tmp');
    final tempFile = File(tempPath);
    if (await tempFile.exists()) {
      await tempFile.delete();
    }
    try {
      await _database.customStatement('VACUUM INTO ?', [tempPath]);
      if (encryptedApiKeyEnvelopeJson != null) {
        _writeApiKeyEnvelope(tempFile, encryptedApiKeyEnvelopeJson);
      }
      final bytes = await tempFile.readAsBytes();
      await _gateway.shareSqliteFile(
        fileName: _fileName(_clock()),
        bytes: bytes,
      );
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    }
  }

  /// Exports only [sections] into a fresh database file.
  ///
  /// A full `VACUUM INTO` copy of the live database provides the source rows
  /// and schema; the target starts from that schema with nothing copied but
  /// the selected categories.
  Future<void> exportPartialSnapshot(
    Set<SnapshotSection> sections, {
    String? encryptedApiKeyEnvelopeJson,
  }) async {
    if (sections.isEmpty) {
      throw ArgumentError.value(sections, 'sections', 'Must not be empty.');
    }
    final liveFile = await resolveDatabaseFile();
    final sourcePath = _tempPath(liveFile.path, 'partial-src-tmp');
    final targetPath = _tempPath(liveFile.path, 'partial-out-tmp');
    final sourceFile = File(sourcePath);
    final targetFile = File(targetPath);
    await _deleteIfExists(sourceFile);
    await _deleteIfExists(targetFile);
    try {
      await _database.customStatement('VACUUM INTO ?', [sourcePath]);
      final target = sqlite3.open(targetPath);
      // `ATTACH` with a bound parameter needs SQLite >= 3.45; the bundled
      // sqlite3 (pinned in pubspec.lock) satisfies that on all platforms.
      target.execute('ATTACH DATABASE ? AS src', [sourcePath]);
      try {
        target.execute('PRAGMA foreign_keys = OFF');
        final schemaRows = target
            .select(
              "SELECT sql FROM src.sqlite_master "
              "WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%'",
            )
            .toList();
        for (final row in schemaRows) {
          target.execute(row.values.first! as String);
        }
        // Carry the schema version over: without it drift treats the file
        // as brand new and re-runs onCreate over the existing tables.
        final userVersion =
            target.select('PRAGMA src.user_version').first.values.first! as int;
        target.execute('PRAGMA user_version = $userVersion');
        for (final section in SnapshotSection.values) {
          if (!sections.contains(section)) {
            continue;
          }
          for (final table in _tablesFor(section)) {
            final name = table.actualTableName;
            target.execute(
              'INSERT INTO main."$name" SELECT * FROM src."$name"',
            );
          }
          if (section == SnapshotSection.learningMaterials) {
            target.execute(
              "INSERT INTO main.sync_state SELECT * FROM src.sync_state "
              "WHERE key LIKE 'local_learning.daily_queue_generated.%'",
            );
          }
        }
      } finally {
        target.close();
      }
      if (encryptedApiKeyEnvelopeJson != null) {
        _writeApiKeyEnvelope(targetFile, encryptedApiKeyEnvelopeJson);
      }
      final bytes = await targetFile.readAsBytes();
      await _gateway.shareSqliteFile(
        fileName: _fileName(_clock()),
        bytes: bytes,
      );
    } finally {
      await _deleteIfExists(sourceFile);
      await _deleteIfExists(targetFile);
    }
  }

  /// Inspects [bytes] as a snapshot this app version can open.
  ///
  /// Writes a temporary copy so the check never touches the live database.
  Future<SnapshotPreview> inspectSnapshot(
    Uint8List bytes, {
    required int currentSchemaVersion,
  }) async {
    if (bytes.length > maxBytes) {
      throw const SnapshotFormatException(
        SnapshotFormatException.fileTooLargeCode,
        '快照文件超过导入上限。',
      );
    }
    _checkHeader(bytes);
    final tempFile = await _writeTempCopy(bytes, 'validate-tmp');
    try {
      final db = sqlite3.open(tempFile.path, mode: OpenMode.readOnly);
      try {
        final integrity = db.select('PRAGMA integrity_check');
        final verdict = integrity.isEmpty ? '' : integrity.first.values.first;
        if (verdict != 'ok') {
          throw const SnapshotFormatException(
            SnapshotFormatException.corruptCode,
            '快照文件已损坏，无法导入。',
          );
        }
        final version = db.select('PRAGMA user_version').first.values.first;
        if (version is! int || version <= 0) {
          throw const SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '所选文件不是本应用的数据快照。',
          );
        }
        if (version > currentSchemaVersion) {
          throw SnapshotFormatException(
            SnapshotFormatException.newerSchemaCode,
            '快照来自更新版本的应用（schema v$version），请先升级应用再导入。',
          );
        }
        final unsupportedSchemaObjects = db
            .select(
              "SELECT type, name FROM sqlite_master "
              "WHERE type IN ('trigger', 'view') "
              "OR (type = 'table' AND lower(trim(sql)) LIKE "
              "'create virtual table%')",
            )
            .toList();
        if (unsupportedSchemaObjects.isNotEmpty) {
          throw const SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '快照包含不受支持的数据库对象，无法导入。',
          );
        }
        final tableNames = db
            .select("SELECT name FROM sqlite_master WHERE type = 'table'")
            .map((row) => row.values.first! as String)
            .toSet();
        String? encryptedApiKeyEnvelopeJson;
        if (tableNames.contains(apiKeyTableName)) {
          final rows = db
              .select(
                'SELECT id, format, envelope_json FROM "$apiKeyTableName"',
              )
              .toList();
          if (rows.length != 1) {
            throw const SnapshotFormatException(
              SnapshotFormatException.corruptCode,
              '快照的密钥信封格式无效。',
            );
          }
          final row = rows.first.values;
          final envelopeJson = row[2];
          if (row[0] != _apiKeyRowId ||
              row[1] != apiKeyEnvelopeFormat ||
              envelopeJson is! String ||
              envelopeJson.isEmpty) {
            throw const SnapshotFormatException(
              SnapshotFormatException.corruptCode,
              '快照的密钥信封格式无效。',
            );
          }
          encryptedApiKeyEnvelopeJson = envelopeJson;
        }
        final expectedTables = <String>{
          'sync_state',
          for (final section in SnapshotSection.values)
            for (final table in _tablesFor(section)) table.actualTableName,
        };
        if (version < currentSchemaVersion) {
          expectedTables.removeAll(_optionalTablesForOlderSnapshots);
        }
        final missingTables = expectedTables.difference(tableNames);
        if (missingTables.isNotEmpty) {
          throw const SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '所选文件不是本应用的数据快照。',
          );
        }
        if (version == currentSchemaVersion) {
          _validateCurrentSnapshotColumns(db);
        }
        final availableSections = <SnapshotSection>{
          for (final section in SnapshotSection.values)
            if (_tablesFor(section)
                .any((table) => tableNames.contains(table.actualTableName)))
              section,
        };
        if (availableSections.isEmpty) {
          throw const SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '所选文件不是本应用的数据快照。',
          );
        }
        return SnapshotPreview(
          schemaVersion: version,
          availableSections: Set<SnapshotSection>.unmodifiable(
            availableSections,
          ),
          encryptedApiKeyEnvelopeJson: encryptedApiKeyEnvelopeJson,
        );
      } finally {
        db.close();
      }
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    }
  }

  /// Backwards-compatible validation entry point.
  Future<SnapshotPreview> validateSnapshot(
    Uint8List bytes, {
    required int currentSchemaVersion,
  }) => inspectSnapshot(bytes, currentSchemaVersion: currentSchemaVersion);

  /// Swaps the database file for [bytes].
  ///
  /// The caller must have closed the live [AppDatabase] first. The previous
  /// file is kept until the new one is in place and restored on failure, so
  /// the app never loses its data to a partial swap.
  Future<void> replaceDatabaseFile(Uint8List bytes) async {
    _checkHeader(bytes);
    final liveFile = await resolveDatabaseFile();
    final livePath = liveFile.path;
    final incomingPath = _tempPath(livePath, 'import-tmp');
    final backupPath = _tempPath(livePath, 'previous-tmp');
    final incoming = File(incomingPath);
    final backup = File(backupPath);
    await incoming.writeAsBytes(bytes, flush: true);
    for (final sidecar in ['$livePath-wal', '$livePath-shm']) {
      final sidecarFile = File(sidecar);
      if (await sidecarFile.exists()) {
        await sidecarFile.delete();
      }
    }
    if (await backup.exists()) {
      await backup.delete();
    }
    var swapped = false;
    try {
      if (await liveFile.exists()) {
        await _rename(livePath, backupPath);
      }
      await _rename(incomingPath, livePath);
      swapped = true;
    } on Object {
      // Restore the previous database on any failure.
      final restored = File(backupPath);
      if (!swapped && await restored.exists() && !await liveFile.exists()) {
        await _rename(backupPath, livePath);
      }
      rethrow;
    } finally {
      if (await incoming.exists()) {
        await incoming.delete();
      }
      if (await backup.exists()) {
        await backup.delete();
      }
    }
  }

  /// Replaces every selected category with the rows from a partial snapshot.
  ///
  /// Validation runs first; the snapshot is then `ATTACH`ed (outside the
  /// transaction — SQLite forbids ATTACH inside one) and each category is
  /// deleted and copied back in FK-safe order inside a single transaction.
  Future<void> importPartialSnapshot(
    Uint8List bytes,
    Set<SnapshotSection> sections,
  ) async {
    if (sections.isEmpty) {
      throw ArgumentError.value(sections, 'sections', 'Must not be empty.');
    }
    await validateSnapshot(
      bytes,
      currentSchemaVersion: _database.schemaVersion,
    );
    final liveFile = await resolveDatabaseFile();
    final snapPath = _tempPath(liveFile.path, 'partial-in-tmp');
    final snapFile = File(snapPath);
    await _deleteIfExists(snapFile);
    await snapFile.writeAsBytes(bytes, flush: true);
    try {
      // Same SQLite >= 3.45 note as the partial-export ATTACH above.
      await _database.customStatement('ATTACH DATABASE ? AS snapshot_restore', [
        snapPath,
      ]);
      try {
        await _database.transaction(() async {
          // Children first on delete.
          for (final section in SnapshotSection.values.reversed) {
            if (!sections.contains(section)) {
              continue;
            }
            final tables = _tablesFor(section).reversed.toList();
            for (final table in tables) {
              final name = table.actualTableName;
              if (!await _snapshotHasTable(name)) {
                continue;
              }
              await _database.customUpdate(
                'DELETE FROM "$name"',
                updates: {table},
              );
            }
            if (section == SnapshotSection.learningMaterials) {
              await _database.customUpdate(
                "DELETE FROM sync_state WHERE key LIKE "
                "'local_learning.daily_queue_generated.%'",
                updates: {_database.syncState},
              );
            }
          }
          // Parents first on copy.
          for (final section in SnapshotSection.values) {
            if (!sections.contains(section)) {
              continue;
            }
            for (final table in _tablesFor(section)) {
              final name = table.actualTableName;
              if (!await _snapshotHasTable(name)) {
                continue;
              }
              await _copySnapshotTable(table);
            }
            if (section == SnapshotSection.learningMaterials) {
              await _copySnapshotTable(
                _database.syncState,
                where: "key LIKE 'local_learning.daily_queue_generated.%'",
              );
            }
          }
        });
      } finally {
        // Never let a DETACH failure mask the transaction result: a
        // lingering attachment only affects this connection until it
        // closes, which is harmless.
        try {
          await _database.customStatement('DETACH DATABASE snapshot_restore');
        } on Object {
          // Ignored on purpose (see comment above).
        }
      }
    } finally {
      if (await snapFile.exists()) {
        await snapFile.delete();
      }
    }
  }

  Future<void> _rename(String fromPath, String toPath) async {
    final override = renameOverride;
    if (override != null) {
      await override(fromPath, toPath);
      return;
    }
    await File(fromPath).rename(toPath);
  }

  /// Copies only columns understood by both the live schema and the snapshot.
  ///
  /// Older snapshots legitimately miss columns added by later migrations.
  /// `SELECT *` would fail on those files, while this projection lets SQLite
  /// apply the live column defaults and keeps current snapshots lossless.
  Future<void> _copySnapshotTable(
    TableInfo<Table, dynamic> table, {
    String? where,
  }) async {
    final name = table.actualTableName;
    final snapshotColumns = await _snapshotColumns(name);
    final liveColumns = table.$columns
        .map((column) => column.name)
        .where(snapshotColumns.contains)
        .toList(growable: false);
    if (liveColumns.isEmpty) {
      throw const SnapshotFormatException(
        SnapshotFormatException.notAppSnapshotCode,
        '快照的表结构与当前版本不兼容。',
      );
    }

    final quotedColumns = liveColumns.map(_quoteIdentifier).join(', ');
    final whereClause = where == null ? '' : ' WHERE $where';
    await _database.customUpdate(
      'INSERT INTO main.${_quoteIdentifier(name)} ($quotedColumns) '
      'SELECT $quotedColumns FROM '
      'snapshot_restore.${_quoteIdentifier(name)}$whereClause',
      updates: {table},
    );
  }

  Future<Set<String>> _snapshotColumns(String tableName) async {
    final rows = await _database
        .customSelect(
          'PRAGMA snapshot_restore.table_info('
          '${_quoteIdentifier(tableName)})',
        )
        .get();
    return {
      for (final row in rows)
        if (row.read<String>('name') case final String name) name,
    };
  }

  Future<bool> _snapshotHasTable(String name) async {
    final rows = await _database
        .customSelect(
          "SELECT 1 FROM snapshot_restore.sqlite_master "
          "WHERE type = 'table' AND name = ?",
          variables: [Variable<String>(name)],
        )
        .get();
    return rows.isNotEmpty;
  }

  void _validateCurrentSnapshotColumns(Database snapshot) {
    for (final table in _allSnapshotTables()) {
      final tableName = table.actualTableName;
      final actualColumns = snapshot
          .select('PRAGMA table_info(${_quoteIdentifier(tableName)})')
          .map((row) => row['name'])
          .whereType<String>()
          .toSet();
      final expectedColumns = table.$columns
          .map((column) => column.name)
          .toSet();
      if (!actualColumns.containsAll(expectedColumns)) {
        throw const SnapshotFormatException(
          SnapshotFormatException.notAppSnapshotCode,
          '快照的表结构与当前版本不匹配。',
        );
      }
    }
  }

  Iterable<TableInfo<Table, dynamic>> _allSnapshotTables() sync* {
    yield _database.syncState;
    for (final section in SnapshotSection.values) {
      yield* _tablesFor(section);
    }
  }

  /// Tables of one category in FK-safe order (parents before children).
  List<TableInfo<Table, dynamic>> _tablesFor(SnapshotSection section) {
    final db = _database;
    return switch (section) {
      SnapshotSection.learningMaterials => [
        db.learningPacks,
        db.sourceWords,
        db.canonicalWords,
        db.canonicalQuestions,
        db.canonicalWordSources,
        db.learningPlans,
        db.learningPlanMaterials,
        db.learningReminderSettings,
        db.learningCards,
        db.reviewEvents,
        db.attempts,
        db.dailyItems,
        db.questionProgress,
      ],
      SnapshotSection.languageCatalog => [db.learningLanguages],
      SnapshotSection.aiServices => [
        db.llmProfiles,
        db.llmActiveProfiles,
        db.ttsSettings,
      ],
      SnapshotSection.conversationRoles => [
        db.conversationRoles,
        db.conversationRoleSettings,
      ],
      SnapshotSection.voicePreferences => [
        db.voiceProfiles,
        db.voiceSettings,
        db.voicePresetSettings,
        db.voiceAssets,
      ],
      SnapshotSection.chatRecords => [
        db.chatSessions,
        db.chatMessages,
        db.audioSegments,
        db.contextSummaries,
        db.localAiActivityDays,
      ],
    };
  }

  String _tempPath(String livePath, String suffix) => '$livePath.$suffix';

  Future<void> _deleteIfExists(File file) async {
    if (await file.exists()) {
      await file.delete();
    }
  }

  void _checkHeader(Uint8List bytes) {
    final header = 'SQLite format 3\x00';
    if (bytes.length < header.length ||
        String.fromCharCodes(bytes.sublist(0, header.length)) != header) {
      throw const SnapshotFormatException(
        SnapshotFormatException.notSqliteCode,
        '所选文件不是数据库快照文件。',
      );
    }
  }

  String _quoteIdentifier(String name) => '"${name.replaceAll('"', '""')}"';

  Future<File> _writeTempCopy(Uint8List bytes, String suffix) async {
    final liveFile = await resolveDatabaseFile();
    final tempPath = _tempPath(liveFile.path, suffix);
    final tempFile = File(tempPath);
    if (await tempFile.exists()) {
      await tempFile.delete();
    }
    await tempFile.writeAsBytes(bytes, flush: true);
    return tempFile;
  }

  Future<Uint8List> withoutTransferApiKeys(Uint8List bytes) async {
    final tempFile = await _writeTempCopy(bytes, 'strip-transfer-tmp');
    try {
      final db = sqlite3.open(tempFile.path);
      try {
        db.execute('DROP TABLE IF EXISTS "$apiKeyTableName"');
      } finally {
        db.close();
      }
      return await tempFile.readAsBytes();
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    }
  }

  void _writeApiKeyEnvelope(File file, String envelopeJson) {
    final db = sqlite3.open(file.path);
    try {
      db.execute(
        'CREATE TABLE IF NOT EXISTS "$apiKeyTableName" ('
        'id TEXT PRIMARY KEY, '
        'format TEXT NOT NULL, '
        'envelope_json TEXT NOT NULL'
        ')',
      );
      db.execute('DELETE FROM "$apiKeyTableName"');
      final statement = db.prepare(
        'INSERT INTO "$apiKeyTableName" (id, format, envelope_json) '
        'VALUES (?, ?, ?)',
      );
      try {
        statement.execute([_apiKeyRowId, apiKeyEnvelopeFormat, envelopeJson]);
      } finally {
        statement.close();
      }
    } finally {
      db.close();
    }
  }

  String _fileName(DateTime at) {
    final utc = at.toUtc();
    String two(int value) => value.toString().padLeft(2, '0');
    return 'langrage-snapshot-'
        '${utc.year}${two(utc.month)}${two(utc.day)}'
        '-${two(utc.hour)}${two(utc.minute)}${two(utc.second)}.sqlite';
  }
}

/// Chinese labels for the snapshot section picker.
extension SnapshotSectionLabel on SnapshotSection {
  String get label => switch (this) {
    SnapshotSection.learningMaterials => '学习资料与进度',
    SnapshotSection.languageCatalog => '语言目录',
    SnapshotSection.aiServices => 'AI 服务设置',
    SnapshotSection.conversationRoles => '对话角色',
    SnapshotSection.voicePreferences => '音色参数',
    SnapshotSection.chatRecords => '聊天记录',
  };
}
