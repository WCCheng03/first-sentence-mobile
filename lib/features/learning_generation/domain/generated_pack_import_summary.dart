import '../../local_learning/domain/learning_models.dart';

/// How much of an imported pack the current plan can actually use.
enum GeneratedPackPlanCoverage { all, partial, none }

/// Immutable result snapshot shown on the import success screen.
class GeneratedPackImportSummary {
  const GeneratedPackImportSummary({
    required this.packId,
    required this.title,
    required this.languageCode,
    required this.wordCount,
    required this.questionCount,
    required this.matchingWordCount,
    required this.coverage,
  });

  final String packId;
  final String title;
  final String languageCode;
  final int wordCount;
  final int questionCount;
  final int matchingWordCount;
  final GeneratedPackPlanCoverage coverage;

  /// Summarizes [pack] against the study plan that was current at import
  /// time. A null plan — no plan has been created yet — always maps to
  /// [GeneratedPackPlanCoverage.none].
  ///
  /// Packs the user chose to [skip during conflict resolution were not
  /// imported, so their words and questions are excluded from the counts.
  factory GeneratedPackImportSummary.fromPack(
    LearningPack pack,
    LearningPlan? plan, {
    Set<String> skippedPackIds = const {},
  }) {
    if (skippedPackIds.contains(pack.id)) {
      return GeneratedPackImportSummary(
        packId: pack.id,
        title: pack.title,
        languageCode: pack.language.code,
        wordCount: 0,
        questionCount: 0,
        matchingWordCount: 0,
        coverage: GeneratedPackPlanCoverage.none,
      );
    }
    final wordCount = pack.words.length;
    final matchingWordCount =
        plan != null &&
            plan.languageCode == pack.language.code &&
            plan.materialIds.contains(pack.id)
        ? wordCount
        : 0;
    final GeneratedPackPlanCoverage coverage;
    if (plan == null || wordCount == 0 || matchingWordCount == 0) {
      coverage = GeneratedPackPlanCoverage.none;
    } else if (matchingWordCount == wordCount) {
      coverage = GeneratedPackPlanCoverage.all;
    } else {
      coverage = GeneratedPackPlanCoverage.partial;
    }
    return GeneratedPackImportSummary(
      packId: pack.id,
      title: pack.title,
      languageCode: pack.language.code,
      wordCount: wordCount,
      questionCount: [for (final word in pack.words) ...word.questions].length,
      matchingWordCount: matchingWordCount,
      coverage: coverage,
    );
  }

  @override
  String toString() =>
      'GeneratedPackImportSummary($packId, words=$wordCount, matching=$matchingWordCount, coverage=$coverage)';
}
