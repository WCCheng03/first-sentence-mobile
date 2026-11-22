import 'package:first_sentence_mobile/features/local_learning/data/android_learning_reminder_gateway.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/learning-reminders');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'initialize' => null,
        'takeInitialClick' => '/session',
        'readCapabilities' => {
          'notificationsEnabled': true,
          'batteryOptimizationsIgnored': false,
        },
        'schedule' => null,
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  AndroidLearningReminderGateway createGateway() {
    return AndroidLearningReminderGateway(
      channel: channel,
      platformSupported: () => true,
      timeZoneIdentifier: () async => 'Asia/Shanghai',
    );
  }

  test(
    'initializes the native bridge and consumes a cold-start click',
    () async {
      final gateway = createGateway();

      await gateway.initialize();

      expect(calls.map((call) => call.method), [
        'initialize',
        'takeInitialClick',
      ]);
      expect(gateway.takeInitialClick()?.route, '/session');
      expect(gateway.takeInitialClick(), isNull);
    },
  );

  test('reads notification and battery optimization capabilities', () async {
    final gateway = createGateway();

    final capabilities = await gateway.readCapabilities();

    expect(capabilities.notificationsEnabled, isTrue);
    expect(capabilities.batteryOptimizationsIgnored, isFalse);
  });

  test('sends the absolute trigger time to the native scheduler', () async {
    final gateway = createGateway();
    final trigger = DateTime.utc(2026, 11, 20, 12);

    await gateway.schedule(
      slot: LearningReminderSlot.daily,
      firstLocalDate: '2026-11-20',
      firstTriggerUtc: trigger,
      minuteOfDay: 20 * 60,
      repeatDaily: true,
      title: '该学习啦',
      body: '今天的任务还没完成',
      route: '/session',
    );

    final scheduleCall = calls.single;
    expect(scheduleCall.method, 'schedule');
    expect(scheduleCall.arguments, {
      'slot': 'daily',
      'firstLocalDate': '2026-11-20',
      'firstTriggerAtMillis': trigger.millisecondsSinceEpoch,
      'minuteOfDay': 1200,
      'repeatDaily': true,
      'title': '该学习啦',
      'body': '今天的任务还没完成',
      'route': '/session',
    });
  });

  test('uses the native time zone when no override is supplied', () async {
    final gateway = AndroidLearningReminderGateway(
      channel: channel,
      platformSupported: () => true,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 'Asia/Shanghai';
    });

    expect(await gateway.refreshTimeZone(), 'Asia/Shanghai');
    expect(calls.single.method, 'timeZoneId');
  });

  test(
    'opens battery optimization settings through the native bridge',
    () async {
      final gateway = createGateway();

      await gateway.openBatteryOptimizationSettings();

      expect(calls.single.method, 'openBatteryOptimizationSettings');
    },
  );
}
