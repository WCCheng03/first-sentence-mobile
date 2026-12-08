# 学习记录卡片布局统一 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** 统一首页与学习记录页的卡片外轮廓，同时保留 48dp 日期触控区。

**Architecture:** 首页所有卡片改用 12dp 横向页面内边距；学习记录卡和记录页月历卡使用零内边距容器，标题、统计和操作区单独补 16dp 内边距，月历横向铺满。

**Tech Stack:** Flutter, Dart, flutter_test

**Spec:** `docs/superpowers/specs/2026-12-08-learning-record-card-layout-design.md`

## Global Constraints

- 360px 屏幕下月历日期格至少 48×48dp。
- 不修改数据、路由、颜色、字体和交互行为。
- 只运行相关页面测试和 `flutter analyze`。

## Review Focus

- 其它首页卡片与学习记录卡左右边界不一致。
- 学习记录卡文字与按钮仍贴卡片边缘。
- 月历铺满后日期格宽度低于 48dp。
- 记录页内容与月历卡左右边界不一致。
- 大字号下新增 Padding 导致溢出。

---

### Task 1: 统一学习记录卡片布局

**Files:**
- Modify: `lib/features/local_learning/presentation/learning_home_screen.dart`
- Modify: `lib/features/local_learning/presentation/widgets/learning_activity_card.dart`
- Modify: `lib/features/local_learning/presentation/learning_activity_screen.dart`
- Test: `test/features/local_learning/presentation/learning_home_screen_test.dart`
- Test: `test/features/local_learning/presentation/learning_activity_screen_test.dart`

**Interfaces:**
- Consumes: `AppSpacing.md` = 12dp, `AppSpacing.lg` = 16dp.
- Produces: 首页四类卡片共享相同横向边界；学习记录内容区与月历区可分别控制 Padding。

- [x] **Step 1: 写失败测试**

在首页测试中断言计划卡、今日任务卡、AI 造句卡和学习记录卡的左右边界一致，并断言学习记录内容区距卡片边缘 16dp。记录页测试断言月历卡左边界为 12dp。

- [x] **Step 2: 运行相关测试确认失败**

Run: `flutter test test/features/local_learning/presentation/learning_home_screen_test.dart test/features/local_learning/presentation/learning_activity_screen_test.dart`
Expected: FAIL，学习记录卡仍比其它卡片更宽或内容仍贴边。

- [x] **Step 3: 实施布局**

首页所有卡片横向 Padding 改为 `AppSpacing.md`。学习记录卡和记录页月历卡改用零卡片内边距，标题、统计、按钮和摘要补 `AppSpacing.lg` 横向 Padding，月历保持铺满。

- [x] **Step 4: 验证**

Run: `flutter test test/features/local_learning/presentation/learning_home_screen_test.dart test/features/local_learning/presentation/learning_activity_screen_test.dart`
Expected: PASS

Run: `flutter analyze`
Expected: No issues found.