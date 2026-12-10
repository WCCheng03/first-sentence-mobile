import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_engine_exception.dart';
import '../domain/fish_asr_model.dart';

const String fishAsrProviderLabel = 'Fish Audio 语音识别';

class FishAsrClient {
  FishAsrClient(this._dio, {required this.endpoint, required this.auth});

  final Dio _dio;
  final CloudEndpoint endpoint;
  final CloudAuthConfig auth;

  Future<String> transcribe({
    required String? apiKey,
    required Uint8List audio,
    required String mimeType,
    required FishAsrModel model,
    String? language,
    CancelToken? cancelToken,
  }) async {
    if (audio.isEmpty) {
      throw _invalidResponse('录音内容为空，请重新录音');
    }

    final Map<String, String> headers;
    try {
      headers = <String, String>{
        ...auth.buildHeaders(apiKey),
        'model': model.wire,
      };
    } on FormatException {
      throw _configuration();
    }

    final normalizedMime = _normalizeMimeType(mimeType);
    final normalizedLanguage = language?.trim();
    final fields = <String, String>{
      'ignore_timestamps': 'true',
      'diarize': 'false',
      'tag_audio_events': 'false',
      if (normalizedLanguage != null &&
          normalizedLanguage.isNotEmpty &&
          normalizedLanguage.toLowerCase() != 'auto')
        'language': normalizedLanguage,
      if (model == FishAsrModel.transcribe2Pro) ...<String, String>{
        'verbatim': 'false',
        'text_format': 'written',
      },
    };
    final form = FormData.fromMap(<String, Object>{
      ...fields,
      'audio': MultipartFile.fromBytes(
        audio,
        filename: _fileNameFor(normalizedMime),
        contentType: DioMediaType.parse(normalizedMime),
      ),
    });

    try {
      final response = await _dio.post<Object?>(
        endpoint.uri.toString(),
        data: form,
        options: Options(
          responseType: ResponseType.json,
          validateStatus: (_) => true,
          followRedirects: false,
          receiveTimeout: const Duration(minutes: 3),
          headers: headers,
        ),
        cancelToken: cancelToken,
      );
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        throw CloudEngineException(
          modality: AiModality.asr,
          providerLabel: fishAsrProviderLabel,
          kind: CloudFailureKind.network,
          statusCode: status,
        );
      }
      if (status < 200 || status >= 300) {
        throw _failureForResponse(status, response.data);
      }

      final text = _decodeText(response.data);
      final normalized = normalizeFishTranscript(text);
      if (normalized.isEmpty) {
        throw _invalidResponse('没有识别到语音，请重新录音');
      }
      return normalized;
    } on CloudEngineException {
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        throw const CloudEngineException(
          modality: AiModality.asr,
          providerLabel: fishAsrProviderLabel,
          kind: CloudFailureKind.cancelled,
        );
      }
      final status = error.response?.statusCode;
      if (status != null) {
        throw _failureForResponse(status, error.response?.data);
      }
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: fishAsrProviderLabel,
        kind: CloudFailureKind.network,
      );
    } catch (_) {
      throw _invalidResponse();
    }
  }

  static String _decodeText(Object? body) {
    Object? decoded = body;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } on FormatException {
        throw _invalidResponse();
      }
    }
    if (decoded is! Map) {
      throw _invalidResponse();
    }
    final text = decoded['text'];
    if (text is String) {
      return text;
    }
    throw _invalidResponse();
  }

  static CloudEngineException _failureForResponse(int status, Object? body) {
    if (status == 401 || status == 403) {
      return CloudEngineException(
        modality: AiModality.asr,
        providerLabel: fishAsrProviderLabel,
        kind: CloudFailureKind.unauthorized,
        statusCode: status,
      );
    }
    if (status == 402) {
      return CloudEngineException(
        modality: AiModality.asr,
        providerLabel: fishAsrProviderLabel,
        kind: CloudFailureKind.configuration,
        statusCode: status,
        safeMessage: 'Fish Audio 余额不足，请充值或切换服务',
      );
    }
    if (status == 429) {
      return CloudEngineException(
        modality: AiModality.asr,
        providerLabel: fishAsrProviderLabel,
        kind: CloudFailureKind.rateLimited,
        statusCode: status,
      );
    }
    if (status >= 500 && status < 600) {
      return CloudEngineException(
        modality: AiModality.asr,
        providerLabel: fishAsrProviderLabel,
        kind: CloudFailureKind.server,
        statusCode: status,
        safeMessage: 'Fish Audio 暂时不可用，请稍后重试',
      );
    }

    final code = _errorCode(body);
    if (status == 413) {
      return _invalidResponse('录音文件过大，请缩短后重试', status);
    }
    if (code == 'audio_too_short' || code == 'invalid_audio') {
      return _invalidResponse('录音无法识别或内容过短，请重新录音', status);
    }
    if (code == 'audio_too_long') {
      return _invalidResponse('录音过长，请缩短后重试', status);
    }
    if (status == 415 ||
        code == 'invalid_parameter' ||
        code == 'invalid_request') {
      return CloudEngineException(
        modality: AiModality.asr,
        providerLabel: fishAsrProviderLabel,
        kind: CloudFailureKind.configuration,
        statusCode: status,
      );
    }
    return CloudEngineException(
      modality: AiModality.asr,
      providerLabel: fishAsrProviderLabel,
      kind: CloudFailureKind.invalidResponse,
      statusCode: status,
    );
  }

  static String? _errorCode(Object? body) {
    Object? decoded = body;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } on FormatException {
        return null;
      }
    }
    if (decoded is! Map) {
      return null;
    }
    final code = decoded['code'];
    return code is String && code.trim().isNotEmpty ? code.trim() : null;
  }

  static String _normalizeMimeType(String mimeType) {
    final normalized = mimeType.trim().toLowerCase();
    return switch (normalized) {
      'audio/wav' || 'audio/x-wav' => 'audio/wav',
      'audio/mpeg' || 'audio/mp3' => 'audio/mpeg',
      'audio/mp4' || 'audio/aac' || 'audio/x-m4a' => 'audio/mp4',
      'audio/flac' => 'audio/flac',
      'audio/ogg' => 'audio/ogg',
      'audio/webm' => 'audio/webm',
      'video/quicktime' => 'video/quicktime',
      _ => 'audio/wav',
    };
  }

  static String _fileNameFor(String mimeType) {
    return switch (mimeType) {
      'audio/mpeg' => 'recording.mp3',
      'audio/mp4' => 'recording.m4a',
      'audio/flac' => 'recording.flac',
      'audio/ogg' => 'recording.ogg',
      'audio/webm' => 'recording.webm',
      'video/quicktime' => 'recording.mov',
      _ => 'recording.wav',
    };
  }

  static CloudEngineException _configuration() => const CloudEngineException(
    modality: AiModality.asr,
    providerLabel: fishAsrProviderLabel,
    kind: CloudFailureKind.configuration,
  );

  static CloudEngineException _invalidResponse([
    String? safeMessage,
    int? statusCode,
  ]) {
    return CloudEngineException(
      modality: AiModality.asr,
      providerLabel: fishAsrProviderLabel,
      kind: CloudFailureKind.invalidResponse,
      safeMessage: safeMessage,
      statusCode: statusCode,
    );
  }
}

String normalizeFishTranscript(String raw) {
  return raw
      .replaceAll(RegExp(r'<\|speaker:\d+\|>'), ' ')
      .replaceAll(RegExp(r'\[[^\[\]\r\n]{1,40}\]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
