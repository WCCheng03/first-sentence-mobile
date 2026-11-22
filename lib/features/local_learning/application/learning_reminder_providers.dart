import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/app_database_provider.dart';
import '../../../core/state/app_data_change.dart';
import '../data/learning_reminder_repository.dart';
import '../domain/learning_reminder.dart';
import '../domain/learning_reminder_gateway.dart';
import 'learning_reminder_controller.dart';
import 'learning_reminder_coordinator.dart';
import 'local_learning_providers.dart';

final learningReminderGatewayProvider = Provider<LearningReminderGateway>(
  (ref) => const _UnavailableLearningReminderGateway(),
);

final learningReminderInitialRouteProvider = Provider<String?>((ref) => null);

final learningReminderIntegrationEnabledProvider = Provider<bool>(
  (ref) => false,
);

final learningReminderRepositoryProvider = Provider<LearningReminderRepository>(
  (ref) => LearningReminderRepository(
    ref.watch(appDatabaseProvider),
    clock: ref.watch(learningClockProvider),
  ),
);

final learningReminderConfigProvider = StreamProvider<LearningReminderConfig>((
  ref,
) {
  return ref.watch(learningReminderRepositoryProvider).watchConfig();
});

final learningReminderLocalDateProvider = StreamProvider<String>((ref) {
  final clock = ref.watch(learningClockProvider);
  ref.watch(appResumeRevisionProvider);
  late final StreamController<String> controller;
  Timer? timer;

  void scheduleMidnight() {
    final now = clock.nowUtc();
    final localDate = clock.localDate(now);
    final nextDate = _addLocalDays(localDate, 1);
    final nextMidnight = clock.localMinuteUtc(nextDate, 0);
    timer = Timer(
      nextMidnight.difference(now) + const Duration(seconds: 1),
      () {
        controller.add(clock.localDate(clock.nowUtc()));
        scheduleMidnight();
      },
    );
  }

  controller = StreamController<String>(
    onListen: () {
      controller.add(clock.localDate(clock.nowUtc()));
      scheduleMidnight();
    },
    onCancel: () {
      timer?.cancel();
    },
  );
  ref.onDispose(() {
    timer?.cancel();
    controller.close();
  });
  return controller.stream;
});

final aiConversationTodayProvider = StreamProvider<bool>((ref) {
  final localDate = ref.watch(learningReminderLocalDateProvider);
  if (localDate.hasError) {
    throw localDate.error!;
  }
  if (!localDate.hasValue) {
    return const Stream<bool>.empty();
  }
  return ref
      .watch(learningReminderRepositoryProvider)
      .watchHasAiConversationOn(localDate.value!);
});

final learningReminderCapabilitiesProvider =
    FutureProvider<LearningReminderCapabilities>((ref) {
      ref.watch(appResumeRevisionProvider);
      return ref.watch(learningReminderGatewayProvider).readCapabilities();
    });

final learningReminderDecisionProvider =
    Provider<AsyncValue<LearningReminderDecision?>>((ref) {
      final config = ref.watch(learningReminderConfigProvider);
      if (config.hasError) {
        return AsyncValue.error(
          config.error!,
          config.stackTrace ?? StackTrace.current,
        );
      }
      if (config.isLoading && !config.hasValue) {
        return const AsyncValue.loading();
      }
      final configValue = config.value ?? LearningReminderConfig.defaults;
      if (!configValue.enabled) {
        return AsyncValue.data(LearningReminderDecision(config: configValue));
      }

      final home = ref.watch(learningHomeProvider);
      if (home.hasError) {
        return AsyncValue.error(
          home.error!,
          home.stackTrace ?? StackTrace.current,
        );
      }
      if (home.isLoading && !home.hasValue) {
        return const AsyncValue.loading();
      }

      final aiConversation = ref.watch(aiConversationTodayProvider);
      if (aiConversation.hasError) {
        return AsyncValue.error(
          aiConversation.error!,
          aiConversation.stackTrace ?? StackTrace.current,
        );
      }
      if (aiConversation.isLoading && !aiConversation.hasValue) {
        return const AsyncValue.loading();
      }

      final data = home.value;
      final hasPlan = data != null;
      final hasValidMaterials = data?.materials.isNotEmpty ?? false;
      final hasIncompleteTask = data == null
          ? false
          : learningTaskIncomplete(
              hasValidMaterials: hasValidMaterials,
              itemCount: data.today.items.length,
              isComplete: data.isComplete,
            );
      final clock = ref.watch(learningClockProvider);
      return AsyncValue.data(
        decideLearningReminder(
          config: configValue,
          hasPlan: hasPlan,
          hasValidMaterials: hasValidMaterials,
          hasAiConversationToday: aiConversation.value ?? false,
          hasIncompleteTask: hasIncompleteTask,
          nowUtc: clock.nowUtc(),
          clock: clock,
        ),
      );
    });

final learningReminderCoordinatorProvider =
    Provider<LearningReminderCoordinator>((ref) {
      final coordinator = LearningReminderCoordinator(
        ref.watch(learningReminderGatewayProvider),
      );
      ref.onDispose(coordinator.dispose);
      return coordinator;
    });

final learningReminderRuntimeStatusProvider =
    Provider<ValueNotifier<LearningReminderRuntimeStatus>>((ref) {
      return ref.watch(learningReminderCoordinatorProvider).status;
    });

/// Keeps the app subscribed to reminder inputs. The coordinator refreshes the
/// time zone before each apply, so resume-triggered rebuilds are serialized.
final learningReminderSyncProvider = Provider<void>((ref) {
  final coordinator = ref.watch(learningReminderCoordinatorProvider);

  ref.listen<AsyncValue<LearningReminderDecision?>>(
    learningReminderDecisionProvider,
    (_, next) {
      final decision = next.asData?.value;
      if (decision != null) {
        unawaited(coordinator.apply(decision));
      }
    },
    fireImmediately: true,
  );

  ref.listen<int>(appResumeRevisionProvider, (previous, next) {
    if (previous == null) {
      return;
    }
    final decision = ref.read(learningReminderDecisionProvider).asData?.value;
    if (decision != null) {
      unawaited(coordinator.apply(decision, force: true));
    }
  });
});

final learningReminderClicksProvider = StreamProvider<LearningReminderClick>((
  ref,
) {
  return ref.watch(learningReminderGatewayProvider).clicks;
});

final learningReminderControllerProvider = Provider<LearningReminderController>(
  (ref) => LearningReminderController(
    ref.watch(learningReminderRepositoryProvider),
    ref.watch(learningReminderGatewayProvider),
  ),
);

class _UnavailableLearningReminderGateway implements LearningReminderGateway {
  const _UnavailableLearningReminderGateway();

  @override
  Stream<LearningReminderClick> get clicks => const Stream.empty();

  @override
  Future<void> cancelSlot(LearningReminderSlot slot) async {}

  @override
  Future<void> initialize() async {}

  @override
  Future<void> openNotificationSettings() async {}

  @override
  Future<void> openBatteryOptimizationSettings() async {}

  @override
  Future<LearningReminderCapabilities> readCapabilities() async {
    return const LearningReminderCapabilities(
      notificationsEnabled: false,
      batteryOptimizationsIgnored: false,
    );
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
  }) async {}

  @override
  LearningReminderClick? takeInitialClick() => null;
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
