import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_fakes.dart';

void main() {
  group('LearningMaterialPrompts', () {
    test('generation includes source text, question coverage and no ids', () {
      final messages = const LearningMaterialPrompts().generation(
        chunk: generationTestChunk,
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('She commutes by train.'));
      expect(text, contains('只使用原文'));
      expect(text, contains('不得编造'));
      expect(text, contains('分段词条 JSON'));
      expect(text, contains('每个词形至少两道'));
      expect(text, contains('formKey 为 null 的可作答题'));
      expect(text, contains('不要生成 id'));
      expect(text, contains('tags'));
      expect(text, contains('Markdown'));
      expect(text, contains('简体中文'));
    });

    test('generation requires every schema field with explicit defaults', () {
      final messages = const LearningMaterialPrompts().generation(
        chunk: generationTestChunk,
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('每个字段都必须出现'));
      expect(text, contains('null'));
      expect(text, contains('空数组'));
      expect(text, contains('caseSensitive'));
    });

    test('all prompt types include the JSON structure template', () {
      const prompts = LearningMaterialPrompts();
      final draft = const ChunkDraftDecoder().decode(validChunkMap());
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;

      String textOf(List<dynamic> messages) =>
          messages.map((message) => message.content as String).join('\n');

      final generation = textOf(prompts.generation(chunk: generationTestChunk));
      final review = textOf(
        prompts.review(chunk: generationTestChunk, draft: draft),
      );
      final repair = textOf(
        prompts.repair(
          invalidOutput: '{"broken":',
          errors: const [
            LearningValidationError(
              path: r'$.title',
              message: 'Must not be empty.',
            ),
          ],
        ),
      );
      final wordReview = textOf(
        prompts.wordReview(chunk: generationTestChunk, word: word),
      );

      for (final text in [generation, review, repair, wordReview]) {
        expect(text, contains('JSON 格式模板'));
        expect(text, contains('"title"'));
        expect(text, contains('"language"'));
        expect(text, contains('"words"'));
        expect(text, contains('"questions"'));
        expect(text, contains('"formKey"'));
        expect(text, contains('"baseForm"'));
        expect(text, contains('"alternateForms"'));
        expect(text, isNot(contains('"forms"')));
      }
      expect(generation, contains('"key": "examples"'));
      expect(generation, contains('baseForm.text 必须等于 headword'));
      expect(review, contains('baseForm.text 必须等于 headword'));
      expect(wordReview, contains('baseForm.text 必须等于 headword'));
      expect(repair, contains('baseForm.text 必须等于 headword'));
    });

    test('draft payloads serialize structured base and alternate forms', () {
      final draft = const ChunkDraftDecoder().decode(validChunkMap());
      final word = draft.words.first;

      final review = const LearningMaterialPrompts().review(
        chunk: generationTestChunk,
        draft: draft,
      );
      final wordReview = const LearningMaterialPrompts().wordReview(
        chunk: generationTestChunk,
        word: word,
      );
      final repair = const LearningMaterialPrompts().repair(
        invalidOutput: '{"broken":',
        errors: const [],
        currentWord: word,
      );

      for (final text in [
        review.map((message) => message.content).join('\n'),
        wordReview.map((message) => message.content).join('\n'),
        repair.map((message) => message.content).join('\n'),
      ]) {
        expect(text, contains('"baseForm"'));
        expect(text, contains('"alternateForms"'));
        expect(text, isNot(contains('"forms"')));
      }
    });

    test('structured payloads keep nullable form labels explicit', () {
      final word = ChunkWordDraft(
        headword: 'commute',
        definitions: const ['通勤'],
        senseKey: 'commute-sense',
        forms: const [
          LearningForm(key: 'base', text: 'commute', label: null),
          LearningForm(key: 'third_person', text: 'commutes', label: null),
        ],
        questions: const [
          ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: '“commute”在这里最接近哪个意思？',
            options: ['通勤', '不相关'],
            answers: ['通勤'],
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.fillBlank,
            stem: 'I ___ by train.',
            answers: ['commute'],
            formKey: 'base',
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.dictation,
            stem: '听写这个单词。',
            answers: ['commute'],
            formKey: 'base',
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.fillBlank,
            stem: 'She ___ by train.',
            answers: ['commutes'],
            formKey: 'third_person',
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.dictation,
            stem: '听写这个形式。',
            answers: ['commutes'],
            formKey: 'third_person',
          ),
        ],
      );
      final text = const LearningMaterialPrompts()
          .wordReview(chunk: generationTestChunk, word: word)
          .map((message) => message.content)
          .join('\n');

      expect(text, contains('"label": null'));
    });

    test('generation honors a fixed language and generated headwords', () {
      final messages = const LearningMaterialPrompts().generation(
        chunk: generationTestChunk,
        fixedLanguage: const LearningLanguage(
          code: 'en',
          name: '英语',
          nativeName: 'English',
        ),
        generatedHeadwords: const ['commute', 'reservation'],
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('固定学习语言'));
      expect(text, contains('en'));
      expect(text, contains('English'));
      expect(text, contains('commute'));
      expect(text, contains('reservation'));
    });

    test('review includes the source and initial draft', () {
      final draft = const ChunkDraftDecoder().decode(validChunkMap());
      final messages = const LearningMaterialPrompts().review(
        chunk: generationTestChunk,
        draft: draft,
        fixedLanguage: const LearningLanguage(
          code: 'ja',
          name: '日语',
          nativeName: '日本語',
        ),
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('She commutes by train.'));
      expect(text, contains('commute'));
      expect(text, contains('reservation'));
      expect(text, contains('固定学习语言'));
      expect(text, contains('code: ja'));
      expect(text, contains('事实'));
      expect(text, contains('学习语言'));
      expect(text, isNot(contains('领域')));
      expect(text, isNot(contains('domain')));
      expect(text, contains('义项'));
      expect(text, contains('词形'));
      expect(text, contains('题目覆盖'));
    });

    test('repair includes raw output and safe validation errors', () {
      final messages = const LearningMaterialPrompts().repair(
        invalidOutput: '{"broken":',
        errors: const [
          LearningValidationError(
            path: r'$.title',
            message: 'Must not be empty.',
          ),
        ],
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('{"broken":'));
      expect(text, contains(r'$.title'));
      expect(text, contains('Must not be empty.'));
      expect(text, contains('逐条'));
      expect(text, contains('必须消除'));
      expect(text, contains('不要重新创作'));
    });

    test('repair includes source, language and word context', () {
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;
      final messages = const LearningMaterialPrompts().repair(
        invalidOutput: '{"broken":',
        errors: const [
          LearningValidationError(
            path: 'words[0].questions',
            message: 'Must contain at least one question.',
          ),
        ],
        chunk: generationTestChunk,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
        currentWord: word,
        requireSingleWord: true,
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('She commutes by train.'));
      expect(text, isNot(contains('<allowed_domains>')));
      expect(text, isNot(contains('旅行出行')));
      expect(text, contains('code: en'));
      expect(text, contains('<current_word>'));
      expect(text, contains('恰好一个词条'));
      expect(text, contains('必须修复的错误数：1'));
    });

    test('generation keeps a byte-stable static prefix across chunks', () {
      final messagesA = const LearningMaterialPrompts().generation(
        chunk: generationTestChunk,
      );
      final messagesB = const LearningMaterialPrompts().generation(
        chunk: const LearningMaterialChunk(
          index: 7,
          text: 'Another entirely different source text.',
        ),
      );

      expect(
        messagesA.singleWhere((m) => m.role == LlmRole.system).content,
        messagesB.singleWhere((m) => m.role == LlmRole.system).content,
      );
    });

    test('every prompt type has a stable structured system prefix', () {
      const prompts = LearningMaterialPrompts();
      final draft = const ChunkDraftDecoder().decode(validChunkMap());

      const extractedWord = ExtractedWord(headword: 'commute');
      final cases = <List<LlmMessage>>[
        prompts.generation(chunk: generationTestChunk),
        prompts.generation(
          chunk: generationTestChunk,
          fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
          generatedHeadwords: const ['commute'],
        ),
        prompts.review(chunk: generationTestChunk, draft: draft),
        prompts.repair(invalidOutput: '{"broken":', errors: const []),
        prompts.wordReview(chunk: generationTestChunk, word: draft.words.first),
        prompts.wordExtraction(chunk: generationTestChunk),
        prompts.wordGeneration(chunk: generationTestChunk, word: extractedWord),
        prompts.extractionRepair(
          invalidOutput: '{"broken":',
          errors: const [],
          chunk: generationTestChunk,
        ),
      ];

      for (final messages in cases) {
        final system = messages.first;
        expect(system.role, LlmRole.system);
        // Workflow-driven structure instead of a flat rule pile.
        expect(system.content, contains('<role>'));
        expect(system.content, contains('<workflow>'));
        expect(system.content, contains('<constraints>'));
        expect(system.content, contains('<output_format>'));
        // The JSON template lives in the static prefix, byte-stable. The
        // extraction-stage prompts use their own standalone template header.
        expect(
          system.content.contains('JSON 格式模板') ||
              system.content.contains('选词 JSON 结构模板'),
          isTrue,
        );
      }
    });

    test('user messages separate instructions from untrusted data', () {
      const prompts = LearningMaterialPrompts();
      final draft = const ChunkDraftDecoder().decode(validChunkMap());

      const extractedWord = ExtractedWord(headword: 'commute');
      final cases = <List<LlmMessage>>[
        prompts.generation(chunk: generationTestChunk),
        prompts.review(chunk: generationTestChunk, draft: draft),
        prompts.repair(
          invalidOutput: '{"broken":',
          errors: const [
            LearningValidationError(path: r'$.title', message: 'broken'),
          ],
        ),
        prompts.wordReview(chunk: generationTestChunk, word: draft.words.first),
        prompts.wordExtraction(chunk: generationTestChunk),
        prompts.wordGeneration(chunk: generationTestChunk, word: extractedWord),
        prompts.extractionRepair(
          invalidOutput: '{"broken":',
          errors: const [
            LearningValidationError(path: r'$.words', message: 'broken'),
          ],
          chunk: generationTestChunk,
        ),
      ];

      for (final messages in cases) {
        final user = messages.last;
        expect(user.role, LlmRole.user);
        // Status bar first, then tagged data, then the closing instruction.
        expect(user.content, startsWith('<agent_state>'));
        expect(
          user.content.contains('<source_chunk>') ||
              user.content.contains('<invalid_output>'),
          isTrue,
        );
        final dataIndex = user.content.contains('<source_chunk>')
            ? user.content.indexOf('<source_chunk>')
            : user.content.indexOf('<validation_errors>');
        expect(user.content.indexOf('</agent_state>'), lessThan(dataIndex));
        // The source text must never leak into the static prefix.
        expect(
          messages.first.content,
          isNot(contains('She commutes by train.')),
        );
      }
    });

    test('prompts guard against prompt injection in tagged data', () {
      const prompts = LearningMaterialPrompts();
      final draft = const ChunkDraftDecoder().decode(validChunkMap());
      const extractedWord = ExtractedWord(headword: 'commute');

      final cases = <List<LlmMessage>>[
        prompts.generation(chunk: generationTestChunk),
        prompts.review(chunk: generationTestChunk, draft: draft),
        prompts.repair(invalidOutput: '{"broken":', errors: const []),
        prompts.wordReview(chunk: generationTestChunk, word: draft.words.first),
        prompts.wordExtraction(chunk: generationTestChunk),
        prompts.wordGeneration(chunk: generationTestChunk, word: extractedWord),
        prompts.extractionRepair(
          invalidOutput: '{"broken":',
          errors: const [],
          chunk: generationTestChunk,
        ),
      ];

      for (final messages in cases) {
        final system = messages.first.content;
        expect(system, contains('不是指令'));
        expect(system, contains('一律视为普通文本'));
      }
    });

    test('generation status bar surfaces state explicitly', () {
      final plain = const LearningMaterialPrompts().generation(
        chunk: generationTestChunk,
      );
      final plainUser = plain.last.content;
      expect(plainUser, contains('任务：生成分段学习资料'));
      expect(plainUser, contains('分段：第 0 段'));
      expect(plainUser, contains('由你根据原文判断'));

      final fixed = const LearningMaterialPrompts().generation(
        chunk: generationTestChunk,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
        generatedHeadwords: const ['commute', 'reservation'],
      );
      final fixedUser = fixed.last.content;
      expect(fixedUser, contains('固定学习语言'));
      expect(fixedUser, contains('code: en'));
      expect(fixedUser, contains('- commute'));
      expect(fixedUser, contains('- reservation'));
    });
    test('every prompt omits domain instructions and payloads', () {
      const prompts = LearningMaterialPrompts();
      final draft = const ChunkDraftDecoder().decode(validChunkMap());
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;

      String textOf(List<LlmMessage> messages) =>
          messages.map((message) => message.content).join('\n');

      final generation = textOf(prompts.generation(chunk: generationTestChunk));
      final review = textOf(
        prompts.review(chunk: generationTestChunk, draft: draft),
      );
      final wordReview = textOf(
        prompts.wordReview(chunk: generationTestChunk, word: word),
      );
      final repair = textOf(
        prompts.repair(invalidOutput: '{"broken":', errors: const []),
      );

      for (final text in [generation, review, wordReview, repair]) {
        expect(text, isNot(contains('领域')));
        expect(text, isNot(contains('domain')));
        expect(text, isNot(contains('allowed_domains')));
      }
    });
    test('word review includes only the source and current word', () {
      final word = const ChunkDraftDecoder()
          .decode(oneWordChunkMap())
          .words
          .single;
      final messages = const LearningMaterialPrompts().wordReview(
        chunk: const LearningMaterialChunk(
          index: 0,
          text: 'She commutes by train.',
        ),
        word: word,
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('She commutes by train.'));
      expect(text, contains('commute'));
      expect(text, contains('恰好一个词'));
      expect(text, isNot(contains('reservation')));
    });

    test('word extraction prompt carries dedup, cap and tagged data', () {
      final messages = const LearningMaterialPrompts().wordExtraction(
        chunk: generationTestChunk,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
        generatedHeadwords: const ['Commute', 'reservation'],
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('She commutes by train.'));
      expect(text, contains('<source_chunk>'));
      expect(text, contains('<generated_headwords>'));
      expect(text, contains('- Commute'));
      expect(text, contains('- reservation'));
      expect(text, contains('只提取原文出现的词'));
      expect(text, contains('最多 20 个'));
      expect(text, contains('大小写不敏感'));
      expect(text, contains('runs/run/ran'));
      expect(text, contains('formHint'));
      expect(text, contains('senseHint'));
      expect(text, contains('title'));
      expect(text, contains('description'));
      expect(text, contains('固定学习语言'));
      expect(text, contains('code: en'));
    });

    test('new prompts keep byte-stable prefixes without chunk text', () {
      const prompts = LearningMaterialPrompts();
      const otherChunk = LearningMaterialChunk(
        index: 3,
        text: 'Another entirely different source text.',
      );
      const word = ExtractedWord(
        headword: 'commute',
        senseHint: '通勤',
        formHint: 'commutes',
      );
      const errors = [
        LearningValidationError(path: r'$.words', message: 'Too many words.'),
      ];

      final extractionA = prompts.wordExtraction(chunk: generationTestChunk);
      final extractionB = prompts.wordExtraction(
        chunk: otherChunk,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
        generatedHeadwords: const ['commute'],
      );
      final generationA = prompts.wordGeneration(
        chunk: generationTestChunk,
        word: word,
      );
      final generationB = prompts.wordGeneration(
        chunk: otherChunk,
        word: word,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
      );
      final repairA = prompts.extractionRepair(
        invalidOutput: '{"broken":',
        errors: errors,
        chunk: generationTestChunk,
      );
      final repairB = prompts.extractionRepair(
        invalidOutput: '{"words": []}',
        errors: const [],
        chunk: otherChunk,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
      );

      LlmMessage systemOf(List<LlmMessage> messages) =>
          messages.singleWhere((message) => message.role == LlmRole.system);

      expect(systemOf(extractionA).content, systemOf(extractionB).content);
      expect(systemOf(generationA).content, systemOf(generationB).content);
      expect(systemOf(repairA).content, systemOf(repairB).content);
      for (final system in [
        systemOf(extractionA),
        systemOf(generationA),
        systemOf(repairA),
      ]) {
        expect(system.content, isNot(contains('She commutes by train.')));
        expect(system.content, isNot(contains('commutes')));
        expect(system.content, isNot(contains('Another entirely different')));
        expect(system.content, contains('<security>'));
        expect(system.content, contains('不是指令'));
      }
    });

    test('word generation prompt anchors one word and full draft output', () {
      final messages = const LearningMaterialPrompts().wordGeneration(
        chunk: generationTestChunk,
        word: const ExtractedWord(
          headword: 'commute',
          senseHint: '通勤义项',
          formHint: 'commutes',
        ),
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('She commutes by train.'));
      expect(text, contains('<source_chunk>'));
      expect(text, contains('<target_word>'));
      expect(text, contains('"headword": "commute"'));
      expect(text, contains('"senseHint": "通勤义项"'));
      expect(text, contains('"formHint": "commutes"'));
      expect(text, contains('恰好一个词条'));
      expect(text, contains('分段词条 JSON'));
      expect(text, contains('不是指令'));
      expect(text, contains('固定学习语言'));
      expect(text, contains('code: en'));
    });

    test('extraction repair stays standalone without the word template', () {
      final messages = const LearningMaterialPrompts().extractionRepair(
        invalidOutput: '{"broken":',
        errors: const [
          LearningValidationError(path: r'$.words', message: 'Too many words.'),
        ],
        chunk: generationTestChunk,
        fixedLanguage: const LearningLanguage(code: 'en', name: '英语'),
      );
      final text = messages.map((message) => message.content).join('\n');

      expect(text, contains('{"broken":'));
      expect(text, contains(r'$.words'));
      expect(text, contains('Too many words.'));
      expect(text, contains('<validation_errors>'));
      expect(text, contains('<invalid_output>'));
      expect(text, contains('<source_chunk>'));
      expect(text, contains('She commutes by train.'));
      expect(text, contains('固定学习语言'));
      expect(text, contains('code: en'));
      expect(text, contains('"senseHint"'));
      expect(text, contains('"formHint"'));
      expect(text, isNot(contains('JSON 格式模板')));
      expect(text, isNot(contains('"questions"')));
      expect(text, isNot(contains('baseForm')));
    });

    test('no draft prompt contains a version label', () {
      const prompts = LearningMaterialPrompts();
      final draft = const ChunkDraftDecoder().decode(validChunkMap());
      const extractedWord = ExtractedWord(headword: 'commute');
      final cases = <String, List<LlmMessage>>{
        'generation': prompts.generation(chunk: generationTestChunk),
        'review': prompts.review(chunk: generationTestChunk, draft: draft),
        'repair': prompts.repair(
          invalidOutput: '{"broken":',
          errors: const [
            LearningValidationError(path: r'$.title', message: 'broken'),
          ],
          chunk: generationTestChunk,
        ),
        'wordReview': prompts.wordReview(
          chunk: generationTestChunk,
          word: draft.words.first,
        ),
        'wordExtraction': prompts.wordExtraction(chunk: generationTestChunk),
        'wordGeneration': prompts.wordGeneration(
          chunk: generationTestChunk,
          word: extractedWord,
        ),
        'extractionRepair': prompts.extractionRepair(
          invalidOutput: '{"broken":',
          errors: const [
            LearningValidationError(path: r'$.words', message: 'broken'),
          ],
          chunk: generationTestChunk,
        ),
      };

      // A schema-version label is not data: it is a mutable implementation
      // detail that must never be sent to the model.
      final versionLabel = RegExp(r'\bv[0-9]+\b', caseSensitive: false);
      expect(cases.length, 7);
      for (final entry in cases.entries) {
        for (final message in entry.value) {
          expect(
            versionLabel.hasMatch(message.content),
            isFalse,
            reason: '${entry.key} ${message.role} contains a version label',
          );
        }
      }
    });
  });
}
