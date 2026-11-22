import '../data/learning_reminder_repository.dart';
import '../domain/learning_reminder.dart';
import '../domain/learning_reminder_gateway.dart';

class LearningReminderController {
  const LearningReminderController(this._repository, this._gateway);

  final LearningReminderRepository _repository;
  final LearningReminderGateway _gateway;

  Future<void> setEnabled(bool enabled) async {
    if (enabled) {
      try {
        await _gateway.requestNotificationPermission();
      } on Object {
        // Persist the user's intent even when a platform permission fails.
      }
    }
    final current = await _repository.loadConfig();
    await _repository.saveConfig(
      LearningReminderConfig(
        enabled: enabled,
        minuteOfDay: current.minuteOfDay,
      ),
    );
  }

  Future<void> setMinuteOfDay(int minuteOfDay) async {
    if (minuteOfDay < 0 || minuteOfDay > 1439) {
      throw ArgumentError.value(
        minuteOfDay,
        'minuteOfDay',
        'must be between 0 and 1439',
      );
    }
    final current = await _repository.loadConfig();
    await _repository.saveConfig(
      LearningReminderConfig(
        enabled: current.enabled,
        minuteOfDay: minuteOfDay,
      ),
    );
  }

  Future<LearningReminderCapabilities> refreshPermissions() {
    return _gateway.readCapabilities();
  }

  Future<void> openNotificationSettings() {
    return _gateway.openNotificationSettings();
  }

  Future<void> openBatteryOptimizationSettings() {
    return _gateway.openBatteryOptimizationSettings();
  }
}
