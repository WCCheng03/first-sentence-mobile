import '../../local_learning/domain/learning_errors.dart';

/// Human-readable location labels for known learning-pack path segments.
const Map<String, String> _segmentLabels = {
  'packs': '资料包',
  'words': '单词',
  'questions': '题目',
  'answers': '答案',
  'options': '选项',
  'stem': '题干',
  'forms': '词形',
  'definitions': '释义',
  'examples': '例句',
  'senseKey': '义项标识',
  'headword': '词条',
  'language': '语言',
  'source': '来源',
  'title': '标题',
  'description': '描述',
  'type': '题型',
  'explanation': '解析',
  'caseSensitive': '大小写敏感',
  'formKey': '词形标识',
  'reading': '读音',
  'partOfSpeech': '词性',
  'nativeName': '本地名称',
  'code': '代码',
  'name': '名称',
  'text': '文本',
  'label': '标签',
  'key': '标识',
};

final RegExp _pathTokenPattern = RegExp(
  r'([A-Za-z][A-Za-z0-9]*)(?:\[(\d+)\])?',
);

/// Converts a validator path into a compact Chinese location.
///
/// Known segments are translated. Unknown segments and the original indexes
/// remain visible so a copied diagnostic still points at the exact field.
String readableLearningIssueLocation(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty || trimmed == r'$') {
    return '整份学习资料';
  }

  final labels = <String>[];
  for (final match in _pathTokenPattern.allMatches(trimmed)) {
    final segment = match.group(1)!;
    final indexText = match.group(2);
    final label = _segmentLabels[segment] ?? segment;
    if (indexText == null) {
      labels.add(label);
      continue;
    }
    final index = int.parse(indexText);
    switch (segment) {
      case 'words':
        labels.add('第 ${index + 1} 个单词');
      case 'questions':
        labels.add('第 ${index + 1} 道题');
      case 'options':
        labels.add('第 ${index + 1} 个选项');
      case 'forms':
        labels.add('第 ${index + 1} 个词形');
      case 'definitions':
        labels.add('第 ${index + 1} 条释义');
      case 'examples':
        labels.add('第 ${index + 1} 条例句');
      case 'packs':
        // A generated chunk always has exactly one pack; its index adds no
        // diagnostic value and would bury the useful word location.
        if (index > 0) {
          labels.add('第 ${index + 1} 个资料包');
        }
      default:
        labels.add('$label ${index + 1}');
    }
  }
  return labels.isEmpty ? trimmed : labels.join(' · ');
}

/// Stable copyable summary of the attempts already spent on one chunk.
String learningIssueAttemptLabel({
  required int generationAttempts,
  required int reviewAttempts,
  required int repairAttempts,
}) {
  return '已尝试：生成 $generationAttempts 次 · '
      '审校 $reviewAttempts 次 · 修复 $repairAttempts 次';
}

/// Plain-text diagnostic copied from either issue sheet.
///
/// Only fixed safe messages, local validation paths, and local validation
/// messages are included.
String learningIssueDetailsText({
  required String safeMessage,
  required List<LearningValidationError> issues,
  String? context,
}) {
  final lines = <String>[safeMessage];
  final trimmedContext = context?.trim();
  if (trimmedContext != null && trimmedContext.isNotEmpty) {
    lines.add(trimmedContext);
  }
  for (var index = 0; index < issues.length; index++) {
    final issue = issues[index];
    lines
      ..add('')
      ..add('问题 ${index + 1}')
      ..add('可读位置：${readableLearningIssueLocation(issue.path)}')
      ..add('具体原因：${issue.message}')
      ..add('技术路径：${issue.path}');
  }
  return lines.join('\n');
}
