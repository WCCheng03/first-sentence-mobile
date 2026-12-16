import 'package:drift/drift.dart';

/// Metadata for one imported learning source.
@DataClassName('LearningPackRow')
@TableIndex(
  name: 'learning_packs_language',
  columns: {#languageCode, #updatedAt},
)
class LearningPacks extends Table {
  TextColumn get id => text()();
  IntColumn get version => integer()();
  TextColumn get title => text()();
  TextColumn get description => text().nullable()();
  TextColumn get languageCode => text()();
  TextColumn get languageName => text()();
  TextColumn get languageNativeName => text().nullable()();
  TextColumn get contentHash => text()();
  BoolColumn get isBuiltin => boolean().withDefault(const Constant(false))();

  /// Optional import origin. Every source column is nullable because a pack
  /// can be created without a recorded file name, checksum or page count.
  TextColumn get sourceKind => text().nullable()();
  TextColumn get sourceFileName => text().nullable()();
  TextColumn get sourceSha256 => text().nullable()();
  IntColumn get sourcePageCount => integer().nullable()();

  /// External-library storage. NULL means the rows live in `source_words`
  /// inline (the pre-v18 behavior); 'external_db' means the pack is a
  /// metadata-only registration backed by an external SQLite file.
  TextColumn get storageKind => text().nullable()();
  TextColumn get relativePath => text().nullable()();
  IntColumn get wordCount => integer().nullable()();
  IntColumn get questionCount => integer().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// One source word and its immutable import snapshot.
@DataClassName('SourceWordRow')
@TableIndex(name: 'source_words_pack_sort', columns: {#packId, #sortIndex})
class SourceWords extends Table {
  TextColumn get packId =>
      text().references(LearningPacks, #id, onDelete: KeyAction.cascade)();
  TextColumn get id => text()();
  IntColumn get sortIndex => integer()();
  TextColumn get headword => text()();
  TextColumn get reading => text().nullable()();
  TextColumn get partOfSpeech => text().nullable()();
  TextColumn get senseKey => text()();
  TextColumn get definitionsJson => text()();
  TextColumn get examplesJson => text().withDefault(const Constant('[]'))();
  TextColumn get formsJson => text().withDefault(const Constant('[]'))();
  TextColumn get questionsJson => text().withDefault(const Constant('[]'))();

  @override
  Set<Column<Object>> get primaryKey => {packId, id};
}

/// A word merged from every source that shares one canonical identity.
@DataClassName('CanonicalWordRow')
@TableIndex(name: 'canonical_words_filter', columns: {#languageCode, #headword})
class CanonicalWords extends Table {
  TextColumn get key => text()();
  TextColumn get languageCode => text()();
  TextColumn get headword => text()();
  TextColumn get reading => text().nullable()();
  TextColumn get partOfSpeech => text().nullable()();
  TextColumn get senseKey => text()();
  TextColumn get definitionsJson => text()();
  TextColumn get examplesJson => text().withDefault(const Constant('[]'))();
  TextColumn get formsJson => text().withDefault(const Constant('[]'))();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// Provenance link from a merged word to one imported source word.
@DataClassName('CanonicalWordSourceRow')
@TableIndex(
  name: 'canonical_word_sources_source',
  columns: {#packId, #sourceWordId},
)
class CanonicalWordSources extends Table {
  TextColumn get canonicalWordKey =>
      text().references(CanonicalWords, #key, onDelete: KeyAction.cascade)();
  TextColumn get packId => text()();
  TextColumn get sourceWordId => text()();

  @override
  Set<Column<Object>> get primaryKey => {
    canonicalWordKey,
    packId,
    sourceWordId,
  };

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {packId, sourceWordId},
  ];

  @override
  List<String> get customConstraints => [
    'FOREIGN KEY (pack_id, source_word_id) '
        'REFERENCES source_words (pack_id, id) ON DELETE CASCADE',
  ];
}

/// A question merged into a canonical word, keyed by grading signature.
@DataClassName('CanonicalQuestionRow')
@TableIndex(
  name: 'canonical_questions_word_sort',
  columns: {#canonicalWordKey, #sortIndex},
)
class CanonicalQuestions extends Table {
  TextColumn get canonicalWordKey =>
      text().references(CanonicalWords, #key, onDelete: KeyAction.cascade)();
  TextColumn get key => text()();
  IntColumn get sortIndex => integer()();
  TextColumn get type => text()();

  /// Normalized key of the word form this question grades, or null for a
  /// general meaning question.
  TextColumn get formKey => text().nullable()();
  TextColumn get stem => text()();
  TextColumn get optionsJson => text().withDefault(const Constant('[]'))();
  TextColumn get optionWordsJson => text().withDefault(const Constant('[]'))();
  TextColumn get answersJson => text()();
  TextColumn get explanation => text().nullable()();
  BoolColumn get caseSensitive =>
      boolean().withDefault(const Constant(false))();

  @override
  Set<Column<Object>> get primaryKey => {canonicalWordKey, key};
}

/// The one writable local study plan, expressed only as a word filter.
@DataClassName('LearningPlanRow')
@TableIndex(name: 'learning_plans_filter', columns: {#languageCode})
class LearningPlans extends Table {
  TextColumn get id => text()();
  TextColumn get languageCode => text()();
  IntColumn get dailyNewCount => integer().withDefault(const Constant(10))();
  IntColumn get singleton => integer().withDefault(const Constant(1))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {singleton},
  ];

  @override
  List<String> get customConstraints => ['CHECK (singleton = 1)'];
}

/// Resource materials (packs) selected by one study plan.
@DataClassName('LearningPlanMaterialRow')
@TableIndex(name: 'learning_plan_materials_pack', columns: {#packId})
class LearningPlanMaterials extends Table {
  TextColumn get planId =>
      text().references(LearningPlans, #id, onDelete: KeyAction.cascade)();
  TextColumn get packId =>
      text().references(LearningPacks, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column<Object>> get primaryKey => {planId, packId};
}

/// Rebuildable FSRS projection for one plan/canonical-word pair.
@DataClassName('LearningCardRow')
@TableIndex(name: 'learning_cards_due', columns: {#planId, #dueDate})
@TableIndex(
  name: 'learning_cards_plan_word',
  columns: {#planId, #canonicalWordKey},
)
class LearningCards extends Table {
  IntColumn get cardId => integer()();
  TextColumn get cardKey => text()();
  TextColumn get planId =>
      text().references(LearningPlans, #id, onDelete: KeyAction.cascade)();
  TextColumn get canonicalWordKey => text()();
  RealColumn get stability => real()();
  RealColumn get difficulty => real()();
  DateTimeColumn get dueDate => dateTime()();
  DateTimeColumn get lastReview => dateTime().nullable()();
  IntColumn get elapsedDays => integer().withDefault(const Constant(0))();
  IntColumn get scheduledDays => integer().withDefault(const Constant(0))();
  IntColumn get reps => integer().withDefault(const Constant(0))();
  IntColumn get lapses => integer().withDefault(const Constant(0))();
  TextColumn get state => text().withDefault(const Constant('newCard'))();
  IntColumn get learningStepIndex => integer().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {cardId};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {cardKey},
  ];
}

/// Immutable review-rating event used as the source of truth for cards.
@DataClassName('ReviewEventRow')
@TableIndex(name: 'review_events_reviewed', columns: {#reviewedAt})
class ReviewEvents extends Table {
  TextColumn get id => text()();
  TextColumn get planId =>
      text().references(LearningPlans, #id, onDelete: KeyAction.cascade)();
  TextColumn get canonicalWordKey => text()();
  TextColumn get rating => text()();
  DateTimeColumn get reviewedAt => dateTime()();
  TextColumn get algorithmVersion => text()();
  IntColumn get elapsedDays => integer()();
  IntColumn get scheduledDays => integer()();
  RealColumn get stability => real()();
  RealColumn get difficulty => real()();
  TextColumn get cardPhase => text()();
  IntColumn get learningStepIndex => integer().nullable()();
  IntColumn get reps => integer()();
  IntColumn get lapses => integer()();
  IntColumn get totalReviews => integer()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Immutable answer attempt, including incorrect answers.
@DataClassName('AttemptRow')
@TableIndex(name: 'attempts_answered', columns: {#answeredAt})
class Attempts extends Table {
  TextColumn get id => text()();
  TextColumn get planId =>
      text().references(LearningPlans, #id, onDelete: KeyAction.cascade)();
  TextColumn get canonicalWordKey => text()();
  TextColumn get canonicalQuestionKey => text()();
  DateTimeColumn get answeredAt => dateTime()();
  TextColumn get answerJson => text()();
  BoolColumn get correct => boolean()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Frozen item list for one plan and device-local study date.
@DataClassName('DailyItemRow')
@TableIndex(name: 'daily_items_plan_date', columns: {#planId, #localDate})
@TableIndex(
  name: 'daily_items_plan_word_date',
  columns: {#planId, #canonicalWordKey, #localDate},
)
class DailyItems extends Table {
  TextColumn get planId =>
      text().references(LearningPlans, #id, onDelete: KeyAction.cascade)();
  TextColumn get localDate => text()();
  TextColumn get canonicalWordKey => text()();
  TextColumn get itemType => text()();
  TextColumn get status => text().withDefault(const Constant('pending'))();
  DateTimeColumn get ratedAt => dateTime().nullable()();
  TextColumn get learningStage => text().withDefault(const Constant('card'))();
  IntColumn get learningCorrectCount =>
      integer().withDefault(const Constant(0))();
  IntColumn get learningWrongStreak =>
      integer().withDefault(const Constant(0))();
  IntColumn get learningRelearnCount =>
      integer().withDefault(const Constant(0))();
  DateTimeColumn get learningDictationPassedAt => dateTime().nullable()();
  TextColumn get reviewDictationQuestionKey => text().nullable()();
  TextColumn get reviewOtherQuestionKey => text().nullable()();
  DateTimeColumn get reviewDictationPassedAt => dateTime().nullable()();
  DateTimeColumn get reviewOtherPassedAt => dateTime().nullable()();
  IntColumn get reviewWrongCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {planId, localDate, canonicalWordKey};
}

/// A passed canonical question for a word in one day's frozen queue.
@DataClassName('QuestionProgressRow')
@TableIndex(name: 'question_progress_plan_date', columns: {#planId, #localDate})
class QuestionProgress extends Table {
  TextColumn get planId =>
      text().references(LearningPlans, #id, onDelete: KeyAction.cascade)();
  TextColumn get localDate => text()();
  TextColumn get canonicalWordKey => text()();
  TextColumn get canonicalQuestionKey => text()();
  DateTimeColumn get passedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {
    planId,
    localDate,
    canonicalWordKey,
    canonicalQuestionKey,
  };
}

class MasteredWords extends Table {
  TextColumn get canonicalWordKey => text()();
  TextColumn get languageCode => text()();
  DateTimeColumn get masteredAt => dateTime()();

  @override
  Set<Column> get primaryKey => {canonicalWordKey};
}
