import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/generation_source_matcher.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_preflight.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_background_fakes.dart';

final DateTime _createdAt = DateTime.utc(2026, 11, 1, 8);

LearningGenerationPreflightResult _preflightFor(
  String sha256, {
  String fileName = 'renamed.txt',
}) {
  return LearningGenerationPreflightResult(
    source: ExtractedLearningMaterial(
      kind: LearningMaterialKind.txt,
      fileName: fileName,
      text: 'same source text',
      sha256: sha256,
      pageCount: 0,
      textBearingPageCount: 0,
    ),
    chunks: const [LearningMaterialChunk(index: 0, text: 'same source text')],
  );
}

ExtractedLearningMaterial _source(String sha256) {
  return ExtractedLearningMaterial(
    kind: LearningMaterialKind.txt,
    fileName: 'notes.txt',
    text: 'same source text',
    sha256: sha256,
    pageCount: 0,
    textBearingPageCount: 0,
  );
}

Future<void> _insertPack(
  AppDatabase db, {
  required String id,
  required String sha256,
  required String languageCode,
  required String title,
}) {
  final now = _createdAt;
  return db
      .into(db.learningPacks)
      .insert(
        LearningPackRow(
          id: id,
          version: 1,
          title: title,
          description: null,
          languageCode: languageCode,
          languageName: languageCode.toUpperCase(),
          languageNativeName: null,
          contentHash: 'content-$id',
          isBuiltin: false,
          sourceKind: 'txt',
          sourceFileName: 'original-$languageCode.txt',
          sourceSha256: sha256,
          sourcePageCount: null,
          createdAt: now,
          updatedAt: now,
        ),
      );
}

void main() {
  late AppDatabase db;
  late LearningLibraryRepository library;
  late GenerationSourceMatcher matcher;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    library = LearningLibraryRepository(
      db,
      clock: FixedLearningClock(_createdAt),
    );
    matcher = GenerationSourceMatcher(library: library);
  });

  tearDown(() => db.close());

  test('matcher requires both sha256 and language', () async {
    const sha256 =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    await _insertPack(
      db,
      id: 'pack-1',
      sha256: sha256,
      languageCode: 'en',
      title: 'Existing English pack',
    );

    final match = await matcher.find(
      preflight: _preflightFor(sha256),
      language: const LearningLanguage(code: 'en', name: '英语'),
      activeTask: null,
    );
    expect(match?.type, GeneratedSourceCandidateType.importedPack);
    expect(match?.packId, 'pack-1');
    expect(match?.title, 'Existing English pack');

    expect(
      await matcher.find(
        preflight: _preflightFor(sha256),
        language: const LearningLanguage(code: 'fr', name: '法语'),
        activeTask: null,
      ),
      isNull,
    );
  });

  test(
    'matcher recognizes a running task by fingerprint and language',
    () async {
      const sha256 =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      final task = fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.running,
        language: const LearningLanguage(code: 'en', name: '英语'),
      ).copyWith(source: _source(sha256));

      final match = await matcher.find(
        preflight: _preflightFor(sha256),
        language: const LearningLanguage(code: 'EN', name: '英语'),
        activeTask: task,
      );

      expect(match?.type, GeneratedSourceCandidateType.activeTask);
      expect(match?.taskId, task.taskId);
      expect(match?.title, 'notes.txt');
      expect(match?.createdAt, task.createdAt);
    },
  );

  test('matcher distinguishes ready drafts and ignores mismatches', () async {
    const sha256 =
        'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
    final language = const LearningLanguage(code: 'en', name: '英语');
    final ready = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.ready,
      language: language,
    ).copyWith(source: _source(sha256));

    final readyMatch = await matcher.find(
      preflight: _preflightFor(sha256),
      language: language,
      activeTask: ready,
    );
    expect(readyMatch?.type, GeneratedSourceCandidateType.readyDraft);

    expect(
      await matcher.find(
        preflight: _preflightFor(sha256),
        language: const LearningLanguage(code: 'fr', name: '法语'),
        activeTask: ready,
      ),
      isNull,
    );

    final failed = ready.copyWith(phase: LearningGenerationTaskPhase.failed);
    expect(
      await matcher.find(
        preflight: _preflightFor(sha256),
        language: language,
        activeTask: failed,
      ),
      isNull,
    );
  });
}
