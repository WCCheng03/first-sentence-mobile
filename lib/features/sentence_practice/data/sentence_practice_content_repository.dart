import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/data/mastered_word_store.dart';
import '../../local_learning/data/study_repository.dart';
import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_clock.dart';
import '../../local_learning/domain/learning_models.dart';
import '../domain/sentence_practice_content_resolver.dart';

/// Reads locally available sentence-practice words without writing any data.
class DatabaseSentencePracticeCandidateReader
    implements SentencePracticeCandidateReader {
  DatabaseSentencePracticeCandidateReader(
    this._database, {
    LearningLibraryRepository? library,
    StudyRepository? study,
    MasteredWordStore? mastered,
    LearningClock? clock,
  }) : _library =
           library ??
           LearningLibraryRepository(
             _database,
             clock: clock ?? const SystemLearningClock(),
           ),
       _mastered = mastered ?? MasteredWordStore(_database),
       _studyOverride = study,
       _clock = clock ?? const SystemLearningClock();

  final AppDatabase _database;
  final LearningLibraryRepository _library;
  final MasteredWordStore _mastered;
  final StudyRepository? _studyOverride;
  final LearningClock _clock;

  late final StudyRepository _study =
      _studyOverride ??
      StudyRepository(_database, clock: _clock, library: _library);

  @override
  Future<String?> readPlanId(String languageCode) async {
    final plan = await _currentPlanForLanguage(languageCode);
    return plan?.id;
  }

  @override
  Future<List<SentencePracticeCandidateWord>> readPlanWords(
    String languageCode,
  ) async {
    final plan = await _currentPlanForLanguage(languageCode);
    if (plan == null || plan.materialIds.isEmpty) {
      return const [];
    }

    final planMaterials = _database.selectOnly(_database.learningPlanMaterials)
      ..addColumns([_database.learningPlanMaterials.packId])
      ..where(_database.learningPlanMaterials.planId.equals(plan.id));
    final planWordKeys = _database.selectOnly(_database.canonicalWordSources)
      ..addColumns([_database.canonicalWordSources.canonicalWordKey])
      ..where(_database.canonicalWordSources.packId.isInQuery(planMaterials));

    final rows =
        await (_database.select(_database.canonicalWords)
              ..where(
                (row) =>
                    row.key.isInQuery(planWordKeys) &
                    row.languageCode.equals(
                      normalizeLanguageCode(plan.languageCode),
                    ),
              )
              ..orderBy([
                (row) => OrderingTerm(expression: row.headword.lower()),
                (row) => OrderingTerm(expression: row.key),
              ]))
            .get();
    if (rows.isEmpty) {
      return const [];
    }

    final mastered = await _mastered.masteredWordKeys();
    final cards = {
      for (final card in await _study.cardsForPlan(plan.id)) card.wordId: card,
    };
    final now = _clock.nowUtc();
    final entries = <({SentencePracticeCandidateWord candidate, int index})>[];
    for (final (index, row) in rows.indexed) {
      if (mastered.contains(row.key)) continue;
      entries.add((
        candidate: _candidateFromRow(row, card: cards[row.key], now: now),
        index: index,
      ));
    }
    return _prepare(entries);
  }

  @override
  Future<List<SentencePracticeCandidateWord>> readLanguageWords(
    String languageCode,
  ) async {
    final language = normalizeLanguageCode(languageCode);
    if (language.isEmpty) {
      return const [];
    }

    final rows =
        await (_database.select(_database.canonicalWords)
              ..where((row) => row.languageCode.equals(language))
              ..orderBy([
                (row) => OrderingTerm(expression: row.headword.lower()),
                (row) => OrderingTerm(expression: row.key),
              ]))
            .get();
    if (rows.isEmpty) {
      return const [];
    }

    final mastered = await _mastered.masteredWordKeys();
    final now = _clock.nowUtc();
    final entries = <({SentencePracticeCandidateWord candidate, int index})>[];
    for (final (index, row) in rows.indexed) {
      if (mastered.contains(row.key)) continue;
      entries.add((candidate: _candidateFromRow(row, now: now), index: index));
    }
    return _prepare(entries);
  }

  Future<LearningPlan?> _currentPlanForLanguage(String languageCode) async {
    final plan = await _library.currentPlan();
    if (plan == null) {
      return null;
    }
    if (normalizeLanguageCode(plan.languageCode) !=
        normalizeLanguageCode(languageCode)) {
      return null;
    }
    return plan;
  }

  SentencePracticeCandidateWord _candidateFromRow(
    CanonicalWordRow row, {
    LearningCard? card,
    required DateTime now,
  }) {
    final hasActivity =
        card != null &&
        (card.reps > 0 || card.lastReview != null || !card.isNew);
    final isDue = hasActivity && !card.due.toUtc().isAfter(now.toUtc());
    return SentencePracticeCandidateWord(
      headword: normalizeDisplayText(row.headword),
      gloss: _firstNonEmptyDefinition(row.definitionsJson),
      hasLearningActivity: hasActivity,
      isDue: isDue,
    );
  }

  String? _firstNonEmptyDefinition(String definitionsJson) {
    final decoded = jsonDecode(definitionsJson);
    if (decoded is! List) {
      return null;
    }
    for (final value in decoded) {
      if (value is! String) continue;
      final normalized = normalizeDisplayText(value);
      if (normalized.isNotEmpty) {
        return normalized;
      }
    }
    return null;
  }

  List<SentencePracticeCandidateWord> _prepare(
    List<({SentencePracticeCandidateWord candidate, int index})> entries,
  ) {
    entries.sort((left, right) {
      final byRank = _rank(left.candidate).compareTo(_rank(right.candidate));
      return byRank != 0 ? byRank : left.index.compareTo(right.index);
    });

    final seen = <String>{};
    final result = <SentencePracticeCandidateWord>[];
    for (final entry in entries) {
      final identity = normalizeIdentityText(entry.candidate.headword);
      if (identity.isEmpty || !seen.add(identity)) continue;
      result.add(entry.candidate);
      if (result.length == sentencePracticeMaxCandidateWords) break;
    }
    return List<SentencePracticeCandidateWord>.unmodifiable(result);
  }

  int _rank(SentencePracticeCandidateWord word) {
    if (word.isDue) return 0;
    if (word.hasLearningActivity) return 1;
    return 2;
  }
}
