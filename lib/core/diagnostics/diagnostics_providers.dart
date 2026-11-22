import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_diagnostics.dart';
import 'performance_tracker.dart';

final appDiagnosticsProvider = Provider<AppDiagnostics>(
  (ref) => AppDiagnostics(),
);

final performanceTrackerProvider = Provider<PerformanceTracker>(
  (ref) => PerformanceTracker(ref.watch(appDiagnosticsProvider)),
);
