import 'dart:async';

import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder_gateway.dart';

class FakeLearningReminderGateway implements LearningReminderGateway {
  FakeLearningReminderGateway({
    this.capabilities = const LearningReminderCapabilities(
      notificationsEnabled: true,
      batteryOptimizationsIgnored: true,
    ),
  });

  LearningReminderCapabilities capabilities;
  final StreamController<LearningReminderClick> _clicks =
      StreamController<LearningReminderClick>.broadcast();
  final Map<LearningReminderSlot, FakeScheduledLearningReminder> schedules = {};
  final Set<LearningReminderSlot> cancelledSlots = {};

  int initializeCalls = 0;
  int refreshTimeZoneCalls = 0;
  int takeInitialClickCalls = 0;
  int notificationPermissionRequests = 0;
  int openNotificationSettingsCalls = 0;
  int batteryOptimizationSettingsOpened = 0;
  int readCapabilityCalls = 0;
  int scheduleCalls = 0;
  int cancelCalls = 0;
  LearningReminderClick? initialClick;
  String timeZoneId = 'Asia/Shanghai';

  @override
  Future<void> initialize() async {
    initializeCalls++;
  }

  @override
  Future<String> refreshTimeZone() async {
    refreshTimeZoneCalls++;
    return timeZoneId;
  }

  @override
  LearningReminderClick? takeInitialClick() {
    takeInitialClickCalls++;
    final click = initialClick;
    initialClick = null;
    return click;
  }

  @override
  Stream<LearningReminderClick> get clicks => _clicks.stream;

  void emitClick(String route) {
    _clicks.add(LearningReminderClick(route));
  }

  @override
  Future<LearningReminderCapabilities> readCapabilities() async {
    readCapabilityCalls++;
    return capabilities;
  }

  @override
  Future<bool> requestNotificationPermission() async {
    notificationPermissionRequests++;
    return capabilities.notificationsEnabled;
  }

  @override
  Future<void> openNotificationSettings() async {
    openNotificationSettingsCalls++;
  }

  @override
  Future<void> openBatteryOptimizationSettings() async {
    batteryOptimizationSettingsOpened++;
  }

  @override
  Future<void> schedule({
    required LearningReminderSlot slot,
    required String firstLocalDate,
    required DateTime firstTriggerUtc,
    required int minuteOfDay,
    required bool repeatDaily,
    required String title,
    required String body,
    required String route,
  }) async {
    scheduleCalls++;
    schedules[slot] = FakeScheduledLearningReminder(
      firstLocalDate: firstLocalDate,
      firstTriggerUtc: firstTriggerUtc,
      minuteOfDay: minuteOfDay,
      repeatDaily: repeatDaily,
      title: title,
      body: body,
      route: route,
    );
  }

  @override
  Future<void> cancelSlot(LearningReminderSlot slot) async {
    cancelCalls++;
    schedules.remove(slot);
    cancelledSlots.add(slot);
  }

  FakeScheduledLearningReminder? scheduleFor(LearningReminderSlot slot) =>
      schedules[slot];

  Set<LearningReminderSlot> get scheduledSlots => schedules.keys.toSet();

  Future<void> close() => _clicks.close();
}

class FakeScheduledLearningReminder {
  const FakeScheduledLearningReminder({
    required this.firstLocalDate,
    required this.firstTriggerUtc,
    required this.minuteOfDay,
    required this.repeatDaily,
    required this.title,
    required this.body,
    required this.route,
  });

  final String firstLocalDate;
  final DateTime firstTriggerUtc;
  final int minuteOfDay;
  final bool repeatDaily;
  final String title;
  final String body;
  final String route;
}
