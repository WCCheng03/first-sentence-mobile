import 'app_diagnostics.dart';

/// Count bucket labels used by performance diagnostics.
enum PerformanceQuantityBucket {
  zero('0'),
  small('1-99'),
  medium('100-999'),
  large('1000-9999'),
  huge('10000+');

  const PerformanceQuantityBucket(this.label);

  final String label;
}

/// Byte-size bucket labels used by performance diagnostics.
enum PerformanceSizeBucket {
  under64Kb('<64KB'),
  upTo1Mb('64KB-1MB'),
  upTo16Mb('1MB-16MB'),
  over16Mb('16MB+');

  const PerformanceSizeBucket(this.label);

  final String label;
}

/// Starts one named trace. Owners keep the returned handle and finish or
/// cancel it at their operation boundary.
typedef PerformanceTraceStarter = PerformanceTraceHandle Function(
  String name,
  Map<String, Object?> context,
);

/// Completion control for one started trace.
abstract interface class PerformanceTraceHandle {
  void finish({Map<String, Object?> context = const {}});

  void cancel({Map<String, Object?> context = const {}});
}

/// Bounded, redacted record of one completed trace.
class PerformanceTraceRecord {
  const PerformanceTraceRecord({
    required this.name,
    required this.elapsedMs,
    required this.cancelled,
    required this.completedAt,
    required this.context,
  });

  final String name;
  final int elapsedMs;
  final bool cancelled;
  final DateTime completedAt;
  final Map<String, Object?> context;
}

/// Bounded performance tracing on top of the existing diagnostics channel.
///
/// Timing stays in memory and [AppDiagnostics] owns asynchronous persistence,
/// so a key path never waits for trace file writes, and every recorded value is
/// a duration, a counter, a fixed bucket label or an allow-listed reason label.
class PerformanceTracker {
  PerformanceTracker(this._diagnostics, {DateTime Function()? now})
    : _now = now ?? (() => DateTime.now().toUtc());

  static const String _eventType = 'performance';

  /// Traces kept per name for this session, newest last.
  static const int _maxTracesPerName = 12;

  /// The only context keys a caller may contribute.
  static const Set<String> _contextKeys = {
    'wordCountBucket',
    'messageCountBucket',
    'fileSizeBucket',
    'refreshReason',
    'databaseWriteBatches',
    'asrProvider',
    'asrModel',
    'failureKind',
    'httpStatus',
  };

  static const Set<String> _labelKeys = {
    'refreshReason',
    'asrProvider',
    'asrModel',
    'failureKind',
  };

  /// Labels must look like identifiers: content, paths and free text are
  /// rejected outright instead of being rewritten into the log.
  static final RegExp _safeLabel = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9_.:-]{0,39}$',
  );

  final AppDiagnostics _diagnostics;
  final DateTime Function() _now;
  final Map<String, List<PerformanceTraceRecord>> _tracesByName = {};
  final Map<String, int> _emittedByName = {};

  /// Starts one trace. The [context] given here is merged into the completion
  /// record, so callers can attach a reason up front and counts on finish.
  PerformanceTraceHandle startTrace(
    String name, {
    Map<String, Object?> context = const {},
  }) {
    final startedContext = Map<String, Object?>.of(context);
    final watch = Stopwatch()..start();
    return _PerformanceTraceHandle(
      onComplete: (cancelled, completionContext) {
        _complete(
          name: name,
          elapsedMs: watch.elapsedMilliseconds,
          cancelled: cancelled,
          context: {...startedContext, ...completionContext},
        );
      },
    );
  }

  /// Records an already measured trace, used where the duration comes from a
  /// caller-owned stopwatch.
  void record({
    required String name,
    required int elapsedMs,
    required bool cancelled,
    Map<String, Object?> context = const {},
  }) {
    _complete(
      name: name,
      elapsedMs: elapsedMs,
      cancelled: cancelled,
      context: context,
    );
  }

  /// The most recent traces for [name], oldest first.
  List<PerformanceTraceRecord> recentTraces(String name) =>
      List<PerformanceTraceRecord>.unmodifiable(
        _tracesByName[name] ?? const <PerformanceTraceRecord>[],
      );

  void _complete({
    required String name,
    required int elapsedMs,
    required bool cancelled,
    required Map<String, Object?> context,
  }) {
    if (elapsedMs < 0) {
      throw ArgumentError.value(elapsedMs, 'elapsedMs', 'must not be negative');
    }
    final values = <String, Object?>{
      'elapsedMs': elapsedMs,
      'cancelled': cancelled,
      ..._safeContext(context),
    };
    final records = _tracesByName.putIfAbsent(
      name,
      () => <PerformanceTraceRecord>[],
    );
    records.add(
      PerformanceTraceRecord(
        name: name,
        elapsedMs: elapsedMs,
        cancelled: cancelled,
        completedAt: _now(),
        context: Map<String, Object?>.unmodifiable(values),
      ),
    );
    if (records.length > _maxTracesPerName) {
      records.removeRange(0, records.length - _maxTracesPerName);
    }

    // A session only ever emits a bounded number of traces per name; later
    // repeats stay out of the log so a hot path cannot push other diagnostics
    // events out of the shared buffer.
    final emitted = _emittedByName[name] ?? 0;
    if (emitted >= _maxTracesPerName) {
      return;
    }
    _emittedByName[name] = emitted + 1;
    _diagnostics.recordStructuredEvent(
      source: _eventType,
      eventType: _eventType,
      context: {'traceName': name, ...values},
    );
  }

  Map<String, Object?> _safeContext(Map<String, Object?> context) {
    final values = <String, Object?>{};
    for (final entry in context.entries) {
      final key = entry.key;
      if (!_contextKeys.contains(key)) {
        continue;
      }
      final value = entry.value;
      switch (value) {
        case int() when value >= 0:
          values[key] = value;
        case bool():
          values[key] = value;
        case PerformanceQuantityBucket():
          values[key] = value.label;
        case PerformanceSizeBucket():
          values[key] = value.label;
        case String()
            when _labelKeys.contains(key) && _safeLabel.hasMatch(value):
          values[key] = value;
        default:
          break;
      }
    }
    return values;
  }
}

final class _PerformanceTraceHandle implements PerformanceTraceHandle {
  _PerformanceTraceHandle({required this._onComplete});

  final void Function(bool cancelled, Map<String, Object?> context) _onComplete;
  bool _completed = false;

  @override
  void finish({Map<String, Object?> context = const {}}) =>
      _complete(cancelled: false, context: context);

  @override
  void cancel({Map<String, Object?> context = const {}}) =>
      _complete(cancelled: true, context: context);

  void _complete({
    required bool cancelled,
    required Map<String, Object?> context,
  }) {
    if (_completed) {
      return;
    }
    _completed = true;
    _onComplete(cancelled, context);
  }
}

/// Maps a count onto the fixed diagnostic quantity buckets.
PerformanceQuantityBucket bucketQuantity(int count) {
  if (count <= 0) {
    return PerformanceQuantityBucket.zero;
  }
  if (count < 100) {
    return PerformanceQuantityBucket.small;
  }
  if (count < 1000) {
    return PerformanceQuantityBucket.medium;
  }
  if (count < 10000) {
    return PerformanceQuantityBucket.large;
  }
  return PerformanceQuantityBucket.huge;
}

/// Maps a byte count onto the fixed diagnostic size buckets.
PerformanceSizeBucket bucketBytes(int byteCount) {
  if (byteCount < 64 * 1024) {
    return PerformanceSizeBucket.under64Kb;
  }
  if (byteCount < 1024 * 1024) {
    return PerformanceSizeBucket.upTo1Mb;
  }
  if (byteCount < 16 * 1024 * 1024) {
    return PerformanceSizeBucket.upTo16Mb;
  }
  return PerformanceSizeBucket.over16Mb;
}
