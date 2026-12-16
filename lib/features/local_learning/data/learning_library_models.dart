import '../domain/canonical_words.dart';
import '../domain/content_codec.dart';
import '../domain/generated_questions.dart';
import '../domain/learning_models.dart';

/// Reserved identity of the legacy read-only sample.
const String builtinSamplePackId = 'builtin.sample.en.a1';

/// Stable identities for resources shipped in the first built-in batch.
const String bundledPepGrade3UpperPackId = 'builtin.en.pep_grade3_upper';
const String bundledNewConcept1PackId = 'builtin.en.new_concept_1';
const String bundledGaokaoCore688PackId = 'builtin.en.gaokao_core_688';
const String bundledCet4HighFrequencyPackId = 'builtin.en.cet4_high_frequency';
const String bundledCet6PortablePackId = 'builtin.en.cet6_portable';
const String bundledIeltsTrueVocabulary5PackId =
    'builtin.en.ielts_true_vocabulary_5';
const String bundledToeflIbtCategoryPackId = 'builtin.en.toefl_ibt_category';

/// Every source ID that must remain read-only after import or backup restore.
const Set<String> bundledLearningPackIds = {
  builtinSamplePackId,
  bundledPepGrade3UpperPackId,
  bundledNewConcept1PackId,
  bundledGaokaoCore688PackId,
  bundledCet4HighFrequencyPackId,
  bundledCet6PortablePackId,
  bundledIeltsTrueVocabulary5PackId,
  bundledToeflIbtCategoryPackId,
};

/// Whether [id] is one of the app's bundled learning sources.
bool isBundledLearningPackId(String id) => bundledLearningPackIds.contains(id);

/// Prefix for sync-state rows that remember an explicitly deleted bundled
/// source. Missing bundled sources with a dismissal marker are not re-seeded.
const String bundledResourceDismissedKeyPrefix =
    'local_learning.bundled_resource_dismissed.v1.';

String bundledResourceDismissedKey(String packId) =>
    '$bundledResourceDismissedKeyPrefix$packId';

/// Persistent one-time marker for the legacy bundled sample/default-plan seed.
const String initialSampleSeededKey = 'local_learning.initial_sample_seeded.v1';

/// Marker written by the first bundled-resource batch.
///
/// Kept so an upgraded installation can distinguish a deliberately empty
/// restored library from a fresh install that has never seen bundled content.
const String bundledResourcesSeededV1Key =
    'local_learning.bundled_resources_seeded.v1';

/// Persistent marker for the current bundled-resource batch.
///
/// A new version is used instead of [initialSampleSeededKey] so installations
/// that previously ran the legacy one-pack sample are still eligible for the
/// resource library, and the v1 key lets existing installs receive the CET-6,
/// IELTS and TOEFL additions without re-seeding a restored empty library.
const String bundledResourcesSeededKey =
    'local_learning.bundled_resources_seeded.v2';

/// Transitional alias until the material summary surface rename completes.
typedef LearningPackSummary = ResourceMaterialSummary;

/// Minimal existing-source projection used for duplicate fingerprint matching.
class GeneratedSourceRecord {
  const GeneratedSourceRecord({
    required this.packId,
    required this.title,
    required this.languageCode,
    required this.createdAt,
  });

  final String packId;
  final String title;
  final String languageCode;
  final DateTime createdAt;
}

/// Preview of the merged-word and current-plan impact of deleting one source.
class SourceDeletionImpact {
  const SourceDeletionImpact({
    required this.sourceCount,
    required this.otherSourceCount,
    required this.canonicalWordCount,
    required this.sharedWordCount,
    required this.exclusiveWordCount,
    required this.hasCurrentPlan,
    required this.matchingWordCount,
    required this.matchingWordsRetained,
    required this.matchingWordsRemoved,
    this.sharedExternalPackIds = const [],
  });

  /// Sources contributing to the affected canonical words, including the
  /// source being deleted.
  final int sourceCount;

  /// Other sources that still contribute to at least one shared canonical word.
  final int otherSourceCount;

  /// Distinct merged canonical words supplied by the source being deleted.
  final int canonicalWordCount;

  /// Affected canonical words that remain because another source supplies them.
  final int sharedWordCount;

  /// Affected canonical words that disappear because this is their only source.
  final int exclusiveWordCount;

  final bool hasCurrentPlan;

  /// Affected canonical words currently matched by the plan.
  final int matchingWordCount;

  /// Matching canonical words that remain after deletion.
  final int matchingWordsRetained;

  /// Matching canonical words that disappear from the plan after deletion.
  final int matchingWordsRemoved;

  /// Sibling external packs whose backing file is removed together with this
  /// source (single-file multi-pack registration).
  final List<String> sharedExternalPackIds;
}

/// How an imported source should be handled when its ID already exists.
enum PackConflictChoice { replace, resetAndReplace, keepBoth, skip }

/// One incoming source whose ID requires a user decision.
class PackImportConflict {
  PackImportConflict({
    required this.pack,
    required this.existing,
    required this.hasProgress,
    required this.isBuiltin,
    required Set<PackConflictChoice> allowedChoices,
  }) : allowedChoices = Set.unmodifiable(allowedChoices);

  final LearningPack pack;
  final LearningPackSummary? existing;
  final bool hasProgress;
  final bool isBuiltin;
  final Set<PackConflictChoice> allowedChoices;

  bool get contentChanged =>
      existing == null || existing!.contentHash != pack.contentHash;
}

/// One canonical identity that a conflicting source would change or drop.
class PackKeyChangeImpact {
  const PackKeyChangeImpact({
    required this.packId,
    required this.canonicalWordKey,
    required this.affectedQuestionKeys,
    required this.hasProgress,
  });

  /// Source whose re-import changes the identity.
  final String packId;

  /// Canonical word key that would lose its current identity.
  final String canonicalWordKey;

  /// Canonical question keys currently attached to [canonicalWordKey].
  final List<String> affectedQuestionKeys;

  /// Whether any study progress is attached to [canonicalWordKey].
  final bool hasProgress;
}

/// Validation-complete import preview. No database write happens here.
class ContentImportPreview {
  ContentImportPreview({
    required this.file,
    required List<PackImportConflict> conflicts,
    List<PackKeyChangeImpact> keyChangeImpacts = const [],
  }) : conflicts = List.unmodifiable(conflicts),
       keyChangeImpacts = List.unmodifiable(keyChangeImpacts);

  final LearningContentFile file;
  final List<PackImportConflict> conflicts;

  /// Canonical identities that a conflicting source would change or drop.
  ///
  /// Only identity changes are reported: a renamed or removed sense key, and a
  /// removed form key. Ordinary definition, example, question or answer edits
  /// never produce an impact.
  final List<PackKeyChangeImpact> keyChangeImpacts;

  int get totalPacks => file.packs.length;
  List<LearningPack> get packs => file.packs;
  int get totalWords => wordCount;
  int get totalQuestions => questionCount;
  int get wordCount =>
      file.packs.fold(0, (total, pack) => total + pack.words.length);
  int get questionCount =>
      file.packs.fold(0, (total, pack) => total + questionCountForPack(pack));

  /// Questions [pack] will have after empty-question words are generated.
  int questionCountForPack(LearningPack pack) => effectiveQuestionCount(pack);

  /// Translation questions retained by the source but skipped by study.
  int get ignoredQuestionCount {
    var count = 0;
    for (final pack in file.packs) {
      for (final word in pack.words) {
        for (final question in word.questions) {
          if (isExcludedStudyQuestionType(
            question.type,
            formKey: question.formKey,
          )) {
            count++;
          }
        }
      }
    }
    return count;
  }

  /// Words whose only questions are skipped, so they cannot enter study.
  int get wordsWithoutStudyQuestions {
    var count = 0;
    for (final pack in file.packs) {
      for (final word in pack.words) {
        if (word.questions.isEmpty) {
          // Generated questions always include a playable choice question.
          continue;
        }
        if (word.questions.every(
          (question) => isExcludedStudyQuestionType(
            question.type,
            formKey: question.formKey,
          ),
        )) {
          count++;
        }
      }
    }
    return count;
  }

  PackImportConflict? conflictFor(String packId) {
    for (final conflict in conflicts) {
      if (conflict.pack.id == packId) return conflict;
    }
    return null;
  }
}

/// An explicit import decision set. New and unchanged sources need no choice.
class ContentImportPlan {
  ContentImportPlan.fromPreview(
    ContentImportPreview preview, {
    Map<String, PackConflictChoice> choices = const {},
    Map<String, PackConflictChoice> decisions = const {},
  }) : file = preview.file,
       choices = Map<String, PackConflictChoice>.unmodifiable({
         ...decisions,
         ...choices,
       });

  /// Bypasses preview construction. [LearningLibraryRepository.applyContentImport]
  /// still validates the complete file before opening its transaction.
  ContentImportPlan.unchecked(
    this.file, {
    Map<String, PackConflictChoice> choices = const {},
    Map<String, PackConflictChoice> decisions = const {},
  }) : choices = Map<String, PackConflictChoice>.unmodifiable({
         ...decisions,
         ...choices,
       });

  final LearningContentFile file;
  final Map<String, PackConflictChoice> choices;

  ContentImportPlan withChoice(String packId, PackConflictChoice choice) {
    return ContentImportPlan.unchecked(
      file,
      choices: {...choices, packId: choice},
    );
  }
}

/// Exact disposition of each pack in one committed import.
///
/// `appliedPackIds` contains packs that wrote content. `noOpPackIds` contains
/// identical existing packs that required no write. `skippedPackIds` contains
/// conflicting packs the user explicitly chose to skip.
class ContentImportResult {
  ContentImportResult({
    required Iterable<String> appliedPackIds,
    required Iterable<String> noOpPackIds,
    required Iterable<String> skippedPackIds,
    this.obsoleteExternalFilePaths = const [],
  }) : appliedPackIds = List.unmodifiable(appliedPackIds),
       noOpPackIds = List.unmodifiable(noOpPackIds),
       skippedPackIds = List.unmodifiable(skippedPackIds);

  final List<String> appliedPackIds;
  final List<String> noOpPackIds;
  final List<String> skippedPackIds;

  /// Old external files replaced by this import; callers delete them after the
  /// registration transaction commits.
  final List<String> obsoleteExternalFilePaths;

  int get appliedCount => appliedPackIds.length;
  int get noOpCount => noOpPackIds.length;
  int get skippedCount => skippedPackIds.length;
}

/// One persisted canonical-word history record.
class CanonicalWordHistoryEntry {
  const CanonicalWordHistoryEntry({
    required this.id,
    required this.kind,
    required this.occurredAt,
  });

  final String id;
  final CanonicalWordHistoryKind kind;
  final DateTime occurredAt;
}

/// The history tables that can retain a source-deleted canonical key.
enum CanonicalWordHistoryKind { review, attempt }

/// Runs the same strict whole-file validator used by the codec. Decoding the
/// re-encoded result also computes canonical per-source content hashes.
LearningContentFile validateLearningContentFile(
  LearningContentFile file, {
  bool enforceLibraryLimits = true,
}) {
  return decodeLearningContent(
    encodeLearningContent(file, enforceLibraryLimits: enforceLibraryLimits),
    enforceLibraryLimits: enforceLibraryLimits,
  );
}

/// `learning_packs.storage_kind` value for external-library packs.
const String externalPackStorageKind = 'external_db';
