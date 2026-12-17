import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/generated_questions.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import 'learning_library_catalog_store.dart';
import 'learning_library_admission_service.dart';
import 'learning_library_external_store.dart';
import 'mastered_word_store.dart';
import 'learning_library_import_service.dart';
import 'learning_library_models.dart';
import 'learning_library_plan_store.dart';
import 'learning_library_sample_store.dart';
import 'learning_library_source_store.dart';

export 'learning_library_models.dart';

/// Facade over the learning library use-case stores.
///
/// Public signatures are unchanged from the pre-split repository; every
/// transaction boundary lives here so the stores stay transaction-free.
class LearningLibraryRepository {
  LearningLibraryRepository(
    this._database, {
    LearningClock? clock,
    Uuid? uuid,
    LearningLibraryExternalStore? externalStore,
  }) : _clock = clock ?? const SystemLearningClock(),
       _uuid = uuid ?? const Uuid(),
       _externalOverride = externalStore;

  final AppDatabase _database;
  final LearningClock _clock;
  final Uuid _uuid;

  late final _mastered = MasteredWordStore(_database);
  late final _sources = LearningLibrarySourceStore(_database);
  late final _catalog = LearningLibraryCatalogStore(
    _database,
    _sources,
    clock: _clock,
  );
  late final _plans = LearningLibraryPlanStore(
    _database,
    clock: _clock,
    uuid: _uuid,
  );
  final LearningLibraryExternalStore? _externalOverride;
  late final LearningLibraryExternalStore _external =
      _externalOverride ?? LearningLibraryExternalStore(_database);
  late final _admission = LearningLibraryAdmissionService(
    _database,
    _sources,
    _catalog,
    externalStore: _external,
    // The admission day must follow the repository clock, or a fixed test
    // clock silently diverges from the real local date mid-day.
    clock: _clock,
  );
  late final _imports = LearningLibraryImportService(
    _database,
    _sources,
    _catalog,
  );
  late final _samples = LearningLibrarySampleStore(
    _database,
    _clock,
    _sources,
    _catalog,
  );

  /// Whether the legacy bundled sample and default plan were seeded once.
  Future<bool> hasInitialSampleSeeded() => _samples.hasInitialSampleSeeded();

  /// Persists the legacy one-time seed marker idempotently.
  Future<void> markInitialSampleSeeded() => _samples.markInitialSampleSeeded();

  /// Whether the first bundled-resource batch was seeded once.
  Future<bool> hasLegacyBundledResourcesSeeded() =>
      _samples.hasLegacyBundledResourcesSeeded();

  /// Whether the current bundled learning resources were seeded once.
  Future<bool> hasBundledResourcesSeeded() =>
      _samples.hasBundledResourcesSeeded();

  /// Persists the bundled-resource seed marker idempotently.
  Future<void> markBundledResourcesSeeded() =>
      _samples.markBundledResourcesSeeded();

  /// Bundled source IDs explicitly deleted by the user.
  Future<Set<String>> dismissedBundledResourceIds() =>
      _samples.dismissedBundledResourceIds();

  /// Clears explicit bundled-resource deletions so they can be reinstalled.
  Future<void> clearBundledResourceDismissals() =>
      _samples.clearBundledResourceDismissals();

  /// Summarizes merged-word, shared-source, and current-plan effects before a
  /// source is deleted.
  Future<SourceDeletionImpact> sourceDeletionImpact(String packId) async {
    final plan = await _plans.currentPlan();
    return _sources.sourceDeletionImpact(packId, plan);
  }

  /// Lists every selectable resource material in stable order.
  Future<List<ResourceMaterialSummary>> listResourceMaterials() => _sources
      .listSummaries(missingExternalFiles: _external.missingExternalFiles);

  /// Lists only the requested resource materials, in stable order.
  Future<List<ResourceMaterialSummary>> listResourceMaterialsFor(
    Iterable<String> packIds,
  ) => _sources.listSummaries(
    packIds: packIds,
    missingExternalFiles: _external.missingExternalFiles,
  );

  /// Transitional alias for [listResourceMaterials] until the data UI task.
  Future<List<LearningPackSummary>> listPacks() => listResourceMaterials();

  /// Finds existing sources whose content fingerprint and target language match.
  Future<List<GeneratedSourceRecord>> findGeneratedSourcesByFingerprint({
    required String sha256,
    required String languageCode,
  }) => _sources.findGeneratedSourcesByFingerprint(
    sha256: sha256,
    languageCode: languageCode,
  );

  Future<LearningPack?> loadPack(String packId) => _sources.loadPack(packId);

  Future<LearningPlan?> currentPlan() => _plans.currentPlan();

  /// Whether every selected material exists and belongs to the plan language.
  Future<bool> hasValidPlanMaterials(LearningPlan plan) =>
      _plans.hasValidPlanMaterials(plan);

  /// Verifies the active plan and its selected materials in parallel so each
  /// answer does not pay two sequential database round trips.
  Future<bool> isCurrentPlanContext(LearningPlan expected) async {
    final results = await Future.wait<Object?>([
      currentPlan(),
      hasValidPlanMaterials(expected),
    ]);
    final current = results[0] as LearningPlan?;
    if (current == null || results[1] != true) {
      return false;
    }
    if (current.id != expected.id ||
        normalizeLanguageCode(current.languageCode) !=
            normalizeLanguageCode(expected.languageCode) ||
        current.dailyNewCount != expected.dailyNewCount) {
      return false;
    }
    final currentMaterials = current.materialIds.toSet();
    final expectedMaterials = expected.materialIds.toSet();
    return currentMaterials.length == expectedMaterials.length &&
        currentMaterials.containsAll(expectedMaterials);
  }

  /// Creates the one plan or updates its material selection in place.
  Future<LearningPlan> savePlan({
    required String languageCode,
    required List<String> materialIds,
    required int dailyNewCount,
  }) {
    return _database.transaction(
      () => _plans.savePlan(
        languageCode: languageCode,
        materialIds: materialIds,
        dailyNewCount: dailyNewCount,
      ),
    );
  }

  /// Material IDs selected by one plan, sorted by pack ID.
  Future<List<String>> materialIdsForPlan(String planId) =>
      _plans.materialIdsForPlan(planId);

  /// Canonical words supplied by one of the plan's selected materials.
  /// Canonical words in the plan's scope, minus globally mastered words.
  Future<List<CanonicalWord>> matchingWords(LearningPlan plan) async {
    final words = await _catalog.matchingWords(plan);
    if (words.isEmpty) return words;
    final mastered = await _mastered.masteredWordKeys();
    if (mastered.isEmpty) return words;
    return words.where((word) => !mastered.contains(word.key)).toList();
  }

  /// Applies the current definition merge rules to existing canonical rows.
  Future<void> backfillCanonicalDefinitions() {
    return _database.transaction(_catalog.backfillCanonicalDefinitions);
  }

  /// Canonical words in the plan's scope without removing mastered words.
  ///
  /// Statistics use this so globally mastered words stay visible in the
  /// mastered list and counters.
  Future<List<CanonicalWord>> matchingWordsIncludingMastered(
    LearningPlan plan,
  ) => _catalog.matchingWords(plan);

  /// Whether one canonical word belongs to [plan]'s filter scope.
  ///
  /// Cheaper than [matchingWords]: loads word identities only, without any
  /// definitions, examples, or questions, so detail screens can validate
  /// plan membership without rebuilding the full word scope.
  Future<bool> planContainsWord(
    LearningPlan plan,
    String canonicalWordKey,
  ) async {
    final scopeKeys = await _catalog.scopeKeysForPlan(plan);
    return scopeKeys.contains(canonicalWordKey);
  }

  /// Canonical keys supplied by the plan's selected materials.
  Future<Set<String>> scopeKeysForPlan(LearningPlan plan) {
    return _catalog.scopeKeysForPlan(plan);
  }

  /// Materializes external-pack words entering today's daily queue.
  ///
  /// Returns how many words were admitted. Safe to call repeatedly: already
  /// materialized and mastered words are filtered before any write. Missing
  /// or damaged external files are skipped.
  Future<int> admitExternalWords(LearningPlan plan) {
    return _database.transaction(() => _admission.admitForPlan(plan));
  }

  /// Loads canonical words for an exact set of keys.
  Future<List<CanonicalWord>> findCanonicalWordsByKeys(
    Iterable<String> canonicalWordKeys, {
    Set<String>? materialIds,
  }) => _catalog.findCanonicalWordsByKeys(
    canonicalWordKeys,
    materialIds: materialIds,
  );

  /// Loads canonical words for one language and a bounded headword set.
  Future<List<CanonicalWord>> findCanonicalWordsByHeadwords({
    required String languageCode,
    required Iterable<String> headwords,
  }) => _catalog.findCanonicalWordsByHeadwords(
    languageCode: languageCode,
    headwords: headwords,
  );

  /// Language codes present in the unified catalog.
  Future<List<String>> availableLanguages() => _catalog.availableLanguages();

  /// Languages usable by structured chat, from the unified catalog.
  Future<List<LearningLanguage>> structuredChatLanguages() =>
      _catalog.structuredChatLanguages();

  Future<ContentImportPreview> previewContentImport(
    LearningContentFile file, {
    bool enforceLibraryLimits = true,
  }) => _imports.previewContentImport(
    file,
    enforceLibraryLimits: enforceLibraryLimits,
  );

  /// Validates the whole file, resolves every conflict, writes one batch, and
  /// returns exactly which packs were applied, unchanged, or skipped.
  ///
  /// [enforceLibraryLimits] is false for SQLite imports: their words are
  /// written directly into the main database without the inline library caps.
  Future<ContentImportResult> applyContentImport(
    ContentImportPlan plan, {
    bool enforceLibraryLimits = true,
  }) async {
    final validated = validateLearningContentFile(
      plan.file,
      enforceLibraryLimits: enforceLibraryLimits,
    );
    final generatedWordsByPack = await _generatedWordsForPacks(validated.packs);
    final now = _clock.nowUtc();
    final result = await _database.transaction(
      () => _imports.applyWithinTransaction(
        validated,
        plan.choices,
        now,
        enforceLibraryLimits: enforceLibraryLimits,
        generatedWordsByPack: generatedWordsByPack,
      ),
    );
    // Replacing a legacy external pack inline can orphan its backing file.
    for (final path in result.obsoleteExternalFilePaths) {
      try {
        await _external.deleteExternalFile(path);
      } on Object {
        // Data deletion already committed; the file stays behind and can be
        // cleaned manually.
      }
    }
    return result;
  }

  /// Installs or repairs one legacy bundled source without creating or editing
  /// a plan.
  Future<void> ensureBuiltinSample({
    required LearningPack samplePack,
    bool forceReplace = false,
  }) {
    if (samplePack.id != builtinSamplePackId) {
      throw ArgumentError.value(
        samplePack.id,
        'samplePack.id',
        'The built-in sample must use the reserved source ID.',
      );
    }
    return ensureBuiltinSamples(
      samplePacks: [samplePack],
      forceReplace: forceReplace,
    );
  }

  /// Installs or repairs a batch of bundled sources without creating or
  /// editing a plan.
  ///
  /// Bundled IDs are reserved under the `builtin.` prefix. The whole batch is
  /// validated before the transaction starts, and the canonical catalog is
  /// rebuilt once after all packs are written.
  Future<void> ensureBuiltinSamples({
    required List<LearningPack> samplePacks,
    bool forceReplace = false,
    Map<String, List<List<int>>> distractorIndexesByPack = const {},
  }) async {
    if (samplePacks.isEmpty) return;
    for (final pack in samplePacks) {
      if (!isBundledLearningPackId(pack.id)) {
        throw ArgumentError.value(
          pack.id,
          'samplePacks',
          'Bundled resources must use a reserved source ID.',
        );
      }
    }
    final validated = validateLearningContentFile(
      LearningContentFile(packs: samplePacks),
    ).packs;
    final generatedWordsByPack = await _generatedWordsForPacks(
      validated,
      distractorIndexesByPack: distractorIndexesByPack,
    );
    return _database.transaction(
      () => _samples.ensureManyWithinTransaction(
        samplePacks: validated,
        forceReplace: forceReplace,
        generatedWordsByPack: generatedWordsByPack,
      ),
    );
  }

  /// Generates questions for every pack that has empty-question words.
  ///
  /// Generation ranks each word against the full pack pool, so large packs are
  /// quadratic; keep that work off the UI isolate and before the transaction
  /// opens. Packs without empty-question words are skipped, and the closure
  /// captures only plain pack data so it can cross the isolate boundary.
  Future<Map<String, List<LearningWord>>> _generatedWordsForPacks(
    List<LearningPack> packs, {
    Map<String, List<List<int>>> distractorIndexesByPack = const {},
  }) async {
    final needingGeneration = <LearningPack>[
      for (final pack in packs)
        if (pack.words.any((word) => word.questions.isEmpty)) pack,
    ];
    if (needingGeneration.isEmpty) return const {};
    // One isolate per pack keeps generation off the UI isolate.
    final generated = await Future.wait([
      for (final pack in needingGeneration)
        _generatePackWords(pack, distractorIndexesByPack[pack.id]),
    ]);
    return <String, List<LearningWord>>{for (final map in generated) ...map};
  }

  static Future<Map<String, List<LearningWord>>> _generatePackWords(
    LearningPack pack,
    List<List<int>>? distractorIndexes,
  ) => Isolate.run(
    () => {
      pack.id: generateQuestionsForPack(
        pack,
        distractorIndexes: distractorIndexes,
      ).words,
    },
  );

  /// Removes a source and rebuilds the canonical catalog.
  ///
  /// Plan filters and all progress rows keyed by canonical identity are kept so
  /// that a later re-import can restore the same history. External packs share
  /// one backing file per registration: deleting one removes every sibling on
  /// that file and the file itself (after the data transaction commits; a file
  /// removal failure never rolls back the data deletion).
  Future<void> deleteSource(String packId) async {
    String? externalPath;
    await _database.transaction(() async {
      final row = await (_database.select(
        _database.learningPacks,
      )..where((r) => r.id.equals(packId))).getSingleOrNull();
      if (row == null) return;
      if (row.isBuiltin || isBundledLearningPackId(row.id)) {
        await _samples.markBundledResourceDismissed(row.id);
      }
      if (row.storageKind == externalPackStorageKind) {
        final relativePath = row.relativePath;
        if (relativePath != null) {
          final siblings =
              await (_database.select(_database.learningPacks)..where(
                    (r) =>
                        r.storageKind.equals(externalPackStorageKind) &
                        r.relativePath.equals(relativePath),
                  ))
                  .get();
          for (final sibling in siblings) {
            await _sources.deleteSource(sibling.id);
          }
          externalPath = relativePath;
        }
      } else {
        final deleted = await _sources.deleteSource(packId);
        if (!deleted) return;
      }
      await _catalog.rebuildCatalog();
    });
    if (externalPath != null) {
      try {
        await _external.deleteExternalFile(externalPath!);
      } on Object {
        // Data deletion already committed; surface nothing here. The file
        // stays behind and can be cleaned manually.
      }
    }
  }

  /// Review and answer history for one canonical key, newest first.
  Future<List<CanonicalWordHistoryEntry>> historyForCanonicalWord(
    String canonicalWordKey,
  ) => _catalog.historyForCanonicalWord(canonicalWordKey);
}
