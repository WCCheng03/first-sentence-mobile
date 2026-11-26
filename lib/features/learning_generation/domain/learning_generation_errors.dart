import '../../local_learning/domain/learning_errors.dart';

/// User-safe failure categories for learning-material generation and import.
enum LearningGenerationFailureKind {
  unsupportedFile,
  fileTooLarge,
  encryptedPdf,
  corruptPdf,
  noExtractableText,
  unsupportedEncoding,
  textTooLong,
  noModel,
  network,
  unauthorized,
  modelNotFound,
  rateLimited,
  server,
  invalidJson,
  schemaInvalid,
  languageConflict,
  importFailed,
  cancelled,
  taskStartFailed,
  insufficientGeneratedWords,
  unknown,
}

/// Fixed user-facing copy for [kind]. No source text or provider body is used.
String learningGenerationSafeMessage(LearningGenerationFailureKind kind) {
  return switch (kind) {
    LearningGenerationFailureKind.unsupportedFile =>
      '仅支持 PDF、TXT 和 Markdown 文件',
    LearningGenerationFailureKind.fileTooLarge => '文件超过 25 MiB，请选择更小的文件',
    LearningGenerationFailureKind.encryptedPdf => 'PDF 已加密，无法读取',
    LearningGenerationFailureKind.corruptPdf => 'PDF 文件损坏，无法读取',
    LearningGenerationFailureKind.noExtractableText =>
      '未检测到足够可提取文字，扫描件或图片型 PDF 暂不支持',
    LearningGenerationFailureKind.unsupportedEncoding => '请使用 UTF-8 编码后重试',
    LearningGenerationFailureKind.textTooLong => '提取文本超过限制，请选择更小的文件',
    LearningGenerationFailureKind.noModel => '尚未配置可用的文本模型，请前往 AI 服务设置',
    LearningGenerationFailureKind.network => '网络连接失败，请检查网络后重试',
    LearningGenerationFailureKind.unauthorized => '认证失败，请检查 API Key 是否有效',
    LearningGenerationFailureKind.modelNotFound => '模型或端点不存在，请检查模型配置',
    LearningGenerationFailureKind.rateLimited => '请求被限流，请稍后再试',
    LearningGenerationFailureKind.server => '服务端异常，请稍后再试',
    LearningGenerationFailureKind.invalidJson => '模型返回内容不是有效 JSON，请稍后重试',
    LearningGenerationFailureKind.schemaInvalid => '模型返回内容不符合学习资料格式，请稍后重试',
    LearningGenerationFailureKind.languageConflict => '学习资料包含多种学习语言，无法生成',
    LearningGenerationFailureKind.importFailed => '学习资料导入失败，请稍后重试',
    LearningGenerationFailureKind.cancelled => '已取消',
    LearningGenerationFailureKind.taskStartFailed => '任务启动失败，请重试',
    LearningGenerationFailureKind.insufficientGeneratedWords =>
      '生成词数不足一半，任务已暂停；请重试或选择其他资料',
    LearningGenerationFailureKind.unknown => '发生未知错误，请稍后重试',
  };
}

/// Upper bound on diagnostic details retained in one failure or snapshot.
const int maxLearningGenerationIssueDetails = 50;

/// Deduplicates and bounds locally generated validation details.
///
/// Detail messages and paths come from the local validator, never from a
/// provider response body.
List<LearningValidationError> normalizeLearningGenerationIssues(
  Iterable<LearningValidationError> issues,
) {
  final normalized = <LearningValidationError>[];
  final seen = <String>{};
  for (final issue in issues) {
    final key = '${issue.path}\u0000${issue.message}';
    if (seen.add(key)) {
      normalized.add(issue);
      if (normalized.length == maxLearningGenerationIssueDetails) {
        break;
      }
    }
  }
  return List<LearningValidationError>.unmodifiable(normalized);
}

/// Provider-independent learning-generation failure with safe display copy.
class LearningGenerationException implements Exception {
  LearningGenerationException(
    this.kind, {
    List<String> paths = const [],
    List<LearningValidationError> issues = const [],
    this.requestDefinitelyNotSent = false,
  }) : issues = normalizeLearningGenerationIssues(
         issues.isEmpty
             ? paths.map(
                 (path) => LearningValidationError(
                   path: path,
                   message: learningGenerationSafeMessage(kind),
                 ),
               )
             : issues,
       ),
       paths = List<String>.unmodifiable(
         normalizeLearningGenerationIssues(
           issues.isEmpty
               ? paths.map(
                   (path) => LearningValidationError(
                     path: path,
                     message: learningGenerationSafeMessage(kind),
                   ),
                 )
               : issues,
         ).map((issue) => issue.path),
       );

  final LearningGenerationFailureKind kind;

  /// True only when the request is known to have never reached the provider.
  final bool requestDefinitelyNotSent;

  /// Locally generated validation details for schema/import failures.
  final List<LearningValidationError> issues;

  /// Compatibility view of [issues] for existing callers.
  final List<String> paths;

  String get safeMessage => learningGenerationSafeMessage(kind);

  @override
  String toString() =>
      'LearningGenerationException(${kind.name}): $safeMessage';
}
