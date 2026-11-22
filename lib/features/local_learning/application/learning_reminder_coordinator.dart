import 'package:flutter/foundation.dart';

import '../domain/learning_reminder.dart';
import '../domain/learning_reminder_gateway.dart';

enum LearningReminderRuntimePhase {
  idle,
  disabled,
  permissionDenied,
  scheduled,
  unavailable,
}

class LearningReminderRuntimeStatus {
  const LearningReminderRuntimeStatus({required this.phase, this.timeZoneId});

  final LearningReminderRuntimePhase phase;
  final String? timeZoneId;
}

/// Serializes notification changes and keeps one applied signature per slot.
class LearningReminderCoordinator {
  LearningReminderCoordinator(this._gateway);

  final LearningReminderGateway _gateway;
  final Map<LearningReminderSlot, String> _appliedSignatures = {};
  final ValueNotifier<LearningReminderRuntimeStatus> status =
      ValueNotifier<LearningReminderRuntimeStatus>(
        const LearningReminderRuntimeStatus(
          phase: LearningReminderRuntimePhase.idle,
        ),
      );
  Future<void> _tail = Future<void>.value();

  Future<void> apply(LearningReminderDecision decision, {bool force = false}) {
    final operation = _tail.then((_) => _apply(decision, force: force));
    _tail = operation.catchError((_) {});
    return operation;
  }

  Future<void> _apply(
    LearningReminderDecision decision, {
    required bool force,
  }) async {
    if (force) {
      _appliedSignatures.clear();
    }
    if (!decision.shouldSchedule) {
      await _cancel(LearningReminderSlot.today);
      await _cancel(LearningReminderSlot.daily);
      status.value = const LearningReminderRuntimeStatus(
        phase: LearningReminderRuntimePhase.disabled,
      );
      return;
    }

    final String timeZoneId;
    try {
      timeZoneId = await _gateway.refreshTimeZone();
    } on Object {
      status.value = const LearningReminderRuntimeStatus(
        phase: LearningReminderRuntimePhase.unavailable,
      );
      return;
    }

    final LearningReminderCapabilities capabilities;
    try {
      capabilities = await _gateway.readCapabilities();
    } on Object {
      status.value = LearningReminderRuntimeStatus(
        phase: LearningReminderRuntimePhase.unavailable,
        timeZoneId: timeZoneId,
      );
      return;
    }

    if (!capabilities.notificationsEnabled) {
      await _cancel(LearningReminderSlot.today);
      await _cancel(LearningReminderSlot.daily);
      status.value = LearningReminderRuntimeStatus(
        phase: LearningReminderRuntimePhase.permissionDenied,
        timeZoneId: timeZoneId,
      );
      return;
    }

    final desired = {
      LearningReminderSlot.today: decision.today,
      LearningReminderSlot.daily: decision.daily,
    };
    var scheduled = false;
    for (final slot in LearningReminderSlot.values) {
      final notification = desired[slot];
      if (notification == null) {
        await _cancel(slot);
        continue;
      }

      final signature = _signature(notification, timeZoneId);
      if (_appliedSignatures[slot] == signature) {
        scheduled = true;
        continue;
      }
      try {
        await _gateway.schedule(
          slot: slot,
          firstLocalDate: notification.firstLocalDate,
          firstTriggerUtc: notification.firstTriggerUtc,
          minuteOfDay: notification.minuteOfDay,
          repeatDaily: notification.repeatDaily,
          title: notification.title,
          body: notification.body,
          route: notification.route,
        );
        _appliedSignatures[slot] = signature;
        scheduled = true;
      } on Object {
        // Keep the previous OS schedule and retry on the next reconciliation.
      }
    }

    status.value = LearningReminderRuntimeStatus(
      phase: scheduled
          ? LearningReminderRuntimePhase.scheduled
          : LearningReminderRuntimePhase.unavailable,
      timeZoneId: timeZoneId,
    );
  }

  Future<void> _cancel(LearningReminderSlot slot) async {
    try {
      await _gateway.cancelSlot(slot);
    } on Object {
      return;
    }
    _appliedSignatures.remove(slot);
  }

  String _signature(
    LearningReminderNotificationPlan notification,
    String timeZoneId,
  ) {
    return [
      timeZoneId,
      notification.slot.name,
      notification.reason.name,
      notification.firstLocalDate,
      notification.firstTriggerUtc.toUtc().toIso8601String(),
      '${notification.minuteOfDay}',
      '${notification.repeatDaily}',
      notification.title,
      notification.body,
      notification.route,
    ].join('|');
  }

  void dispose() {
    status.dispose();
  }
}
