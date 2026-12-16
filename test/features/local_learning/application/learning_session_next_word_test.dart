import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final DateTime _now = DateTime.utc(2026, 12, 15, 8);

CanonicalWord _word(String headword) {
  return buildCanonicalWords([
    SourceWord(
      packId: 'pack.test',
      languageCode: 'en',
      word: LearningWord(
        id: 'word.$headword',
        headword: headword,
        senseKey: 'sense',
        forms: [LearningForm(key: 'base', text: headword)],
        reading: '/$headword/',
        partOfSpeech: 'noun',
        definitions: const ['含义'],
        questions: [
          LearningQuestion(
            id: 'question.$headword',
            wordId: 'word.$headword',
            type: LearningQuestionType.choice,
            stem: '选择 $headword 的意思。',
            options: const ['甲', '乙', '丙', '丁'],
            answers: const ['甲'],
          ),
        ],
      ),
    ),
  ]).single;
}

DailyStudyItemView _view(
  CanonicalWord word, {
  LearningWordStage stage = LearningWordStage.card,
  DailyItemStatus status = DailyItemStatus.pending,
}) {
  final item = DailyItem(
    planId: 'plan.test',
    localDate: '2026-12-15',
    wordId: word.key,
    itemType: DailyItemType.newItem,
    status: status,
    learningStage: stage,
    createdAt: _now,
  );
  final card = LearningCard(
    cardId: 1,
    cardKey: cardKeyFor('plan.test', word.key),
    planId: 'plan.test',
    wordId: word.key,
    stability: 1,
    difficulty: 4,
    due: _now.add(const Duration(days: 1)),
    lastReview: _now,
    elapsedDays: 0,
    scheduledDays: 1,
    reps: 1,
    lapses: 0,
    state: LearningCardState.learning,
    createdAt: _now,
    updatedAt: _now,
  );
  return DailyStudyItemView(item: item, word: word, card: card);
}

void main() {
  test('nextPronunciationWord picks the next pending card word', () {
    final first = _word('study');
    final second = _word('travel');
    final third = _word('library');
    final views = [_view(first), _view(second), _view(third)];

    final state = LearningSessionState(
      phase: LearningSessionPhase.showingWord,
      currentItem: views.first,
      word: first,
      today: StudyDay(
        planId: 'plan.test',
        localDate: '2026-12-15',
        newItems: views,
        reviewItems: const [],
      ),
    );

    expect(state.nextPronunciationWord?.headword, 'travel');
  });

  test('nextPronunciationWord skips done and non-card items', () {
    final first = _word('study');
    final done = _word('travel');
    final practice = _word('library');
    final pending = _word('apple');
    final current = _view(first);
    final views = [
      current,
      _view(done, status: DailyItemStatus.done),
      _view(practice, stage: LearningWordStage.practice),
      _view(pending),
    ];

    final state = LearningSessionState(
      phase: LearningSessionPhase.showingWord,
      currentItem: current,
      word: first,
      today: StudyDay(
        planId: 'plan.test',
        localDate: '2026-12-15',
        newItems: views,
        reviewItems: const [],
      ),
    );

    expect(state.nextPronunciationWord?.headword, 'apple');
  });

  test('nextPronunciationWord is null without a next card', () {
    final first = _word('study');
    final current = _view(first);
    final state = LearningSessionState(
      phase: LearningSessionPhase.showingWord,
      currentItem: current,
      word: first,
      today: StudyDay(
        planId: 'plan.test',
        localDate: '2026-12-15',
        newItems: [current],
        reviewItems: const [],
      ),
    );

    expect(state.nextPronunciationWord, isNull);
  });
}
