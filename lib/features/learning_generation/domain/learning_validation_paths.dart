import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';

final RegExp _wordIndexPattern = RegExp(r'words\[(\d+)\]');
final RegExp _questionIndexPattern = RegExp(r'questions\[(\d+)\]');

/// Zero-based word index referenced by a v3 validation error path
/// (`packs[0].words[3].questions[1]`), or null when the path has none.
int? wordIndexFromPath(String path) => _indexFromPath(path, _wordIndexPattern);

/// Zero-based question index referenced by a v3 validation error path, or
/// null when the path has none.
int? questionIndexFromPath(String path) =>
    _indexFromPath(path, _questionIndexPattern);

/// Word IDs referenced by [issues], resolved against the pack [words].
Set<String> errorWordIdsFor(
  List<LearningValidationError> issues,
  List<LearningWord> words,
) {
  final ids = <String>{};
  for (final issue in issues) {
    final index = wordIndexFromPath(issue.path);
    if (index != null && index >= 0 && index < words.length) {
      ids.add(words[index].id);
    }
  }
  return ids;
}

int? _indexFromPath(String path, RegExp pattern) {
  final match = pattern.firstMatch(path);
  if (match == null) {
    return null;
  }
  return int.parse(match.group(1)!);
}
