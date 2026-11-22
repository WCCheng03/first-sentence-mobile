import 'learning_language_errors.dart';

/// One path-specific content validation error.
class LearningValidationError {
  const LearningValidationError({required this.path, required this.message});

  final String path;
  final String message;

  @override
  String toString() => '$path: $message';
}

/// Learner-facing copy for a local learning failure.
///
/// Technical exception text stays in diagnostics. This mapper deliberately
/// exposes neither class names nor file-system or database details.
String learningErrorCopy(
  Object error, {
  String fallback = '本地学习数据读取失败，请稍后重试。',
}) {
  if (error is LearningFormatException) {
    return '学习资料格式不完整或无法读取，请检查文件后重试。';
  }
  if (error is FormatException) {
    return '学习资料格式无效，请检查文件后重试。';
  }
  if (error is LearningLanguageException) {
    return switch (error.kind) {
      LearningLanguageErrorKind.duplicate => '该语言已存在。',
      LearningLanguageErrorKind.planInUse => '当前学习计划正在使用该语言，请先调整计划。',
      LearningLanguageErrorKind.wordsExist => '该语言下仍有 ${error.wordCount} 个单词。',
      LearningLanguageErrorKind.builtinContent => '内置示例资料不能删除。',
    };
  }
  return fallback;
}

/// Raised when a learning content file fails strict whole-file validation.
class LearningFormatException implements Exception {
  const LearningFormatException(this.errors);

  final List<LearningValidationError> errors;

  @override
  String toString() {
    final details = errors.map((error) => error.toString()).join('\n');
    return 'LearningFormatException:\n$details';
  }
}
