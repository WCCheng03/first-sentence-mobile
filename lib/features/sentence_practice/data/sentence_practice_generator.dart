import 'package:dio/dio.dart';

import '../../local_ai/domain/space_id.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../domain/sentence_practice_content_resolver.dart';
import '../domain/sentence_practice_decoder.dart';
import '../domain/sentence_practice_errors.dart';
import '../domain/sentence_practice_models.dart';
import '../domain/sentence_practice_prompts.dart';

const String _schemaName = 'sentence_practice_questions';
const SentencePracticeQuestionDecoder _decoder =
    SentencePracticeQuestionDecoder();

/// The complete generated set could not be produced or validated.
class SentencePracticeGenerationException implements Exception {
  const SentencePracticeGenerationException([this.message = '题目生成失败，请重试']);

  final String message;

  @override
  String toString() => 'SentencePracticeGenerationException: $message';
}

/// Generates complete sentence-practice sets and one-question replacements.
///
/// The service is in-memory only: it never writes sessions, items or attempts.
class SentencePracticeGenerator {
  const SentencePracticeGenerator({required this.llm});

  final StructuredLlmClient llm;

  Future<List<SentencePracticeQuestionPrompt>> generate({
    required SpaceId space,
    required SentencePracticeConfig config,
    required SentencePracticeSourceSelection source,
    List<SentencePracticeQuestionPrompt> recentPrompts = const [],
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    final validated = _validateConfig(config);
    final plan = questionTypePlan(
      validated.exerciseMode,
      validated.questionCount,
    );
    return _request(
      space: space,
      config: validated,
      source: source,
      plan: plan,
      recentPrompts: recentPrompts,
      cancelToken: cancelToken,
      onCall: onCall,
      modeCache: modeCache,
    );
  }

  Future<SentencePracticeQuestionPrompt> replaceOne({
    required SpaceId space,
    required SentencePracticeConfig config,
    required SentencePracticeSourceSelection source,
    required SentencePracticeQuestionType requestedType,
    List<SentencePracticeQuestionPrompt> recentPrompts = const [],
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    final validated = _validateConfig(config);
    if (_isChineseLanguage(validated.languageCode) &&
        requestedType == SentencePracticeQuestionType.translation) {
      throw const SentencePracticeGenerationException();
    }
    final plan = switch (requestedType) {
      SentencePracticeQuestionType.sentence => const SentencePracticeTypePlan(
        sentenceCount: 1,
        translationCount: 0,
      ),
      SentencePracticeQuestionType.translation =>
        const SentencePracticeTypePlan(sentenceCount: 0, translationCount: 1),
    };
    final replacementConfig = validated.copyWith(
      exerciseMode: requestedType == SentencePracticeQuestionType.sentence
          ? SentencePracticeExerciseMode.sentence
          : SentencePracticeExerciseMode.translation,
      questionCount: 1,
    );
    final prompts = await _request(
      space: space,
      config: replacementConfig,
      source: source,
      plan: plan,
      recentPrompts: recentPrompts,
      cancelToken: cancelToken,
      onCall: onCall,
      modeCache: modeCache,
    );
    if (prompts.length != 1 || prompts.single.type != requestedType) {
      throw const SentencePracticeGenerationException();
    }
    return prompts.single;
  }

  Future<List<SentencePracticeQuestionPrompt>> _request({
    required SpaceId space,
    required SentencePracticeConfig config,
    required SentencePracticeSourceSelection source,
    required SentencePracticeTypePlan plan,
    required List<SentencePracticeQuestionPrompt> recentPrompts,
    required CancelToken? cancelToken,
    required StructuredLlmCallObserver? onCall,
    required StructuredOutputModeCache? modeCache,
  }) async {
    final relevant = recentPrompts
        .where(
          (prompt) => switch (prompt.type) {
            SentencePracticeQuestionType.sentence => plan.sentenceCount > 0,
            SentencePracticeQuestionType.translation =>
              plan.translationCount > 0,
          },
        )
        .toList(growable: false);
    final seen = relevant.map(_scenarioKey).toSet();
    for (var attempt = 0; attempt < 2; attempt++) {
      _throwIfCancelled(cancelToken);
      final messages = buildSentencePracticeMessages(
        config: config,
        source: source,
        plan: plan,
        recentPrompts: relevant.take(30).toList(growable: false),
        retryAfterDuplicate: attempt > 0,
      );
      final result = await llm.completeStructured(
        space: space,
        messages: messages,
        schema: LlmJsonSchema(
          name: _schemaName,
          schema: sentencePracticeQuestionsSchema(),
          strict: true,
        ),
        cancelToken: cancelToken,
        onCall: onCall,
        modeCache: modeCache,
      );
      _throwIfCancelled(cancelToken);

      try {
        final prompts = _decoder.decode(
          result.value ?? result.rawText,
          config: config,
          source: source,
          expectedPlan: plan,
        );
        _throwIfCancelled(cancelToken);
        if (!prompts.any((prompt) => seen.contains(_scenarioKey(prompt)))) {
          return prompts;
        }
      } on SentencePracticeGenerationException {
        rethrow;
      } on FormatException {
        throw const SentencePracticeGenerationException();
      }
    }
    throw const SentencePracticeGenerationException('生成了重复题目，请重试');
  }

  SentencePracticeConfig _validateConfig(SentencePracticeConfig config) {
    try {
      validateSentencePracticeConfig(config);
      return config;
    } on SentencePracticeValidationException {
      throw const SentencePracticeGenerationException();
    }
  }

  void _throwIfCancelled(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw const SentencePracticeGenerationException('题目生成已取消');
    }
  }
}

String _scenarioKey(SentencePracticeQuestionPrompt prompt) {
  final text = prompt.type == SentencePracticeQuestionType.sentence
      ? prompt.situation!
      : prompt.sourceText!;
  final normalized = text.toLowerCase().replaceAll(
    RegExp(r'[\p{P}\s]+', unicode: true),
    '',
  );
  return '${prompt.type.wireValue}:$normalized';
}

bool _isChineseLanguage(String languageCode) {
  final normalized = languageCode.trim().toLowerCase().replaceAll('_', '-');
  return normalized == 'zh' || normalized.startsWith('zh-');
}
