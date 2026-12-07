import '../../local_learning/domain/canonical_words.dart';
import 'sentence_practice_models.dart';

/// Maximum number of concrete words sent to one generation request.
const int sentencePracticeMaxCandidateWords = 24;

/// One concrete word the generator may use as a target expression.
class SentencePracticeCandidateWord {
  const SentencePracticeCandidateWord({
    required this.headword,
    this.gloss,
    this.hasLearningActivity = false,
    this.isDue = false,
  });

  final String headword;

  /// First non-empty definition from the local catalog, when available.
  final String? gloss;

  final bool hasLearningActivity;
  final bool isDue;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeCandidateWord &&
          other.headword == headword &&
          other.gloss == gloss &&
          other.hasLearningActivity == hasLearningActivity &&
          other.isDue == isDue;

  @override
  int get hashCode => Object.hash(headword, gloss, hasLearningActivity, isDue);
}

/// Resolved content mode and the bounded target-word sample for one request.
class SentencePracticeSourceSelection {
  SentencePracticeSourceSelection({
    required this.contentSource,
    List<SentencePracticeCandidateWord> targetWords = const [],
    this.sourcePlanId,
  }) : targetWords = List<SentencePracticeCandidateWord>.unmodifiable(
         targetWords,
       );

  final SentencePracticeContentSource contentSource;
  final List<SentencePracticeCandidateWord> targetWords;

  /// Present only when [contentSource] is [SentencePracticeContentSource.currentPlan].
  final String? sourcePlanId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SentencePracticeSourceSelection &&
          other.contentSource == contentSource &&
          other.sourcePlanId == sourcePlanId &&
          _sameWords(other.targetWords, targetWords);

  @override
  int get hashCode =>
      Object.hash(contentSource, sourcePlanId, Object.hashAll(targetWords));
}

/// Reads the two allowed local word pools for the requested language.
abstract class SentencePracticeCandidateReader {
  /// Plan provenance for [readPlanWords]. Null when there is no matching plan.
  Future<String?> readPlanId(String languageCode) async => null;

  /// Unmastered words from the current plan when its language matches.
  Future<List<SentencePracticeCandidateWord>> readPlanWords(
    String languageCode,
  );

  /// Unmastered words from the local library in [languageCode].
  Future<List<SentencePracticeCandidateWord>> readLanguageWords(
    String languageCode,
  );
}

/// Applies the fixed topic -> plan -> library -> AI fallback source order.
class SentencePracticeContentResolver {
  SentencePracticeContentResolver(this._reader);

  final SentencePracticeCandidateReader _reader;

  Future<SentencePracticeSourceSelection> resolve(
    SentencePracticeConfig config,
  ) async {
    if (config.topic.trim().isNotEmpty) {
      return SentencePracticeSourceSelection(
        contentSource: SentencePracticeContentSource.topic,
      );
    }

    try {
      final planWords = _prepare(_reader.readPlanWords(config.languageCode));
      final resolvedPlanWords = await planWords;
      if (resolvedPlanWords.isNotEmpty) {
        return SentencePracticeSourceSelection(
          contentSource: SentencePracticeContentSource.currentPlan,
          targetWords: resolvedPlanWords,
          sourcePlanId: await _reader.readPlanId(config.languageCode),
        );
      }

      final languageWords = await _prepare(
        _reader.readLanguageWords(config.languageCode),
      );
      if (languageWords.isNotEmpty) {
        return SentencePracticeSourceSelection(
          contentSource: SentencePracticeContentSource.languageLibrary,
          targetWords: languageWords,
        );
      }
    } catch (_) {
      // Local content is an optimization. A damaged or unavailable database
      // must not prevent AI generation.
    }

    return SentencePracticeSourceSelection(
      contentSource: SentencePracticeContentSource.aiFallback,
    );
  }

  Future<List<SentencePracticeCandidateWord>> _prepare(
    Future<List<SentencePracticeCandidateWord>> pending,
  ) async {
    final words = await pending;
    final indexed = <({int index, SentencePracticeCandidateWord word})>[];
    for (var index = 0; index < words.length; index++) {
      final word = words[index];
      if (normalizeIdentityText(word.headword).isEmpty) continue;
      indexed.add((index: index, word: word));
    }
    indexed.sort((left, right) {
      final byRank = _rank(left.word).compareTo(_rank(right.word));
      return byRank != 0 ? byRank : left.index.compareTo(right.index);
    });

    final seen = <String>{};
    final result = <SentencePracticeCandidateWord>[];
    for (final entry in indexed) {
      final identity = normalizeIdentityText(entry.word.headword);
      if (!seen.add(identity)) continue;
      result.add(entry.word);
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

bool _sameWords(
  List<SentencePracticeCandidateWord> left,
  List<SentencePracticeCandidateWord> right,
) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
