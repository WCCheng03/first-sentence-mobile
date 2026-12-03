import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/home/presentation/feature_guide_screen.dart';

void main() {
  testWidgets('feature guide describes DB-only config migration', (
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
    expect(
      find.text('每个新对话选择 MiMo 或 Fish Audio，再用普通聊天或结构化场景练习。'),
      findsOneWidget,
    );
    expect(
      find.text('MiMo 使用对话角色；Fish Audio 使用已保存的参考音频，不使用角色。'),
      findsOneWidget,
    );
    expect(find.text('仅用于 MiMo，可在新建对话的 MiMo 角色步骤进入管理。'), findsOneWidget);
    expect(
      find.text('语音输入使用 MiMo ASR（需 MiMo Key）；回复朗读按会话选择 MiMo 或 Fish Audio。'),
      findsOneWidget,
    );
    expect(find.textContaining('设为默认'), findsNothing);
    expect(find.textContaining('默认角色'), findsNothing);
  });
}
