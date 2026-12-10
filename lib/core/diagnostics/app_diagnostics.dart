import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../io/device_file_gateway.dart';

const int _maxEvents = 40;
const int _maxStackLines = 60;
const int _maxStackChars = 12000;
const int _maxLogBytes = 512 * 1024;

/// Bounded, but wide enough for one full generation event: lifecycle
/// counters, all GenerationCallCounts categories, the issue tally and the
/// fixed section-15 recovery counters.
const int _maxStructuredContextEntries = 56;

/// One redacted diagnostic event.
///
/// Error messages are intentionally not stored: provider errors, request
/// bodies and user content must never leak into an exported support bundle.
class DiagnosticEvent {
  const DiagnosticEvent({
    required this.id,
    required this.occurredAt,
    required this.source,
    required this.errorType,
    required this.stackTrace,
    this.eventType,
    this.context = const {},
  });

  final String id;
  final DateTime occurredAt;
  final String source;
  final String errorType;
  final String stackTrace;

  /// Present for structured lifecycle events; null for plain error records.
  final String? eventType;

  /// Allow-listed counters and category labels only; never content.
  final Map<String, Object?> context;

  Map<String, Object?> toJson() => {
    'id': id,
    'occurredAt': occurredAt.toUtc().toIso8601String(),
    'source': source,
    'errorType': errorType,
    'stackTrace': stackTrace,
    if (eventType != null) 'eventType': eventType,
    if (context.isNotEmpty) 'context': context,
  };

  factory DiagnosticEvent.fromJson(Map<String, Object?> json) {
    final occurredAt = DateTime.tryParse(json['occurredAt'] as String? ?? '');
    final id = json['id'] as String?;
    final source = json['source'] as String?;
    final errorType = json['errorType'] as String?;
    final stackTrace = json['stackTrace'] as String?;
    if (id == null ||
        id.isEmpty ||
        occurredAt == null ||
        source == null ||
        errorType == null ||
        stackTrace == null) {
      throw const FormatException('invalid diagnostic event');
    }
    final eventType = json['eventType'] as String?;
    final rawContext = json['context'];
    return DiagnosticEvent(
      id: id,
      occurredAt: occurredAt.toUtc(),
      source: source,
      errorType: errorType,
      stackTrace: stackTrace,
      eventType: eventType == null || eventType.isEmpty ? null : eventType,
      context: rawContext is Map
          ? AppDiagnostics.sanitizeStructuredContext(
              rawContext.cast<String, Object?>(),
            )
          : const {},
    );
  }
}

/// Bounded persistence boundary for diagnostic events.
abstract interface class DiagnosticLogStore {
  Future<List<DiagnosticEvent>> read();

  Future<void> append(DiagnosticEvent event);

  Future<void> clear();
}

/// In-memory store used by tests and as a fallback when file storage is
/// unavailable.
class MemoryDiagnosticLogStore implements DiagnosticLogStore {
  final List<DiagnosticEvent> _events = <DiagnosticEvent>[];

  @override
  Future<List<DiagnosticEvent>> read() async =>
      List<DiagnosticEvent>.unmodifiable(_events);

  @override
  Future<void> append(DiagnosticEvent event) async {
    _events.add(event);
    if (_events.length > _maxEvents) {
      _events.removeRange(0, _events.length - _maxEvents);
    }
  }

  @override
  Future<void> clear() async => _events.clear();
}

/// Writes one JSON object per line under the app support directory.
class FileDiagnosticLogStore implements DiagnosticLogStore {
  FileDiagnosticLogStore(Directory root) : _rootLoader = (() async => root);

  FileDiagnosticLogStore.forAppSupport()
    : _rootLoader = (() async => getApplicationSupportDirectory());

  final Future<Directory> Function() _rootLoader;

  Future<File> _file() async {
    final root = await _rootLoader();
    final directory = Directory(p.join(root.path, 'diagnostics'));
    await directory.create(recursive: true);
    return File(p.join(directory.path, 'events.jsonl'));
  }

  @override
  Future<List<DiagnosticEvent>> read() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return const <DiagnosticEvent>[];
      }
      final events = <DiagnosticEvent>[];
      for (final line in const LineSplitter().convert(
        await file.readAsString(),
      )) {
        if (line.trim().isEmpty) {
          continue;
        }
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) {
            events.add(DiagnosticEvent.fromJson(decoded));
          }
        } on Object {
          // A corrupt line must not make the remaining diagnostic log
          // unreadable. The file is bounded and regenerated on demand.
        }
      }
      return events;
    } on Object {
      return const <DiagnosticEvent>[];
    }
  }

  @override
  Future<void> append(DiagnosticEvent event) async {
    final file = await _file();
    await file.writeAsString(
      '${jsonEncode(event.toJson())}\n',
      mode: FileMode.append,
      flush: true,
    );
    if (await file.length() > _maxLogBytes) {
      await _trim(file);
    }
  }

  Future<void> _trim(File file) async {
    final lines = await file.readAsLines();
    final kept = lines.length <= _maxEvents
        ? lines
        : lines.sublist(lines.length - _maxEvents);
    await file.writeAsString(
      kept.isEmpty ? '' : '${kept.join('\n')}\n',
      flush: true,
    );
  }

  @override
  Future<void> clear() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        await file.delete();
      }
    } on Object {
      // Clearing diagnostics is best effort.
    }
  }
}

/// Application-lifetime diagnostics buffer with redacted, bounded output.
class AppDiagnostics {
  AppDiagnostics({
    DiagnosticLogStore? store,
    DateTime Function()? clock,
    Uuid? uuid,
  }) : _store = store ?? FileDiagnosticLogStore.forAppSupport(),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       _uuid = uuid ?? const Uuid();

  final DiagnosticLogStore _store;
  final DateTime Function() _clock;
  final Uuid _uuid;
  final List<DiagnosticEvent> _memory = <DiagnosticEvent>[];
  Future<void> _writeQueue = Future<void>.value();

  /// Context keys allowed in structured events. Anything not in
  /// this set is dropped, so filenames, source text, prompts, responses, keys,
  /// headers and endpoints can never enter the support bundle.
  static const Set<String> structuredContextKeys = {
    'phase',
    'chunkIndex',
    'attempt',
    'failureKind',
    'failureCategory',
    'retryState',
    'retryDelayMs',
    'nextRetryInMs',
    'retryingChunkCount',
    'elapsedMs',
    'generationCalls',
    'generationRepairCalls',
    'extractionCalls',
    'extractionRepairCalls',
    'wordGenerationCalls',
    'wordGenerationRepairCalls',
    'reviewCalls',
    'reviewRepairCalls',
    'compatibilityFallback',
    'networkRetry',
    'manualWordReview',
    'wordCoreCalls',
    'wordCoreRepairCalls',
    'wordCoreFreshRetryCalls',
    'wordQuestionsCalls',
    'wordQuestionsRepairCalls',
    'wordQuestionsFreshRetryCalls',
    'wordReviewCalls',
    'wordReviewCorrectionCalls',
    'reviewChangedCount',
    'structuredOutputMode',
    'structuredOutputFallbackFrom',
    'structuredOutputFallbackTo',
    'outputTruncated',
    'wordCompletedCount',
    'wordSkippedCount',
    'skipReasonTop',
    'reviewUnavailableCount',
    'repairRecoveredCount',
    'freshRetryRecoveredCount',
    // Redacted decoder-error tally from learning-material generation.
    'validationIssueTotal',
    'validationIssueTop',
    'validationIssueTopCount',
    'validationIssueBreakdown',
    // Performance trace keys added by PerformanceTracker.
    'traceName',
    'cancelled',
    'wordCountBucket',
    'messageCountBucket',
    'fileSizeBucket',
    'refreshReason',
    'databaseWriteBatches',
    'asrProvider',
    'asrModel',
    'httpStatus',
  };

  /// Drops unsafe entries and bounds the values of a structured context map.
  static Map<String, Object?> sanitizeStructuredContext(
    Map<String, Object?> context,
  ) {
    final sanitized = <String, Object?>{};
    for (final entry in context.entries) {
      if (sanitized.length >= _maxStructuredContextEntries) {
        break;
      }
      if (!structuredContextKeys.contains(entry.key)) {
        continue;
      }
      final value = entry.value;
      switch (value) {
        case int() when value >= 0:
          sanitized[entry.key] = value;
        case bool():
          sanitized[entry.key] = value;
        case String():
          final label = _sanitizeContextLabel(value);
          if (label != null) {
            sanitized[entry.key] = label;
          }
        default:
          break;
      }
    }
    return Map.unmodifiable(sanitized);
  }

  static String? _sanitizeContextLabel(String value) {
    final normalized = value.replaceAll(RegExp(r'[^A-Za-z0-9_.:-]'), '_');
    if (normalized.isEmpty) {
      return null;
    }
    return normalized.length <= 40 ? normalized : normalized.substring(0, 40);
  }

  /// Records an error without persisting its message or request content.
  void record(Object error, StackTrace? stackTrace, {required String source}) {
    final event = DiagnosticEvent(
      id: _uuid.v4(),
      occurredAt: _clock().toUtc(),
      source: _safeLabel(source),
      errorType: _safeErrorType(error),
      stackTrace: _safeStack(stackTrace),
    );
    _append(event);
  }

  /// Records a bounded, redacted lifecycle event with allow-listed counters
  /// and category labels only. Unknown keys and unsafe value types are
  /// dropped, so generation content can never reach the exported bundle.
  void recordStructuredEvent({
    required String source,
    required String eventType,
    Map<String, Object?> context = const {},
  }) {
    final safeType = _safeLabel(eventType);
    final event = DiagnosticEvent(
      id: _uuid.v4(),
      occurredAt: _clock().toUtc(),
      source: _safeLabel(source),
      errorType: safeType,
      stackTrace: '',
      eventType: safeType,
      context: sanitizeStructuredContext(context),
    );
    _append(event);
  }

  void _append(DiagnosticEvent event) {
    _memory.add(event);
    if (_memory.length > _maxEvents) {
      _memory.removeRange(0, _memory.length - _maxEvents);
    }
    _writeQueue = _writeQueue.then((_) async {
      try {
        await _store.append(event);
      } on Object {
        // Diagnostics must never destabilize the feature that reported the
        // error. The in-memory copy remains available for this session.
      }
    });
  }

  Future<void> flush() => _writeQueue;

  Future<List<DiagnosticEvent>> events() async {
    await flush();
    List<DiagnosticEvent> stored;
    try {
      stored = await _store.read();
    } on Object {
      stored = const <DiagnosticEvent>[];
    }
    final byId = <String, DiagnosticEvent>{
      for (final event in stored) event.id: event,
      for (final event in _memory) event.id: event,
    };
    final merged = byId.values.toList(growable: false)
      ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
    return merged.length > _maxEvents
        ? merged.sublist(merged.length - _maxEvents)
        : merged;
  }

  Future<Uint8List> exportBundle({
    required String appVersion,
    DateTime? now,
  }) async {
    final generatedAt = (now ?? _clock()).toUtc();
    final payload = <String, Object?>{
      'schemaVersion': 1,
      'kind': 'langrage.diagnostics',
      'generatedAt': generatedAt.toIso8601String(),
      'appVersion': appVersion,
      'runtime': {
        'operatingSystem': Platform.operatingSystem,
        'operatingSystemVersion': Platform.operatingSystemVersion,
        'dartVersion': Platform.version,
        'releaseMode': kReleaseMode,
      },
      'events': [for (final event in await events()) event.toJson()],
    };
    return Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)),
    );
  }

  Future<Uint8List> shareBundle({
    required DeviceFileGateway gateway,
    required String appVersion,
    DateTime? now,
  }) async {
    final generatedAt = (now ?? _clock()).toUtc();
    final bytes = await exportBundle(appVersion: appVersion, now: generatedAt);
    await gateway.shareFile(fileName: _fileName(generatedAt), bytes: bytes);
    return bytes;
  }

  Future<void> clear() async {
    await _writeQueue;
    _memory.clear();
    await _store.clear();
  }

  String _safeErrorType(Object error) {
    final raw = error.runtimeType.toString();
    return raw.length <= 160 ? raw : raw.substring(0, 160);
  }

  String _safeLabel(String value) {
    final normalized = value.replaceAll(RegExp(r'[^A-Za-z0-9_.:-]'), '_');
    return normalized.length <= 80 ? normalized : normalized.substring(0, 80);
  }

  String _safeStack(StackTrace? stackTrace) {
    if (stackTrace == null) {
      return '';
    }
    final lines = const LineSplitter()
        .convert(stackTrace.toString())
        .take(_maxStackLines)
        .join('\n');
    return lines.length <= _maxStackChars
        ? lines
        : lines.substring(0, _maxStackChars);
  }

  String _fileName(DateTime generatedAt) {
    final stamp = generatedAt
        .toUtc()
        .toIso8601String()
        .replaceAll(RegExp(r'[-:.]'), '')
        .replaceAll('T', '-')
        .replaceAll('Z', '');
    return 'langrage-diagnostics-$stamp.json';
  }
}
