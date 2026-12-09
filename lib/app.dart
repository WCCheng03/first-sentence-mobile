import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'app_router.dart';
import 'core/diagnostics/performance_tracker.dart';
import 'core/state/app_data_change.dart';
import 'core/state/app_theme_mode.dart';
import 'core/theme.dart';
import 'features/learning_generation/application/learning_generation_task_providers.dart';
import 'features/local_ai/presentation/widgets/startup_recovery_banner.dart';
import 'features/local_learning/application/learning_reminder_providers.dart';
import 'features/local_learning/domain/learning_reminder_gateway.dart';
import 'features/local_learning/application/local_learning_providers.dart';

class FirstSentenceApp extends ConsumerStatefulWidget {
  const FirstSentenceApp({this.startupTrace, super.key});

  /// Started by `main`; completed on the first frame that can show home data.
  final PerformanceTraceHandle? startupTrace;

  @override
  ConsumerState<FirstSentenceApp> createState() => _FirstSentenceAppState();
}

class _FirstSentenceAppState extends ConsumerState<FirstSentenceApp> {
  PerformanceTraceHandle? _startupTrace;
  bool _startupTraceStarted = false;

  @override
  void initState() {
    super.initState();
    _startupTrace = widget.startupTrace;
    if (_startupTrace != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _awaitStartupHome());
    }
  }

  Future<void> _awaitStartupHome() async {
    if (_startupTrace == null || _startupTraceStarted) {
      return;
    }
    _startupTraceStarted = true;
    try {
      await ref.read(learningHomeReadyProvider.future);
    } on Object {
      _cancelStartupTrace();
      return;
    }
    if (!mounted) {
      _cancelStartupTrace();
      return;
    }
    // The data future can resolve after the frame has already painted. Wait
    // for the next frame so startup measures until ready home data is
    // renderable, not merely until the provider returns it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _cancelStartupTrace();
        return;
      }
      _finishStartupTrace();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _finishStartupTrace() {
    final trace = _startupTrace;
    _startupTrace = null;
    trace?.finish();
  }

  void _cancelStartupTrace() {
    final trace = _startupTrace;
    _startupTrace = null;
    trace?.cancel();
  }

  @override
  void dispose() {
    _cancelStartupTrace();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watchAppDataRevision();
    ref.watch(appDataLifecycleRefreshProvider);
    if (ref.watch(learningReminderIntegrationEnabledProvider)) {
      ref.watch(learningReminderSyncProvider);
    }
    if (ref.watch(learningGenerationBackgroundEnabledProvider)) {
      ref.watch(learningGenerationAppLifecycleDraftFlusherProvider);
    }
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(
      appThemeModeProvider.select(
        (value) => value.valueOrNull ?? ThemeMode.system,
      ),
    );
    return LearningGenerationNotificationRouteListener(
      router: router,
      child: LearningReminderNotificationRouteListener(
        router: router,
        child: MaterialApp.router(
          title: '第一句',
          theme: buildAppTheme(),
          darkTheme: buildAppTheme(Brightness.dark),
          themeMode: themeMode,
          routerConfig: router,
          builder: (context, child) =>
              StartupRecoveryBanner(child: child ?? const SizedBox.shrink()),
        ),
      ),
    );
  }
}

class LearningReminderNotificationRouteListener extends ConsumerWidget {
  const LearningReminderNotificationRouteListener({
    required this.router,
    required this.child,
    super.key,
  });

  final GoRouter router;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<AsyncValue<LearningReminderClick>>(
      learningReminderClicksProvider,
      (previous, next) {
        final event = next.asData?.value;
        if (event == null) {
          return;
        }
        router.go(normalizeReminderRoute(event.route));
      },
    );
    return child;
  }
}

/// Routes live foreground-service notification taps into the app router.
class LearningGenerationNotificationRouteListener extends ConsumerWidget {
  const LearningGenerationNotificationRouteListener({
    required this.router,
    required this.child,
    super.key,
  });

  final GoRouter router;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(learningGenerationBackgroundEnabledProvider)) {
      ref.listen<AsyncValue<LearningGenerationNotificationRouteEvent>>(
        learningGenerationNotificationRoutesProvider,
        (previous, next) {
          final event = next.asData?.value;
          if (event == null || !_isSupportedRoute(event.route)) {
            return;
          }
          router.go(event.route);
        },
      );
    }
    return child;
  }

  static bool _isSupportedRoute(String route) {
    return route == '/learning/generate/progress' ||
        route == '/learning/generate/confirm';
  }
}
