import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/content_codec.dart';
import '../domain/learning_models.dart';
import 'learning_library_models.dart';
import 'learning_mappers.dart';

/// Word and question totals persisted for one source.
class SourceCounts {
  const SourceCounts(this.words, this.questions);

  final int words;
  final int questions;
}

/// Source-pack CRUD, progress probes and summary projection. Opens no
/// transactions of its own: callers own the transaction boundary.
class LearningLibrarySourceStore {
  LearningLibrarySourceStore(this._database);

  final AppDatabase _database;

  /// Summarizes merged-word, shared-source, and current-plan effects before a
  /// source is deleted.
  Future<SourceDeletionImpact> sourceDeletionImpact(
    String packId,
    LearningPlan? plan,
  ) async {
    final pack = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.equals(packId))).getSingleOrNull();
    if (pack == null) {
      throw StateError('The learning source does not exist.');
    }

    final affectedJoins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.packId.equals(packId))).get();
    final canonicalWordKeys = affectedJoins
        .map((row) => row.canonicalWordKey)
        .toSet();
    if (canonicalWordKeys.isEmpty) {
      return SourceDeletionImpact(
        sourceCount: 1,
        otherSourceCount: 0,
        canonicalWordCount: 0,
        sharedWordCount: 0,
        exclusiveWordCount: 0,
        hasCurrentPlan: plan != null,
        matchingWordCount: 0,
        matchingWordsRetained: 0,
        matchingWordsRemoved: 0,
      );
    }

    final sharedExternalPackIds = await _sharedExternalPackIds(packId);
    final allJoins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.canonicalWordKey.isIn(canonicalWordKeys))).get();
    final contributorsByWord = <String, Set<String>>{};
    for (final join in allJoins) {
      contributorsByWord
          .putIfAbsent(join.canonicalWordKey, () => <String>{})
          .add(join.packId);
    }
    final affectedSourceIds = <String>{
      packId,
      for (final contributors in contributorsByWord.values) ...contributors,
    };
    final sharedWordKeys = <String>{
      for (final entry in contributorsByWord.entries)
        if (entry.value.any((sourceId) => sourceId != packId)) entry.key,
    };
    final exclusiveWordCount = canonicalWordKeys.length - sharedWordKeys.length;

    final canonicalRows = await (_database.select(
      _database.canonicalWords,
    )..where((row) => row.key.isIn(canonicalWordKeys))).get();
    final materialIds = plan?.materialIds.toSet() ?? const <String>{};
    final matchingRowsBefore = plan == null
        ? const <CanonicalWordRow>[]
        : canonicalRows
              .where(
                (row) => contributorsByWord[row.key]!.any(materialIds.contains),
              )
              .toList(growable: false);
    // A word another selected material still supplies keeps its place in the
    // plan; words whose remaining sources are not selected leave the scope.
    final matchingRowsAfter = plan == null
        ? const <CanonicalWordRow>[]
        : matchingRowsBefore
              .where(
                (row) => contributorsByWord[row.key]!.any(
                  (sourceId) =>
                      sourceId != packId && materialIds.contains(sourceId),
                ),
              )
              .toList(growable: false);

    // A sibling on the same file may already contribute to an affected
    // canonical word; count it only once.
    final extraSharedPackIds = sharedExternalPackIds
        .where((id) => !affectedSourceIds.contains(id))
        .length;

    return SourceDeletionImpact(
      sourceCount: affectedSourceIds.length + extraSharedPackIds,
      otherSourceCount: affectedSourceIds.length - 1 + extraSharedPackIds,
      canonicalWordCount: canonicalWordKeys.length,
      sharedWordCount: sharedWordKeys.length,
      exclusiveWordCount: exclusiveWordCount,
      hasCurrentPlan: plan != null,
      matchingWordCount: matchingRowsBefore.length,
      matchingWordsRetained: matchingRowsAfter.length,
      matchingWordsRemoved:
          matchingRowsBefore.length - matchingRowsAfter.length,
      sharedExternalPackIds: sharedExternalPackIds,
    );
  }

  /// Sibling external packs that share this pack's backing file; deleting one
  /// removes the file, so they go with it.
  Future<List<String>> _sharedExternalPackIds(String packId) async {
    final pack = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.equals(packId))).getSingleOrNull();
    if (pack == null || pack.storageKind != externalPackStorageKind) {
      return const [];
    }
    final relativePath = pack.relativePath;
    if (relativePath == null) return const [];
    final siblings =
        await (_database.select(_database.learningPacks)..where(
              (row) =>
                  row.storageKind.equals(externalPackStorageKind) &
                  row.relativePath.equals(relativePath),
            ))
            .get();
    return siblings
        .where((row) => row.id != packId)
        .map((row) => row.id)
        .toList(growable: false);
  }

  /// Lists resource materials in stable order.
  ///
  /// [packIds] bounds both the metadata and the source-word scan. Home uses it
  /// to avoid decoding every installed material just to show one plan.
  Future<List<ResourceMaterialSummary>> listSummaries({
    Iterable<String>? packIds,
    Future<Set<String>> Function(Set<String> relativePaths)?
    missingExternalFiles,
  }) async {
    final selectedIds = packIds?.toSet();
    if (selectedIds != null && selectedIds.isEmpty) {
      return const [];
    }
    final allRows = await orderedPackRows();
    final rows = selectedIds == null
        ? allRows
        : allRows
              .where((row) => selectedIds.contains(row.id))
              .toList(growable: false);
    final counts = await sourceCounts(packIds: selectedIds);
    final externalPaths = <String>{
      for (final row in rows)
        if (row.storageKind == externalPackStorageKind &&
            row.relativePath != null)
          row.relativePath!,
    };
    final missingPaths = missingExternalFiles == null || externalPaths.isEmpty
        ? const <String>{}
        : await missingExternalFiles(externalPaths);
    final summaries = <ResourceMaterialSummary>[];
    for (final row in rows) {
      summaries.add(
        summaryFromRow(
          row,
          counts: counts[row.id] ?? const SourceCounts(0, 0),
          externalFileMissing:
              row.relativePath != null &&
              missingPaths.contains(row.relativePath),
        ),
      );
    }
    return summaries;
  }

  /// Finds existing sources whose content fingerprint and target language match.
  ///
  /// File names are deliberately not part of duplicate identity.
  Future<List<GeneratedSourceRecord>> findGeneratedSourcesByFingerprint({
    required String sha256,
    required String languageCode,
  }) async {
    final normalizedSha = sha256.trim().toLowerCase();
    if (normalizedSha.isEmpty) {
      return const [];
    }
    final normalizedLanguage = normalizeLanguageCode(languageCode);
    if (normalizedLanguage.isEmpty) {
      return const [];
    }
    final rows =
        await (_database.select(_database.learningPacks)
              ..where(
                (row) =>
                    row.sourceSha256.equals(normalizedSha) &
                    row.languageCode.equals(normalizedLanguage),
              )
              ..orderBy([
                (row) => OrderingTerm(expression: row.createdAt),
                (row) => OrderingTerm(expression: row.id),
              ]))
            .get();
    return [
      for (final row in rows)
        GeneratedSourceRecord(
          packId: row.id,
          title: row.title,
          languageCode: normalizeLanguageCode(row.languageCode),
          createdAt: row.createdAt.toUtc(),
        ),
    ];
  }

  Future<LearningPack?> loadPack(String packId) async {
    final pack = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.equals(packId))).getSingleOrNull();
    if (pack == null) return null;
    final words = await (_database.select(
      _database.sourceWords,
    )..where((row) => row.packId.equals(packId))).get();
    return packFromRows(pack: pack, words: words);
  }

  /// Removes a source row and its words inside the caller's transaction.
  ///
  /// Returns false when the source does not exist. Bundled-source dismissal
  /// markers are written by the repository facade. The canonical catalog
  /// rebuild is left to the caller so read-only probes can reuse the store.
  Future<bool> deleteSource(String packId) async {
    final pack = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.equals(packId))).getSingleOrNull();
    if (pack == null) return false;

    await deleteSourceWords(packId);
    await (_database.delete(
      _database.learningPacks,
    )..where((row) => row.id.equals(packId))).go();
    return true;
  }

  Future<List<LearningPackRow>> orderedPackRows() async {
    final rows = await _database.select(_database.learningPacks).get();
    final byId = {for (final row in rows) row.id: row};
    final ordered = await _database
        .customSelect(
          'SELECT id FROM learning_packs '
          'ORDER BY is_builtin DESC, created_at ASC, rowid ASC',
        )
        .get();
    return [
      for (final row in ordered)
        if (byId[row.read<String>('id')] case final pack?) pack,
    ];
  }

  /// Aggregates materialized source counts in SQLite.
  ///
  /// Home previously loaded every selected [SourceWords] row and decoded its
  /// question JSON only to display counts. One grouped query keeps large
  /// libraries responsive.
  Future<Map<String, SourceCounts>> sourceCounts({
    Iterable<String>? packIds,
  }) async {
    final selectedIds = packIds?.toSet();
    if (selectedIds != null && selectedIds.isEmpty) {
      return const {};
    }

    final selectedList = selectedIds?.toList(growable: false);
    final whereClause = selectedList == null
        ? ''
        : 'WHERE pack_id IN (${List.filled(selectedList.length, '?').join(', ')})';
    final rows = await _database
        .customSelect(
          '''
      SELECT
        pack_id AS pack_id,
        COUNT(*) AS word_count,
        COALESCE(
          SUM(CASE
            WHEN json_valid(questions_json)
            THEN json_array_length(questions_json)
            ELSE 0
          END),
          0
        ) AS question_count
      FROM source_words
      $whereClause
      GROUP BY pack_id
      ''',
          variables: [
            if (selectedList != null)
              for (final packId in selectedList) Variable<String>(packId),
          ],
          readsFrom: {_database.sourceWords},
        )
        .get();

    return {
      for (final row in rows)
        row.read<String>('pack_id'): SourceCounts(
          row.read<int>('word_count'),
          row.read<int>('question_count'),
        ),
    };
  }

  Future<bool> sourceHasProgress(String packId) async {
    final joins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.packId.equals(packId))).get();
    final keys = joins.map((row) => row.canonicalWordKey).toSet();
    if (keys.isEmpty) return false;

    final reviews =
        await (_database.select(_database.reviewEvents)
              ..where((row) => row.canonicalWordKey.isIn(keys))
              ..limit(1))
            .get();
    if (reviews.isNotEmpty) return true;
    final attempts =
        await (_database.select(_database.attempts)
              ..where((row) => row.canonicalWordKey.isIn(keys))
              ..limit(1))
            .get();
    if (attempts.isNotEmpty) return true;
    final daily =
        await (_database.select(_database.dailyItems)
              ..where((row) => row.canonicalWordKey.isIn(keys))
              ..limit(1))
            .get();
    if (daily.isNotEmpty) return true;
    final progress =
        await (_database.select(_database.questionProgress)
              ..where((row) => row.canonicalWordKey.isIn(keys))
              ..limit(1))
            .get();
    if (progress.isNotEmpty) return true;
    final cards =
        await (_database.select(_database.learningCards)
              ..where(
                (row) =>
                    row.canonicalWordKey.isIn(keys) &
                    row.lastReview.isNotNull(),
              )
              ..limit(1))
            .get();
    return cards.isNotEmpty;
  }

  /// Whether any study progress is attached to one canonical word key.
  Future<bool> canonicalKeyHasProgress(String canonicalWordKey) async {
    final reviews =
        await (_database.select(_database.reviewEvents)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey))
              ..limit(1))
            .get();
    if (reviews.isNotEmpty) return true;
    final attempts =
        await (_database.select(_database.attempts)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey))
              ..limit(1))
            .get();
    if (attempts.isNotEmpty) return true;
    final daily =
        await (_database.select(_database.dailyItems)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey))
              ..limit(1))
            .get();
    if (daily.isNotEmpty) return true;
    final progress =
        await (_database.select(_database.questionProgress)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey))
              ..limit(1))
            .get();
    if (progress.isNotEmpty) return true;
    final cards =
        await (_database.select(_database.learningCards)
              ..where(
                (row) =>
                    row.canonicalWordKey.equals(canonicalWordKey) &
                    row.lastReview.isNotNull(),
              )
              ..limit(1))
            .get();
    return cards.isNotEmpty;
  }

  /// Returns canonical keys with any persisted study state in one grouped
  /// read set. Import preview uses this to avoid running five queries for
  /// every changed word.
  Future<Set<String>> canonicalKeysWithProgress(
    Iterable<String> canonicalWordKeys,
  ) async {
    final keys = canonicalWordKeys.where((key) => key.isNotEmpty).toSet();
    if (keys.isEmpty) return const {};

    final reviewRows = await (_database.select(
      _database.reviewEvents,
    )..where((row) => row.canonicalWordKey.isIn(keys))).get();
    final attemptRows = await (_database.select(
      _database.attempts,
    )..where((row) => row.canonicalWordKey.isIn(keys))).get();
    final dailyRows = await (_database.select(
      _database.dailyItems,
    )..where((row) => row.canonicalWordKey.isIn(keys))).get();
    final progressRows = await (_database.select(
      _database.questionProgress,
    )..where((row) => row.canonicalWordKey.isIn(keys))).get();
    final cardRows =
        await (_database.select(_database.learningCards)..where(
              (row) =>
                  row.canonicalWordKey.isIn(keys) & row.lastReview.isNotNull(),
            ))
            .get();

    return {
      for (final row in reviewRows) row.canonicalWordKey,
      for (final row in attemptRows) row.canonicalWordKey,
      for (final row in dailyRows) row.canonicalWordKey,
      for (final row in progressRows) row.canonicalWordKey,
      for (final row in cardRows) row.canonicalWordKey,
    };
  }

  Future<void> clearSourceProgress(String packId) async {
    final joins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.packId.equals(packId))).get();
    final keys = joins.map((row) => row.canonicalWordKey).toSet();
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
  }

  Future<void> deleteSourceWords(String packId) async {
    await (_database.delete(
      _database.canonicalWordSources,
    )..where((row) => row.packId.equals(packId))).go();
    await (_database.delete(
      _database.sourceWords,
    )..where((row) => row.packId.equals(packId))).go();
  }

  Future<void> writeSource({
    required LearningPack pack,
    required String targetId,
    required LearningPackRow? existing,
    required bool isBuiltin,
    required DateTime now,
    List<LearningWord>? persistedWords,
  }) async {
    final targetPack = copyPackWithId(pack, targetId);
    final words = persistedWords ?? targetPack.words;
    if (words.length != targetPack.words.length) {
      throw ArgumentError.value(
        persistedWords,
        'persistedWords',
        'Must contain one word per pack word.',
      );
    }
    if (existing == null) {
      await _database
          .into(_database.learningPacks)
          .insert(
            packToRow(
              targetPack,
              isBuiltin: isBuiltin,
              createdAt: now,
              updatedAt: now,
            ),
          );
    } else {
      if (normalizeLanguageCode(existing.languageCode) !=
          normalizeLanguageCode(targetPack.language.code)) {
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
          version: Value(targetPack.version),
          title: Value(targetPack.title),
          description: Value(targetPack.description),
          languageCode: Value(normalizeLanguageCode(targetPack.language.code)),
          languageName: Value(targetPack.language.name),
          languageNativeName: Value(targetPack.language.nativeName),
          contentHash: Value(targetPack.contentHash),
          updatedAt: Value(now),
        ),
      );
    }
    await _database.batch((batch) {
      batch.insertAll(_database.sourceWords, [
        for (var index = 0; index < words.length; index++)
          sourceWordToRow(words[index], packId: targetId, sortIndex: index),
      ]);
    });
  }

  ResourceMaterialSummary summaryFromRow(
    LearningPackRow row, {
    required SourceCounts counts,
    bool externalFileMissing = false,
  }) {
    final isExternal = row.storageKind == externalPackStorageKind;
    return ResourceMaterialSummary(
      id: row.id,
      title: row.title,
      description: row.description,
      languageCode: normalizeLanguageCode(row.languageCode),
      languageName: row.languageName,
      languageNativeName: row.languageNativeName,
      contentHash: row.contentHash,
      isBuiltin: row.isBuiltin,
      isExternal: isExternal,
      externalFileMissing: externalFileMissing,
      relativePath: row.relativePath,
      wordCount: isExternal ? row.wordCount ?? 0 : counts.words,
      questionCount: isExternal ? row.questionCount ?? 0 : counts.questions,
      materializedWordCount: counts.words,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  String uniqueCopyId(String source, Set<String> used) {
    var counter = 1;
    while (true) {
      final suffix = counter == 1 ? '.copy' : '.copy.${counter.toString()}';
      final maxBaseLength = 128 - suffix.length;
      final base = source.length <= maxBaseLength
          ? source
          : source.substring(0, maxBaseLength);
      final candidate = '$base$suffix';
      if (!used.contains(candidate)) {
        used.add(candidate);
        return candidate;
      }
      counter++;
    }
  }

  LearningPack copyPackWithId(LearningPack pack, String id) {
    final copy = LearningPack(
      id: id,
      version: pack.version,
      title: pack.title,
      description: pack.description,
      language: pack.language,
      words: pack.words,
      // Source metadata is part of the content hash, so it must be attached
      // before hashing for the copy to keep the validated identity of a
      // same-ID import.
      source: pack.source,
    );
    return LearningPack(
      id: copy.id,
      version: copy.version,
      title: copy.title,
      description: copy.description,
      language: copy.language,
      words: copy.words,
      contentHash: computeContentHash(copy),
      source: copy.source,
    );
  }
}
