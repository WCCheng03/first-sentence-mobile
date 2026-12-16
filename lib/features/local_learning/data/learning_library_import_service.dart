import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/content_codec.dart';
import '../domain/generated_questions.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import 'learning_library_catalog_store.dart';
import 'learning_library_models.dart';
import 'learning_library_source_store.dart';
import 'learning_mappers.dart';

/// One canonical identity whose stored questions a re-import would orphan.
class _KeyChange {
  _KeyChange(this.canonicalWordKey, {this.lostFormKeys = const <String>{}});

  final String canonicalWordKey;

  /// Form keys the incoming word no longer declares. Empty means the whole word
  /// identity changed, so every stored question of the word is affected.
  final Set<String> lostFormKeys;

  bool affectsQuestion(CanonicalQuestionRow question) {
    if (lostFormKeys.isEmpty) return true;
    final formKey = question.formKey;
    return formKey != null &&
        lostFormKeys.contains(normalizeIdentityText(formKey));
  }
}

/// Whole-file import: preview, conflict resolution and batched writes. Opens
/// no transactions of its own: the facade owns the boundary.
class LearningLibraryImportService {
  LearningLibraryImportService(this._database, this._sources, this._catalog);

  final AppDatabase _database;
  final LearningLibrarySourceStore _sources;
  final LearningLibraryCatalogStore _catalog;

  Future<ContentImportPreview> previewContentImport(
    LearningContentFile file, {
    bool enforceLibraryLimits = true,
  }) async {
    final validated = validateLearningContentFile(
      file,
      enforceLibraryLimits: enforceLibraryLimits,
    );
    final existingRows = await _database.select(_database.learningPacks).get();
    final existingById = {for (final row in existingRows) row.id: row};
    final sourceCounts = await _sources.sourceCounts();
    final conflicts = <PackImportConflict>[];
    final keyChangeImpacts = <PackKeyChangeImpact>[];

    for (final pack in validated.packs) {
      final existing = existingById[pack.id];
      final reserved = pack.id == builtinSamplePackId;
      if (existing != null && existing.contentHash == pack.contentHash) {
        continue;
      }
      if (existing == null && !reserved) continue;

      final keyChanges = existing == null
          ? const <PackKeyChangeImpact>[]
          : await _keyChangeImpacts(pack: pack, existing: existing);
      keyChangeImpacts.addAll(keyChanges);
      final hasProgress =
          existing != null && await _sources.sourceHasProgress(existing.id);
      final isBuiltin = reserved || (existing?.isBuiltin ?? false);
      final requiresReset =
          hasProgress || keyChanges.any((impact) => impact.hasProgress);
      final allowed = allowedChoices(
        isBuiltin: isBuiltin,
        requiresReset: requiresReset,
      );
      conflicts.add(
        PackImportConflict(
          pack: pack,
          existing: existing == null
              ? null
              : _sources.summaryFromRow(
                  existing,
                  counts: sourceCounts[existing.id] ?? const SourceCounts(0, 0),
                ),
          hasProgress: hasProgress,
          isBuiltin: isBuiltin,
          allowedChoices: allowed,
        ),
      );
    }

    return ContentImportPreview(
      file: validated,
      conflicts: conflicts,
      keyChangeImpacts: keyChangeImpacts,
    );
  }

  /// Writes one validated batch inside the caller's transaction and returns
  /// exactly which packs were applied, unchanged, or skipped.
  Future<ContentImportResult> applyWithinTransaction(
    LearningContentFile validatedFile,
    Map<String, PackConflictChoice> choices,
    DateTime now, {
    bool enforceLibraryLimits = true,
    Map<String, List<LearningWord>>? generatedWordsByPack,
  }) async {
    final existingRows = await _database.select(_database.learningPacks).get();
    final existingById = {for (final row in existingRows) row.id: row};
    final decisions = <String, PackConflictChoice>{};
    final noOps = <String>{};
    final appliedPackIds = <String>[];
    final skippedPackIds = <String>[];
    final obsoleteExternalFilePaths = <String>[];

    // Resolve and validate everything before the first write.
    for (final pack in validatedFile.packs) {
      final existing = existingById[pack.id];
      final reserved = pack.id == builtinSamplePackId;
      final existingMatches =
          existing != null && existing.contentHash == pack.contentHash;
      if (existingMatches) {
        noOps.add(pack.id);
        continue;
      }
      if (existing == null && !reserved) continue;

      final keyChanges = existing == null
          ? const <PackKeyChangeImpact>[]
          : await _keyChangeImpacts(pack: pack, existing: existing);
      final hasProgress =
          existing != null && await _sources.sourceHasProgress(existing.id);
      final isBuiltin = reserved || (existing?.isBuiltin ?? false);
      final requiresReset =
          hasProgress || keyChanges.any((impact) => impact.hasProgress);
      final allowed = allowedChoices(
        isBuiltin: isBuiltin,
        requiresReset: requiresReset,
      );
      final choice = choices[pack.id];
      if (choice == null) {
        throw StateError(
          'Import conflict for "${pack.id}" has not been resolved.',
        );
      }
      if (!allowed.contains(choice)) {
        throw StateError(
          'Choice ${choice.toString()} is not allowed for source "${pack.id}".',
        );
      }
      decisions[pack.id] = choice;
    }

    final counts = await _sources.sourceCounts();
    _checkLibraryLimits(
      packs: validatedFile.packs,
      existingRows: existingRows,
      sourceCounts: counts,
      decisions: decisions,
      noOps: noOps,
      enforceLibraryLimits: enforceLibraryLimits,
    );

    final usedIds = <String>{
      ...existingById.keys,
      ...validatedFile.packs.map((pack) => pack.id),
    };
    final targetIds = <String, String>{};
    for (final pack in validatedFile.packs) {
      final existing = existingById[pack.id];
      final choice = decisions[pack.id];
      if (noOps.contains(pack.id) || choice == PackConflictChoice.skip) {
        continue;
      }
      if (choice == PackConflictChoice.keepBoth) {
        targetIds[pack.id] = _sources.uniqueCopyId(pack.id, usedIds);
      } else if (existing != null) {
        targetIds[pack.id] = existing.id;
      } else {
        targetIds[pack.id] = pack.id;
        usedIds.add(pack.id);
      }
    }

    for (final pack in validatedFile.packs) {
      final existing = existingById[pack.id];
      final choice = decisions[pack.id];
      if (noOps.contains(pack.id)) {
        continue;
      }
      if (choice == PackConflictChoice.skip) {
        skippedPackIds.add(pack.id);
        continue;
      }

      if (choice == PackConflictChoice.resetAndReplace && existing != null) {
        await _sources.clearSourceProgress(existing.id);
      }

      final targetId = targetIds[pack.id]!;
      final replacing =
          existing != null && choice != PackConflictChoice.keepBoth;
      if (replacing) {
        await _sources.deleteSourceWords(existing.id);
        // A legacy external row replaced inline leaves its backing file
        // behind unless no other pack still shares it.
        if (existing.storageKind == externalPackStorageKind) {
          final oldPath = existing.relativePath;
          if (oldPath != null) {
            final siblings =
                await (_database.select(_database.learningPacks)..where((row) {
                      return row.storageKind.equals(externalPackStorageKind) &
                          row.relativePath.equals(oldPath) &
                          row.id.equals(existing.id).not();
                    }))
                    .get();
            if (siblings.isEmpty) {
              obsoleteExternalFilePaths.add(oldPath);
            }
          }
        }
      }

      final targetPack = choice == PackConflictChoice.keepBoth
          ? _sources.copyPackWithId(pack, targetId)
          : pack;
      final targetIsBuiltin =
          targetId == builtinSamplePackId &&
          existing?.isBuiltin == true &&
          choice != PackConflictChoice.keepBoth;
      final generatedWords =
          generatedWordsByPack?[pack.id] ??
          generateQuestionsForPack(pack).words;
      await _sources.writeSource(
        pack: targetPack,
        targetId: targetId,
        existing: replacing ? existing : null,
        isBuiltin: targetIsBuiltin,
        now: now,
        persistedWords: generatedWords,
      );
      appliedPackIds.add(pack.id);
    }

    if (appliedPackIds.isNotEmpty) {
      await _catalog.rebuildCatalog();
      // Imported content may bring new languages: the unified
      // catalog is refreshed in the same transaction so every selector
      // stays a single source of truth.
      await _catalog.seedLanguagesFromLibrary();
    }

    return ContentImportResult(
      appliedPackIds: appliedPackIds,
      noOpPackIds: noOps,
      skippedPackIds: skippedPackIds,
      obsoleteExternalFilePaths: obsoleteExternalFilePaths,
    );
  }

  void _checkLibraryLimits({
    required List<LearningPack> packs,
    required List<LearningPackRow> existingRows,
    required Map<String, SourceCounts> sourceCounts,
    required Map<String, PackConflictChoice> decisions,
    required Set<String> noOps,
    required bool enforceLibraryLimits,
  }) {
    final existingById = {for (final row in existingRows) row.id: row};
    // Legacy metadata-only external rows never consume the inline caps.
    final externalExisting = existingRows
        .where((row) => row.storageKind == externalPackStorageKind)
        .length;
    var packCount = existingRows.length - externalExisting;
    var wordCount = sourceCounts.values.fold<int>(
      0,
      (sum, counts) => sum + counts.words,
    );
    var questionCount = sourceCounts.values.fold<int>(
      0,
      (sum, counts) => sum + counts.questions,
    );

    if (!enforceLibraryLimits) {
      // SQLite imports are limit-free by design; the library caps only
      // guard JSON imports.
      return;
    }

    for (final pack in packs) {
      final existing = existingById[pack.id];
      final choice = decisions[pack.id];
      if (noOps.contains(pack.id) || choice == PackConflictChoice.skip) {
        continue;
      }
      final incomingQuestions = effectiveQuestionCount(pack);
      final keepingBoth = choice == PackConflictChoice.keepBoth;
      if (existing == null || keepingBoth) {
        packCount++;
        wordCount += pack.words.length;
        questionCount += incomingQuestions;
      } else {
        final old = sourceCounts[existing.id] ?? const SourceCounts(0, 0);
        wordCount += pack.words.length - old.words;
        questionCount += incomingQuestions - old.questions;
      }
    }

    if (packCount > maxLearningPacks ||
        wordCount > maxLearningWords ||
        questionCount > maxLearningQuestions) {
      throw const LearningFormatException([
        LearningValidationError(
          path: 'packs',
          message: 'The import would exceed the local library limits.',
        ),
      ]);
    }
  }

  /// Choices offered for one conflicting source.
  ///
  /// The built-in sample is never silently replaced, and a source whose
  /// re-import would drop study progress must be reset explicitly rather than
  /// replaced in place.
  Set<PackConflictChoice> allowedChoices({
    required bool isBuiltin,
    required bool requiresReset,
  }) {
    if (isBuiltin) {
      return {PackConflictChoice.keepBoth, PackConflictChoice.skip};
    }
    if (requiresReset) {
      return {
        PackConflictChoice.resetAndReplace,
        PackConflictChoice.keepBoth,
        PackConflictChoice.skip,
      };
    }
    return {
      PackConflictChoice.replace,
      PackConflictChoice.keepBoth,
      PackConflictChoice.skip,
    };
  }

  /// Canonical identities that replacing [pack] would change or drop.
  ///
  /// Each stored source word is paired with the incoming word that carries the
  /// same headword. A missing pair, a different canonical key, or a form key
  /// the incoming word no longer declares is an identity change. Definition,
  /// example, question and answer edits are never compared.
  Future<List<PackKeyChangeImpact>> _keyChangeImpacts({
    required LearningPack pack,
    required LearningPackRow existing,
  }) async {
    final existingRows = await (_database.select(
      _database.sourceWords,
    )..where((row) => row.packId.equals(existing.id))).get();
    if (existingRows.isEmpty) return const [];

    final incomingByHeadword = <String, List<SourceWord>>{};
    for (final word in pack.words) {
      incomingByHeadword
          .putIfAbsent(normalizeIdentityText(word.headword), () => [])
          .add(
            SourceWord(
              packId: pack.id,
              languageCode: pack.language.code,
              word: word,
            ),
          );
    }

    final changes = <_KeyChange>[];
    final seenKeys = <String>{};
    for (final row in existingRows) {
      final source = sourceWordFromRow(
        row,
        languageCode: existing.languageCode,
      );
      final word = source.word;
      final oldKey = canonicalWordKey(
        languageCode: source.languageCode,
        headword: word.headword,
        senseKey: word.senseKey,
      );

      final candidates =
          incomingByHeadword[normalizeIdentityText(word.headword)];
      final SourceWord? counterpart = candidates == null || candidates.isEmpty
          ? null
          : candidates.removeAt(0);
      if (counterpart == null) {
        _recordKeyChange(changes, seenKeys, _KeyChange(oldKey));
        continue;
      }
      final counterpartWord = counterpart.word;
      final newKey = canonicalWordKey(
        languageCode: counterpart.languageCode,
        headword: counterpartWord.headword,
        senseKey: counterpartWord.senseKey,
      );
      if (newKey != oldKey) {
        _recordKeyChange(changes, seenKeys, _KeyChange(oldKey));
        continue;
      }

      final lostFormKeys = <String>{
        for (final form in word.forms)
          if (!counterpartWord.forms.any(
            (candidate) =>
                normalizeIdentityText(candidate.key) ==
                normalizeIdentityText(form.key),
          ))
            normalizeIdentityText(form.key),
      };
      if (lostFormKeys.isNotEmpty) {
        _recordKeyChange(
          changes,
          seenKeys,
          _KeyChange(oldKey, lostFormKeys: lostFormKeys),
        );
      }
    }
    if (changes.isEmpty) return const [];

    final impactedKeys = changes
        .map((change) => change.canonicalWordKey)
        .toSet();
    final questionRows = await (_database.select(
      _database.canonicalQuestions,
    )..where((row) => row.canonicalWordKey.isIn(impactedKeys))).get();
    final questionsByWord = <String, List<CanonicalQuestionRow>>{};
    for (final question in questionRows) {
      questionsByWord
          .putIfAbsent(question.canonicalWordKey, () => [])
          .add(question);
    }

    final keysWithProgress = await _sources.canonicalKeysWithProgress(
      impactedKeys,
    );

    final impacts = <PackKeyChangeImpact>[];
    for (final change in changes) {
      final stored = questionsByWord[change.canonicalWordKey] ?? const [];
      final affected = <String>[
        for (final question in stored)
          if (change.affectsQuestion(question)) question.key,
      ];
      impacts.add(
        PackKeyChangeImpact(
          packId: pack.id,
          canonicalWordKey: change.canonicalWordKey,
          affectedQuestionKeys: affected,
          hasProgress: keysWithProgress.contains(change.canonicalWordKey),
        ),
      );
    }
    return impacts;
  }

  void _recordKeyChange(
    List<_KeyChange> changes,
    Set<String> seenKeys,
    _KeyChange change,
  ) {
    if (seenKeys.add(change.canonicalWordKey)) {
      changes.add(change);
    }
  }
}
