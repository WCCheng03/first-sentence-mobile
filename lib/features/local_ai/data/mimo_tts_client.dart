import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../domain/local_ai_models.dart';
import '../domain/mimo_exception.dart';
import '../domain/tts_exception.dart';

class MimoTtsRequestBuilder {
  static const int maxCloneBase64Length = 10 * 1024 * 1024;

  Map<String, dynamic> build({
    required VoiceSnapshot voice,
    required String directorPrompt,
    required String text,
    String? cloneSampleBase64,
  }) {
    if (text.trim().isEmpty) {
      throw _invalid('待朗读文本不能为空');
    }

    final messages = <Map<String, String>>[];
    final audio = <String, Object>{'format': 'mp3'};
    final director = directorPrompt.trim();
    final String model;

    switch (voice.sourceKind) {
      case VoiceSourceKind.presetCopy:
        final presetVoiceId = voice.presetVoiceId?.trim();
        if (presetVoiceId == null || presetVoiceId.isEmpty) {
          throw _invalid('预设音色标识无效');
        }
        model = 'mimo-v2.5-tts';
        _addDirectedStyleMessage(
          messages,
          directorPrompt: director,
          style: voice.style,
        );
        audio['voice'] = presetVoiceId;
      case VoiceSourceKind.design:
        final designPrompt = voice.designPrompt?.trim();
        if (designPrompt == null || designPrompt.isEmpty) {
          throw _invalid('文字设计音色描述无效');
        }
        model = 'mimo-v2.5-tts-voicedesign';
        // The design model may otherwise polish the assistant text. The app
        // has already produced the exact line the user saw, so TTS must read
        // that text without rewriting it.
        audio['optimize_text_preview'] = false;
        final content = StringBuffer('【音色】$designPrompt');
        if (director.isNotEmpty) {
          content
            ..write('\n【角色与表演】\n')
            ..write(director);
        }
        content.write('\n朗读要求：${voice.style.instruction}');
        messages.add({'role': 'user', 'content': content.toString()});
      case VoiceSourceKind.clone:
        final sample = cloneSampleBase64?.trim();
        if (sample == null || sample.isEmpty) {
          throw _invalid('音色克隆样本无效');
        }
        if (sample.length > maxCloneBase64Length) {
          throw _invalid('音色克隆样本无效');
        }
        model = 'mimo-v2.5-tts-voiceclone';
        _addDirectedStyleMessage(
          messages,
          directorPrompt: director,
          style: voice.style,
        );
        audio['voice'] = 'data:${_cloneMimeType(sample)};base64,$sample';
    }

    messages.add({'role': 'assistant', 'content': text});
    return {'model': model, 'messages': messages, 'audio': audio};
  }

  void _addDirectedStyleMessage(
    List<Map<String, String>> messages, {
    required String directorPrompt,
    required VoiceStyle style,
  }) {
    final parts = <String>[
      if (directorPrompt.isNotEmpty) directorPrompt,
      if (style.hasCustomization) style.instruction,
    ];
    if (parts.isEmpty) {
      return;
    }
    messages.add({'role': 'user', 'content': parts.join('\n')});
  }

  static String _cloneMimeType(String sample) {
    try {
      final available = sample.length < 32 ? sample.length : 32;
      final prefixLength = available - available % 4;
      if (prefixLength > 0) {
        final bytes = base64Decode(sample.substring(0, prefixLength));
        if (bytes.length >= 12 &&
            bytes[0] == 0x52 &&
            bytes[1] == 0x49 &&
            bytes[2] == 0x46 &&
            bytes[3] == 0x46 &&
            bytes[8] == 0x57 &&
            bytes[9] == 0x41 &&
            bytes[10] == 0x56 &&
            bytes[11] == 0x45) {
          return 'audio/wav';
        }
      }
    } catch (_) {
      // A malformed prefix is left for the provider response to reject.
    }
    return 'audio/mpeg';
  }

  static MimoException _invalid(String message) =>
      MimoException(MimoFailureKind.invalidResponse, message: message);
}

/// Low-level MiMo transport contract. It still takes a provider key so tests
/// and legacy consumers can use the client directly until they move to
/// `TtsGateway`.
abstract interface class MimoTtsSynthesizer {
  Future<Uint8List> synthesize({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    required String directorPrompt,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  });
}

/// Compatibility name for existing low-level call sites. New app-facing code
/// imports `TtsSynthesizer` from `tts_gateway.dart`.
typedef TtsSynthesizer = MimoTtsSynthesizer;

class MimoTtsClient implements MimoTtsSynthesizer {
  MimoTtsClient(this._dio, {MimoTtsRequestBuilder? requestBuilder})
    : _requestBuilder = requestBuilder ?? MimoTtsRequestBuilder();

  static const String baseUrl = 'https://api.xiaomimimo.com/v1';

  final Dio _dio;
  final MimoTtsRequestBuilder _requestBuilder;

  @override
  Future<Uint8List> synthesize({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    required String directorPrompt,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    try {
      final body = _requestBuilder.build(
        voice: voice,
        directorPrompt: directorPrompt,
        text: text,
        cloneSampleBase64: cloneSampleBase64,
      );
      final response = await _dio.post<Object?>(
        '$baseUrl/chat/completions',
        data: body,
        options: Options(
          responseType: ResponseType.json,
          contentType: Headers.jsonContentType,
          validateStatus: (_) => true,
          headers: {'Authorization': 'Bearer $apiKey'},
        ),
        cancelToken: cancelToken,
      );

      final statusCode = response.statusCode ?? 0;
      if (statusCode < 200 || statusCode >= 300) {
        throw _failureForStatus(statusCode);
      }
      return _decodeAudio(response.data);
    } on MimoException {
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw const MimoException(MimoFailureKind.network, message: '请求已取消');
      }
      throw _failureForDio(error);
    } catch (_) {
      throw _invalidResponse();
    }
  }

  static Uint8List _decodeAudio(Object? responseBody) {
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
    final audio = message['audio'];
    if (audio is! Map) {
      throw _invalidResponse();
    }
    final encoded = audio['data'];
    if (encoded is! String || encoded.trim().isEmpty) {
      throw _invalidResponse();
    }

    try {
      final bytes = base64Decode(encoded);
      if (bytes.isEmpty) {
        throw _invalidResponse();
      }
      return bytes;
    } on MimoException {
      rethrow;
    } catch (_) {
      throw _invalidResponse();
    }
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

extension MimoTtsExceptionAdapter on MimoException {
  TtsException toTtsException() {
    final kind = switch (this.kind) {
      MimoFailureKind.unauthorized => TtsFailureKind.unauthorized,
      MimoFailureKind.rateLimited => TtsFailureKind.rateLimited,
      MimoFailureKind.server => TtsFailureKind.server,
      MimoFailureKind.network => TtsFailureKind.network,
      MimoFailureKind.invalidResponse => TtsFailureKind.invalidResponse,
    };
    return TtsException(kind, statusCode: statusCode, message: message);
  }
}
