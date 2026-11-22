import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import 'local_ai_file_store.dart';

const legacyLocalSpaceMigrationKey = 'legacy_local_space_migration_v1';

class LegacyLocalSpaceReport {
  const LegacyLocalSpaceReport({
    this.movedRows = 0,
    this.copiedFiles = 0,
    this.conflicts = const [],
    this.failedFiles = const [],
  });

  final int movedRows;
  final int copiedFiles;
  final List<String> conflicts;

  /// Legacy files that could not be copied at all. They are left untouched on
  /// disk and reported once; the migration marker is still written so a single
  /// damaged file is never retried on every startup.
  final List<String> failedFiles;
}

/// Best-effort consolidation of the retired account-scoped local AI data into
/// the single guest space.
///
/// Rows that cannot move because an equivalent guest row already exists (or
/// because any other constraint rejects the update) are left in their original
/// space. Files are copied, never moved, and an existing guest file always wins.
class LegacyLocalSpaceMigration {
  LegacyLocalSpaceMigration({required AppDatabase db, required this._files})
    : _database = db;

  static const markerKey = legacyLocalSpaceMigrationKey;

  final AppDatabase _database;
  final LocalAiFileStore _files;

  Future<LegacyLocalSpaceReport> run() async {
    final marker = await (_database.select(
      _database.syncState,
    )..where((table) => table.key.equals(markerKey))).getSingleOrNull();
    if (marker != null) {
      return const LegacyLocalSpaceReport();
    }

    final fileReport = await _copyLegacyFiles();
    late _RowMigrationReport rowReport;
    await _database.transaction(() async {
      rowReport = await _moveLegacyRows();
      await _rewriteMovedFilePaths(fileReport.safeDestinations);
    });
    final conflicts = <String>[...fileReport.conflicts, ...rowReport.conflicts];

    await _database
        .into(_database.syncState)
        .insert(
          SyncStateCompanion.insert(key: markerKey, value: const Value('done')),
          mode: InsertMode.insertOrIgnore,
        );

    return LegacyLocalSpaceReport(
      movedRows: rowReport.movedRows,
      copiedFiles: fileReport.copiedFiles,
      conflicts: List.unmodifiable(conflicts),
      failedFiles: List.unmodifiable(fileReport.failedFiles),
    );
  }

  Future<_RowMigrationReport> _moveLegacyRows() async {
    var movedRows = 0;
    final conflicts = <String>[];

    for (final table in _spaceTables) {
      await _copyNewestConflicts(table);
      movedRows += await _database.customUpdate(
        'UPDATE OR IGNORE ${table.name} '
        'SET space_id = ? WHERE space_id <> ?',
        variables: [
          const Variable<String>('guest'),
          const Variable<String>('guest'),
        ],
      );

      final remaining = await _database
          .customSelect(
            'SELECT ${table.conflictId} AS conflict_id '
            'FROM ${table.name} WHERE space_id <> ?',
            variables: [const Variable<String>('guest')],
          )
          .get();
      for (final row in remaining) {
        conflicts.add('${table.name}:${row.read<String>('conflict_id')}');
      }
    }

    return _RowMigrationReport(movedRows: movedRows, conflicts: conflicts);
  }

  Future<void> _copyNewestConflicts(_SpaceTable table) async {
    if (!table.hasUpdatedAt) {
      return;
    }
    final join = table.businessColumns.isEmpty
        ? '1 = 1'
        : table.businessColumns
              .map((column) => 'guest.$column = legacy.$column')
              .join(' AND ');
    final rows = await _database
        .customSelect(
          'SELECT legacy.rowid AS legacy_rowid, guest.rowid AS guest_rowid '
          'FROM ${table.name} AS legacy '
          'JOIN ${table.name} AS guest '
          'ON guest.space_id = ? AND $join '
          'WHERE legacy.space_id <> ? '
          'AND legacy.updated_at > guest.updated_at',
          variables: [
            const Variable<String>('guest'),
            const Variable<String>('guest'),
          ],
        )
        .get();
    for (final row in rows) {
      await _swapRowData(
        table,
        legacyRowId: row.read<int>('legacy_rowid'),
        guestRowId: row.read<int>('guest_rowid'),
      );
    }
  }

  Future<void> _swapRowData(
    _SpaceTable table, {
    required int legacyRowId,
    required int guestRowId,
  }) async {
    final columns = await _database
        .customSelect('PRAGMA table_info(${table.name})')
        .get();
    final updatable = [
      for (final column in columns)
        if (column.read<int>('pk') == 0 &&
            column.read<String>('name') != 'space_id')
          column.read<String>('name'),
    ];
    if (updatable.isEmpty) {
      return;
    }
    final legacyValues = await _rowValues(
      table,
      rowId: legacyRowId,
      columns: updatable,
    );
    final guestValues = await _rowValues(
      table,
      rowId: guestRowId,
      columns: updatable,
    );
    await _writeRowValues(
      table,
      rowId: guestRowId,
      columns: updatable,
      values: legacyValues,
    );
    await _writeRowValues(
      table,
      rowId: legacyRowId,
      columns: updatable,
      values: guestValues,
    );
  }

  Future<List<Object?>> _rowValues(
    _SpaceTable table, {
    required int rowId,
    required List<String> columns,
  }) async {
    final row = await _database
        .customSelect(
          'SELECT ${columns.join(', ')} FROM ${table.name} WHERE rowid = ?',
          variables: [Variable<int>(rowId)],
        )
        .getSingle();
    return [for (final column in columns) row.data[column]];
  }

  Future<void> _writeRowValues(
    _SpaceTable table, {
    required int rowId,
    required List<String> columns,
    required List<Object?> values,
  }) async {
    final assignments = columns.map((column) => '$column = ?').join(', ');
    await _database.customUpdate(
      'UPDATE ${table.name} SET $assignments WHERE rowid = ?',
      variables: [
        for (final value in values) Variable<Object>(value),
        Variable<int>(rowId),
      ],
    );
  }

  Future<_FileMigrationReport> _copyLegacyFiles() async {
    final sourcePaths = await _files.listFilesUnder('spaces');
    var copiedFiles = 0;
    final conflicts = <String>[];
    final failedFiles = <String>[];
    final safeDestinations = <String>{};

    for (final sourcePath in sourcePaths) {
      final parts = sourcePath.split('/');
      if (parts.length < 3 || parts.first != 'spaces' || parts[1] == 'guest') {
        continue;
      }
      final destinationPath = ['spaces', 'guest', ...parts.skip(2)].join('/');
      try {
        final copied = await _files.copyRelativeIfAbsent(
          sourceRelativePath: sourcePath,
          destinationRelativePath: destinationPath,
        );
        if (copied) {
          copiedFiles++;
        } else {
          // The guest copy already exists and wins; the legacy file stays.
          conflicts.add('file:$sourcePath');
        }
        safeDestinations.add(destinationPath);
      } on Exception catch (error) {
        // One damaged legacy file must not stop the migration or the row
        // moves. The source is left untouched and the failure is reported so
        // it can be inspected, while the marker below prevents retrying the
        // whole batch on every startup.
        failedFiles.add('file:$sourcePath:$error');
      }
    }

    return _FileMigrationReport(
      copiedFiles: copiedFiles,
      conflicts: conflicts,
      failedFiles: failedFiles,
      safeDestinations: safeDestinations,
    );
  }

  /// Points migrated rows at their guest file copies.
  ///
  /// Without this the copies under `spaces/guest` are orphaned and would be
  /// removed by bootstrap cleanup. Rows are only rewritten when a valid guest
  /// copy exists; rows whose file copy failed keep pointing at the preserved
  /// legacy file, so `cleanupOrphans` still sees them as referenced.
  Future<int> _rewriteMovedFilePaths(Set<String> safeDestinations) async {
    var rewritten = 0;

    final assets = await (_database.select(
      _database.voiceAssets,
    )..where((table) => table.spaceId.equals('guest'))).get();
    for (final asset in assets) {
      final destination = _guestEquivalent(asset.relativePath);
      if (destination == null ||
          !safeDestinations.contains(destination) ||
          destination == asset.relativePath) {
        continue;
      }
      await (_database.update(_database.voiceAssets)
            ..where((table) => table.id.equals(asset.id)))
          .write(VoiceAssetsCompanion(relativePath: Value(destination)));
      rewritten++;
    }

    final segments = await (_database.select(
      _database.audioSegments,
    )..where((table) => table.spaceId.equals('guest'))).get();
    for (final segment in segments) {
      final path = segment.relativePath;
      if (path == null) {
        continue;
      }
      final destination = _guestEquivalent(path);
      if (destination == null ||
          !safeDestinations.contains(destination) ||
          destination == path) {
        continue;
      }
      await (_database.update(_database.audioSegments)
            ..where((table) => table.id.equals(segment.id)))
          .write(AudioSegmentsCompanion(relativePath: Value(destination)));
      rewritten++;
    }

    return rewritten;
  }

  String? _guestEquivalent(String relativePath) {
    final parts = relativePath.split('/');
    if (parts.length < 3 ||
        parts.first != 'spaces' ||
        !parts[1].startsWith('user_')) {
      return null;
    }
    parts[1] = 'guest';
    return parts.join('/');
  }
}

const _spaceTables = <_SpaceTable>[
  _SpaceTable(
    'voice_profiles',
    'id',
    businessColumns: ['id'],
    hasUpdatedAt: true,
  ),
  _SpaceTable('voice_settings', 'space_id', hasUpdatedAt: true),
  _SpaceTable(
    'voice_preset_settings',
    "space_id || ':' || preset_voice_id",
    businessColumns: ['preset_voice_id'],
    hasUpdatedAt: true,
  ),
  _SpaceTable(
    'conversation_roles',
    'id',
    businessColumns: ['id'],
    hasUpdatedAt: true,
  ),
  _SpaceTable('conversation_role_settings', 'space_id', hasUpdatedAt: true),
  _SpaceTable('voice_assets', 'id', businessColumns: ['id']),
  _SpaceTable(
    'chat_sessions',
    'id',
    businessColumns: ['id'],
    hasUpdatedAt: true,
  ),
  _SpaceTable(
    'chat_messages',
    'id',
    businessColumns: ['session_id', 'seq'],
    hasUpdatedAt: true,
  ),
  _SpaceTable(
    'audio_segments',
    'id',
    businessColumns: ['message_id', 'seq'],
    hasUpdatedAt: true,
  ),
  _SpaceTable(
    'context_summaries',
    'id',
    businessColumns: ['session_id'],
    hasUpdatedAt: true,
  ),
];

class _SpaceTable {
  const _SpaceTable(
    this.name,
    this.conflictId, {
    this.businessColumns = const [],
    this.hasUpdatedAt = false,
  });

  final String name;
  final String conflictId;
  final List<String> businessColumns;
  final bool hasUpdatedAt;
}

class _RowMigrationReport {
  const _RowMigrationReport({required this.movedRows, required this.conflicts});

  final int movedRows;
  final List<String> conflicts;
}

class _FileMigrationReport {
  const _FileMigrationReport({
    required this.copiedFiles,
    required this.conflicts,
    required this.failedFiles,
    required this.safeDestinations,
  });

  final int copiedFiles;
  final List<String> conflicts;
  final List<String> failedFiles;

  /// Guest destinations that have a valid file (freshly copied or already
  /// existing); only rows pointing at these are rewritten.
  final Set<String> safeDestinations;
}
