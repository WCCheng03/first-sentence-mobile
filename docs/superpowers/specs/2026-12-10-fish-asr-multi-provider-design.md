# Fish Audio ASR 多厂商切换设计

- 日期：2026-12-10
- 状态：待批准
- 范围：语音输入 ASR、每空间默认厂商、Fish 模型选择

## 1. 意图

把语音识别从“产品只开放 MiMo”扩展为可按空间切换的 MiMo / Fish
Audio 多厂商能力。用户在语音识别设置中显式选择默认厂商；Fish 配置还
可以选择 `transcribe-2-pro` 或 `transcribe-1-pro`。下一次录音使用当时
选中的厂商和模型，已经开始或正在上传的录音继续使用开始时锁定的配置。

切换不是自动回退，也不会把同一条录音秘密上传给第二个厂商或第二个模型。

## 2. 已确认的决策

1. 采用全局单选：每个空间只有一个活动 ASR 厂商。
2. 聊天语音输入和造句语音输入共用一个 ASR 默认。
3. 不做 MiMo/Fish 主备或自动回退。
4. Fish 作为第二个内置 ASR 厂商，与 MiMo 并存。
5. Fish 提供两个模型选项：
   - `transcribe-2-pro`，默认、推荐
   - `transcribe-1-pro`，上一代
6. 不提供已弃用、将在 2026-12-31 退役的 `transcribe-1`。
7. 模型随 Fish ASR 配置保存；录音开始时冻结模型，切换只影响后续录音。
8. 模型失败时不自动切换到另一个 Fish 模型。
9. 产品界面不标注 Beta，设置卡片和授权框均不显示 Beta。
10. 新空间仍默认启用 MiMo；用户可以停用全部 ASR。
11. 保存 Fish 配置等同于“保存并设为默认”，不提供“只保存不切换”。
12. 不增加 Fish 连接测试按钮。
13. Fish ASR 与 Fish TTS 凭证槽独立；已有 Fish TTS Key 时可显式一次性
    复制或覆盖。
14. 可重试错误保留刚录下的音频，并由用户手动重传给同一个锁定厂商和模型。
15. Fish 配置和加密 Key 都进入配置快照。
16. 数据库 schema 升至 28，用于阻止旧版应用导入含 `fish_asr` 的新版快照。

## 3. 目标

- `语音识别` 设置页同时显示 MiMo 语音识别和 Fish Audio 语音识别。
- 每个空间只有一个活动 ASR 配置，可以是 MiMo、Fish 或未启用。
- Fish 编辑器允许选择两个 Pro 模型，并显示当前选择。
- Fish 配置保存后立即成为默认；已有配置之间通过卡片按钮切换。
- 语音输入、造句语音输入、上传前接收方确认和临时 WAV 清理继续共用现有
  单一流程，不增加 Fish 专用主流程。
- Fish 返回适合直接使用的单一文本，不带说话人标记、时间戳或音频事件。
- 新配置和凭证沿用现有的安全存储、配置导出和数据库快照边界。
- Fish BETA 服务的稳定性可通过不含敏感内容的本地诊断观察。

## 4. 非目标

- 不实现流式、WebSocket 或实时字幕。
- 不实现说话人分离、时间戳、关键词提示或 `transcribe-1`。
- 不实现 MiMo 与 Fish、或两个 Fish 模型之间的主备关系、自动重试或结果
  择优。
- 不增加录音中的厂商或模型下拉框。
- 不改变录音编码。当前仍使用 16 kHz、单声道 WAV，最长 120 秒。
- 不把 Fish TTS 和 Fish ASR 合并成一个凭证生命周期。
- 不保存每条消息的 ASR 厂商或模型来源，也不在消息气泡展示。
- 不实现 Fish `keyterms`。
- 不提供 Fish 连接测试。

## 5. 防目标

- 不允许同一条录音在用户不知情时上传给两个厂商或两个模型。
- 不允许未选择过的 Fish 模型被自动使用。
- 不允许 Fish 模型值拼写错误后静默落到 `transcribe-1`。
- 不允许在活动 ASR 配置失效时静默切回 MiMo。
- 不允许把 API Key、录音字节或完整转写写入日志、数据库明文或配置快照。
- 不允许 `<|speaker:N|>` 或 `[高兴]` 一类标记进入最终转写。
- 不允许通过数据库中的未知适配器让新厂商出现在产品设置页。
- 不允许重试时因为用户中途修改设置而换到另一个厂商或模型。

## 6. 现有基础与接口约束

现有架构已经有 `CloudAdapterType`、内置配置、活动 ASR 槽、
`CloudAsrAdapter`、`VoiceAsrSessionResolver` 和按端点保存的上传授权。
数据库的 `voice_provider_profiles` 已同时服务 ASR/TTS，本次只提升 schema
版本作为快照兼容边界，不增加表或业务列。

Fish 官方接口的关键约束：

- `POST https://api.fish.audio/v1/asr`
- `Authorization: Bearer <API_KEY>`
- 模型必须放在精确匹配的 `model` HTTP 头中
- `multipart/form-data`，字段 `audio` 为音频文件
- 单请求同步返回
- 成功响应主要读取 JSON `text`
- 模型错误按 HTTP 状态和 `code` 分类；平台错误可能只有
  `status`、`message`
- 默认响应可能包含说话人标记和音频事件，因此请求必须显式关闭

项目的录音上限是 120 秒，单声道 WAV 约 3.8 MiB。本次不引入 MessagePack。

## 7. 方案比较

### A. 全局单选，已选择

设置页维护一个活动 ASR；Fish 内部再选择一个模型。Fish 作为内置配置加入
现有适配器和活动槽。切换只影响下一次录音，录音开始后锁定快照。

优点：

- 与现有“录音上传目标”模型一致。
- 上传授权、Provider 标签、失败处理和测试可以继续共用。
- 用户明确知道当前音频会发给谁。
- 厂商和 Fish 模型都可以显式选择，但不增加录音操作步骤。

代价：

- 比较厂商或模型时，需要进入设置切换。
- Fish 故障时用户需要手动重试或切换。

### B. 主备加自动回退

用户选择主服务和备用服务，失败时自动上传给另一家。没有选择。因为一段
录音可能在用户只确认过一个接收方后又被发送到第二个地址，授权、费用、
延迟和失败归因都会变复杂。

### C. 每次录音时临时切换

在麦克风区域增加每次录音的厂商或模型选择器。没有选择。若用户只是长期
选择一组配置，这会增加误触和界面拥挤。

## 8. 总体设计

### 8.1 厂商、模型与内置配置

新增：

- `CloudAdapterType.fishAsr`，wire 值为 `fish_asr`
- `CloudBuiltInConfigs.fishAsrId = 'builtin-fish-asr'`
- `CloudBuiltInConfigs.fishAsrEndpoint`：
  `https://api.fish.audio/v1/asr`
- `CloudBuiltInConfigs.fishAsr(space, model:)`：
  - 显示名：`Fish Audio 语音识别`
  - 默认模型：`transcribe-2-pro`
  - 鉴权：`Authorization: Bearer {{apiKey}}`

新增 Fish 模型枚举或等价受控类型：

- `transcribe2Pro`：wire 为 `transcribe-2-pro`
- `transcribe1Pro`：wire 为 `transcribe-1-pro`

模型存入现有 `modelName` 字段。不得在 UI 或运行时接受
`transcribe-1`。

`userSelectableAsrAdapters` 改为 MiMo、Fish 的顺序。
`voiceProviderId` 和 `isBuiltInVoiceConfig` 必须识别 `fishAsr`。

`CloudEngineRegistry` 注册 `_FishAsrAdapter`。适配器从快照读取 Key、模型
和地址，调用新的 `FishAsrClient`。现有 `AsrEngine` 接口保持
`Future<String>`，不从响应扩展富结果。

### 8.2 内置配置与活动选择

`CloudConfigRepository.ensureBuiltIns` 同时确保 MiMo ASR、Fish ASR、
MiMo TTS、Fish TTS 存在。

活动 ASR 行为：

- 全新空间仍默认启用 MiMo。
- 已有空间的 MiMo 或 Fish 活动选择保持不变。
- 新增 Fish 配置本身不会改变当前默认厂商。
- 首次创建 Fish ASR 配置时使用 `transcribe-2-pro`；后续
  `ensureBuiltIns` 只刷新厂商元数据，不得把用户已选的
  `transcribe-1-pro` 重置为默认模型。
- 活动 ID 只接受 `builtin-mimo-asr` 和 `builtin-fish-asr`。
- 遇到其他旧活动 ID 时继续按现有策略清除，不静默映射到 Fish。
- 保存 Fish ASR 配置后立即设为默认；已有配置之间通过卡片切换。
- “停用默认”会清除活动 ASR，使下一次语音输入提示去设置。
- 活动 Fish 配置缺少 Key 时保持选中，不自动停用或切回 MiMo。

`AppDatabase.schemaVersion` 从 27 升到 28。27→28 迁移不改变表结构，只建立
可被旧版识别的版本门槛。现有 v23-v27 快照仍由新版应用迁移并导入。

### 8.3 Fish 请求

新增 `lib/features/local_ai/data/fish_asr_client.dart`，不要复用
`OpenAiTranscriptionClient`，因为 Fish 的模型位置、字段和错误协议不同。

所有模型共同发送：

- `FormData`
- `audio`：录音字节，WAV 使用 `.wav` 文件名
- `language`：仅在语言不是空值或 `auto` 时发送
- `ignore_timestamps=true`
- `diarize=false`
- `tag_audio_events=false`
- 不发送 `keyterms`
- 不把 `model` 放进表单

`transcribe-2-pro` 额外发送：

- `verbatim=false`
- `text_format=written`

`transcribe-1-pro` 不发送不支持的 `verbatim`、`text_format` 或
`keyterms`。用户选择该模型时接受其文本清理和数字格式控制弱于
`transcribe-2-pro`。

HTTP 头：

- 使用快照鉴权头
- `model` 使用当前配置中的精确模型 wire 值

模型值必须在发请求前通过受控类型精确验证。若配置中的值不是
`transcribe-2-pro` 或 `transcribe-1-pro`，直接返回配置错误，避免 Fish
对拼写错误静默按 `transcribe-1` 计费和处理。

当前录音器只产生 `audio/wav`。客户端可提供 WAV、MP3、AAC/M4A、FLAC、
Ogg、WebM、MOV 的文件名映射，但本功能只依赖 WAV 路径完成验收。

响应：

- 仅接受 2xx JSON
- 读取 `text`
- 空文本或清理后为空视为“没有识别到语音”
- 不解析或保存 `duration`、`segments`、`language`、`request_id`
- 不把服务端原始 `message` 直接展示给用户

超时：

- 继续使用可取消的 Dio 请求
- Fish ASR 单次请求覆盖为 3 分钟接收超时
- 应用层 120 秒录音上限和用户取消仍然优先

### 8.4 转写清理

所有 Fish 模型返回文本都必须经过统一清理：

1. 去掉形如 `<|speaker:0|>` 的精确说话人标记。
2. 去掉方括号音频事件片段，例如 `[高兴]`、`[laughter]`。
3. 合并多余空白并去掉首尾空白。
4. 清理后为空时返回“没有识别到语音”。

清理规则由 Fish 客户端集中负责，调用方不再按厂商分支处理。

### 8.5 错误与手动重试

Fish 客户端统一抛出 `CloudEngineException`，由现有 ASR 注册层保留
Provider 标签并传递安全文本。

| 条件 | CloudFailureKind | 用户提示与动作 |
| - | - | - |
| 401 / 403 | `unauthorized` | 检查 Fish Audio API Key，进入设置 |
| 402 | `configuration` | 余额不足，请充值或切换服务，进入设置 |
| 429 | `rateLimited` | 请求被限流，可重传原录音 |
| 5xx / 503 | `server` | Fish 暂时不可用，可重传原录音 |
| 连接、发送或接收超时 | `network` | 检查网络，可重传原录音 |
| 用户取消 | `cancelled` | 已取消，丢弃录音 |
| `audio_too_short` / `invalid_audio` | `invalidResponse` | 重新录音 |
| `audio_too_long` / 413 | `invalidResponse` | 缩短后重新录音 |
| `invalid_parameter` / 415 | `configuration` | 配置或录音格式无效，进入设置 |
| 其他 4xx | `invalidResponse` | 无法解析 Fish 返回内容，重新录音 |

不要将 Fish 原始错误文本拼入 `safeMessage`，也不展示 `request_id`。

客户端不自动重试。对 429、5xx、超时和断网，`VoiceInputController` 保留
当前录音字节、当前 `VoiceAsrSession` 和当前模型，并提供“重试上传”动作。
重试只向原厂商和原模型重发，不重新录音，也不重新解析设置。

录音字节的保留边界：

- 只在当前可重试错误期间保存在内存。
- 重试成功、取消、开始新录音、离开页面或丢弃错误时立即清除。
- 不写入临时文件、数据库或配置快照。
- 凭证错误、余额不足和其他不可重试错误不保留同一录音。

### 8.6 凭证

现有 `CloudCredentialStore` 按 `space + modality + configId` 保存凭证。
Fish ASR 使用自己的 ASR 槽，不直接读取 Fish TTS 槽。

新增一个受控复制操作：

- 仅允许同空间内置 Fish TTS → 内置 Fish ASR
- 监听或查询本机是否已有 Fish TTS Key，不要求它是 TTS 默认
- 只读取一次源凭证，并写入目标凭证槽
- 不创建运行时别名
- 不在 UI、日志或 state 中保留 Key 明文

设置页 Fish ASR 编辑器的行为：

- 没有 Fish ASR Key、但已保存 Fish TTS Key 时，显示
  `复制当前 Fish Audio TTS Key`
- 已有 Fish ASR Key 时，显示
  `用当前 Fish Audio TTS Key 覆盖 ASR Key`
- 用户填写新 Key 时，新 Key 优先，忽略复制选项
- 如果既没有 Fish ASR Key、没有新 Key，也没有勾选复制，则保存失败
- 复制或覆盖必须由用户主动勾选
- 复制是一次性的；之后修改 Fish TTS Key 不会自动更新 Fish ASR Key

这样可以避免跨模态隐式读取，同时不强迫已有 Fish 用户重复输入同一账户
的 Key。

### 8.7 语音输入、模型锁定与授权

继续使用 `ActiveCloudAsrSessionResolver`：

1. 按住麦克风时读取当前活动 ASR。
2. 将其转换为不可变 `CloudEngineSnapshot`。
3. 快照已经包含 Fish 模型。
4. 在开始录音前锁定该快照和引擎。
5. 根据配置的 `/v1/asr` 地址显示接收方授权。
6. 请求和手动重试只使用锁定引擎。

因此：

- 录音期间或错误重试期间切换厂商或模型不会改变上传目标。
- 同一 Fish 端点更换模型时不需要重新授权。
- Fish ASR 首次上传仍显示 Fish 接收方和准确地址。
- 授权按端点记录；MiMo 和 Fish 的授权互不继承。
- 删除 Fish ASR Key 后，现有 Fish 活动配置不会回退到 MiMo。

结果落点保持现有行为：

- 聊天页收到文本转写后直接作为用户消息发送。
- 造句练习页收到文本转写后填入可编辑答案框。
- 语音气泡投递仍保存原有录音并发送转写。

### 8.8 界面

`语音识别` 设置页保持现有结构，仅扩充内容。文字示意：

```text
语音识别

录音上传目标
下次开始录音时生效；录音期间切换不会改变本次上传地址。
当前版本提供 MiMo 和 Fish Audio。
默认：Fish Audio 语音识别                   [停用默认]

[MiMo 语音识别]
MiMo ASR · mimo-v2.5-asr
API 凭证已保存在本机安全存储
[设为默认] [更新凭证]

[Fish Audio 语音识别]
Fish Audio · transcribe-2-pro
API 凭证已保存在本机安全存储
[设为默认] [更新凭证]
```

Fish 编辑器：

```text
配置 Fish Audio 语音识别
Fish Audio

模型
[transcribe-2-pro（推荐）       v]
  transcribe-1-pro（上一代）

API Key                       [隐藏输入]
留空时复用当前 Fish ASR 凭证。

[ ] 复制当前 Fish Audio TTS Key
    或：用当前 Fish TTS Key 覆盖 ASR Key

选择 transcribe-1-pro 时，文本清理和数字格式控制弱于推荐模型。

[取消]                         [保存并设为默认]
```

要求：

- 不增加模型下拉框之外的录音控件。
- 不显示 Beta 标记。
- 不提供连接测试。
- 模型选择器只出现两个 Pro 模型。
- 默认选中 `transcribe-2-pro`。
- 设置页复用现有卡片和编辑器组件，不新增视觉体系。

### 8.9 诊断

为 ASR 请求增加不含敏感内容的本地性能/失败记录：

- 厂商和 adapter wire
- 模型
- 成功或失败
- 总耗时
- `CloudFailureKind`
- 可用的 HTTP 状态码

禁止记录：

- 录音字节、转写、API Key
- Fish 原始错误 message
- `request_id`

诊断不保存每条聊天消息的厂商来源，也不改变消息表。

### 8.10 配置导出与恢复

现有配置迁移代码遍历 ASR/TTS 的所有云配置，Fish ASR 配置和凭证进入
`aiServices` 配置及 `cloudCredentials` 加密信封。

schema 兼容：

- 新应用导出 schema 28。
- 旧 schema 27 应用看到更高的 `user_version` 后在导入前明确拒绝。
- 新应用继续支持 v23-v27 的现有迁移范围。
- 不支持新 `fish_asr` 的旧版应用不得接受后静默降级。

恢复行为：

- Fish 模型从快照恢复。
- Fish ASR Key 从加密信封恢复。
- 如果用户选择不恢复 Key，活动 Fish 配置仍保持选中，下一次语音输入
  显示缺少凭证并引导去设置。
- 旧版明文 Fish TTS 字段只能迁移到 Fish TTS，不自动迁移到 Fish ASR。

## 9. 实施边界

预计触及：

- `lib/core/db/app_database.dart`
- `lib/core/ai/cloud_engine_config.dart`
- `lib/core/ai/cloud_engine_registry.dart`
- `lib/core/ai/cloud_config_repository.dart`
- `lib/core/ai/cloud_credential_store.dart`
- 新增 `lib/features/local_ai/data/fish_asr_client.dart`
- `lib/features/local_ai/application/voice_input_controller.dart`
- `lib/features/local_ai/application/local_ai_providers.dart`
- `lib/features/local_ai/application/cloud_voice_settings_controller.dart`
- `lib/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart`
- 语音授权和无障碍相关文案
- `docs/DEVELOPMENT.md`
- 对应 database/core/local_ai 测试

不需要改变：

- SQLite 表结构或业务列
- `AsrEngine` 公共方法签名
- 聊天、造句评价或 LLM 调用协议
- 配置快照的加密格式

`VoiceInputController` 需要为“重传原录音”增加保留和动作状态；这是本次
唯一需要扩展的语音主流程。

## 10. 测试策略

### 客户端与模型

- 请求 URL、Bearer 头和精确 `model` 头
- `model` 不在 multipart 表单中
- 两个模型都能发送并通过受控类型解析
- `transcribe-2-pro` 发送 `verbatim=false`、`text_format=written`
- `transcribe-1-pro` 不发送三个 2-pro 专属字段
- `transcribe-1` 和未知值在发请求前返回配置错误
- 音频字段存在并使用正确文件名和 MIME
- 固定关闭说话人、时间戳和事件
- 有语言提示时发送；`auto`/空值时不发送
- 成功解析 `text`
- 说话人标记和方括号事件被清理
- 空文本、清理后空文本、畸形 JSON 和非 2xx 状态映射
- 401、402、413、429、5xx、超时、取消和 Fish `code` 分支

### 配置与注册

- 四个内置语音配置都存在
- 旧用户 MiMo 活动选择不变
- Fish 活动选择和模型经过 `ensureBuiltIns` 后仍保留
- 活动 ID 未知时清除，不切到 MiMo 或 Fish
- Fish ASR 和 Fish TTS ID、wire 值、模型、端点互不混淆
- 注册表通过 Fish 快照读取凭证并调用 Fish 客户端
- Fish 失败不返回 MiMo 或另一个 Fish 模型结果

### 凭证与设置

- Fish ASR 和 Fish TTS 凭证槽独立
- 未勾选复制时不会读取或写入 Fish TTS Key
- 已保存但未设为默认的 Fish TTS Key 也可复制
- 勾选复制时只写目标 ASR 槽
- 已有 ASR Key 时显式覆盖，不自动覆盖
- 新输入 Key 优先于复制选项
- 修改 Fish TTS Key 不改变 Fish ASR Key
- 设置页显示两个 ASR 卡片和两个 Fish 模型选项
- 不显示 Beta 或连接测试入口
- 保存 Fish 配置后成为默认；停用后语音入口显示缺少配置
- 缺少 Key 的活动 Fish 配置保持选中

### 语音流程与界面

- 开始录音后切换厂商或模型，本次仍使用锁定快照
- 同一 Fish 端点更换模型不会再次显示接收方授权
- MiMo 的授权不会自动授权 Fish
- 429、5xx、网络错误可以重传原录音和原模型
- 重试不会读取新设置或切换厂商
- 凭证、余额和格式错误不保留原录音
- 成功、取消、新录音、离页和丢弃错误都会清空重试录音
- 聊天文本转写自动发送；造句文本转写进入可编辑答案框
- 文字投递不保留录音，语音投递只保留原有气泡音频

### 快照与迁移

- 27→28 迁移不改变表结构，并保留数据
- v23-v27 快照仍可迁移导入
- 含 `fish_asr` 的 v28 快照可导入 v28
- 旧版 v27 在任何配置写入前拒绝 v28
- Fish 模型和 Fish ASR Key 可以随配置快照往返
- 跳过 Key 恢复时活动 Fish 配置保持选中
- Fish TTS 旧字段不会迁移成 Fish ASR Key

### 回归

- 现有 MiMo、Fish TTS、LLM、单词发音和备份测试全部保持通过
- 诊断测试确认不记录录音、转写、Key、request id 或原始错误文本
- `flutter analyze` 和仓库规定的完整测试命令通过

## 11. 风险与取舍

- Fish ASR 官方仍将其描述为 BETA，但产品按已确认决策不显示 Beta 标记。
  因此适配层必须隔离服务失败，且诊断需要支持后续判断稳定性。
- `transcribe-1-pro` 无法通过接口去除 filler 和 false start，两个模型
  的转写清理程度不会完全一致。编辑器必须明确说明。
- 模型头拼写错误不会报错，而会静默落到旧模型。严格受控类型和测试是
  必要的安全边界。
- 不做自动回退意味着 Fish 或所选模型故障时用户会看到失败。这是为了
  保持上传目标、授权和费用可预测所接受的代价。
- 同录音重试需要在内存中短暂保留敏感音频。通过离页清除、不留盘和不进
  日志限制暴露面。
- Fish ASR Key 复制是一次性的，用户修改 TTS Key 后可能需要重新覆盖。
  这避免跨模态隐式凭证依赖。
- schema 28 会让旧版拒绝所有新版快照。这是防止部分恢复和未知适配器
  写入的明确兼容边界。

## 12. 留给实现者的决定

- Fish 请求的具体文件名策略可以使用现有 MIME 映射表；不得改变录音 MIME。
- 设置页复用现有卡片和编辑器组件，不新增视觉体系。
- 本地诊断接入现有 performance tracker 的具体事件命名和计时位置。
- 手动重试状态在现有 `VoiceInputFailureAction` 上增加明确动作，还是引入
  等价状态字段；不得破坏已有设置跳转。
- 方括号事件清理使用集中、可测试的规则；不得在聊天、造句等调用方重复实现。

## 13. 完成标准

- 用户可以在同一空间内显式切换 MiMo / Fish ASR。
- 用户可以在 Fish 设置中选择两个 Pro 模型，默认推荐模型。
- 切换只影响下一次录音；当前录音和重试锁定原厂商及模型。
- 不自动跨厂商或跨模型回退。
- Fish 上传使用正确模型头、多部分表单和固定清理字段。
- Fish 文本是干净的单一转写。
- 凭证、授权、诊断、配置导出和失败边界符合现有安全模型。
- v27 应用安全拒绝 v28 快照；新版继续导入 v23-v27 快照。
- 新行为由 fake HTTP 和 fake gateway 自动化测试覆盖，不要求真实账号。
