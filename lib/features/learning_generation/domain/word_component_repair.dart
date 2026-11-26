import '../../local_learning/domain/learning_errors.dart';

/// The decomposed word component a repair context applies to.
enum WordGenerationComponent { core, questions, review, extraction }

/// Local context handed back to the generator for one targeted repair call.
///
/// Only validation issues and previously returned output are carried here.
/// The scheduler owns the repair budget and decides when to clear or replace
/// this context; generator component methods make exactly one model call.
class WordComponentRepair {
  const WordComponentRepair({
    required this.component,
    required this.invalidRawText,
    this.invalidValue,
    this.errors = const [],
    this.targetFormKeys = const {},
  });

  final WordGenerationComponent component;
  final String invalidRawText;
  final Map<String, Object?>? invalidValue;
  final List<LearningValidationError> errors;
  final Set<String> targetFormKeys;
}
