import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_engine_exception.dart';

/// OpenAI-compatible multipart audio transcription.
class OpenAiTranscriptionClient {
  OpenAiTranscriptionClient(
    this._dio, {
    required this.endpoint,
    required this.model,
    required this.auth,
  });

  final Dio _dio;
  final CloudEndpoint endpoint;
  final String model;
  final CloudAuthConfig auth;

  Future<String> transcribe({
    required String? apiKey,
    required Uint8List audio,
    required String mimeType,
    String language = 'auto',
    CancelToken? cancelToken,
  }) async {
    if (audio.isEmpty) {
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: '音频转写',
        kind: CloudFailureKind.invalidResponse,
        safeMessage: '录音内容为空，请重新录音',
      );
    }
    if (model.trim().isEmpty) {
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: '音频转写',
        kind: CloudFailureKind.configuration,
      );
    }

    final Map<String, String> headers;
    try {
      headers = auth.buildHeaders(apiKey);
    } on FormatException {
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: '音频转写',
        kind: CloudFailureKind.configuration,
      );
    }

    final normalizedMime = mimeType.trim().toLowerCase();
    final normalizedLanguage = language.trim();
    final fields = <String, String>{'model': model.trim()};
    if (normalizedLanguage.isNotEmpty && normalizedLanguage != 'auto') {
      fields['language'] = normalizedLanguage;
    }
    final form = FormData.fromMap({
      ...fields,
      'file': MultipartFile.fromBytes(
        audio,
        filename: normalizedMime.contains('mp3')
            ? 'recording.mp3'
            : 'recording.wav',
        contentType: DioMediaType.parse(
          normalizedMime == 'audio/x-wav' ? 'audio/wav' : normalizedMime,
        ),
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
          headers: headers,
        ),
        cancelToken: cancelToken,
      );
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        throw CloudEngineException(
          modality: AiModality.asr,
          providerLabel: '音频转写',
          kind: CloudFailureKind.network,
          statusCode: status,
        );
      }
      if (status < 200 || status >= 300) {
        throw _failureForStatus(status);
      }
      final text = _decodeText(response.data).trim();
      if (text.isEmpty) {
        throw const CloudEngineException(
          modality: AiModality.asr,
          providerLabel: '音频转写',
          kind: CloudFailureKind.invalidResponse,
          safeMessage: '没有识别到语音，请重新录音',
        );
      }
      return text;
    } on CloudEngineException {
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        throw const CloudEngineException(
          modality: AiModality.asr,
          providerLabel: '音频转写',
          kind: CloudFailureKind.cancelled,
        );
      }
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: '音频转写',
        kind: CloudFailureKind.network,
      );
    } catch (_) {
      throw const CloudEngineException(
        modality: AiModality.asr,
        providerLabel: '音频转写',
        kind: CloudFailureKind.invalidResponse,
      );
    }
  }

  static String _decodeText(Object? body) {
    Object? decoded = body;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        return '';
      }
    }
    if (decoded is! Map) {
      return '';
    }
    final text = decoded['text'];
    return text is String ? text : '';
  }

  static CloudEngineException _failureForStatus(int status) {
    final kind = switch (status) {
      401 || 403 => CloudFailureKind.unauthorized,
      429 => CloudFailureKind.rateLimited,
      >= 500 && < 600 => CloudFailureKind.server,
      _ => CloudFailureKind.invalidResponse,
    };
    return CloudEngineException(
      modality: AiModality.asr,
      providerLabel: '音频转写',
      kind: kind,
      statusCode: status,
    );
  }
}
