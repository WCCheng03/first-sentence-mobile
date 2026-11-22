import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/learning_reminder.dart';
import '../domain/learning_reminder_gateway.dart';

/// Bridges learning reminders to the app-owned Android alarm implementation.
///
/// The native side schedules one shot alarms, posts the notification, and
/// reschedules a repeating daily reminder after delivery. Keeping that chain
/// native avoids relying on the local-notification plugin's weekly occurrence
/// cache, which is fragile on OEM Android builds after process death.
class AndroidLearningReminderGateway implements LearningReminderGateway {
  AndroidLearningReminderGateway({
    this.channel = const MethodChannel(
      'com.langrage.langrage_mobile/learning_reminders',
    ),
    this.timeZoneIdentifier,
    bool Function()? platformSupported,
  }) : _platformSupported = platformSupported ?? _isAndroid;

  final MethodChannel channel;
  final Future<String> Function()? timeZoneIdentifier;
  final bool Function() _platformSupported;
  final StreamController<LearningReminderClick> _clicks =
      StreamController<LearningReminderClick>.broadcast();

  LearningReminderClick? _initialClick;
  bool _initialized = false;

  static bool _isAndroid() {
    return !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  }

  @override
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    if (!_platformSupported()) {
      _initialized = true;
      return;
    }
    channel.setMethodCallHandler(_handleNativeCall);
    await channel.invokeMethod<void>('initialize');
    final initialRoute = await channel.invokeMethod<String>('takeInitialClick');
    if (initialRoute != null && initialRoute.isNotEmpty) {
      _initialClick = LearningReminderClick(initialRoute);
    }
    _initialized = true;
  }

  Future<void> _handleNativeCall(MethodCall call) async {
    if (call.method != 'learningReminderClick') {
      throw MissingPluginException('Unknown reminder method: ${call.method}');
    }
    final route = call.arguments;
    if (route is String && route.isNotEmpty) {
      _clicks.add(LearningReminderClick(route));
    }
  }

  @override
  Future<String> refreshTimeZone() async {
    final identifier = timeZoneIdentifier;
    if (identifier != null) {
      return identifier();
    }
    if (!_platformSupported()) {
      return 'UTC';
    }
    final timeZoneId = await channel.invokeMethod<String>('timeZoneId');
    if (timeZoneId == null || timeZoneId.isEmpty) {
      throw StateError('Android reminder gateway returned no time zone');
    }
    return timeZoneId;
  }

  @override
  LearningReminderClick? takeInitialClick() {
    final click = _initialClick;
    _initialClick = null;
    return click;
  }

  @override
  Stream<LearningReminderClick> get clicks => _clicks.stream;

  @override
  Future<LearningReminderCapabilities> readCapabilities() async {
    if (!_platformSupported()) {
      return const LearningReminderCapabilities(
        notificationsEnabled: false,
        batteryOptimizationsIgnored: false,
      );
    }
    final capabilities = await channel.invokeMapMethod<String, Object?>(
      'readCapabilities',
    );
    return LearningReminderCapabilities(
      notificationsEnabled: capabilities?['notificationsEnabled'] == true,
      batteryOptimizationsIgnored:
          capabilities?['batteryOptimizationsIgnored'] == true,
    );
  }

  @override
  Future<bool> requestNotificationPermission() async {
    if (!_platformSupported()) {
      return false;
    }
    return await channel.invokeMethod<bool>('requestNotificationPermission') ??
        false;
  }

  @override
  @override
  Future<void> openNotificationSettings() async {
    if (!_platformSupported()) {
      return;
    }
    await channel.invokeMethod<void>('openNotificationSettings');
  }

  @override
  Future<void> openBatteryOptimizationSettings() async {
    if (!_platformSupported()) {
      return;
    }
    await channel.invokeMethod<void>('openBatteryOptimizationSettings');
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
    if (!_platformSupported()) {
      throw UnsupportedError('Learning reminders require Android');
    }
    await channel.invokeMethod<void>('schedule', {
      'slot': slot.name,
      'firstLocalDate': firstLocalDate,
      'firstTriggerAtMillis': firstTriggerUtc.toUtc().millisecondsSinceEpoch,
      'minuteOfDay': minuteOfDay,
      'repeatDaily': repeatDaily,
      'title': title,
      'body': body,
      'route': route,
    });
  }

  @override
  Future<void> cancelSlot(LearningReminderSlot slot) async {
    if (!_platformSupported()) {
      return;
    }
    await channel.invokeMethod<void>('cancelSlot', {'slot': slot.name});
  }
}
