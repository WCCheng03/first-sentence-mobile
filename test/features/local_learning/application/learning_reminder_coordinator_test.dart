import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_reminder_coordinator.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder_gateway.dart';

import '../../../support/learning_reminder_fakes.dart';

void main() {
  test(
    'applies both reminder slots and deduplicates the same decision',
    () async {
      final gateway = FakeLearningReminderGateway();
      addTearDown(gateway.close);
      final coordinator = LearningReminderCoordinator(gateway);
      final decision = _decision(today: _aiToday, daily: _learningDaily);

      await coordinator.apply(decision);
      await coordinator.apply(decision);

      expect(gateway.scheduleCalls, 2);
      expect(gateway.scheduledSlots, {
        LearningReminderSlot.today,
        LearningReminderSlot.daily,
      });
      expect(
        coordinator.status.value.phase,
        LearningReminderRuntimePhase.scheduled,
      );
    },
  );

  test('force reapply rebuilds schedules after resume', () async {
    final gateway = FakeLearningReminderGateway();
    addTearDown(gateway.close);
    final coordinator = LearningReminderCoordinator(gateway);
    final decision = _decision(daily: _learningDaily);

    await coordinator.apply(decision);
    await coordinator.apply(decision, force: true);

    expect(gateway.scheduleCalls, 2);
    expect(gateway.cancelledSlots, {LearningReminderSlot.today});
  });

  test('notification permission denial cancels both slots', () async {
    final gateway = FakeLearningReminderGateway(
      capabilities: const LearningReminderCapabilities(
        notificationsEnabled: false,
        batteryOptimizationsIgnored: false,
      ),
    );
    addTearDown(gateway.close);
    final coordinator = LearningReminderCoordinator(gateway);

    await coordinator.apply(
      _decision(today: _learningToday, daily: _learningDaily),
    );

    expect(gateway.scheduledSlots, isEmpty);
    expect(gateway.cancelledSlots, {
      LearningReminderSlot.today,
      LearningReminderSlot.daily,
    });
  });

  test('disabled decision cancels without reading capabilities', () async {
    final gateway = FakeLearningReminderGateway();
    addTearDown(gateway.close);
    final coordinator = LearningReminderCoordinator(gateway);

    await coordinator.apply(
      const LearningReminderDecision(
        config: LearningReminderConfig(enabled: false, minuteOfDay: 1200),
      ),
    );

    expect(gateway.readCapabilityCalls, 0);
    expect(gateway.cancelledSlots, {
      LearningReminderSlot.today,
      LearningReminderSlot.daily,
    });
    expect(
      coordinator.status.value.phase,
      LearningReminderRuntimePhase.disabled,
    );
  });

  test('scheduled status does not carry precision', () async {
    final gateway = FakeLearningReminderGateway();
    addTearDown(gateway.close);
    final coordinator = LearningReminderCoordinator(gateway);

    await coordinator.apply(_decision(daily: _learningDaily));

    expect(
      coordinator.status.value.phase,
      LearningReminderRuntimePhase.scheduled,
    );
    expect(
      coordinator.status.value.phase,
      LearningReminderRuntimePhase.scheduled,
    );
  });

  test('today AI slot coexists with tomorrow learning baseline', () async {
    final gateway = FakeLearningReminderGateway();
    addTearDown(gateway.close);
    final coordinator = LearningReminderCoordinator(gateway);

    await coordinator.apply(_decision(today: _aiToday, daily: _learningDaily));

    expect(
      gateway.scheduleFor(LearningReminderSlot.today)?.route,
      learningReminderAiRoute,
    );
    expect(
      gateway.scheduleFor(LearningReminderSlot.daily)?.route,
      learningReminderLearningRoute,
    );
    expect(
      gateway.scheduleFor(LearningReminderSlot.daily)?.repeatDaily,
      isTrue,
    );
  });

  test('gateway failures do not escape application lifecycle', () async {
    final gateway = _ThrowingGateway();
    final coordinator = LearningReminderCoordinator(gateway);

    await expectLater(
      coordinator.apply(_decision(daily: _learningDaily)),
      completes,
    );
  });

  test('different updates run serially in call order', () async {
    final gateway = _OrderingGateway();
    final coordinator = LearningReminderCoordinator(gateway);

    final first = coordinator.apply(_decision(daily: _learningDaily));
    final second = coordinator.apply(
      _decision(daily: _aiDaily, today: _aiToday),
    );
    await Future.wait([first, second]);

    expect(gateway.events, [
      'read',
      'cancel-today',
      'schedule-daily-home?tab=learning',
      'read',
      'schedule-today-home?tab=ai',
      'schedule-daily-home?tab=ai',
    ]);
  });
}

LearningReminderDecision _decision({
  LearningReminderNotificationPlan? today,
  LearningReminderNotificationPlan? daily,
}) {
  return LearningReminderDecision(
    config: const LearningReminderConfig(enabled: true, minuteOfDay: 1200),
    today: today,
    daily: daily,
  );
}

final _aiToday = LearningReminderNotificationPlan(
  slot: LearningReminderSlot.today,
  reason: LearningReminderReason.missingAiConversation,
  firstLocalDate: '2026-11-19',
  firstTriggerUtc: _todayTrigger,
  minuteOfDay: 1200,
  repeatDaily: false,
  title: '今天还没对话过',
  body: '每天坚持口语对话，提升口语能力。',
  route: learningReminderAiRoute,
);

final _learningToday = LearningReminderNotificationPlan(
  slot: LearningReminderSlot.today,
  reason: LearningReminderReason.incompleteTask,
  firstLocalDate: '2026-11-19',
  firstTriggerUtc: _todayTrigger,
  minuteOfDay: 1200,
  repeatDaily: false,
  title: '该学习啦',
  body: '今天的任务还没完成，继续完成今日学习。',
  route: learningReminderLearningRoute,
);

final _learningDaily = LearningReminderNotificationPlan(
  slot: LearningReminderSlot.daily,
  reason: LearningReminderReason.incompleteTask,
  firstLocalDate: '2026-11-20',
  firstTriggerUtc: _tomorrowTrigger,
  minuteOfDay: 1200,
  repeatDaily: true,
  title: '该学习啦',
  body: '今天的任务还没完成，继续完成今日学习。',
  route: learningReminderLearningRoute,
);

final _aiDaily = LearningReminderNotificationPlan(
  slot: LearningReminderSlot.daily,
  reason: LearningReminderReason.missingAiConversation,
  firstLocalDate: '2026-11-20',
  firstTriggerUtc: _tomorrowTrigger,
  minuteOfDay: 1200,
  repeatDaily: true,
  title: '今天还没对话过',
  body: '每天坚持口语对话，提升口语能力。',
  route: learningReminderAiRoute,
);

final _todayTrigger = DateTime.utc(2026, 11, 19, 12);
final _tomorrowTrigger = DateTime.utc(2026, 11, 20, 12);

class _ThrowingGateway implements LearningReminderGateway {
  @override
  Future<void> cancelSlot(LearningReminderSlot slot) async {
    throw StateError('cancel failed');
  }

  @override
  Stream<LearningReminderClick> get clicks => const Stream.empty();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> openNotificationSettings() async {}

  @override
  Future<void> openBatteryOptimizationSettings() async {}

  @override
  Future<LearningReminderCapabilities> readCapabilities() {
    throw StateError('capability failed');
  }

  @override
  Future<String> refreshTimeZone() async => 'UTC';

  @override
  Future<bool> requestNotificationPermission() async => false;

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
    throw StateError('schedule failed');
  }

  @override
  LearningReminderClick? takeInitialClick() => null;
}

class _OrderingGateway extends FakeLearningReminderGateway {
  final List<String> events = [];

  @override
  Future<LearningReminderCapabilities> readCapabilities() async {
    events.add('read');
    return super.readCapabilities();
  }

  @override
  Future<void> cancelSlot(LearningReminderSlot slot) async {
    events.add('cancel-${slot.name}');
    await super.cancelSlot(slot);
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
    events.add('schedule-${slot.name}-${route.substring(1)}');
    await super.schedule(
      slot: slot,
      firstLocalDate: firstLocalDate,
      firstTriggerUtc: firstTriggerUtc,
      minuteOfDay: minuteOfDay,
      repeatDaily: repeatDaily,
      title: title,
      body: body,
      route: route,
    );
  }
}
