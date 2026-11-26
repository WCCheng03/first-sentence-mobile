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

/// OpenAI-compatible Chat Completions protocol adapter.
class OpenAiChatCompletionsAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  OpenAiChatCompletionsAdapter(this._dio);

  static const String _doneFrame = '[DONE]';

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
        if (event.data.trim() == _doneFrame) {
          break;
        }

        final content = _streamContent(event.data);
        if (content == null || content.isEmpty) {
          continue;
        }

        sawText = true;
        yield content;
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
    StructuredOutputMode mode = StructuredOutputMode.jsonSchema,
    CancelToken? cancelToken,
  }) async {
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

  static Map<String, Object?> _requestBody(
    LlmProfile profile,
    List<LlmMessage> messages, {
    required bool stream,
  }) {
    return {
      'model': profile.modelId,
      'messages': [
        for (final message in messages)
          {'role': message.role.name, 'content': message.content},
      ],
      'stream': stream,
    };
  }

  static Map<String, Object?> _structuredRequestFields(
    LlmJsonSchema schema,
    StructuredOutputMode mode,
  ) {
    switch (mode) {
      case StructuredOutputMode.jsonSchema:
        return {
          'response_format': {
            'type': 'json_schema',
            'json_schema': {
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
              'function': {
                'name': schema.name,
                'description': 'Return the requested JSON object.',
                'parameters': schema.schema,
                'strict': schema.strict,
              },
            },
          ],
          'tool_choice': {
            'type': 'function',
            'function': {'name': schema.name},
          },
        };
      case StructuredOutputMode.jsonObject:
        return {
          'response_format': {'type': 'json_object'},
        };
      case StructuredOutputMode.textJson:
        throw const LlmException(LlmFailureKind.configuration);
    }
  }

  static StructuredLlmResult? _structuredResult(
    Object? data,
    StructuredOutputMode requestedMode,
  ) {
    try {
      Object? decoded = data;
      if (decoded is String) {
        decoded = jsonDecode(decoded);
      }
      if (decoded is! Map) {
        return null;
      }
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) {
        return null;
      }
      final choice = choices.first;
      if (choice is! Map) {
        return null;
      }
      final finishReason = StructuredLlmFinishReasonMapping.fromOpenAi(
        choice['finish_reason'],
      );
      final message = choice['message'];
      if (message is! Map) {
        return null;
      }

      if (requestedMode == StructuredOutputMode.toolCall) {
        final toolCalls = message['tool_calls'];
        if (toolCalls is List && toolCalls.isNotEmpty) {
          final toolCall = toolCalls.first;
          if (toolCall is Map) {
            final function = toolCall['function'];
            if (function is Map) {
              final arguments = function['arguments'];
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
      }

      final content = message['content'];
      if (content is! String) {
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
    } catch (_) {
      return null;
    }
  }

  static String? _streamContent(String data) {
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map) {
        return null;
      }
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) {
        return null;
      }
      final choice = choices.first;
      if (choice is! Map) {
        return null;
      }
      final delta = choice['delta'];
      if (delta is! Map) {
        return null;
      }
      final content = delta['content'];
      return content is String ? content : null;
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
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) {
        return null;
      }
      final choice = choices.first;
      if (choice is! Map) {
        return null;
      }
      final message = choice['message'];
      if (message is! Map) {
        return null;
      }
      final content = message['content'];
      return content is String ? content : null;
    } catch (_) {
      return null;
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
