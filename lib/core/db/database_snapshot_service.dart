import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../ai/cloud_engine_config.dart';
import 'app_database.dart';
import '../io/snapshot_file_gateway.dart';
import '../io/transfer_file_limits.dart';
import '../../features/local_ai/domain/conversation_style.dart';
import '../../features/local_ai/domain/space_id.dart';
import '../../features/local_ai/domain/voice_preset_catalog.dart';
import '../../features/local_learning/domain/config_transfer.dart';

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

/// The only categories allowed in a configuration snapshot.
const List<SnapshotSection> configurationSnapshotSections = [
  SnapshotSection.learningMaterials,
  SnapshotSection.languageCatalog,
  SnapshotSection.aiServices,
  SnapshotSection.conversationRoles,
  SnapshotSection.voicePreferences,
];

const String snapshotManifestTableName = 'langrage_snapshot_manifest';

bool isCompleteConfigurationScope(Set<SnapshotSection> sections) {
  return sections.length == configurationSnapshotSections.length &&
      sections.containsAll(configurationSnapshotSections);
}

/// Read-only metadata shown before a snapshot is restored.
class SnapshotPreview {
  const SnapshotPreview({
    required this.schemaVersion,
    required this.availableSections,
    this.encryptedApiKeyEnvelopeJson,
    this.excludedCloneVoiceCount = 0,
    this.sourceLackedFishVoicesTable = false,
  });

  final int schemaVersion;
  final Set<SnapshotSection> availableSections;
  final String? encryptedApiKeyEnvelopeJson;
  final int excludedCloneVoiceCount;
  final bool sourceLackedFishVoicesTable;

  bool get hasEncryptedApiKeys => encryptedApiKeyEnvelopeJson != null;
}

const String apiKeyTableName = 'langrage_transfer_api_keys';
const String apiKeyEnvelopeFormat = 'langrage.api-key-envelope.v1';
const String _apiKeyRowId = 'api_keys';
const String _conversationRolesTableName = 'conversation_roles';
const String _fishVoicesTableName = 'fish_voices';
const String _voiceProfilesTableName = 'voice_profiles';
const String _voiceAssetsTableName = 'voice_assets';
const Set<String> _sentencePracticeTableNames = {
  'sentence_practice_sessions',
  'sentence_practice_items',
  'sentence_practice_attempts',
};
const String _conversationRoleSnapshotColumns = '''
id,
space_id,
name,
tagline,
template_id,
director_prompt,
director_fields_json,
revision,
'unassigned' AS source_kind,
NULL AS preset_voice_id,
NULL AS design_prompt,
NULL AS sample_asset_id,
1.0 AS playback_rate,
'natural' AS pace,
'' AS emotion,
'' AS accent,
'' AS role,
'' AS custom_instruction,
created_at,
updated_at
''';

/// Exports and imports database snapshot files.
///
/// A full configuration snapshot contains every non-chat category of the
/// running database (learning data and progress, AI settings, roles and
/// voices). A partial snapshot copies only the selected configuration
/// categories into a fresh schema. On-disk voice audio files, chat records and
/// API keys from the secure store are never part of a snapshot.
class DatabaseSnapshotService {
  DatabaseSnapshotService({
    required this._database,
    required this._gateway,
    DateTime Function()? clock,
    String Function()? newId,
    this.maxBytes = maxSnapshotTransferFileBytes,
  }) : _clock = clock ?? DateTime.now,
       _newId = newId ?? const Uuid().v4;

  final AppDatabase _database;
  final SnapshotFileGateway _gateway;
  final DateTime Function() _clock;
  final String Function() _newId;
  final int maxBytes;

  /// Test hook: overrides the two renames of [replaceDatabaseFile]
  /// (live->backup, incoming->live) to inject swap failures.
  /// Test hook: overrides the two renames of [replaceDatabaseFile]
  /// (live->backup, incoming->live) to inject swap failures.
  Future<void> Function(String fromPath, String toPath)? renameOverride;

  /// Writes a consistent configuration snapshot by projecting the selected
  /// section rows into a fresh schema and sharing it.
  Future<void> exportSnapshot({String? encryptedApiKeyEnvelopeJson}) async {
    await _exportConfigurationSnapshot(
      configurationSnapshotSections.toSet(),
      encryptedApiKeyEnvelopeJson,
    );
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
    final configurationSections = sections.intersection(
      configurationSnapshotSections.toSet(),
    );
    if (configurationSections.isEmpty) {
      throw ArgumentError.value(sections, 'sections', 'Must not be empty.');
    }
    await _exportConfigurationSnapshot(
      configurationSections,
      encryptedApiKeyEnvelopeJson,
    );
  }

  Future<void> _exportConfigurationSnapshot(
    Set<SnapshotSection> sections,
    String? encryptedApiKeyEnvelopeJson,
  ) async {
    final liveFile = await resolveDatabaseFile();
    final targetPath = _tempPath(liveFile.path, 'config-out-tmp');
    final targetFile = File(targetPath);
    await _deleteIfExists(targetFile);
    try {
      final target = sqlite3.open(targetPath);
      try {
        await _inLiveReadTransaction(() async {
          target.execute('BEGIN IMMEDIATE');
          target.execute('PRAGMA foreign_keys = OFF');
          final tableRows = await _database
              .customSelect(
                'SELECT sql FROM sqlite_master '
                "WHERE type = 'table' AND sql IS NOT NULL "
                "AND name NOT LIKE 'sqlite_%'",
              )
              .get();
          for (final row in tableRows) {
            target.execute(row.read<String>('sql'));
          }
          final indexRows = await _database
              .customSelect(
                'SELECT sql FROM sqlite_master '
                "WHERE type = 'index' AND sql IS NOT NULL "
                "AND name NOT LIKE 'sqlite_%'",
              )
              .get();
          for (final row in indexRows) {
            target.execute(row.read<String>('sql'));
          }
          target.execute('PRAGMA user_version = ${_database.schemaVersion}');
          for (final section in configurationSnapshotSections) {
            if (!sections.contains(section)) {
              continue;
            }
            for (final table in _tablesFor(section)) {
              final name = table.actualTableName;
              if (name == _voiceAssetsTableName) {
                // Clone sample metadata is local-only.
                continue;
              }
              await _copyLiveTableToSnapshot(
                target,
                name,
                columns: name == _conversationRolesTableName
                    ? _conversationRoleSnapshotColumns
                    : null,
                where: name == _voiceProfilesTableName
                    ? "source_kind <> 'clone'"
                    : null,
              );
            }
            if (section == SnapshotSection.learningMaterials) {
              await _copyLiveTableToSnapshot(
                target,
                _database.syncState.actualTableName,
                where: "key LIKE 'local_learning.daily_queue_generated.%'",
              );
            }
          }
          if (sections.contains(SnapshotSection.voicePreferences)) {
            _sanitizeCloneVoiceRows(target);
          }
          _writeSnapshotManifest(target, sections);
          target.execute('COMMIT');
        });
      } catch (_) {
        try {
          target.execute('ROLLBACK');
        } on Object {
          // The target is isolated and will be deleted below.
        }
        rethrow;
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
      await _deleteIfExists(targetFile);
    }
  }

  Future<void> _inLiveReadTransaction(Future<void> Function() action) {
    // Drift's transaction helper uses BEGIN IMMEDIATE. A configuration export
    // only reads the live database, so a deferred transaction avoids blocking
    // writers while still pinning every schema and row read to one snapshot.
    return _database.exclusively(() async {
      await _database.customStatement('BEGIN');
      try {
        await action();
        await _database.customStatement('COMMIT');
      } catch (_) {
        try {
          await _database.customStatement('ROLLBACK');
        } on Object {
          // Preserve the original export failure.
        }
        rethrow;
      }
    });
  }

  Future<void> _copyLiveTableToSnapshot(
    Database target,
    String tableName, {
    String? columns,
    String? where,
  }) async {
    final projection = columns ?? '*';
    final whereClause = where == null ? '' : ' WHERE $where';
    final rows = await _database
        .customSelect(
          'SELECT $projection FROM ${_quoteIdentifier(tableName)}$whereClause',
        )
        .get();
    if (rows.isEmpty) {
      return;
    }
    final names = rows.first.data.keys.toList(growable: false);
    final quotedColumns = names.map(_quoteIdentifier).join(', ');
    final placeholders = List.filled(names.length, '?').join(', ');
    final statement = target.prepare(
      'INSERT INTO ${_quoteIdentifier(tableName)} '
      '($quotedColumns) VALUES ($placeholders)',
    );
    try {
      for (final row in rows) {
        statement.execute([for (final name in names) row.data[name]]);
      }
    } finally {
      statement.close();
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
      final sourceVersionProbe = sqlite3.open(
        tempFile.path,
        mode: OpenMode.readOnly,
      );
      final int sourceVersion;
      final bool sourceLackedFishVoicesTable;
      try {
        final integrity = sourceVersionProbe.select('PRAGMA integrity_check');
        final verdict = integrity.isEmpty ? '' : integrity.first.values.first;
        if (verdict != 'ok') {
          throw const SnapshotFormatException(
            SnapshotFormatException.corruptCode,
            '快照文件已损坏，无法导入。',
          );
        }
        final probedVersion = sourceVersionProbe
            .select('PRAGMA user_version')
            .first
            .values
            .first;
        if (probedVersion is! int || probedVersion <= 0) {
          throw const SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '所选文件不是本应用的数据快照。',
          );
        }
        sourceVersion = probedVersion;
        sourceLackedFishVoicesTable = sourceVersionProbe.select(
          "SELECT 1 FROM sqlite_master "
          "WHERE type = 'table' AND name = ?",
          [_fishVoicesTableName],
        ).isEmpty;
      } finally {
        sourceVersionProbe.close();
      }
      if (sourceVersion > currentSchemaVersion) {
        throw SnapshotFormatException(
          SnapshotFormatException.newerSchemaCode,
          '快照来自更新版本的应用（schema v$sourceVersion），请先升级应用再导入。',
        );
      }
      final canMigrateLegacy =
          currentSchemaVersion == 26 &&
          sourceVersion >= 23 &&
          sourceVersion < currentSchemaVersion;
      if (sourceVersion != currentSchemaVersion && !canMigrateLegacy) {
        throw SnapshotFormatException(
          SnapshotFormatException.notAppSnapshotCode,
          '快照 schema v$sourceVersion 与当前 schema v$currentSchemaVersion 不兼容，'
          '请重新导出配置。',
        );
      }
      if (canMigrateLegacy) {
        try {
          final migrated = AppDatabase.forTesting(NativeDatabase(tempFile));
          try {
            await migrated.customSelect('SELECT 1').get();
          } finally {
            await migrated.close();
          }
        } on Object {
          throw const SnapshotFormatException(
            SnapshotFormatException.corruptCode,
            '快照中的旧版数据无法迁移，请重新导出配置。',
          );
        }
      }

      final db = sqlite3.open(tempFile.path, mode: OpenMode.readOnly);
      try {
        final rawVersion = db.select('PRAGMA user_version').first.values.first;
        if (rawVersion is! int || rawVersion != currentSchemaVersion) {
          throw SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '快照 schema v$rawVersion 与当前 schema v$currentSchemaVersion 不兼容，'
            '请重新导出配置。',
          );
        }
        final version = sourceVersion;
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
        final missingTables = expectedTables.difference(tableNames);
        if (missingTables.isNotEmpty) {
          throw const SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '所选文件不是本应用的数据快照。',
          );
        }
        _validateCurrentSnapshotColumns(db);
        _validateCurrentSnapshotData(db);
        final availableSections = _readSnapshotManifest(db, tableNames);
        final cloneVoiceCount =
            db.select(
                  'SELECT COUNT(*) AS count FROM '
                  '$_voiceProfilesTableName WHERE source_kind = ?',
                  ['clone'],
                ).first['count']
                as int;
        return SnapshotPreview(
          schemaVersion: version,
          availableSections: Set<SnapshotSection>.unmodifiable(
            availableSections,
          ),
          encryptedApiKeyEnvelopeJson: encryptedApiKeyEnvelopeJson,
          excludedCloneVoiceCount: cloneVoiceCount,
          sourceLackedFishVoicesTable: sourceLackedFishVoicesTable,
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

  /// Number of local clone profiles omitted from both export scopes.
  Future<int> countCloneVoicesForExport() async {
    final count = _database.voiceProfiles.id.count();
    final row =
        await (_database.selectOnly(_database.voiceProfiles)
              ..addColumns([count])
              ..where(_database.voiceProfiles.sourceKind.equals('clone')))
            .getSingle();
    return row.read(count) ?? 0;
  }

  /// Atomically merges all five non-chat configuration sections.
  Future<AiConfigRestoreResult?> importConfigurationSnapshot(
    Uint8List bytes,
  ) async {
    final preview = await inspectSnapshot(
      bytes,
      currentSchemaVersion: _database.schemaVersion,
    );
    if (!isCompleteConfigurationScope(preview.availableSections)) {
      throw const SnapshotFormatException(
        SnapshotFormatException.notAppSnapshotCode,
        '该快照仅包含部分配置，请使用部分类别恢复。',
      );
    }
    return importPartialSnapshot(
      bytes,
      Set<SnapshotSection>.of(preview.availableSections),
    );
  }

  /// Adds this device's clone profile and sample-asset metadata to a full
  /// snapshot without ever adding or copying the audio files themselves.
  Future<Uint8List> prepareFullSnapshotForImport(Uint8List bytes) async {
    final preview = await inspectSnapshot(
      bytes,
      currentSchemaVersion: _database.schemaVersion,
    );
    if (!isCompleteConfigurationScope(preview.availableSections)) {
      throw const SnapshotFormatException(
        SnapshotFormatException.notAppSnapshotCode,
        '该快照仅包含部分配置，请使用部分类别恢复。',
      );
    }
    final cloneRows = await _database
        .customSelect(
          'SELECT * FROM $_voiceProfilesTableName WHERE source_kind = ?',
          variables: const [Variable<String>('clone')],
        )
        .get();
    final assetRows = await _database
        .customSelect('SELECT * FROM $_voiceAssetsTableName')
        .get();
    final preparedFile = await _writeTempCopy(bytes, 'prepared-import-tmp');
    try {
      final snapshot = sqlite3.open(preparedFile.path);
      try {
        snapshot.execute('BEGIN IMMEDIATE');
        try {
          snapshot.execute('DELETE FROM "$_voiceAssetsTableName"');
          snapshot.execute(
            'DELETE FROM "$_voiceProfilesTableName" WHERE source_kind = ?',
            ['clone'],
          );
          _insertRows(snapshot, _voiceAssetsTableName, assetRows);
          _insertRows(snapshot, _voiceProfilesTableName, cloneRows);
          snapshot.execute('COMMIT');
        } on Object {
          snapshot.execute('ROLLBACK');
          rethrow;
        }
      } finally {
        snapshot.close();
      }
      final prepared = await preparedFile.readAsBytes();
      await inspectSnapshot(
        prepared,
        currentSchemaVersion: _database.schemaVersion,
      );
      return prepared;
    } finally {
      await _deleteIfExists(preparedFile);
    }
  }

  /// Swaps the database file for [bytes].
  ///
  /// The caller must have closed the live [AppDatabase] first. The previous
  /// file is kept until the new one is in place and restored on failure, so
  /// the app never loses its data to a partial swap.
  Future<void> replaceDatabaseFile(Uint8List bytes) async {
    final preview = await inspectSnapshot(
      bytes,
      currentSchemaVersion: _database.schemaVersion,
    );
    if (!isCompleteConfigurationScope(preview.availableSections)) {
      throw const SnapshotFormatException(
        SnapshotFormatException.notAppSnapshotCode,
        '部分配置快照不能用于整库文件替换。',
      );
    }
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
  /// Validation runs first; the snapshot is then migrated to the current
  /// schema and `ATTACH`ed (outside the transaction — SQLite forbids ATTACH
  /// inside one). AI configuration ids are remapped inside the same
  /// transaction so local history keeps resolvable refs and no stale key can
  /// be read through a changed destination.
  Future<AiConfigRestoreResult?> importPartialSnapshot(
    Uint8List bytes,
    Set<SnapshotSection> sections,
  ) async {
    if (sections.isEmpty) {
      throw ArgumentError.value(sections, 'sections', 'Must not be empty.');
    }
    final preview = await validateSnapshot(
      bytes,
      currentSchemaVersion: _database.schemaVersion,
    );
    final unsupportedSections = sections.difference(preview.availableSections);
    if (unsupportedSections.isNotEmpty) {
      throw SnapshotFormatException(
        SnapshotFormatException.notAppSnapshotCode,
        '快照不包含所选类别：'
        '${unsupportedSections.map((section) => section.label).join('、')}。',
      );
    }
    final liveFile = await resolveDatabaseFile();
    final snapPath = _tempPath(liveFile.path, 'partial-in-tmp');
    final snapFile = File(snapPath);
    await _deleteIfExists(snapFile);
    await snapFile.writeAsBytes(bytes, flush: true);
    try {
      await _migrateSnapshotFile(snapFile, preview.schemaVersion);
      // Same SQLite >= 3.45 note as the partial-export ATTACH above.
      await _database.customStatement('ATTACH DATABASE ? AS snapshot_restore', [
        snapPath,
      ]);
      try {
        return await _database.transaction(() async {
          final aiPlan = sections.contains(SnapshotSection.aiServices)
              ? await _planAiConfigRestore(
                  sections,
                  sourceLackedFishVoicesTable:
                      preview.sourceLackedFishVoicesTable,
                )
              : null;

          // Children first on delete.
          for (final section in SnapshotSection.values.reversed) {
            if (!sections.contains(section)) {
              continue;
            }
            if (section == SnapshotSection.aiServices) {
              await _clearAiServices(aiPlan!);
              continue;
            }
            final tables = _tablesFor(section).reversed.toList();
            for (final table in tables) {
              final name = table.actualTableName;
              // Schema v23 predates fish_voices. For an AI-services
              // replacement, an absent table means an empty incoming library.
              final missingV23FishLibrary =
                  section == SnapshotSection.aiServices &&
                  name == _fishVoicesTableName;
              final missingLegacyPracticeTable =
                  section == SnapshotSection.learningMaterials &&
                  _sentencePracticeTableNames.contains(name);
              if (!await _snapshotHasTable(name) &&
                  !missingV23FishLibrary &&
                  !missingLegacyPracticeTable) {
                continue;
              }
              if (name == _voiceAssetsTableName) {
                continue;
              }
              final where = name == _voiceProfilesTableName
                  ? " WHERE source_kind <> 'clone'"
                  : '';
              await _database.customUpdate(
                'DELETE FROM "$name"$where',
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
            if (section == SnapshotSection.aiServices) {
              await _copyAiServices(aiPlan!);
              continue;
            }
            for (final table in _tablesFor(section)) {
              final name = table.actualTableName;
              if (!await _snapshotHasTable(name)) {
                continue;
              }
              if (name == _voiceAssetsTableName) {
                continue;
              }
              await _copySnapshotTable(
                table,
                where: name == _voiceProfilesTableName
                    ? "source_kind <> 'clone'"
                    : null,
              );
            }
            if (section == SnapshotSection.learningMaterials) {
              await _copySnapshotTable(
                _database.syncState,
                where: "key LIKE 'local_learning.daily_queue_generated.%'",
              );
            }
          }
          if (aiPlan != null) {
            await _rewriteImportedSessionReferences(aiPlan, sections);
          }
          return aiPlan?.toResult();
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

  Future<void> _migrateSnapshotFile(File file, int sourceVersion) async {
    if (sourceVersion == _database.schemaVersion) {
      return;
    }
    final migrated = AppDatabase.forTesting(NativeDatabase(file));
    try {
      await migrated.customSelect('SELECT 1').get();
    } finally {
      await migrated.close();
    }
  }

  Future<_AiRestorePlan> _planAiConfigRestore(
    Set<SnapshotSection> sections, {
    required bool sourceLackedFishVoicesTable,
  }) async {
    final incoming = await _readCloudConfigs('snapshot_restore.');
    final local = await _readCloudConfigs('main.');
    final incomingByRef = {for (final record in incoming) record.ref: record};
    final localByRef = {for (final record in local) record.ref: record};
    final retained = await _findProtectedCloudRefs(
      sections: sections,
      localByRef: localByRef,
    );
    final orderedIncoming = incoming.toList()
      ..sort((a, b) => a.ref.toString().compareTo(b.ref.toString()));
    final used = <CloudConfigRef>{...localByRef.keys, ...incomingByRef.keys};
    final refMap = <CloudConfigRef, CloudConfigRef>{};
    final targetIdentities = <CloudConfigRef, String>{};
    for (final record in orderedIncoming) {
      final localRecord = localByRef[record.ref];
      var target = record.ref;
      if (localRecord != null &&
          localRecord.credentialTargetIdentity !=
              record.credentialTargetIdentity) {
        do {
          final suffix = _newId().trim();
          if (suffix.isEmpty) {
            throw StateError('generated cloud provider id is empty');
          }
          target = record.ref.copyWith(id: '${record.ref.id}-import-$suffix');
        } while (used.contains(target));
      }
      used.add(target);
      refMap[record.ref] = target;
      targetIdentities[record.ref] = record.credentialTargetIdentity;
    }

    final compatibleIncomingSameRef = <CloudConfigRef>{
      for (final record in incoming)
        if (refMap[record.ref] == record.ref &&
            localByRef[record.ref]?.credentialTargetIdentity ==
                record.credentialTargetIdentity)
          record.ref,
    };
    final preserved = <CloudConfigRef>{
      for (final ref in retained)
        if (!compatibleIncomingSameRef.contains(ref) &&
            localByRef.containsKey(ref))
          ref,
    };
    final delete = <CloudConfigRef>{
      for (final record in local)
        if (!compatibleIncomingSameRef.contains(record.ref) &&
            !preserved.contains(record.ref))
          record.ref,
    };
    return _AiRestorePlan(
      incoming: orderedIncoming,
      local: local,
      refMap: refMap,
      retainedRefs: retained,
      preservedRefs: preserved,
      credentialRefsToDelete: delete,
      targetIdentities: targetIdentities,
      sourceLackedFishVoicesTable: sourceLackedFishVoicesTable,
    );
  }

  Future<Set<CloudConfigRef>> _findProtectedCloudRefs({
    required Set<SnapshotSection> sections,
    required Map<CloudConfigRef, _CloudConfigRecord> localByRef,
  }) async {
    final protected = <CloudConfigRef>{};
    if (!sections.contains(SnapshotSection.chatRecords)) {
      final sessions = await _database.select(_database.chatSessions).get();
      for (final session in sessions) {
        final space = SpaceId.parse(session.spaceId);
        final llmId = session.llmConfigId?.trim();
        if (llmId != null && llmId.isNotEmpty) {
          protected.add(
            CloudConfigRef(space: space, modality: AiModality.llm, id: llmId),
          );
        }
        final ttsId = session.ttsConfigId?.trim();
        if (ttsId != null && ttsId.isNotEmpty) {
          protected.add(
            CloudConfigRef(space: space, modality: AiModality.tts, id: ttsId),
          );
        }
      }
    }
    if (!sections.contains(SnapshotSection.learningMaterials)) {
      final practices = await _database
          .select(_database.sentencePracticeSessions)
          .get();
      final llmRefsById = <String, List<CloudConfigRef>>{};
      for (final ref in localByRef.keys) {
        if (ref.modality == AiModality.llm) {
          llmRefsById.putIfAbsent(ref.id, () => <CloudConfigRef>[]).add(ref);
        }
      }
      for (final practice in practices) {
        final id = practice.llmConfigId?.trim();
        if (id == null || id.isEmpty) {
          continue;
        }
        protected.addAll(llmRefsById[id] ?? const <CloudConfigRef>[]);
      }
    }
    return <CloudConfigRef>{
      for (final ref in protected)
        if (localByRef.containsKey(ref)) ref,
    };
  }

  Future<List<_CloudConfigRecord>> _readCloudConfigs(String prefix) async {
    final records = <_CloudConfigRecord>[];
    await _collectCloudConfigs(
      prefix: prefix,
      tableName: _database.llmProfiles.actualTableName,
      modality: AiModality.llm,
      records: records,
    );
    for (final modality in const [AiModality.asr, AiModality.tts]) {
      await _collectCloudConfigs(
        prefix: prefix,
        tableName: _database.voiceProviderProfiles.actualTableName,
        modality: modality,
        records: records,
      );
    }
    return records;
  }

  Future<void> _collectCloudConfigs({
    required String prefix,
    required String tableName,
    required AiModality modality,
    required List<_CloudConfigRecord> records,
  }) async {
    final where = modality == AiModality.llm
        ? ''
        : " WHERE modality = '${modality.name}'";
    final rows = await _database
        .customSelect(
          'SELECT * FROM $prefix${_quoteIdentifier(tableName)}$where',
        )
        .get();
    for (final row in rows) {
      final data = Map<String, Object?>.of(row.data);
      final id = data['id'];
      final spaceId = data['space_id'];
      if (id is! String || id.trim().isEmpty || spaceId is! String) {
        throw const SnapshotFormatException(
          SnapshotFormatException.corruptCode,
          '快照中的云端模型配置已损坏。',
        );
      }
      final ref = CloudConfigRef(
        space: SpaceId.parse(spaceId),
        modality: modality,
        id: id,
      );
      final endpoint = CloudEndpoint(
        baseUrl: data['base_url'] as String? ?? '',
        path: modality == AiModality.llm
            ? data['endpoint_path'] as String? ?? ''
            : data['endpoint_path'] as String? ?? '',
      );
      final CloudAuthConfig auth;
      if (modality == AiModality.llm) {
        final header = data['auth_header_name'];
        final template = data['auth_value_template'];
        auth =
            header is String && header.trim().isNotEmpty && template is String
            ? CloudAuthConfig.header(
                headerName: header,
                valueTemplate: template,
              )
            : const CloudAuthConfig.none();
      } else {
        auth = CloudAuthConfig.fromJson(<String, Object?>{
          'mode': data['auth_mode'] ?? 'header',
          'headerName': data['auth_header_name'],
          'valueTemplate': data['auth_value_template'],
        });
      }
      records.add(
        _CloudConfigRecord(
          ref: ref,
          tableName: tableName,
          credentialTargetIdentity:
              '${endpoint.normalizedKey}|${auth.normalizedKey}',
          data: data,
        ),
      );
    }
  }

  Future<void> _clearAiServices(_AiRestorePlan plan) async {
    final tables = <TableInfo<Table, dynamic>>[
      _database.llmProfiles,
      _database.llmActiveProfiles,
      _database.voiceProviderProfiles,
      _database.cloudActiveProviders,
      _database.fishVoices,
      _database.ttsSettings,
    ];
    for (final table in tables) {
      await _database.customUpdate(
        'DELETE FROM ${_quoteIdentifier(table.actualTableName)}',
        updates: {table},
      );
    }
    for (final record in plan.local) {
      if (!plan.preservedRefs.contains(record.ref)) {
        continue;
      }
      final data = Map<String, Object?>.of(record.data)..['is_archived'] = 1;
      final table = _tableForCloudConfig(record.ref.modality);
      await _insertMainRows(table, [data]);
    }
  }

  Future<void> _copyAiServices(_AiRestorePlan plan) async {
    final llmRows = <Map<String, Object?>>[];
    final voiceRows = <Map<String, Object?>>[];
    for (final record in plan.incoming) {
      final target = plan.refMap[record.ref]!;
      final data = Map<String, Object?>.of(record.data)..['id'] = target.id;
      if (record.ref.modality == AiModality.llm) {
        llmRows.add(data);
      } else {
        voiceRows.add(data);
      }
    }
    await _insertMainRows(_database.llmProfiles, llmRows);
    await _copyAiActiveRows(plan);
    await _insertMainRows(_database.voiceProviderProfiles, voiceRows);
    await _copyCloudActiveRows(plan);
    if (!plan.sourceLackedFishVoicesTable &&
        await _snapshotHasTable(_database.fishVoices.actualTableName)) {
      await _insertSnapshotRows(_database.fishVoices);
    }
    if (await _snapshotHasTable(_database.ttsSettings.actualTableName)) {
      await _insertSnapshotRows(_database.ttsSettings);
    }
  }

  Future<void> _copyAiActiveRows(_AiRestorePlan plan) async {
    final table = _database.llmActiveProfiles;
    if (!await _snapshotHasTable(table.actualTableName)) {
      return;
    }
    final rows = await _database
        .customSelect(
          'SELECT * FROM snapshot_restore.${_quoteIdentifier(table.actualTableName)}',
        )
        .get();
    final projected = <Map<String, Object?>>[];
    for (final row in rows) {
      final data = Map<String, Object?>.of(row.data);
      final spaceId = data['space_id'];
      final profileId = data['profile_id'];
      if (spaceId is String && profileId is String) {
        final source = CloudConfigRef(
          space: SpaceId.parse(spaceId),
          modality: AiModality.llm,
          id: profileId,
        );
        data['profile_id'] = plan.refMap[source]?.id ?? profileId;
      }
      projected.add(data);
    }
    await _insertMainRows(table, projected);
  }

  Future<void> _copyCloudActiveRows(_AiRestorePlan plan) async {
    final table = _database.cloudActiveProviders;
    if (!await _snapshotHasTable(table.actualTableName)) {
      return;
    }
    final rows = await _database
        .customSelect(
          'SELECT * FROM snapshot_restore.${_quoteIdentifier(table.actualTableName)}',
        )
        .get();
    final projected = <Map<String, Object?>>[];
    for (final row in rows) {
      final data = Map<String, Object?>.of(row.data);
      final spaceId = data['space_id'];
      final modalityValue = data['modality'];
      final providerId = data['provider_id'];
      if (spaceId is String &&
          modalityValue is String &&
          providerId is String) {
        final source = CloudConfigRef(
          space: SpaceId.parse(spaceId),
          modality: AiModality.fromWire(modalityValue),
          id: providerId,
        );
        data['provider_id'] = plan.refMap[source]?.id ?? providerId;
      }
      projected.add(data);
    }
    await _insertMainRows(table, projected);
  }

  Future<void> _insertSnapshotRows(TableInfo<Table, dynamic> table) async {
    final rows = await _database
        .customSelect(
          'SELECT * FROM snapshot_restore.${_quoteIdentifier(table.actualTableName)}',
        )
        .get();
    await _insertMainRows(table, [for (final row in rows) row.data]);
  }

  Future<void> _insertMainRows(
    TableInfo<Table, dynamic> table,
    Iterable<Map<String, Object?>> rows,
  ) async {
    final liveColumns = table.$columns.map((column) => column.name).toSet();
    for (final row in rows) {
      final columns = row.keys
          .where(liveColumns.contains)
          .toList(growable: false);
      if (columns.isEmpty) {
        continue;
      }
      final quoted = columns.map(_quoteIdentifier).join(', ');
      final placeholders = List.filled(columns.length, '?').join(', ');
      await _database.customUpdate(
        'INSERT INTO ${_quoteIdentifier(table.actualTableName)} '
        '($quoted) VALUES ($placeholders)',
        variables: [for (final column in columns) Variable(row[column])],
        updates: {table},
      );
    }
  }

  TableInfo<Table, dynamic> _tableForCloudConfig(AiModality modality) =>
      modality == AiModality.llm
      ? _database.llmProfiles
      : _database.voiceProviderProfiles;

  Future<void> _rewriteImportedSessionReferences(
    _AiRestorePlan plan,
    Set<SnapshotSection> sections,
  ) async {
    if (sections.contains(SnapshotSection.chatRecords)) {
      final sessions = await _database.select(_database.chatSessions).get();
      for (final session in sessions) {
        final space = SpaceId.parse(session.spaceId);
        final llmId = session.llmConfigId?.trim();
        final ttsId = session.ttsConfigId?.trim();
        final mappedLlmId = llmId == null || llmId.isEmpty
            ? null
            : plan
                  .refMap[CloudConfigRef(
                    space: space,
                    modality: AiModality.llm,
                    id: llmId,
                  )]
                  ?.id;
        final mappedTtsId = ttsId == null || ttsId.isEmpty
            ? null
            : plan
                  .refMap[CloudConfigRef(
                    space: space,
                    modality: AiModality.tts,
                    id: ttsId,
                  )]
                  ?.id;
        final llmSnapshot = _rewriteSnapshotJson(
          session.llmSnapshotJson,
          AiModality.llm,
          plan,
        );
        final ttsSnapshot = _rewriteSnapshotJson(
          session.ttsSnapshotJson,
          AiModality.tts,
          plan,
        );
        if (mappedLlmId == llmId &&
            mappedTtsId == ttsId &&
            llmSnapshot == session.llmSnapshotJson &&
            ttsSnapshot == session.ttsSnapshotJson) {
          continue;
        }
        await (_database.update(
          _database.chatSessions,
        )..where((row) => row.id.equals(session.id))).write(
          ChatSessionsCompanion(
            llmConfigId: Value(mappedLlmId),
            ttsConfigId: Value(mappedTtsId),
            llmSnapshotJson: Value(llmSnapshot),
            ttsSnapshotJson: Value(ttsSnapshot),
          ),
        );
      }
    }
    if (sections.contains(SnapshotSection.learningMaterials)) {
      final sessions = await _database
          .select(_database.sentencePracticeSessions)
          .get();
      for (final session in sessions) {
        final id = session.llmConfigId?.trim();
        final source = id == null || id.isEmpty
            ? null
            : plan.incoming
                  .where(
                    (record) =>
                        record.ref.modality == AiModality.llm &&
                        record.ref.id == id,
                  )
                  .map((record) => record.ref)
                  .firstOrNull;
        final mappedId = source == null ? id : plan.refMap[source]?.id;
        final snapshot = _rewriteSnapshotJson(
          session.llmSnapshotJson,
          AiModality.llm,
          plan,
        );
        if (mappedId == id && snapshot == session.llmSnapshotJson) {
          continue;
        }
        await (_database.update(
          _database.sentencePracticeSessions,
        )..where((row) => row.id.equals(session.id))).write(
          SentencePracticeSessionsCompanion(
            llmConfigId: Value(mappedId),
            llmSnapshotJson: Value(snapshot),
          ),
        );
      }
    }
  }

  String? _rewriteSnapshotJson(
    String? source,
    AiModality modality,
    _AiRestorePlan plan,
  ) {
    if (source == null || source.trim().isEmpty) {
      return source;
    }
    try {
      final decoded = jsonDecode(source);
      if (decoded is! Map) {
        return source;
      }
      final json = Map<String, Object?>.from(decoded);
      final refValue = json['ref'];
      if (refValue is! Map) {
        return source;
      }
      final ref = CloudConfigRef.fromJson(Map<String, Object?>.from(refValue));
      if (ref.modality != modality) {
        return source;
      }
      final target = plan.refMap[ref];
      if (target == null || target == ref) {
        return source;
      }
      json['ref'] = target.toJson();
      return jsonEncode(json);
    } on Object {
      return source;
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

  void _validateCurrentSnapshotData(Database snapshot) {
    final fishVoiceIds = <String>{};
    final fishReferencesBySpace = <String, Set<String>>{};
    final fishNamesBySpace = <String, Set<String>>{};
    final controlCharacters = RegExp(r'[\u0000-\u001F\u007F-\u009F]');
    for (final row in snapshot.select(
      'SELECT id, space_id, name, reference_id FROM fish_voices',
    )) {
      final id = row['id'];
      final spaceId = row['space_id'];
      final name = row['name'];
      final referenceId = row['reference_id'];
      if (id is! String ||
          id.trim().isEmpty ||
          controlCharacters.hasMatch(id) ||
          spaceId is! String ||
          spaceId.trim().isEmpty ||
          name is! String ||
          name.trim().isEmpty ||
          name.trim().length > 40 ||
          controlCharacters.hasMatch(name) ||
          referenceId is! String ||
          referenceId.trim().isEmpty ||
          controlCharacters.hasMatch(referenceId)) {
        _throwCorruptFishVoiceData();
      }

      final normalizedId = id.trim();
      final normalizedSpaceId = spaceId.trim();
      final normalizedName = name.trim().toLowerCase();
      final normalizedReferenceId = referenceId.trim();
      if (!fishVoiceIds.add(normalizedId)) {
        _throwCorruptFishVoiceData();
      }
      final names = fishNamesBySpace.putIfAbsent(
        normalizedSpaceId,
        () => <String>{},
      );
      if (!names.add(normalizedName)) {
        _throwCorruptFishVoiceData();
      }
      final references = fishReferencesBySpace.putIfAbsent(
        normalizedSpaceId,
        () => <String>{},
      );
      if (!references.add(normalizedReferenceId)) {
        _throwCorruptFishVoiceData();
      }
    }

    const roleStringFields = {
      'identity',
      'stylePresetId',
      'expressionStyle',
      'relationship',
      'personality',
      'tone',
      'correctionNote',
      'boundaries',
      'speechHabits',
      'performance',
      'languagePractice',
      'conversationStyle',
      'userBrief',
    };
    const roleEnumFields = {
      'responseLength': {'concise', 'balanced', 'detailed'},
      'initiative': {'listening', 'balanced', 'leading'},
      'followUp': {'rare', 'balanced', 'frequent'},
      'humor': {'none', 'light', 'frequent'},
      'correction': {'gentle', 'balanced', 'direct'},
    };
    final knownStylePresetIds = {
      for (final style in conversationStyleTemplates) style.id,
      customStyleTemplateId,
    };
    for (final row in snapshot.select(
      'SELECT name, template_id, director_prompt, director_fields_json '
      'FROM conversation_roles',
    )) {
      if (row['name'] is! String ||
          (row['name'] as String).trim().isEmpty ||
          row['template_id'] is! String ||
          (row['template_id'] as String).trim().isEmpty ||
          row['director_prompt'] is! String ||
          (row['director_prompt'] as String).trim().isEmpty) {
        _throwCorruptRoleData();
      }
      final json = row['director_fields_json'];
      if (json is! String) {
        _throwCorruptRoleData();
      }
      try {
        final decoded = jsonDecode(json);
        if (decoded is! Map<String, dynamic>) {
          _throwCorruptRoleData();
        }
        if (decoded['identity'] is! String ||
            (decoded['identity'] as String).trim().isEmpty) {
          _throwCorruptRoleData();
        }
        final stylePresetId = decoded['stylePresetId'];
        if (stylePresetId != null &&
            (stylePresetId is! String ||
                (stylePresetId.trim().isNotEmpty &&
                    !knownStylePresetIds.contains(stylePresetId)))) {
          _throwCorruptRoleData();
        }
        for (final field in roleStringFields) {
          final value = decoded[field];
          if (value != null && value is! String) {
            _throwCorruptRoleData();
          }
        }
        for (final entry in roleEnumFields.entries) {
          final value = decoded[entry.key];
          if (value != null &&
              (value is! String || !entry.value.contains(value))) {
            _throwCorruptRoleData();
          }
        }
      } on FormatException {
        _throwCorruptRoleData();
      }
    }

    const validVoiceSources = {'presetCopy', 'design', 'clone'};
    const validVoicePaces = {'natural', 'slow', 'verySlow', 'fast', 'veryFast'};
    final knownVoicePresetIds = {
      for (final preset in systemVoicePresets) preset.providerVoiceId,
    };
    final voiceAssetIds = snapshot
        .select('SELECT id FROM voice_assets')
        .map((row) => row['id'])
        .whereType<String>()
        .toSet();
    final voiceProfileIds = <String>{};
    for (final row in snapshot.select(
      'SELECT id, name, source_kind, preset_voice_id, design_prompt, '
      'sample_asset_id, playback_rate, pace FROM voice_profiles',
    )) {
      final id = row['id'];
      final name = row['name'];
      final sourceKind = row['source_kind'];
      final playbackRate = row['playback_rate'];
      final pace = row['pace'];
      if (id is! String ||
          id.trim().isEmpty ||
          name is! String ||
          name.trim().isEmpty ||
          sourceKind is! String ||
          !validVoiceSources.contains(sourceKind) ||
          pace is! String ||
          !validVoicePaces.contains(pace) ||
          playbackRate is! num ||
          !playbackRate.toDouble().isFinite ||
          playbackRate <= 0) {
        _throwCorruptVoiceData();
      }
      voiceProfileIds.add(id);
      switch (sourceKind) {
        case 'presetCopy':
          if (row['preset_voice_id'] is! String ||
              !knownVoicePresetIds.contains(row['preset_voice_id'])) {
            _throwCorruptVoiceData();
          }
        case 'design':
          if (row['design_prompt'] is! String ||
              (row['design_prompt'] as String).trim().isEmpty) {
            _throwCorruptVoiceData();
          }
        case 'clone':
          if (row['sample_asset_id'] is! String ||
              !voiceAssetIds.contains(row['sample_asset_id'])) {
            _throwCorruptVoiceData();
          }
      }
    }

    for (final row in snapshot.select(
      'SELECT kind, relative_path, mime_type, sha256, byte_size '
      'FROM voice_assets',
    )) {
      final byteSize = row['byte_size'];
      if (row['kind'] != 'cloneSample' ||
          row['relative_path'] is! String ||
          (row['relative_path'] as String).trim().isEmpty ||
          row['mime_type'] is! String ||
          (row['mime_type'] as String).trim().isEmpty ||
          row['sha256'] is! String ||
          (row['sha256'] as String).trim().isEmpty ||
          byteSize is! int ||
          byteSize < 0) {
        _throwCorruptVoiceData();
      }
    }

    for (final row in snapshot.select(
      'SELECT preset_voice_id, pace FROM voice_preset_settings',
    )) {
      if (!knownVoicePresetIds.contains(row['preset_voice_id']) ||
          row['pace'] is! String ||
          !validVoicePaces.contains(row['pace'])) {
        _throwCorruptVoiceData();
      }
    }

    for (final row in snapshot.select(
      'SELECT enabled_kind, enabled_preset_voice_id, enabled_profile_id '
      'FROM voice_settings',
    )) {
      switch (row['enabled_kind']) {
        case 'preset':
          if (!knownVoicePresetIds.contains(row['enabled_preset_voice_id'])) {
            _throwCorruptVoiceData();
          }
        case 'custom':
          if (!voiceProfileIds.contains(row['enabled_profile_id'])) {
            _throwCorruptVoiceData();
          }
        default:
          _throwCorruptVoiceData();
      }
    }
  }

  Never _throwCorruptRoleData() {
    throw const SnapshotFormatException(
      SnapshotFormatException.corruptCode,
      '快照中的对话角色数据已损坏，无法导入。',
    );
  }

  Never _throwCorruptVoiceData() {
    throw const SnapshotFormatException(
      SnapshotFormatException.corruptCode,
      '快照中的音色数据已损坏，无法导入。',
    );
  }

  Never _throwCorruptFishVoiceData() {
    throw const SnapshotFormatException(
      SnapshotFormatException.corruptCode,
      '快照中的 Fish 声音数据已损坏，无法导入。',
    );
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
        db.sentencePracticeSessions,
        db.sentencePracticeItems,
        db.sentencePracticeAttempts,
      ],
      SnapshotSection.languageCatalog => [db.learningLanguages],
      SnapshotSection.aiServices => [
        db.llmProfiles,
        db.llmActiveProfiles,
        db.voiceProviderProfiles,
        db.cloudActiveProviders,
        db.fishVoices,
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

  void _writeSnapshotManifest(
    Database snapshot,
    Set<SnapshotSection> sections,
  ) {
    snapshot.execute(
      'CREATE TABLE IF NOT EXISTS "$snapshotManifestTableName" ('
      'section TEXT PRIMARY KEY NOT NULL'
      ')',
    );
    snapshot.execute('DELETE FROM "$snapshotManifestTableName"');
    final insert = snapshot.prepare(
      'INSERT INTO "$snapshotManifestTableName" (section) VALUES (?)',
    );
    try {
      for (final section in configurationSnapshotSections) {
        if (sections.contains(section)) {
          insert.execute([section.name]);
        }
      }
    } finally {
      insert.close();
    }
  }

  Set<SnapshotSection> _readSnapshotManifest(
    Database snapshot,
    Set<String> tableNames,
  ) {
    if (!tableNames.contains(snapshotManifestTableName)) {
      throw const SnapshotFormatException(
        SnapshotFormatException.notAppSnapshotCode,
        '快照缺少配置范围清单，请重新导出配置。',
      );
    }
    final columns = snapshot
        .select('PRAGMA table_info("$snapshotManifestTableName")')
        .map((row) => row['name'])
        .whereType<String>()
        .toSet();
    if (!columns.contains('section')) {
      throw const SnapshotFormatException(
        SnapshotFormatException.corruptCode,
        '快照的配置范围清单已损坏。',
      );
    }
    final values = snapshot
        .select('SELECT section FROM "$snapshotManifestTableName"')
        .map((row) => row['section'])
        .toList(growable: false);
    if (values.isEmpty) {
      throw const SnapshotFormatException(
        SnapshotFormatException.corruptCode,
        '快照的配置范围清单为空。',
      );
    }

    final sections = <SnapshotSection>{};
    for (final value in values) {
      SnapshotSection? matched;
      for (final section in configurationSnapshotSections) {
        if (value == section.name) {
          matched = section;
          break;
        }
      }
      if (matched == null) {
        throw const SnapshotFormatException(
          SnapshotFormatException.corruptCode,
          '快照的配置范围清单包含未知类别。',
        );
      }
      sections.add(matched);
    }
    if (sections.length != values.length) {
      throw const SnapshotFormatException(
        SnapshotFormatException.corruptCode,
        '快照的配置范围清单包含重复类别。',
      );
    }
    return Set<SnapshotSection>.unmodifiable(sections);
  }

  void _sanitizeCloneVoiceRows(Database snapshot) {
    snapshot.execute('DELETE FROM "$_voiceAssetsTableName"');
    snapshot.execute(
      'UPDATE voice_settings SET enabled_kind = ?, '
      'enabled_preset_voice_id = ?, enabled_profile_id = NULL '
      'WHERE enabled_profile_id IN ('
      'SELECT id FROM "$_voiceProfilesTableName" WHERE source_kind = ?'
      ')',
      ['preset', 'mimo_default', 'clone'],
    );
    snapshot.execute(
      'DELETE FROM "$_voiceProfilesTableName" WHERE source_kind = ?',
      ['clone'],
    );
  }

  void _insertRows(Database target, String table, List<QueryRow> rows) {
    for (final row in rows) {
      final values = row.data;
      final columns = values.keys.toList(growable: false);
      final quotedColumns = columns.map(_quoteIdentifier).join(', ');
      final placeholders = List.filled(columns.length, '?').join(', ');
      target.execute(
        'INSERT INTO ${_quoteIdentifier(table)} ($quotedColumns) '
        'VALUES ($placeholders)',
        [for (final column in columns) values[column]],
      );
    }
  }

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

class _CloudConfigRecord {
  const _CloudConfigRecord({
    required this.ref,
    required this.tableName,
    required this.credentialTargetIdentity,
    required this.data,
  });

  final CloudConfigRef ref;
  final String tableName;
  final String credentialTargetIdentity;
  final Map<String, Object?> data;
}

class _AiRestorePlan {
  const _AiRestorePlan({
    required this.incoming,
    required this.local,
    required this.refMap,
    required this.retainedRefs,
    required this.preservedRefs,
    required this.credentialRefsToDelete,
    required this.targetIdentities,
    required this.sourceLackedFishVoicesTable,
  });

  final List<_CloudConfigRecord> incoming;
  final List<_CloudConfigRecord> local;
  final Map<CloudConfigRef, CloudConfigRef> refMap;
  final Set<CloudConfigRef> retainedRefs;
  final Set<CloudConfigRef> preservedRefs;
  final Set<CloudConfigRef> credentialRefsToDelete;
  final Map<CloudConfigRef, String> targetIdentities;
  final bool sourceLackedFishVoicesTable;

  AiConfigRestoreResult toResult() => AiConfigRestoreResult(
    importedRefMap: Map<CloudConfigRef, CloudConfigRef>.unmodifiable(refMap),
    retainedRefs: Set<CloudConfigRef>.unmodifiable(retainedRefs),
    credentialRefsToDelete: Set<CloudConfigRef>.unmodifiable(
      credentialRefsToDelete,
    ),
    importedCredentialTargets: Map<CloudConfigRef, String>.unmodifiable(
      targetIdentities,
    ),
  );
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
