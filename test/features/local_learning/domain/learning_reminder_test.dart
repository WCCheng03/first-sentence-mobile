import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';

void main() {
  test('missing plan after AI conversation skips today but keeps baseline', () {
    final decision = _decide(
      hasPlan: false,
      hasAiConversationToday: true,
      hasIncompleteTask: false,
    );

    expect(decision.today, isNull);
    expect(decision.daily?.firstLocalDate, '2026-11-20');
    expect(decision.daily?.route, learningReminderAiRoute);
  });

  test('missing plan without AI conversation creates today and baseline', () {
    final decision = _decide(
      hasPlan: false,
      hasAiConversationToday: false,
      hasIncompleteTask: false,
    );

    expect(decision.today?.firstLocalDate, '2026-11-19');
    expect(decision.today?.repeatDaily, isFalse);
    expect(decision.today?.route, learningReminderAiRoute);
    expect(decision.today?.title, '今天还没对话过');
    expect(decision.today?.body, '每天坚持口语对话，提升口语能力。');
    expect(decision.daily?.firstLocalDate, '2026-11-20');
    expect(decision.daily?.repeatDaily, isTrue);
  });

  test('completed study without AI uses AI today and learning daily', () {
    final decision = _decide(
      hasPlan: true,
      hasAiConversationToday: false,
      hasIncompleteTask: false,
    );

    expect(
      decision.today?.reason,
      LearningReminderReason.missingAiConversation,
    );
    expect(decision.today?.route, learningReminderAiRoute);
    expect(decision.daily?.reason, LearningReminderReason.incompleteTask);
    expect(decision.daily?.route, learningReminderLearningRoute);
  });

  test('completed study and AI conversation start tomorrow across year', () {
    final decision = _decide(
      hasPlan: true,
      hasAiConversationToday: true,
      hasIncompleteTask: false,
      nowUtc: DateTime.utc(2026, 12, 31, 12),
      clock: FixedLearningClock(
        DateTime.utc(2026, 12, 31, 12),
        localOffset: const Duration(hours: 8),
      ),
    );

    expect(decision.today, isNull);
    expect(decision.daily?.firstLocalDate, '2027-01-01');
    expect(decision.daily?.route, learningReminderLearningRoute);
  });

  test(
    'incomplete learning beats AI completion and late run starts tomorrow',
    () {
      final decision = _decide(
        hasPlan: true,
        hasAiConversationToday: true,
        hasIncompleteTask: true,
        nowUtc: DateTime.utc(2026, 11, 19, 13),
        clock: FixedLearningClock(
          DateTime.utc(2026, 11, 19, 13),
          localOffset: const Duration(hours: 8),
        ),
      );

      expect(decision.today, isNull);
      expect(decision.daily?.firstLocalDate, '2026-11-20');
      expect(decision.daily?.reason, LearningReminderReason.incompleteTask);
    },
  );

  test('unavailable materials route learning reminder to home', () {
    final decision = _decide(
      hasPlan: true,
      hasValidMaterials: false,
      hasAiConversationToday: true,
      hasIncompleteTask: true,
    );

    expect(decision.today?.reason, LearningReminderReason.incompleteTask);
    expect(decision.today?.route, learningReminderLearningRoute);
    expect(decision.daily?.route, learningReminderLearningRoute);
  });

  test('valid empty day is not an incomplete learning task', () {
    expect(
      learningTaskIncomplete(
        hasValidMaterials: true,
        itemCount: 0,
        isComplete: false,
      ),
      isFalse,
    );
    expect(
      learningTaskIncomplete(
        hasValidMaterials: false,
        itemCount: 0,
        isComplete: false,
      ),
      isTrue,
    );
    expect(
      learningTaskIncomplete(
        hasValidMaterials: true,
        itemCount: 3,
        isComplete: false,
      ),
      isTrue,
    );
  });

  test('disabled returns no notification slots', () {
    final decision = decideLearningReminder(
      config: const LearningReminderConfig(
        enabled: false,
        minuteOfDay: defaultLearningReminderMinuteOfDay,
      ),
      hasPlan: true,
      hasValidMaterials: true,
      hasAiConversationToday: false,
      hasIncompleteTask: true,
      nowUtc: DateTime.utc(2026, 11, 19, 3),
      clock: FixedLearningClock(
        DateTime.utc(2026, 11, 19, 3),
        localOffset: const Duration(hours: 8),
      ),
    );

    expect(decision.shouldSchedule, isFalse);
    expect(decision.today, isNull);
    expect(decision.daily, isNull);
  });

  test('spring-forward local day resolves tomorrow through the calendar', () {
    final clock = _DstClock(
      now: DateTime.utc(2026, 3, 8, 12),
      currentLocalDate: '2026-03-08',
      localDayStarts: {
        '2026-03-08': DateTime.utc(2026, 3, 8, 5),
        '2026-03-09': DateTime.utc(2026, 3, 9, 4),
      },
    );
    final decision = _decide(
      hasPlan: false,
      hasAiConversationToday: true,
      hasIncompleteTask: false,
      nowUtc: clock.nowUtc(),
      clock: clock,
    );

    expect(decision.daily?.firstLocalDate, '2026-03-09');
    expect(decision.daily?.firstTriggerUtc, DateTime.utc(2026, 3, 10));
  });

  test('fall-back local day resolves tomorrow through the calendar', () {
    final clock = _DstClock(
      now: DateTime.utc(2026, 11, 1, 12),
      currentLocalDate: '2026-11-01',
      localDayStarts: {
        '2026-11-01': DateTime.utc(2026, 11, 1, 4),
        '2026-11-02': DateTime.utc(2026, 11, 2, 5),
      },
    );
    final decision = _decide(
      hasPlan: false,
      hasAiConversationToday: true,
      hasIncompleteTask: false,
      nowUtc: clock.nowUtc(),
      clock: clock,
    );

    expect(decision.daily?.firstLocalDate, '2026-11-02');
    expect(decision.daily?.firstTriggerUtc, DateTime.utc(2026, 11, 3, 1));
  });

  test('today trigger uses the wall clock across spring-forward', () {
    final clock = _DstClock(
      now: DateTime.utc(2026, 3, 8, 23, 30),
      currentLocalDate: '2026-03-08',
      localDayStarts: {
        '2026-03-08': DateTime.utc(2026, 3, 8, 5),
        '2026-03-09': DateTime.utc(2026, 3, 9, 4),
      },
      localMinutes: {
        '2026-03-08': DateTime.utc(2026, 3, 9),
        '2026-03-09': DateTime.utc(2026, 3, 10, 0),
      },
    );

    final decision = _decide(
      hasPlan: false,
      hasAiConversationToday: false,
      hasIncompleteTask: false,
      nowUtc: clock.nowUtc(),
      clock: clock,
    );

    expect(decision.today?.firstTriggerUtc, DateTime.utc(2026, 3, 9));
  });
}

LearningReminderDecision _decide({
  required bool hasPlan,
  required bool hasAiConversationToday,
  required bool hasIncompleteTask,
  bool hasValidMaterials = true,
  DateTime? nowUtc,
  LearningClock? clock,
}) {
  final instant = nowUtc ?? DateTime.utc(2026, 11, 19, 3);
  return decideLearningReminder(
    config: const LearningReminderConfig(
      enabled: true,
      minuteOfDay: defaultLearningReminderMinuteOfDay,
    ),
    hasPlan: hasPlan,
    hasValidMaterials: hasPlan && hasValidMaterials,
    hasAiConversationToday: hasAiConversationToday,
    hasIncompleteTask: hasIncompleteTask,
    nowUtc: instant,
    clock:
        clock ??
        FixedLearningClock(instant, localOffset: const Duration(hours: 8)),
  );
}

class _DstClock extends LearningClock {
  _DstClock({
    required this.now,
    required this.currentLocalDate,
    required this.localDayStarts,
    this.localMinutes = const {},
  });

  final DateTime now;
  final String currentLocalDate;
  final Map<String, DateTime> localDayStarts;
  final Map<String, DateTime> localMinutes;

  @override
  Duration get localOffset => Duration.zero;

  @override
  DateTime nowUtc() => now;

  @override
  String localDate(DateTime instant) => currentLocalDate;

  @override
  DateTime startOfLocalDay(String localDate) {
    return localDayStarts[localDate] ?? super.startOfLocalDay(localDate);
  }

  @override
  DateTime localMinuteUtc(String localDate, int minuteOfDay) {
    return localMinutes[localDate] ??
        super.localMinuteUtc(localDate, minuteOfDay);
  }
}
