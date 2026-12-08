# 学习记录与月历统计 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在学习首页增加当月学习记录卡，并提供可切换历史月份、查看每日新学/复习单词的完整学习记录页。

**Architecture:** 复用现有 `daily_items`、`review_events` 和 `canonical_words`，新增按月读模型和响应式 provider。首页卡片和记录页共享月历组件；首页只允许点击有活动日期，记录页允许选择任意日期。现有学习备份继续负责持久化，不新增重复记录表。

**Tech Stack:** Flutter、Material 3、Riverpod、Drift、go_router、flutter_test

**Spec:** `docs/superpowers/specs/2026-12-08-learning-activity-history-design.md`

## Global Constraints

- 首页允许滚动，不再要求所有卡片一屏显示。
- 计划卡移除“查看统计”；学习记录入口由新统计卡承担。
- 首页统计卡放在 AI 造句卡之后，显示当前月完整月历和本月摘要。
- 首页只有有活动日期可点击；无活动日期不可点击。
- 首页“查看完整记录”打开当前月并选中今天。
- 首页有活动日期点击后打开 `/learning/records?date=YYYY-MM-DD` 并选中该日期。
- 记录页允许选择任意日期，包括无活动日期。
- 每日记录按“新学 / 复习”分组；同一词同日多次复习只显示一行并显示次数。
- 新词完成产生的 FSRS 事件不计入复习分组或复习次数。
- 月摘要使用“学习 X 天 / 新学 X 词 / 复习 X 次”。
- 历史记录保存在现有 `daily_items` 和 `review_events`，随现有学习备份导出和恢复。
- 主动“清空/重置资料进度”时，相关记录按现有语义清除。
- 不新增数据库表或数据库迁移。
- Git 提交标题和说明必须使用中文。

## Review Focus

- 新词完成事件不能被误算为复习；由 Task 1 的数据层测试覆盖。
- 本地月份边界不能混入相邻月份；由 Task 1 的月份边界测试覆盖。
- 同一词同日多次复习必须去重但保留次数；由 Task 1 和 Task 3 的展示测试覆盖。
- 首页活动日期与无活动日期的点击行为必须不同；由 Task 2 的导航测试覆盖。
- 历史单词在计划语言或资料变化后仍可显示；由 Task 1 的历史读取测试覆盖。
- 学习记录必须随现有备份恢复；复用现有 backup round-trip 测试并在 Task 3 回归中执行。

---

### Task 1: 月度学习活动读模型与查询

**Files:**
- Modify: `lib/features/local_learning/domain/learning_progress_models.dart`
- Create: `lib/features/local_learning/data/learning_activity_repository.dart`
- Modify: `lib/features/local_learning/application/local_learning_providers.dart`
- Test: `test/features/local_learning/data/learning_activity_repository_test.dart`

**Interfaces:**
- Consumes: `LearningPlan`、`LearningClock`、`AppDatabase`、`LearningLibraryRepository`、`DailyItem`、`ReviewEvent`。
- Produces:
  - `Stream<LearningActivityData?> watchMonth(LearningPlan plan, DateTime month)`
  - `learningActivityProvider(DateTime month)` 的 `StreamProvider.autoDispose.family<LearningActivityData?, DateTime>`
  - `LearningActivityData`、`LearningDayActivity`、`LearningActivityWord`。

- [ ] **Step 1: 写数据层失败测试**

在 `learning_activity_repository_test.dart` 中覆盖：

```dart
test('monthly activity excludes new-word completion events from reviews', () async {
  // 同一本地日期：
  // - 一个已完成 new item
  // - 一个对应的 FSRS ReviewEvent
  // 期望：newWords 包含该词，reviewedWords 为空，reviewEventCount == 0。
});

test('monthly activity dedupes repeated reviews per day but counts events monthly', () async {
  // 同一天同一词两条有效复习事件。
  // 期望：当天 reviewedWords 只有一行，reviewCount == 2；
  // 月摘要 reviewEventCount == 2。
});

test('monthly activity keeps historical words after language change', () async {
  // 创建旧语言学习记录后，将当前计划改为另一语言。
  // 期望：旧月份仍能返回该词和对应活动。
});

test('monthly activity excludes adjacent months', () async {
  // 在目标月前后各插入一条记录。
  // 期望：只返回目标月份。
});

test('monthly activity returns empty data for an empty month', () async {
  // 期望：days 为空，activeDayCount == 0，newWordCount == 0，reviewEventCount == 0。
});
```

测试数据使用内存 Drift 数据库、`FixedLearningClock` 和现有学习资料夹具；不要 mock 数据库查询。

- [ ] **Step 2: 运行测试并确认失败**

Run:

```powershell
flutter test test/features/local_learning/data/learning_activity_repository_test.dart -r expanded
```

Expected: FAIL，读模型、仓库和 provider 尚不存在。

- [ ] **Step 3: 增加读模型**

在 `learning_progress_models.dart` 中加入：

```dart
class LearningActivityData {
  const LearningActivityData({
    required this.plan,
    required this.month,
    required this.days,
    required this.activeDayCount,
    required this.newWordCount,
    required this.reviewEventCount,
  });

  final LearningPlan plan;
  final DateTime month;
  final List<LearningDayActivity> days;
  final int activeDayCount;
  final int newWordCount;
  final int reviewEventCount;
}

class LearningDayActivity {
  const LearningDayActivity({
    required this.localDate,
    required this.newWords,
    required this.reviewedWords,
  });

  final String localDate;
  final List<LearningActivityWord> newWords;
  final List<LearningActivityWord> reviewedWords;

  bool get hasActivity => newWords.isNotEmpty || reviewedWords.isNotEmpty;
}

class LearningActivityWord {
  const LearningActivityWord({
    required this.wordKey,
    required this.word,
    this.reviewCount = 1,
  });

  final String wordKey;
  final CanonicalWord? word;
  final int reviewCount;
}
```

- [ ] **Step 4: 实现按月查询**

在 `learning_activity_repository.dart` 中实现：

```dart
class LearningActivityRepository {
  LearningActivityRepository(
    AppDatabase database, {
    required LearningLibraryRepository library,
    required LearningClock clock,
  });

  Stream<LearningActivityData?> watchMonth(
    LearningPlan plan,
    DateTime month,
  );
}
```

查询规则：

- 月份统一规范到本地当月第一天。
- 用 `clock.startOfLocalDay` 计算本地月份边界。
- `daily_items` 只读取目标计划、目标本地月份。
- 新学词只取 `itemType == newItem` 且 `status == done`。
- `review_events` 用 UTC 时间范围读取，再用 `clock.localDate` 分组。
- 建立 `(localDate, wordKey) -> itemType` 映射；对应 new item 的事件排除，对应 review item 或没有对应 new item 的事件算有效复习。
- 同一日期同一词的多条复习事件合并为一行，累计 `reviewCount`。
- 单词内容通过 `findCanonicalWordsByKeys(keys)` 批量读取，不传 `materialIds`。
- 月摘要：`newWordCount` 为整月去重新学词数，`reviewEventCount` 为有效复习事件总数。
- 用 `watchLatestSnapshot` 监听 `learning_plans`、`daily_items`、`review_events`、`canonical_words`、`canonical_word_sources`、`source_words`、`learning_packs`。

- [ ] **Step 5: 增加 Riverpod provider**

在 `local_learning_providers.dart` 中加入：

```dart
final learningActivityRepositoryProvider = Provider<LearningActivityRepository>((ref) {
  return LearningActivityRepository(
    ref.watch(appDatabaseProvider),
    library: ref.watch(libraryRepositoryProvider),
    clock: ref.watch(learningClockProvider),
  );
});

final learningActivityProvider = StreamProvider.autoDispose
    .family<LearningActivityData?, DateTime>((ref, month) {
      final context = ref.watch(learningPlanContextProvider).valueOrNull;
      if (context == null) {
        return Stream.value(null);
      }
      return ref
          .watch(learningActivityRepositoryProvider)
          .watchMonth(context.plan, month);
    });
```

- [ ] **Step 6: 运行数据层测试**

Run:

```powershell
dart format lib/features/local_learning/domain/learning_progress_models.dart lib/features/local_learning/data/learning_activity_repository.dart lib/features/local_learning/application/local_learning_providers.dart test/features/local_learning/data/learning_activity_repository_test.dart
flutter test test/features/local_learning/data/learning_activity_repository_test.dart -r expanded
flutter test test/features/local_learning/data/learning_backup_service_test.dart -r expanded
```

Expected: 新增数据层测试全部 PASS；现有 backup round-trip 测试全部 PASS。

- [ ] **Step 7: 提交**

```powershell
git add lib/features/local_learning/domain/learning_progress_models.dart lib/features/local_learning/data/learning_activity_repository.dart lib/features/local_learning/application/local_learning_providers.dart test/features/local_learning/data/learning_activity_repository_test.dart
git commit -m "feat(learning): 增加月度学习活动查询" -m "按月汇总新学与有效复习，并保留历史单词内容。"
```

---

### Task 2: 首页学习记录卡与月历组件

**Files:**
- Create: `lib/features/local_learning/presentation/widgets/learning_month_calendar.dart`
- Create: `lib/features/local_learning/presentation/widgets/learning_activity_card.dart`
- Modify: `lib/features/local_learning/presentation/learning_home_screen.dart`
- Modify: `test/features/local_learning/presentation/learning_home_screen_test.dart`

**Interfaces:**
- Consumes: `learningActivityProvider(DateTime month)`、`LearningActivityData`、`LearningDayActivity`。
- Produces:
  - `LearningMonthCalendar` 可复用月历组件
  - `LearningActivityCard` 首页统计卡
  - 首页日期点击路由 `/learning/records?date=YYYY-MM-DD`
  - 计划卡不再包含“查看统计”

- [ ] **Step 1: 写首页与月历失败测试**

在 `learning_home_screen_test.dart` 中增加：

```dart
testWidgets('activity card shows current month summary and active dates', (tester) async {
  // 360x640 或更高视口。
  // 期望找到 learning-activity-card、当前月份、学习天数、新学词、复习次数。
});

testWidgets('active home date opens records with selected date', (tester) async {
  // 点击 Key('activity-day-2026-12-08')。
  // 期望路由文本为 /learning/records?date=2026-12-08。
});

testWidgets('inactive home date does not navigate', (tester) async {
  // 点击无活动日期。
  // 期望仍停留在 /home。
});

testWidgets('view all records opens records without date', (tester) async {
  // 点击 Key('learning-activity-view-all')。
  // 期望路由文本为 /learning/records。
});

testWidgets('no plan hides activity card', (tester) async {
  // learningHomeProvider 为 null 时，learning-activity-card 不存在。
});
```

同时更新旧测试：

- 删除计划卡“查看统计”存在性断言。
- 将旧的 `maxScrollExtent == 0` 单屏断言改为“页面允许滚动且可滚动到学习记录卡”。
- 保留计划卡“调整计划”和今日任务入口测试。

- [ ] **Step 2: 运行测试并确认失败**

Run:

```powershell
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "activity card shows current month summary and active dates" -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart --plain-name "active home date opens records with selected date" -r expanded
```

Expected: FAIL，统计卡、月历和路由尚不存在，计划卡仍有“查看统计”。

- [ ] **Step 3: 实现月历组件**

`LearningMonthCalendar` 使用 7 列，周一为第一列。每个日期提供稳定 Key：

```dart
Key('activity-day-$localDate')
```

Props：

```dart
class LearningMonthCalendar extends StatelessWidget {
  const LearningMonthCalendar({
    super.key,
    required this.month,
    required this.days,
    this.selectedDate,
    this.onDateTap,
    this.activeDatesOnly = false,
    this.compact = false,
  });

  final DateTime month;
  final Map<String, LearningDayActivity> days;
  final String? selectedDate;
  final ValueChanged<String>? onDateTap;
  final bool activeDatesOnly;
  final bool compact;
}
```

行为：

- `activeDatesOnly == true` 时只有 `days[date].hasActivity` 的日期可点击。
- 无活动日期在首页无点击反馈。
- 活动强度按当天去重单词数：1–2、3–5、6+。
- 今天有描边，选中日期有填充。
- 月历本身不负责导航，只把本地日期字符串交给 `onDateTap`。

- [ ] **Step 4: 实现首页统计卡**

`LearningActivityCard` 是 `ConsumerWidget`：

- 读取当前月份的 `learningActivityProvider`。
- loading 时显示紧凑骨架。
- error 时显示卡片内错误提示和重试。
- data 为空时不显示。
- 标题、当前月份、完整月历、摘要、`查看完整记录` 按钮。
- 有活动日期点击：

```dart
context.push('/learning/records?date=$localDate');
```

- 查看完整记录：

```dart
context.push('/learning/records');
```

- 卡片 Key：`learning-activity-card`。
- 按钮 Key：`learning-activity-view-all`。

- [ ] **Step 5: 移除计划卡“查看统计”并插入统计卡**

在 `learning_home_screen.dart`：

- 删除计划卡进度行中的“查看统计” TextButton。
- 保留计划标题、调整计划、百分比、进度条和紧凑指标。
- 在 `SentencePracticeHomeCard` 之后插入 `LearningActivityCard`。
- 卡片外边距统一使用 `AppSpacing.lg` 水平间距。
- 保持 `ListView` 和 `RefreshIndicator`，允许纵向滚动。

- [ ] **Step 6: 运行首页测试**

Run:

```powershell
dart format lib/features/local_learning/presentation/widgets/learning_month_calendar.dart lib/features/local_learning/presentation/widgets/learning_activity_card.dart lib/features/local_learning/presentation/learning_home_screen.dart test/features/local_learning/presentation/learning_home_screen_test.dart
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart -r expanded
```

Expected: 首页测试全部 PASS，包含滚动到统计卡、日期点击和计划卡入口变化。

- [ ] **Step 7: 提交**

```powershell
git add lib/features/local_learning/presentation/widgets/learning_month_calendar.dart lib/features/local_learning/presentation/widgets/learning_activity_card.dart lib/features/local_learning/presentation/learning_home_screen.dart test/features/local_learning/presentation/learning_home_screen_test.dart
git commit -m "feat(ui): 增加首页学习记录卡" -m "展示当前月热力日历和累计数据，并移除计划卡统计入口。"
```

---

### Task 3: 完整学习记录页与路由

**Files:**
- Create: `lib/features/local_learning/presentation/learning_activity_screen.dart`
- Modify: `lib/app_router.dart`
- Modify: `test/features/local_learning/presentation/learning_home_screen_test.dart`
- Create: `test/features/local_learning/presentation/learning_activity_screen_test.dart`
- Modify: `test/app_router_test.dart`

**Interfaces:**
- Consumes: `LearningMonthCalendar`、`learningActivityProvider(DateTime month)`、`LearningActivityData`。
- Produces:
  - `LearningActivityScreen.route = '/learning/records'`
  - `LearningActivityScreen({DateTime? initialDate})`
  - 可选 query 参数 `date=YYYY-MM-DD`

- [ ] **Step 1: 写记录页失败测试**

在 `learning_activity_screen_test.dart` 中覆盖：

```dart
testWidgets('records default to current month and today', (tester) async {
  // 期望当前月标题和今天选中。
});

testWidgets('records select date from query', (tester) async {
  // initialDate 为 2026-11-14 时选中该日期。
});

testWidgets('records switch to previous month and disable future', (tester) async {
  // 点击上个月后数据更新；当前月下下月按钮禁用。
});

testWidgets('records show new and review groups', (tester) async {
  // 新学和复习分组各自显示单词；空分组不显示标题。
});

testWidgets('records show empty day and empty month states', (tester) async {
  // 无活动日期显示空状态；无活动月份保留月历并显示零摘要。
});

testWidgets('records open word detail from a word row', (tester) async {
  // 点击词条后路由包含 /word?planId=...&wordId=...。
});

testWidgets('records remain usable with 3x text', (tester) async {
  // 月历和单词行无 overflow，页面可滚动。
});
```

- [ ] **Step 2: 运行测试并确认失败**

Run:

```powershell
flutter test test/features/local_learning/presentation/learning_activity_screen_test.dart -r expanded
```

Expected: FAIL，记录页和路由尚不存在。

- [ ] **Step 3: 实现记录页**

`LearningActivityScreen` 使用 `ConsumerStatefulWidget` 保存：

- `DateTime _month`
- `String _selectedDate`
- `bool _monthChangedByUser`

初始化规则：

- 有 `initialDate`：显示其月份并选中该日期。
- 无 `initialDate`：显示当前月并选中今天。
- 切换月份后：历史月份选最近有活动日期，否则第一天；当前月份选今天。

页面使用 `ListView`：

- AppBar：`学习记录`
- 月份切换行
- `LearningMonthCalendar(activeDatesOnly: false)`
- 月摘要
- 选中日期标题
- `新学` 分组
- `复习` 分组
- 空状态

记录页内所有日期可点击；点击无活动日期只更新空状态，不跳回首页。

- [ ] **Step 4: 实现每日单词行**

单词行显示：

- 单词 headword
- 第一条释义
- 新学标记或 `复习 N 次`
- 右侧 chevron

点击有内容单词：

```dart
context.push(
  '/word?planId=${Uri.encodeQueryComponent(planId)}'
  '&wordId=${Uri.encodeQueryComponent(wordKey)}',
);
```

`word == null` 时显示 `已删除词条`，不可点击。

- [ ] **Step 5: 接入路由**

在 `app_router.dart` 中加入：

```dart
GoRoute(
  path: LearningActivityScreen.route,
  builder: (_, state) => LearningActivityScreen(
    initialDate: DateTime.tryParse(
      state.uri.queryParameters['date'] ?? '',
    ),
  ),
),
```

保留 `/stats` 路由不变。

- [ ] **Step 6: 运行记录页与首页路由测试**

Run:

```powershell
dart format lib/features/local_learning/presentation/learning_activity_screen.dart lib/app_router.dart test/features/local_learning/presentation/learning_activity_screen_test.dart test/features/local_learning/presentation/learning_home_screen_test.dart test/app_router_test.dart
flutter test test/features/local_learning/presentation/learning_activity_screen_test.dart -r expanded
flutter test test/features/local_learning/presentation/learning_home_screen_test.dart -r expanded
flutter test test/app_router_test.dart -r expanded
```

Expected: 三组测试全部 PASS。

- [ ] **Step 7: 运行持久化与全量回归**

Run:

```powershell
flutter test test/features/local_learning/data/learning_activity_repository_test.dart -r expanded
flutter test test/features/local_learning/data/learning_backup_service_test.dart -r expanded
flutter test -r expanded
flutter analyze
```

Expected: 学习记录在 backup round-trip 测试中保持；全量测试全部 PASS；静态分析无问题。

- [ ] **Step 8: 提交**

```powershell
git add lib/features/local_learning/presentation/learning_activity_screen.dart lib/app_router.dart test/features/local_learning/presentation/learning_activity_screen_test.dart test/features/local_learning/presentation/learning_home_screen_test.dart test/app_router_test.dart
git commit -m "feat(ui): 增加完整学习记录页" -m "支持月历切换、每日新学复习分组和单词详情跳转。"
```

