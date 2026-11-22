import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_reminder_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder_gateway.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_reminder_settings_screen.dart';

import '../../../support/harness.dart';
import '../../../support/learning_reminder_fakes.dart';

void main() {
  late AppDatabase db;
  late LearningReminderRepository repository;
  late FakeLearningReminderGateway gateway;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = LearningReminderRepository(
      db,
      clock: FixedLearningClock(DateTime.utc(2026, 11, 19, 12)),
    );
    gateway = FakeLearningReminderGateway();
    gateway.capabilities = const LearningReminderCapabilities(
      notificationsEnabled: true,
      batteryOptimizationsIgnored: false,
    );
  });

  tearDown(() async {
    await gateway.close();
    await db.close();
  });

  testWidgets('renders settings and requests permissions on enable', (
    tester,
  ) async {
    useTallSurface(tester);
    final decision = _decision();
    await tester.pumpWidget(
      wrapApp(
        const LearningReminderSettingsScreen(),
        overrides: [
          learningReminderRepositoryProvider.overrideWithValue(repository),
          learningReminderGatewayProvider.overrideWithValue(gateway),
          learningReminderConfigProvider.overrideWith(
            (ref) => Stream.value(LearningReminderConfig.defaults),
          ),
          learningReminderCapabilitiesProvider.overrideWith(
            (ref) async => gateway.capabilities,
          ),
          learningReminderDecisionProvider.overrideWithValue(
            AsyncValue.data(decision),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('学习提醒'), findsOneWidget);
    expect(find.textContaining('先提醒未完成的学习任务'), findsOneWidget);
    expect(find.text('通知权限'), findsOneWidget);
    expect(find.text('精确提醒'), findsNothing);
    expect(find.text('后台送达'), findsOneWidget);
    expect(find.text('可能受限'), findsOneWidget);

    await tester.tap(find.byKey(const Key('learning-reminder-toggle')));
    await tester.pumpAndSettle();

    expect(gateway.notificationPermissionRequests, 1);
    expect((await repository.loadConfig()).enabled, isTrue);

    await tester.tap(find.text('后台送达'));
    await tester.pumpAndSettle();
    expect(gateway.batteryOptimizationSettingsOpened, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('shows enabled time and battery-limited status', (tester) async {
    useTallSurface(tester);
    await repository.saveConfig(
      const LearningReminderConfig(enabled: true, minuteOfDay: 435),
    );
    gateway.capabilities = const LearningReminderCapabilities(
      notificationsEnabled: true,
      batteryOptimizationsIgnored: false,
    );

    await tester.pumpWidget(
      wrapApp(
        const LearningReminderSettingsScreen(),
        overrides: [
          learningReminderRepositoryProvider.overrideWithValue(repository),
          learningReminderGatewayProvider.overrideWithValue(gateway),
          learningReminderCapabilitiesProvider.overrideWith(
            (ref) async => gateway.capabilities,
          ),
          learningReminderDecisionProvider.overrideWithValue(
            AsyncValue.data(_decision(firstLocalDate: '2026-11-20')),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('07:15'), findsOneWidget);
    expect(find.text('可能受限'), findsOneWidget);
    expect(find.text('明天 07:15'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('shows battery optimization allowed state', (tester) async {
    useTallSurface(tester);
    await repository.saveConfig(
      const LearningReminderConfig(enabled: true, minuteOfDay: 1200),
    );
    await tester.pumpWidget(
      wrapApp(
        const LearningReminderSettingsScreen(),
        overrides: [
          learningReminderRepositoryProvider.overrideWithValue(repository),
          learningReminderGatewayProvider.overrideWithValue(gateway),
          learningReminderCapabilitiesProvider.overrideWith(
            (ref) async => const LearningReminderCapabilities(
              notificationsEnabled: true,
              batteryOptimizationsIgnored: true,
            ),
          ),
          learningReminderDecisionProvider.overrideWithValue(
            AsyncValue.data(_decision()),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已允许'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}

LearningReminderDecision _decision({String firstLocalDate = '2026-11-19'}) {
  return LearningReminderDecision(
    config: const LearningReminderConfig(enabled: true, minuteOfDay: 435),
    daily: LearningReminderNotificationPlan(
      slot: LearningReminderSlot.daily,
      reason: LearningReminderReason.incompleteTask,
      firstLocalDate: firstLocalDate,
      firstTriggerUtc: DateTime.utc(2026, 11, 20, 23, 15),
      minuteOfDay: 435,
      repeatDaily: true,
      title: '该学习啦',
      body: '今天的任务还没完成，继续完成今日学习。',
      route: '/session',
    ),
  );
}
