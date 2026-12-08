import 'package:dio/dio.dart';

import '../../local_ai/domain/space_id.dart';
import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/canonical_words.dart';
import '../data/sentence_practice_generator.dart';
import '../data/sentence_practice_repository.dart';
import '../data/sentence_practice_settings_store.dart';
import '../domain/sentence_practice_content_resolver.dart';
import '../domain/sentence_practice_errors.dart';
import '../domain/sentence_practice_models.dart';

/// Validates, generates and atomically creates one sentence-practice session.
class SentencePracticeStartService {
  const SentencePracticeStartService({
    required this.space,
    required this.library,
    required this.resolver,
    required this.generator,
    required this.repository,
    required this.settingsStore,
  });

  final SpaceId space;
  final LearningLibraryRepository library;
  final SentencePracticeContentResolver resolver;
  final SentencePracticeGenerator generator;
  final SentencePracticeRepository repository;
  final SentencePracticeSettingsStore settingsStore;

  Future<SentencePracticeSessionSnapshot> start({
    required SentencePracticeConfig config,
    CancelToken? cancelToken,
  }) async {
    validateSentencePracticeConfig(config);
    final languageCode = normalizeLanguageCode(config.languageCode);
    final installedLanguages = await library.availableLanguages();
    if (!installedLanguages.any(
      (code) => normalizeLanguageCode(code) == languageCode,
    )) {
      throw const SentencePracticeValidationException('目标语言未安装');
    }

    _throwIfCancelled(cancelToken);
    final source = await resolver.resolve(config);
    _throwIfCancelled(cancelToken);

    final prompts = await generator.generate(
      space: space,
      config: config,
      source: source,
      cancelToken: cancelToken,
    );
    _throwIfCancelled(cancelToken);
    if (prompts.length != config.questionCount) {
      throw const SentencePracticeGenerationException('题目生成数量不完整');
    }

    final snapshot = await repository.createSession(
      config: config,
      contentSource: source.contentSource,
      sourcePlanId: source.sourcePlanId,
      prompts: prompts,
    );

    try {
      await settingsStore.write(config.settings);
    } on Object {
      // The session has already committed. Settings persistence is optional.
    }
    if (cancelToken?.isCancelled ?? false) {
      await repository.deleteSession(snapshot.session.id);
      _throwIfCancelled(cancelToken);
    }
    return snapshot;
  }

  void _throwIfCancelled(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw const SentencePracticeGenerationException('题目生成已取消');
    }
  }
}
