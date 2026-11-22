import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_models.dart';
import 'learning_library_models.dart';

/// Resolves the directory that backs external pack files.
typedef ExternalPackDirectoryResolver = Future<Directory> Function();

/// Recovers from a crash between `commitStaged` moving the previous file to a
/// `.backup-` name and the staged file taking its place. Returns true when the
/// final file is (or has been restored as) available.
Future<bool> recoverExternalFileIfNeeded(
  Directory directory,
  String fileName,
) async {
  final target = File(p.join(directory.path, fileName));
  if (await target.exists()) return true;
  final backup = File(p.join(directory.path, '.backup-$fileName'));
  if (!await backup.exists()) return false;
  await backup.rename(target.path);
  return true;
}

/// One staged file waiting to become the backing store of external packs.
class StagedExternalFile {
  const StagedExternalFile({
    required this.tempPath,
    required this.relativePath,
    required this.fileSha256,
  });

  /// Absolute path of the staged temporary file.
  final String tempPath;

  /// App-support-relative path the committed file will live at.
  final String relativePath;

  /// sha256 of the staged bytes; the conflict/update identity for external
  /// packs.
  final String fileSha256;
}

/// File staging plus metadata registration for external (SQLite-backed) packs.
///
/// Open no transactions here: callers own the transaction boundary. Files are
/// staged to a temp name, committed by rename after the registration
/// transaction succeeds, and discarded on failure.
class LearningLibraryExternalStore {
  LearningLibraryExternalStore(
    this._database, {
    ExternalPackDirectoryResolver? directoryResolver,
  }) : _directoryResolver =
           directoryResolver ?? LearningLibraryExternalStore.defaultDirectory;

  final AppDatabase _database;
  final ExternalPackDirectoryResolver _directoryResolver;

  /// The resolver backing this store; readers must agree on the directory.
  ExternalPackDirectoryResolver get directoryResolver => _directoryResolver;

  static Directory? _fallbackDirectory;

  /// Production resolver: `<Application Support>/external_packs`.
  ///
  /// Falls back to a single cached temp directory when the platform plugin is
  /// unavailable (desktop tests) so repeated calls cannot leak temp dirs.
  static Future<Directory> defaultDirectory({
    Future<Directory> Function()? baseResolver,
  }) async {
    Directory base;
    try {
      base = await (baseResolver ?? getApplicationSupportDirectory)();
    } on MissingPluginException {
      final cached = _fallbackDirectory;
      if (cached != null) {
        base = cached;
      } else {
        final created = await Directory.systemTemp.createTemp(
          'langrage-external-',
        );
        _fallbackDirectory = created;
        base = created;
      }
    }
    final directory = Directory(p.join(base.path, 'external_packs'));
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  /// Clears the cached fallback (test-only; production never needs this).
  static Future<void> clearFallbackDirectoryForTesting() async {
    final cached = _fallbackDirectory;
    _fallbackDirectory = null;
    if (cached != null && await cached.exists()) {
      await cached.delete(recursive: true);
    }
  }

  /// Collision-free file name for one identity.
  String externalFileName(String identity, String extension) {
    final normalized = extension.startsWith('.')
        ? extension.substring(1)
        : extension;
    return '${sha256.convert(utf8.encode(identity)).toString()}.$normalized';
  }

  /// Writes [bytes] to a temporary file inside the external directory.
  Future<StagedExternalFile> stageExternalFile(
    Uint8List bytes, {
    required String fileName,
  }) async {
    final directory = await _directoryResolver();
    final fileSha256 = sha256.convert(bytes).toString();
    final tempPath = p.join(
      directory.path,
      '.staging-${DateTime.now().microsecondsSinceEpoch}-$fileName',
    );
    final file = File(tempPath);
    await file.writeAsBytes(bytes, flush: true);
    return StagedExternalFile(
      tempPath: tempPath,
      relativePath: 'external_packs/$fileName',
      fileSha256: fileSha256,
    );
  }

  /// Moves the staged temp file to its committed location.
  ///
  /// The previous file (if any) is first moved aside and its absolute path is
  /// returned so the caller can restore it if the following database
  /// transaction fails, or delete it once everything commits.
  Future<String?> commitStaged(StagedExternalFile staged) async {
    final directory = await _directoryResolver();
    final finalPath = p.join(directory.path, p.basename(staged.relativePath));
    await recoverExternalFileIfNeeded(
      directory,
      p.basename(staged.relativePath),
    );
    final name = p.basename(staged.relativePath);
    final target = File(finalPath);
    String? backupPath;
    if (await target.exists()) {
      backupPath = p.join(directory.path, '.backup-$name');
      final staleBackup = File(backupPath);
      if (await staleBackup.exists()) {
        // A previous interrupted swap left a backup behind while the final
        // file is present again; drop it so the rename below can succeed.
        await staleBackup.delete();
      }
      await target.rename(backupPath);
    }
    try {
      await File(staged.tempPath).rename(finalPath);
    } on Object {
      if (backupPath != null) {
        await File(backupPath).rename(finalPath);
      }
      rethrow;
    }
    return backupPath;
  }

  /// Restores the previous file after a failed registration transaction.
  ///
  /// With a backup the old content comes back; without one the just-committed
  /// file is removed because nothing in the database references it.
  Future<void> restoreBackup(
    String? backupPath,
    StagedExternalFile staged,
  ) async {
    final directory = await _directoryResolver();
    final finalPath = p.join(directory.path, p.basename(staged.relativePath));
    if (backupPath != null) {
      final backup = File(backupPath);
      if (await backup.exists()) {
        final finalFile = File(finalPath);
        if (await finalFile.exists()) {
          await finalFile.delete();
        }
        await backup.rename(finalPath);
        return;
      }
    }
    final finalFile = File(finalPath);
    if (await finalFile.exists()) {
      await finalFile.delete();
    }
  }

  /// Deletes the staged temp file; safe when it was already committed
  /// (the temp path no longer exists after a rename).
  Future<void> discardStaged(StagedExternalFile staged) async {
    final file = File(staged.tempPath);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<bool> externalFileExists(String relativePath) async {
    final directory = await _directoryResolver();
    return recoverExternalFileIfNeeded(directory, p.basename(relativePath));
  }

  /// Returns the subset of [relativePaths] whose backing files are missing.
  ///
  /// One directory listing covers the whole batch instead of one `exists()`
  /// call per registered pack; stale `.backup-` files are recovered first.
  Future<Set<String>> missingExternalFiles(
    Iterable<String> relativePaths,
  ) async {
    final paths = relativePaths.toSet();
    if (paths.isEmpty) return const {};
    final directory = await _directoryResolver();
    final present = <String>{
      for (final entity in directory.listSync())
        if (entity is File) p.basename(entity.path),
    };
    final missing = <String>{};
    for (final relativePath in paths) {
      final name = p.basename(relativePath);
      if (present.contains(name)) continue;
      if (await recoverExternalFileIfNeeded(directory, name)) continue;
      missing.add(relativePath);
    }
    return missing;
  }

  Future<void> deleteExternalFile(String relativePath) async {
    final directory = await _directoryResolver();
    final file = File(p.join(directory.path, p.basename(relativePath)));
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// Registers or updates one metadata-only pack row.
  ///
  /// [existing] carries the row being replaced (inline or external). The
  /// caller must already have removed the old pack's `source_words` rows when
  /// replacing an inline pack.
  Future<void> registerPack({
    required LearningPack pack,
    required StagedExternalFile staged,
    required DateTime now,
    LearningPackRow? existing,
  }) async {
    final fileSha256 = staged.fileSha256;
    final wordCount = pack.words.length;
    final questionCount = pack.words.fold<int>(
      0,
      (sum, word) => sum + word.questions.length,
    );
    if (existing == null) {
      await _database
          .into(_database.learningPacks)
          .insert(
            LearningPackRow(
              id: pack.id,
              version: pack.version,
              title: pack.title,
              description: pack.description,
              languageCode: normalizeLanguageCode(pack.language.code),
              languageName: pack.language.name,
              languageNativeName: pack.language.nativeName,
              contentHash: fileSha256,
              isBuiltin: false,
              sourceKind: pack.source == null
                  ? null
                  : normalizeDisplayText(pack.source!.kind),
              sourceFileName: _nullableDisplayText(pack.source?.fileName),
              sourceSha256: _nullableDisplayText(pack.source?.sha256),
              sourcePageCount: pack.source?.pageCount,
              storageKind: externalPackStorageKind,
              relativePath: staged.relativePath,
              wordCount: wordCount,
              questionCount: questionCount,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return;
    }
    if (normalizeLanguageCode(existing.languageCode) !=
        normalizeLanguageCode(pack.language.code)) {
      // A plan may select this pack. Keep the plan row and history, but
      // remove the now-foreign material so home/session surface reselection.
      await (_database.delete(
        _database.learningPlanMaterials,
      )..where((row) => row.packId.equals(existing.id))).go();
    }
    await (_database.update(
      _database.learningPacks,
    )..where((row) => row.id.equals(existing.id))).write(
      LearningPacksCompanion(
        version: Value(pack.version),
        title: Value(pack.title),
        description: Value(pack.description),
        languageCode: Value(normalizeLanguageCode(pack.language.code)),
        languageName: Value(pack.language.name),
        languageNativeName: Value(pack.language.nativeName),
        contentHash: Value(fileSha256),
        sourceKind: Value(
          pack.source == null ? null : normalizeDisplayText(pack.source!.kind),
        ),
        sourceFileName: Value(_nullableDisplayText(pack.source?.fileName)),
        sourceSha256: Value(_nullableDisplayText(pack.source?.sha256)),
        sourcePageCount: Value(pack.source?.pageCount),
        storageKind: const Value(externalPackStorageKind),
        relativePath: Value(staged.relativePath),
        wordCount: Value(wordCount),
        questionCount: Value(questionCount),
        updatedAt: Value(now),
      ),
    );
  }
}

String? _nullableDisplayText(String? value) {
  if (value == null) return null;
  final normalized = normalizeDisplayText(value);
  return normalized.isEmpty ? null : normalized;
}
