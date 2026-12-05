# 第一句

> 一个本地优先、可自带模型的 Android/Flutter 语言学习客户端。
>
> An offline-first, bring-your-own-model language-learning Flutter app for Android.

第一句把「背单词、复习、口语对话、AI 生成学习资料」放在设备本地完成。它不需要登录，也没有业务服务器；学习内容、计划、进度、统计、对话和缓存音频都存在本机。只有你主动配置的文本模型对话、AI 生成资料，以及语音能力会联网。学习、判题、FSRS 排程、统计、导入导出和备份都不经过业务服务器。

它适合：

- 想完全掌控学习资料和 API Key 的人；
- 想用任意 OpenAI / Anthropic 兼容端点，包括自托管网关的人；
- 想 fork 后改成自己的品牌、包名、词表和默认模型的人；
- 重视离线可用、本地数据、可导出备份的人。

它不提供：

- 账号体系、云同步、内容商店；
- 内置免费 API Key 或默认在线模型；
- 开箱即用的官方课程：首次安装时学习库是空的。

> 项目结构、开发环境要求、模块职责、常见修改点、迁移规范、CI 与贡献指南见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。
>
> 可直接导入的学习资料与 SQLite 词库见 [sqlite-lean 资源仓库](https://github.com/WCCheng03/sqlite-lean)。

## 目录

- [项目简介](#项目简介)
- [核心能力](#核心能力)
- [快速开始](#快速开始)
- [怎么使用](#怎么使用)
- [常见问题](#常见问题)
- [文档](#文档)
- [许可证](#许可证)

## 项目简介

这是一个 **Android 优先** 的 Flutter 应用。代码里保留了少量跨平台适配，但当前发布、签名和 CI 验证都围绕 Android APK / AAB。

应用内有三条主线：

1. **本地学习**：导入或生成学习资料，配置一个学习计划，按天完成新词学习和旧词复习。
2. **本地 AI**：用自己配置的模型做流式对话、结构化口语场景、MiMo 语音输入，以及按会话选择的 MiMo / Fish Audio TTS 朗读。
3. **数据管理**：把资料、进度、模型配置、角色、语音偏好等导出成数据库快照，再在另一台设备导入。

所有数据默认放在固定的 `guest` 空间，没有登录，也没有账号隔离。API Key 只存在平台安全存储里，不写进代码、正式数据库表、日志或诊断文件；导出的快照可额外携带加密密钥信封。

## 核心能力

- **单一本地学习计划**：按学习语言 + 一个或多个资料范围组织，每天新词数可设为 1–100。
- **规范化词库**：同一语言、归一化词头、`senseKey` 的词会合并为一个规范词，共享卡片和进度。
- **每日冻结队列**：当天队列首次加载后冻结，离开再回来可继续；结算、统计、复习事件都从本地数据推导。
- **三种自动判题题型**：`choice`、`fill_blank`、`dictation`（翻译题已移除）。
- **新词双重完成条件**：累计 3 道非默写题答对，并另外完成 1 次 base 形式默写。
- **FSRS 复习排程**：复习、重学、统计都在本机完成。
- **单词发音**：学习页点击即可用 MiMo TTS 朗读单词发音，音频按内容哈希本地缓存，带加载与重试状态。
- **性能诊断**：关键学习与会话路径内置有界、脱敏的性能追踪。
- **AI 生成学习资料**：从本地 PDF / TXT / Markdown 生成 v4 资料，Android 前台服务保活，分块并行、加密断点恢复、确认后单事务导入。
- **本地 AI 会话**：OpenAI Chat Completions / Anthropic Messages 文本模型配置、流式回复；每个新对话固定选择 MiMo 或 Fish Audio 语音服务；消息可按需生成并持久保存中文翻译，本地历史支持批量删除。
- **语音能力**：MiMo ASR 按住说话；MiMo 角色音色或 Fish Audio 参考音频自动朗读；MiMo 预设/文本设计/克隆音色；文字同步高亮。MiMo 与 Fish 的声音管理和新建对话选择使用同一套卡片、状态、试听与操作布局。
- **数据库快照迁移**：一个 `.sqlite` 快照包含资料、进度、AI 配置、API Key、角色、语音、语言目录和聊天记录；支持整库/部分类别导出与用户口令加密的密钥信封。
- **学习提醒**：每天在设定时间提醒未完成的学习任务或 AI 对话；Android 使用系统 AlarmManager 调度，不申请精确闹钟权限。
- **集中功能说明**：学习、AI 对话、语音服务、提醒和数据说明统一放在“更多 → 功能说明”；日常页面只展示操作、状态和必要限制。
- **隐私设计**：安全存储、备份排除规则、脱敏诊断、生成任务加密日志、录音不上传给 LLM。

## 快速开始

### 环境

- Flutter 3.47.2 / Dart 3.13.2
- Android SDK，以及 Java 17
- 一台 Android 设备或模拟器

检查版本：

```powershell
flutter --version
flutter devices
```

### 拉代码并运行

```powershell
git clone <your-repo-url>
cd first-sentence-mobile
flutter pub get
flutter run
```

仓库已经提交了 `lib/core/db/app_database.g.dart`。普通拉代码、运行和打包**不需要**先跑 `build_runner`。只有当你修改了 Drift 表定义时，才需要重新生成：

```powershell
dart run build_runner build
```

旧文档里出现过 `--delete-conflicting-outputs`；当前 `build_runner` 已移除该参数并会给出警告，直接使用上面的命令即可。

## 怎么使用

下面按实际使用顺序说明：先配置模型，再准备学习资料，之后可以开始学习、使用本地 AI，最后打包安装或迁移数据。

### 配置 AI 服务

AI 服务是**运行时配置**，不是编译期写死在 APK 里的。

1. 打开应用，进入 `AI 服务设置`。
2. 新增一个文本模型配置：选择协议 `openai_chat_completions` 或 `anthropic_messages`，填写 Base URL、端点路径、模型 ID、API Key，以及可选的认证头、额外请求头和查询参数。
3. 把它设为当前配置，之后即可使用本地聊天、结构化会话和上下文摘要。
4. 如需 MiMo 语音输入、单词发音或 MiMo 角色音色，在 `语音服务` 的 MiMo 区保存单独的 MiMo API Key。
5. 如需 Fish Audio，在 `语音服务` 的 Fish Audio 区保存 Fish Audio API Key、选择模型并保存配置；`reference_id` 在 Fish 声音管理中维护。

要点：

- 文本模型可以指向任何 OpenAI 兼容或 Anthropic 兼容端点。
- 认证头的值必须包含 `{{apiKey}}` 模板；额外请求头中的认证类值也只保存模板。额外 query 不允许保存字面量认证信息。
- 每个配置有自己的 API Key，保存在平台安全存储中；编辑器默认显示掩码，只有主动点开才明文显示。
- 文本模型、MiMo 语音和 Fish Audio 的 API Key 分别保存在平台安全存储；明文不会进入 Drift 数据库、日志、异常、状态行或诊断文件。
- MiMo Key、Fish Key 和文本模型各自维护加载与操作状态；一个服务保存或读取不会禁用另一个服务。
- 声音管理页和新建对话都支持 MiMo / Fish 试听。缺少或无法读取语音 Key 时，声音列表仍可管理，但试听和继续创建对应语音对话会被阻止。
- DB 快照导出是唯一可能包含 Key 的路径，并且必须显式选择；勾选后必须设置至少 8 个字符的口令，使用 AES-256-GCM 加密，没有口令无法还原。
- 语音后端按会话固定，不在全局设置中切换；已有对话保留创建时的模型和参考音频快照。

#### MiMo 与 Fish Audio 语音

- 新建对话时先选择 MiMo 或 Fish Audio。普通聊天和结构化聊天共用同一套选择流程。
- MiMo 与 Fish 的声音管理、选择卡、试听、空态和更多菜单保持一致；系统预设、默认 MiMo 声音和 Fish `reference_id` 等来源差异继续保留。
- Fish Key 读取失败不会隐藏 Fish 声音列表；编辑、删除和复制 `reference_id` 仍可用。
- MiMo 对话使用显式选择的对话角色；角色包含身份、导演提示词和 MiMo 音色。角色管理入口在 `新建对话 → MiMo → 管理角色`。
- Fish Audio 对话直接使用已保存的 `reference_id` 和模型，不使用对话角色，也不发送 MiMo 导演提示词或 MiMo 音色字段。
- Fish Audio 模型可选：`s3-pro`（S3 Pro）、`s3-pro-free`（S3 Pro Free）、`s2.1-pro`、`s2.1-pro-free`、`s2-pro`、`drama-3`；后四项在界面中标记为旧版。
- Fish Audio 助手回复直接使用固定英文方括号表演提示词协议。仅允许：
  `[happy]`、`[sad]`、`[angry]`、`[excited]`、`[calm]`、`[nervous]`、`[confident]`、`[surprised]`、
  `[whispering]`、`[soft tone]`、`[emphasis]`、`[speak slowly]`、`[speak quickly]`、
  `[laughing]`、`[chuckling]`、`[sighing]`、`[break]`、`[long-break]`。
- Fish Audio 失败不会自动改用 MiMo。现有对话的 Fish 模型和 `reference_id` 固定在会话中；修改全局 Fish 配置只影响之后创建的对话。
- 语音输入和单词发音仍只使用 MiMo ASR / MiMo TTS，需要 MiMo API Key；Fish Audio 不影响这两条路径。

### 功能说明与页面文案

应用把完整的功能介绍集中放在 `更多 → 功能说明`，避免在各页面重复大段说明。

- 日常页面只保留操作、状态、错误和会影响当前决策的限制。
- 学习流程、AI 对话、MiMo / Fish Audio 语音边界、学习提醒、AI 生成资料和数据隐私，以功能说明页为准。
- 删除、覆盖、文件外发、权限和网络发送等需要在操作现场确认的提示，仍保留在对应页面。

#### 关于 HTTP / HTTPS

当前 `android/app/src/main/res/xml/network_security_config.xml` 的 `base-config` 设置为 `cleartextTrafficPermitted="true"`，目的是允许自托管或内网网关使用 `http://`。`AI 服务设置` 的编辑器会在检测到 `http://` 时给出「未加密」警告，但不会阻止保存。

如果你要公开发行，建议优先使用 HTTPS。若想强制禁止明文流量，可把该配置改为 `cleartextTrafficPermitted="false"`，或改用按域名配置的白名单。

> 说明：旧 README 中「release 强制 HTTPS、debug 才允许 HTTP」的描述与当前代码不一致，本文档已按实际代码更正。

### 学习资料与数据管理

首次安装时学习库是空的，不会自动安装或选中示例资料；学习语言目录默认预置英语。

你可以：

- 在 `我的` / `数据管理` 中添加其他学习语言（英语已默认存在）；
- 导入 `langrage.learning-content` v4 JSON（v3 仍可读）或 SQLite 资料文件 `.db` / `.sqlite`；
- 用 `数据管理 → AI 生成学习资料` 从本地 PDF / TXT / Markdown 生成新资料；
- 配置唯一的学习计划，选择语言和资料范围，设置每日新词数；
- 用 `导出配置` / `导入配置` 通过数据库快照迁移资料、进度、AI 配置、角色、语音偏好等。

仓库不再附带第三方词表。可以直接从 [sqlite-lean 资源仓库](https://github.com/WCCheng03/sqlite-lean) 下载分类词库或单个 `.db` 文件，再导入“第一句”；也可以导入自己的 `langrage.learning-content` JSON / SQLite 资料文件，或在应用内用 AI 生成资料。

配置迁移只使用数据库快照（`.sqlite` / `.db`），支持整库导出/恢复或部分类别导出/恢复。导出内容与导入范围共用同一套类别：学习资料与进度、语言目录、AI 服务设置、对话角色、音色参数、聊天记录。旧版 `langrage.all-config`、`learning-backup`、`role-config`、`voice-config` JSON 的解析代码已移除；学习资料页仍可导入 `langrage.learning-content` JSON / SQLite 资料文件。

DB 快照可以选择包含 API Key：导出时设置至少 8 位口令，密钥信封写入快照内的传输元数据表；导入时先校验口令，再在恢复数据库后写回安全存储。旧版没有该表的 DB 快照继续可导入，全量恢复会在交换文件前移除元数据表。

密钥信封会分别恢复文本模型、MiMo 语音和 Fish Audio 的 Key。导出时必须显式勾选并设置口令；传输过程中不写明文，跨设备迁移后由目标设备重新写入平台安全存储。

### 开始学习

1. 使用默认的英语（或先在 `我的` / `数据管理` 添加其他语言），并导入或生成至少一份资料。
2. 进入 `学习计划`，选择语言、资料范围和每日新词数（1–100）。
3. 当天队列首次加载后冻结，按「学习 → 强化」完成新词和到期复习。新词需累计 3 道非默写题答对，并单独完成 1 次默写；资料缺少默写题时会自动按词头生成临时默写。完成后结算并查看统计。
4. 支持 `choice`、`fill_blank`、`dictation` 三种自动判题题型，进度和 FSRS 排程都存本机。

### 学习提醒

在 `我的` / `学习提醒` 中开启并设置每日时间，默认关闭、默认 20:00。提醒条件按优先级判断：当天学习任务未完成则提醒学习；学习已完成但当天还没有 AI 对话则提醒对话；两项都完成则不提醒。点击通知会打开主界面的「学习」或「AI 对话」标签。

Android 端使用 `AlarmManager.setAndAllowWhileIdle()`、`BroadcastReceiver` 和 `NotificationManager` 投递通知，不依赖 WorkManager、后台服务或精确闹钟权限。开机、应用升级、系统时间或时区变化后会重新计算下一次提醒；渠道或通知权限被关闭时不会保留无效日程。设置页的「后台送达」可跳转到系统电池优化设置。

从最近任务列表划掉应用后，原生 Android 通常仍能触发提醒；国产 ROM 可能延迟或限制触发。系统设置中强制停止应用或卸载后，所有本地定时都会失效，必须重新打开应用恢复。提醒允许轻微延迟，不承诺精确到分钟。

### 本地 AI 会话

- 在 `本地 AI` 里发起普通对话或结构化口语场景；新建对话先选择 MiMo 或 Fish Audio，结构化场景再由文本模型生成情景、目标等信息。
- 按住说话可发送语音气泡、上滑取消，或转成纯文字消息；录音时展示全屏浮层。
- 点击消息可按需生成中文翻译，翻译随消息持久保存，可展开或收起。
- 本地历史支持批量删除，删除会话会一并清理其本地音频缓存。
- 助手回复会按流式文字、文本清理、会话所选 MiMo 或 Fish Audio TTS 自动朗读，并同步高亮文字。
- MiMo 会话角色、导演提示词和 MiMo 音色可在角色库管理；Fish Audio 会话不使用这些角色字段。

### 如何自己打包

#### Debug 包

Debug 包不需要签名配置：

```powershell
flutter build apk --debug
```

产物：

```text
build/app/outputs/flutter-apk/app-debug.apk
```

#### Release 包

`flutter build apk` 不带参数时默认就是 `--release`。Release 构建在 `android/app/build.gradle.kts` 里做了强制校验：缺少 `android/key.properties` 会直接失败，绝不回退到 Android debug 证书。

#### 1. 生成自己的上传密钥

在仓库根目录执行，把 `改成强密码` 换成随机强密码：

```powershell
keytool -genkeypair `
  -alias langrage-upload `
  -keyalg RSA `
  -keysize 2048 `
  -validity 10000 `
  -storetype PKCS12 `
  -keystore android/app/langrage-upload.jks `
  -storepass "改成强密码" `
  -keypass "改成强密码" `
  -dname "CN=Your Name, OU=Mobile, O=YourOrg, L=City, ST=State, C=CN" `
  -noprompt
```

建议密码只用字母和数字，避免 `=`、`:`、`\` 等需要 Java Properties 转义的字符。PKCS12 下 `storePassword` 与 `keyPassword` 保持一致。

#### 2. 写 `android/key.properties`

可以复制 `android/key.properties.example` 后修改：

```properties
storeFile=C:/Users/you/first-sentence-mobile/android/app/langrage-upload.jks
storePassword=改成强密码
keyAlias=langrage-upload
keyPassword=改成强密码
```

注意：

- `storeFile` 建议写绝对路径，并使用 `/`；如果写 Windows 反斜杠，需要写成 `\\`。
- `android/key.properties`、`*.jks`、`*.keystore`、`android/local.properties` 都已在 `.gitignore` 中忽略，**不要提交**。
- 请离线备份 keystore 和 `key.properties`。丢失后无法用同一签名发布升级包。

#### 3. 构建

推荐按 ABI 拆分发布，每个安装包只携带一种 CPU 架构的原生库：

```powershell
flutter build apk --release --split-per-abi
```

产物：

```text
build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk
build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
build/app/outputs/flutter-apk/app-x86_64-release.apk
```

发布到 Google Play 时优先使用 AAB，由商店为每台设备生成合适的 APK：

```powershell
flutter build appbundle --release
```

产物：

```text
build/app/outputs/bundle/release/app-release.aab
```

如果确实需要一个兼容所有 ABI 的单一安装包（体积会明显更大），再使用：

```powershell
flutter build apk --release
```

产物：`build/app/outputs/flutter-apk/app-release.apk`。

#### 4. 验证签名

用 Android SDK `build-tools` 里的 `apksigner`：

```powershell
$apksigner = (Get-ChildItem "$env:ANDROID_HOME\build-tools" -Recurse -Filter apksigner.bat |
  Sort-Object FullName -Descending |
  Select-Object -First 1).FullName
& $apksigner verify --print-certs build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

如果 `ANDROID_HOME` 未设置，可从 `android/local.properties` 的 `sdk.dir` 找到 SDK 路径。

#### 发布提醒

- Release 构建启用 R8 压缩和资源收缩；当前为兼容插件栈暂时关闭名称混淆，发布前务必真机安装 release 包做一次冒烟测试。
- `.github/workflows/ci.yml` 里的 `android-release-build-guard` 会生成一个**一次性** CI 密钥来验证 release 构建，它不能用于正式发布。
- 发布到 Play 商店，或给已有用户发升级包时，必须使用同一个原始 upload keystore。换密钥会导致签名不一致，用户无法覆盖安装。
- 当前网络安全配置允许明文 HTTP；公开发行建议改回 HTTPS 或收紧 `network_security_config.xml`。

## 常见问题

**`flutter build apk` 报 `Release builds require android/key.properties...`？**

`flutter build apk` 默认是 release。按 [如何自己打包](#如何自己打包) 生成 keystore 并写 `android/key.properties`，或改用 `flutter build apk --debug`。

**`dart run build_runner build --delete-conflicting-outputs` 提示参数被忽略？**

当前 `build_runner` 已移除该参数。改用 `dart run build_runner build`；且只有改了 Drift 表定义才需要跑。

**构建提示 Android Gradle Plugin / Kotlin 配置弃用？**

项目仍保留 Flutter 迁移期的 `android.builtInKotlin=false` / `android.newDsl=false` 兼容开关。它不影响当前构建，但后续升级 Flutter 或 AGP 前需要迁移到 Built-in Kotlin。

**构建提示 `CupertinoIcons` 字体缺失？**

这是图标字体 tree-shaking 警告，不阻断构建。若你的分支确实使用了 Cupertino 图标，请在 `pubspec.yaml` 添加 `cupertino_icons` 依赖。

**`Flutter assets will be downloaded from https://storage.flutter-io.cn`？**

这是 Flutter 中国镜像提示，不是错误。

## 文档

- [sqlite-lean 资源仓库](https://github.com/WCCheng03/sqlite-lean)：可直接下载并导入“第一句”的 558 个 SQLite 学习资料包。
- [开发文档](docs/DEVELOPMENT.md)：开发环境要求、项目结构、模块职责、常见修改点、数据库迁移规范、测试与 CI、打包与发布检查。
- [贡献指南](CONTRIBUTING.md)：分支、提交、测试和 PR 要求。
- [安全政策](SECURITY.md)：漏洞报告方式与项目安全边界。
- [第三方声明](THIRD_PARTY_NOTICES.md)：依赖许可证与品牌字体说明。
- JSON Schema：`docs/schemas/`
  - `learning-content.schema.json`
  - `learning-backup.schema.json`
- Android 签名示例：`android/key.properties.example`
- CI：`.github/workflows/ci.yml`

## 许可证

本项目采用 [MIT](LICENSE) 协议开源。

第三方依赖及品牌字体说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，各自遵循其原始许可证。如果你自行生成或重新分发第三方词表，请另行核对来源项目的授权条件。
