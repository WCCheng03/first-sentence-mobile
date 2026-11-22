import 'dart:io';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/pronunciation_audio.dart';
import 'pronunciation_audio_file_store.dart';

/// Metadata repository for the rebuildable pronunciation file cache.
class PronunciationAudioRepository {
  PronunciationAudioRepository({required this._database, required this._files});

  final AppDatabase _database;
  final PronunciationAudioFileStore _files;

  Future<PronunciationAudioRecord?> find(String cacheKey) async {
    final query = _database.select(_database.pronunciationAudio)
      ..where((row) => row.cacheKey.equals(cacheKey))
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : _toDomain(row);
  }

  Future<void> upsertReady(PronunciationAudioRecord record) async {
    await _database
        .into(_database.pronunciationAudio)
        .insert(
          _toCompanion(record),
          onConflict: DoUpdate(
            (_) => PronunciationAudioCompanion(
              spokenText: Value(record.text),
              languageCode: Value(record.languageCode),
              voiceId: Value(record.voiceId),
              voiceFingerprint: Value(record.voiceFingerprint),
              relativePath: Value(record.relativePath),
              mimeType: Value(record.mimeType),
              byteSize: Value(record.byteSize),
              sha256: Value(record.sha256),
              createdAt: Value(record.createdAt),
              lastUsedAt: Value(record.lastUsedAt),
            ),
          ),
        );
  }

  Future<void> touch(String cacheKey, DateTime now) async {
    await (_database.update(_database.pronunciationAudio)
          ..where((row) => row.cacheKey.equals(cacheKey)))
        .write(PronunciationAudioCompanion(lastUsedAt: Value(now)));
  }

  Future<void> delete(String cacheKey) async {
    await (_database.delete(
      _database.pronunciationAudio,
    )..where((row) => row.cacheKey.equals(cacheKey))).go();
  }

  Future<Set<String>> referencedRelativePaths() async {
    final query = _database.selectOnly(_database.pronunciationAudio)
      ..addColumns([_database.pronunciationAudio.relativePath]);
    final rows = await query.get();
    return {
      for (final row in rows)
        row.read(_database.pronunciationAudio.relativePath)!,
    };
  }

  Future<List<PronunciationAudioRecord>> listLruOverLimit({
    required int maxCount,
    required int maxBytes,
  }) async {
    final rows = await _lruRows();
    final overLimit = <PronunciationAudioRow>[];
    var remainingCount = rows.length;
    var remainingBytes = rows.fold<int>(0, (sum, row) => sum + row.byteSize);
    for (final row in rows) {
      // Always retain the newest row, even when one file alone exceeds the
      // byte cap. Otherwise the next cache hit would immediately regenerate
      // the same file.
      if (remainingCount <= 1) {
        break;
      }
      final tooMany = remainingCount > maxCount;
      final tooLarge = remainingBytes > maxBytes;
      if (!tooMany && !tooLarge) {
        break;
      }
      overLimit.add(row);
      remainingCount--;
      remainingBytes -= row.byteSize;
    }
    return overLimit.map(_toDomain).toList(growable: false);
  }

  Future<int> prune({required int maxCount, required int maxBytes}) async {
    final overLimit = await listLruOverLimit(
      maxCount: maxCount,
      maxBytes: maxBytes,
    );
    if (overLimit.isEmpty) {
      return 0;
    }
    await _database.batch((batch) {
      for (final record in overLimit) {
        batch.deleteWhere(
          _database.pronunciationAudio,
          (row) => row.cacheKey.equals(record.cacheKey),
        );
      }
    });
    for (final record in overLimit) {
      try {
        await _files.delete(record.relativePath);
      } on FileSystemException {
        // The row is gone; a leftover file is harmless and can be cleaned up
        // by the orphan sweep.
      }
    }
    return overLimit.length;
  }

  Future<List<PronunciationAudioRow>> _lruRows() {
    final query = _database.select(_database.pronunciationAudio)
      ..orderBy([
        (row) => OrderingTerm.asc(row.lastUsedAt),
        (row) => OrderingTerm.asc(row.createdAt),
      ]);
    return query.get();
  }

  PronunciationAudioRecord _toDomain(PronunciationAudioRow row) {
    return PronunciationAudioRecord(
      cacheKey: row.cacheKey,
      text: row.spokenText,
      languageCode: row.languageCode,
      voiceId: row.voiceId,
      voiceFingerprint: row.voiceFingerprint,
      relativePath: row.relativePath,
      mimeType: row.mimeType,
      byteSize: row.byteSize,
      sha256: row.sha256,
      createdAt: row.createdAt.toUtc(),
      lastUsedAt: row.lastUsedAt.toUtc(),
    );
  }

  PronunciationAudioCompanion _toCompanion(PronunciationAudioRecord record) {
    return PronunciationAudioCompanion.insert(
      cacheKey: record.cacheKey,
      spokenText: record.text,
      languageCode: Value(record.languageCode),
      voiceId: record.voiceId,
      voiceFingerprint: record.voiceFingerprint,
      relativePath: record.relativePath,
      mimeType: Value(record.mimeType),
      byteSize: record.byteSize,
      sha256: record.sha256,
      createdAt: record.createdAt,
      lastUsedAt: record.lastUsedAt,
    );
  }
}
