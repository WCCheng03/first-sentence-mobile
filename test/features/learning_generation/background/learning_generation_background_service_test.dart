import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_service.dart';

/// Gateway double that fails the first N start requests, simulating the
/// transient stop/start hand-off against a stale foreground service.
class _FlakyGateway implements LearningGenerationForegroundTaskGateway {
  _FlakyGateway({this.failuresBeforeStart = 0});

  int failuresBeforeStart;
  int startCalls = 0;

  @override
  void addTaskDataCallback(void Function(Object data) callback) {}

  @override
  Future<NotificationPermission> ensureNotificationPermission() async =>
      NotificationPermission.granted;

  @override
  void initializeCommunicationPort() {}

  @override
  void removeTaskDataCallback(void Function(Object data) callback) {}

  @override
  void sendCancelCommand(String taskId) {}

  @override
  void sendStopAutoRetryCommand(String taskId) {}

  @override
  Future<void> startTaskService(String taskId) async {
    startCalls++;
    if (startCalls <= failuresBeforeStart) {
      throw StateError('Injected transient start failure.');
    }
  }

  @override
  Future<void> stopTaskService() async {}

  @override
  Future<void> updateNotification({
    required String title,
    required String text,
  }) async {}
}

void main() {
  test('start retries once after a transient gateway failure', () async {
    final gateway = _FlakyGateway(failuresBeforeStart: 1);
    final service = FlutterLearningGenerationBackgroundService(
      gateway: gateway,
      startRetryDelay: Duration.zero,
    );
    addTearDown(service.dispose);

    await service.start('learning.test');

    expect(gateway.startCalls, 2);
  });

  test('start rethrows after exhausting its attempts', () async {
    final gateway = _FlakyGateway(failuresBeforeStart: 99);
    final service = FlutterLearningGenerationBackgroundService(
      gateway: gateway,
      startRetryDelay: Duration.zero,
      startMaxAttempts: 3,
    );
    addTearDown(service.dispose);

    await expectLater(service.start('learning.test'), throwsStateError);
    expect(gateway.startCalls, 3);
  });

  test('a successful first attempt does not retry', () async {
    final gateway = _FlakyGateway();
    final service = FlutterLearningGenerationBackgroundService(
      gateway: gateway,
      startRetryDelay: Duration.zero,
    );
    addTearDown(service.dispose);

    await service.start('learning.test');

    expect(gateway.startCalls, 1);
  });
}
