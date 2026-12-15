import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/structured_llm_models.dart';
import 'llm_http.dart';
import 'llm_json_object_parser.dart';
import 'llm_protocol_adapter.dart';
import 'llm_sse.dart';
import 'structured_llm_protocol_adapter.dart';

/// OpenAI-compatible Responses protocol adapter.
class OpenAiResponsesAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  OpenAiResponsesAdapter(this._dio);

  final Dio _dio;

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    final uri = LlmHttp.buildUri(profile);
    final headers = LlmHttp.buildHeaders(profile, apiKey);
    late final ResponseBody body;

    try {
      final response = await _dio.post<ResponseBody>(
        uri.toString(),
        data: _requestBody(profile, messages, stream: true),
        options: Options(
          responseType: ResponseType.stream,
          contentType: Headers.jsonContentType,
          headers: headers,
        ),
        cancelToken: cancelToken,
      );

      final responseBody = response.data;
      if (responseBody == null) {
        throw _invalidResponse();
      }
      body = responseBody;
    } on LlmException {
      rethrow;
    } on DioException catch (error) {
      throw LlmHttp.mapDioError(error);
    } catch (_) {
      throw _unexpectedFailure(cancelToken);
    }

    try {
      var sawText = false;
      await for (final event in const LlmSseDecoder().decode(
        body.stream.cast<List<int>>(),
      )) {
        final decoded = _decodeObject(event.data);
        final type = _eventType(decoded, event.event);

        if (type == 'response.failed' || type == 'error') {
          throw _streamFailure(decoded);
        }
        if (type == 'response.completed' || type == 'response.incomplete') {
          break;
        }
        if (type != 'response.output_text.delta' || decoded == null) {
          continue;
        }

        final delta = decoded['delta'];
        if (delta is! String || delta.isEmpty) {
          continue;
        }

        sawText = true;
        yield delta;
      }

      if (!sawText) {
        throw _invalidResponse();
      }
    } on LlmException {
      rethrow;
    } on DioException catch (error) {
      throw LlmHttp.mapDioError(error);
    } on SocketException catch (_) {
      throw _networkFailure();
    } on HttpException catch (_) {
      throw _networkFailure();
    } on TimeoutException catch (_) {
      throw _networkFailure();
    } on HandshakeException catch (_) {
      throw _networkFailure();
    } catch (_) {
      throw _unexpectedFailure(cancelToken);
    }
  }

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    final uri = LlmHttp.buildUri(profile);
    final headers = LlmHttp.buildHeaders(profile, apiKey);

    try {
      final response = await _dio.post<Object?>(
        uri.toString(),
        data: _requestBody(profile, messages, stream: false),
        options: Options(
          responseType: ResponseType.json,
          contentType: Headers.jsonContentType,
          headers: headers,
        ),
        cancelToken: cancelToken,
      );

      final decoded = _asObject(response.data);
      if (decoded == null) {
        throw _invalidResponse();
      }
      if (decoded['status'] == 'failed') {
        throw _statusFailure(decoded);
      }
      final content = _outputText(decoded);
      if (content == null || content.isEmpty) {
        throw _invalidResponse();
      }
      return content;
    } on LlmException {
      rethrow;
    } on DioException catch (error) {
      throw LlmHttp.mapDioError(error);
    } catch (_) {
      throw _unexpectedFailure(cancelToken);
    }
  }

  @override
  Future<StructuredLlmResult> completeStructured({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    required StructuredOutputMode mode,
    CancelToken? cancelToken,
  }) async {
    if (mode == StructuredOutputMode.textJson) {
      throw const LlmException(LlmFailureKind.configuration);
    }
    final uri = LlmHttp.buildUri(profile);
    final headers = LlmHttp.buildHeaders(profile, apiKey);

    try {
      final response = await _dio.post<Object?>(
        uri.toString(),
        data: {
          ..._requestBody(profile, messages, stream: false),
          ..._structuredRequestFields(schema, mode),
        },
        options: Options(
          responseType: ResponseType.json,
          contentType: Headers.jsonContentType,
          headers: headers,
        ),
        cancelToken: cancelToken,
      );

      final result = _structuredResult(response.data, mode);
      if (result == null) {
        throw _invalidResponse();
      }
      return result;
    } on LlmException {
      rethrow;
    } on DioException catch (error) {
      throw LlmHttp.mapDioError(error);
    } catch (_) {
      throw _unexpectedFailure(cancelToken);
    }
  }

  static Map<String, Object?> _structuredRequestFields(
    LlmJsonSchema schema,
    StructuredOutputMode mode,
  ) {
    switch (mode) {
      case StructuredOutputMode.jsonSchema:
        return {
          'text': {
            'format': {
              'type': 'json_schema',
              'name': schema.name,
              'strict': schema.strict,
              'schema': schema.schema,
            },
          },
        };
      case StructuredOutputMode.toolCall:
        return {
          'tools': [
            {
              'type': 'function',
              'name': schema.name,
              'description': 'Return the requested JSON object.',
              'parameters': schema.schema,
              'strict': schema.strict,
            },
          ],
          'tool_choice': {'type': 'function', 'name': schema.name},
        };
      case StructuredOutputMode.jsonObject:
        return {
          'text': {
            'format': {'type': 'json_object'},
          },
        };
      case StructuredOutputMode.textJson:
        throw const LlmException(LlmFailureKind.configuration);
    }
  }

  /// Parses one structured response. A provider `status: failed` payload
  /// throws its mapped failure; a missing `output` list returns null so the
  /// caller reports `invalidResponse`.
  static StructuredLlmResult? _structuredResult(
    Object? data,
    StructuredOutputMode requestedMode,
  ) {
    final decoded = _asObject(data);
    if (decoded == null) {
      return null;
    }
    if (decoded['status'] == 'failed') {
      throw _statusFailure(decoded);
    }
    final output = decoded['output'];
    if (output is! List) {
      return null;
    }
    final finishReason = _finishReason(decoded);

    if (requestedMode == StructuredOutputMode.toolCall) {
      for (final item in output) {
        if (item is Map && item['type'] == 'function_call') {
          final arguments = item['arguments'];
          if (arguments is String) {
            return StructuredLlmResult(
              value: const LlmJsonObjectParser().parse(arguments),
              rawText: arguments,
              outputMode: StructuredOutputMode.toolCall,
              finishReason: finishReason,
            );
          }
        }
      }
    }

    final content = _outputText(decoded);
    if (content == null) {
      return null;
    }
    final outputMode = switch (requestedMode) {
      StructuredOutputMode.jsonSchema => StructuredOutputMode.jsonSchema,
      StructuredOutputMode.jsonObject => StructuredOutputMode.jsonObject,
      _ => StructuredOutputMode.textJson,
    };
    return StructuredLlmResult(
      value: const LlmJsonObjectParser().parse(content),
      rawText: content,
      outputMode: outputMode,
      finishReason: finishReason,
    );
  }

  static StructuredLlmFinishReason _finishReason(Map<String, Object?> decoded) {
    final status = decoded['status'];
    if (status == 'completed') {
      return StructuredLlmFinishReason.stop;
    }
    if (status != 'incomplete') {
      return StructuredLlmFinishReason.unknown;
    }
    final details = decoded['incomplete_details'];
    final reason = details is Map ? details['reason'] : null;
    switch (reason) {
      case 'max_output_tokens':
        return StructuredLlmFinishReason.length;
      case 'content_filter':
        return StructuredLlmFinishReason.contentFilter;
      default:
        return StructuredLlmFinishReason.unknown;
    }
  }

  static Map<String, Object?> _requestBody(
    LlmProfile profile,
    List<LlmMessage> messages, {
    required bool stream,
  }) {
    final instructions = messages
        .where((message) => message.role == LlmRole.system)
        .map((message) => message.content.trim())
        .where((content) => content.isNotEmpty)
        .join('\n\n');
    final body = <String, Object?>{
      'model': profile.modelId,
      'input': [
        for (final message in messages)
          if (message.role != LlmRole.system)
            {'role': message.role.name, 'content': message.content},
      ],
      'stream': stream,
      'store': false,
    };
    if (instructions.isNotEmpty) {
      body['instructions'] = instructions;
    }
    return body;
  }

  static String? _eventType(Map<String, Object?>? decoded, String? eventName) {
    final type = decoded?['type'];
    if (type is String) {
      return type;
    }
    final trimmed = eventName?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static Map<String, Object?>? _decodeObject(String data) {
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) {
        return null;
      }
      return {for (final entry in decoded.entries) '${entry.key}': entry.value};
    } catch (_) {
      return null;
    }
  }

  static Map<String, Object?>? _asObject(Object? data) {
    Object? decoded = data;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        return null;
      }
    }
    if (decoded is! Map) {
      return null;
    }
    return {for (final entry in decoded.entries) '${entry.key}': entry.value};
  }

  static String? _outputText(Map<String, Object?> decoded) {
    final output = decoded['output'];
    if (output is! List) {
      return null;
    }
    final buffer = StringBuffer();
    var found = false;
    for (final item in output) {
      if (item is! Map || item['type'] != 'message') {
        continue;
      }
      final content = item['content'];
      if (content is! List) {
        continue;
      }
      for (final part in content) {
        if (part is Map &&
            part['type'] == 'output_text' &&
            part['text'] is String) {
          found = true;
          buffer.write(part['text'] as String);
        }
      }
    }
    return found ? buffer.toString() : null;
  }

  static LlmException _streamFailure(Map<String, Object?>? decoded) {
    final error = _errorMap(decoded);
    return LlmException(_failureKindForCode(error?['code']));
  }

  static LlmException _statusFailure(Map<String, Object?> decoded) {
    final error = _errorMap(decoded);
    return LlmException(_failureKindForCode(error?['code']));
  }

  static Map<Object?, Object?>? _errorMap(Map<String, Object?>? decoded) {
    if (decoded == null) {
      return null;
    }
    final direct = decoded['error'];
    if (direct is Map) {
      return direct;
    }
    final response = decoded['response'];
    if (response is Map) {
      final nested = response['error'];
      if (nested is Map) {
        return nested;
      }
    }
    // Some providers emit the documented error event as top-level fields:
    // {"type":"error","code":"rate_limit_exceeded","message":"..."}.
    if (decoded['code'] is String) {
      return decoded;
    }
    return null;
  }

  static LlmFailureKind _failureKindForCode(Object? code) {
    if (code is! String) {
      return LlmFailureKind.invalidResponse;
    }
    switch (code) {
      case 'invalid_api_key':
      case 'authentication_error':
        return LlmFailureKind.unauthorized;
      case 'rate_limit_exceeded':
        return LlmFailureKind.rateLimited;
      case 'server_error':
        return LlmFailureKind.server;
      case 'model_not_found':
        return LlmFailureKind.modelOrEndpointNotFound;
      default:
        return LlmFailureKind.invalidResponse;
    }
  }

  static LlmException _unexpectedFailure(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      return const LlmException(LlmFailureKind.cancelled);
    }
    return _invalidResponse();
  }

  static LlmException _networkFailure() =>
      const LlmException(LlmFailureKind.network);

  static LlmException _invalidResponse() =>
      const LlmException(LlmFailureKind.invalidResponse);
}
