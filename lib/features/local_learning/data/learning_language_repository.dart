import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/config_transfer.dart';
import '../domain/language_catalog.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_language_errors.dart';
import '../domain/learning_models.dart';
import 'learning_library_models.dart';

/// Result summary for one catalog language in management lists.
class LearningLanguageSummary {
  const LearningLanguageSummary({
    required this.language,
    required this.materialCount,
  });

  final LearningLanguage language;

  /// Number of resource materials (content packs) in this language.
  final int materialCount;
}

/// Read/write access to the language-only catalog.
///
/// The catalog is the single source of truth behind the plan editor, the
/// structured chat form and the management screens; canonical words keep
/// storing plain string values and are kept in step through renames and
/// cascades in this repository.
///
class LearningLanguageRepository {
  LearningLanguageRepository(this._database, {LearningClock? clock})
    : _clock = clock ?? const SystemLearningClock();

  static const _defaultLanguageSeededKey =
      'local_learning.default_language_seeded.v1';

  final AppDatabase _database;
  final LearningClock _clock;

  /// Every catalog language ordered by display name, then code.
  Future<List<LearningLanguage>> listLanguages() async {
    final rows =
        await (_database.select(_database.learningLanguages)..orderBy([
              (row) => OrderingTerm(expression: row.name),
              (row) => OrderingTerm(expression: row.code),
            ]))
            .get();
    return [
      for (final row in rows)
        LearningLanguage(
          code: row.code,
          name: row.name,
          nativeName: _displayOrNull(row.nativeName),
        ),
    ];
  }

  /// Lists languages with their resource-material counts for management
  /// tiles. Two queries total: the languages, then one grouped count over
  /// the learning packs.
  Future<List<LearningLanguageSummary>> listLanguageSummaries() async {
    final languages = await listLanguages();
    if (languages.isEmpty) return const <LearningLanguageSummary>[];

    final counts =
        await (_database.selectOnly(_database.learningPacks)
              ..addColumns([
                _database.learningPacks.languageCode,
                _database.learningPacks.id.count(),
              ])
              ..groupBy([_database.learningPacks.languageCode]))
            .get();
    final countsByCode = <String, int>{
      for (final row in counts)
        normalizeLanguageCode(row.read(_database.learningPacks.languageCode)!):
            row.read(_database.learningPacks.id.count()) ?? 0,
    };

    return [
      for (final language in languages)
        LearningLanguageSummary(
          language: language,
          materialCount: countsByCode[language.code] ?? 0,
        ),
    ];
  }

  /// Registers one new catalog language.
  Future<void> addLanguage({
    required String code,
    required String name,
    String? nativeName,
  }) async {
    final normalized = normalizeLanguageCode(code);
    final displayName = normalizeDisplayText(name);
    if (normalized.isEmpty) {
      throw ArgumentError.value(code, 'code', 'Must not be empty.');
    }
    if (displayName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Must not be empty.');
    }
    final now = _clock.nowUtc();
    await _database.transaction(() async {
      final languages = await _database
          .select(_database.learningLanguages)
          .get();
      final codeTaken = languages.any((row) => row.code == normalized);
      final nameTaken = languages.any(
        (row) =>
            normalizeIdentityText(row.name) ==
            normalizeIdentityText(displayName),
      );
      if (codeTaken || nameTaken) {
        throw const LearningLanguageException(
          LearningLanguageErrorKind.duplicate,
        );
      }
      await _database
          .into(_database.learningLanguages)
          .insertOnConflictUpdate(
            LearningLanguagesCompanion.insert(
              code: normalized,
              name: displayName,
              nativeName: Value(_displayOrNull(nativeName)),
              createdAt: now,
              updatedAt: now,
            ),
          );
    });
  }

  /// Renames a language display name; the code is immutable.
  Future<void> renameLanguage({
    required String code,
    required String name,
  }) async {
    final normalized = normalizeLanguageCode(code);
    final displayName = normalizeDisplayText(name);
    if (displayName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Must not be empty.');
    }
    final now = _clock.nowUtc();
    await _database.transaction(() async {
      final row = await _languageRowOrNull(normalized);
      if (row == null) {
        throw StateError('Language $code is not in the catalog.');
      }
      await (_database.update(
        _database.learningLanguages,
      )..where((target) => target.code.equals(normalized))).write(
        LearningLanguagesCompanion(
          name: Value(displayName),
          updatedAt: Value(now),
        ),
      );
      await (_database.update(_database.chatSessions)
            ..where((target) => target.languageCode.equals(normalized)))
          .write(ChatSessionsCompanion(languageName: Value(displayName)));
    });
  }

  /// Deletes one language together with its resource materials, words and
  /// progress, so bootstrap seeding cannot re-create the language from
  /// leftover packs.
  ///
  /// Blocked while words still reference the language unless [force] cascades
  /// them away. A force deletion may remove the current plan's language data,
  /// but preserves the plan row with an empty material selection so it can be
  /// reconfigured. Deleted bundled sources are remembered as dismissed.
  Future<void> deleteLanguage(String code, {bool force = false}) async {
    final normalized = normalizeLanguageCode(code);
    await _database.transaction(() async {
      final row = await _languageRowOrNull(normalized);
      if (row == null) {
        throw StateError('Language $code is not in the catalog.');
      }
      final plan = await (_database.select(
        _database.learningPlans,
      )..limit(1)).getSingleOrNull();
      final planUsesLanguage =
          plan != null &&
          normalizeLanguageCode(plan.languageCode) == normalized;
      if (planUsesLanguage && !force) {
        throw const LearningLanguageException(
          LearningLanguageErrorKind.planInUse,
        );
      }
      final packs = await (_database.select(
        _database.learningPacks,
      )..where((row) => row.languageCode.equals(normalized))).get();
      final packIds = packs.map((pack) => pack.id).toList(growable: false);
      for (final pack in packs) {
        if (pack.isBuiltin || isBundledLearningPackId(pack.id)) {
          await _database
              .into(_database.syncState)
              .insert(
                SyncStateCompanion.insert(
                  key: bundledResourceDismissedKey(pack.id),
                  value: const Value('done'),
                  updatedAt: Value(_clock.nowUtc()),
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }
      }
      if (packIds.isNotEmpty) {
        // Keep the plan and its history, but remove selections that would
        // otherwise point at a pack with a now-invalid language.
        await (_database.delete(
          _database.learningPlanMaterials,
        )..where((row) => row.packId.isIn(packIds))).go();
      }
      await _deleteWords(normalized, force);
      // Remove the remaining packs of this language; their source words
      // cascade. Without this, seedFromLibrary would re-insert the language on
      // the next bootstrap.
      await (_database.delete(
        _database.learningPacks,
      )..where((row) => row.languageCode.equals(normalized))).go();
      await (_database.delete(
        _database.learningLanguages,
      )..where((target) => target.code.equals(normalized))).go();
    });
  }

  /// Registers every language found in resource-material packs.
  ///
  /// An empty catalog starts with English so the first-run plan and AI chat
  /// flows always have a language to choose. The one-time marker ensures a
  /// user can later delete English without it being seeded again.
  /// Insert-or-ignore keeps user renames. Re-running is a no-op.
  Future<void> seedFromLibrary() async {
    if (!await _tableExists('learning_packs')) return;
    final now = _clock.nowUtc();
    // Partial migration fixtures may not have sync_state yet. In that case the
    // normal app bootstrap runs the default seed once the full schema exists.
    if (await _tableExists('sync_state')) {
      final defaultSeedMarker =
          await (_database.select(_database.syncState)
                ..where((row) => row.key.equals(_defaultLanguageSeededKey)))
              .getSingleOrNull();
      if (defaultSeedMarker == null) {
        await _database.transaction(() async {
          final firstLanguage = await (_database.select(
            _database.learningLanguages,
          )..limit(1)).getSingleOrNull();
          if (firstLanguage == null) {
            await _ensureLanguage(
              defaultLearningLanguage.code,
              defaultLearningLanguage.name,
              now,
              nativeName: defaultLearningLanguage.nativeName,
            );
          }
          await _database
              .into(_database.syncState)
              .insert(
                SyncStateCompanion.insert(
                  key: _defaultLanguageSeededKey,
                  value: const Value('done'),
                  updatedAt: Value(now),
                ),
                mode: InsertMode.insertOrIgnore,
              );
        });
      }
    }
    final packs =
        await (_database.select(_database.learningPacks)..orderBy([
              (row) => OrderingTerm(expression: row.createdAt),
              (row) => OrderingTerm(expression: row.id),
            ]))
            .get();
    final languageNames = <String, String>{};
    for (final pack in packs) {
      final code = normalizeLanguageCode(pack.languageCode);
      if (code.isEmpty || languageNames.containsKey(code)) continue;
      final name = normalizeDisplayText(pack.languageName);
      languageNames[code] = name.isNotEmpty ? name : code;
    }
    if (languageNames.isEmpty) return;

    final existingCodes =
        await (_database.select(_database.learningLanguages)
              ..where((row) => row.code.isIn(languageNames.keys)))
            .get()
            .then((rows) => {for (final row in rows) row.code});
    final missing = languageNames.entries
        .where((entry) => !existingCodes.contains(entry.key))
        .toList(growable: false);
    if (missing.isEmpty) return;

    await _database.transaction(() async {
      for (final entry in missing) {
        await _ensureLanguage(entry.key, entry.value, now);
      }
    });
  }

  /// Captures the language-only catalog for configuration transfer.
  Future<TransferLanguageCatalog> snapshotCatalog() async {
    final languageRows = await _database
        .select(_database.learningLanguages)
        .get();
    languageRows.sort((left, right) {
      final byCode = normalizeLanguageCode(left.code)
          .compareTo(normalizeLanguageCode(right.code));
      return byCode != 0
          ? byCode
          : normalizeDisplayText(left.name)
                .compareTo(normalizeDisplayText(right.name));
    });
    return TransferLanguageCatalog(
      languages: List<Map<String, Object?>>.unmodifiable([
        for (final row in languageRows)
          Map<String, Object?>.unmodifiable(<String, Object?>{
            'code': normalizeLanguageCode(row.code),
            'name': normalizeDisplayText(row.name),
            if (_displayOrNull(row.nativeName) case final nativeName?)
              'nativeName': nativeName,
          }),
      ]),
    );
  }

  /// Restores a transferred language catalog in one transaction.
  ///
  /// Legacy v1 domain records are ignored by the decoder; only languages are
  /// restored. A full replacement is safe only when learning content is being
  /// replaced in the same transfer.
  Future<void> restoreCatalog({
    required TransferLanguageCatalog catalog,
    required TransferConflictMode mode,
    required bool learningWillReplace,
  }) async {
    final imported = _parseCatalog(catalog);
    await _database.transaction(() async {
      final localRows = await _database
          .select(_database.learningLanguages)
          .get();
      final localLanguages = <String, LearningLanguageRow>{
        for (final row in localRows) normalizeLanguageCode(row.code): row,
      };

      if (mode == TransferConflictMode.replaceCategory &&
          !learningWillReplace) {
        await _ensureCatalogReplacementSafe();
      }

      final now = _clock.nowUtc();
      switch (mode) {
        case TransferConflictMode.replaceCategory:
          await (_database.delete(_database.learningLanguages)).go();
          for (final language in imported.languages.values) {
            await _insertCatalogLanguage(language, now);
          }
        case TransferConflictMode.mergeKeepLocal:
          for (final language in imported.languages.values) {
            if (localLanguages.containsKey(language.code)) continue;
            await _insertCatalogLanguage(language, now);
          }
        case TransferConflictMode.mergeUseImport:
          for (final language in imported.languages.values) {
            final existing = localLanguages[language.code];
            if (existing == null) {
              await _insertCatalogLanguage(language, now);
            } else {
              if (existing.name != language.name) {
                await renameLanguage(code: existing.code, name: language.name);
              }
              if (existing.nativeName != language.nativeName) {
                await (_database.update(
                  _database.learningLanguages,
                )..where((row) => row.code.equals(existing.code))).write(
                  LearningLanguagesCompanion(
                    nativeName: Value(language.nativeName),
                    updatedAt: Value(now),
                  ),
                );
              }
            }
          }
      }
    });
  }

  _CatalogPayload _parseCatalog(TransferLanguageCatalog catalog) {
    final languages = <String, _CatalogLanguage>{};
    for (var index = 0; index < catalog.languages.length; index++) {
      final record = catalog.languages[index];
      final path = '\$.languageCatalog.languages[$index]';
      _rejectUnknownCatalogFields(record, const <String>{
        'code',
        'name',
        'nativeName',
      }, path);
      final code = _requiredCatalogCode(record['code'], '$path.code');
      if (languages.containsKey(code)) {
        _catalogFormatError('Duplicate language code "$code".', '$path.code');
      }
      final name = _requiredCatalogDisplayText(record['name'], '$path.name');
      final nativeName = _optionalCatalogDisplayText(
        record['nativeName'],
        '$path.nativeName',
      );
      languages[code] = _CatalogLanguage(
        code: code,
        name: name,
        nativeName: nativeName,
      );
    }
    return _CatalogPayload(languages: languages);
  }

  Future<void> _ensureCatalogReplacementSafe() async {
    final plan = await (_database.select(
      _database.learningPlans,
    )..limit(1)).getSingleOrNull();
    if (plan != null) {
      throw const LearningLanguageException(
        LearningLanguageErrorKind.planInUse,
      );
    }

    final words = await _database.select(_database.canonicalWords).get();
    if (words.isNotEmpty) {
      throw LearningLanguageException(
        LearningLanguageErrorKind.wordsExist,
        wordCount: words.length,
      );
    }

    final packs = await _database.select(_database.learningPacks).get();
    if (packs.isNotEmpty) {
      throw const LearningLanguageException(
        LearningLanguageErrorKind.wordsExist,
      );
    }
  }

  Future<void> _insertCatalogLanguage(_CatalogLanguage language, DateTime now) {
    return _database
        .into(_database.learningLanguages)
        .insert(
          LearningLanguagesCompanion.insert(
            code: language.code,
            name: language.name,
            nativeName: Value(language.nativeName),
            createdAt: now,
            updatedAt: now,
          ),
        );
  }

  void _rejectUnknownCatalogFields(
    Map<String, Object?> record,
    Set<String> allowed,
    String path,
  ) {
    for (final key in record.keys) {
      if (!allowed.contains(key)) {
        _catalogFormatError('Unknown field "$key".', '$path.$key');
      }
    }
  }

  String _requiredCatalogCode(Object? value, String path) {
    if (value is! String) {
      _catalogFormatError('Must be a non-empty string.', path);
    }
    final normalized = normalizeLanguageCode(value);
    if (normalized.isEmpty) {
      _catalogFormatError('Must be a non-empty string.', path);
    }
    return normalized;
  }

  String _requiredCatalogDisplayText(Object? value, String path) {
    if (value is! String) {
      _catalogFormatError('Must be a non-empty string.', path);
    }
    final normalized = normalizeDisplayText(value);
    if (normalized.isEmpty) {
      _catalogFormatError('Must be a non-empty string.', path);
    }
    return normalized;
  }

  String? _optionalCatalogDisplayText(Object? value, String path) {
    if (value == null) return null;
    if (value is! String) {
      _catalogFormatError('Must be a string or null.', path);
    }
    final normalized = normalizeDisplayText(value);
    return normalized.isEmpty ? null : normalized;
  }

  Never _catalogFormatError(String message, String path) {
    throw ConfigTransferFormatException(
      ConfigTransferFormatException.invalidFormatCode,
      message,
      path: path,
    );
  }

  Future<bool> _tableExists(String name) async {
    final rows = await _database
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
          variables: [Variable(name)],
        )
        .get();
    return rows.isNotEmpty;
  }

  Future<void> _ensureLanguage(
    String code,
    String name,
    DateTime now, {
    String? nativeName,
  }) async {
    // Insert-or-ignore keeps user renames: seeding only registers NEW
    // languages and never overwrites an existing display name.
    await _database
        .into(_database.learningLanguages)
        .insert(
          LearningLanguagesCompanion.insert(
            code: code,
            name: name,
            nativeName: Value(nativeName),
            createdAt: now,
            updatedAt: now,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<LearningLanguageRow?> _languageRowOrNull(String code) {
    return (_database.select(
      _database.learningLanguages,
    )..where((row) => row.code.equals(code))).getSingleOrNull();
  }

  /// Deletes the words of one language together with their progress and
  /// source rows.
  Future<void> _deleteWords(String code, bool force) async {
    final words = await (_database.select(
      _database.canonicalWords,
    )..where((row) => row.languageCode.equals(code))).get();
    if (words.isNotEmpty && !force) {
      throw LearningLanguageException(
        LearningLanguageErrorKind.wordsExist,
        wordCount: words.length,
      );
    }
    final keys = words.map((row) => row.key).toList(growable: false);
    if (keys.isEmpty) return;
    await (_database.delete(
      _database.questionProgress,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.dailyItems,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.attempts,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.reviewEvents,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.learningCards,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    final joins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.canonicalWordKey.isIn(keys))).get();
    for (final join in joins) {
      await (_database.delete(_database.sourceWords)..where(
            (row) =>
                row.packId.equals(join.packId) &
                row.id.equals(join.sourceWordId),
          ))
          .go();
    }
    await (_database.delete(
      _database.canonicalWordSources,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.canonicalWords,
    )..where((row) => row.key.isIn(keys))).go();
  }

  String? _displayOrNull(String? value) {
    if (value == null) return null;
    final display = normalizeDisplayText(value);
    return display.isEmpty ? null : display;
  }
}

class _CatalogPayload {
  const _CatalogPayload({required this.languages});

  final Map<String, _CatalogLanguage> languages;
}

class _CatalogLanguage {
  const _CatalogLanguage({
    required this.code,
    required this.name,
    required this.nativeName,
  });

  final String code;
  final String name;
  final String? nativeName;
}
