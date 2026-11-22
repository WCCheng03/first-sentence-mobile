import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_review_diff.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

ChunkWordDraft word({
  String headword = 'commute',
  String definitions = '去上班；通勤',
  String? example,
}) {
  return ChunkWordDraft(
    headword: headword,
    definitions: [definitions],
    senseKey: 'commute|交通|en',
    forms: [LearningForm(key: 'base', text: headword)],
    questions: const [
      ChunkQuestionDraft(
        type: LearningQuestionType.choice,
        stem: '“commute”在这里最接近哪个意思？',
        options: ['通勤', '不相关'],
        answers: ['通勤'],
      ),
    ],
    examples: example == null
        ? const []
        : [LearningExample(text: example, translation: '翻译')],
  );
}

LearningContentFile mergedFile(List<LearningWord> words) {
  return LearningContentFile(
    packs: [
      LearningPack(
        id: 'pack.1',
        version: 1,
        title: '包',
        language: const LearningLanguage(code: 'en', name: '英语'),
        words: words,
      ),
    ],
  );
}

LearningWord mergedWord(String id) {
  return LearningWord(
    id: id,
    headword: 'commute',
    definitions: const ['去上班；通勤（修订）'],
    senseKey: 'commute|交通|en',
    forms: const [LearningForm(key: 'base', text: 'commute')],
    questions: const [
      LearningQuestion(
        id: 'q.1',
        type: LearningQuestionType.choice,
        stem: '“commute”在这里最接近哪个意思？',
        answers: ['通勤'],
      ),
    ],
  );
}

void main() {
  test('review diff reports changed fields and keeps the stable word id', () {
    final diff = buildGeneratedPackReviewDiff(
      reviewedChunks: [
        ReviewedChunkDraft(
          initial: ChunkDraft(
            title: 't',
            description: 'd',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: [word(definitions: '去上班')],
          ),
          reviewed: ChunkDraft(
            title: 't',
            description: 'd',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: [
              word(
                definitions: '去上班；通勤（修订）',
                example: 'She commutes by train.',
              ),
            ],
          ),
        ),
      ],
      mergedFile: mergedFile([mergedWord('w.commute')]),
    );

    expect(diff, hasLength(1));
    expect(diff.single.wordId, 'w.commute');
    expect(diff.single.headword, 'commute');
    expect(diff.single.changedFields, containsAll(['definitions', 'examples']));
    expect(diff.single.before['definitions'], ['去上班']);
    expect(diff.single.after['definitions'], ['去上班；通勤（修订）']);
  });

  test('unchanged review results produce no diff entries', () {
    final draft = ChunkDraft(
      title: 't',
      description: 'd',
      language: const LearningLanguage(code: 'en', name: '英语'),
      words: [word()],
    );
    final diff = buildGeneratedPackReviewDiff(
      reviewedChunks: [ReviewedChunkDraft(initial: draft, reviewed: draft)],
      mergedFile: mergedFile([mergedWord('w.commute')]),
    );
    expect(diff, isEmpty);
  });

  test('review diff reports words added and removed by the review pass', () {
    final diff = buildGeneratedPackReviewDiff(
      reviewedChunks: [
        ReviewedChunkDraft(
          initial: ChunkDraft(
            title: 't',
            description: 'd',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: [
              word(),
              word(headword: 'obsolete'),
            ],
          ),
          reviewed: ChunkDraft(
            title: 't',
            description: 'd',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: [
              word(),
              word(headword: 'fresh'),
            ],
          ),
        ),
      ],
      mergedFile: mergedFile([
        mergedWord('w.commute'),
        LearningWord(
          id: 'w.fresh',
          headword: 'fresh',
          definitions: const ['新的'],
          senseKey: 'fresh|交通|en',
          forms: const [LearningForm(key: 'base', text: 'fresh')],
          questions: const [
            LearningQuestion(
              id: 'q.2',
              type: LearningQuestionType.choice,
              stem: 'fresh',
              answers: ['新的'],
            ),
          ],
        ),
      ]),
    );

    expect(diff, hasLength(2));
    final added = diff.firstWhere((entry) => entry.isAdded);
    expect(added.wordId, 'w.fresh');
    expect(added.headword, 'fresh');
    expect(added.before, isEmpty);
    expect(added.changedFields, contains('wordAdded'));

    final removed = diff.firstWhere((entry) => entry.isRemoved);
    expect(removed.headword, 'obsolete');
    expect(removed.after, isEmpty);
    expect(removed.changedFields, contains('wordRemoved'));
  });
}
