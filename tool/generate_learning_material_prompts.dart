// ignore_for_file: prefer_interpolation_to_compose_strings
//
// Generates docs/ai-learning-material-prompts.md from the prompt source.
//
// Run: dart tool/generate_learning_material_prompts.dart
//
// The document is a build artifact: edit
// lib/features/learning_generation/domain/learning_material_prompts.dart
// and re-run this script. Any version label leaking into a model-facing
// message fails the run with a non-zero exit code.

import 'dart:io';

const String sourcePath =
    'lib/features/learning_generation/domain/learning_material_prompts.dart';
const String outputPath = 'docs/ai-learning-material-prompts.md';

final RegExp constantPattern = RegExp(
  r"static const String (_\w+)\s*=\s*r?'''([\s\S]*?)'''\s*;",
);
final RegExp fragmentRef = RegExp(r'\$(_\w+)');
final RegExp versionLabel = RegExp(r'\bv[0-9]+\b', caseSensitive: false);

void main() {
  final file = File(sourcePath);
  if (!file.existsSync()) {
    stderr.writeln('ERROR: missing ' + sourcePath);
    exit(66);
  }
  final source = file.readAsStringSync().replaceAll('\r\n', '\n');
  final constants = extractConstants(source);
  final expanded = <String, String>{
    for (final entry in constants.entries)
      entry.key: expand(entry.value, constants),
  };

  final failures = <String>[];
  check('prompt source', source, failures);
  for (final entry in expanded.entries) {
    if (entry.key.endsWith('System')) {
      check(entry.key, entry.value, failures);
    }
  }
  for (final key in const <String>[
    '_extractionSystem',
    '_extractionRepairSystem',
    '_wordGenerationSystem',
    '_wordReviewIssueSystem',
    '_wordCoreSystem',
    '_wordCoreRepairSystem',
    '_questionSystem',
    '_questionGapSystem',
    '_questionGapRepairSystem',
    '_repairSystem',
    '_generationSystem',
    '_reviewSystem',
  ]) {
    if (!expanded.containsKey(key)) failures.add('missing system: ' + key);
  }

  final markdown = buildDocument(expanded);
  check('generated document', markdown, failures);
  for (final entry in userSamples.entries) {
    check('user sample ' + entry.key, entry.value, failures);
  }

  if (failures.isNotEmpty) {
    for (final failure in failures) {
      stderr.writeln('ERROR: ' + failure);
    }
    exit(65);
  }
  File(outputPath).writeAsStringSync(markdown);
  stdout.writeln(
    'Wrote ' + outputPath + ' (' + markdown.length.toString() + ' chars)',
  );
}

Map<String, String> extractConstants(String source) {
  final result = <String, String>{};
  for (final match in constantPattern.allMatches(source)) {
    result[match.group(1)!] = match.group(2)!;
  }
  return result;
}

String expand(String value, Map<String, String> constants) {
  var out = value;
  for (var round = 0; round < 10; round++) {
    final next = out.replaceAllMapped(fragmentRef, (match) {
      final key = match.group(1)!;
      if (!constants.containsKey(key)) {
        throw StateError('Unknown prompt fragment: ' + key);
      }
      return constants[key]!;
    });
    if (next == out) return out.trim();
    out = next;
  }
  throw StateError('Prompt fragment expansion did not converge');
}

void check(String label, String text, List<String> failures) {
  final match = versionLabel.firstMatch(text);
  if (match != null) {
    failures.add(label + ' contains version label "' + match.group(0)! + '"');
  }
}

const String headerDoc = r'''# AI 生成学习资料：调用链与提示词全集

> 本文由 `dart run tool/generate_learning_material_prompts.dart` 从 `learning_material_prompts.dart` 自动抽取并展开字符串插值生成，**提示词原文与代码逐字一致**。请改 Dart 源文件后重新生成，勿手工编辑本文。
> 待办处理结论与回归基线见 [learning-generation-followups.md](learning-generation-followups.md)（登记的 4 项待办已全部处理完毕）。

> **层次说明**：模型输出的是「分段词条草稿」（分段词条 JSON），不含 `schemaVersion` / `id` / `packId` / `contentHash`；落盘的学习资料文件带 `schemaVersion` 字段，当前值由 `LearningContentFile.currentSchemaVersion` 定义。两者不是同一个编号轴，转换点在 `GeneratedPackMerger`。**发给模型的文本不包含任何版本标签。**

---
''';

const String flowDoc = r'''
## 1. 调用链与需要 LLM 的环节

当前 UI 走后台任务路径（`learning_generation_task_controller.start()` → `LearningGenerationChunkScheduler`）：

```
本地：读文件(txt/pdf) → 分块(6000/8000/600, 最多 200 块) → preflight(无 LLM)
本地：存源文件 + 加密草稿 + task snapshot
调度：chunk 0 先跑(定语言/去重基线) → 其余 chunk 并发
每个 chunk：
  1. 选词 extractWordsOnce ──格式失败──> 定向修复 ──仍失败──> 干净重生成 ──仍失败──> 跳过该分段
  2. 逐词生成词条核心 wordCore ──格式失败──> 定向修复 wordCoreRepair ──仍失败──> 干净重试
  3. 逐词生成题目 questionBatch / questionGap ──格式失败──> 定向修复 questionRepair ──仍失败──> 干净重试
  4. 本地逐题校验与覆盖清点：有效题保留，缺失词形只补缺口；一般题不足则整批重取
  5. 本地组装 assembleWordDraft ──失败──> 跳过该词
  6. 问题摘要 reviewAssembledWord（只返回 findings，非致命）
  7. 词条核心或题目组件格式尝试三次仍失败只跳过该词；选词最终失败则跳过该分段；截断输出跳过修复直接干净重试
本地：ReviewedChunkDraft → GeneratedPackMerger → LearningContentFile
本地：人工确认页(可手动重新校对 = 再一次执行步骤 6 + 必要的定向组件修复) → confirmImport → 落库
```

| 顺序 | 调用点 | 提示词方法 | schemaName | 解码器 / 附加校验 |
|---|---|---|---|---|
| 1 | `extractWordsOnce` | `wordExtraction()` | `learning_word_extraction` | `WordExtractionDecoder` |
| 2 | 选词校验失败 | `extractionRepair()` / 干净重生成 | `learning_word_extraction_repair` | `WordExtractionDecoder`；最终失败记跳过分段 |
| 3 | `generateWordCore` | `wordCore()` | `learning_word_core` | `WordCoreDecoder` |
| 4 | 词条核心格式失败 | `wordCoreRepair()` | `learning_word_core`（修复提示词） | `WordCoreDecoder` |
| 5 | `generateQuestions` | `questionBatch()` | `learning_word_questions` | `QuestionBatchDecoder` + 题目覆盖 |
| 6 | 仅补缺失词形 | `questionGap()` | `learning_word_questions` | `QuestionBatchDecoder` + 合并覆盖 |
| 7 | 题目格式失败 | `questionRepair()` | `learning_word_questions`（修复提示词） | `QuestionBatchDecoder` |
| 8 | `reviewAssembledWord` / 手动重新校对 | `wordReview()` | `learning_word_review` | `WordReviewDecoder`（只返回 findings） |
| 9 | 旧组件修复入口 | `repair()` | `learning_chunk_repair` / `learning_chunk_review_repair` / `learning_chunk_word_review_repair` | `ChunkDraftDecoder` |
| 10 | 旧逐词路径 `generateWordDraft` | `wordGeneration()` | `learning_word_generation` | `ChunkDraftDecoder` + 恰好一个词 |
| 11 | 旧路径 `generateDraft` | `generation()` | `learning_chunk_generation` | `ChunkDraftDecoder` |
| 12 | 旧路径 `reviewDraft` | `review()` | `learning_chunk_review` | `ChunkDraftDecoder` |

`_schemaFor()` 只供旧的一次性 generator 调用使用：选词相关用 `wordExtractionJsonSchema()`；`learning_word_generation` 用 `wordGenerationJsonSchema()`（等价于 `chunkDraftJsonSchema()`）；其余旧路径用 `chunkDraftJsonSchema()`。组件路径不经过 `_schemaFor()`：`generateWordCore` / `wordCoreRepair` 直接传 `wordCoreJsonSchema()`，`generateQuestions` / `questionRepair` 直接传 `wordQuestionsJsonSchema()`，`reviewAssembledWord` 直接传 `wordReviewJsonSchema()`。

**不调 LLM 的环节**：文件/PDF 抽取、分块、preflight、五个解码器与 schema 校验、本地组装与题目覆盖清点、合并去重、ID/hash 生成、编解码、冲突检测、导入落库、加密草稿、重试调度、进度上报，以及校验错误的脱敏聚合与诊断导出。

**可观测性**：`ValidationIssueCounts` 把解码器错误按固定类别累计进 task snapshot；`GenerationDiagnosticContext` 导出校验问题计数、组件调用分类、`repairRecoveredCount` / `freshRetryRecoveredCount`、`outputTruncated`、`wordSkippedCount` 等白名单标量键。只输出类别与计数，不输出错误文案、路径、源文本或模型输出。指标口径见 followups。

---
''';

const String conventionDoc = r'''
## 2. 消息组装约定

- **System 是字节级稳定的静态前缀**：固定 `<role>` + 有序 `<workflow>` + 分组 `<constraints>` + `<security>` + `<output_format>`，不含动态数据，便于命中 prompt cache。
- **User 固定顺序**：`<agent_state>` 状态栏 → 若干标签数据块 → 结尾一句指令（`_userMessage` 用空行连接）。
- **指令与数据隔离**：不可信素材一律用标签包裹，标签清单：`agent_state`、`source_chunk`、`initial_draft`、`current_word`、`generated_headwords`、`target_word`、`validation_errors`、`invalid_output`。
- **组件数据标签**：小契约路径额外使用 `word_core`、`existing_questions`、`missing_form_keys`；修复提示词只回灌本地问题与非法输出，不回灌整段旧草稿。
- **结构化输出模式阶梯**：并非每次都发送 `response_format: { type: json_schema, strict: true, schema }`。OpenAI 兼容端点依次尝试 JSON Schema、forced tool call、JSON object、纯文本 JSON；Anthropic 先尝试 tool call。只有 400/422 才允许降级，成功模式按 schema family 缓存在任务内，并行调用对同一 schema 只探测一次；其余适配器合并 system 消息后发送。
- **失败回灌**：组件路径先尝试一次定向修复，再尝试一次干净重试；输出被截断时跳过修复直接干净重试。词条核心、题目和补题三次仍失败只跳过该词，其余词继续；选词三次仍失败只跳过该分段，不把该分段词数计入计划总数。错误按固定类别累计进 `ValidationIssueCounts`，供诊断统计使用。
- `<validation_errors>` 每行由 `LearningValidationError.toString()` 生成，格式为 `$path: $message`。
- **为什么语义约束不进 provider schema**：strict structured outputs 要求每个对象属性都列入 `required` 且 `additionalProperties: false`，并且不支持 `pattern` / `minItems` / `maxItems` / `uniqueItems` / `allOf` / `if` 等关键字；强行加入会让 provider 以 400/422 拒绝请求，进而退化到 JSON-only 兜底。因此「必填字段填 `null`」由 schema 保证，「题目格式、键名正则、题目数量」等语义规则由提示词单点表述 + `ChunkDraftDecoder` 执行。该结论由 `chunk_draft_schema_test.dart` 锁定，详见 followups。
- **版本标签禁令**：生成器与本仓库的回归测试都会检查全部 12 套消息，出现形如 `v` 加数字的标签即视为构建失败。被禁止生成的字段名 `schemaVersion` 不在此列 —— 它是稳定的应用层字段黑名单，不是版本标签。

---
''';

const String introDoc = r'''
## 3. 共用片段（已展开进下列各 System，此处单列便于复用）

''';

const String footerDoc = r'''
---

## 5. 附加层：JSON-only 兜底提示词

`LlmClient.completeStructured()` / `PinnedStructuredLlmClient.completeStructured()` 在 provider 不支持 structured output，或返回 400 / 422 时，会在**原 messages 末尾追加一条 system 消息**并改用普通 `complete()`：

```text
Return only one valid JSON object. Do not include Markdown fences, commentary, or text outside the JSON object.
```

此时不再发送 `response_format`，改由 `LlmJsonObjectParser` 从纯文本里解析 JSON 对象。这也是「完整 system」在不同 provider 下可能多一条消息的原因。

---

## 6. 文件索引

| 作用 | 路径 |
|---|---|
| 12 套提示词（唯一真源） | `lib/features/learning_generation/domain/learning_material_prompts.dart` |
| LLM 调用编排、schema 映射、修复链 | `lib/features/learning_generation/data/learning_material_generator.dart` |
| 后台逐词流水线 / checkpoint | `lib/features/learning_generation/background/learning_generation_chunk_scheduler.dart` |
| 旧路径整段流水线 | `lib/features/learning_generation/data/learning_generation_service.dart` |
| 词条 JSON Schema | `lib/features/learning_generation/domain/chunk_draft_schema.dart` |
| 选词 JSON Schema | `lib/features/learning_generation/domain/word_extraction_schema.dart` |
| 解码 / 校验 | `chunk_draft_decoder.dart` / `word_extraction_decoder.dart` / `word_core_decoder.dart` / `question_batch_decoder.dart` / `word_review_decoder.dart` |
| 小契约与本地组装 | `word_generation_contracts.dart` / `word_draft_assembler.dart` / `word_question_coverage.dart` |
| 校验错误脱敏聚合 | `lib/features/learning_generation/domain/validation_issue_counts.dart` |
| 诊断上下文 / 白名单 | `lib/features/learning_generation/application/generation_diagnostics.dart` / `lib/core/diagnostics/app_diagnostics.dart` |
| 快照持久化 | `lib/features/learning_generation/background/learning_generation_task_models.dart` |
| strict 契约与聚合回归测试 | `chunk_draft_schema_test.dart` / `validation_issue_counts_test.dart` |
| 结构化输出客户端与兜底提示词 | `lib/features/local_ai/data/llm_client.dart` / `pinned_structured_llm_client.dart` |
| 合并成落盘文件 | `lib/features/learning_generation/domain/generated_pack_merger.dart` |
| 落盘文件定义 | `lib/features/local_learning/domain/learning_models.dart` |
| 回归基线 / 待办处理结论 | `docs/learning-generation-followups.md` |
''';

const List<List<String>> sharedSections = <List<String>>[
  <String>['3.1', '_jsonTemplate', 'json', '结构示例（raw string，所有示例值必须替换）'],
  <String>['3.2', '_securitySection', 'text', '防注入声明'],
  <String>['3.3', '_questionCoverageSection', 'text', '题目覆盖算术清单'],
  <String>['3.4', '_questionFormatSection', 'text', '题目格式硬规则（对齐解码器）'],
  <String>['3.5', '_templateNotice', 'text', '占位示例禁令'],
  <String>['3.6', '_gapCoverageSection', 'text', '窄批次覆盖清点范围'],
];

class _Section {
  const _Section(
    this.number,
    this.title,
    this.systemKey,
    this.userKey,
    this.meta,
    this.note,
  );
  final String number;
  final String title;
  final String systemKey;
  final String userKey;
  final String meta;
  final String note;
}

const List<_Section> _sections = <_Section>[
  _Section(
    '4.1 ①',
    '选词 `wordExtraction()`',
    '_extractionSystem',
    'wordExtraction',
    '触发：`LearningGenerationChunkScheduler._ensureExtraction()` → `generator.extractWordsOnce()`；schema `learning_word_extraction`；输出只含 headword / senseHint / formHint。',
    '要点：只选词不写释义；最多 20 个；headword 必须原形且出现在原文；按原形归一去重（runs/run/ran 视为同一词条）；对照 `generated_headwords` 跳过已生成词；一词多义写 `senseHint`；空清单合法。',
  ),
  _Section(
    '4.2 ②',
    '选词修复 `extractionRepair()`',
    '_extractionRepairSystem',
    'extractionRepair',
    '触发：选词输出未通过 `WordExtractionDecoder`；schema `learning_word_extraction_repair`；刻意独立，不继承分段词条模板。',
    '要点：目标不是重写内容，只消除 `validation_errors` 中每一条；根对象只含 title/description/language/words；不得编造原文没有的词；截断输出需重建完整 JSON。',
  ),
  _Section(
    '4.3 ③',
    '词条核心 `wordCore()`',
    '_wordCoreSystem',
    'wordCore',
    '触发：`generator.generateWordCore()`；schema `learning_word_core`；输出只含 headword、释义、例句、词形，不含 questions 和分段包装字段。',
    '要点：根对象只包含核心字段；`baseForm.text == headword`；其他词形只放 `alternateForms`；senseKey/formKey 使用小写 ASCII。',
  ),
  _Section(
    '4.4 ④',
    '词条核心修复 `wordCoreRepair()`',
    '_wordCoreRepairSystem',
    'wordCoreRepair',
    '触发：词条核心解码格式失败；schema `learning_word_core` 与定向修复提示词；只回灌本地问题、非法输出和原文。',
    '要点：只消除 `<validation_errors>`，不重写正确内容；输出仍是同一份小契约核心 JSON。',
  ),
  _Section(
    '4.5 ⑤',
    '题目批次 `questionBatch()`',
    '_questionSystem',
    'questionBatch',
    '触发：`generator.generateQuestions()` 且没有缺失词形约束；schema `learning_word_questions`；输出根对象只有 questions。',
    '要点：整批题目覆盖所有词形；每题字段完整，formKey 必须来自当前核心词形。',
  ),
  _Section(
    '4.6 ⑥',
    '缺失词形补题 `questionGap()`',
    '_questionGapSystem',
    'questionGap',
    '触发：`targetFormKeys` 非空；schema `learning_word_questions`；`<existing_questions>` 计入整体覆盖。',
    '要点：本次只输出目标 formKey 题目，不重发已有题目，也不为非目标词形生成新题。',
  ),
  _Section(
    '4.7 ⑦',
    '题目批次修复 `questionRepair()`',
    '_questionGapRepairSystem',
    'questionRepair',
    '触发：题目批次或补题输出格式失败；schema `learning_word_questions` 与定向修复提示词。',
    '要点：结合已有题目与目标词形修复非法输出，避免重复和越界题目。',
  ),
  _Section(
    '4.8 ⑧',
    '问题摘要 `wordReview()`（含确认页手动重新校对）',
    '_wordReviewIssueSystem',
    'wordReview',
    '触发：`generator.reviewAssembledWord()`；schema `learning_word_review`；确认页手动重新校对复用同一套问题摘要。',
    '要点：只返回 `verdict` 与固定 `findings`；不得改写词条；格式失败按非致命告警处理。',
  ),
  _Section(
    '4.9 ⑨',
    '草稿修复 `repair()`（多种 target 共用一套 System）',
    '_repairSystem',
    'repair',
    '触发：旧整段/整稿路径校验失败；`ChunkRepairTarget` 决定 schemaName 与是否注入 `current_word`、是否要求恰好一个词。',
    '要点：逐条读错误按 path 修复；输出必须是完整对象而非补丁；输出前逐项自检；补题只能基于 `source_chunk` 和已有词条。选词 target 不走这套，走 ②。',
  ),
  _Section(
    '4.10 ⑩',
    '旧逐词生成 `wordGeneration()`',
    '_wordGenerationSystem',
    'wordGeneration',
    '触发：旧逐词路径 `generator.generateWordDraft()`；schema `learning_word_generation`；当前后台组件流水线不再走此路径。',
    '要点：words 恰好一个且 headword 等于 `target_word.headword`；词义/例句/题目锚定原文与 `senseHint`/`formHint`。',
  ),
  _Section(
    '4.11 ⑪',
    '旧路径·整段生成 `generation()`',
    '_generationSystem',
    'generation',
    '触发：`LearningGenerationService` → `generator.generateDraft()`；schema `learning_chunk_generation`。当前 UI 已不走此路径，代码仍保留。',
    '要点：一次性把整个分段转成完整分段词条 JSON；已生成词表放在 `<agent_state>` 状态栏（不是标签）；模型自行判断要学哪些词和义项。',
  ),
  _Section(
    '4.12 ⑫',
    '旧路径·整稿校对 `review()`',
    '_reviewSystem',
    'review',
    '触发：`generator.reviewDraft()`；schema `learning_chunk_review`；返回 `ReviewedChunkDraft(initial, reviewed)`。',
    '要点：以 `source_chunk` 为依据修订 `initial_draft`；可增删题目，但输出前必须满足题目覆盖；不补充原文没有的事实。',
  ),
];

const String sourceSentence =
    'This is an example sentence. The article gives several useful examples.';

const Map<String, String> userSamples = <String, String>{
  'wordExtraction': r'''<agent_state>
任务：提取分段学习词表
分段：第 1 段
固定学习语言（输出 language 必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<generated_headwords>
- article
</generated_headwords>

请严格按系统指令输出选词结果 JSON。''',
  'extractionRepair': r'''<agent_state>
任务：修复选词 JSON
分段：第 1 段
输出目标：选词结果 JSON（title、description、language、words）
必须修复的错误数：1
固定学习语言（输出 language 必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<validation_errors>
- words[0].headword: 必须是原形（示例）
</validation_errors>

<invalid_output>
{ "title": "示例", "words": [ { "headword": "examples" } ] }
</invalid_output>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

请逐条修复上述错误，只返回修复后的选词结果 JSON，不要遗漏任何错误。''',
  'wordGeneration': r'''<agent_state>
任务：生成单个词条
分段：第 1 段
固定学习语言（输出 language 必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<target_word>
{
  "headword": "example",
  "senseHint": "例子、示例",
  "formHint": "examples"
}
</target_word>

请严格按系统指令只输出恰好一个词条的完整 JSON。''',
  'wordReview': r'''<agent_state>
任务：校对单个词条
分段：第 1 段
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<current_word>
{
  "headword": "example",
  "partOfSpeech": "noun",
  "definitions": ["例子"],
  "examples": [ { "text": "This is an example sentence.", "translation": "这是一个示例句子。" } ],
  "senseKey": "example",
  "baseForm": { "text": "example", "label": "原形" },
  "alternateForms": [ { "key": "examples", "text": "examples", "label": "复数" } ],
  "questions": [
    { "type": "choice", "stem": "“example”最接近哪个意思？", "options": ["例子", "其他"], "answers": ["例子"] },
    { "type": "fill_blank", "stem": "This is an _____ sentence.", "answers": ["example"], "caseSensitive": false, "formKey": "base" },
    { "type": "dictation", "stem": "听写这个单词（原形）。", "answers": ["example"], "caseSensitive": false, "formKey": "base" }
  ]
}
</current_word>

请严格按系统指令只返回问题摘要，不要返回修订后的词条 JSON。''',
  'wordCore': r'''<agent_state>
任务：生成词条核心
分段：第 1 段
固定学习语言（词义和例句语境必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<target_word>
{
  "headword": "example",
  "senseHint": "例子、示例",
  "formHint": "examples"
}
</target_word>

请严格按系统指令只输出词条核心 JSON。''',
  'wordCoreRepair': r'''<agent_state>
任务：修复词条核心 JSON
分段：第 1 段
输出目标：词条核心 JSON
必须修复的错误数：1
固定学习语言（词义和例句语境必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<target_word>
{
  "headword": "example",
  "senseHint": null,
  "formHint": null
}
</target_word>

<validation_errors>
- definitions: Is required.
</validation_errors>

<invalid_output>
{"headword":"example"}
</invalid_output>

请逐条修复上述错误，只返回修复后的词条核心 JSON。''',
  'questionBatch': r'''<agent_state>
任务：生成题目批次
分段：第 1 段
目标词：example
输出目标：题目批次 JSON
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<word_core>
{
  "headword": "example",
  "definitions": ["例子"],
  "senseKey": "example",
  "baseForm": { "text": "example", "label": "原形" },
  "alternateForms": [ { "key": "examples", "text": "examples", "label": "复数" } ]
}
</word_core>

<existing_questions>
（无）
</existing_questions>

请严格按系统指令只输出题目批次 JSON。''',
  'questionGap': r'''<agent_state>
任务：补齐缺失词形题目
分段：第 1 段
目标词：example
输出目标：题目批次 JSON
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<word_core>
{
  "headword": "example",
  "definitions": ["例子"],
  "senseKey": "example",
  "baseForm": { "text": "example", "label": "原形" },
  "alternateForms": [ { "key": "examples", "text": "examples", "label": "复数" } ]
}
</word_core>

<missing_form_keys>
- examples
</missing_form_keys>

<existing_questions>
（无）
</existing_questions>

请只输出 <missing_form_keys> 中的目标 formKey 题目；<existing_questions> 计入整体覆盖，不要重发或生成非目标词形题目。''',
  'questionRepair': r'''<agent_state>
任务：修复题目批次 JSON
分段：第 1 段
目标词：example
输出目标：题目批次 JSON
必须修复的错误数：1
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<word_core>
{
  "headword": "example",
  "definitions": ["例子"],
  "senseKey": "example",
  "baseForm": { "text": "example", "label": "原形" },
  "alternateForms": [ { "key": "examples", "text": "examples", "label": "复数" } ]
}
</word_core>

<missing_form_keys>
- examples
</missing_form_keys>

<existing_questions>
（无）
</existing_questions>

<validation_errors>
- questions[0].stem: fill_blank stem needs underscores
</validation_errors>

<invalid_output>
{"questions":[]}
</invalid_output>

请只输出 <missing_form_keys> 中的目标 formKey 修复题目；<existing_questions> 计入整体覆盖，不要重发或生成非目标词形题目。''',
  'repair': r'''<agent_state>
任务：修复 JSON 格式与结构
输出目标：恰好一个词条的分段词条 JSON
必须修复的错误数：2
固定学习语言（输出 language 必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<current_word>
{
  "headword": "example",
  "definitions": ["例子"],
  "baseForm": { "text": "example", "label": "原形" },
  "alternateForms": [],
  "questions": []
}
</current_word>

<validation_errors>
- words[0].baseForm: 缺失必填字段（示例）
- words[0].questions: 题目数量不满足覆盖要求（示例）
</validation_errors>

<invalid_output>
{ "words": [ { "headword": "example" } ] }
</invalid_output>

请逐条修复上述错误，只返回恰好一个词条的完整 JSON，不要增加其他词条。''',
  'generation': r'''<agent_state>
任务：生成分段学习资料
分段：第 1 段
固定学习语言（输出 language 必须与此一致）：
- code: en; name: 英语; nativeName: English
以下词条已在其他分段生成，本段不要重复生成：
- article
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

请严格按系统指令输出完整的分段词条 JSON。''',
  'review': r'''<agent_state>
任务：校对初次草稿
分段：第 1 段
固定学习语言（输出 language 必须与此一致）：
- code: en; name: 英语; nativeName: English
</agent_state>

<source_chunk>
This is an example sentence. The article gives several useful examples.
</source_chunk>

<initial_draft>
{ "title": "...", "description": "...", "language": { ... }, "words": [ ... ] }
</initial_draft>

请严格按系统指令返回同一分段结构的完整修订版 JSON。''',
};

String buildDocument(Map<String, String> e) {
  final b = StringBuffer();
  b.writeln(headerDoc);
  b.writeln(flowDoc);
  b.writeln(conventionDoc);
  b.writeln(introDoc);
  for (final s in sharedSections) {
    b.writeln('### ' + s[0] + ' `' + s[1] + '` — ' + s[3] + '\n');
    b.writeln('```' + s[2]);
    b.writeln(e[s[1]] ?? ('MISSING ' + s[1]));
    b.writeln('```\n');
  }
  b.writeln('---\n');
  b.writeln('## 4. 按调用顺序：12 套提示词完整原文\n');
  for (final s in _sections) {
    b.writeln('### ' + s.number + ' ' + s.title + '\n');
    b.writeln(s.meta + '\n');
    b.writeln('**System（静态前缀，已展开全部共用片段）**\n');
    b.writeln('```text');
    b.writeln(e[s.systemKey] ?? ('MISSING ' + s.systemKey));
    b.writeln('```\n');
    b.writeln('**User（样例，动态拼接）**\n');
    b.writeln('```text');
    b.writeln(userSamples[s.userKey] ?? ('MISSING ' + s.userKey));
    b.writeln('```\n');
    b.writeln(s.note + '\n');
  }
  b.writeln(footerDoc);
  return b.toString();
}
