# 学习首页单屏布局 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将“学习”首页压缩为在 360×640 及以上手机默认字号下一屏完整显示三张卡，并重排 AI 造句卡的操作区。

**Architecture:** 保留现有 `ListView + RefreshIndicator`，通过压缩卡内信息让默认视口无需滚动；内容无法安全容纳时继续由同一列表提供滚动兜底。计划与今日统计改为单行紧凑指标，AI 造句卡去掉图标，使用“查看记录”左侧窄按钮和“开始训练”右侧主按钮。

**Tech Stack:** Flutter、Material 3、Riverpod、go_router、flutter_test

**Spec:** `docs/superpowers/specs/2026-12-08-learning-home-one-screen-layout-design.md`

## Global Constraints

- 默认字号、360×640 及以上手机视口中，三张卡和底部导航同时可见，页面 `maxScrollExtent == 0`。
- 页面顺序固定为：学习计划与进度、今日学习、AI 造句。
- 不删除“调整计划”“查看统计”“查看记录”等现有入口。
- AI 造句卡不显示图标。
- “查看记录”位于“开始训练”左侧；只减少宽度，高度、字号和垂直内边距与“开始训练”一致。
- 不改变学习计划、每日队列、复习调度、造句练习或底部导航的业务逻辑。
- 系统字号放大或极端小屏无法单屏容纳时，允许滚动兜底，不裁切内容。
- Git 提交标题和说明必须使用中文。

## Review Focus

- 360×640 默认字号且有底部导航时，三张卡完整可见且不能滚动；由 Task 2 的 360×640 集成测试覆盖。
- 无学习计划时，设置卡与 AI 造句卡仍完整可见；由 Task 2 的无计划布局测试覆盖。
- 系统字号放大后不能裁切；由 Task 2 的 2× 字号滚动兜底测试覆盖。
- 长计划标题必须省略而不是撑高卡片；由 Task 2 的长标题测试覆盖。
- “查看记录”必须位于左侧、宽度更小但高度相同，并保持两条路由；由 Task 2 的按钮关系测试和现有路由测试覆盖。

---

### Task 1: 压缩计划、今日与无计划状态

**Files:**
- Modify: `lib/features/local_learning/presentation/learning_home_screen.dart`
- Modify: `lib/features/local_learning/presentation/widgets/learning_setup_card.dart`
- Modify: `test/features/local_learning/presentation/learning_home_screen_test.dart`

**Interfaces:**
- Consumes: `LearningHomeData`、`LearningPlan`、`LearningOverview`、`StudyDay` 现有字段。
- Produces: 保留 `learning-plan-overview-card`、`today-task-card`、`today-task-progress`、`learning-setup-card` 的 Key；计划与今日统计不再使用 `StatTileGrid`。

- [ ] **Step 1: 给测试补手机视口和底部导航**

在 `learning_home_screen_test.dart` 的测试工具区加入：

```dart
void _usePhoneSurface(
  WidgetTester tester, {
  Size size = const Size(360, 640),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}
```

把 `_screenWithHome` 的 `/home` builder 改为带底部导航的结构，模拟 `HomeShell` 占用的垂直空间：

```dart
builder: (_, __) => const Scaffold(
  body: LearningHomeScreen(),
  bottomNavigationBar: NavigationBar(
    selectedIndex: 0,
    destinations: [
      NavigationDestination(
        icon: Icon(Icons.school_outlined),
        selectedIcon: Icon(Icons.school),
        label: '学习',
      ),
      NavigationDestination(
        icon: Icon(Icons.forum_outlined),
        selectedIcon: Icon(Icons.forum),
        label: 'AI 对话',
      ),
      NavigationDestination(
        icon: Icon(Icons.more_horiz_outlined),
        selectedIcon: Icon(Icons.more_horiz),
        label: '更多',
      ),
    ],
  ),
),
```

- [ ] **Step 2: 写失败的紧凑指标测试**

在 `main()` 中加入，并导入 `package:first_sentence_mobile/core/ui/stat_tile.dart`：

```dart
testWidgets('compact plan and today metrics stay on one row at 360px', (
  tester,
) async {
  _usePhoneSurface(tester);
  await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
  await tester.pumpAndSettle();

  final plan = find.byKey(const Key('learning-plan-overview-card'));
  final today = find.byKey(const Key('today-task-card'));

  expect(
    find.descendant(of: plan, matching: find.byType(StatTile)),
    findsNothing,
  );
  expect(
    find.descendant(of: today, matching: find.byType(StatTile)),
    findsNothing,
  );

  double labelY(Finder card, String label) =>
      tester.getCenter(find.descendant(of: card, matching: find.text(label))).dy;

  expect(labelY(plan, '已学'), closeTo(labelY(plan, '已掌握'), 0.1));
  expect(labelY(plan, '已学'), closeTo(labelY(plan, '学习日'), 0.1));
  expect(labelY(today, '新词'), closeTo(labelY(today, '待复习'), 0.1));
  expect(labelY(today, '新词'), closeTo(labelY(today, '已完成'), 0.1));
});
```

- [ ] **Step 3: 运行测试并确认失败**

Run:

```powershell
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "compact plan and today metrics stay on one row at 360px" -r expanded
```

Expected: FAIL，计划或今日卡仍能找到 `StatTile`，且 360px 下指标不在同一行。

- [ ] **Step 4: 实现单行紧凑指标**

在 `learning_home_screen.dart` 增加私有 `_CompactMetric` 与 `_CompactMetricRow`。`_CompactMetricRow` 使用一个 `Row`，每项由 `Expanded` 包裹，数值使用 `AppType.label`，标签使用 `AppType.caption`。

计划卡改为：

```dart
AppCard(
  key: const Key('learning-plan-overview-card'),
  padding: const EdgeInsets.fromLTRB(
    AppSpacing.lg,
    AppSpacing.md,
    AppSpacing.lg,
    AppSpacing.md,
  ),
  spineColor: tokens.primary,
  child: Column(
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              _planTitle(data),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => context.push('/plan'),
            child: const Text('调整计划'),
          ),
        ],
      ),
      Row(
        children: [
          Text(
            '${data.overview.completion.toStringAsFixed(0)}%',
            style: AppType.title.copyWith(
              color: tokens.ink,
              fontFeatures: AppType.numeric,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '学习进度 · ${data.overview.totalCount} 词',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => context.push('/stats'),
            child: const Text('查看统计'),
          ),
        ],
      ),
      ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: LinearProgressIndicator(
          value: data.overview.completion.clamp(0.0, 1.0).toDouble(),
          minHeight: 6,
          backgroundColor: tokens.line,
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      _CompactMetricRow(
        metrics: [
          _CompactMetric(label: '已学', value: '${data.overview.learnedCount}'),
          _CompactMetric(
            label: '已掌握',
            value: '${data.overview.masteredCount}',
            accent: tokens.green,
          ),
          _CompactMetric(
            label: '学习日',
            value: '${data.overview.completedDayCount}',
          ),
        ],
      ),
    ],
  ),
)
```

今日卡保持 `today-task-card` 与 `today-task-progress` Key，把 `SectionHeader` 改为单行标题与状态，把 `StatTileGrid` 改为 `_CompactMetricRow`，主按钮使用 44px 最小高度和更小的水平内边距。

- [ ] **Step 5: 压缩无计划设置卡**

在 `learning_setup_card.dart` 中：

- `AppCard` 使用 `padding: EdgeInsets.fromLTRB(16, 12, 16, 12)`。
- 三个 `_SetupStep` 之间由 `AppSpacing.md` 改为 `AppSpacing.sm`。
- 主按钮设置 `minimumSize: Size(0, 44)`。
- 底部导入按钮设置 `minimumSize: Size(0, 44)`。
- 保留 `learning-setup-add-language`、`learning-setup-plan`、`learning-setup-import` 等 Key。

- [ ] **Step 6: 运行目标测试和整组学习首页测试**

Run:

```powershell
dart format lib/features/local_learning/presentation/learning_home_screen.dart lib/features/local_learning/presentation/widgets/learning_setup_card.dart test/features/local_learning/presentation/learning_home_screen_test.dart
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "compact plan and today metrics stay on one row at 360px" -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart -r expanded
```

Expected: 目标测试 PASS；学习首页测试全部 PASS。

- [ ] **Step 7: 提交**

```powershell
git add lib/features/local_learning/presentation/learning_home_screen.dart lib/features/local_learning/presentation/widgets/learning_setup_card.dart test/features/local_learning/presentation/learning_home_screen_test.dart
git add -f docs/superpowers/specs/2026-12-08-learning-home-one-screen-layout-design.md docs/superpowers/plans/2026-12-08-learning-home-one-screen-layout.md
git commit -m "feat(ui): 压缩学习首页卡片布局" -m "将计划与今日统计改为单行指标，并压缩无计划设置卡。"
```

---

### Task 2: 重排 AI 造句操作并完成单屏验收

**Files:**
- Modify: `lib/features/sentence_practice/presentation/widgets/sentence_practice_home_card.dart`
- Modify: `lib/features/local_learning/presentation/learning_home_screen.dart`
- Modify: `test/features/local_learning/presentation/learning_home_screen_test.dart`

**Interfaces:**
- Consumes: `sentencePracticeInProgressCountProvider`、`SentencePracticeSetupScreen.route`、`SentencePracticeHistoryScreen.route`。
- Produces: 保留 `sentence-practice-home-card`、`sentence-practice-start`、`sentence-practice-history`、`sentence-practice-in-progress-count` 的 Key；按钮文案改为“开始训练”和“查看记录”。

- [ ] **Step 1: 写失败的 AI 造句卡关系测试**

在 `learning_home_screen_test.dart` 中加入：

```dart
testWidgets('practice actions are ordered and only width-shrunk', (
  tester,
) async {
  _usePhoneSurface(tester);
  await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
  await tester.pumpAndSettle();

  final card = find.byKey(const Key('sentence-practice-home-card'));
  final history = find.byKey(const Key('sentence-practice-history'));
  final start = find.byKey(const Key('sentence-practice-start'));

  expect(
    find.descendant(
      of: card,
      matching: find.byIcon(Icons.record_voice_over_outlined),
    ),
    findsNothing,
  );
  expect(find.text('查看记录'), findsOneWidget);
  expect(find.text('开始训练'), findsOneWidget);
  expect(tester.getTopLeft(history).dx, lessThan(tester.getTopLeft(start).dx));

  final historySize = tester.getSize(history);
  final startSize = tester.getSize(start);
  expect(historySize.width, lessThan(startSize.width));
  expect(historySize.height, closeTo(startSize.height, 0.1));
});
```

- [ ] **Step 2: 写失败的一屏与兜底测试**

继续加入：

```dart
testWidgets('all learning cards fit above navigation at 360x640', (
  tester,
) async {
  _usePhoneSurface(tester);
  await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
  await tester.pumpAndSettle();

  final plan = find.byKey(const Key('learning-plan-overview-card'));
  final today = find.byKey(const Key('today-task-card'));
  final practice = find.byKey(const Key('sentence-practice-home-card'));
  final nav = find.byType(NavigationBar);

  expect(tester.getTopLeft(plan).dy, lessThan(tester.getTopLeft(today).dy));
  expect(tester.getTopLeft(today).dy, lessThan(tester.getTopLeft(practice).dy));
  expect(
    tester.getBottomRight(practice).dy,
    lessThanOrEqualTo(tester.getTopLeft(nav).dy),
  );

  final scrollable = tester.state<ScrollableState>(
    find.byType(Scrollable).first,
  );
  expect(scrollable.position.maxScrollExtent, 0);
});

testWidgets('setup and practice cards fit without a plan at 360x640', (
  tester,
) async {
  _usePhoneSurface(tester);
  await tester.pumpWidget(_screenWithHome(null));
  await tester.pumpAndSettle();

  final setup = find.byKey(const Key('learning-setup-card'));
  final practice = find.byKey(const Key('sentence-practice-home-card'));
  final nav = find.byType(NavigationBar);

  expect(setup, findsOneWidget);
  expect(practice, findsOneWidget);
  expect(
    tester.getBottomRight(practice).dy,
    lessThanOrEqualTo(tester.getTopLeft(nav).dy),
  );
  final scrollable = tester.state<ScrollableState>(
    find.byType(Scrollable).first,
  );
  expect(scrollable.position.maxScrollExtent, 0);
});

testWidgets('long plan title truncates without growing the cards', (
  tester,
) async {
  _usePhoneSurface(tester);
  const title = '英语入门示例与旅行商务综合学习资料超长标题';
  await tester.pumpWidget(_screenWithHome(_sampleHomeData(title: title)));
  await tester.pumpAndSettle();

  final titleText = tester.widget<Text>(find.text(title));
  expect(titleText.maxLines, 1);
  expect(tester.takeException(), isNull);
});

testWidgets('large text keeps a scroll fallback', (tester) async {
  _usePhoneSurface(tester);
  tester.platformDispatcher.textScaleFactorTestValue = 2;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
  await tester.pumpAndSettle();

  final scrollable = tester.state<ScrollableState>(
    find.byType(Scrollable).first,
  );
  expect(scrollable.position.maxScrollExtent, greaterThan(0));
  expect(tester.takeException(), isNull);
});
```

- [ ] **Step 3: 运行测试并确认失败**

Run:

```powershell
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "practice actions are ordered and only width-shrunk" -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "all learning cards fit above navigation at 360x640" -r expanded
```

Expected: FAIL，AI 造句卡仍有图标、按钮文案与顺序不符，三张卡无法全部位于导航上方。

- [ ] **Step 4: 重写 AI 造句卡**

在 `sentence_practice_home_card.dart` 中：

- 删除外层 `Padding`，由 `LearningHomeScreen` 统一控制外边距。
- 删除 `Icons.record_voice_over_outlined`。
- 使用 `SectionHeader(title: 'AI 造句', trailing: ...)`；进行中数量仍使用 `sentence-practice-in-progress-count` Key。
- 说明文字使用 `AppType.caption`。
- 操作区使用一个 `Row`：

```dart
Row(
  children: [
    OutlinedButton(
      key: const Key('sentence-practice-history'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: () =>
          context.push<void>(SentencePracticeHistoryScreen.route),
      child: const Text('查看记录'),
    ),
    const SizedBox(width: AppSpacing.sm),
    Expanded(
      child: FilledButton(
        key: const Key('sentence-practice-start'),
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () =>
            context.push<void>(SentencePracticeSetupScreen.route),
        child: const Text('开始训练'),
      ),
    ),
  ],
)
```

- [ ] **Step 5: 统一首页卡片间距**

在 `LearningHomeScreen` 中：

- `ListView.padding` 改为 `EdgeInsets.only(bottom: AppSpacing.lg)`。
- 计划卡顶部使用 `AppSpacing.lg`，卡片之间使用 `AppSpacing.md`。
- `SentencePracticeHomeCard` 外层使用 `Padding(fromLTRB(16, 12, 16, 16))`。
- 加载骨架高度同步压缩，避免加载完成后大幅跳动。

- [ ] **Step 6: 更新旧文案测试**

在 `learning_home_screen_test.dart` 中：

- 删除 `expect(find.text('专项练习'), findsOneWidget);`
- 将所有首页断言中的 `开始练习` 改为 `开始训练`。
- 将所有首页断言中的 `练习记录` 改为 `查看记录`。
- 保留 `sentence-practice-start` 打开 `/learning/sentence-practice` 的路由断言。
- 保留 `sentence-practice-history` 打开 `/learning/sentence-practice/history` 的路由断言。

- [ ] **Step 7: 运行目标测试**

Run:

```powershell
dart format lib/features/sentence_practice/presentation/widgets/sentence_practice_home_card.dart lib/features/local_learning/presentation/learning_home_screen.dart test/features/local_learning/presentation/learning_home_screen_test.dart
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "practice actions are ordered and only width-shrunk" -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "all learning cards fit above navigation at 360x640" -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "setup and practice cards fit without a plan at 360x640" -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "large text keeps a scroll fallback" -r expanded
```

Expected: 四个目标测试全部 PASS。

- [ ] **Step 8: 运行回归检查**

Run:

```powershell
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart -r expanded
flutter test test/features/home/home_shell_test.dart -r expanded
flutter analyze
```

Expected: 两组测试全部 PASS，`flutter analyze` 无问题。

- [ ] **Step 9: 提交**

```powershell
git add lib/features/sentence_practice/presentation/widgets/sentence_practice_home_card.dart lib/features/local_learning/presentation/learning_home_screen.dart test/features/local_learning/presentation/learning_home_screen_test.dart
git commit -m "feat(ui): 优化造句卡片操作布局" -m "移除图标，缩小查看记录按钮宽度，并将开始训练设为主操作。"
```



