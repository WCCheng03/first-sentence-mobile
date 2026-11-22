import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_reminder_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder_gateway.dart';

import '../../../support/learning_reminder_fakes.dart';

void main() {
  late AppDatabase db;
  late LearningReminderRepository repository;
  late FakeLearningReminderGateway gateway;
  late LearningReminderController controller;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = LearningReminderRepository(
      db,
      clock: FixedLearningClock(DateTime.utc(2026, 11, 19, 12)),
    );
    gateway = FakeLearningReminderGateway();
    controller = LearningReminderController(repository, gateway);
  });

  tearDown(() async {
    await gateway.close();
    await db.close();
  });

  test(
    'enabling requests notification permission and persists intent',
    () async {
      await controller.setEnabled(true);

      expect(gateway.notificationPermissionRequests, 1);
      expect((await repository.loadConfig()).enabled, isTrue);
    },
  );

  test('permission denial still persists enabled intent', () async {
    gateway.capabilities = const LearningReminderCapabilities(
      notificationsEnabled: false,
      batteryOptimizationsIgnored: false,
    );

    await controller.setEnabled(true);

    expect((await repository.loadConfig()).enabled, isTrue);
  });

  test('time changes persist minute of day and validate range', () async {
    await controller.setEnabled(true);
    await controller.setMinuteOfDay(7 * 60 + 15);

    expect((await repository.loadConfig()).minuteOfDay, 435);
    await expectLater(controller.setMinuteOfDay(1440), throwsArgumentError);
  });

  test('refresh permissions reads gateway capabilities', () async {
    gateway.capabilities = const LearningReminderCapabilities(
      notificationsEnabled: true,
      batteryOptimizationsIgnored: false,
    );

    final capabilities = await controller.refreshPermissions();

    expect(capabilities.notificationsEnabled, isTrue);
    expect(capabilities.batteryOptimizationsIgnored, isFalse);
  });

  test('opens battery optimization settings through the controller', () async {
    await controller.openBatteryOptimizationSettings();

    expect(gateway.batteryOptimizationSettingsOpened, 1);
  });
}
