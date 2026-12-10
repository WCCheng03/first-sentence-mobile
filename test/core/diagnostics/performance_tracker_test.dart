import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/diagnostics/performance_tracker.dart';

void main() {
  late AppDiagnostics diagnostics;
  var tick = 0;

  setUp(() {
    tick = 0;
    // A strictly increasing clock keeps event order identical to record order.
    diagnostics = AppDiagnostics(
      store: MemoryDiagnosticLogStore(),
      clock: () =>
          DateTime.utc(2026, 11, 9, 12).add(Duration(microseconds: ++tick)),
    );
  });

  test('successful trace records allow-listed buckets and duration', () async {
    final tracker = PerformanceTracker(
      diagnostics,
      now: () => DateTime.utc(2026, 11, 9, 12),
    );
    tracker.record(
      name: 'learningHomeLoad',
      elapsedMs: 123,
      cancelled: false,
      context: {
        'wordCountBucket': PerformanceQuantityBucket.large,
        'messageCountBucket': PerformanceQuantityBucket.small,
        'fileSizeBucket': PerformanceSizeBucket.upTo1Mb,
        'refreshReason': 'materialsChanged',
        'databaseWriteBatches': 3,
        'prompt': 'secret prompt',
      },
    );
    await diagnostics.flush();

    final exported = utf8.decode(
      await diagnostics.exportBundle(appVersion: 'test'),
    );
    expect(exported, contains('learningHomeLoad'));
    expect(exported, contains('"elapsedMs": 123'));
    expect(exported, contains('"wordCountBucket": "1000-9999"'));
    expect(exported, contains('"messageCountBucket": "1-99"'));
    expect(exported, contains('"fileSizeBucket": "64KB-1MB"'));
    expect(exported, contains('materialsChanged'));
    expect(exported, isNot(contains('secret prompt')));
    expect(exported, isNot(contains('"prompt"')));
  });

  test('cancel and duplicate tracing keep bounded state', () async {
    final tracker = PerformanceTracker(
      diagnostics,
      now: () => DateTime.utc(2026, 11, 9, 12),
    );
    final trace = tracker.startTrace(
      'chatSend',
      context: {'refreshReason': 'user'},
    );
    trace.cancel(
      context: {'messageCountBucket': PerformanceQuantityBucket.large},
    );
    for (var index = 0; index < 13; index++) {
      tracker.record(name: 'chatSend', elapsedMs: index, cancelled: false);
    }
    await diagnostics.flush();

    // At most twelve traces per name reach the log for a session.
    final traces = (await diagnostics.events())
        .where((event) => event.eventType == 'performance')
        .toList();
    expect(traces, hasLength(12));
    expect(traces.first.context['traceName'], 'chatSend');
    expect(traces.first.context['cancelled'], isTrue);
    expect(traces.first.context['refreshReason'], 'user');
    expect(traces.first.context['messageCountBucket'], '1000-9999');
    expect(traces.last.context['cancelled'], isFalse);
    expect(traces.last.context['elapsedMs'], 10);

    // The retained session state keeps the twelve most recent completions.
    final recent = tracker.recentTraces('chatSend');
    expect(recent, hasLength(12));
    expect(recent.first.elapsedMs, 1);
    expect(recent.last.elapsedMs, 12);
    expect(recent.every((record) => record.cancelled), isFalse);
    expect(
      recent.every(
        (record) => record.completedAt == DateTime.utc(2026, 11, 9, 12),
      ),
      isTrue,
    );
  });

  test('record validates duration and drops unknown unsafe values', () async {
    final tracker = PerformanceTracker(
      diagnostics,
      now: () => DateTime.utc(2026, 11, 9, 12),
    );
    expect(
      () => tracker.record(name: 'startup', elapsedMs: -1, cancelled: false),
      throwsArgumentError,
    );
    expect(tracker.recentTraces('startup'), isEmpty);

    tracker.record(
      name: 'startup',
      elapsedMs: 4,
      cancelled: false,
      context: {
        'refreshReason': 'private/source.txt',
        'wordCountBucket': 'huge',
        'databaseWriteBatches': 2,
        'unknownKey': 'drop-me',
      },
    );
    tracker.record(
      name: 'startup',
      elapsedMs: 5,
      cancelled: false,
      context: {
        'refreshReason': 'daily review list',
        'databaseWriteBatches': -3,
      },
    );
    await diagnostics.flush();

    final events = await diagnostics.events();
    expect(events, hasLength(2));
    expect(events.first.context['traceName'], 'startup');
    expect(events.first.context['refreshReason'], isNull);
    expect(events.first.context['wordCountBucket'], isNull);
    expect(events.first.context['databaseWriteBatches'], 2);
    expect(events.first.context.containsKey('unknownKey'), isFalse);
    expect(events.last.context['refreshReason'], isNull);
    expect(events.last.context['databaseWriteBatches'], isNull);
  });

  test('bucket boundaries use the fixed diagnostic schema', () {
    expect(bucketQuantity(0), PerformanceQuantityBucket.zero);
    expect(bucketQuantity(1), PerformanceQuantityBucket.small);
    expect(bucketQuantity(99), PerformanceQuantityBucket.small);
    expect(bucketQuantity(100), PerformanceQuantityBucket.medium);
    expect(bucketQuantity(999), PerformanceQuantityBucket.medium);
    expect(bucketQuantity(1000), PerformanceQuantityBucket.large);
    expect(bucketQuantity(9999), PerformanceQuantityBucket.large);
    expect(bucketQuantity(10000), PerformanceQuantityBucket.huge);
    expect(bucketQuantity(-5), PerformanceQuantityBucket.zero);

    expect(bucketBytes(0), PerformanceSizeBucket.under64Kb);
    expect(bucketBytes(63 * 1024), PerformanceSizeBucket.under64Kb);
    expect(bucketBytes(64 * 1024), PerformanceSizeBucket.upTo1Mb);
    expect(bucketBytes(1024 * 1024), PerformanceSizeBucket.upTo16Mb);
    expect(bucketBytes(16 * 1024 * 1024), PerformanceSizeBucket.over16Mb);
  });

  test('trace finishes with elapsed time and started context', () async {
    final tracker = PerformanceTracker(
      diagnostics,
      now: () => DateTime.utc(2026, 11, 9, 12),
    );
    final trace = tracker.startTrace(
      'chatLoad',
      context: {'refreshReason': 'sessionOpened'},
    );
    await Future<void>.delayed(const Duration(milliseconds: 1));
    trace.finish(
      context: {'messageCountBucket': PerformanceQuantityBucket.small},
    );
    // A completed handle is inert, so a retried callback cannot double-log.
    trace.finish(context: {'databaseWriteBatches': 9});

    final event = (await diagnostics.events()).single;
    expect(event.source, 'performance');
    expect(event.context['traceName'], 'chatLoad');
    expect(event.context['refreshReason'], 'sessionOpened');
    expect(event.context['messageCountBucket'], '1-99');
    expect(event.context['cancelled'], isFalse);
    expect(event.context['elapsedMs'], greaterThanOrEqualTo(0));
    expect(event.context['databaseWriteBatches'], isNull);
  });

  test('ASR diagnostics keep safe labels and drop sensitive fields', () async {
    final tracker = PerformanceTracker(
      diagnostics,
      now: () => DateTime.utc(2026, 11, 9, 12),
    );
    tracker.record(
      name: 'asrTranscribe',
      elapsedMs: 42,
      cancelled: false,
      context: {
        'asrProvider': 'fish_asr',
        'asrModel': 'transcribe-2-pro',
        'failureKind': 'network',
        'httpStatus': 503,
        'transcript': 'private transcript',
        'audio': 'private audio',
        'apiKey': 'secret-key',
        'requestId': 'request-secret',
        'providerMessage': 'provider secret',
      },
    );

    final event = (await diagnostics.events()).single;
    expect(event.context['asrProvider'], 'fish_asr');
    expect(event.context['asrModel'], 'transcribe-2-pro');
    expect(event.context['failureKind'], 'network');
    expect(event.context['httpStatus'], 503);
    expect(event.context.containsKey('transcript'), isFalse);
    expect(event.context.containsKey('audio'), isFalse);
    expect(event.context.containsKey('apiKey'), isFalse);
    expect(event.context.containsKey('requestId'), isFalse);
    expect(event.context.containsKey('providerMessage'), isFalse);
  });
}
