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
    expect(find.text('角色保存声音和导演提示词，可创建、编辑并试演。'), findsOneWidget);
    expect(find.textContaining('设为默认'), findsNothing);
    expect(find.textContaining('默认角色'), findsNothing);
  });
}
