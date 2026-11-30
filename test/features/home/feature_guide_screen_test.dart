import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/home/presentation/feature_guide_screen.dart';

void main() {
  testWidgets('feature guide describes current app capabilities', (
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
    expect(find.textContaining('默认提供英语'), findsOneWidget);
    expect(find.textContaining('按身份和说话风格'), findsOneWidget);
    expect(find.textContaining('翻译成中文'), findsOneWidget);
    expect(find.textContaining('学习提醒'), findsOneWidget);
    expect(find.textContaining('口令加密密钥信封'), findsOneWidget);
  });
}
