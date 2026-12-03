import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';

class FishTtsClient {
  FishTtsClient(this._dio);

  static const String baseUrl = 'https://api.fish.audio';

  final Dio _dio;

  Future<Uint8List> synthesize({
    required String apiKey,
    required FishTtsModel model,
    required String referenceId,
    required String text,
    CancelToken? cancelToken,
  }) async {
    if (apiKey.trim().isEmpty) {
      throw const TtsException(TtsFailureKind.notConfigured);
    }
    if (text.trim().isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidRequest,
        message: '待朗读文本不能为空',
      );
    }
    final normalizedReferenceId = referenceId.trim();
    if (normalizedReferenceId.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidRequest,
        message: 'Fish Audio reference_id 不能为空',
      );
    }

    try {
      final response = await _dio.post<Object?>(
        '$baseUrl/v1/tts',
        data: {
          'text': text,
          'reference_id': normalizedReferenceId,
          'format': 'mp3',
          'sample_rate': 44100,
          'mp3_bitrate': 128,
          'latency': 'balanced',
          'normalize': true,
        },
        options: Options(
          responseType: ResponseType.bytes,
          contentType: Headers.jsonContentType,
          validateStatus: (_) => true,
          followRedirects: false,
          headers: {'Authorization': 'Bearer $apiKey', 'model': model.wireId},
        ),
        cancelToken: cancelToken,
      );

      final statusCode = response.statusCode ?? 0;
      if (statusCode < 200 || statusCode >= 300) {
        throw _failureForStatus(statusCode);
      }
      return _audioBytes(response.data);
    } on TtsException {
      rethrow;
    } on DioException catch (error) {
      throw _failureForDio(error);
    } catch (_) {
      throw _invalidResponse();
    }
  }

  static Uint8List _audioBytes(Object? responseBody) {
    final Uint8List bytes;
    if (responseBody is Uint8List) {
      bytes = responseBody;
    } else if (responseBody is List<int>) {
      bytes = Uint8List.fromList(responseBody);
    } else {
      throw _invalidResponse();
    }

    if (bytes.isEmpty || !_looksLikeMp3(bytes)) {
      throw _invalidResponse();
    }
    return bytes;
  }

  static bool _looksLikeMp3(Uint8List bytes) {
    if (_hasMpegAudioFrameAt(bytes, 0)) {
      return true;
    }
    if (bytes.length < 10 ||
        bytes[0] != 0x49 ||
        bytes[1] != 0x44 ||
        bytes[2] != 0x33) {
      return false;
    }

    final tagSize =
        (bytes[6] << 21) | (bytes[7] << 14) | (bytes[8] << 7) | bytes[9];
    final hasFooter = (bytes[5] & 0x10) != 0;
    final frameOffset = 10 + tagSize + (hasFooter ? 10 : 0);
    return _hasMpegAudioFrameAt(bytes, frameOffset);
  }

  static bool _hasMpegAudioFrameAt(Uint8List bytes, int offset) {
    if (offset < 0 || offset + 4 > bytes.length) {
      return false;
    }
    if (bytes[offset] != 0xff || (bytes[offset + 1] & 0xe0) != 0xe0) {
      return false;
    }

    final version = (bytes[offset + 1] >> 3) & 0x03;
    final layer = (bytes[offset + 1] >> 1) & 0x03;
    final bitrateIndex = (bytes[offset + 2] >> 4) & 0x0f;
    final sampleRateIndex = (bytes[offset + 2] >> 2) & 0x03;
    return version != 0x01 &&
        layer != 0x00 &&
        bitrateIndex != 0x00 &&
        bitrateIndex != 0x0f &&
        sampleRateIndex != 0x03;
  }

  static TtsException _failureForStatus(int statusCode) {
    if (statusCode == 400 || statusCode == 422) {
      return TtsException(
        TtsFailureKind.invalidRequest,
        statusCode: statusCode,
        message: 'Fish Audio 模型或 voice 配置不可用，请检查模型和 reference_id',
      );
    }
    if (statusCode == 401 || statusCode == 403) {
      return TtsException(
        TtsFailureKind.unauthorized,
        statusCode: statusCode,
        message: 'Fish Audio API Key 无效或无权限',
      );
    }
    if (statusCode == 402) {
      return TtsException(
        TtsFailureKind.paymentRequired,
        statusCode: statusCode,
        message: 'Fish Audio 余额不足或当前模型无可用额度',
      );
    }
    if (statusCode == 429) {
      return TtsException(
        TtsFailureKind.rateLimited,
        statusCode: statusCode,
        message: 'Fish Audio 请求过于频繁，请稍后重试',
      );
    }
    if (statusCode >= 500 && statusCode < 600) {
      return TtsException(
        TtsFailureKind.server,
        statusCode: statusCode,
        message: 'Fish Audio 服务暂时不可用，请稍后重试',
      );
    }
    return TtsException(
      TtsFailureKind.invalidResponse,
      statusCode: statusCode,
      message: 'Fish Audio 返回了无法识别的音频响应',
    );
  }

  static TtsException _failureForDio(DioException error) {
    switch (error.type) {
      case DioExceptionType.cancel:
        return const TtsException(TtsFailureKind.cancelled, message: '请求已取消');
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        if (statusCode != null) {
          return _failureForStatus(statusCode);
        }
        return _invalidResponse();
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.badCertificate:
      case DioExceptionType.unknown:
      case DioExceptionType.transformTimeout:
        return const TtsException(
          TtsFailureKind.network,
          message: '网络连接失败，请检查网络',
        );
    }
  }

  static TtsException _invalidResponse() => const TtsException(
    TtsFailureKind.invalidResponse,
    message: 'Fish Audio 返回了无法识别的音频响应',
  );
}
