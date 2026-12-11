import 'dart:io';

import 'package:drift/native.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:first_sentence_mobile/app_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/home/presentation/profile_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

void main() {
  testWidgets(
    'appearance selection overrides and can resume system brightness',
    (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      await _openApp(tester, db);
      expect(_brightness(tester), Brightness.dark);

      await _selectAppearance(tester, '浅色');
      expect(_brightness(tester), Brightness.light);
      expect(find.text('浅色'), findsOneWidget);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await _selectAppearance(tester, '深色');
      expect(_brightness(tester), Brightness.dark);

      await _selectAppearance(tester, '跟随系统');
      expect(_brightness(tester), Brightness.light);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(_brightness(tester), Brightness.dark);
    },
  );

  testWidgets('saved appearance survives reopening the on-disk database', (
    tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final directory = Directory.systemTemp.createTempSync('appearance_test_');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/app.sqlite');

    final db = AppDatabase.forTesting(NativeDatabase(file));
    try {
      await _openApp(tester, db);
      await _selectAppearance(tester, '深色');
      expect(_brightness(tester), Brightness.dark);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(db.close);
    }

    final reopenedDb = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(reopenedDb.close);
    await _openApp(tester, reopenedDb);

    expect(_brightness(tester), Brightness.dark);
    expect(find.text('深色'), findsOneWidget);
  });
}

Future<void> _openApp(WidgetTester tester, AppDatabase db) async {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: ProfileScreen()),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.runAsync(() => db.customSelect('SELECT 1').getSingle());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        routerProvider.overrideWithValue(router),
        appDatabaseProvider.overrideWithValue(db),
        localAiStartupRecoveryProvider.overrideWith((_) async {
          return const LocalRecoveryReport(
            interruptedMessages: 0,
            missingAudioSegments: 0,
            removedOrphanFiles: 0,
          );
        }),
        learningReminderConfigProvider.overrideWith(
          (_) => Stream.value(LearningReminderConfig.defaults),
        ),
      ],
      child: const FirstSentenceApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Brightness _brightness(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(ProfileScreen))).brightness;

Future<void> _selectAppearance(WidgetTester tester, String label) async {
  final appearance = find.text('界面风格');
  await tester.scrollUntilVisible(appearance, 200);
  await tester.pumpAndSettle();
  await tester.tap(appearance);
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(of: find.byType(AlertDialog), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}
