import 'package:drift/drift.dart';

import '../../../core/async/watch_latest_snapshot.dart';
import '../../../core/db/app_database.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import '../domain/learning_progress_models.dart';
import 'learning_library_repository.dart';

/// Read-only monthly activity history built from the existing study tables.
class LearningActivityRepository {
  factory LearningActivityRepository(
    AppDatabase database, {
    required LearningLibraryRepository library,
    required LearningClock clock,
  }) {
    return LearningActivityRepository._(database, library, clock);
  }

  LearningActivityRepository._(this._database, this._library, this._clock);

  static const Set<String> _watchTables = <String>{
    'learning_plans',
    'learning_plan_materials',
    'learning_packs',
    'canonical_words',
    'canonical_questions',
    'canonical_word_sources',
    'source_words',
    'daily_items',
    'review_events',
  };

  final AppDatabase _database;
  final LearningLibraryRepository _library;
  final LearningClock _clock;

  /// Loads one local calendar month for [plan] without holding a stream.
  Future<LearningActivityData> loadMonth(LearningPlan plan, DateTime month) {
    return _loadMonth(plan, month);
  }

  /// Watches one local calendar month for [plan].
  Stream<LearningActivityData?> watchMonth(LearningPlan plan, DateTime month) {
    return watchLatestSnapshot(
      changes: _database.tableChanges(_watchTables),
      load: () => _loadMonth(plan, month),
    );
  }

  Future<LearningActivityData> _loadMonth(
    LearningPlan plan,
    DateTime month,
  ) async {
    final normalizedMonth = DateTime(month.year, month.month);
    final nextMonth = DateTime(month.year, month.month + 1);
    final monthStart = _clock.startOfLocalDay(_isoDate(normalizedMonth));
    final monthEnd = _clock.startOfLocalDay(_isoDate(nextMonth));
    final localDates = <String>{
      for (
        var day = 1;
        day <= DateTime(month.year, month.month + 1, 0).day;
        day++
      )
        _isoDate(DateTime(month.year, month.month, day)),
    };

    final dailyRows =
        await (_database.select(_database.dailyItems)..where(
              (row) =>
                  row.planId.equals(plan.id) & row.localDate.isIn(localDates),
            ))
            .get();
    dailyRows.sort(_compareDailyItems);

    final eventRows =
        await (_database.select(_database.reviewEvents)
              ..where(
                (row) =>
                    row.planId.equals(plan.id) &
                    row.reviewedAt.isBiggerOrEqualValue(monthStart) &
                    row.reviewedAt.isSmallerThanValue(monthEnd),
              )
              ..orderBy([
                (row) => OrderingTerm.asc(row.reviewedAt),
                (row) => OrderingTerm.asc(row.id),
              ]))
            .get();

    final itemsByDayWord = <String, DailyItemRow>{
      for (final row in dailyRows)
        _dayWordKey(row.localDate, row.canonicalWordKey): row,
    };
    final newByDay = <String, Map<String, LearningActivityWord>>{};
    final reviewedByDay = <String, Map<String, _ReviewedWordAccumulator>>{};
    final monthNewKeys = <String>{};
    var reviewEventCount = 0;

    for (final row in dailyRows) {
      if (row.itemType != DailyItemType.newItem.wire ||
          row.status != DailyItemStatus.done.wire) {
        continue;
      }
      newByDay.putIfAbsent(row.localDate, () => {})[row.canonicalWordKey] =
          LearningActivityWord(wordKey: row.canonicalWordKey, word: null);
      monthNewKeys.add(row.canonicalWordKey);
    }

    for (final row in eventRows) {
      final reviewedAt = row.reviewedAt.toUtc();
      final localDate = _clock.localDate(reviewedAt);
      if (!localDates.contains(localDate)) {
        continue;
      }
      final item = itemsByDayWord[_dayWordKey(localDate, row.canonicalWordKey)];
      final isNewCompletion =
          item?.itemType == DailyItemType.newItem.wire &&
          item?.ratedAt?.toUtc().isAtSameMomentAs(reviewedAt) == true;
      if (isNewCompletion) {
        continue;
      }
      final day = reviewedByDay.putIfAbsent(localDate, () => {});
      final current = day[row.canonicalWordKey];
      if (current == null) {
        day[row.canonicalWordKey] = _ReviewedWordAccumulator(
          firstReviewedAt: reviewedAt,
          count: 1,
        );
      } else {
        day[row.canonicalWordKey] = current.incremented();
      }
      reviewEventCount++;
    }

    final allKeys = <String>{
      ...monthNewKeys,
      for (final words in reviewedByDay.values) ...words.keys,
    };
    final words = allKeys.isEmpty
        ? const <CanonicalWord>[]
        : await _library.findCanonicalWordsByKeys(allKeys);
    final wordsByKey = <String, CanonicalWord>{
      for (final word in words) word.key: word,
    };

    final activeDates = <String>{
      ...newByDay.keys,
      ...reviewedByDay.keys,
    }.toList()..sort();
    final days = [
      for (final localDate in activeDates)
        LearningDayActivity(
          localDate: localDate,
          newWords: [
            for (final entry in (newByDay[localDate] ?? const {}).entries)
              LearningActivityWord(
                wordKey: entry.key,
                word: wordsByKey[entry.key],
              ),
          ],
          reviewedWords: [
            for (final entry
                in ((reviewedByDay[localDate] ?? const {}).entries.toList()
                  ..sort(
                    (left, right) => left.value.firstReviewedAt.compareTo(
                      right.value.firstReviewedAt,
                    ),
                  )))
              LearningActivityWord(
                wordKey: entry.key,
                word: wordsByKey[entry.key],
                reviewCount: entry.value.count,
              ),
          ],
        ),
    ];

    return LearningActivityData(
      plan: plan,
      month: normalizedMonth,
      days: days,
      activeDayCount: days.length,
      newWordCount: monthNewKeys.length,
      reviewEventCount: reviewEventCount,
    );
  }

  static int _compareDailyItems(DailyItemRow left, DailyItemRow right) {
    final date = left.localDate.compareTo(right.localDate);
    if (date != 0) return date;
    final created = left.createdAt.compareTo(right.createdAt);
    if (created != 0) return created;
    return left.canonicalWordKey.compareTo(right.canonicalWordKey);
  }

  static String _dayWordKey(String localDate, String wordKey) =>
      '$localDate\u0000$wordKey';

  static String _isoDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}

class _ReviewedWordAccumulator {
  const _ReviewedWordAccumulator({
    required this.firstReviewedAt,
    required this.count,
  });

  final DateTime firstReviewedAt;
  final int count;

  _ReviewedWordAccumulator incremented() {
    return _ReviewedWordAccumulator(
      firstReviewedAt: firstReviewedAt,
      count: count + 1,
    );
  }
}
