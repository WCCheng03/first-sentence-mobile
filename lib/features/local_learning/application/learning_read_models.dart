import 'package:flutter/foundation.dart';

import '../data/learning_stats_repository.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import '../domain/study_schedule.dart';

/// The inputs that determine which prepared study day the home presents.
class LearningPreparationKey {
  const LearningPreparationKey({
    required this.planId,
    required this.languageCode,
    required this.materialIds,
    required this.dailyNewCount,
    required this.localDate,
  });

  factory LearningPreparationKey.fromPlan(
    LearningPlan plan,
    LearningClock clock,
    DateTime nowUtc,
  ) {
    final materialIds = [...plan.materialIds]..sort();
    return LearningPreparationKey(
      planId: plan.id,
      languageCode: normalizeLanguageCode(plan.languageCode),
      materialIds: List<String>.unmodifiable(materialIds),
      dailyNewCount: plan.dailyNewCount,
      localDate: clock.localDate(nowUtc),
    );
  }

  final String planId;
  final String languageCode;
  final List<String> materialIds;
  final int dailyNewCount;
  final String localDate;

  @override
  bool operator ==(Object other) {
    return other is LearningPreparationKey &&
        other.planId == planId &&
        other.languageCode == languageCode &&
        listEquals(other.materialIds, materialIds) &&
        other.dailyNewCount == dailyNewCount &&
        other.localDate == localDate;
  }

  @override
  int get hashCode => Object.hash(
    planId,
    languageCode,
    materialIds.join('|'),
    dailyNewCount,
    localDate,
  );
}

/// The concrete learning snapshot consumed by the home screen.
class LearningHomeData {
  const LearningHomeData({
    required this.plan,
    required this.materials,
    required this.overview,
    required this.today,
  });

  /// The one current filter plan.
  final LearningPlan plan;

  /// Resource materials resolved from the plan's selected material IDs, in
  /// plan order. Empty when the plan needs a new material selection.
  final List<ResourceMaterialSummary> materials;

  final LearningOverview overview;
  final StudyDay today;

  int get matchingWordCount => overview.totalCount;
  bool get isComplete => today.isComplete;
  int get completedCount => today.completedCount;
  int get totalCount => today.items.length;
}
