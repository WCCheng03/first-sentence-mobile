import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/home/presentation/feature_guide_screen.dart';

import '../../support/harness.dart';

void main() {
  testWidgets('feature guide explains AI sentence practice boundaries', (
    tester,
  ) async {
    useTallSurface(tester, size: const Size(1000, 4000));
    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: const FeatureGuideScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('AI 造句专项'), findsOneWidget);
    expect(find.textContaining('不进入每日任务'), findsOneWidget);
    expect(find.textContaining('不是连续聊天'), findsOneWidget);
    expect(find.textContaining('文字/语音'), findsOneWidget);
    expect(find.textContaining('只评转写'), findsOneWidget);
    expect(find.textContaining('不保存录音'), findsOneWidget);
  });

  testWidgets('feature guide centralizes feature and page explanations', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: const FeatureGuideScreen()),
    );
    await tester.pump();

    expect(find.textContaining('统一配置'), findsNothing);
    expect(find.textContaining('数据库快照'), findsWidgets);
    expect(find.textContaining('新建对话时固定选择 MiMo 或 Fish Audio'), findsOneWidget);
    expect(find.textContaining('Fish 与 MiMo 使用一致的声音卡片'), findsOneWidget);
    expect(find.textContaining('系统预设和自定义声音都可在管理和新建对话时试听'), findsOneWidget);
    expect(find.textContaining('新建 Fish 对话时从声音库选择'), findsOneWidget);
    expect(find.textContaining('角色人设和上下文会用于对话'), findsOneWidget);
    expect(find.textContaining('Fish Audio 不使用角色的 MiMo 音色配置'), findsOneWidget);
    expect(
      find.textContaining('Fish Audio 使用已保存的 reference_id 和模型'),
      findsNothing,
    );
    expect(find.textContaining('服务失败时不会自动改用另一个服务'), findsOneWidget);
    expect(find.textContaining('Fish Key 读取失败不会隐藏声音列表'), findsOneWidget);
    expect(find.textContaining('添加 Fish 声音'), findsNothing);
    expect(find.textContaining('Fish 不可试听'), findsNothing);
    expect(find.textContaining('学习完成后，再提醒当天尚未进行的 AI 对话'), findsOneWidget);
    expect(find.textContaining('导入后仍需在学习计划中选择'), findsOneWidget);
    expect(find.textContaining('本机加密临时文件'), findsOneWidget);
    expect(find.textContaining('设为默认'), findsNothing);
    expect(find.textContaining('默认角色'), findsNothing);
  });
}
