import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

const String english = 'en';
const String chinese = 'zh';
final DateTime exportedAt = DateTime.utc(2026, 10, 27);

final ExtractedLearningMaterial source = ExtractedLearningMaterial(
  kind: LearningMaterialKind.pdf,
  fileName: 'travel.pdf',
  text: 'Travel dialogue source text.',
  sha256: 'a' * 64,
  pageCount: 1,
  textBearingPageCount: 1,
);

final ChunkWordDraft commute = chunkWord(definitions: const ['往返']);

final ChunkWordDraft commuteBase = chunkWord(definitions: const ['通勤']);

final ChunkWordDraft commuteExtra = chunkWord(
  definitions: const ['往返'],
  examples: const [LearningExample(text: 'I commute by train.')],
);

final ChunkWordDraft reservation = chunkWord(
  headword: 'reservation',
  senseKey: 'generated-reservation',
  definitions: const ['预订'],
);

void main() {
  late AppDatabase db;
  late LearningLibraryRepository repo;
  late GeneratedPackMerger merger;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = LearningLibraryRepository(db);
    merger = GeneratedPackMerger(library: repo);
  });

  tearDown(() => db.close());

  test('one pack keeps all generated words', () async {
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(chunkWords: [commute, reservation]),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    expect(result.file.packs, hasLength(1));
    expect(result.file.packs.single.words.map((word) => word.headword), [
      'commute',
      'reservation',
    ]);
    expect(result.notices, isEmpty);
    expect(
      result.wordChunkIndex.keys.toSet(),
      result.file.packs.single.words.map((word) => word.id).toSet(),
    );
    expect(result.wordChunkIndex.values, everyElement(0));
  });

  test('same canonical key across chunks merges and keeps one word', () async {
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(chunkWords: [commuteBase]),
        reviewed(chunkWords: [commuteExtra]),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    final words = result.file.packs.single.words;
    expect(words.where((word) => word.headword == 'commute'), hasLength(1));
    expect(words.single.definitions, containsAll(['通勤', '往返']));
    expect(words.single.examples, hasLength(1));
  });

  test('language mismatch fails generation', () async {
    await expectLater(
      merger.merge(
        source: source,
        chunks: [
          reviewed(language: english),
          reviewed(language: chinese),
        ],
        packId: 'generated.test',
        exportedAt: exportedAt,
      ),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.languageConflict,
        ),
      ),
    );
  });

  test('existing sense matches by language, headword and senseKey', () async {
    await _seedLibrary(repo, [
      existingSense(senseKey: 'travel-to-work', definitions: const ['通勤']),
    ]);
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(
          chunkWords: [
            chunkWord(senseKey: 'travel-to-work', definitions: const ['通勤']),
          ],
        ),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    expect(result.file.packs.single.words.single.senseKey, 'travel-to-work');
    expect(
      result.notices.single.kind,
      GeneratedPackNoticeKind.matchedExistingSense,
    );
    expect(
      result.notices.single.wordId,
      result.file.packs.single.words.single.id,
    );
  });

  test(
    'same formKey text conflict keeps first and notices formConflict',
    () async {
      final result = await merger.merge(
        source: source,
        chunks: [
          reviewed(
            chunkWords: [
              chunkWord(definitions: const ['往返']),
            ],
          ),
          reviewed(
            chunkWords: [
              chunkWord(
                definitions: const ['往返上班'],
                forms: const [LearningForm(key: 'base', text: 'comute')],
              ),
            ],
          ),
          reviewed(
            chunkWords: [
              chunkWord(
                definitions: const ['往返上班'],
                forms: const [LearningForm(key: 'base', text: 'commutee')],
              ),
            ],
          ),
        ],
        packId: 'generated.test',
        exportedAt: exportedAt,
      );
      final word = result.file.packs.single.words.single;
      expect(word.forms.single.key, 'base');
      expect(word.forms.single.text, 'commute');
      expect(result.notices.single.kind, GeneratedPackNoticeKind.formConflict);
      expect(result.notices.single.wordId, word.id);
    },
  );

  test('empty leading chunk keeps original chunk indices', () async {
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(),
        reviewed(chunkWords: [commute]),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    final word = result.file.packs.single.words.single;
    expect(result.wordChunkIndex[word.id], 1);
  });

  test('headword keeps display casing across chunks', () async {
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(chunkWords: [chunkWord(headword: 'Commute')]),
        reviewed(
          chunkWords: [
            chunkWord(headword: 'commute', definitions: const ['往返']),
          ],
        ),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    final word = result.file.packs.single.words.single;
    expect(word.headword, 'Commute');
    expect(word.definitions, containsAll(['通勤', '往返']));
  });

  test('missing source sha256 fails generation', () async {
    await expectLater(
      merger.merge(
        source: ExtractedLearningMaterial(
          kind: LearningMaterialKind.pdf,
          fileName: 'travel.pdf',
          text: 'Travel dialogue source text.',
          sha256: '',
          pageCount: 1,
          textBearingPageCount: 1,
        ),
        chunks: [
          reviewed(chunkWords: [commute]),
        ],
        packId: 'generated.test',
        exportedAt: exportedAt,
      ),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.schemaInvalid,
        ),
      ),
    );
  });

  test('question display text is normalized before reassembly', () async {
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(
          chunkWords: [
            chunkWord(
              questions: [
                ChunkQuestionDraft(
                  type: LearningQuestionType.fillBlank,
                  stem: '  Use ___ in a sentence.  ',
                  answers: const ['  commute  '],
                ),
                ChunkQuestionDraft(
                  type: LearningQuestionType.choice,
                  stem: '  Choose   commute.  ',
                  answers: const ['  a   meaning  '],
                  options: const ['  a   meaning  ', '  other   choice  '],
                ),
                ...chunkQuestions('commute').skip(1),
              ],
            ),
          ],
        ),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    final questions = result.file.packs.single.words.single.questions;
    expect(questions.first.stem, 'Use ___ in a sentence.');
    expect(questions.first.answers, ['commute']);
    expect(questions[1].stem, 'Choose commute.');
    expect(questions[1].answers, ['a meaning']);
    expect(questions[1].options, ['a meaning', 'other choice']);
  });

  test('source metadata and content hash are set', () async {
    final result = await merger.merge(
      source: source,
      chunks: [
        reviewed(chunkWords: [commute]),
      ],
      packId: 'generated.test',
      exportedAt: exportedAt,
    );
    final pack = result.file.packs.single;
    expect(pack.source!.kind, 'pdf');
    expect(pack.source!.fileName, 'travel.pdf');
    expect(pack.source!.sha256, hasLength(64));
    expect(pack.source!.pageCount, 1);
    expect(pack.contentHash, hasLength(64));
    expect(pack.version, 1);
    expect(result.file.schemaVersion, 4);
    expect(result.file.exportedAt, exportedAt);
    expect(pack.title, '旅行词汇');
  });

  test('non-PDF sources omit the optional page count', () async {
    final textSource = ExtractedLearningMaterial(
      kind: LearningMaterialKind.txt,
      fileName: 'notes.txt',
      text: 'Travel dialogue source text.',
      sha256: 'b' * 64,
      pageCount: 0,
      textBearingPageCount: 0,
    );

    final result = await merger.merge(
      source: textSource,
      chunks: [
        reviewed(chunkWords: [commute]),
      ],
      packId: 'generated.text',
      exportedAt: exportedAt,
    );

    final pack = result.file.packs.single;
    expect(pack.source!.kind, 'txt');
    expect(pack.source!.pageCount, isNull);
  });

  test('same file with a new packId creates a new pack', () async {
    final first = await merger.merge(
      source: source,
      chunks: [
        reviewed(chunkWords: [commute]),
      ],
      packId: 'generated.first',
      exportedAt: exportedAt,
    );
    final second = await merger.merge(
      source: source,
      chunks: [
        reviewed(chunkWords: [commute]),
      ],
      packId: 'generated.second',
      exportedAt: exportedAt,
    );
    expect(first.file.packs.single.id, 'generated.first');
    expect(second.file.packs.single.id, 'generated.second');
    expect(
      first.file.packs.single.source!.sha256,
      second.file.packs.single.source!.sha256,
    );
  });

  test('empty chunks are ignored and an empty pack fails', () async {
    await expectLater(
      merger.merge(
        source: source,
        chunks: [reviewed(), reviewed()],
        packId: 'generated.test',
        exportedAt: exportedAt,
      ),
      throwsA(
        isA<LearningGenerationException>().having(
          (error) => error.kind,
          'kind',
          LearningGenerationFailureKind.schemaInvalid,
        ),
      ),
    );
  });
}

ChunkWordDraft chunkWord({
  String headword = 'commute',
  String senseKey = 'generated-commute',
  List<String> definitions = const ['通勤'],
  List<LearningForm>? forms,
  List<LearningExample> examples = const [],
  List<ChunkQuestionDraft>? questions,
}) {
  return ChunkWordDraft(
    headword: headword,
    definitions: definitions,
    senseKey: senseKey,
    forms: forms ?? [LearningForm(key: 'base', text: headword)],
    examples: examples,
    questions: questions ?? chunkQuestions(headword),
  );
}

ChunkWordDraft commuteWithDefinition(String definition) {
  return chunkWord(definitions: [definition]);
}

List<ChunkQuestionDraft> chunkQuestions(String headword) {
  return [
    ChunkQuestionDraft(
      type: LearningQuestionType.fillBlank,
      stem: 'Use ___ in a sentence.',
      answers: [headword],
    ),
    ChunkQuestionDraft(
      type: LearningQuestionType.fillBlank,
      stem: 'Write the base form: ___',
      formKey: 'base',
      answers: [headword],
    ),
    ChunkQuestionDraft(
      type: LearningQuestionType.dictation,
      stem: 'Spell the base form: ___',
      formKey: 'base',
      answers: [headword],
    ),
  ];
}

ReviewedChunkDraft reviewed({
  String language = english,
  List<ChunkWordDraft> chunkWords = const [],
}) {
  final draft = ChunkDraft(
    title: '旅行词汇',
    description: '从 travel.pdf 生成的词汇',
    language: LearningLanguage(
      code: language,
      name: language == english ? 'English' : 'Chinese',
    ),
    words: chunkWords,
  );
  return ReviewedChunkDraft(initial: draft, reviewed: draft);
}

LearningWord existingSense({
  required String senseKey,
  required List<String> definitions,
}) {
  return LearningWord(
    id: 'library.${senseKey.replaceAll('-', '.')}',
    headword: 'commute',
    senseKey: senseKey,
    definitions: definitions,
    forms: const [LearningForm(key: 'base', text: 'commute')],
    questions: [
      LearningQuestion(
        id: 'library.${senseKey.replaceAll('-', '.')}.general',
        type: LearningQuestionType.fillBlank,
        stem: 'Use ___ in a sentence.',
        answers: const ['commute'],
      ),
      LearningQuestion(
        id: 'library.${senseKey.replaceAll('-', '.')}.base',
        type: LearningQuestionType.fillBlank,
        stem: 'Write the base form: ___',
        formKey: 'base',
        answers: const ['commute'],
      ),
      LearningQuestion(
        id: 'library.${senseKey.replaceAll('-', '.')}.base.two',
        type: LearningQuestionType.dictation,
        stem: 'Spell the base form: ___',
        formKey: 'base',
        answers: const ['commute'],
      ),
    ],
  );
}

Future<void> _seedLibrary(
  LearningLibraryRepository repo,
  List<LearningWord> words,
) async {
  final preview = await repo.previewContentImport(
    LearningContentFile(
      packs: [
        LearningPack(
          id: 'library.travel',
          version: 1,
          title: 'Travel library',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: words,
        ),
      ],
    ),
  );
  await repo.applyContentImport(ContentImportPlan.fromPreview(preview));
}
