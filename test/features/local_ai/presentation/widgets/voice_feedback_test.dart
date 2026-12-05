import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('status panel exposes one recovery action', (tester) async {
    var retried = 0;

    await tester.pumpWidget(
      _host(
        VoiceStatusPanel(
          title: '读取失败',
          message: '请重试',
          tone: VoiceStatusTone.error,
          actionLabel: '重试',
          onAction: () => retried++,
          actionKey: const Key('status-retry'),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('status-retry')));
    expect(retried, 1);
  });

  testWidgets('empty state does not add a duplicate action', (tester) async {
    await tester.pumpWidget(
      _host(const VoiceEmptyState(title: '还没有声音', message: '使用页面顶部的新建入口添加声音。')),
    );

    expect(find.text('还没有声音'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('delete dialog keeps service consequence text', (tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () async {
                  result = await showVoiceDeleteConfirmation(
                    context,
                    body: '已有对话仍会保留原声音快照。',
                  );
                },
                child: const Text('打开'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('删除声音？'), findsOneWidget);
    expect(find.text('已有对话仍会保留原声音快照。'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });
}
