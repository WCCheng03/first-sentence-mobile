import 'dart:async';

import 'package:dio/dio.dart';

import 'llm_provider_models.dart';
import 'space_id.dart';

/// Vendor-neutral JSON schema supplied to a structured completion.
class LlmJsonSchema {
  const LlmJsonSchema({
    required this.name,
    required this.schema,
    this.strict = true,
  });

  final String name;
  final Map<String, Object?> schema;
  final bool strict;
}

/// The mechanism that produced a structured completion.
enum StructuredOutputMode { jsonSchema, toolCall, jsonObject, textJson }

/// The provider-reported reason a structured completion stopped.
enum StructuredLlmFinishReason { stop, length, contentFilter, unknown }

/// Maps provider stop reasons without carrying any provider text.
extension StructuredLlmFinishReasonMapping on StructuredLlmFinishReason {
  static StructuredLlmFinishReason fromOpenAi(Object? value) {
    if (value is! String) {
      return StructuredLlmFinishReason.unknown;
    }
    switch (value) {
      case 'stop':
      case 'tool_calls':
      case 'function_call':
        return StructuredLlmFinishReason.stop;
      case 'length':
        return StructuredLlmFinishReason.length;
      case 'content_filter':
        return StructuredLlmFinishReason.contentFilter;
      default:
        return StructuredLlmFinishReason.unknown;
    }
  }

  static StructuredLlmFinishReason fromAnthropic(Object? value) {
    if (value is! String) {
      return StructuredLlmFinishReason.unknown;
    }
    switch (value) {
      case 'end_turn':
      case 'stop_sequence':
      case 'tool_use':
        return StructuredLlmFinishReason.stop;
      case 'max_tokens':
        return StructuredLlmFinishReason.length;
      case 'refusal':
        return StructuredLlmFinishReason.contentFilter;
      default:
        return StructuredLlmFinishReason.unknown;
    }
  }
}

/// Structured completion content plus the unmodified provider text.
///
/// [value] is null when [rawText] cannot be decoded as a JSON object. [rawText]
/// is retained for parsing and retry only; it must never enter diagnostics.
class StructuredLlmResult {
  const StructuredLlmResult({
    required this.value,
    required this.rawText,
    this.outputMode = StructuredOutputMode.textJson,
    this.finishReason = StructuredLlmFinishReason.unknown,
  });

  final Map<String, Object?>? value;
  final String rawText;
  final StructuredOutputMode outputMode;
  final StructuredLlmFinishReason finishReason;
}

/// The model request a structured completion is about to issue.
enum StructuredLlmCallKind {
  primary,
  toolCallFallback,
  jsonObjectFallback,
  jsonOnlyFallback,
}

/// Called immediately before a structured-completion request is sent.
typedef StructuredLlmCallObserver = void Function(StructuredLlmCallKind kind);

/// Remembers the structured-output mode that worked for each schema.
///
/// The cache is scoped to one generation task and contains only enum names,
/// never provider output. Unknown persisted values are discarded.
class StructuredOutputModeCache {
  final Map<String, StructuredOutputMode> _modes = {};
  final Map<String, Future<void>> _flights = {};

  StructuredOutputModeCache();

  StructuredOutputMode? modeFor(String schemaName) => _modes[schemaName];

  void remember(String schemaName, StructuredOutputMode mode) {
    _modes[schemaName] = mode;
  }

  /// Replaces the snapshot-scoped modes without changing cache identity.
  void replaceWith(Map<String, StructuredOutputMode> modes) {
    _modes
      ..clear()
      ..addAll(modes);
  }

  void clear() => _modes.clear();

  /// Serializes compatibility probing for one schema family.
  ///
  /// A second task-scoped caller waits for the first ladder to publish its
  /// supported mode instead of repeating the same rejected probe.
  Future<T> singleFlight<T>(String schemaName, Future<T> Function() run) async {
    final pending = _flights[schemaName];
    if (pending != null) {
      await pending;
      return run();
    }
    final completer = Completer<void>();
    final flight = completer.future;
    _flights[schemaName] = flight;
    try {
      return await run();
    } finally {
      if (identical(_flights[schemaName], flight)) {
        _flights.remove(schemaName);
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Map<String, Object?> toJson() => {
    for (final entry in _modes.entries) entry.key: entry.value.name,
  };

  factory StructuredOutputModeCache.fromJson(Map<String, Object?> json) {
    final cache = StructuredOutputModeCache();
    for (final entry in json.entries) {
      final value = entry.value;
      if (value is! String) {
        continue;
      }
      for (final mode in StructuredOutputMode.values) {
        if (mode.name == value) {
          cache.remember(entry.key, mode);
          break;
        }
      }
    }
    return cache;
  }
}

/// Vendor-neutral structured JSON entry point.
abstract interface class StructuredLlmClient {
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  });
}
