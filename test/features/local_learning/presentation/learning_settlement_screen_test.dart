import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_settlement_screen.dart';

import '../../../support/harness.dart';

final DateTime _nextReviewAt = DateTime.utc(2026, 10, 23, 8);

const _settlementData = LearningSettlementData(
  completedCount: 8,
  totalCount: 10,
  newCount: 4,
  reviewCount: 6,
  nextReviewAt: null,
);

Widget _screenWithSettlement(
  LearningSettlementData data, {
  VoidCallback? onHome,
  VoidCallback? onStats,
}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: LearningSettlementScreen(
      data: data,
      onHome: onHome,
      onStats: onStats,
    ),
  );
}

Widget _providerScreenWithSettlement(LearningSettlementData? data) {
  return ProviderScope(
    overrides: [
      learningSettlementProvider.overrideWith((ref) => Stream.value(data)),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: const LearningSettlementScreen(),
    ),
  );
}

void main() {
  testWidgets('settlement has no AI consolidation button', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(_providerScreenWithSettlement(_settlementData));
    await tester.pumpAndSettle();

    expect(find.text('用 AI 对话巩固今天的词'), findsNothing);
    expect(find.textContaining('AI'), findsNothing);
    expect(find.text('返回学习首页'), findsOneWidget);
    expect(find.text('查看统计'), findsOneWidget);
  });

  testWidgets('settlement shows local completion and review summary', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithSettlement(
        LearningSettlementData(
          completedCount: 8,
          totalCount: 10,
          newCount: 4,
          reviewCount: 6,
          nextReviewAt: _nextReviewAt,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('8 / 10 个词'), findsOneWidget);
    expect(find.text('4'), findsWidgets);
    expect(find.text('6'), findsWidgets);
    expect(find.textContaining('下次复习'), findsOneWidget);
  });

  testWidgets('settlement actions use supplied local navigation callbacks', (
    tester,
  ) async {
    useTallSurface(tester);
    var homeCalls = 0;
    var statsCalls = 0;
    await tester.pumpWidget(
      _screenWithSettlement(
        _settlementData,
        onHome: () => homeCalls++,
        onStats: () => statsCalls++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('返回学习首页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看统计'));
    await tester.pumpAndSettle();

    expect(homeCalls, 1);
    expect(statsCalls, 1);
  });
}
