import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

void main() {
  group('GenerationFailure', () {
    test('exception keeps full validation details and deduplicates issues', () {
      final exception = LearningGenerationException(
        LearningGenerationFailureKind.schemaInvalid,
        issues: const [
          LearningValidationError(
            path: 'words[0].questions[0]',
            message: '缺少答案',
          ),
          LearningValidationError(
            path: 'words[0].questions[0]',
            message: '缺少答案',
          ),
        ],
      );

      expect(exception.issues, hasLength(1));
      expect(exception.issues.single.message, '缺少答案');
      expect(exception.paths, ['words[0].questions[0]']);
    });

    test('failure carries validation details', () {
      final failure = GenerationFailure.fromKind(
        LearningGenerationFailureKind.schemaInvalid,
        stage: LearningGenerationStage.repairing,
        chunkIndex: 1,
        issues: const [
          LearningValidationError(
            path: 'words[0].questions[0]',
            message: '缺少答案',
          ),
        ],
      );

      expect(failure.issues.single.path, 'words[0].questions[0]');
      expect(failure.issues.single.message, '缺少答案');
    });

    test('network certainty selects the correct failure category', () {
      final definite = GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.generating,
        requestDefinitelyNotSent: true,
      );
      final uncertain = GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.generating,
        requestDefinitelyNotSent: false,
      );

      expect(definite.category, GenerationFailureCategory.networkBeforeSend);
      expect(definite.action, GenerationFailureAction.retryNow);
      expect(definite.requestDefinitelyNotSent, isTrue);
      expect(definite.isAutoRetryEligible, isTrue);
      expect(uncertain.category, GenerationFailureCategory.networkUncertain);
      expect(uncertain.action, GenerationFailureAction.retryNow);
      expect(uncertain.requestDefinitelyNotSent, isFalse);
      expect(uncertain.isAutoRetryEligible, isFalse);
    });

    test('non-network failures are never auto retry eligible', () {
      final failure = GenerationFailure.fromKind(
        LearningGenerationFailureKind.rateLimited,
        stage: LearningGenerationStage.reviewing,
        requestDefinitelyNotSent: true,
      );

      expect(failure.category, GenerationFailureCategory.rateLimited);
      expect(failure.requestDefinitelyNotSent, isFalse);
      expect(failure.isAutoRetryEligible, isFalse);
    });

    test('every failure kind maps to a fixed category and action', () {
      final cases =
          <
            ({
              LearningGenerationFailureKind kind,
              GenerationFailureCategory category,
              GenerationFailureAction action,
            })
          >[
            (
              kind: LearningGenerationFailureKind.unsupportedFile,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.fileTooLarge,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.encryptedPdf,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.corruptPdf,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.noExtractableText,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.unsupportedEncoding,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.textTooLong,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.chooseAnotherFile,
            ),
            (
              kind: LearningGenerationFailureKind.noModel,
              category: GenerationFailureCategory.configuration,
              action: GenerationFailureAction.openSettings,
            ),
            (
              kind: LearningGenerationFailureKind.unauthorized,
              category: GenerationFailureCategory.configuration,
              action: GenerationFailureAction.changeModel,
            ),
            (
              kind: LearningGenerationFailureKind.modelNotFound,
              category: GenerationFailureCategory.configuration,
              action: GenerationFailureAction.changeModel,
            ),
            (
              kind: LearningGenerationFailureKind.rateLimited,
              category: GenerationFailureCategory.rateLimited,
              action: GenerationFailureAction.waitAndRetry,
            ),
            (
              kind: LearningGenerationFailureKind.server,
              category: GenerationFailureCategory.server,
              action: GenerationFailureAction.waitAndRetry,
            ),
            (
              kind: LearningGenerationFailureKind.invalidJson,
              category: GenerationFailureCategory.output,
              action: GenerationFailureAction.viewIssues,
            ),
            (
              kind: LearningGenerationFailureKind.schemaInvalid,
              category: GenerationFailureCategory.output,
              action: GenerationFailureAction.viewIssues,
            ),
            (
              kind: LearningGenerationFailureKind.languageConflict,
              category: GenerationFailureCategory.output,
              action: GenerationFailureAction.viewIssues,
            ),
            (
              kind: LearningGenerationFailureKind.importFailed,
              category: GenerationFailureCategory.import,
              action: GenerationFailureAction.retryNow,
            ),
            (
              kind: LearningGenerationFailureKind.cancelled,
              category: GenerationFailureCategory.cancelled,
              action: GenerationFailureAction.none,
            ),
            (
              kind: LearningGenerationFailureKind.unknown,
              category: GenerationFailureCategory.unknown,
              action: GenerationFailureAction.retryNow,
            ),
          ];

      for (final item in cases) {
        final failure = GenerationFailure.fromKind(
          item.kind,
          stage: LearningGenerationStage.validating,
          chunkIndex: 2,
        );

        expect(
          failure.category,
          item.category,
          reason: '${item.kind.name} category',
        );
        expect(failure.action, item.action, reason: '${item.kind.name} action');
        expect(failure.stage, LearningGenerationStage.validating);
        expect(failure.chunkIndex, 2);
        expect(failure.isAutoRetryEligible, isFalse);
      }
    });

    test('safe copy comes from the fixed generation error mapper', () {
      final failure = GenerationFailure.fromKind(
        LearningGenerationFailureKind.invalidJson,
        stage: LearningGenerationStage.repairing,
      );

      expect(
        failure.safeMessage,
        learningGenerationSafeMessage(
          LearningGenerationFailureKind.invalidJson,
        ),
      );
    });

    test('uncertain network failure warns about duplicate-charge risk', () {
      final failure = GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.generating,
        requestDefinitelyNotSent: false,
      );

      expect(failure.category, GenerationFailureCategory.networkUncertain);
      expect(failure.action, GenerationFailureAction.retryNow);
      expect(failure.isAutoRetryEligible, isFalse);
      expect(failure.safeMessage, contains('模型服务可能已收到请求'));
      expect(failure.safeMessage, contains('额外费用'));
      expect(
        failure.safeMessage,
        isNot(
          learningGenerationSafeMessage(LearningGenerationFailureKind.network),
        ),
      );
    });
  });
}
