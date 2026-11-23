import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('learning reminders use the app-owned Android alarm chain', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final mainActivity = File(
      'android/app/src/main/kotlin/com/langrage/langrage_mobile/MainActivity.kt',
    ).readAsStringSync();
    final scheduler = File(
      'android/app/src/main/kotlin/com/langrage/langrage_mobile/'
      'LearningReminderScheduler.kt',
    ).readAsStringSync();
    final receiver = File(
      'android/app/src/main/kotlin/com/langrage/langrage_mobile/'
      'LearningReminderReceiver.kt',
    ).readAsStringSync();
    final schedulePolicy = File(
      'android/app/src/main/kotlin/com/langrage/langrage_mobile/'
      'LearningReminderSchedulePolicy.kt',
    ).readAsStringSync();
    final worker = File(
      'android/app/src/main/kotlin/com/langrage/langrage_mobile/'
      'LearningReminderWorker.kt',
    );
    final drawable = File(
      'android/app/src/main/res/drawable/ic_stat_learning_reminder.xml',
    );
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final proguard = File('android/app/proguard-rules.pro').readAsStringSync();

    expect(pubspec, isNot(contains('flutter_local_notifications:')));
    expect(pubspec, isNot(contains('timezone:')));
    expect(pubspec, isNot(contains('flutter_timezone:')));
    expect(manifest, contains('android.permission.RECEIVE_BOOT_COMPLETED'));
    expect(
      manifest,
      isNot(contains('android.permission.SCHEDULE_EXACT_ALARM')),
    );
    expect(
      manifest,
      isNot(
        contains('android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS'),
      ),
    );
    expect(manifest, contains('.LearningReminderReceiver'));
    expect(manifest, isNot(contains('dexterous.flutterlocalnotifications')));
    expect(manifest, contains('android.intent.action.BOOT_COMPLETED'));
    expect(manifest, contains('android.intent.action.MY_PACKAGE_REPLACED'));
    expect(manifest, contains('android.intent.action.TIMEZONE_CHANGED'));
    expect(drawable.existsSync(), isTrue);
    expect(drawable.readAsStringSync(), contains('<vector'));
    expect(
      mainActivity,
      contains('com.langrage.langrage_mobile/learning_reminders'),
    );
    expect(mainActivity, contains('requestNotificationPermission'));
    expect(mainActivity, contains('openBatteryOptimizationSettings'));
    expect(mainActivity, isNot(contains('requestExactAlarmPermission')));
    expect(
      mainActivity,
      isNot(contains('ACTION_REQUEST_SCHEDULE_EXACT_ALARM')),
    );
    expect(scheduler, contains('NotificationChannel'));
    expect(scheduler, contains('getNotificationChannel'));
    expect(scheduler, contains('setAndAllowWhileIdle'));
    expect(scheduler, contains('batteryOptimizationsIgnored'));
    expect(scheduler, contains('if (!showNotification(context, schedule))'));
    expect(scheduler, contains('cancel(context, slot)'));
    expect(scheduler, isNot(contains('setAlarmClock')));
    expect(scheduler, isNot(contains('setExact')));
    expect(scheduler, isNot(contains('setExactAndAllowWhileIdle')));
    expect(scheduler, isNot(contains('WorkManager')));
    expect(schedulePolicy, contains('isStillToday'));
    expect(schedulePolicy, contains('todayTrigger'));
    expect(schedulePolicy, contains('nextDailyTrigger'));
    expect(receiver, contains('ACTION_FIRE_REMINDER'));
    expect(receiver, contains('rescheduleAll'));
    expect(worker.existsSync(), isFalse);
    expect(gradle, contains('isCoreLibraryDesugaringEnabled = true'));
    expect(gradle, contains('com.android.tools:desugar_jdk_libs:2.1.4'));
    expect(gradle, contains('testImplementation("junit:junit:4.13.2")'));
    expect(gradle, isNot(contains('androidx.work')));
    expect(proguard, isNot(contains('androidx.work')));
  });
}
