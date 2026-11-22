import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/state_views.dart';

Widget _host(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('offers a retry button for an ordinary failure', (tester) async {
    await tester.pumpWidget(_host(ErrorView(message: '请求失败', onRetry: () {})));

    expect(find.widgetWithText(OutlinedButton, '重试'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });

  testWidgets('a retired API version drops the retry and asks for an upgrade', (
    tester,
  ) async {
    var retried = false;
    await tester.pumpWidget(
      _host(
        ErrorView(
          message: '接口版本已下线，请升级到最新版本',
          requestId: 'rq-gone',
          onRetry: () => retried = true,
          upgradeRequired: true,
        ),
      ),
    );

    // Retrying a 410 can never succeed, so the button must not be offered --
    // even though the caller passed an onRetry callback.
    expect(find.widgetWithText(OutlinedButton, '重试'), findsNothing);
    expect(find.byIcon(Icons.system_update_alt), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    expect(find.text('接口版本已下线，请升级到最新版本'), findsOneWidget);
    expect(find.textContaining('当前客户端版本已停止服务'), findsOneWidget);
    expect(find.textContaining('requestId: rq-gone'), findsOneWidget);
    expect(retried, isFalse);
  });

  testWidgets('upgradeRequired without a retry callback still renders', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const ErrorView(message: '接口版本已下线', upgradeRequired: true)),
    );

    expect(find.byIcon(Icons.system_update_alt), findsOneWidget);
    expect(find.byType(OutlinedButton), findsNothing);
  });
}
