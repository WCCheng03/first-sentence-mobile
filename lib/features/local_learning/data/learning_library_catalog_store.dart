import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import 'learning_library_models.dart';
import 'learning_library_source_store.dart';
import 'learning_language_repository.dart';
import 'learning_mappers.dart';

final Expando<_MatchingWordsCache> _matchingWordsCaches =
    Expando<_MatchingWordsCache>('learning-catalog-matching-words');

class _MatchingWordsCache {
  final Map<String, List<CanonicalWord>> words = {};
  final Map<String, Future<List<CanonicalWord>>> inFlight = {};
  int generation = 0;

  void clear() {
    generation++;
    words.clear();
    inFlight.clear();
  }
}

/// Canonical-word catalog queries and rebuilds, plus the unified language
/// catalog surface. Opens no transactions of its own.
class LearningLibraryCatalogStore {
  LearningLibraryCatalogStore(
    this._database,
    this._sources, {
    LearningClock? clock,
  }) : _clock = clock ?? const SystemLearningClock();

  final AppDatabase _database;
  final LearningLibrarySourceStore _sources;
  final LearningClock _clock;
  late final _MatchingWordsCache _cache =
      _matchingWordsCaches[_database] ??= _MatchingWordsCache();

  static const String canonicalDefinitionBackfillMarkerKey =
      'learning.canonical_definitions.pos_merge.v1';

  /// Canonical words supplied by one of the plan's selected materials.
  ///
  /// Canonical words are deduplicated by identity and ordered by global
  /// headword, then canonical key.
  Future<List<CanonicalWord>> matchingWords(LearningPlan plan) async {
    final materialIds = plan.materialIds.toSet();
    if (materialIds.isEmpty) return const [];
    final cacheKey = _matchingWordsCacheKey(plan, materialIds);
    final cached = _cache.words[cacheKey];
    if (cached != null) {
      return cached;
    }
    final pending = _cache.inFlight[cacheKey];
    if (pending != null) {
      return pending;
    }
    final load = _loadMatchingWords(
      plan: plan,
      materialIds: materialIds,
      cacheKey: cacheKey,
    );
    _cache.inFlight[cacheKey] = load;
    try {
      return await load;
    } finally {
      if (identical(_cache.inFlight[cacheKey], load)) {
        _cache.inFlight.remove(cacheKey);
      }
    }
  }

  Future<List<CanonicalWord>> _loadMatchingWords({
    required LearningPlan plan,
    required Set<String> materialIds,
    required String cacheKey,
  }) async {
    final generation = _cache.generation;
    final sourceJoins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.packId.isIn(materialIds))).get();
    final keys = sourceJoins.map((row) => row.canonicalWordKey).toSet();
    if (keys.isEmpty) {
      if (generation == _cache.generation) {
        _cache.words[cacheKey] = const [];
      }
      return const [];
    }
    final rows =
        await (_database.select(_database.canonicalWords)
              ..where(
                (row) =>
                    row.key.isIn(keys) &
                    row.languageCode.equals(
                      normalizeLanguageCode(plan.languageCode),
                    ),
              )
              ..orderBy([
                (row) => OrderingTerm(expression: row.headword),
                (row) => OrderingTerm(expression: row.key),
              ]))
            .get();
    final words = await loadCanonicalWords(rows, materialIds: materialIds);
    if (generation == _cache.generation) {
      _cache.words[cacheKey] = words;
    }
    return words;
  }

  String _matchingWordsCacheKey(LearningPlan plan, Set<String> materialIds) {
    final orderedIds = materialIds.toList()..sort();
    return '${normalizeLanguageCode(plan.languageCode)}|${orderedIds.join(',')}';
  }

  void _clearMatchingWordsCache() {
    _cache.clear();
  }

  /// Loads canonical words for an exact set of keys.
  ///
  /// Used by the daily queue to keep already scheduled review tasks when the
  /// current plan selects different resource materials for new words.
  Future<List<CanonicalWord>> findCanonicalWordsByKeys(
    Iterable<String> canonicalWordKeys, {
    Set<String>? materialIds,
  }) async {
    final keys = canonicalWordKeys.where((key) => key.isNotEmpty).toSet();
    if (keys.isEmpty) {
      return const [];
    }
    final rows =
        await (_database.select(_database.canonicalWords)
              ..where((row) => row.key.isIn(keys))
              ..orderBy([
                (row) => OrderingTerm(expression: row.headword),
                (row) => OrderingTerm(expression: row.key),
              ]))
            .get();
    return loadCanonicalWords(rows, materialIds: materialIds);
  }

  /// Loads canonical words for one language and a bounded headword set.
  ///
  /// Only rows whose normalized headword is requested are read; the full
  /// library is never returned. Headword matching is case-insensitive so
  /// generated drafts can reuse existing senses reliably.
  Future<List<CanonicalWord>> findCanonicalWordsByHeadwords({
    required String languageCode,
    required Iterable<String> headwords,
  }) async {
    final language = normalizeLanguageCode(languageCode);
    final normalizedHeadwords = headwords
        .map(normalizeIdentityText)
        .where((headword) => headword.isNotEmpty)
        .toSet();
    if (language.isEmpty || normalizedHeadwords.isEmpty) {
      return const [];
    }
    final rows =
        await (_database.select(_database.canonicalWords)
              ..where(
                (row) =>
                    row.languageCode.equals(language) &
                    row.headword.lower().isIn(normalizedHeadwords),
              )
              ..orderBy([
                (row) => OrderingTerm(expression: row.headword),
                (row) => OrderingTerm(expression: row.key),
              ]))
            .get();
    return loadCanonicalWords(rows);
  }

  /// Language codes present in the unified catalog.
  Future<List<String>> availableLanguages() async {
    final languages = await LearningLanguageRepository(
      _database,
      clock: _clock,
    ).listLanguages();
    return [for (final language in languages) language.code];
  }

  /// Languages usable by structured chat, from the unified catalog.
  Future<List<LearningLanguage>> structuredChatLanguages() {
    return LearningLanguageRepository(_database, clock: _clock).listLanguages();
  }

  /// Refreshes the unified language catalog from source rows inside the
  /// caller's transaction.
  Future<void> seedLanguagesFromLibrary() {
    return LearningLanguageRepository(
      _database,
      clock: _clock,
    ).seedFromLibrary();
  }

  /// Rebuilds global canonical definitions with the current merge rules once.
  ///
  /// Callers must wrap this in a transaction. The completion marker is written
  /// after all definition updates so a failure leaves both unchanged.
  Future<bool> backfillCanonicalDefinitions() async {
    final marker =
        await (_database.select(_database.syncState)..where(
              (row) => row.key.equals(canonicalDefinitionBackfillMarkerKey),
            ))
            .getSingleOrNull();
    if (marker != null) {
      return false;
    }

    final orderedPacks = await _sources.orderedPackRows();
    final packById = {for (final pack in orderedPacks) pack.id: pack};
    final rank = {
      for (var index = 0; index < orderedPacks.length; index++)
        orderedPacks[index].id: index,
    };
    final sourceRows = await _database.select(_database.sourceWords).get();
    sourceRows.sort((left, right) {
      final byPack = (rank[left.packId] ?? 1 << 30).compareTo(
        rank[right.packId] ?? 1 << 30,
      );
      return byPack != 0 ? byPack : left.sortIndex.compareTo(right.sortIndex);
    });
    final sources = <SourceWord>[];
    for (final row in sourceRows) {
      final pack = packById[row.packId];
      if (pack == null) continue;
      sources.add(sourceWordFromRow(row, languageCode: pack.languageCode));
    }

    for (final word in buildCanonicalWords(sources)) {
      final row = canonicalWordToRow(word);
      await (_database.update(
        _database.canonicalWords,
      )..where((candidate) => candidate.key.equals(word.key))).write(
        CanonicalWordsCompanion(definitionsJson: Value(row.definitionsJson)),
      );
    }

    await _database
        .into(_database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: canonicalDefinitionBackfillMarkerKey,
            value: const Value('done'),
            updatedAt: Value(_clock.nowUtc()),
          ),
        );
    _clearMatchingWordsCache();
    return true;
  }

  /// Review and answer history for one canonical key, newest first.
  Future<List<CanonicalWordHistoryEntry>> historyForCanonicalWord(
    String canonicalWordKey,
  ) async {
    final reviews =
        await (_database.select(_database.reviewEvents)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey))
              ..orderBy([
                (row) => OrderingTerm.desc(row.reviewedAt),
                (row) => OrderingTerm.desc(row.id),
              ]))
            .get();
    final attempts =
        await (_database.select(_database.attempts)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey))
              ..orderBy([
                (row) => OrderingTerm.desc(row.answeredAt),
                (row) => OrderingTerm.desc(row.id),
              ]))
            .get();
    final entries =
        <CanonicalWordHistoryEntry>[
          for (final row in reviews)
            CanonicalWordHistoryEntry(
              id: row.id,
              kind: CanonicalWordHistoryKind.review,
              occurredAt: row.reviewedAt.toUtc(),
            ),
          for (final row in attempts)
            CanonicalWordHistoryEntry(
              id: row.id,
              kind: CanonicalWordHistoryKind.attempt,
              occurredAt: row.answeredAt.toUtc(),
            ),
        ]..sort((left, right) {
          final byTime = right.occurredAt.compareTo(left.occurredAt);
          return byTime != 0 ? byTime : right.id.compareTo(left.id);
        });
    return entries;
  }

  Future<List<CanonicalWord>> loadCanonicalWords(
    List<CanonicalWordRow> rows, {
    Set<String>? materialIds,
  }) async {
    if (rows.isEmpty) return const [];
    if (materialIds != null && materialIds.isEmpty) return const [];
    final keys = rows.map((row) => row.key).toSet();
    final joins =
        await (_database.select(_database.canonicalWordSources)..where(
              (row) =>
                  row.canonicalWordKey.isIn(keys) &
                  (materialIds == null
                      ? const Constant(true)
                      : row.packId.isIn(materialIds)),
            ))
            .get();
    final packs = await _sources.orderedPackRows();
    final packById = {for (final pack in packs) pack.id: pack};
    final packRank = {
      for (var index = 0; index < packs.length; index++) packs[index].id: index,
    };
    final referencedPackIds = joins.map((join) => join.packId).toSet();
    final referencedSourceIds = joins.map((join) => join.sourceWordId).toSet();
    final referencedSources = {
      for (final join in joins) '${join.packId}\u0000${join.sourceWordId}',
    };
    final sourceRows =
        (await (_database.select(_database.sourceWords)..where(
                  (row) =>
                      row.packId.isIn(referencedPackIds) &
                      row.id.isIn(referencedSourceIds),
                ))
                .get())
            .where(
              (row) =>
                  referencedSources.contains('${row.packId}\u0000${row.id}'),
            )
            .toList(growable: false);
    sourceRows.sort((left, right) {
      final rank = (packRank[left.packId] ?? 1 << 30).compareTo(
        packRank[right.packId] ?? 1 << 30,
      );
      return rank != 0 ? rank : left.sortIndex.compareTo(right.sortIndex);
    });
    final sourceByKey = {
      for (final row in sourceRows) '${row.packId}\u0000${row.id}': row,
    };
    final sourceRank = {
      for (var index = 0; index < sourceRows.length; index++)
        '${sourceRows[index].packId}\u0000${sourceRows[index].id}': index,
    };
    final joinsByWord = <String, List<CanonicalWordSourceRow>>{};
    for (final join in joins) {
      joinsByWord.putIfAbsent(join.canonicalWordKey, () => []).add(join);
    }

    return rows
        .map((row) {
          final wordJoins = [...?joinsByWord[row.key]]
            ..sort((left, right) {
              final leftRank =
                  sourceRank['${left.packId}\u0000${left.sourceWordId}'] ??
                  1 << 30;
              final rightRank =
                  sourceRank['${right.packId}\u0000${right.sourceWordId}'] ??
                  1 << 30;
              return leftRank.compareTo(rightRank);
            });
          final sources = <SourceWord>[];
          for (final join in wordJoins) {
            final source =
                sourceByKey['${join.packId}\u0000${join.sourceWordId}'];
            final pack = packById[join.packId];
            if (source == null || pack == null) continue;
            sources.add(
              sourceWordFromRow(source, languageCode: pack.languageCode),
            );
          }
          if (sources.isEmpty) {
            if (materialIds != null) {
              return null;
            }
            return canonicalWordFromRows(
              row: row,
              questions: const [],
              sources: const [],
            );
          }
          return buildCanonicalWords(sources).single;
        })
        .whereType<CanonicalWord>()
        .toList(growable: false);
  }

  /// Canonical keys supplied by one of the plan's selected materials.
  ///
  /// Cheaper than [matchingWords] when callers only need identity keys (daily
  /// quota accounting), because questions and sources are never loaded.
  Future<Set<String>> scopeKeysForPlan(LearningPlan plan) async {
    final materialIds = plan.materialIds.toSet();
    if (materialIds.isEmpty) return const {};
    final sourceJoins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.packId.isIn(materialIds))).get();
    final keys = sourceJoins.map((row) => row.canonicalWordKey).toSet();
    if (keys.isEmpty) return const {};
    final rows =
        await (_database.select(_database.canonicalWords)..where(
              (row) =>
                  row.key.isIn(keys) &
                  row.languageCode.equals(
                    normalizeLanguageCode(plan.languageCode),
                  ),
            ))
            .get();
    return rows.map((row) => row.key).toSet();
  }

  /// Recomputes canonical words, questions and provenance for [keys] only.
  ///
  /// Incremental counterpart of [rebuildCatalog]: existing rows outside
  /// [keys] are never touched, so daily admission stays cheap even with a
  /// large inline library.
  ///
  /// [extraSources] carries freshly written `(packId, sourceWordId)` pairs
  /// that have no provenance join yet (external admission inserts the source
  /// row before the canonical rows exist).
  Future<void> rebuildCanonicalKeys(
    Set<String> keys, {
    Set<(String, String)> extraSources = const {},
  }) async {
    if (keys.isEmpty) return;
    _clearMatchingWordsCache();
    final orderedPacks = await _sources.orderedPackRows();
    final packById = {for (final pack in orderedPacks) pack.id: pack};
    final joins = await (_database.select(
      _database.canonicalWordSources,
    )..where((row) => row.canonicalWordKey.isIn(keys))).get();
    final sourcePairs = {
      ...extraSources,
      for (final join in joins) (join.packId, join.sourceWordId),
    };

    await (_database.delete(
      _database.canonicalWordSources,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.canonicalQuestions,
    )..where((row) => row.canonicalWordKey.isIn(keys))).go();
    await (_database.delete(
      _database.canonicalWords,
    )..where((row) => row.key.isIn(keys))).go();

    if (sourcePairs.isEmpty) return;
    final packIds = {for (final pair in sourcePairs) pair.$1};
    final sourceIds = {for (final pair in sourcePairs) pair.$2};
    final sourceRows = await (_database.select(
      _database.sourceWords,
    )..where((row) => row.packId.isIn(packIds) & row.id.isIn(sourceIds))).get();
    final sources = <SourceWord>[];
    for (final row in sourceRows) {
      if (!sourcePairs.contains((row.packId, row.id))) continue;
      final pack = packById[row.packId];
      if (pack == null) continue;
      sources.add(sourceWordFromRow(row, languageCode: pack.languageCode));
    }
    final words = buildCanonicalWords(sources);
    final canonicalRows = <CanonicalWordRow>[];
    final questionRows = <CanonicalQuestionRow>[];
    final sourceRowsToInsert = <CanonicalWordSourceRow>[];
    for (final word in words) {
      canonicalRows.add(canonicalWordToRow(word));
      for (var index = 0; index < word.questions.length; index++) {
        questionRows.add(
          canonicalQuestionToRow(
            canonicalWordKey: word.key,
            question: word.questions[index],
            sortIndex: index,
          ),
        );
      }
      for (final source in word.sources) {
        sourceRowsToInsert.add(
          canonicalWordSourceToRow(canonicalWordKey: word.key, source: source),
        );
      }
    }
    await _database.batch((batch) {
      batch.insertAll(_database.canonicalWords, canonicalRows);
      batch.insertAll(_database.canonicalQuestions, questionRows);
      batch.insertAll(_database.canonicalWordSources, sourceRowsToInsert);
    });
  }

  /// Recomputes canonical words, questions and provenance from every source.
  Future<void> rebuildCatalog() async {
    _clearMatchingWordsCache();
    final orderedPacks = await _sources.orderedPackRows();
    final packById = {for (final pack in orderedPacks) pack.id: pack};
    final sourceRows = await _database.select(_database.sourceWords).get();
    final rank = {
      for (var index = 0; index < orderedPacks.length; index++)
        orderedPacks[index].id: index,
    };
    sourceRows.sort((left, right) {
      final byPack = (rank[left.packId] ?? 1 << 30).compareTo(
        rank[right.packId] ?? 1 << 30,
      );
      return byPack != 0 ? byPack : left.sortIndex.compareTo(right.sortIndex);
    });

    final sources = <SourceWord>[];
    for (final row in sourceRows) {
      final pack = packById[row.packId];
      if (pack == null) continue;
      sources.add(sourceWordFromRow(row, languageCode: pack.languageCode));
    }
    final words = buildCanonicalWords(sources);

    await _database.delete(_database.canonicalWordSources).go();
    await _database.delete(_database.canonicalQuestions).go();
    await _database.delete(_database.canonicalWords).go();

    final canonicalRows = <CanonicalWordRow>[];
    final questionRows = <CanonicalQuestionRow>[];
    final sourceRowsToInsert = <CanonicalWordSourceRow>[];
    for (final word in words) {
      canonicalRows.add(canonicalWordToRow(word));
      for (var index = 0; index < word.questions.length; index++) {
        questionRows.add(
          canonicalQuestionToRow(
            canonicalWordKey: word.key,
            question: word.questions[index],
            sortIndex: index,
          ),
        );
      }
      for (final source in word.sources) {
        sourceRowsToInsert.add(
          canonicalWordSourceToRow(canonicalWordKey: word.key, source: source),
        );
      }
    }
    await _database.batch((batch) {
      batch.insertAll(_database.canonicalWords, canonicalRows);
      batch.insertAll(_database.canonicalQuestions, questionRows);
      batch.insertAll(_database.canonicalWordSources, sourceRowsToInsert);
    });
  }
}
