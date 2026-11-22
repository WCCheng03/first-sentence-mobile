# 学习资料生成：后续待办与回归基线

> 本文由人工维护，不受 `tool/generate_learning_material_prompts.dart` 覆盖。
> 提示词全集见 [ai-learning-material-prompts.md](ai-learning-material-prompts.md)。
> 2026-11-13：提示词优化（去版本标签 + 补齐解码器硬规则）已提交 `5bc79fc`。
> 2026-11-13：本文件登记的 4 项待办全部处理完毕，逐项结论见第 2 节。

## 1. 已落地范围

- 只改发给模型的文本与相关测试断言；**未改** JSON Schema、解码器、题目覆盖数量规则、流水线编排。
- 去掉全部版本标签，固定「分段词条 JSON」/「选词结果 JSON」两个结构名；保留 `schemaVersion` 作为禁止生成的字段黑名单项。
- 补上解码器隐性硬规则：fill_blank 的连续下划线、choice 的选项与答案规则、caseSensitive、键名正则、判重签名；「一般释义题」改为「formKey 为 null 的可作答题」。
- 模板后加占位示例禁令；选词模板补 `"nativeName": null`。
- 新增回归测试遍历 7 套消息，禁止形如 `v` 加数字的标签；新增 Dart 生成器内置同一静态检查。

## 2. 四项待办的处理结果（全部完成）

### (a) Schema 侧 — `required` 全字段与「可选值填 null」→ **结论：保持现状，不放宽**

- 评估依据：`chunk_draft_schema_test.dart` 的 `_expectOpenAiStrict` 明确要求 `required == properties`；OpenAI strict structured outputs 要求所有对象属性必填，可选性只能用 `anyOf [T, null]` 表达。放宽为可省略字段会破坏 provider 契约。
- 补充事实：`ChunkDraftDecoder` 已容忍可选字段缺失或为 `null`，本地组装与修复路径本来就没有这个痛点。
- 落地：结论写入 `chunk_draft_schema.dart` / `word_extraction_schema.dart` 头注释；现有测试继续锁定该契约。**无代码行为改动。**

### (b) 解码器侧 — 语义硬规则下沉到 JSON Schema → **结论：不下沉，改为单点表述 + 可观测**

- 评估依据：`_expectOpenAiStrict` 明确禁止 `pattern`、`minItems`、`maxItems`、`uniqueItems`、`allOf`、`if` 等关键字；`LlmClient` 的 400/422 → JSON-only fallback 说明 provider 拒绝 schema 时会退化成纯文本 JSON，反而降低成功率。`schema leaves semantic question constraints to the decoder` 测试也锁定了这一设计。
- 落地：结论写入两个 schema 的头注释 + 去掉注释里残留的版本字样；语义规则的文字表述已统一为 `_questionFormatSection` 单点片段（多套提示词共用），避免多处漂移；规则执行者仍是 `ChunkDraftDecoder`。
- 配套的 (c) 让「模型违反了哪类规则」变得可观测，后续若某类错误占比过高，再针对性优化提示词，而不是冒险改 provider schema。**无 schema 关键字改动。**

### (c) 流程侧 — 校验错误明细进入 diagnostics → **已实现**

- 新增 `domain/validation_issue_counts.dart`：`ValidationIssueCategory` 固定标签 + `ValidationIssueCounts` 脱敏聚合。只导出类别与计数，**不导出** message、path、源文本或模型输出；未知文案归入 `other`。
- `LearningGenerationTaskSnapshot` 持久化 `validationIssueCounts`；旧快照缺该字段时解码为空计数，无需升 `schemaVersion`。
- `LearningGenerationChunkScheduler` 在每次记录 repair checkpoint 时累计错误类别（累计值随既有 `_persist()` 落盘）。
- `GenerationDiagnosticContext` 输出 4 个扁平白名单键：`validationIssueTotal`、`validationIssueTop`、`validationIssueTopCount`、`validationIssueBreakdown`（最多 3 类、≤40 字符）；`AppDiagnostics.structuredContextKeys` 已放行（`sanitizeStructuredContext` 只接受标量，故不做 map）。
- 测试：`test/features/learning_generation/domain/validation_issue_counts_test.dart` 覆盖分类、累计、序列化兼容、白名单与长度限制。
- 容量：完整生成事件的上下文最多约 25 个键（生命周期 + 11 个调用分类 + 4 个问题计数），故 `AppDiagnostics._maxStructuredContextEntries` 由 24 提到 32；新增回归测试断言完整上下文不会被截断。

### (d) 基线侧 — 错误文案频次分析 → **能力已就绪，实测待一次真实生成**

- `ValidationIssueCounts.sortedByCount` / `topCategory` 提供完整频次排序；诊断里的 `validationIssueBreakdown` 提供现场 top-N。
- 仍无真实生成数据，故第 3 节「改后实测值」留空；跑一次生成后按口径填写即可。

## 3. 当前基线（改前 / 改后）

### 口径定义

- 主指标：**首次解码通过率** ≈ 1 − (各阶段 repair 调用数 ÷ 对应 primary 调用数)，按 `GenerationCallCounts` 的分类分别计算。
- 辅助指标 A：`GenerationDiagnosticContext.failureKind` 中 `invalidJson` 与 `schemaInvalid` 的分布。
- 辅助指标 B（新增）：四个 `validationIssue*` 诊断键，按类别看哪类校验错误触发 repair 最多。
- 硬检查：7 套提示词的 system + user 全文不得匹配 `\bv[0-9]+\b`（回归测试 + 生成器双重保证）。
- 静态基线：`learning_material_prompts_test.dart`、`learning_material_generator_test.dart`、`chunk_draft_decoder_test.dart`、`chunk_draft_schema_test.dart`、`validation_issue_counts_test.dart` 覆盖的解码成功/失败形状。

### 改前

- **仓库内不存在可直接读取的历史失败率数据**。
- 重要澄清：`validation.log` 是 `tool/validate_learning_content_dir.dart` 对 558 个预置词典 JSON 资产的本地批量校验输出（`failures=0`），**与 LLM 生成无关，不得用于本功能的基线**。
- 实测值：未采集（需一次真实模型生成，凭据不在仓库内）。

### 改后

- 实测值：**待填**。请在一次真实生成后按上面口径记录 `generationCalls` / `generationRepairCalls` / `extractionCalls` / `extractionRepairCalls` / `wordGeneration*` / `review*` 各分类计数，并连同 `validationIssueBreakdown` 一起写入此处。
- 已验证：`test/features/learning_generation` 全套通过；生成器零退出；7 个 System 块与源码展开结果逐字一致。

## 4. 已知边界

- 其余源码文件（如 `app_database.dart` 的 `learningV3ResetNoticeKey`、`learning_backup_service.dart` 的备份版本注释）中仍有历史版本命名，它们是**内部数据迁移契约**，不是发给模型的文本，未改动；版本字面回归检查只覆盖「模型输入」。
- 提示词文档是生成物，改提示词请改 `lib/features/learning_generation/domain/learning_material_prompts.dart` 后重新运行生成器。
- 诊断只输出类别与计数，不输出错误文案本身；如需按具体 message 做更细的分析，应在本机用 `ChunkRepairCheckpoint.errors` 离线处理，不要将其加入导出包。