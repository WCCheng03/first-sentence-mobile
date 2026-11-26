import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_core_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_ai/data/pinned_structured_llm_client.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

import '../../../support/learning_generation_fakes.dart';

void main() {
  group('LearningMaterialGenerator', () {
    test('generation contract omits domain', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
      ]);

      await generator(llm).generate(chunk: generationTestChunk);

      final systemText = llm.messages[0].map((m) => m.content).join('\n');
      expect(systemText, isNot(contains('领域')));
      expect(systemText, isNot(contains('domain')));
      final wordSchema =
          (((llm.lastSchema!.schema['properties']!
                      as Map<String, Object?>)['words']!
                  as Map<String, Object?>)['items']!
              as Map<String, Object?>);
      final properties = wordSchema['properties']! as Map<String, Object?>;
      expect(properties, isNot(contains('domain')));
      expect(properties, contains('baseForm'));
      expect(properties, isNot(contains('forms')));
    });
    test('generator calls generation then automatic review', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
      ]);
      final result = await generator(llm).generate(chunk: generationTestChunk);

      expect(llm.calls, 2);
      expect(llm.spaces, everyElement(SpaceId.guest()));
      expect(result.initial.title, '旅行英语');
      expect(result.reviewed.title, '旅行英语');
      expect(result.reviewed.description, '经原文核对后的英语学习包');
      expect(llm.schemas.every((schema) => schema.strict), isTrue);
      expect(
        llm.schemas.last.schema['required'],
        containsAll(<String>['title', 'description', 'language', 'words']),
      );
    });

    test('generator reports generating and reviewing stages', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
      ]);
      final stages = <LearningGenerationStage>[];

      await generator(llm)
          .generate(chunk: generationTestChunk, onStage: stages.add);

      expect(stages, [
        LearningGenerationStage.generating,
        LearningGenerationStage.reviewing,
      ]);
    });

    test('invalid initial JSON is repaired once', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: null, rawText: '{"broken":'),
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
      ]);
      final stages = <LearningGenerationStage>[];

      final result = await generator(llm)
          .generate(chunk: generationTestChunk, onStage: stages.add);

      expect(result.reviewed.words, isNotEmpty);
      expect(llm.calls, 3);
      expect(llm.lastStage, LearningGenerationStage.repairing);
      expect(stages, [
        LearningGenerationStage.generating,
        LearningGenerationStage.repairing,
        LearningGenerationStage.reviewing,
      ]);
      final repairText = llm.messages[1]
          .map((message) => message.content)
          .join('\n');
      expect(repairText, contains('{"broken":'));
      expect(repairText, contains('not valid JSON'));
      expect(repairText, contains('She commutes by train.'));
      expect(repairText, isNot(contains('<allowed_domains>')));
      expect(repairText, isNot(contains('旅行出行')));
    });

    test('repair failure fails closed with invalidJson', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: null, rawText: '{"broken":'),
        StructuredLlmResult(value: null, rawText: '{"still":'),
      ]);

      await expectLater(
        generator(llm).generate(chunk: generationTestChunk),
        throwsA(
          isA<LearningGenerationException>()
              .having(
                (error) => error.kind,
                'kind',
                LearningGenerationFailureKind.invalidJson,
              )
              .having(
                (error) => error.safeMessage,
                'safeMessage',
                isNot(contains('broken')),
              )
              .having((error) => error.issues, 'issues', isNotEmpty),
        ),
      );
      expect(llm.calls, 2);
    });

    test('schema-invalid output fails closed after one repair', () async {
      final invalid = <String, Object?>{
        'title': '旅行英语',
        'description': '缺少语言和词条',
      };
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: invalid, rawText: '{}'),
        StructuredLlmResult(value: invalid, rawText: '{}'),
      ]);

      await expectLater(
        generator(llm).generate(chunk: generationTestChunk),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.schemaInvalid,
          ),
        ),
      );
      expect(llm.calls, 2);
      final repairText = llm.messages[1]
          .map((message) => message.content)
          .join('\n');
      expect(repairText, contains('language'));
      expect(repairText, contains('words'));
    });

    test('invalid review is repaired once', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: null, rawText: '{"broken":'),
        StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
      ]);
      final stages = <LearningGenerationStage>[];

      final result = await generator(llm)
          .generate(chunk: generationTestChunk, onStage: stages.add);

      expect(result.reviewed.description, '经原文核对后的英语学习包');
      expect(llm.calls, 3);
      expect(llm.lastStage, LearningGenerationStage.repairing);
      expect(stages, [
        LearningGenerationStage.generating,
        LearningGenerationStage.reviewing,
        LearningGenerationStage.repairing,
      ]);
    });

    test('review repair failure fails closed', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: null, rawText: '{"broken":'),
        StructuredLlmResult(value: null, rawText: '{"still":'),
      ]);

      await expectLater(
        generator(llm).generate(chunk: generationTestChunk),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.invalidJson,
          ),
        ),
      );
      expect(llm.calls, 3);
    });

    test(
      'cancellation after successful review response maps to cancelled',
      () async {
        final token = CancelToken();
        final llm = ScriptedStructuredLlmClient(
          [
            StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
            StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
          ],
          onCall: (call) {
            if (call == 2) {
              token.cancel();
            }
          },
        );

        await expectLater(
          generator(llm)
              .generate(chunk: generationTestChunk, cancelToken: token),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.cancelled,
            ),
          ),
        );
        expect(llm.calls, 2);
      },
    );

    test('cancelled request maps to cancelled', () async {
      final token = CancelToken();
      token.cancel();
      const throwingLlm = ThrowingStructuredLlmClient(
        LlmException(LlmFailureKind.server),
      );

      await expectLater(
        generator(throwingLlm)
            .generate(chunk: generationTestChunk, cancelToken: token),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.cancelled,
          ),
        ),
      );
    });

    test('maps provider failures to safe generation failures', () async {
      const llm = ThrowingStructuredLlmClient(
        LlmException(LlmFailureKind.unauthorized),
      );

      await expectLater(
        generator(llm).generate(chunk: generationTestChunk),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.unauthorized,
          ),
        ),
      );
    });

    test('reviewWord returns exactly one decoded word', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
      ]);
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;

      final reviewed = await generator(llm)
          .reviewWord(chunk: generationTestChunk, word: word);

      expect(reviewed.headword, 'commute');
      expect(llm.calls, 1);
      expect(llm.lastStage, LearningGenerationStage.reviewing);
      final prompt = llm.lastMessages
          .map((message) => message.content)
          .join('\n');
      expect(prompt, contains('She commutes by train.'));
      expect(prompt, isNot(contains('reservation')));
    });

    test(
      'reviewWord cancellation after successful response maps to cancelled',
      () async {
        final token = CancelToken();
        final llm = ScriptedStructuredLlmClient(
          [StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}')],
          onCall: (call) {
            if (call == 1) {
              token.cancel();
            }
          },
        );
        final word = const ChunkDraftDecoder()
            .decode(oneWordChunkMap())
            .words
            .single;

        await expectLater(
          generator(llm).reviewWord(
            chunk: generationTestChunk,
            word: word,
            cancelToken: token,
          ),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.cancelled,
            ),
          ),
        );
        expect(llm.calls, 1);
      },
    );

    test('reviewWord repairs a response with zero words once', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(
          value: validChunkMap(words: const []),
          rawText: '{}',
        ),
        StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
      ]);
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;

      final reviewed = await generator(llm)
          .reviewWord(chunk: generationTestChunk, word: word);

      expect(reviewed.headword, 'commute');
      expect(llm.calls, 2);
      expect(llm.lastStage, LearningGenerationStage.repairing);
      final repairText = llm.lastMessages
          .map((message) => message.content)
          .join('\n');
      expect(repairText, contains('恰好一个词'));
      expect(repairText, contains('<current_word>'));
      expect(repairText, contains('She commutes by train.'));
    });

    test('reviewWord repairs a response with multiple words once', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
      ]);
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;

      final reviewed = await generator(llm)
          .reviewWord(chunk: generationTestChunk, word: word);

      expect(reviewed.headword, 'commute');
      expect(llm.calls, 2);
      expect(llm.lastStage, LearningGenerationStage.repairing);
      final repairText = llm.lastMessages
          .map((message) => message.content)
          .join('\n');
      expect(repairText, contains('恰好一个词'));
    });

    test('reviewWord cancellation after successful repair response maps to cancelled', () async {
      final token = CancelToken();
      final llm = ScriptedStructuredLlmClient(
        [
          StructuredLlmResult(
            value: validChunkMap(words: const []),
            rawText: '{}',
          ),
          StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
        ],
        onCall: (call) {
          if (call == 2) {
            token.cancel();
          }
        },
      );
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;

      await expectLater(
        generator(llm).reviewWord(
          chunk: generationTestChunk,
          word: word,
          cancelToken: token,
        ),
        throwsA(
          isA<LearningGenerationException>().having(
            (error) => error.kind,
            'kind',
            LearningGenerationFailureKind.cancelled,
          ),
        ),
      );
      expect(llm.calls, 2);
    });

    test(
      'reviewWord fails closed when its repaired response is not one word',
      () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
          StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        ]);
        final word = const ChunkDraftDecoder()
            .decode(oneWordChunkMap())
            .words
            .single;

        await expectLater(
          generator(llm).reviewWord(chunk: generationTestChunk, word: word),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.schemaInvalid,
            ),
          ),
        );
        expect(llm.calls, 2);
      },
    );

    test('reviewWord forwards stage and call observation', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
      ]);
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;
      final stages = <LearningGenerationStage>[];
      final calls = <StructuredLlmCallKind>[];

      await generator(llm).reviewWord(
        chunk: generationTestChunk,
        word: word,
        onStage: stages.add,
        onCall: calls.add,
      );

      expect(stages, [LearningGenerationStage.reviewing]);
      expect(calls, [StructuredLlmCallKind.primary]);
    });

    test(
      'reviewDraft resumes from the initial draft without generating',
      () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
        ]);
        final initial = const ChunkDraftDecoder().decode(validChunkMap());
        final stages = <LearningGenerationStage>[];

        final result = await generator(llm).reviewDraft(
          chunk: generationTestChunk,
          initial: initial,
          onStage: stages.add,
        );

        expect(llm.calls, 1);
        expect(llm.schemas.single.name, 'learning_chunk_review');
        expect(result.initial, same(initial));
        expect(result.reviewed.description, '经原文核对后的英语学习包');
        expect(stages, [LearningGenerationStage.reviewing]);
      },
    );

    test(
      'reviewDraft repairs an invalid review without regenerating',
      () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: null, rawText: '{"broken":"review"}'),
          StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
        ]);
        final initial = const ChunkDraftDecoder().decode(validChunkMap());
        final stages = <LearningGenerationStage>[];

        final result = await generator(llm).reviewDraft(
          chunk: generationTestChunk,
          initial: initial,
          onStage: stages.add,
        );

        expect(llm.calls, 2);
        expect(llm.schemas.map((schema) => schema.name), [
          'learning_chunk_review',
          'learning_chunk_review_repair',
        ]);
        expect(result.initial, same(initial));
        expect(result.reviewed.description, '经原文核对后的英语学习包');
        expect(stages, [
          LearningGenerationStage.reviewing,
          LearningGenerationStage.repairing,
        ]);
      },
    );

    test(
      'reviewDraft exposes repair checkpoint before attempting repair',
      () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: null, rawText: '{"broken":"review"}'),
          StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
        ]);
        final initial = const ChunkDraftDecoder().decode(validChunkMap());
        final repairs = <ChunkRepairCheckpoint>[];

        await generator(llm).reviewDraft(
          chunk: generationTestChunk,
          initial: initial,
          onRepairCheckpoint: repairs.add,
        );

        expect(repairs, hasLength(1));
        expect(repairs.single.target, ChunkRepairTarget.review);
        expect(repairs.single.invalidRawText, contains('broken'));
        expect(repairs.single.errors, isNotEmpty);
      },
    );

    test('repairDraft reconstructs a failed review repair without generating or reviewing', () async {
      final llm = ScriptedStructuredLlmClient([
        StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
      ]);
      const repair = ChunkRepairCheckpoint(
        target: ChunkRepairTarget.review,
        invalidRawText: '{"broken":"review"}',
        errors: [
          LearningValidationError(
            path: 'words[0].definitions',
            message: '必须提供至少一个释义 (definitions)',
          ),
        ],
      );
      final stages = <LearningGenerationStage>[];

      final result = await generator(llm).repairDraft(
        chunk: generationTestChunk,
        repair: repair,
        onStage: stages.add,
      );

      expect(llm.calls, 1);
      expect(llm.schemas.single.name, 'learning_chunk_review_repair');
      expect(result.description, '经原文核对后的英语学习包');
      expect(stages, [LearningGenerationStage.repairing]);
      final prompt = llm.lastMessages
          .map((message) => message.content)
          .join('\n');
      expect(prompt, contains('{"broken":"review"}'));
      expect(prompt, contains('words[0].definitions'));
      expect(prompt, isNot(contains('旅行出行')));
      expect(prompt, contains('She commutes by train.'));
    });

    test(
      'call observers can aggregate categories outside the generator',
      () async {
        var counts = const GenerationCallCounts();
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
          StructuredLlmResult(value: reviewedChunkMap(), rawText: '{}'),
        ]);
        final instance = generator(llm);

        final initial = await instance.generateDraft(
          chunk: generationTestChunk,
          onCall: (kind) {
            counts = counts.increment(
              kind == StructuredLlmCallKind.primary
                  ? GenerationCallCategory.generation
                  : GenerationCallCategory.compatibilityFallback,
            );
          },
        );
        await instance.reviewDraft(
          chunk: generationTestChunk,
          initial: initial,
          onCall: (kind) {
            counts = counts.increment(
              kind == StructuredLlmCallKind.primary
                  ? GenerationCallCategory.review
                  : GenerationCallCategory.compatibilityFallback,
            );
          },
        );

        expect(counts.countFor(GenerationCallCategory.generation), 1);
        expect(counts.countFor(GenerationCallCategory.review), 1);
        expect(
          counts.countFor(GenerationCallCategory.compatibilityFallback),
          0,
        );
        expect(counts.total, 2);
      },
    );

    test(
      'provider network certainty propagates into generation failures',
      () async {
        for (final definitelyNotSent in [true, false]) {
          final llm = ThrowingStructuredLlmClient(
            LlmException(
              LlmFailureKind.network,
              requestDefinitelyNotSent: definitelyNotSent,
            ),
          );

          await expectLater(
            generator(llm).generate(chunk: generationTestChunk),
            throwsA(
              isA<LearningGenerationException>()
                  .having(
                    (error) => error.kind,
                    'kind',
                    LearningGenerationFailureKind.network,
                  )
                  .having(
                    (error) => error.requestDefinitelyNotSent,
                    'requestDefinitelyNotSent',
                    definitelyNotSent,
                  ),
            ),
          );
        }
      },
    );

    group('extractWords', () {
      test(
        'decodes a valid extraction without firing a stage callback',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: extractionMap(), rawText: '{}'),
          ]);
          final stages = <LearningGenerationStage>[];

          final result = await generator(llm)
              .extractWords(chunk: generationTestChunk, onStage: stages.add);

          expect(result.title, '旅行选词');
          expect(result.description, '从旅行资料提取的学习词表');
          expect(result.language.code, 'en');
          expect(result.words.map((word) => word.headword), [
            'commute',
            'reservation',
          ]);
          expect(llm.calls, 1);
          expect(llm.spaces.single, SpaceId.guest());
          expect(llm.schemas.single.name, 'learning_word_extraction');
          expect(llm.schemas.single.strict, isTrue);
          final properties = wordSchemaProperties(llm.schemas.single);
          expect(properties, contains('headword'));
          expect(properties, contains('senseHint'));
          expect(properties, contains('formHint'));
          expect(properties, isNot(contains('definitions')));
          // Task 5 wired the `extracting` stage enum value; extraction
          // reports it as its first (and only) stage here.
          expect(stages, [LearningGenerationStage.extracting]);
          final prompt = llm.lastMessages
              .map((message) => message.content)
              .join('\n');
          expect(prompt, contains('She commutes by train.'));
          expect(prompt, contains('<generated_headwords>'));
        },
      );

      test('an empty word list is valid without repair', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(
            value: extractionMap(wordCount: 0),
            rawText: '{}',
          ),
        ]);

        final result = await generator(llm)
            .extractWords(chunk: generationTestChunk);

        expect(result.words, isEmpty);
        expect(llm.calls, 1);
        expect(llm.schemas.single.name, 'learning_word_extraction');
      });

      test(
        'invalid output is repaired once through the extraction chain',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: null, rawText: '{"broken":'),
            StructuredLlmResult(value: extractionMap(), rawText: '{}'),
          ]);
          final repairs = <ChunkRepairCheckpoint>[];

          final result = await generator(llm).extractWords(
            chunk: generationTestChunk,
            onRepairCheckpoint: repairs.add,
          );

          expect(result.words.map((word) => word.headword), [
            'commute',
            'reservation',
          ]);
          expect(llm.calls, 2);
          expect(llm.schemas[1].name, 'learning_word_extraction_repair');
          final repairProperties = wordSchemaProperties(llm.schemas[1]);
          expect(repairProperties, contains('senseHint'));
          expect(repairProperties, isNot(contains('questions')));
          final repairText = llm.messages[1]
              .map((message) => message.content)
              .join('\n');
          expect(repairText, contains('{"broken":'));
          expect(repairText, contains('修复选词 JSON'));
          expect(repairText, contains('<validation_errors>'));
          expect(repairText, contains('<invalid_output>'));
          expect(repairText, contains('She commutes by train.'));
          // The extraction repair prompt stays standalone without the v3 template.
          expect(repairText, isNot(contains('JSON 格式模板')));
          expect(repairs, hasLength(1));
          expect(repairs.single.target, ChunkRepairTarget.extraction);
          expect(repairs.single.invalidRawText, contains('broken'));
          expect(repairs.single.errors, isNotEmpty);
        },
      );

      test(
        'over-cap extraction triggers repair instead of truncation',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(
              value: extractionMap(wordCount: 21),
              rawText: '{}',
            ),
            StructuredLlmResult(
              value: extractionMap(wordCount: 3),
              rawText: '{}',
            ),
          ]);
          final repairs = <ChunkRepairCheckpoint>[];

          final result = await generator(llm).extractWords(
            chunk: generationTestChunk,
            onRepairCheckpoint: repairs.add,
          );

          expect(result.words, hasLength(3));
          expect(llm.calls, 2);
          expect(llm.schemas[1].name, 'learning_word_extraction_repair');
          final repairText = llm.messages[1]
              .map((message) => message.content)
              .join('\n');
          expect(repairText, contains('Must contain at most 20 words.'));
          expect(repairs.single.target, ChunkRepairTarget.extraction);
          expect(
            repairs.single.errors.map((error) => error.message),
            contains('Must contain at most 20 words.'),
          );
        },
      );

      test('extraction repair that stays invalid JSON fails closed', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: null, rawText: '{"broken":'),
          StructuredLlmResult(value: null, rawText: '{"still":'),
        ]);

        await expectLater(
          generator(llm).extractWords(chunk: generationTestChunk),
          throwsA(
            isA<LearningGenerationException>()
                .having(
                  (error) => error.kind,
                  'kind',
                  LearningGenerationFailureKind.invalidJson,
                )
                .having((error) => error.issues, 'issues', isNotEmpty),
          ),
        );
        expect(llm.calls, 2);
      });

      test('extraction repair that stays over the cap fails closed', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(
            value: extractionMap(wordCount: 21),
            rawText: '{}',
          ),
          StructuredLlmResult(
            value: extractionMap(wordCount: 21),
            rawText: '{}',
          ),
        ]);

        await expectLater(
          generator(llm).extractWords(chunk: generationTestChunk),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.schemaInvalid,
            ),
          ),
        );
        expect(llm.calls, 2);
      });

      test('cancelled request maps to cancelled', () async {
        final token = CancelToken();
        token.cancel();
        const throwingLlm = ThrowingStructuredLlmClient(
          LlmException(LlmFailureKind.server),
        );

        await expectLater(
          generator(throwingLlm)
              .extractWords(chunk: generationTestChunk, cancelToken: token),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.cancelled,
            ),
          ),
        );
      });

      test(
        'cancellation after the extraction response maps to cancelled',
        () async {
          final token = CancelToken();
          final llm = ScriptedStructuredLlmClient(
            [StructuredLlmResult(value: extractionMap(), rawText: '{}')],
            onCall: (call) {
              if (call == 1) {
                token.cancel();
              }
            },
          );

          await expectLater(
            generator(llm)
                .extractWords(chunk: generationTestChunk, cancelToken: token),
            throwsA(
              isA<LearningGenerationException>().having(
                (error) => error.kind,
                'kind',
                LearningGenerationFailureKind.cancelled,
              ),
            ),
          );
          expect(llm.calls, 1);
        },
      );
    });

    group('generateWordDraft', () {
      test('returns the single decoded word for a valid v3 output', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
        ]);
        final stages = <LearningGenerationStage>[];
        final calls = <StructuredLlmCallKind>[];

        final result = await generator(llm).generateWordDraft(
          chunk: generationTestChunk,
          word: const ExtractedWord(headword: 'commute', senseHint: '通勤义项'),
          onStage: stages.add,
          onCall: calls.add,
        );

        expect(result.headword, 'commute');
        expect(llm.calls, 1);
        expect(llm.schemas.single.name, 'learning_word_generation');
        expect(llm.schemas.single.strict, isTrue);
        // The per-word provider contract is the v3 chunk-draft schema.
        final properties = wordSchemaProperties(llm.schemas.single);
        expect(properties, contains('definitions'));
        expect(properties, contains('baseForm'));
        expect(properties, contains('questions'));
        final prompt = llm.lastMessages
            .map((message) => message.content)
            .join('\n');
        expect(prompt, contains('She commutes by train.'));
        expect(prompt, contains('<target_word>'));
        expect(prompt, contains('"headword": "commute"'));
        expect(prompt, contains('"senseHint": "通勤义项"'));
        expect(stages, [LearningGenerationStage.generating]);
        expect(calls, [StructuredLlmCallKind.primary]);
      });

      test('multi-word output triggers one generation repair', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(
            value: validChunkMap(),
            rawText: '{"words":"commute+reservation"}',
          ),
          StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
        ]);
        final repairs = <ChunkRepairCheckpoint>[];

        final result = await generator(llm).generateWordDraft(
          chunk: generationTestChunk,
          word: const ExtractedWord(headword: 'commute'),
          onRepairCheckpoint: repairs.add,
        );

        expect(result.headword, 'commute');
        expect(llm.calls, 2);
        expect(llm.schemas[1].name, 'learning_chunk_repair');
        final repairText = llm.messages[1]
            .map((message) => message.content)
            .join('\n');
        expect(repairText, contains('{"words":"commute+reservation"}'));
        expect(repairText, contains('恰好一个词条'));
        expect(repairText, contains('Must contain exactly one word'));
        expect(repairText, contains('She commutes by train.'));
        expect(repairs, hasLength(1));
        expect(repairs.single.target, ChunkRepairTarget.generation);
        expect(repairs.single.requireSingleWord, isTrue);
        expect(repairs.single.errors, isNotEmpty);
      });

      test('repair that still returns multiple words fails closed', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
          StructuredLlmResult(value: validChunkMap(), rawText: '{}'),
        ]);

        await expectLater(
          generator(llm).generateWordDraft(
            chunk: generationTestChunk,
            word: const ExtractedWord(headword: 'commute'),
          ),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.schemaInvalid,
            ),
          ),
        );
        expect(llm.calls, 2);
      });

      test('cancelled request maps to cancelled', () async {
        final token = CancelToken();
        token.cancel();
        const throwingLlm = ThrowingStructuredLlmClient(
          LlmException(LlmFailureKind.server),
        );

        await expectLater(
          generator(throwingLlm).generateWordDraft(
            chunk: generationTestChunk,
            word: const ExtractedWord(headword: 'commute'),
            cancelToken: token,
          ),
          throwsA(
            isA<LearningGenerationException>().having(
              (error) => error.kind,
              'kind',
              LearningGenerationFailureKind.cancelled,
            ),
          ),
        );
      });

      test(
        'cancellation after the generation response maps to cancelled',
        () async {
          final token = CancelToken();
          final llm = ScriptedStructuredLlmClient(
            [StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}')],
            onCall: (call) {
              if (call == 1) {
                token.cancel();
              }
            },
          );

          await expectLater(
            generator(llm).generateWordDraft(
              chunk: generationTestChunk,
              word: const ExtractedWord(headword: 'commute'),
              cancelToken: token,
            ),
            throwsA(
              isA<LearningGenerationException>().having(
                (error) => error.kind,
                'kind',
                LearningGenerationFailureKind.cancelled,
              ),
            ),
          );
          expect(llm.calls, 1);
        },
      );
    });

    group('component calls', () {
      test(
        'generateWordCore uses the core schema and decodes one core object',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: wordCoreMap(), rawText: '{}'),
          ]);

          final core = await generator(llm).generateWordCore(
            chunk: chunk,
            word: const ExtractedWord(headword: 'commute', senseHint: '通勤义项'),
          );

          expect(core.headword, 'commute');
          expect(llm.lastSchema?.name, 'learning_word_core');
          expect(llm.lastMessages.first.content, isNot(contains('"words"')));
          expect(llm.calls, 1);
        },
      );

      test('core repair sends only local issues and invalid output', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: wordCoreMap(), rawText: '{}'),
        ]);
        const repair = WordComponentRepair(
          component: WordGenerationComponent.core,
          invalidRawText: '{"headword":"commute"}',
          errors: [
            LearningValidationError(
              path: 'definitions',
              message: 'Is required.',
            ),
          ],
        );

        final core = await generator(llm).generateWordCore(
          chunk: chunk,
          word: const ExtractedWord(headword: 'commute'),
          repair: repair,
        );

        expect(core.headword, 'commute');
        expect(llm.calls, 1);
        final prompt = llm.lastMessages.last.content;
        expect(prompt, contains('<validation_errors>'));
        expect(prompt, contains('definitions'));
        expect(prompt, contains('{"headword":"commute"}'));
      });

      test(
        'generateQuestions uses the question schema and core form keys',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: questionBatchMap(), rawText: '{}'),
          ]);

          final result = await generator(llm).generateQuestions(
            chunk: chunk,
            core: wordCore(),
            targetFormKeys: const {},
            existingQuestions: const [],
          );

          expect(result.questions.single.formKey, 'past');
          expect(result.rejected, isEmpty);
          expect(llm.lastSchema?.name, 'learning_word_questions');
          expect(llm.calls, 1);
          expect(llm.lastMessages.last.content, contains('<word_core>'));
          expect(
            llm.lastMessages.last.content,
            isNot(contains('<missing_form_keys>')),
          );
        },
      );

      test('question repair sends only the missing form keys', () async {
        final llm = ScriptedStructuredLlmClient([
          StructuredLlmResult(value: questionBatchMap(), rawText: '{}'),
        ]);

        final result = await generator(llm).generateQuestions(
          chunk: chunk,
          core: wordCore(),
          targetFormKeys: {'past'},
          existingQuestions: const [],
          repair: const WordComponentRepair(
            component: WordGenerationComponent.questions,
            invalidRawText: '{"questions":[]}',
            errors: [
              LearningValidationError(
                path: 'questions',
                message: 'Missing target form.',
              ),
            ],
            targetFormKeys: {'past'},
          ),
        );

        expect(result.questions, isNotEmpty);
        expect(llm.lastMessages.last.content, contains('past'));
        expect(llm.lastSchema?.name, 'learning_word_questions');
        expect(llm.calls, 1);
        final prompt = llm.lastMessages.last.content;
        expect(prompt, contains('<validation_errors>'));
        expect(prompt, contains('<invalid_output>'));
      });

      test(
        'question gap limits an initial batch to the missing forms',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: questionBatchMap(), rawText: '{}'),
          ]);

          await generator(llm).generateQuestions(
            chunk: chunk,
            core: wordCore(),
            targetFormKeys: {'past'},
            existingQuestions: const [],
          );

          expect(
            llm.lastMessages.last.content,
            contains('<missing_form_keys>'),
          );
          expect(llm.lastMessages.last.content, contains('past'));
          expect(llm.calls, 1);
        },
      );

      test(
        'reviewAssembledWord returns findings without replacing the word',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: reviewMap(), rawText: '{}'),
          ]);
          final assembledWord = const ChunkDraftDecoder()
              .decode(oneWordChunkMap())
              .words
              .single;

          final review = await generator(llm)
              .reviewAssembledWord(chunk: chunk, word: assembledWord);

          expect(review.verdict, WordReviewVerdict.ok);
          expect(review.findings, isEmpty);
          expect(llm.lastSchema?.name, 'learning_word_review');
          expect(llm.calls, 1);
        },
      );

      test(
        'component invalid JSON maps to invalidJson with local issues',
        () async {
          final llm = ScriptedStructuredLlmClient([
            const StructuredLlmResult(value: null, rawText: '{"broken":'),
          ]);

          await expectLater(
            generator(llm).generateWordCore(
              chunk: chunk,
              word: const ExtractedWord(headword: 'commute'),
            ),
            throwsA(
              isA<LearningGenerationException>()
                  .having(
                    (error) => error.kind,
                    'kind',
                    LearningGenerationFailureKind.invalidJson,
                  )
                  .having((error) => error.issues, 'issues', isNotEmpty)
                  .having(
                    (error) => error.safeMessage,
                    'safeMessage',
                    isNot(contains('broken')),
                  )
                  .having(
                    (error) =>
                        error.issues.map((issue) => issue.message).join(),
                    'issue messages',
                    isNot(contains('broken')),
                  ),
            ),
          );
          expect(llm.calls, 1);
        },
      );

      test(
        'component schema failure maps to schemaInvalid with local issues',
        () async {
          final llm = ScriptedStructuredLlmClient([
            const StructuredLlmResult(
              value: {'unexpected': <Object?>[]},
              rawText: '{}',
            ),
          ]);

          await expectLater(
            generator(llm).generateQuestions(
              chunk: chunk,
              core: wordCore(),
              targetFormKeys: const {},
              existingQuestions: const [],
            ),
            throwsA(
              isA<LearningGenerationException>()
                  .having(
                    (error) => error.kind,
                    'kind',
                    LearningGenerationFailureKind.schemaInvalid,
                  )
                  .having((error) => error.issues, 'issues', isNotEmpty)
                  .having(
                    (error) =>
                        error.issues.map((issue) => issue.message).join(),
                    'issue messages',
                    isNot(contains('unexpected')),
                  ),
            ),
          );
          expect(llm.calls, 1);
        },
      );

      test(
        'review invalid JSON maps to invalidJson without raw output',
        () async {
          final llm = ScriptedStructuredLlmClient([
            const StructuredLlmResult(value: null, rawText: '{"broken":'),
          ]);
          final word = const ChunkDraftDecoder()
              .decode(oneWordChunkMap())
              .words
              .single;

          await expectLater(
            generator(llm).reviewAssembledWord(chunk: chunk, word: word),
            throwsA(
              isA<LearningGenerationException>()
                  .having(
                    (error) => error.kind,
                    'kind',
                    LearningGenerationFailureKind.invalidJson,
                  )
                  .having((error) => error.issues, 'issues', isNotEmpty)
                  .having(
                    (error) => error.toString(),
                    'string form',
                    isNot(contains('broken')),
                  ),
            ),
          );
          expect(llm.calls, 1);
        },
      );

      test('component calls map cancellation before the request', () async {
        final token = CancelToken();
        token.cancel('test');
        final instance = generator(
          const ThrowingStructuredLlmClient(
            LlmException(LlmFailureKind.server),
          ),
        );
        final core = wordCore();
        final word = const ChunkDraftDecoder()
            .decode(oneWordChunkMap())
            .words
            .single;
        final cancellation = isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.cancelled,
        );

        await expectLater(
          instance.generateWordCore(
            chunk: chunk,
            word: const ExtractedWord(headword: 'commute'),
            cancelToken: token,
          ),
          throwsA(cancellation),
        );
        await expectLater(
          instance.generateQuestions(
            chunk: chunk,
            core: core,
            targetFormKeys: const {},
            existingQuestions: const [],
            cancelToken: token,
          ),
          throwsA(cancellation),
        );
        await expectLater(
          instance.reviewAssembledWord(
            chunk: chunk,
            word: word,
            cancelToken: token,
          ),
          throwsA(cancellation),
        );
      });

      test('component calls map provider failures consistently', () async {
        final instance = generator(
          const ThrowingStructuredLlmClient(
            LlmException(LlmFailureKind.unauthorized),
          ),
        );
        final core = wordCore();
        final word = const ChunkDraftDecoder()
            .decode(oneWordChunkMap())
            .words
            .single;
        final unauthorized = isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.unauthorized,
        );

        await expectLater(
          instance.generateWordCore(
            chunk: chunk,
            word: const ExtractedWord(headword: 'commute'),
          ),
          throwsA(unauthorized),
        );
        await expectLater(
          instance.generateQuestions(
            chunk: chunk,
            core: core,
            targetFormKeys: const {},
            existingQuestions: const [],
          ),
          throwsA(unauthorized),
        );
        await expectLater(
          instance.reviewAssembledWord(chunk: chunk, word: word),
          throwsA(unauthorized),
        );
      });

      test(
        'cancellation after a component response maps to cancelled',
        () async {
          final token = CancelToken();
          final llm = ScriptedStructuredLlmClient(
            [StructuredLlmResult(value: wordCoreMap(), rawText: '{}')],
            onCall: (call) {
              if (call == 1) {
                token.cancel();
              }
            },
          );

          await expectLater(
            generator(llm).generateWordCore(
              chunk: chunk,
              word: const ExtractedWord(headword: 'commute'),
              cancelToken: token,
            ),
            throwsA(
              isA<LearningGenerationException>().having(
                (error) => error.kind,
                'kind',
                LearningGenerationFailureKind.cancelled,
              ),
            ),
          );
          expect(llm.calls, 1);
        },
      );

      test('outputModes exposes the task-scoped mode cache', () {
        final cache = StructuredOutputModeCache();
        cache.remember('learning_word_core', StructuredOutputMode.toolCall);

        final instance = generator(
          ScriptedStructuredLlmClient(const []),
          outputModes: cache,
        );

        expect(instance.outputModes, same(cache));
        expect(
          instance.outputModes.modeFor('learning_word_core'),
          StructuredOutputMode.toolCall,
        );
      });

      test(
        'component calls pass the task cache to cache-aware clients',
        () async {
          final cache = StructuredOutputModeCache();
          cache.remember('learning_word_core', StructuredOutputMode.toolCall);
          final llm = ModeCacheCapturingClient(
            StructuredLlmResult(value: wordCoreMap(), rawText: '{}'),
          );

          await generator(llm, outputModes: cache).generateWordCore(
            chunk: chunk,
            word: const ExtractedWord(headword: 'commute'),
          );

          expect(llm.modeCaches, hasLength(1));
          expect(llm.modeCaches.single, same(cache));
          expect(llm.schemas.single.name, 'learning_word_core');
        },
      );

      test(
        'component calls pass the task cache through StructuredLlmClient',
        () async {
          final cache = StructuredOutputModeCache();
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: wordCoreMap(), rawText: '{}'),
          ]);

          await generator(llm, outputModes: cache).generateWordCore(
            chunk: chunk,
            word: const ExtractedWord(headword: 'commute'),
          );

          expect(llm.modeCaches.single, same(cache));
        },
      );

      test(
        'component API dispatches through ComponentChunkGenerator',
        () async {
          final llm = ScriptedStructuredLlmClient([
            StructuredLlmResult(value: wordCoreMap(), rawText: '{}'),
            StructuredLlmResult(value: questionBatchMap(), rawText: '{}'),
            StructuredLlmResult(value: reviewMap(), rawText: '{}'),
          ]);
          final cache = StructuredOutputModeCache();
          cache.remember('learning_word_core', StructuredOutputMode.toolCall);
          final ComponentChunkGenerator componentGenerator = generator(
            llm,
            outputModes: cache,
          );
          final core = wordCore();
          final assembledWord = const ChunkDraftDecoder()
              .decode(oneWordChunkMap())
              .words
              .single;

          final generatedCore = await componentGenerator.generateWordCore(
            chunk: chunk,
            word: const ExtractedWord(headword: 'commute'),
          );
          final questions = await componentGenerator.generateQuestions(
            chunk: chunk,
            core: core,
            targetFormKeys: const {},
            existingQuestions: const [],
          );
          final review = await componentGenerator.reviewAssembledWord(
            chunk: chunk,
            word: assembledWord,
          );

          expect(componentGenerator.outputModes, same(cache));
          expect(generatedCore.headword, 'commute');
          expect(questions.questions.single.formKey, 'past');
          expect(review.verdict, WordReviewVerdict.ok);
          expect(llm.schemas.map((schema) => schema.name), [
            'learning_word_core',
            'learning_word_questions',
            'learning_word_review',
          ]);
          expect(llm.calls, 3);
        },
      );
    });
  });
}

LearningMaterialGenerator generator(
  StructuredLlmClient llm, {
  StructuredOutputModeCache? outputModes,
}) {
  return LearningMaterialGenerator(
    llm: llm,
    space: SpaceId.guest(),
    prompts: const LearningMaterialPrompts(),
    decoder: const ChunkDraftDecoder(),
    outputModes: outputModes,
  );
}

Map<String, Object?> extractionMap({int wordCount = 2}) {
  return <String, Object?>{
    'title': '旅行选词',
    'description': '从旅行资料提取的学习词表',
    'language': const {'code': 'en', 'name': '英语', 'nativeName': 'English'},
    'words': List.generate(wordCount, (index) {
      return <String, Object?>{
        'headword': index == 0
            ? 'commute'
            : index == 1
            ? 'reservation'
            : 'word$index',
        'senseHint': null,
        'formHint': null,
      };
    }),
  };
}

Map<String, Object?> wordSchemaProperties(LlmJsonSchema schema) {
  final words =
      (schema.schema['properties']! as Map<String, Object?>)['words']!
          as Map<String, Object?>;
  return (words['items']! as Map<String, Object?>)['properties']!
      as Map<String, Object?>;
}

Map<String, Object?> wordCoreMap() {
  return <String, Object?>{
    'headword': 'commute',
    'reading': '/kəˈmjuːt/',
    'partOfSpeech': 'noun',
    'definitions': <Object?>['通勤；往返于工作地点'],
    'examples': <Object?>[
      <String, Object?>{
        'text': 'She commutes by train.',
        'translation': '她坐火车通勤。',
      },
    ],
    'senseKey': 'commute',
    'baseForm': <String, Object?>{'text': 'commute', 'label': '原形'},
    'alternateForms': <Object?>[
      <String, Object?>{'key': 'past', 'text': 'commuted', 'label': '过去式'},
    ],
  };
}

WordCoreDraft wordCore() => const WordCoreDecoder().decode(wordCoreMap());

Map<String, Object?> questionBatchMap() {
  return <String, Object?>{
    'questions': <Object?>[
      <String, Object?>{
        'type': 'fill_blank',
        'stem': 'She ___ by train yesterday.',
        'options': null,
        'answers': <Object?>['commuted'],
        'explanation': null,
        'caseSensitive': false,
        'formKey': 'past',
      },
    ],
  };
}

Map<String, Object?> reviewMap() {
  return <String, Object?>{'verdict': 'ok', 'findings': <Object?>[]};
}

/// Cache-aware concrete client double used to observe mode-cache forwarding.
class ModeCacheCapturingClient extends PinnedStructuredLlmClient {
  ModeCacheCapturingClient(this.result)
    : super(
        profile: LlmProfile(
          id: 'mode-cache-test',
          spaceId: SpaceId.guest(),
          displayName: 'mode cache test',
          protocol: LlmProtocol.openAiChatCompletions,
          baseUrl: 'http://localhost',
          endpointPath: '/v1/chat/completions',
          modelId: 'test-model',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
        apiKey: null,
        adapters: const {},
      );

  final StructuredLlmResult result;
  final List<StructuredOutputModeCache?> modeCaches = [];
  final List<LlmJsonSchema> schemas = [];

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    modeCaches.add(modeCache);
    schemas.add(schema);
    onCall?.call(StructuredLlmCallKind.primary);
    return result;
  }
}
