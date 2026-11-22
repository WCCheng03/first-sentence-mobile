import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/stat_tile.dart';

Widget _grid({required double textScale}) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(400, 600),
        textScaler: TextScaler.linear(textScale),
      ),
      child: const Scaffold(
        body: Padding(
          padding: EdgeInsets.all(AppSpacing.lg),
          child: StatTileGrid(
            children: [
              StatTile(label: '新词', value: '4'),
              StatTile(label: '待复习', value: '6'),
              StatTile(label: '已完成', value: '8/10'),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('normal text keeps the stats in one row', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_grid(textScale: 1));

    final first = tester.getTopLeft(find.text('新词'));
    final second = tester.getTopLeft(find.text('待复习'));
    final third = tester.getTopLeft(find.text('已完成'));
    expect(second.dy, first.dy);
    expect(third.dy, first.dy);
  });

  testWidgets('large text switches the stats to two columns', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_grid(textScale: 1.6));

    final first = tester.getTopLeft(find.text('新词'));
    final second = tester.getTopLeft(find.text('待复习'));
    final third = tester.getTopLeft(find.text('已完成'));
    expect(second.dy, first.dy);
    expect(third.dy, greaterThan(first.dy));
  });

  testWidgets('completion summary wraps without overflow at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const MediaQuery(
          data: MediaQueryData(
            size: Size(320, 600),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: Padding(
              padding: EdgeInsets.all(AppSpacing.lg),
              child: CompletionBar(
                percent: 100,
                learned: 120,
                mastered: 86,
                total: 120,
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('已完成 · 120 / 120 词'), findsOneWidget);
  });
}
