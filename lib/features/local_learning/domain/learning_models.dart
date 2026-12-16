/// A validated local learning content file.
class LearningContentFile {
  const LearningContentFile({
    required this.packs,
    this.exportedAt,
    this.schemaVersion = LearningContentFile.currentSchemaVersion,
  });

  static const String format = 'langrage.learning-content';
  static const String formatValue = format;
  static const int currentSchemaVersion = 4;

  final int schemaVersion;
  final DateTime? exportedAt;
  final List<LearningPack> packs;
}

/// A pack of words for one language.
class LearningPack {
  const LearningPack({
    required this.id,
    required this.version,
    required this.title,
    required this.language,
    required this.words,
    this.description,
    this.contentHash = '',
    this.source,
  });

  final String id;
  final int version;
  final String title;
  final String? description;
  final LearningLanguage language;
  final List<LearningWord> words;
  final String contentHash;

  /// Optional metadata describing where this pack's content came from.
  final LearningSourceMetadata? source;
}

/// Where a learning pack's content came from.
///
/// Every field except [kind] is optional; sources may be recorded without a
/// file name, checksum, or page count.
class LearningSourceMetadata {
  const LearningSourceMetadata({
    required this.kind,
    this.fileName,
    this.sha256,
    this.pageCount,
  });

  final String kind;
  final String? fileName;
  final String? sha256;
  final int? pageCount;
}

/// Language metadata for a learning pack.
class LearningLanguage {
  const LearningLanguage({
    required this.code,
    required this.name,
    this.nativeName,
  });

  final String code;
  final String name;
  final String? nativeName;
}

/// One surface form of a word.
class LearningForm {
  const LearningForm({required this.key, required this.text, this.label});

  final String key;
  final String text;

  /// Optional display label such as `past` or `plural`.
  final String? label;
}

/// A word and its questions.
class LearningWord {
  const LearningWord({
    required this.id,
    required this.headword,
    required this.definitions,
    required this.questions,
    this.reading,
    this.partOfSpeech,
    this.examples = const [],
    required this.senseKey,
    required this.forms,
  });

  final String id;
  final String headword;

  final String? reading;
  final String? partOfSpeech;
  final List<String> definitions;
  final List<LearningExample> examples;

  /// Stable sense identity within the headword's language.
  final String senseKey;

  /// Surface forms merged by normalized key.
  final List<LearningForm> forms;
  final List<LearningQuestion> questions;
}

/// A word as it appears in one imported pack.
class SourceWord {
  const SourceWord({
    required this.packId,
    required this.languageCode,
    required this.word,
  });

  final String packId;
  final String languageCode;
  final LearningWord word;
}

/// A word merged from every source that shares one canonical identity.
class CanonicalWord {
  const CanonicalWord({
    required this.key,
    required this.languageCode,
    required this.headword,
    required this.definitions,
    this.reading,
    this.partOfSpeech,
    this.examples = const [],
    required this.senseKey,
    required this.forms,
    this.questions = const [],
    this.sources = const [],
  });

  /// Normalized language + headword + senseKey identity.
  final String key;
  final String languageCode;

  final String headword;
  final String? reading;
  final String? partOfSpeech;
  final List<String> definitions;
  final List<LearningExample> examples;

  /// Stable sense identity within the headword's language.
  final String senseKey;

  /// Surface forms merged by normalized key.
  final List<LearningForm> forms;
  final List<LearningQuestion> questions;
  final List<SourceWord> sources;
}

/// An example sentence and its optional translation.
class LearningExample {
  const LearningExample({required this.text, this.translation});

  final String text;
  final String? translation;
}

/// The question types supported by the local learning module.
enum LearningQuestionType {
  choice('choice'),
  fillBlank('fill_blank'),
  dictation('dictation');

  const LearningQuestionType(this.jsonValue);

  final String jsonValue;
}

/// A question attached to a word.
class LearningQuestion {
  const LearningQuestion({
    required this.id,
    required this.type,
    required this.stem,
    required this.answers,
    this.wordId = '',
    this.options = const [],
    this.optionWords = const [],
    this.explanation,
    this.caseSensitive = false,
    this.formKey,
  });

  final String id;
  final String wordId;
  final LearningQuestionType type;

  /// Optional word-form this question targets.
  final String? formKey;
  final String stem;
  final List<String> options;
  final List<String> optionWords;
  final List<String> answers;
  final String? explanation;
  final bool caseSensitive;
}

/// The single local study plan over selected resource materials.
class LearningPlan {
  LearningPlan({
    required this.id,
    required this.languageCode,
    required this.dailyNewCount,
    required this.createdAt,
    required this.updatedAt,
    List<String> materialIds = const [],
  }) : materialIds = List<String>.unmodifiable(materialIds);

  final String id;
  final String languageCode;

  /// Resource materials (pack IDs) this plan draws its words from.
  final List<String> materialIds;

  /// Maximum number of never-reviewed words added to one day's queue.
  final int dailyNewCount;
  final DateTime createdAt;
  final DateTime updatedAt;

  LearningPlan copyWith({
    String? languageCode,
    List<String>? materialIds,
    int? dailyNewCount,
    DateTime? updatedAt,
  }) {
    return LearningPlan(
      id: id,
      languageCode: languageCode ?? this.languageCode,
      materialIds: materialIds ?? this.materialIds,
      dailyNewCount: dailyNewCount ?? this.dailyNewCount,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// One selectable resource material shown by the plan and data UIs.
class ResourceMaterialSummary {
  const ResourceMaterialSummary({
    required this.id,
    required this.title,
    required this.languageCode,
    required this.languageName,
    required this.wordCount,
    required this.questionCount,
    required this.isBuiltin,
    required this.contentHash,
    required this.createdAt,
    required this.updatedAt,
    this.description,
    this.languageNativeName,
    this.isExternal = false,
    this.externalFileMissing = false,
    this.relativePath,
    int? materializedWordCount,
  }) : materializedWordCount = materializedWordCount ?? wordCount;

  final String id;
  final String title;
  final String? description;
  final String languageCode;
  final String languageName;
  final String? languageNativeName;
  final String contentHash;
  final bool isBuiltin;

  /// True when this pack is a metadata-only registration backed by an
  /// external SQLite file instead of inline `source_words` rows.
  final bool isExternal;

  /// Whether the external backing file is missing (registration survived a
  /// restore or a manual deletion).
  final bool externalFileMissing;

  /// External file path for metadata-only packs; null for inline packs.
  final String? relativePath;

  /// Words actually persisted inline. Equals [wordCount] for inline packs.
  final int materializedWordCount;
  final int wordCount;
  final int questionCount;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// The rating buttons offered during local study.
///
/// v1 offers Again / Hard / Good only; there is no Easy rating.
enum LearningRating {
  again('Again'),
  hard('Hard'),
  good('Good');

  const LearningRating(this.wire);

  /// Value stored in `ReviewEvents.rating` and in backups.
  final String wire;

  /// Parses the persisted or imported rating value.
  static LearningRating fromWire(String? value) {
    for (final rating in values) {
      if (rating.wire == value) {
        return rating;
      }
    }
    throw ArgumentError.value(value, 'rating', 'Unsupported learning rating');
  }
}

/// FSRS phase stored in `LearningCards.state`.
enum LearningCardState {
  newCard('newCard'),
  learning('learning'),
  review('review'),
  relearning('relearning');

  const LearningCardState(this.wire);

  /// Value stored in `LearningCards.state`.
  final String wire;

  /// Parses the persisted card phase.
  static LearningCardState fromWire(String? value) {
    for (final state in values) {
      if (state.wire == value) {
        return state;
      }
    }
    throw ArgumentError.value(value, 'state', 'Unsupported card phase');
  }
}

/// Rebuildable FSRS projection for one plan/word pair.
///
/// [ReviewEvent] rows are the source of truth; this projection is derived from
/// them and can always be recomputed with
/// `StudyRepository.rebuildCardsFromEvents`.
class LearningCard {
  const LearningCard({
    required this.cardId,
    required this.cardKey,
    required this.planId,
    required this.wordId,
    required this.stability,
    required this.difficulty,
    required this.due,
    this.lastReview,
    required this.elapsedDays,
    required this.scheduledDays,
    required this.reps,
    required this.lapses,
    required this.state,
    this.learningStepIndex,
    required this.createdAt,
    required this.updatedAt,
  });

  final int cardId;
  final String cardKey;
  final String planId;
  final String wordId;

  /// FSRS stability. Zero means the card has never been reviewed.
  final double stability;

  /// FSRS difficulty. Zero means the card has never been reviewed.
  final double difficulty;

  /// Instant the card becomes due.
  final DateTime due;

  /// Instant of the last rating, or null for a never-reviewed card.
  final DateTime? lastReview;
  final int elapsedDays;
  final int scheduledDays;
  final int reps;
  final int lapses;
  final LearningCardState state;

  /// Learning/relearning step index, null outside those phases.
  final int? learningStepIndex;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// True when the card has never been rated.
  bool get isNew => state == LearningCardState.newCard;

  LearningCard copyWith({
    double? stability,
    double? difficulty,
    DateTime? due,
    DateTime? lastReview,
    int? elapsedDays,
    int? scheduledDays,
    int? reps,
    int? lapses,
    LearningCardState? state,
    int? learningStepIndex,
    DateTime? updatedAt,
  }) {
    return LearningCard(
      cardId: cardId,
      cardKey: cardKey,
      planId: planId,
      wordId: wordId,
      stability: stability ?? this.stability,
      difficulty: difficulty ?? this.difficulty,
      due: due ?? this.due,
      lastReview: lastReview ?? this.lastReview,
      elapsedDays: elapsedDays ?? this.elapsedDays,
      scheduledDays: scheduledDays ?? this.scheduledDays,
      reps: reps ?? this.reps,
      lapses: lapses ?? this.lapses,
      state: state ?? this.state,
      learningStepIndex: learningStepIndex ?? this.learningStepIndex,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// Immutable review-rating event and the authoritative study history.
class ReviewEvent {
  const ReviewEvent({
    required this.id,
    required this.planId,
    String? canonicalWordKey,
    String? wordId,
    required this.rating,
    required this.reviewedAt,
    required this.algorithmVersion,
    required this.elapsedDays,
    required this.scheduledDays,
    required this.stability,
    required this.difficulty,
    required this.cardPhase,
    this.learningStepIndex,
    required this.reps,
    required this.lapses,
    required this.totalReviews,
  }) : canonicalWordKey = canonicalWordKey ?? wordId ?? '',
       assert(canonicalWordKey != null || wordId != null),
       assert(
         canonicalWordKey == null ||
             wordId == null ||
             canonicalWordKey == wordId,
         'canonicalWordKey and wordId must agree.',
       );

  final String id;
  final String planId;

  /// Canonical word identity carried by this event.
  final String canonicalWordKey;

  /// Compatibility alias for the canonical word identity.
  String get wordId => canonicalWordKey;
  final LearningRating rating;

  /// UTC instant the rating was given.
  final DateTime reviewedAt;

  /// Scheduler version that produced the snapshot below.
  final String algorithmVersion;
  final int elapsedDays;
  final int scheduledDays;
  final double stability;
  final double difficulty;

  /// Card phase right after this rating.
  final LearningCardState cardPhase;
  final int? learningStepIndex;
  final int reps;
  final int lapses;

  /// Number of review events recorded for this word, including this one.
  final int totalReviews;
}

/// The persisted phase of a new word in today's learning flow.
enum LearningWordStage {
  card('card'),
  initialCheck('initial_check'),
  afterInitialCheck('after_initial_check'),
  practice('practice'),
  relearn('relearn');

  const LearningWordStage(this.wire);

  /// Value stored in `DailyItems.learningStage`.
  final String wire;

  /// Parses the persisted learning stage.
  static LearningWordStage fromWire(String value) {
    for (final stage in values) {
      if (stage.wire == value) {
        return stage;
      }
    }
    throw ArgumentError.value(value, 'stage', 'Unsupported learning stage');
  }
}

/// One fixed question slot in the reinforcement phase.
enum ReviewQuestionSlot {
  dictation('dictation'),
  other('other');

  const ReviewQuestionSlot(this.wire);

  /// Value used by persisted and runtime review-slot selections.
  final String wire;

  /// Parses a persisted review question slot.
  static ReviewQuestionSlot fromWire(String value) {
    for (final slot in values) {
      if (slot.wire == value) {
        return slot;
      }
    }
    throw ArgumentError.value(value, 'slot', 'Unsupported review slot');
  }
}

/// One frozen item in a day's study queue.
class DailyItem {
  const DailyItem({
    required this.planId,
    required this.localDate,
    String? canonicalWordKey,
    String? wordId,
    required this.itemType,
    required this.status,
    this.ratedAt,
    this.learningStage = LearningWordStage.card,
    this.learningCorrectCount = 0,
    this.learningWrongStreak = 0,
    this.learningRelearnCount = 0,
    this.learningDictationPassedAt,
    this.reviewDictationQuestionKey,
    this.reviewOtherQuestionKey,
    this.reviewDictationPassedAt,
    this.reviewOtherPassedAt,
    this.reviewWrongCount = 0,
    required this.createdAt,
  }) : canonicalWordKey = canonicalWordKey ?? wordId ?? '',
       assert(canonicalWordKey != null || wordId != null),
       assert(
         canonicalWordKey == null ||
             wordId == null ||
             canonicalWordKey == wordId,
         'canonicalWordKey and wordId must agree.',
       );

  final String planId;

  /// Device-local study date in `yyyy-MM-dd` form.
  final String localDate;

  /// Canonical word identity frozen into this day's queue.
  final String canonicalWordKey;

  /// Compatibility alias for the canonical word identity.
  String get wordId => canonicalWordKey;
  final DailyItemType itemType;
  final DailyItemStatus status;

  /// Instant the item was rated, or null before the rating wall is passed.
  ///
  /// Legacy/imported items may use this as their completion timestamp when no
  /// separate rating time was recorded.
  final DateTime? ratedAt;

  /// Current phase for a new-word item.
  final LearningWordStage learningStage;

  /// Number of correct non-dictation learning answers accumulated for this word.
  final int learningCorrectCount;

  /// Consecutive incorrect learning answers for this word.
  final int learningWrongStreak;

  /// Number of times this word re-entered learning today.
  final int learningRelearnCount;

  /// First successful base-form dictation in the current learning pass.
  final DateTime? learningDictationPassedAt;

  /// Fixed dictation question selected for reinforcement.
  final String? reviewDictationQuestionKey;

  /// Fixed non-dictation question selected for reinforcement.
  final String? reviewOtherQuestionKey;

  /// First successful dictation attempt in reinforcement.
  final DateTime? reviewDictationPassedAt;

  /// First successful non-dictation attempt in reinforcement.
  final DateTime? reviewOtherPassedAt;

  /// Incorrect reinforcement attempts accumulated for this word.
  final int reviewWrongCount;

  /// Returns the fixed question key for [slot], if one has been selected.
  String? reviewQuestionKey(ReviewQuestionSlot slot) => switch (slot) {
    ReviewQuestionSlot.dictation => reviewDictationQuestionKey,
    ReviewQuestionSlot.other => reviewOtherQuestionKey,
  };

  /// Returns the first pass time for [slot], if it has passed.
  DateTime? reviewPassedAt(ReviewQuestionSlot slot) => switch (slot) {
    ReviewQuestionSlot.dictation => reviewDictationPassedAt,
    ReviewQuestionSlot.other => reviewOtherPassedAt,
  };

  /// True when ordinary answers and the separate dictation requirement passed.
  bool get learningComplete =>
      learningCorrectCount >= 3 && learningDictationPassedAt != null;

  /// True when both reinforcement question slots have passed.
  bool get reviewComplete =>
      reviewDictationPassedAt != null && reviewOtherPassedAt != null;

  final DateTime createdAt;
}

/// Whether a daily item is a new word or a due review.
enum DailyItemType {
  newItem('new'),
  review('review');

  const DailyItemType(this.wire);

  /// Value stored in `DailyItems.itemType`.
  final String wire;

  /// Parses the persisted item type.
  static DailyItemType fromWire(String? value) {
    for (final type in values) {
      if (type.wire == value) {
        return type;
      }
    }
    throw ArgumentError.value(value, 'itemType', 'Unsupported daily item type');
  }
}

/// Whether a daily item is finished.
enum DailyItemStatus {
  pending('pending'),
  done('done');

  const DailyItemStatus(this.wire);

  /// Value stored in `DailyItems.status`.
  final String wire;

  /// Parses the persisted item status.
  static DailyItemStatus fromWire(String? value) {
    for (final status in values) {
      if (status.wire == value) {
        return status;
      }
    }
    throw ArgumentError.value(value, 'status', 'Unsupported daily item status');
  }
}
