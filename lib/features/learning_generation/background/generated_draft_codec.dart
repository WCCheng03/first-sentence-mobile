import 'dart:convert';

import '../../local_learning/domain/content_codec.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';

/// The latest editable file plus the last file that passed strict v3 import
/// validation.
class StoredGeneratedDraft {
  StoredGeneratedDraft({
    required this.taskId,
    required this.latestFile,
    required this.lastValidFile,
    required List<LearningValidationError> validationIssues,
    required this.updatedAt,
    required this.expiresAt,
  }) : validationIssues = List.unmodifiable(validationIssues);

  final String taskId;
  final LearningContentFile latestFile;
  final LearningContentFile lastValidFile;
  final List<LearningValidationError> validationIssues;
  final DateTime updatedAt;
  final DateTime expiresAt;

  StoredGeneratedDraft copyWith({
    String? taskId,
    LearningContentFile? latestFile,
    LearningContentFile? lastValidFile,
    List<LearningValidationError>? validationIssues,
    DateTime? updatedAt,
    DateTime? expiresAt,
  }) {
    return StoredGeneratedDraft(
      taskId: taskId ?? this.taskId,
      latestFile: latestFile ?? this.latestFile,
      lastValidFile: lastValidFile ?? this.lastValidFile,
      validationIssues: validationIssues ?? this.validationIssues,
      updatedAt: updatedAt ?? this.updatedAt,
      expiresAt: expiresAt ?? this.expiresAt,
    );
  }
}

/// JSON boundary for the encrypted generated-draft file.
class GeneratedDraftJsonCodec {
  const GeneratedDraftJsonCodec();

  Map<String, Object?> encode(StoredGeneratedDraft draft) => {
    'v': 1,
    'taskId': draft.taskId,
    'latestFile': encodeLearningContentWorkingDraft(draft.latestFile),
    'lastValidFile': encodeLearningContentWorkingDraft(draft.lastValidFile),
    'validationIssues': [
      for (final issue in draft.validationIssues)
        {'path': issue.path, 'message': issue.message},
    ],
    'updatedAt': draft.updatedAt.toUtc().toIso8601String(),
    'expiresAt': draft.expiresAt.toUtc().toIso8601String(),
  };

  StoredGeneratedDraft decode(Map<String, Object?> json) {
    if (json['v'] != 1) {
      throw const FormatException('Unsupported generated draft version.');
    }
    final taskId = json['taskId'];
    final latestFile = json['latestFile'];
    final lastValidFile = json['lastValidFile'];
    final rawIssues = json['validationIssues'];
    final updatedAt = json['updatedAt'];
    final expiresAt = json['expiresAt'];
    if (taskId is! String ||
        latestFile is! String ||
        lastValidFile is! String ||
        rawIssues is! List ||
        updatedAt is! String ||
        expiresAt is! String) {
      throw const FormatException('Invalid generated draft payload.');
    }

    final issues = <LearningValidationError>[];
    for (final rawIssue in rawIssues) {
      if (rawIssue is! Map) {
        throw const FormatException('Invalid generated draft issue.');
      }
      final path = rawIssue['path'];
      final message = rawIssue['message'];
      if (path is! String || message is! String) {
        throw const FormatException('Invalid generated draft issue.');
      }
      issues.add(LearningValidationError(path: path, message: message));
    }

    return StoredGeneratedDraft(
      taskId: taskId,
      latestFile: decodeLearningContentWorkingDraft(latestFile),
      lastValidFile: decodeLearningContentWorkingDraft(lastValidFile),
      validationIssues: issues,
      updatedAt: DateTime.parse(updatedAt),
      expiresAt: DateTime.parse(expiresAt),
    );
  }

  Map<String, Object?> decodeJson(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const FormatException('Invalid generated draft root.');
    }
    return decoded.cast<String, Object?>();
  }
}
