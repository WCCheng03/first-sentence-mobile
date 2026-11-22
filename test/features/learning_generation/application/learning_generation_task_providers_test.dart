import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/in_process_learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_service.dart';

import '../../../support/learning_generation_background_fakes.dart';

class _SpyForegroundService implements LearningGenerationBackgroundService {
  @override
  Stream<LearningGenerationTaskProgress> get progress => const Stream.empty();

  @override
  Stream<LearningGenerationTaskPhase> get phases => const Stream.empty();

  @override
  Stream<String> get notificationRoutes => const Stream.empty();

  @override
  Stream<String> get warnings => const Stream.empty();

  @override
  String? get notificationWarning => null;

  @override
  Future<void> start(String taskId) async {}

  @override
  Future<void> cancel() async {}

  @override
  Future<void> stopAutoRetry() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  test('Android devices select the foreground-service adapter', () {
    final foregroundService = _SpyForegroundService();
    final container = ProviderContainer(
      overrides: [
        learningGenerationAndroidForegroundPlatformProvider.overrideWithValue(
          true,
        ),
        learningGenerationForegroundServiceFactoryProvider.overrideWithValue(
          () => foregroundService,
        ),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(learningGenerationBackgroundEnabledProvider), isTrue);
    expect(
      identical(
        container.read(learningGenerationBackgroundServiceProvider),
        foregroundService,
      ),
      isTrue,
    );
  });

  test('non-Android platforms select the in-process adapter', () {
    final container = ProviderContainer(
      overrides: [
        learningGenerationAndroidForegroundPlatformProvider.overrideWithValue(
          false,
        ),
        learningGenerationForegroundServiceFactoryProvider.overrideWithValue(
          () => throw StateError('must not build the foreground service'),
        ),
        learningGenerationTaskStoreProvider.overrideWithValue(
          FakeLearningGenerationTaskStore(),
        ),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(learningGenerationBackgroundEnabledProvider),
      isFalse,
    );
    expect(
      container.read(learningGenerationBackgroundServiceProvider),
      isA<InProcessLearningGenerationBackgroundService>(),
    );
  });
}
