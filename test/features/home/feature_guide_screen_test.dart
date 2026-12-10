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

    expect(find.textContaining('数据库快照'), findsWidgets);
    expect(find.textContaining('文本模型与语音识别、语音合成分开切换'), findsOneWidget);
    expect(find.textContaining('开始录音时锁定'), findsOneWidget);
    expect(find.textContaining('首次向一个完整地址上传前'), findsOneWidget);
    expect(find.textContaining('只提供 MiMo 语音识别'), findsOneWidget);
    expect(find.textContaining('不开放自定义语音厂商'), findsOneWidget);
    expect(find.textContaining('自定义语音地址只允许 HTTPS'), findsNothing);
    expect(find.textContaining('前台请求不会自动重试或跨引擎回退'), findsOneWidget);
    expect(find.textContaining('只有显式选择并加密后才随快照导出'), findsOneWidget);
    expect(find.textContaining('Fish 配置可指定独立朗读默认音色'), findsOneWidget);
    expect(find.textContaining('AI 对话语音和单词发音可分别设置'), findsOneWidget);
    expect(find.textContaining('新建对话直接使用 AI 对话默认语音'), findsOneWidget);
    expect(find.textContaining('不再选择语音服务或语音配置'), findsOneWidget);
    expect(find.textContaining('语音输入使用 MiMo'), findsNothing);
    expect(find.textContaining('新建对话时固定选择 MiMo 或 Fish Audio'), findsNothing);
    expect(find.textContaining('学习完成后，再提醒当天尚未进行的 AI 对话'), findsOneWidget);
    expect(find.textContaining('导入后仍需在学习计划中选择'), findsOneWidget);
    expect(find.textContaining('本机加密临时文件'), findsOneWidget);
  });
}
