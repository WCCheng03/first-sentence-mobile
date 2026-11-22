import 'learning_reminder.dart';

class LearningReminderCapabilities {
  const LearningReminderCapabilities({
    required this.notificationsEnabled,
    required this.batteryOptimizationsIgnored,
  });

  final bool notificationsEnabled;
  final bool batteryOptimizationsIgnored;
}

class LearningReminderClick {
  const LearningReminderClick(this.route);

  final String route;
}

abstract class LearningReminderGateway {
  Future<void> initialize();

  Future<String> refreshTimeZone();

  LearningReminderClick? takeInitialClick();

  Stream<LearningReminderClick> get clicks;

  Future<LearningReminderCapabilities> readCapabilities();

  Future<bool> requestNotificationPermission();

  Future<void> openNotificationSettings();

  Future<void> openBatteryOptimizationSettings();

  Future<void> schedule({
    required LearningReminderSlot slot,
    required String firstLocalDate,
    required DateTime firstTriggerUtc,
    required int minuteOfDay,
    required bool repeatDaily,
    required String title,
    required String body,
    required String route,
  });

  Future<void> cancelSlot(LearningReminderSlot slot);
}
