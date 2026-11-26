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

/// Anthropic-compatible Messages protocol adapter.
class AnthropicMessagesAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  AnthropicMessagesAdapter(this._dio);

  static const String syntheticUserContent =
      'Begin the response as instructed above.';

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
        final eventName = event.event?.trim();
        final payload = _decodeObject(event.data);
        final payloadType = payload?['type'];

        if (eventName == 'message_stop' || payloadType == 'message_stop') {
          break;
        }
        if (eventName == 'error' || payloadType == 'error') {
          throw _sseFailure(payload);
        }

        final isContentDelta =
            payloadType == 'content_block_delta' ||
            (payloadType == null && eventName == 'content_block_delta');
        if (!isContentDelta || payload == null) {
          continue;
        }

        final delta = payload['delta'];
        if (delta is! Map || delta['type'] != 'text_delta') {
          continue;
        }
        final text = delta['text'];
        if (text is! String || text.isEmpty) {
          continue;
        }

        sawText = true;
        yield text;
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

      final content = _completeContent(response.data);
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
    StructuredOutputMode mode = StructuredOutputMode.toolCall,
    CancelToken? cancelToken,
  }) async {
    if (mode != StructuredOutputMode.toolCall) {
      throw const LlmException(LlmFailureKind.configuration);
    }
    final uri = LlmHttp.buildUri(profile);
    final headers = LlmHttp.buildHeaders(profile, apiKey);

    try {
      final response = await _dio.post<Object?>(
        uri.toString(),
        data: _structuredRequestBody(profile, messages, schema),
        options: Options(
          responseType: ResponseType.json,
          contentType: Headers.jsonContentType,
          headers: headers,
        ),
        cancelToken: cancelToken,
      );

      return _structuredResult(response.data);
    } on LlmException {
      rethrow;
    } on DioException catch (error) {
      throw LlmHttp.mapDioError(error);
    } catch (_) {
      throw _unexpectedFailure(cancelToken);
    }
  }

  static Map<String, Object?> _requestBody(
    LlmProfile profile,
    List<LlmMessage> messages, {
    required bool stream,
  }) {
    final system = _systemPrompt(messages);
    final visible = _mergeAdjacentVisible(_visibleMessages(messages));
    final shaped = _ensureUserFirst(visible);
    final body = <String, Object?>{
      'model': profile.modelId,
      'max_tokens': profile.maxOutputTokens,
      'messages': [
        for (final message in shaped)
          {'role': message.role.name, 'content': message.content},
      ],
      'stream': stream,
    };
    if (system.isNotEmpty) {
      body['system'] = system;
    }
    return body;
  }

  static Map<String, Object?> _structuredRequestBody(
    LlmProfile profile,
    List<LlmMessage> messages,
    LlmJsonSchema schema,
  ) {
    final body = _requestBody(profile, messages, stream: false);
    body['tools'] = <Object?>[
      {
        'name': schema.name,
        'description': 'Return the requested JSON object.',
        'input_schema': schema.schema,
      },
    ];
    body['tool_choice'] = {'type': 'tool', 'name': schema.name};
    return body;
  }

  static String _systemPrompt(List<LlmMessage> messages) {
    return messages
        .where((message) => message.role == LlmRole.system)
        .map((message) => message.content.trim())
        .where((content) => content.isNotEmpty)
        .join('\n\n');
  }

  static List<LlmMessage> _visibleMessages(List<LlmMessage> messages) => [
    for (final message in messages)
      if (message.role != LlmRole.system) message,
  ];

  static List<LlmMessage> _mergeAdjacentVisible(List<LlmMessage> messages) {
    final merged = <LlmMessage>[];
    for (final message in messages) {
      if (merged.isNotEmpty && merged.last.role == message.role) {
        final previous = merged.removeLast();
        merged.add(
          LlmMessage(message.role, '${previous.content}\n\n${message.content}'),
        );
      } else {
        merged.add(message);
      }
    }
    return merged;
  }

  static List<LlmMessage> _ensureUserFirst(List<LlmMessage> messages) {
    final needsSyntheticUser =
        messages.isEmpty ||
        messages.first.role == LlmRole.assistant ||
        messages.every((message) => message.role != LlmRole.user);
    if (!needsSyntheticUser) {
      return messages;
    }
    return [const LlmMessage(LlmRole.user, syntheticUserContent), ...messages];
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

  static String? _completeContent(Object? data) {
    try {
      Object? decoded = data;
      if (decoded is String) {
        decoded = jsonDecode(decoded);
      }
      if (decoded is! Map) {
        return null;
      }
      final content = decoded['content'];
      if (content is! List) {
        return null;
      }
      final text = StringBuffer();
      for (final block in content) {
        if (block is Map &&
            block['type'] == 'text' &&
            block['text'] is String) {
          text.write(block['text']);
        }
      }
      return text.toString();
    } catch (_) {
      return null;
    }
  }

  static StructuredLlmResult _structuredResult(Object? data) {
    Object? decoded = data;
    if (decoded is String) {
      decoded = jsonDecode(decoded);
    }
    if (decoded is! Map) {
      throw _invalidResponse();
    }
    final finishReason = StructuredLlmFinishReasonMapping.fromAnthropic(
      decoded['stop_reason'],
    );

    final content = decoded['content'];
    if (content is! List) {
      throw _invalidResponse();
    }

    for (final block in content) {
      if (block is Map && block['type'] == 'tool_use') {
        final input = block['input'];
        if (input is Map) {
          final value = <String, Object?>{};
          for (final entry in input.entries) {
            final key = entry.key;
            if (key is! String) {
              break;
            }
            value[key] = entry.value;
          }
          if (value.length == input.length) {
            return StructuredLlmResult(
              value: value,
              rawText: jsonEncode(value),
              outputMode: StructuredOutputMode.toolCall,
              finishReason: finishReason,
            );
          }
        }
      }
    }

    final buffer = StringBuffer();
    for (final block in content) {
      if (block is Map && block['type'] == 'text' && block['text'] is String) {
        buffer.write(block['text']);
      }
    }
    final rawText = buffer.toString();
    return StructuredLlmResult(
      value: const LlmJsonObjectParser().parse(rawText),
      rawText: rawText,
      outputMode: StructuredOutputMode.textJson,
      finishReason: finishReason,
    );
  }

  /// Maps an Anthropic SSE `error` event to a typed failure. Only the event
  /// type is read: the provider's own message text is never surfaced, and the
  /// user-facing copy comes from [llmSafeMessageForKind].
  static LlmException _sseFailure(Map<String, Object?>? payload) {
    final error = payload?['error'];
    final errorType = error is Map ? error['type'] : payload?['type'];
    switch (errorType) {
      case 'authentication_error':
      case 'permission_error':
        return const LlmException(LlmFailureKind.unauthorized);
      case 'not_found_error':
        return const LlmException(LlmFailureKind.modelOrEndpointNotFound);
      case 'rate_limit_error':
        return const LlmException(LlmFailureKind.rateLimited);
      case 'api_error':
      case 'overloaded_error':
        return const LlmException(LlmFailureKind.server);
      case 'invalid_request_error':
      case 'request_too_large':
        return _invalidResponse();
      default:
        return _invalidResponse();
    }
  }

  static LlmException _unexpectedFailure(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      return const LlmException(LlmFailureKind.cancelled);
    }
    return _invalidResponse();
  }

  /// Adapter-generated transport failures. Their copy comes from
  /// [llmSafeMessageForKind] through [LlmException.safeMessage], so a socket,
  /// HTTP or timeout error is reported as a network failure and an empty or
  /// malformed reply as a parsing failure instead of one generic sentence.
  static LlmException _networkFailure() =>
      const LlmException(LlmFailureKind.network);

  static LlmException _invalidResponse() =>
      const LlmException(LlmFailureKind.invalidResponse);
}
