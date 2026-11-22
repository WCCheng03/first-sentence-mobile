import 'backup_codec.dart';
import 'learning_models.dart';

/// One item in a word's merged local learning history.
sealed class WordHistoryEntry {
  const WordHistoryEntry();

  String get id;
  DateTime get occurredAt;
}

/// A rating event in a word's history.
final class ReviewHistoryEntry extends WordHistoryEntry {
  const ReviewHistoryEntry(this.event);

  final ReviewEvent event;

  @override
  String get id => event.id;

  @override
  DateTime get occurredAt => event.reviewedAt;
}

/// An answer attempt in a word's history.
final class AttemptHistoryEntry extends WordHistoryEntry {
  const AttemptHistoryEntry(this.attempt);

  final LearningAttempt attempt;

  @override
  String get id => attempt.id;

  @override
  DateTime get occurredAt => attempt.answeredAt;
}
