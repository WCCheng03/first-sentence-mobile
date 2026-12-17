# 第一句 开发文档

> 本文面向 fork、二次开发和日常维护者，覆盖开发环境要求、项目结构、模块职责、常见修改点、验证与发布。
> 功能介绍与使用说明见 [../README.md](../README.md)。

## 目录

- [开发环境要求](#开发环境要求)
- [快速开始](#快速开始)
- [项目结构](#项目结构)
- [模块职责](#模块职责)
- [开发工作流与代码规范](#开发工作流与代码规范)
- [常见修改点](#常见修改点)
- [关键行为说明](#关键行为说明)
- [数据库与数据迁移](#数据库与数据迁移)
- [测试与 CI](#测试与-ci)
- [打包与签名](#打包与签名)
- [发布检查清单](#发布检查清单)
- [贡献](#贡献)
- [相关文档](#相关文档)

## 开发环境要求

| 项目          | 要求                                        | 说明                                     |
| ----------- | ----------------------------------------- | -------------------------------------- |
| Flutter     | 3.47.2                                    | `flutter --version` 核对                 |
| Dart        | 3.13.2（SDK 约束 `>=3.13.0 <4.0.0`）          | 随 Flutter 提供                           |
| Java        | 17                                        | Android Gradle 构建要求                    |
| Android SDK | API 版本以 `android/app/build.gradle.kts` 为准 | `flutter doctor --android-licenses` 通过 |
| 设备          | Android 真机或模拟器                            | 应用为 Android 优先                         |
| IDE         | Android Studio / VS Code + Flutter 插件     | 可选                                     |

镜像提示 `Flutter assets will be downloaded from https://storage.flutter-io.cn` 来自中国镜像，不是错误。

## 快速开始

```powershell
git clone <your-repo-url>
cd first-sentence-mobile
flutter pub get
flutter run
```

`lib/core/db/app_database.g.dart` 已提交，普通运行、打包**不需要** build_runner；只有修改了 Drift 表定义才需要：

```powershell
dart run build_runner build
```

## 项目结构

```text
first-sentence-mobile/
├── lib/                          # Flutter/Dart 源码
│   ├── main.dart                 # 入口
│   ├── app.dart                  # 根 Widget
│   ├── app_router.dart           # go_router 路由表
│   ├── core/                     # 数据库、诊断、状态、主题、UI 基础组件
│   │   ├── db/                   # Drift 表定义与生成文件（app_database.g.dart 已提交）
│   │   ├── diagnostics/          # 脱敏诊断与有界性能追踪
│   │   └── ui/                   # 加载/空态/错误态等共享组件
│   └── features/
│       ├── home/                 # 首页壳、功能引导、我的
│       ├── local_learning/       # 学习计划、每日队列、判题、统计、资料与数据库快照迁移
│       ├── local_ai/             # 会话、模型配置、角色、MiMo/Fish ASR、MiMo/Fish TTS
│       ├── sentence_practice/    # 独立造句专项：配置、生成、评价、历史与汇总
│       └── learning_generation/  # AI 生成资料、后台任务、恢复与确认导入
├── android/                      # Android 原生工程
│   ├── app/build.gradle.kts      # applicationId / namespace / 签名 / R8
│   ├── app/src/main/             # Manifest、MainActivity、备份与网络规则
│   └── key.properties.example    # release 签名配置模板
├── docs/                         # 项目文档与 JSON Schema
│   ├── README.md                 # 文档导航与同步约定
│   ├── DEVELOPMENT.md            # 本文
│   ├── ai-learning-material-prompts.md
│   ├── learning-generation-followups.md
│   ├── local-ai-context-compression-design.md
│   └── schemas/                  # learning-content / learning-backup Schema
├── scripts/                      # 仓库安全与依赖扫描脚本
├── test/                         # 单元、Widget 与回归测试
├── .github/workflows/ci.yml      # CI
└── pubspec.yaml                  # 依赖与版本号
```

## 模块职责

| 路径                                  | 职责                                               |
| ----------------------------------- | ------------------------------------------------ |
| `lib/core/`                         | Drift 数据库（schema v30）、诊断、性能追踪、状态通知、主题、共享 UI 组件。  |
| `lib/features/home/`                | 首页壳、`/features` 功能引导、`我的` 等入口页面。                 |
| `lib/features/local_learning/`      | 学习计划、每日冻结队列、三题型判题、FSRS 复习、统计、单词发音、资料管理、学习提醒、数据库快照配置迁移。 |
| `lib/features/local_ai/`            | 文本模型配置、流式会话、结构化场景、消息翻译、MiMo/Fish 共用文本角色、独立 MiMo 声音、可切换 MiMo/Fish ASR、Fish TTS、Fish 参考音频配置。 |
| `lib/features/sentence_practice/`   | 独立造句、中译和混合短练习的配置、题目生成、文本评价、重答、跳过、结束、历史与只读汇总。 |
| `lib/features/learning_generation/` | 从 PDF/TXT/Markdown 生成 v4 资料、前台服务、分块任务、加密恢复、确认导入。 |
| `lib/app_router.dart`               | 注册所有页面路由；服务端学习与旧 AI 路由已移除。                       |
| `android/`                          | 打包、权限、签名、备份规则、网络安全配置、R8。                         |
| `docs/schemas/`                     | 学习资料、备份的 JSON Schema。                           |
| `.github/workflows/ci.yml`          | 格式、分析、测试、debug 构建与 release 构建守卫。                 |

## 开发工作流与代码规范

1. 从最新 `main` 切分支（前缀 `codex/` 或团队约定），改动前先跑一遍基线命令确认是绿的。
2. 提交信息用 Conventional Commits；类型和 scope 可保留英文，但提交标题与提交说明正文必须使用中文，例如 `feat(ui): 精简页面说明文案`。
3. Dart 代码遵守仓库根目录 `analysis_options.yaml`（flutter_lints）；提交前格式化。
4. 新增 UI 状态尽量复用 `lib/core/ui/state_views.dart` 的加载 / 空态 / 错误态视图。
5. 任何持久化或诊断输出不得包含 API Key、聊天内容或学习内容；新增存储要确认 Android 备份排除规则仍然覆盖。
6. PR 描述中说明兼容性影响（改了 Drift 表、数据库快照格式、路由或构建脚本时必须写）。
7. 开发阶段的设计、计划、临时日志、审查 diff 和非运行时脚本只保留在本地，不提交到 Git：`.superpowers/`、`docs/superpowers/`、`tool/`、本地词库转换测试入口和生成数据目录均已加入 `.gitignore`。`docs/` 只提交长期有效的用户说明、维护文档和当前支持的 JSON Schema。

### 界面文案与功能说明

- 产品能力解释的唯一集中入口是 `FeatureGuideScreen`（`lib/features/home/presentation/feature_guide_screen.dart`，路由 `/features`）。日常页面不要重复添加功能概览、provider 策略卡片或跨页面操作说明。
- 适合集中到功能说明的内容包括：学习流程、造句专项边界、对话模式、角色适用范围、MiMo / Fish Audio 边界、服务失败策略、提醒优先级、导入后是否自动加入计划、生成临时文件处理和 Key / 数据存储范围。
- 删除、覆盖、权限、网络发送、计费、校验失败和不可逆操作提示必须留在操作现场；不要为了减少页面文字而移走这些会影响当前决策的信息。
- 调整页面文案时同步更新对应 Widget 测试与 `test/features/home/feature_guide_screen_test.dart`：页面测试确认重复说明已移除，功能说明测试确认迁移后的内容仍可找到。

### 文档同步

- 用户可见流程、默认行为或限制变化时，至少同步 `README.md`、`docs/DEVELOPMENT.md` 和 `FeatureGuideScreen` 中受影响的内容。
- 维护方式、目录结构、验证命令、数据库 schema、备份格式或安全边界变化时，必须同步 `docs/DEVELOPMENT.md` 与对应 Schema / 设计文档。
- `docs/ai-learning-material-prompts.md` 是生成文档；修改提示词 Dart 源文件后运行生成器，不要手工维护展开后的提示词正文。
- 文档中的本地链接应指向仓库内仍然存在的文件；移动文档时同时更新 `docs/README.md` 和各入口链接。

### 设计检查工具（可选）

- 项目可使用 Impeccable 做 UI 文案与设计检查：项目级 skill 位于 `.agents/skills/impeccable/`，Codex hook 位于 `.codex/hooks.json`，共享配置和本机 consent 分别位于 `.impeccable/config.json`、`.impeccable/config.local.json`。
- Codex 首次启用 hook 时需要在 `/hooks` 中批准；未批准时不要假定自动检查已经运行。
- 检查状态可运行 `npx impeccable doctor --json`；Windows 下也可运行 `.\.agents\skills\impeccable\scripts\impeccable.cmd hooks status`，并用 `engine-probe` 确认检测引擎可用。
- 检测引擎缓存在用户目录 `~/.impeccable/bin/`，不属于仓库内容。Impeccable 只是补充检查，不能替代 `flutter analyze`、Widget 测试、全量测试和真机 / 模拟器渲染检查。

## 常见修改点

| 想改什么               | 改哪里                                                                          | 说明                                                                             |
| ------------------ | ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| 应用显示名              | `android/app/src/main/AndroidManifest.xml`                                   | `<application android:label="第一句">`。                                         |
| 应用图标               | `android/app/src/main/res/mipmap-*/ic_launcher.png`                          | 替换各密度图标。                                                                       |
| 包名 / applicationId | `android/app/build.gradle.kts`                                               | 同时改 `namespace` 和 `applicationId`。                                             |
| MainActivity 包名    | `android/app/src/main/kotlin/com/langrage/langrage_mobile/MainActivity.kt`   | 目录结构和 `package` 声明一起改。                                                         |
| 版本号                | `pubspec.yaml`                                                               | `version: 1.0.0-rc1+2004`，`+` 后是 build number。不要手改 `android/local.properties`。 |
| 默认模型预设             | `lib/features/local_ai/presentation/widgets/llm_profile_editor_sheet.dart`   | 新增预设、MiMo 地址识别与 MiMo 模型下拉。                                         |
| 语音厂商与后端地址          | `lib/core/ai/cloud_engine_registry.dart`、`cloud_engine_config.dart`、`lib/features/local_ai/data/` | 产品只开放已适配的 MiMo/Fish ASR、MiMo TTS 和 Fish TTS；厂商新增按下方“语音厂商扩展”执行。 |
| 功能说明与页面文案           | `lib/features/home/presentation/feature_guide_screen.dart` 及 `lib/features/*/presentation/` | 功能解释集中到“功能说明”；页面只保留操作、状态、错误和现场必要限制。 |
| 主题与配色              | `lib/core/theme.dart`                                                        | Material 主题。                                                                   |
| 页面与路由              | `lib/app_router.dart`、`lib/features/`                                        | 每个功能一个子目录，页面在 `presentation/`。                                                 |
| 内置资料 / 词表          | `pubspec.yaml` + assets                                                      | 仓库不附带词表；内置资料需自行声明 assets。                                                      |
| 网络与明文策略            | `android/app/src/main/res/xml/network_security_config.xml`                   | 当前允许明文 HTTP（供自托管网关），公开发行建议收紧。                                                  |
| 权限、备份规则            | `AndroidManifest.xml`、`res/xml/backup_rules.xml`、`data_extraction_rules.xml` | 录音、前台服务、通知、云备份排除项。                                                             |
| 学习提醒调度              | `lib/features/local_learning/data/android_learning_reminder_gateway.dart`、`android/app/src/main/kotlin/.../LearningReminder*.kt` | Flutter 决策与原生 AlarmManager 调度；改触发或恢复逻辑时同步更新 Kotlin 单测与 Android 策略测试。 |
| 混淆规则               | `android/app/proguard-rules.pro`                                             | release 启用 R8；新增插件后实测 release 包。                                               |
| CI 流程              | `.github/workflows/ci.yml`                                                   | 格式、分析、测试、构建。                                                                   |

### 语音厂商扩展

ASR 和 TTS 没有统一协议，因此用户端只展示 `CloudBuiltInConfigs.userSelectableVoiceAdapters()` 中的内置厂商。数据库中的自定义语音配置不会自动出现在设置页，也不能通过设置页新增。

接入新厂商时按代码改动处理：

1. 在 `cloud_engine_config.dart` 增加适配器类型和固定内置配置，并加入对应模态的产品目录。
2. 在 `cloud_engine_registry.dart` 实现 `CloudAsrAdapter` 或 `CloudTtsAdapter`，再通过 `CloudEngineRegistry` 的 `asrAdapters` / `ttsAdapters` 注册。
3. 为新适配器补齐客户端、错误映射、凭证边界和 fake HTTP 验收测试；未注册的适配器必须返回配置错误，不能静默回退到 MiMo。

## 关键行为说明

### 本地学习

- 每天分「学习」和「强化」两个阶段：先学当天新词并穿插听写，再复习到期旧词。
- 新词完成条件是累计 3 道非默写题答对，并另外成功完成 1 次 base 形式默写；默写不计入这 3 次普通题进度。
- 连续答错 2 次会同时清空普通题计数和默写通过状态。资料没有 base 默写题时，会话按词头生成临时默写题，避免无法完成。
- 当天队列按本地日期首次加载时冻结，离开再回来可继续，完成后才结算。
- 词条按「语言 + 归一化词头 + `senseKey`」合并；不同 `senseKey` 视为不同义项。
- 每个词至少声明一个 form 且包含 `key: "base"`；题目可带 `formKey` 指向某个词形。
- 判题题型只有三种：`choice`、`fill_blank`、`dictation`；`translation` 题型已移除，旧资料中的翻译题在导入 / 合并时被丢弃。
- 单词发音读取独立的“单词发音”默认 TTS，可使用 MiMo 或 Fish Audio：音频按内容哈希缓存到本地，支持重听、失败重试和主动重新生成；重新生成会绕过缓存并在成功后覆盖，失败时保留原有音频。Android 系统 TTS 桥接已移除。
- 新导入或新生成的资料不会自动加入当前计划，需要用户显式选择。
- 学习资料数据库可以不存题目（`source_words.questions_json = '[]'`）。应用在导入 JSON/SQLite 资料、安装内置资源和外部词库准入时，为没有题目的词条确定性生成 3 题（`choice`、`dictation`、`fill_blank`），生成结果写回本地 `source_words`；已有题目的旧资料原样沿用。
- 生成规则：题干和答案使用归一化显示文本，答案取 headword；干扰项只取同一资料包内的其他词，按规范化释义去重后以 `sha256('$currentCanonicalWordKey\u0000$candidateCanonicalWordKey')` 升序取前 3；没有干扰项时生成 `[正确释义, "以上都不是"]` 的两项选择题。生成题 ID 取 `canonicalQuestionKey`（同形异义词追加词条 key 的 16 位哈希后缀）。
- 生成只发生在最终校验之后、写入事务之前；大批量生成在 isolate 中按 pack 并行，不阻塞 UI isolate。`learning_packs.content_hash` 始终保存生成前的原始包哈希，重复导入空题目原文件仍为 no-op。
- `optionWords` 保存选择题每个选项对应的英文词（正确项为 headword），写入本地 `source_words.questions_json`（非空才输出）、`canonical_questions.option_words_json` 与备份 v10，不进 content JSON schema v4。content codec 只允许仅含 `base` 形式的词条使用空题目，多形式空题目报错。
- 选择题答错时，正确选项显示绿色底/边框，用户选错的选项显示红色底/边框并在下方标注其 `optionWords` 对应英文词；选中下标通过 `AnswerWriteResult.selectedOptionIndex` → `LearningSessionState.lastAnswer` → `AnswerCard.selectedOptionIndex` 传入（答题 loading 阶段会卸载组件）。旧题没有 `optionWords` 时只上色、不显示英文词。

### 学习提醒

- 提醒设置保存在 Drift，默认关闭、默认 20:00；决策规则是「学习未完成优先，其次 AI 对话未完成，全部完成则静默」。
- Android 原生层只保存供 BroadcastReceiver 执行的调度快照：`today` 一次性、`daily` 每日链式，最多两个待处理闹钟。
- 使用 `AlarmManager.setAndAllowWhileIdle()`，不申请 `SCHEDULE_EXACT_ALARM`，也不使用 WorkManager 或常驻服务。
- 通知渠道 `learning_reminders` 或应用通知权限关闭时不安排提醒；Receiver 在投递失败时取消对应槽位。
- 开机、应用升级、系统时间/时区变化会重新计算未来触发点；今日提醒跨过本地午夜后丢弃。
- 点击通知进入 `/home?tab=learning` 或 `/home?tab=ai`，旧 `/session`、`/local-ai` 载荷仍兼容。
- 强制停止或卸载后系统不会恢复本地闹钟；国产 ROM 可能限制划后台后的触发，设置页提供电池优化入口。

### AI 造句专项

- 造句专项使用独立会话、题目和尝试表；不写入 `daily_items`，不进入每日队列、现有统计或学习提醒。
- 配置可复用上次语言、题材、难度和题量，但每道题和每次评价仍在本地数据库中留下明确会话记录。
- 支持造句、中译和混合题型；文字与语音共用可编辑答案框，语音只把 ASR 转写送入评价，不保存录音文件。
- 反馈固定为切题、语法和自然度三段，不生成百分制总分或发音分数；每次作答可无限重答，题目也可跳过或替换。
- 结束后会话和题目变为只读，可从历史重新打开汇总；删除单条或清空历史会删除对应练习数据。

### 学习数据响应式读模型

学习区采用「显式准备命令 + 作用域响应式读模型」的分层，改动前先理解这条边界：

- **准备命令 vs 读模型**：写路径全部是显式命令——`LearningPreparationService.ensureBootstrap()` 只刷新语言目录，`prepareCurrentDay()` 委托 `StudyRepository.loadOrCreateDay()` 保持冻结队列语义；答题、结算由 `LearningSessionController` 完成。读路径全部是 Drift 作用域流：`watchLatestSnapshot(changes: ..., load: ...)`（`lib/core/async/watch_latest_snapshot.dart`）按 `database.tableChanges(...)` 的表集合触发、序列化加载、latest-wins 合并，不允许命令侧手动触发刷新。
- **哪些 Provider 是流，哪些是命令状态**：目录读模型（`learningCurrentPlanProvider`、`learningCatalogLanguagesProvider`、`learningResourceMaterialsProvider`、`learningPlanContextProvider`）、进度读模型（`learningStudyDayProvider`、`learningOverviewProvider`、`learningStatsProvider`、`learningWordDetailProvider`、`learningSettlementProvider`）都是 StreamProvider；`learningHomeReadyProvider` 是 FutureProvider，只在启动追踪和需要首个就绪快照时用 `.future`。`learningSessionProvider`（`LearningSessionController`）、`contentImportProvider`、`backupRestoreProvider` 是 StateNotifier 命令状态，不订阅数据库流。
- **Home 不得加载全量词域**：`learningHomeProvider` 只聚合 plan 上下文、当天冻结队列和 SQL 聚合 overview。全量词表查询 `matchingWordsIncludingMastered` 只允许统计页 `LearningProgressQueries.watchStats` 使用；守卫测试 `one answer does not reload the full plan word scope`（`test/features/local_learning/reactive_learning_sync_test.dart`）保证一次作答期间该调用次数为 0，同时日 / 进度快照正常重发。
- **新增响应式读模型**：查询实现放在 `LearningCatalogQueries`（目录）、`LearningProgressQueries` / `LearningStatsRepository`（统计、详情、结算）或 `StudyRepository.watchDay`（冻结日），必须声明只包含该读模型实际依赖表的 `tableChanges` 集合；Provider 在 `local_learning_providers.dart` 组装，不新增全局 revision 信号。
- **会话例外**：答题期间不持有任何流订阅。`LearningSessionScreen` 只观察 `learningSessionProvider`，进入页面、生命周期恢复或 `appDatabaseProvider` 变化时通过 `ensureCurrentContext()` 显式对账，库变更用 `refreshAfterLibraryChange()`；快照到 UI 的实时刷新只属于 home / 统计 / 详情 / 结算。
- **不通过 `AppDataChangeBus` 做学习失效**：学习响应式更新只来自 Drift `tableChanges`；学习写入不得调用总线，`appDataChangeBusProvider` 只服务学习之外的区域。相关手工失效入口（`learningDataRevisionProvider`、`notifyLearningDataChanged` 等）已删除，不要重新引入。
- **如何验证**：改学习读 / 写路径后至少跑 `flutter test test/features/local_learning/reactive_learning_sync_test.dart -r expanded` 和本地学习相关测试；性能预期是一次作答只触发日 / 进度快照的受限重读（毫秒级、行数受计划规模约束），home 永远不出现全量词域加载。

### AI 生成资料

- 支持 PDF、TXT、Markdown；源文件上限 25 MiB，PDF 最多 500 页 / 1,000,000 提取字符 / 50 个分块。
- 生成前需选择已有学习语言，并显式确认当前文本模型。
- Android 上使用 `dataSync` 前台服务，离开页面或切后台仍可继续。
- 第 0 块串行确定标题与描述，其余最多 5 块并行；仅「请求尚未发出」的连接失败会自动重试一次。
- 每块结果写入 AES-256-GCM 加密任务日志，源文本和草稿不进入 SQLite、备份或导出，API Key 不写入任务文件。
- 进程被杀后可从已完成分块恢复；非活跃 / 就绪数据 30 天后过期。
- 最终合并并校验为 v4 资料，用户在确认页编辑后单事务导入。

### 本地 AI 会话

- 普通会话和结构化会话共用编号；结构化会话先由 LLM 设计场景，失败则不创建会话。
- 新建会话对 MiMo 和 Fish 都要求显式选择角色，并在创建时冻结相同的、与提供商无关的角色快照。
- 新建会话直接读取「AI 对话语音」默认 TTS，不再选择语音服务或语音配置；仍保留本次声音选择。
- 每个会话在创建时固定 `tts_provider`。MiMo 会话另行冻结独立声音快照；Fish 会话保存 `fish_reference_id` 和 `fish_model`。
- 聊天输入为互斥的「文字 / 按住说话」模式；按住时展示全屏录音浮层，松手区域分为「发送语音气泡」「取消」「转成纯文字」。
- 语音气泡保留原始录音并始终显示转写文本；用户录音不会送给 TTS。
- 消息支持按需生成中文翻译，翻译写入 `chat_messages.translation` 持久保存，之后不再重复请求，可展开 / 收起。
- 助手回复按「LLM → 文本清理 → 会话所选 TTS」顺序生成，本地严格有序自动播放。MiMo 使用独立声音快照；Fish 接收生成后清理的朗读文本，并从会话快照读取模型和 `reference_id`。
- 本地历史支持批量删除；删除会话会一并清理其本地音频缓存。
- 对话角色只包含文本人格和结构化风格，同时进入 MiMo 与 Fish 的 LLM 提示词，不包含音色来源、克隆样本、播放速度或音频表演字段。管理入口位于 `AI 服务设置 > 对话角色`。
- MiMo 声音是独立声音库，包含预设复制、文字设计、声音克隆和音频风格；管理入口位于 `AI 服务设置 > 语音服务 > MiMo > 管理声音`，新建 MiMo 会话时的声音选择只影响本次会话，不修改空间默认声音。
- 本次不迁移旧 MiMo 或 Fish 会话的音频表演，也不承诺旧会话兼容新的 TTS 调用语义。旧会话兼容性不能成为重新读取角色 `directorPrompt` 或绕过提供商边界的理由。

### MiMo 与 Fish Audio 语音

- TTS 设置页同时提供「AI 对话语音」和「单词发音」两个独立默认项；升级时旧 TTS 默认会复制到两处，但之后的修改互不影响。
- 语音输入按空间使用一个活动 ASR，可在 MiMo 与 Fish Audio 之间切换；聊天和造句共用该默认。单词发音读取「单词发音」默认 TTS，可使用 MiMo 或 Fish，不复用 AI 对话默认。
- Fish ASR 提供 `transcribe-2-pro`（推荐）和 `transcribe-1-pro`（上一代），界面不显示 Beta，不开放已弃用的 `transcribe-1`。模型随配置保存，录音和同录音重试锁定开始时选择的厂商与模型。
- Fish ASR 固定关闭时间戳、说话人标记和音频事件，并清理残留的 `<|speaker:N|>` 与方括号事件；`transcribe-2-pro` 还关闭 filler/false start 并要求 written 数字格式。Fish ASR 不使用 `keyterms`，不做跨厂商或跨模型自动回退。
- 429、5xx、超时和断网失败可在原界面上传同一条内存录音；成功、取消、新录音、离页或丢弃错误后立即清除。凭证、余额和格式错误不会保留原录音。
- MiMo TTS 的角色台词流程只接收朗读文本和独立声音快照。`audioDirection` 由 `VoiceStyle.instruction` 编译，可包含情绪、语速、口音、声音角色和补充表演说明，但不得包含角色身份、关系、性格、追问或纠错设定。
- Fish Audio 设置包含 API Key、`reference_id` 和六个模型：`s3-pro`、`s3-pro-free`、`s2.1-pro`、`s2.1-pro-free`、`s2-pro`、`drama-3`。`s2.1-*`、`s2-pro`、`drama-3` 在界面中标记为旧版。
- Fish 配置修改只影响后续新建会话。已有 Fish 会话保留创建时快照；已有会话会因当前 Fish Key 被清除而立即失去 Fish TTS 访问。
- Fish TTS 只接收生成后清理的朗读文本，以及会话快照中的模型和 `reference_id`；不读取角色提示词、MiMo 声音快照、`audioDirection` 或克隆样本。
- MiMo 系统提示词使用 `[表演:...]` 协议。Fish Audio 直接使用固定的 18 项英文方括号提示词协议：8 个情绪、5 个表达、3 个声音、2 个停顿；不得输出 MiMo 标记、Markdown、XML-like scoped tags 或 `<|speaker:...|>`。
- Fish 输出只保留精确 allowlist 提示词；其他方括号指令在显示前移除，语音请求会去除不支持的 cue。Fish 返回不可用音频时只做一次去掉 cue 的重试，不会回退到 MiMo。

### 文本模型配置

一个配置 = 协议 + Base URL + 端点路径 + 模型 ID + 可选认证头 + 可选额外头 / 查询参数。认证值模板必须包含 `{{apiKey}}`；认证类额外 header 也保存模板并在请求时替换。额外 query 不允许保存字面量认证信息。当前只能有一个「当前配置」；切换在下一次请求生效，已发出的请求保持原配置。删除当前配置会清空选择，而不是回退到其他配置，因此文本 AI 会保持阻塞直到重新选择。

文本模型支持三种协议：`openai_chat_completions`（OpenAI Chat Completions）、`openai_responses`（OpenAI Responses，预设 `https://api.openai.com/v1` + `responses`，认证 `Bearer {{apiKey}}`）和 `anthropic_messages`（Anthropic Messages）。OpenAI Responses 每次请求显式携带 `store: false`、不发送 `max_output_tokens`，不使用服务端会话状态；「最大输出 token」仅对 Anthropic 启用。

新增或编辑配置的表单顺序是 Base URL → API Key → 获取模型 → 模型 ID。获取模型列表不要求先填写模型 ID；当前地址、端点、认证配置和已填写的高级参数仍需有效，并需要存在新输入的 Key 或可复用的已保存 Key。选择返回项后自动回填模型 ID，也可继续手动输入。编辑已有配置时，只有 Base URL、端点路径和认证配置均未变化才允许复用安全存储中的 Key。

- 每个空间首次进入文本模型设置时，`LlmProviderRepository.ensureBuiltInMimo` 一次性自动创建普通配置卡片「MiMo」：协议 `openai_chat_completions`，Base URL `https://api.xiaomimimo.com/v1`，路径 `chat/completions`，认证 `Authorization: Bearer {{apiKey}}`，模型默认 `mimo-v2.6-flash`。用 `sync_state` 标记记录创建，删除或归档后不再重建；空间没有当前配置时按现有规则成为当前配置。
- 编辑 Base URL 为 MiMo 端点（`https://api.xiaomimimo.com/v1`）的配置时，模型字段显示 `mimo-v2.6-flash`、`mimo-v2.6-pro`、`mimo-v2.6-pro-ultraspeed` 下拉（当前值不在列表时保留为选项），并隐藏「从服务端获取模型」；其他地址仍手动填写模型 ID 并可获取模型。

### 数据与隐私

- 所有学习和 AI 数据都在固定 `guest` 空间；没有登录，也没有账号级隔离。
- API Key 明文只存平台安全存储，不写 Drift 正式表、日志、诊断或聊天记录。
- 文本模型 Key、MiMo 语音 Key、Fish TTS Key 和 Fish ASR Key 使用独立的安全存储键。Fish ASR 可在用户显式勾选时一次性复制 Fish TTS Key，但不建立运行时共享。
- 认证头模板和认证类额外 header 只保存 `{{apiKey}}` 占位符；仓库安全脚本会阻止签名材料和常见密钥模式进入 Git。
- 配置快照覆盖学习资料、语言目录、AI 服务、对话角色和音色参数五类，不包含聊天会话、消息或音频记录。完整配置导入按五类原子合并，本机聊天记录和语音音频保持不变。
- 配置快照的“学习资料”类别包含造句会话、题目和尝试；造句练习不产生录音文件，因此备份只携带文本记录。
- 配置快照导出的文本模型、MiMo 语音、Fish TTS 和 Fish ASR API Key 使用用户口令加密：AES-256-GCM、PBKDF2-HMAC-SHA256、600000 次迭代；导入只接受不超过 1000000 次的信封；口令不进入 Riverpod state，也不写入文件或日志。
- 配置快照导出可选择写入 `langrage_transfer_api_keys` 传输元数据表，保存同一口令加密信封；导入时只从快照读取并解密该信封以恢复平台安全存储，不会在正式数据库中创建或重建该表，旧快照缺少该表时按无密钥处理。
- 克隆声音配置和 `voice_assets` 不进入配置备份，克隆音频文件也不会被读取或打包。导入时保留本机已有克隆声音及其文件；若备份中的默认声音指向被排除的克隆声音，默认指针回退到 `mimo_default`。
- SQLite 数据库为平台文档目录下的 `langrage.sqlite`。
- 本地 AI 文件位于应用支持目录的 `local_ai/spaces/guest/`：`voices/`、`imports/`、`sessions/`。
- 生成任务恢复文件位于 `learning_generation/`，加密、不含 API Key、排除 Android 云备份和设备转移。
- Android 备份规则排除 `local_ai/`、SQLite 数据库和 SharedPreferences。
- 诊断目录只保存时间戳、稳定错误类型、脱敏来源和栈帧，不含错误正文、聊天内容、学习内容或 API Key，最多 40 条，可从 `我的` 导出。
- 性能追踪为有界、脱敏记录（名称、耗时、取消状态、数量 / 体积分桶）；ASR 额外记录厂商、模型、失败类型和可用 HTTP 状态，不含录音、转写、Key、request id 或原始错误文本。
- 临时 ASR 录音只放系统临时目录，识别后删除；被用户选择发送的语音气泡录音会持久化到 `local_ai/spaces/guest/sessions/`，但不会上传给 LLM，也不参与任何导出 / 备份。
- 已有历史和缓存音频可离线浏览回放；生成新回复、合成未缓存音频、预览音色仍需联网。

## 数据库与数据迁移

- Drift / SQLite，schema 当前为 **v30**（`lib/core/db/app_database.dart` 的 `schemaVersion`）。v30 为 `canonical_questions` 新增 `option_words_json` 列（默认 `'[]'`）；旧版 v29 会在导入前拒绝 v30，新版继续支持 v23-v29 迁移。
- 修改表定义的固定流程：
  1. `dart run build_runner build` 重新生成 `app_database.g.dart`；
  2. `schemaVersion` +1；
  3. 在 `onUpgrade` 中为旧库补齐新结构（加列 / 建表），迁移必须**幂等、可重放**——先查表 / 列是否存在再操作；
  4. 同步更新 `test/` 里的 schemaVersion 断言和迁移用例。
- 学习数据历史上经历过 v7 / v10 的不兼容重建（旧表整表重建为空规范 schema），本地 AI、语音、聊天表始终保留行。
- 配置迁移接受带类别清单的 v23-v29 SQLite 配置快照并迁移到 v30；更旧版本、新版本和没有当前清单的旧快照都会在修改配置前被拒绝。旧版 `langrage.all-config`、`learning-backup`、`role-config`、`voice-config` JSON 的解析代码和角色/语音 codec 已移除。
- 学习资料页继续接受 `langrage.learning-content` v3/v4 与 SQLite 资料文件，但它们不属于配置备份路径。content JSON schema 保持 v4；仅含单个 `base` 形式的词条允许空 `questions`（由应用生成），多形式空题目会被拒绝。
- 学习备份当前 schema 为 **v10**（`backup_codec.dart` 的 `LearningBackup.currentSchemaVersion`），读取兼容 v3–v9。v10 在 source pack 增加 `contentHash`（恢复时写回），在题目增加 `optionWords`；v3–v9 旧备份按内容重算哈希且 `optionWords` 为空。
- 完整配置恢复在单个事务中覆盖五项非聊天配置；部分配置恢复只替换清单声明的便携配置，并在本机克隆声音与音频文件之上修复默认指针。
- 导入前会校验角色 JSON、结构化枚举、声音来源、克隆资产引用和配置清单；当前 schema 的损坏数据会让整段导入失败，现有配置保持不变。
- 配置快照密钥信封在最终确认前解密验证，配置恢复后才写回安全存储；错误口令或密文损坏会取消整次恢复，密钥写入失败只报告部分成功。
- 旧 MiMo 或 Fish 会话不执行音频表演迁移；本次不保证旧会话在升级后继续兼容新的 TTS 语义，也不为旧会话增加读取角色提示词的音频回退路径。

## 测试与 CI

本地验证命令：

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test --concurrency=1
flutter build apk --debug
```

CI 在 push 到 `main` 和所有 PR 上运行：

- 仓库安全脚本、格式检查、`flutter analyze`、`flutter test --concurrency=1`；
- Android `testDebugUnitTest` 与安全依赖版本守卫；
- OSV 扫描 Pub 与 Android release runtime 依赖；
- Android debug APK 构建；
- R8 release 构建守卫：临时生成一次性签名密钥，验证 `flutter build apk --release` 和 `apksigner verify`。

测试覆盖规范词合并、词形题目去重、语言与资料匹配、冻结日对账、统计、备份恢复模式、v3/v4 资料兼容、空题目资料导入与内置/外部准入生成、生成题 `optionWords`、备份 v10、答错反馈 UI、文本模型列表获取与表单顺序、模型切换与 Key 隔离、同一角色在 MiMo/Fish 会话中的快照与提示词语义、MiMo `audioDirection`、Fish 提供商边界、克隆声音备份排除、造句专项流程与发音缓存等。端到端测试用会失败的 `ApiClient` 作为「飞行模式」探针，确保学习、造句、结算、统计、导入、导出等路径的业务服务器请求数为 0；造句验收还断言不写 `daily_items`、不访问提醒网关且不遗留录音文件。

MiMo 和 Fish Audio 不需要真实账号才能完成自动化验收。测试通过 fake HTTP adapter、fake gateway 和参数断言验证请求体、模型、`reference_id`、角色上下文与音频方向边界；真实提供商手工会话不属于必需验收项。

## 打包与签名

Debug 包不需要签名配置：

```powershell
flutter build apk --debug
```

`flutter build apk` 默认 `--release`，且 `android/app/build.gradle.kts` 强制要求 `android/key.properties`，缺失即失败，绝不回退 debug 证书。签名配置步骤（生成 keystore → 写 `key.properties` → 构建 → `apksigner verify`）见 [../README.md](../README.md) 的「如何自己打包」一节；`key.properties`、`*.jks`、`*.keystore`、`android/local.properties` 均已 gitignore，不要提交。

发布 APK 推荐执行 `flutter build apk --release --split-per-abi`：默认单包包含三套原生 ABI，体积约为分包后的三倍。Play 商店优先发布 AAB，由商店按设备架构生成安装包。

## 发布检查清单

- [ ] 确认未提交 `android/key.properties`、`*.jks`、`*.keystore`、`android/local.properties`、API Key、用户数据或数据库快照导出文件。
- [ ] 离线备份自己的 upload keystore；不要使用 CI 一次性密钥发布。
- [ ] 修改 `applicationId` / `namespace`、应用名、图标、默认版本号、`MainActivity.kt` 包路径。
- [ ] 检查默认模型地址、MiMo 后端地址、权限、备份规则和 `network_security_config.xml`；公开发行建议 HTTPS。
- [ ] 真机安装 release 包冒烟：学习、角色与声音界面、AI 会话页、发音、导入导出、升级覆盖安装。MiMo/Fish 请求边界由 fake gateway 集成测试覆盖，不要求真实账号。
- [ ] 跑完格式 / analyze / test / CI。
- [ ] 运行 `dart run scripts/check_repository_safety.dart`，确认当前文件和历史均无签名材料或密钥。

## 贡献

欢迎 Issue 和 PR；提交与审查约定见 [../CONTRIBUTING.md](../CONTRIBUTING.md)。提交前至少运行：

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test --concurrency=1
```

如果改动了 Drift 表、路由、数据库快照格式或 Android 签名 / 构建脚本，请在 PR 描述里说明兼容性影响，并补充或更新对应测试。

## 相关文档

- [文档导航](README.md)
- [返回使用说明](../README.md)
- [贡献指南](../CONTRIBUTING.md)
- [安全策略](../SECURITY.md)
- [AI 生成学习资料调用链与提示词全集](ai-learning-material-prompts.md)
- [学习资料生成后续待办与回归基线](learning-generation-followups.md)
- [Local AI 对话上下文压缩设计](local-ai-context-compression-design.md)
- [应用内功能说明源码](../lib/features/home/presentation/feature_guide_screen.dart)
- JSON Schema：[schemas/](schemas/)
  - [learning-content.schema.json](schemas/learning-content.schema.json)
  - [learning-backup.schema.json](schemas/learning-backup.schema.json)
- Android 签名示例：[android/key.properties.example](../android/key.properties.example)
- CI：[.github/workflows/ci.yml](../.github/workflows/ci.yml)
