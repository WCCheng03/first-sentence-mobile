import 'dart:convert';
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
  });

  final int schemaVersion;
  final Set<SnapshotSection> availableSections;
  final String? encryptedApiKeyEnvelopeJson;
  final int excludedCloneVoiceCount;

  bool get hasEncryptedApiKeys => encryptedApiKeyEnvelopeJson != null;
}

const String apiKeyTableName = 'langrage_transfer_api_keys';
const String apiKeyEnvelopeFormat = 'langrage.api-key-envelope.v1';
const String _apiKeyRowId = 'api_keys';
const String _voiceProfilesTableName = 'voice_profiles';
const String _voiceAssetsTableName = 'voice_assets';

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
      _finalizeConfigurationSnapshot(
        tempFile.path,
        configurationSnapshotSections.toSet(),
      );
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
    final configurationSections = sections.intersection(
      configurationSnapshotSections.toSet(),
    );
    if (configurationSections.isEmpty) {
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
        for (final section in configurationSnapshotSections) {
          if (!configurationSections.contains(section)) {
            continue;
          }
          for (final table in _tablesFor(section)) {
            final name = table.actualTableName;
            if (name == _voiceAssetsTableName) {
              // Clone sample metadata is local-only.
              continue;
            }
            final where = name == _voiceProfilesTableName
                ? " WHERE source_kind <> 'clone'"
                : '';
            target.execute(
              'INSERT INTO main."$name" SELECT * FROM src."$name"$where',
            );
          }
          if (section == SnapshotSection.learningMaterials) {
            target.execute(
              "INSERT INTO main.sync_state SELECT * FROM src.sync_state "
              "WHERE key LIKE 'local_learning.daily_queue_generated.%'",
            );
          }
        }
        if (configurationSections.contains(SnapshotSection.voicePreferences)) {
          _sanitizeCloneVoiceRows(target);
        }
        _writeSnapshotManifest(target, configurationSections);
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
        if (version != currentSchemaVersion) {
          throw SnapshotFormatException(
            SnapshotFormatException.notAppSnapshotCode,
            '快照 schema v$version 与当前 schema v$currentSchemaVersion 不兼容，'
            '请重新导出配置。',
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

  void _validateCurrentSnapshotData(Database snapshot) {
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
    for (final row in snapshot.select(
      'SELECT id, director_fields_json FROM conversation_roles',
    )) {
      final json = row['director_fields_json'];
      if (json is! String) {
        _throwCorruptRoleData();
      }
      try {
        final decoded = jsonDecode(json);
        if (decoded is! Map<String, dynamic>) {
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
    final voiceAssetIds = snapshot
        .select('SELECT id FROM voice_assets')
        .map((row) => row['id'])
        .whereType<String>()
        .toSet();
    for (final row in snapshot.select(
      'SELECT name, source_kind, preset_voice_id, design_prompt, '
      'sample_asset_id, playback_rate, pace FROM voice_profiles',
    )) {
      final name = row['name'];
      final sourceKind = row['source_kind'];
      final playbackRate = row['playback_rate'];
      final pace = row['pace'];
      if (name is! String ||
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
      switch (sourceKind) {
        case 'presetCopy':
          if (row['preset_voice_id'] is! String ||
              (row['preset_voice_id'] as String).trim().isEmpty) {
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
      'SELECT pace FROM voice_preset_settings',
    )) {
      if (row['pace'] is! String || !validVoicePaces.contains(row['pace'])) {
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

  void _finalizeConfigurationSnapshot(
    String path,
    Set<SnapshotSection> sections,
  ) {
    final snapshot = sqlite3.open(path);
    try {
      snapshot.execute('BEGIN IMMEDIATE');
      try {
        _deleteChatRecords(snapshot);
        _sanitizeCloneVoiceRows(snapshot);
        _writeSnapshotManifest(snapshot, sections);
        snapshot.execute('COMMIT');
      } on Object {
        snapshot.execute('ROLLBACK');
        rethrow;
      }
    } finally {
      snapshot.close();
    }
  }

  void _deleteChatRecords(Database snapshot) {
    for (final table in [
      'context_summaries',
      'audio_segments',
      'chat_messages',
      'chat_sessions',
      'local_ai_activity_days',
    ]) {
      snapshot.execute('DELETE FROM "$table"');
    }
    snapshot.execute(
      "DELETE FROM sync_state "
      "WHERE key LIKE 'local_ai.conversation_sequence.%'",
    );
  }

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
