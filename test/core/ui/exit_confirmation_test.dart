import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ui/exit_confirmation.dart';

import '../../support/harness.dart';

const _hintKey = Key('exit-confirmation-hint');

void main() {
  /// Records real exit attempts without touching the host platform.
  /// Other calls on this channel (SystemChrome, SystemSound) are unrelated.
  List<String> mockSystemNavigator() {
    final methods = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') {
        methods.add(call.method);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    return methods;
  }

  /// Restores the debug flag before the test body ends: flutter_test verifies
  /// foundation debug variables are unset as soon as the body returns.
  Future<void> withPlatformOverride(
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<BuildContext> pumpScope(
    WidgetTester tester, {
    bool? enabled,
    DateTime Function()? clock,
  }) async {
    await tester.pumpWidget(
      wrapApp(
        ExitConfirmationScope(
          enabled: enabled,
          clock: clock,
          child: const Scaffold(body: Center(child: Text('home'))),
        ),
        scaffold: false,
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.text('home'));
  }

  Future<void> swipeBack(WidgetTester tester, BuildContext context) async {
    await Navigator.of(context).maybePop();
    await tester.pumpAndSettle();
  }

  testWidgets('first swipe shows a centered translucent floating hint', (
    tester,
  ) async {
    final methods = mockSystemNavigator();
    var now = DateTime.utc(2026, 1, 1);
    final context = await pumpScope(tester, enabled: true, clock: () => now);

    await swipeBack(tester, context);

    expect(find.text('再操作一遍退出'), findsOneWidget);
    expect(find.byKey(_hintKey), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(methods, isEmpty);

    final hintCenter = tester.getCenter(find.byKey(_hintKey));
    final screenCenter = tester.getCenter(find.byType(Scaffold));
    expect(hintCenter.dx, closeTo(screenCenter.dx, 1));
    expect(hintCenter.dy, closeTo(screenCenter.dy, 1));

    final container = tester.widget<Container>(find.byKey(_hintKey));
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color!.a, greaterThan(0));
    expect(decoration.color!.a, lessThan(1));

    // The hint sits outside the Scaffold's Material, so without an explicit
    // decoration it inherits DefaultTextStyle.fallback's yellow double
    // underline in debug builds. Check the merged (effective) style.
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byKey(_hintKey),
        matching: find.byType(RichText),
      ),
    );
    expect(paragraph.text.style?.decoration, TextDecoration.none);
  });

  testWidgets('second swipe inside the window exits', (tester) async {
    final methods = mockSystemNavigator();
    var now = DateTime.utc(2026, 1, 1);
    final context = await pumpScope(tester, enabled: true, clock: () => now);

    await swipeBack(tester, context);
    now = now.add(const Duration(milliseconds: 800));
    await swipeBack(tester, context);

    expect(methods, ['SystemNavigator.pop']);
  });

  testWidgets('hint disappears after one second but the window stays open', (
    tester,
  ) async {
    final methods = mockSystemNavigator();
    var now = DateTime.utc(2026, 1, 1);
    final context = await pumpScope(tester, enabled: true, clock: () => now);

    await swipeBack(tester, context);
    expect(find.byKey(_hintKey), findsOneWidget);

    await tester.pump(const Duration(seconds: 1, milliseconds: 50));

    expect(find.byKey(_hintKey), findsNothing);
    now = now.add(const Duration(milliseconds: 800));
    await swipeBack(tester, context);
    expect(methods, ['SystemNavigator.pop']);
  });

  testWidgets('a swipe after the window restarts the two-step sequence', (
    tester,
  ) async {
    final methods = mockSystemNavigator();
    var now = DateTime.utc(2026, 1, 1);
    final context = await pumpScope(tester, enabled: true, clock: () => now);

    await swipeBack(tester, context);

    now = now.add(const Duration(seconds: 3));
    await swipeBack(tester, context);

    expect(find.byKey(_hintKey), findsOneWidget);
    expect(methods, isEmpty);

    now = now.add(const Duration(milliseconds: 500));
    await swipeBack(tester, context);

    expect(methods, ['SystemNavigator.pop']);
  });

  testWidgets('non-Android platforms keep the default back behaviour', (
    tester,
  ) async {
    final methods = mockSystemNavigator();
    await withPlatformOverride(TargetPlatform.windows, () async {
      final context = await pumpScope(tester);

      await swipeBack(tester, context);

      expect(find.byKey(_hintKey), findsNothing);
      expect(methods, isEmpty);
    });
  });

  testWidgets('Android is guarded by default', (tester) async {
    final methods = mockSystemNavigator();
    await withPlatformOverride(TargetPlatform.android, () async {
      final context = await pumpScope(tester);

      await swipeBack(tester, context);

      expect(find.byKey(_hintKey), findsOneWidget);
      expect(methods, isEmpty);
    });
  });
}
