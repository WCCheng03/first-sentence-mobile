import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_home_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/structured_chat_form.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final DateTime _now = DateTime.utc(2026, 10, 28, 8);

final List<LearningLanguage> _languages = const [
  LearningLanguage(code: 'en', name: '英语'),
  LearningLanguage(code: 'ja', name: '日语'),
];

LearningPlan _plan(String code) {
  return LearningPlan(
    id: 'plan.one',
    languageCode: code,
    dailyNewCount: 10,
    createdAt: _now,
    updatedAt: _now,
  );
}

Widget _form({LearningPlan? plan, ValueChanged<StructuredChatDraft>? onStart}) {
  return ProviderScope(
    overrides: [
      learningStructuredChatLanguagesProvider.overrideWith(
        (ref) => Stream.value(_languages),
      ),
      learningCurrentPlanProvider.overrideWith((ref) => Stream.value(plan)),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: StructuredChatForm(onStart: onStart ?? (_) {})),
    ),
  );
}

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('renders language, level and topic without a domain field', (
    tester,
  ) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_form());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('structured-language')), findsOneWidget);
    expect(find.byKey(const Key('structured-level')), findsOneWidget);
    expect(find.byKey(const Key('structured-topic')), findsOneWidget);
    expect(find.byKey(const Key('structured-domain')), findsNothing);
    expect(find.text('领域'), findsNothing);
  });

  testWidgets('defaults language from the current plan', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_form(plan: _plan('ja')));
    await tester.pumpAndSettle();

    expect(find.text('日语'), findsWidgets);
  });

  testWidgets('overriding the language clears the plan annotation', (
    tester,
  ) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_form(plan: _plan('en')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('structured-language')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('日语').last);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'starts with language, default level and optional topic without domain rows',
    (tester) async {
      _useTallSurface(tester);
      StructuredChatDraft? draft;
      await tester.pumpWidget(_form(onStart: (value) => draft = value));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('structured-topic')),
        '在咖啡店点单',
      );
      await tester.tap(find.byKey(const Key('start-structured-chat')));
      await tester.pumpAndSettle();

      expect(draft, isNotNull);
      expect(draft!.languageCode, 'en');
      expect(draft!.languageName, '英语');
      expect(draft!.level, 'A1');
      expect(draft!.topic, '在咖啡店点单');
    },
  );

  testWidgets('no plan keeps the first-language default', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_form());
    await tester.pumpAndSettle();

    expect(find.text('英语'), findsWidgets);
  });
}
