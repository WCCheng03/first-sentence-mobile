import 'learning_clock.dart';

const int defaultLearningReminderMinuteOfDay = 20 * 60;
const String learningReminderLearningRoute = '/home?tab=learning';
const String learningReminderAiRoute = '/home?tab=ai';

/// User-controlled once-daily reminder configuration.
class LearningReminderConfig {
  const LearningReminderConfig({
    required this.enabled,
    required this.minuteOfDay,
    this.updatedAt,
  });

  factory LearningReminderConfig.fromRow({
    required bool enabled,
    required int minuteOfDay,
    required DateTime updatedAt,
  }) {
    return LearningReminderConfig(
      enabled: enabled,
      minuteOfDay: minuteOfDay,
      updatedAt: updatedAt.toUtc(),
    );
  }

  static const defaults = LearningReminderConfig(
    enabled: false,
    minuteOfDay: defaultLearningReminderMinuteOfDay,
  );

  final bool enabled;
  final int minuteOfDay;
  final DateTime? updatedAt;

  LearningReminderConfig copyWith({
    bool? enabled,
    int? minuteOfDay,
    DateTime? updatedAt,
  }) {
    return LearningReminderConfig(
      enabled: enabled ?? this.enabled,
      minuteOfDay: minuteOfDay ?? this.minuteOfDay,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LearningReminderConfig &&
        other.enabled == enabled &&
        other.minuteOfDay == minuteOfDay &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(enabled, minuteOfDay, updatedAt);
}

enum LearningReminderSlot { today, daily }

enum LearningReminderReason { missingAiConversation, incompleteTask }

class LearningReminderNotificationPlan {
  const LearningReminderNotificationPlan({
    required this.slot,
    required this.reason,
    required this.firstLocalDate,
    required this.firstTriggerUtc,
    required this.minuteOfDay,
    required this.repeatDaily,
    required this.title,
    required this.body,
    required this.route,
  });

  final LearningReminderSlot slot;
  final LearningReminderReason reason;
  final String firstLocalDate;
  final DateTime firstTriggerUtc;
  final int minuteOfDay;
  final bool repeatDaily;
  final String title;
  final String body;
  final String route;
}

class LearningReminderDecision {
  const LearningReminderDecision({
    required this.config,
    this.today,
    this.daily,
  });

  final LearningReminderConfig config;
  final LearningReminderNotificationPlan? today;
  final LearningReminderNotificationPlan? daily;

  bool get shouldSchedule => today != null || daily != null;

  LearningReminderNotificationPlan? get nextNotification => today ?? daily;
}

bool learningTaskIncomplete({
  required bool hasValidMaterials,
  required int itemCount,
  required bool isComplete,
}) {
  if (!hasValidMaterials) {
    return true;
  }
  if (itemCount == 0) {
    return false;
  }
  return !isComplete;
}

LearningReminderDecision decideLearningReminder({
  required LearningReminderConfig config,
  required bool hasPlan,
  required bool hasValidMaterials,
  required bool hasAiConversationToday,
  required bool hasIncompleteTask,
  required DateTime nowUtc,
  required LearningClock clock,
}) {
  if (!config.enabled) {
    return LearningReminderDecision(config: config);
  }

  final todayLocalDate = clock.localDate(nowUtc);
  final todayTrigger = _triggerFor(
    clock: clock,
    localDate: todayLocalDate,
    minuteOfDay: config.minuteOfDay,
  );
  final learningPending = hasPlan && hasIncompleteTask;
  final todayReason = learningPending
      ? LearningReminderReason.incompleteTask
      : !hasAiConversationToday
      ? LearningReminderReason.missingAiConversation
      : null;

  final LearningReminderNotificationPlan? today;
  if (todayReason != null && nowUtc.isBefore(todayTrigger)) {
    today = _todayPlan(
      reason: todayReason,
      localDate: todayLocalDate,
      triggerUtc: todayTrigger,
      minuteOfDay: config.minuteOfDay,
    );
  } else {
    today = null;
  }

  final tomorrowLocalDate = _addLocalDays(todayLocalDate, 1);
  final tomorrowTrigger = _triggerFor(
    clock: clock,
    localDate: tomorrowLocalDate,
    minuteOfDay: config.minuteOfDay,
  );
  final dailyReason = hasPlan
      ? LearningReminderReason.incompleteTask
      : LearningReminderReason.missingAiConversation;

  return LearningReminderDecision(
    config: config,
    today: today,
    daily: LearningReminderNotificationPlan(
      slot: LearningReminderSlot.daily,
      reason: dailyReason,
      firstLocalDate: tomorrowLocalDate,
      firstTriggerUtc: tomorrowTrigger,
      minuteOfDay: config.minuteOfDay,
      repeatDaily: true,
      title: dailyReason == LearningReminderReason.incompleteTask
          ? _learningTitle
          : _aiTitle,
      body: dailyReason == LearningReminderReason.incompleteTask
          ? _learningBody
          : _aiBody,
      route: dailyReason == LearningReminderReason.incompleteTask
          ? learningReminderLearningRoute
          : learningReminderAiRoute,
    ),
  );
}

const _aiTitle = '今天还没对话过';
const _aiBody = '每天坚持口语对话，提升口语能力。';
const _learningTitle = '该学习啦';
const _learningBody = '今天的任务还没完成，继续完成今日学习。';

LearningReminderNotificationPlan _todayPlan({
  required LearningReminderReason reason,
  required String localDate,
  required DateTime triggerUtc,
  required int minuteOfDay,
}) {
  final isLearning = reason == LearningReminderReason.incompleteTask;
  return LearningReminderNotificationPlan(
    slot: LearningReminderSlot.today,
    reason: reason,
    firstLocalDate: localDate,
    firstTriggerUtc: triggerUtc,
    minuteOfDay: minuteOfDay,
    repeatDaily: false,
    title: isLearning ? _learningTitle : _aiTitle,
    body: isLearning ? _learningBody : _aiBody,
    route: isLearning ? learningReminderLearningRoute : learningReminderAiRoute,
  );
}

DateTime _triggerFor({
  required LearningClock clock,
  required String localDate,
  required int minuteOfDay,
}) {
  return clock.localMinuteUtc(localDate, minuteOfDay);
}

String _addLocalDays(String localDate, int days) {
  final parts = localDate.split('-');
  final date = DateTime.utc(
    int.parse(parts[0]),
    int.parse(parts[1]),
    int.parse(parts[2]),
  ).add(Duration(days: days));
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}
