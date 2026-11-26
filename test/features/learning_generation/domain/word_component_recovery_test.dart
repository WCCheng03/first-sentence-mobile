import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_recovery.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

void main() {
  test('allowFreshRetry false stops after failed targeted repair', () async {
    final attemptKinds = <WordComponentAttemptKind>[];

    final recovery = await recoverWordComponent<int>(
      initialRepair: const WordComponentRepair(
        component: WordGenerationComponent.core,
        invalidRawText: 'bad output',
      ),
      resumeCount: 0,
      maxResumeRepairAttempts: 0,
      component: WordGenerationComponent.core,
      repairTargetKeys: const {},
      persistRepair: (repair, resumeCount) async {},
      allowFreshRetry: false,
      call: (repair, kind) async {
        attemptKinds.add(kind);
        return WordComponentCallResult<int>(
          failure: LearningGenerationException(
            LearningGenerationFailureKind.schemaInvalid,
          ),
          result: const StructuredLlmResult(value: null, rawText: 'bad output'),
        );
      },
    );

    expect(recovery.value, isNull);
    expect(attemptKinds, [WordComponentAttemptKind.repair]);
  });
}
