import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_models.dart';
import '../background/learning_generation_task_models.dart';
import 'learning_generation_preflight.dart';

enum GeneratedSourceCandidateType { importedPack, activeTask, readyDraft }

class GeneratedSourceCandidate {
  const GeneratedSourceCandidate({
    required this.type,
    required this.title,
    this.packId,
    this.taskId,
    this.createdAt,
  });

  final GeneratedSourceCandidateType type;
  final String? packId;
  final String? taskId;
  final String title;
  final DateTime? createdAt;
}

/// Finds an existing result for the same `sha256 + target language` identity.
class GenerationSourceMatcher {
  const GenerationSourceMatcher({required this.library});

  final LearningLibraryRepository library;

  Future<GeneratedSourceCandidate?> find({
    required LearningGenerationPreflightResult preflight,
    required LearningLanguage language,
    required LearningGenerationTaskSnapshot? activeTask,
  }) async {
    final sha256 = _normalizeSha256(preflight.source.sha256);
    final languageCode = normalizeLanguageCode(language.code);
    if (sha256.isEmpty || languageCode.isEmpty) {
      return null;
    }

    final records = await library.findGeneratedSourcesByFingerprint(
      sha256: sha256,
      languageCode: languageCode,
    );
    if (records.isNotEmpty) {
      final record = records.first;
      return GeneratedSourceCandidate(
        type: GeneratedSourceCandidateType.importedPack,
        packId: record.packId,
        title: record.title,
        createdAt: record.createdAt,
      );
    }

    final task = activeTask;
    if (task == null ||
        _normalizeSha256(task.source?.sha256 ?? '') != sha256 ||
        normalizeLanguageCode(task.language?.code ?? '') != languageCode) {
      return null;
    }

    final type = switch (task.phase) {
      LearningGenerationTaskPhase.cancelled ||
      LearningGenerationTaskPhase.failed ||
      LearningGenerationTaskPhase.imported => null,
      LearningGenerationTaskPhase.ready =>
        GeneratedSourceCandidateType.readyDraft,
      _ => GeneratedSourceCandidateType.activeTask,
    };
    if (type == null) {
      return null;
    }

    final title =
        _nonEmpty(task.sourceFileName) ??
        _nonEmpty(task.source?.fileName) ??
        'AI 生成资料';
    return GeneratedSourceCandidate(
      type: type,
      taskId: task.taskId,
      title: title,
      createdAt: task.createdAt,
    );
  }

  static String _normalizeSha256(String value) => value.trim().toLowerCase();

  static String? _nonEmpty(String? value) {
    final normalized = value?.trim() ?? '';
    return normalized.isEmpty ? null : normalized;
  }
}
