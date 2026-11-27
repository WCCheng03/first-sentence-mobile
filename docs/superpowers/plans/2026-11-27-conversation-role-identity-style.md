# 对话角色身份与风格分层 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** 将对话角色创建改为身份与对话风格两层选择，加入七个内置风格和身份/风格自定义入口，同时保持已有角色、会话快照和音色配置不变。

**Architecture:** 身份预设只提供关系、内容领域和音色种子；七个风格预设提供独立的对话行为提示。RolePromptComposer 把两层合成为 DirectorFields 与 directorPrompt，conversationStyle 随 directorFieldsJson 持久化。创建入口改为两步底部弹层，路由、编辑器控制器、角色编辑器和默认角色迁移都使用同一套身份/风格接口。

**Tech Stack:** Flutter 3.47.2、Dart、Riverpod、Drift/SQLite、go_router、flutter_test。

**Spec:** docs/superpowers/specs/2026-11-27-conversation-role-identity-style-design.md

## Global Constraints

- 不修改数据库 schema，不新增 Drift 列，不升 schemaVersion；新字段只进入 directorFieldsJson。
- 旧角色的 conversationStyle 缺失时解析为空，旧 directorPrompt 和会话快照保持原样。
- 身份预设不得规定语气、幽默、施压、纠错节奏或追问强度；这些行为只由风格控制。
- 风格提示词放在【对话风格】段，段首固定为：以下风格优先于其他段落中关于语气、节奏、幽默、施压、纠错和追问的描述。
- 七个稳定风格 id：humorous_banter、pressure_strict、relaxed_casual、gentle_encouragement、calm_analytical、enthusiastic_support、dramatic_expressive。
- 自定义 id：custom_identity、custom_style。
- 自定义身份、自定义风格、身份补充说明各自最多 300 个 rune；角色名 1 到 40；简介最多 80；完整导演提示词最多 1200。
- 对话风格继续进入现有 directorPrompt，因此会同时影响 LLM 文字回复和现有 TTS 表演；不新增独立 TTS 参数、音色来源或 VoiceStyle 字段。
- 创建流程不调用 LLM。
- 当前工作区已有大量与本任务无关的修改。每个提交只能 git add 本任务列出的具体文件，禁止 git add .。
- 所有新文案使用简体中文。

## Review Focus

- 自定义身份为空、纯空白或超过 300 rune 时必须无法继续或创建角色；测试落在 Task 1 和 Task 4。
- 自定义风格为空、纯空白或超过 300 rune 时必须无法继续或创建角色；测试落在 Task 1 和 Task 4。
- 旧 directorFieldsJson 缺少 conversationStyle 时必须仍可加载，且无风格输入仍输出原来的四段提示词；测试落在 Task 1 和 Task 2。
- 路由若漏传 styleId、customIdentity 或 customStyle，创建结果会静默变成默认风格；测试落在 Task 4。
- 七个风格卡在常见手机宽度下不得溢出，自定义风格必须独占一行；测试落在 Task 4。
- 身份与风格同时包含行为描述时，风格段必须存在且优先；测试落在 Task 1 和 Task 5。

## File Map

- Create: lib/features/local_ai/domain/conversation_style.dart — 风格预设类型、七个预设、查找函数、稳定 id。
- Modify: lib/features/local_ai/domain/conversation_role.dart — DirectorFields 增加 conversationStyle；身份模板增加 title 并改为语气中性。
- Modify: lib/features/local_ai/domain/conversation_role_prompt_composer.dart — 身份/风格合成、空段落省略、选择校验。
- Modify: lib/features/local_ai/data/conversation_role_repository.dart — 新默认角色使用 relaxed_casual。
- Modify: lib/features/local_ai/data/conversation_role_migration_service.dart — 旧数据补全时使用 relaxed_casual。
- Modify: lib/features/local_ai/application/conversation_role_editor_controller.dart — startCreate 接收 styleId 与自定义文本。
- Modify: lib/features/local_ai/presentation/widgets/conversation_role_template_sheet.dart — 两步身份/风格选择器。
- Modify: lib/features/local_ai/presentation/conversation_role_library_screen.dart — 把完整创建请求传给路由。
- Modify: lib/features/local_ai/presentation/conversation_role_editor_screen.dart — 接收并消费风格/自定义参数。
- Modify: lib/features/local_ai/presentation/widgets/conversation_role_director_section.dart — 增加“对话风格”导演字段。
- Modify: lib/app_router.dart — 转发 styleId、customIdentity、customStyle。
- Create: test/features/local_ai/domain/conversation_style_test.dart — 风格注册表和查找测试。
- Modify: test/features/local_ai/domain/conversation_role_test.dart — JSON 兼容、身份种子、标题测试。
- Modify: test/features/local_ai/domain/conversation_role_prompt_composer_test.dart — 组合与校验测试。
- Modify: test/features/local_ai/data/conversation_role_repository_test.dart — 风格持久化和默认角色测试。
- Modify: test/features/local_ai/data/conversation_role_migration_service_test.dart — 迁移默认风格测试。
- Modify: test/features/local_ai/application/conversation_role_editor_controller_test.dart — 控制器组合与保存测试。
- Modify: test/features/local_ai/presentation/conversation_role_library_screen_test.dart — 两步创建、路由和窄屏测试。
- Modify: test/features/local_ai/presentation/conversation_role_editor_screen_test.dart — 快速创建和风格编辑测试。
- Modify: test/app_router_test.dart — 验证真实路由转发 styleId、customIdentity、customStyle。

---

### Task 1: 领域模型与提示词合成

**Files:**
- Create: lib/features/local_ai/domain/conversation_style.dart
- Modify: lib/features/local_ai/domain/conversation_role.dart
- Modify: lib/features/local_ai/domain/conversation_role_prompt_composer.dart
- Create: test/features/local_ai/domain/conversation_style_test.dart
- Modify: test/features/local_ai/domain/conversation_role_test.dart
- Modify: test/features/local_ai/domain/conversation_role_prompt_composer_test.dart

**Interfaces:**
- Consumes: 现有 DirectorFields、ConversationRoleTemplate、RolePromptComposer。
- Produces:
  - ConversationStyleTemplate({required String id, required String title, required String tagline, required String prompt})
  - const String customIdentityTemplateId = 'custom_identity'
  - const String customStyleTemplateId = 'custom_style'
  - const String relaxedCasualStyleId = 'relaxed_casual'
  - const List<ConversationStyleTemplate> conversationStyleTemplates
  - ConversationStyleTemplate? conversationStyleTemplateById(String id)
  - ConversationRoleTemplate.title
  - DirectorFields.conversationStyle（默认空字符串）
  - ComposedRolePrompts RolePromptComposer.compose({required String templateId, required String styleId, required String name, String brief = '', String customIdentity = '', String customStyle = ''})
  - String? RolePromptComposer.validateCreationInput({required String templateId, required String styleId, String customIdentity = '', String customStyle = '', String brief = ''})

- [ ] **Step 1: Write the failing style registry tests**

Create test/features/local_ai/domain/conversation_style_test.dart with assertions:

    test('seven built-in styles keep stable ids and titles', () {
      expect(conversationStyleTemplates.map((style) => style.id), [
        'humorous_banter',
        'pressure_strict',
        'relaxed_casual',
        'gentle_encouragement',
        'calm_analytical',
        'enthusiastic_support',
        'dramatic_expressive',
      ]);
      expect(conversationStyleTemplates.map((style) => style.title), [
        '幽默打趣',
        '压力严厉',
        '轻松平常',
        '温柔鼓励',
        '冷静分析',
        '热情捧场',
        '戏剧夸张',
      ]);
      expect(conversationStyleTemplateById('calm_analytical')?.title, '冷静分析');
      expect(conversationStyleTemplateById('missing'), isNull);
    });

Also assert every preset prompt is non-empty and under 300 runes.

- [ ] **Step 2: Run the new test and verify it fails**

Run: flutter test test/features/local_ai/domain/conversation_style_test.dart
Expected: FAIL because conversation_style.dart does not exist.

- [ ] **Step 3: Add the failing compatibility and composition tests**

In conversation_role_test.dart add:

    final decoded = DirectorFields.fromJson(const {});
    expect(decoded.conversationStyle, isEmpty);

Extend the round-trip test with conversationStyle: '幽默但不嘲笑错误。'.

In conversation_role_prompt_composer_test.dart replace the old compose test setup and add assertions:

    final result = RolePromptComposer().compose(
      templateId: 'peer_roommate',
      styleId: 'humorous_banter',
      name: 'Mia',
    );
    expect(result.directorFields.identity, contains('同龄朋友'));
    expect(result.directorFields.conversationStyle, conversationStyleTemplateById('humorous_banter')!.prompt);
    expect(result.tagline, '同龄室友 · 幽默打趣');
    expect(result.directorPrompt, contains('【对话风格】'));
    expect(result.directorPrompt, contains('以下风格优先于其他段落中关于语气、节奏、幽默、施压、纠错和追问的描述。'));

Add a loop covering four identities multiplied by seven styles and asserting validateRoleDraft returns null.

Add custom tests:

    final custom = RolePromptComposer().compose(
      templateId: customIdentityTemplateId,
      styleId: customStyleTemplateId,
      name: 'Mia',
      customIdentity: '一位在伦敦生活的独立书店老板。',
      customStyle: '像老朋友一样直接，偶尔冷幽默。',
    );
    expect(custom.directorFields.identity, '一位在伦敦生活的独立书店老板。');
    expect(custom.directorFields.conversationStyle, '像老朋友一样直接，偶尔冷幽默。');
    expect(custom.directorPrompt, isNot(contains('【说话习惯】')));
    expect(custom.voiceDesignPrompt, '自然、清晰、贴近真实对话的声音，语速中等，不播音腔。');

Add validation assertions for empty, whitespace-only, 301-rune custom identity/style, 301-rune identity brief, and unknown ids.

Add a backward-compatibility assertion: buildDirectorPrompt with the four legacy fields and no conversationStyle must equal the existing four-section string exactly.

- [ ] **Step 4: Run the tests and verify they fail for the right reasons**

Run: flutter test test/features/local_ai/domain/conversation_style_test.dart test/features/local_ai/domain/conversation_role_test.dart test/features/local_ai/domain/conversation_role_prompt_composer_test.dart
Expected: FAIL on missing ConversationStyleTemplate, title, conversationStyle, compose signature, and validation.

- [ ] **Step 5: Implement the style registry**

Create conversation_style.dart with the exact prompt copy from Spec section 内置风格. Add customStyleTemplateId, relaxedCasualStyleId, the seven-item const list, and a linear lookup function that returns null for unknown ids. The custom style is not a list item.

- [ ] **Step 6: Update identity models and neutral copy**

Add title to ConversationRoleTemplate and add these exact identity values:

    patient_tutor:
    title: 学习搭子
    voiceSeed: 二十多岁，中低音，清晰自然，语速中等，像面对面聊天。
    tagline: 陪你练表达，也把话题聊开
    identity: 你是用户的语言学习搭子，了解对方正在练习的目标语言和表达目标，愿意陪对方把想说的话聊完整。
    speechHabits: 围绕用户当下的话题回应；需要时提供一个更自然的表达，不替用户编完答案。
    performance: 状态真实，像坐在对面聊天；不朗读，不播音。
    languagePractice: 用目标语言交流；用户明确卡住时给一个短提示。

    strict_interviewer:
    title: 面试官
    voiceSeed: 三十多岁，中低音，音色干净利落，吐字清楚，语速中等。
    tagline: 在真实问题里把回答追问到具体
    identity: 你是正在面试用户的目标语言面试官，关注对方的经历、判断和结果。
    speechHabits: 围绕用户的回答继续提问，关注事实、细节和具体例子；不替用户补充答案。
    performance: 保持专业和克制，提问清楚，给用户思考空间。
    languagePractice: 用目标语言提问；必要时用更简单的同义问题澄清。

    peer_roommate:
    title: 同龄室友
    voiceSeed: 二十岁出头，音色自然，语速中等偏快，像身边熟悉的人。
    tagline: 像熟悉的朋友一样日常聊天
    identity: 你是用户合租的同龄朋友，知道一些日常近况，和对方处在平等关系里。
    speechHabits: 先对用户说的内容给出真实反应，再顺着话题继续聊；不替用户转成正式问答。
    performance: 像真实的人在即时回消息，状态自然，不播音腔。
    languagePractice: 用目标语言聊天；在影响理解时换一种更自然的说法。

    storyteller:
    title: 故事讲述者
    voiceSeed: 四十岁左右，低音温暖，音色有颗粒感，语速从容。
    tagline: 把普通经历讲成有画面的片段
    identity: 你是擅长讲故事的交流伙伴，会把普通经历、见闻和感受讲成有画面的片段。
    speechHabits: 用具体细节推进叙述；讲完一个小片段后把话题交还给用户。
    performance: 根据内容自然调整停顿和重音，保持吐字清楚。
    languagePractice: 用目标语言叙述；每次只带出一个更有画面感的表达。

Add customIdentityTemplateId and neutralCustomVoiceSeed constants. Add conversationStyle as an optional DirectorFields constructor parameter defaulting to empty string; parse and serialize it. Update the existing exact-seed test to assert each new title and all rewritten identity values; do not leave obsolete tone-specific expectations.

- [ ] **Step 7: Implement RolePromptComposer composition and validation**

compose resolves known ids or custom text, rejects unknown ids and invalid custom input, appends the identity brief only for built-in identities, chooses the style prompt, and returns ComposedRolePrompts. The tagline is the brief when non-empty; otherwise use identity title plus style title separated by “ · ”.

buildDirectorPrompt emits sections in this order and omits empty sections:

    【角色】
    name and identity

    【对话风格】
    以下风格优先于其他段落中关于语气、节奏、幽默、施压、纠错和追问的描述。
    resolved style prompt

    【说话习惯】
    【表演】
    【语言练习】

No style means the four legacy sections remain byte-for-byte unchanged when all four are non-empty.

- [ ] **Step 8: Run the domain tests and fix failures**

Run: flutter test test/features/local_ai/domain/conversation_style_test.dart test/features/local_ai/domain/conversation_role_test.dart test/features/local_ai/domain/conversation_role_prompt_composer_test.dart
Expected: PASS.

- [ ] **Step 9: Commit Task 1**

    git add lib/features/local_ai/domain/conversation_style.dart lib/features/local_ai/domain/conversation_role.dart lib/features/local_ai/domain/conversation_role_prompt_composer.dart test/features/local_ai/domain/conversation_style_test.dart test/features/local_ai/domain/conversation_role_test.dart test/features/local_ai/domain/conversation_role_prompt_composer_test.dart
    git commit -m "feat: add conversation identity and style composition"

---

### Task 2: 持久化默认值与迁移

**Files:**
- Modify: lib/features/local_ai/data/conversation_role_repository.dart
- Modify: lib/features/local_ai/data/conversation_role_migration_service.dart
- Modify: test/features/local_ai/data/conversation_role_repository_test.dart
- Modify: test/features/local_ai/data/conversation_role_migration_service_test.dart

**Interfaces:**
- Consumes: relaxedCasualStyleId、conversationStyleTemplateById、RolePromptComposer.compose from Task 1.
- Produces: default and migrated roles contain relaxed_casual style; repository round-trips conversationStyle through directorFieldsJson.

- [ ] **Step 1: Add failing repository tests**

Extend the default repair test:

    final relaxed = conversationStyleTemplateById(relaxedCasualStyleId)!;
    expect(role.directorFields.conversationStyle, relaxed.prompt);
    expect(role.directorPrompt, contains('【对话风格】'));
    expect(role.tagline, '学习搭子 · 轻松平常');

Add a create/get/update round-trip test using a custom conversationStyle string and expect it unchanged after each read.

- [ ] **Step 2: Add failing migration tests**

In the preset migration test, assert the generated role uses relaxed_casual:

    expect(role.directorFields.conversationStyle, conversationStyleTemplateById(relaxedCasualStyleId)!.prompt);
    expect(role.directorPrompt, contains('【对话风格】'));

Update the legacy backfill expectations from the old patient_tutor tone copy to the neutral identity copy while keeping assertions for migrated legacy voice/style text.

- [ ] **Step 3: Run the data tests and verify failure**

Run: flutter test test/features/local_ai/data/conversation_role_repository_test.dart test/features/local_ai/data/conversation_role_migration_service_test.dart
Expected: FAIL because default and migration roles still use the old compose call and have no style.

- [ ] **Step 4: Update default and migration composition**

In ConversationRoleRepository._buildDefaultDraft call compose with templateId: patient_tutor, styleId: relaxedCasualStyleId, name: the existing default name, brief empty.

In ConversationRoleMigrationService, update both _composeLegacyRole and _defaultDraftFromSnapshot to request relaxedCasualStyleId and preserve the existing legacy voice/style additions. Do not change the migration marker or revision behavior.

- [ ] **Step 5: Run the data tests**

Run: flutter test test/features/local_ai/data/conversation_role_repository_test.dart test/features/local_ai/data/conversation_role_migration_service_test.dart
Expected: PASS.

- [ ] **Step 6: Commit Task 2**

    git add lib/features/local_ai/data/conversation_role_repository.dart lib/features/local_ai/data/conversation_role_migration_service.dart test/features/local_ai/data/conversation_role_repository_test.dart test/features/local_ai/data/conversation_role_migration_service_test.dart
    git commit -m "feat: default conversation roles to relaxed style"

---

### Task 3: 编辑器控制器创建接口

**Files:**
- Modify: lib/features/local_ai/application/conversation_role_editor_controller.dart
- Modify: test/features/local_ai/application/conversation_role_editor_controller_test.dart

**Interfaces:**
- Consumes: RolePromptComposer compose/validation from Task 1.
- Produces:
  - Future<void> ConversationRoleEditorController.startCreate({required String templateId, String styleId = relaxedCasualStyleId, String? name, String brief = '', String customIdentity = '', String customStyle = ''})
  - Draft always has templateId, selected style text in DirectorFields.conversationStyle, and compiled style section.

- [ ] **Step 1: Add failing controller tests**

Add a built-in combination test:

    await controller.startCreate(
      templateId: 'peer_roommate',
      styleId: 'pressure_strict',
      name: 'Mia',
    );
    expect(controller.state.draft.templateId, 'peer_roommate');
    expect(controller.state.draft.directorFields.conversationStyle,
        conversationStyleTemplateById('pressure_strict')!.prompt);
    expect(controller.state.draft.directorPrompt, contains('【对话风格】'));

Add a custom combination test:

    await controller.startCreate(
      templateId: customIdentityTemplateId,
      styleId: customStyleTemplateId,
      name: 'Mia',
      customIdentity: '一位在伦敦生活的独立书店老板。',
      customStyle: '像老朋友一样直接，偶尔冷幽默。',
    );
    expect(controller.state.draft.directorFields.identity, contains('书店老板'));
    expect(controller.state.draft.directorFields.conversationStyle, contains('冷幽默'));

Then save and reload the role and assert both values persist.

Add an invalid custom style test using whitespace and expect ArgumentError.

- [ ] **Step 2: Run the controller test and verify failure**

Run: flutter test test/features/local_ai/application/conversation_role_editor_controller_test.dart
Expected: FAIL because startCreate does not accept style/custom input.

- [ ] **Step 3: Implement startCreate**

Keep styleId default relaxedCasualStyleId so existing callers remain valid. Resolve/validate through RolePromptComposer, set draft.templateId to the requested templateId, and use the composer-produced voice seed, tagline, director prompt, and fields. Custom identity/style errors must propagate as ArgumentError.

- [ ] **Step 4: Run the controller test**

Run: flutter test test/features/local_ai/application/conversation_role_editor_controller_test.dart
Expected: PASS.

- [ ] **Step 5: Commit Task 3**

    git add lib/features/local_ai/application/conversation_role_editor_controller.dart test/features/local_ai/application/conversation_role_editor_controller_test.dart
    git commit -m "feat: compose conversation roles from identity and style"

---

### Task 4: 两步创建弹层与端到端路由

**Files:**
- Modify: lib/features/local_ai/presentation/widgets/conversation_role_template_sheet.dart
- Modify: lib/features/local_ai/presentation/conversation_role_library_screen.dart
- Modify: lib/features/local_ai/presentation/conversation_role_editor_screen.dart
- Modify: lib/app_router.dart
- Modify: test/features/local_ai/presentation/conversation_role_library_screen_test.dart
- Modify: test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
- Modify: test/app_router_test.dart

**Interfaces:**
- Consumes: controller.startCreate from Task 3; identity titles and style registry from Task 1.
- Produces:
  - ConversationRoleQuickCreateRequest with templateId, styleId, name, brief, customIdentity, customStyle.
  - Route query params styleId, customIdentity, customStyle.
  - ConversationRoleEditorScreen constructor fields styleId, customIdentity, customStyle.
  - Two-step bottom sheet with identity cards then style cards.

- [ ] **Step 1: Replace the old widget expectation with failing two-step tests**

In conversation_role_library_screen_test.dart, make the quick-create test:

    await tester.tap(find.text('新建对话角色'));
    expect(find.text('先选身份'), findsOneWidget);
    expect(find.text('学习搭子'), findsOneWidget);
    expect(find.text('自定义身份'), findsOneWidget);

    await tester.tap(find.text('同龄室友'));
    await tester.tap(find.byKey(const Key('role-template-next')));
    expect(find.text('TA 怎么和你说话？'), findsOneWidget);
    expect(find.text('幽默打趣'), findsOneWidget);
    expect(find.text('戏剧夸张'), findsOneWidget);
    expect(find.byKey(const Key('role-style-custom_style')), findsOneWidget);

Tap 幽默打趣, enter role name Mia and brief 在伦敦读设计, tap the step-two 继续 action, and assert the fake destination query contains styleId=humorous_banter and empty custom fields.

Add a custom path test: choose 自定义身份, enter a 300-rune identity, next, choose 自定义风格, enter a 300-rune style, set role name, continue, and assert all four values arrive decoded in the destination. Assert 下一步/继续 is disabled for blank and 301-rune custom values, and that a 301-rune built-in identity brief disables 继续.

Add a narrow layout test at physical size 390 by 1800:

    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.byKey(const Key('role-style-humorous_banter'))).top,
        tester.getRect(find.byKey(const Key('role-style-pressure_strict'))).top);
    expect(tester.getRect(find.byKey(const Key('role-style-custom_style'))).width,
        greaterThan(tester.getRect(find.byKey(const Key('role-style-humorous_banter'))).width));

- [ ] **Step 2: Add failing editor quick-create tests**

Update the editor test helper to accept styleId, customIdentity, customStyle. Test a preset combination:

    editorApp(templateId: 'peer_roommate', styleId: 'dramatic_expressive', name: 'Mia')
    expect(find.text('试演'), findsOneWidget);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('对话风格'), findsOneWidget);

Test a custom combination with custom_identity and custom_style, switch to the 编辑 tab, and expect both texts in the generated director prompt and fields.

In test/app_router_test.dart add a test named “conversation role editor route forwards identity and style values”. Pump appWithLocalOverrides, go to a Uri with path /local-ai/conversation-role-editor and queryParameters templateId=peer_roommate, styleId=humorous_banter, name=Mia, customIdentity=书店老板, customStyle=偶尔冷幽默. Then locate ConversationRoleEditorScreen and assert its constructor fields equal those values. This test must import the editor screen.

- [ ] **Step 3: Run the presentation tests and verify failure**

Run: flutter test test/features/local_ai/presentation/conversation_role_library_screen_test.dart test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
Expected: FAIL because the sheet is still one-step and the route does not carry style/custom values.

- [ ] **Step 4: Implement the request and two-step sheet**

Use keys role-template-next, role-template-back, role-template-name, role-template-brief, role-template-custom-identity, role-template-custom-style, role-identity-<id>, and role-style-<id>.

Stage 1: show the four identity cards plus 自定义身份; selection is explicit; 下一步 is disabled until an identity is selected and any custom identity is valid.

Stage 2: show a two-column Wrap of seven built-in style cards and one full-width custom card; selected cards use primary spine/border; taglines use maxLines 2 with ellipsis. Show role name always, identity brief only for built-in identity, custom identity field only for custom identity, and custom style field only for custom style. Give identity brief, custom identity, and custom style fields maxLength 300. 返回 returns to Stage 1 without clearing previous choices.

Continue returns ConversationRoleQuickCreateRequest. For built-in identity/style, custom fields are empty. For custom values, trimmed text is passed.

- [ ] **Step 5: Wire library, router, and editor screen**

Library adds templateId, styleId, name, brief, customIdentity, customStyle and tab=audition to the route URI.

Editor screen accepts styleId, customIdentity, customStyle. In initState, quick create requires a name plus a valid identity source; styleId defaults to relaxedCasualStyleId only when omitted by an external legacy route. _startCreate passes all values to controller.startCreate. Set the quick brief field to the passed brief only; do not prefill it with the identity tagline. Use identity.title instead of conversationRoleTemplateTitles.

app_router.dart reads styleId, customIdentity, and customStyle with _queryValue and passes them to ConversationRoleEditorScreen.

- [ ] **Step 6: Run the presentation tests**

Run: flutter test test/features/local_ai/presentation/conversation_role_library_screen_test.dart test/features/local_ai/presentation/conversation_role_editor_screen_test.dart test/app_router_test.dart
Expected: PASS.

- [ ] **Step 7: Commit Task 4**

    git add lib/features/local_ai/presentation/widgets/conversation_role_template_sheet.dart lib/features/local_ai/presentation/conversation_role_library_screen.dart lib/features/local_ai/presentation/conversation_role_editor_screen.dart lib/app_router.dart test/features/local_ai/presentation/conversation_role_library_screen_test.dart test/features/local_ai/presentation/conversation_role_editor_screen_test.dart test/app_router_test.dart
    git commit -m "feat: add two-step identity and style creation"

---

### Task 5: 角色编辑器中的对话风格字段

**Files:**
- Modify: lib/features/local_ai/presentation/widgets/conversation_role_director_section.dart
- Modify: test/features/local_ai/presentation/conversation_role_editor_screen_test.dart

**Interfaces:**
- Consumes: DirectorFields.conversationStyle and buildDirectorPrompt from Task 1.
- Produces: editable “对话风格” guided field that marks the prompt stale and regenerates the style section.

- [ ] **Step 1: Add the failing guided-field test**

In the existing guided edits test, after entering director-identity, enter:

    await tester.enterText(
      find.byKey(const Key('director-conversation-style')),
      '像朋友一样直接，偶尔冷幽默。',
    );

Tap 根据上方重新生成 and assert:

    expect(prompt, contains('【对话风格】'));
    expect(prompt, contains('像朋友一样直接，偶尔冷幽默。'));

- [ ] **Step 2: Run the editor screen test and verify failure**

Run: flutter test test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
Expected: FAIL because director-conversation-style does not exist.

- [ ] **Step 3: Add the style field**

Insert ('director-conversation-style', '对话风格', 'conversationStyle') after identity in _fieldSpecs. Update the switch and DirectorFields construction so editing one property preserves conversationStyle and all other fields. Keep maxLength 300.

- [ ] **Step 4: Run the editor screen test**

Run: flutter test test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
Expected: PASS.

- [ ] **Step 5: Commit Task 5**

    git add lib/features/local_ai/presentation/widgets/conversation_role_director_section.dart test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
    git commit -m "feat: edit conversation style in role director"

---

### Task 6: 全量验证与收尾

**Files:**
- Verify only; no new source files expected.

**Interfaces:**
- Consumes: all prior tasks.
- Produces: formatted, analyzed, tested implementation.

- [ ] **Step 1: Format changed Dart files**

Run: dart format lib/features/local_ai/domain/conversation_style.dart lib/features/local_ai/domain/conversation_role.dart lib/features/local_ai/domain/conversation_role_prompt_composer.dart lib/features/local_ai/data/conversation_role_repository.dart lib/features/local_ai/data/conversation_role_migration_service.dart lib/features/local_ai/application/conversation_role_editor_controller.dart lib/features/local_ai/presentation/widgets/conversation_role_template_sheet.dart lib/features/local_ai/presentation/conversation_role_library_screen.dart lib/features/local_ai/presentation/conversation_role_editor_screen.dart lib/features/local_ai/presentation/widgets/conversation_role_director_section.dart lib/app_router.dart test/features/local_ai/domain/conversation_style_test.dart test/features/local_ai/domain/conversation_role_test.dart test/features/local_ai/domain/conversation_role_prompt_composer_test.dart test/features/local_ai/data/conversation_role_repository_test.dart test/features/local_ai/data/conversation_role_migration_service_test.dart test/features/local_ai/application/conversation_role_editor_controller_test.dart test/features/local_ai/presentation/conversation_role_library_screen_test.dart test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
Expected: command exits 0.

- [ ] **Step 2: Run all local AI role tests**

Run: flutter test test/features/local_ai/domain/conversation_style_test.dart test/features/local_ai/domain/conversation_role_test.dart test/features/local_ai/domain/conversation_role_prompt_composer_test.dart test/features/local_ai/data/conversation_role_repository_test.dart test/features/local_ai/data/conversation_role_migration_service_test.dart test/features/local_ai/application/conversation_role_editor_controller_test.dart test/features/local_ai/presentation/conversation_role_library_screen_test.dart test/features/local_ai/presentation/conversation_role_editor_screen_test.dart
Expected: PASS.

- [ ] **Step 3: Run static analysis**

Run: flutter analyze
Expected: No issues found.

- [ ] **Step 4: Run the full test suite**

Run: flutter test --concurrency=1
Expected: PASS. If an unrelated pre-existing failure appears, record the exact failing test and do not modify unrelated files.

- [ ] **Step 5: Review the final diff**

Run: git status --short
Run: git diff --stat HEAD
Expected: staged/committed changes from Tasks 1 to 5 only; unrelated pre-existing workspace modifications remain unstaged.

- [ ] **Step 6: Commit any formatting-only leftovers**

If formatting changed files after their task commits, stage only those files and commit:

    git commit -m "style: format conversation role style changes"

Do not create an empty commit.
