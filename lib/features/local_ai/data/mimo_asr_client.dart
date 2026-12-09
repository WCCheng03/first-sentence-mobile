import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../domain/mimo_exception.dart';
import 'mimo_service_config.dart';

const int mimoAsrMaxEncodedAudioBytes = 10 * 1024 * 1024;

abstract interface class SpeechTranscriber {
  Future<String> transcribe({
    required String apiKey,
    required Uint8List audio,
    required String mimeType,
    String language = 'auto',
    CancelToken? cancelToken,
  });
}

class MimoAsrRequestBuilder {
  MimoAsrRequestBuilder({this.model = MimoAsrClient.model});

  final String model;
  Map<String, dynamic> build({
    required Uint8List audio,
    required String mimeType,
    required String language,
  }) {
    if (audio.isEmpty) {
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: '录音内容为空，请重试',
      );
    }

    final normalizedMime = _normalizeMimeType(mimeType);
    final encoded = base64Encode(audio);
    if (encoded.length > mimoAsrMaxEncodedAudioBytes) {
      throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: '录音文件过大，请缩短后重试',
      );
    }

    return {
      'model': model,
      'messages': [
        {
          'role': 'user',
          'content': [
            {
              'type': 'input_audio',
              'input_audio': {'data': 'data:$normalizedMime;base64,$encoded'},
            },
          ],
        },
      ],
      'asr_options': {'language': normalizeLanguage(language)},
    };
  }

  static String normalizeLanguage(String language) {
    final code = language.trim().toLowerCase();
    if (code == 'zh' || code.startsWith('zh-')) {
      return 'zh';
    }
    if (code == 'en' || code.startsWith('en-')) {
      return 'en';
    }
    return 'auto';
  }

  static String _normalizeMimeType(String mimeType) {
    final normalized = mimeType.trim().toLowerCase();
    return switch (normalized) {
      'audio/wav' || 'audio/x-wav' => 'audio/wav',
      'audio/mpeg' || 'audio/mp3' => 'audio/mpeg',
      _ => throw const MimoException(
        MimoFailureKind.invalidResponse,
        message: '仅支持 WAV 或 MP3 录音',
      ),
    };
  }
}

class MimoAsrClient implements SpeechTranscriber {
  MimoAsrClient(
    this._dio, {
    MimoAsrRequestBuilder? requestBuilder,
    Uri? endpoint,
    String? modelId,
    Map<String, String> Function(String apiKey)? headers,
  }) : _requestBuilder =
           requestBuilder ?? MimoAsrRequestBuilder(model: modelId ?? model),
       _endpoint = endpoint ?? Uri.parse('$baseUrl/chat/completions'),
       _headers = headers ?? ((apiKey) => {'Authorization': 'Bearer $apiKey'});
  static const String baseUrl = mimoServiceBaseUrl;
  static const String model = 'mimo-v2.5-asr';

  final Dio _dio;
  final MimoAsrRequestBuilder _requestBuilder;
  final Uri _endpoint;
  final Map<String, String> Function(String apiKey) _headers;

  @override
  Future<String> transcribe({
    required String apiKey,
    required Uint8List audio,
    required String mimeType,
    String language = 'auto',
    CancelToken? cancelToken,
  }) async {
    try {
      final body = _requestBuilder.build(
        audio: audio,
        mimeType: mimeType,
        language: language,
      );
      final response = await _dio.post<Object?>(
        _endpoint.toString(),
        data: body,
        options: Options(
          responseType: ResponseType.json,
          contentType: Headers.jsonContentType,
          validateStatus: (_) => true,
          followRedirects: false,
          headers: _headers(apiKey),
        ),
        cancelToken: cancelToken,
      );

      final statusCode = response.statusCode ?? 0;
      if (statusCode < 200 || statusCode >= 300) {
        throw _failureForStatus(statusCode);
      }
      final text = _decodeText(response.data).trim();
      if (text.isEmpty) {
        throw const MimoException(
          MimoFailureKind.invalidResponse,
          message: '没有识别到语音，请重试',
        );
      }
      return text;
    } on MimoException {
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw const MimoException(
          MimoFailureKind.network,
          message: '语音识别请求已取消',
        );
      }
      throw _failureForDio(error);
    } catch (_) {
      throw _invalidResponse();
    }
  }

  static String _decodeText(Object? responseBody) {
    if (responseBody is! Map) {
      throw _invalidResponse();
    }
    final choices = responseBody['choices'];
    if (choices is! List || choices.isEmpty) {
      throw _invalidResponse();
    }
    final choice = choices.first;
    if (choice is! Map) {
      throw _invalidResponse();
    }
    final message = choice['message'];
    if (message is! Map) {
      throw _invalidResponse();
    }
    final content = message['content'];
    if (content is String) {
      return content;
    }
    if (content is Map) {
      final text = content['text'];
      if (text is String) {
        return text;
      }
    }
    if (content is List) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is String) {
          buffer.write(part);
        } else if (part is Map) {
          final text = part['text'];
          if (text is String) {
            buffer.write(text);
          }
        }
      }
      if (buffer.isNotEmpty) {
        return buffer.toString();
      }
    }
    throw _invalidResponse();
  }

  static MimoException _failureForStatus(int statusCode) {
    if (statusCode == 401 || statusCode == 403) {
      return MimoException(
        MimoFailureKind.unauthorized,
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return MimoException(MimoFailureKind.rateLimited, statusCode: statusCode);
    }
    if (statusCode >= 500 && statusCode < 600) {
      return MimoException(MimoFailureKind.server, statusCode: statusCode);
    }
    return MimoException(
      MimoFailureKind.invalidResponse,
      statusCode: statusCode,
    );
  }

  static MimoException _failureForDio(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.unknown:
        return const MimoException(MimoFailureKind.network);
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        if (statusCode != null) {
          return _failureForStatus(statusCode);
        }
        return _invalidResponse();
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
      case DioExceptionType.transformTimeout:
        return _invalidResponse();
    }
  }

  static MimoException _invalidResponse() =>
      const MimoException(MimoFailureKind.invalidResponse);
}
