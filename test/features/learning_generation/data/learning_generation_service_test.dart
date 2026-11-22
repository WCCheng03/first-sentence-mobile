import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_fakes.dart';

/// 35 characters without sentence punctuation: exactly two 20/15 chunks.
const String twoChunkText = 'She commutes by train every morning';

PickedDeviceFile materialFile() => PickedDeviceFile(
  fileName: 'notes.txt',
  bytes: Uint8List.fromList(utf8.encode(twoChunkText)),
);

void main() {
  late AppDatabase db;
  late FakeLearningLibraryRepository library;

  LearningGenerationService buildService({
    FakeLearningMaterialReader? reader,
    FakeLearningMaterialGenerator? generator,
  }) {
    library = FakeLearningLibraryRepository(db);
    return LearningGenerationService(
      reader:
          reader ??
          FakeLearningMaterialReader(
            extracted: fakeExtractedMaterial(twoChunkText),
          ),
      chunker: const LearningMaterialChunker(targetChars: 20),
      generator: generator ?? FakeLearningMaterialGenerator(),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 10, 27)),
    );
  }

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  test('service reads, chunks, generates, reviews and merges', () async {
    final service = buildService();
    final stages = <LearningGenerationStage>[];

    final draft = await service.generate(
      file: materialFile(),
      space: SpaceId.guest(),
      onProgress: (progress) => stages.add(progress.stage),
    );

    expect(
      stages,
      containsAllInOrder([
        LearningGenerationStage.generating,
        LearningGenerationStage.reviewing,
        LearningGenerationStage.merging,
        LearningGenerationStage.validating,
      ]),
    );
    expect(draft.file.packs, hasLength(1));
    expect(draft.chunks, hasLength(2));
    expect(draft.reviewedChunks, hasLength(2));
    expect(draft.source.fileName, 'notes.txt');
    expect(draft.failedChunkIndex, isNull);
    expect(draft.failureKind, isNull);
    expect(draft.wordChunkIndex, isNotEmpty);
  });

  test(
    'later chunks receive the first language and generated headwords',
    () async {
      final generator = FakeLearningMaterialGenerator();
      final service = buildService(generator: generator);

      await service.generate(
        file: materialFile(),
        space: SpaceId.guest(),
        onProgress: (_) {},
      );

      expect(generator.fixedLanguages[0], isNull);
      expect(generator.fixedLanguages[1]?.code, 'en');
      expect(generator.generatedHeadwords[0], isEmpty);
      expect(generator.generatedHeadwords[1], contains('commute'));
    },
  );

  test('selected language fixes every chunk and the merged pack', () async {
    final chunkMap = validChunkMap();
    chunkMap['language'] = const <String, Object?>{
      'code': 'ja',
      'name': '日语',
      'nativeName': '日本語',
    };
    final generator = FakeLearningMaterialGenerator(chunkMap: chunkMap);
    final service = buildService(generator: generator);
    const language = LearningLanguage(
      code: 'ja',
      name: '日语',
      nativeName: '日本語',
    );

    final draft = await service.generate(
      file: materialFile(),
      space: SpaceId.guest(),
      language: language,
      onProgress: (_) {},
    );

    expect(generator.fixedLanguages, hasLength(2));
    expect(
      generator.fixedLanguages.map((value) => value?.code),
      everyElement('ja'),
    );
    expect(draft.file.packs.single.language.code, 'ja');
    expect(draft.file.packs.single.language.name, '日语');
  });

  test('failed later chunk keeps completed chunks in a failed draft', () async {
    final generator = FakeLearningMaterialGenerator(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
    );
    final service = buildService(generator: generator);

    final draft = await service.generate(
      file: materialFile(),
      space: SpaceId.guest(),
      onProgress: (_) {},
    );

    expect(draft.failedChunkIndex, 1);
    expect(draft.failureKind, LearningGenerationFailureKind.schemaInvalid);
    expect(draft.reviewedChunks, hasLength(1));
    expect(draft.file.packs.single.words, isNotEmpty);
  });

  test('first chunk failure stays retryable with its source context', () async {
    final generator = FakeLearningMaterialGenerator(
      failures: {
        0: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
    );
    final service = buildService(generator: generator);

    final failedDraft = await service.generate(
      file: materialFile(),
      space: SpaceId.guest(),
      onProgress: (_) {},
    );

    expect(failedDraft.failedChunkIndex, 0);
    expect(
      failedDraft.failureKind,
      LearningGenerationFailureKind.schemaInvalid,
    );
    expect(failedDraft.reviewedChunks, isEmpty);
    expect(failedDraft.chunks, hasLength(2));
    expect(failedDraft.source.text, twoChunkText);
    expect(failedDraft.file.packs.single.words, isEmpty);

    final retried = await service.retryFailedChunk(
      draft: failedDraft,
      onProgress: (_) {},
    );

    expect(retried.failedChunkIndex, isNull);
    expect(retried.reviewedChunks, hasLength(2));
    expect(retried.file.packs.single.words, isNotEmpty);
    expect(generator.fixedLanguages.last?.code, 'en');
  });

  test(
    'retryFailedChunk regenerates only the failed chunk and re-merges',
    () async {
      final generator = FakeLearningMaterialGenerator(
        failures: {
          1: LearningGenerationException(
            LearningGenerationFailureKind.schemaInvalid,
          ),
        },
      );
      final service = buildService(generator: generator);
      final failedDraft = await service.generate(
        file: materialFile(),
        space: SpaceId.guest(),
        onProgress: (_) {},
      );
      final failedPackId = failedDraft.file.packs.single.id;

      final retried = await service.retryFailedChunk(
        draft: failedDraft,
        onProgress: (_) {},
      );

      expect(generator.generateCalls, 3);
      expect(retried.failedChunkIndex, isNull);
      expect(retried.reviewedChunks, hasLength(2));
      expect(retried.file.packs.single.id, failedPackId);
      expect(retried.file.packs.single.words, isNotEmpty);
    },
  );

  test('cancelled generation surfaces the cancelled failure', () async {
    final service = buildService();
    final token = CancelToken();
    token.cancel();

    await expectLater(
      service.generate(
        file: materialFile(),
        space: SpaceId.guest(),
        onProgress: (_) {},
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
}
