import 'dart:convert';

import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import 'llm_http.dart';

/// Fetches the model ids exposed by a provider's `/models` endpoint.
abstract interface class LlmModelCatalog {
  Future<List<String>> fetchModels({
    required LlmProfileInput input,
    required String apiKey,
  });
}

/// HTTP implementation shared by OpenAI-compatible and Anthropic-compatible
/// providers. Authentication and extra parameters use the same builders as
/// normal chat requests.
class HttpLlmModelCatalog implements LlmModelCatalog {
  HttpLlmModelCatalog(this._dio);

  final Dio _dio;

  static final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(
    0,
    isUtc: true,
  );

  @override
  Future<List<String>> fetchModels({
    required LlmProfileInput input,
    required String apiKey,
  }) async {
    final profile = LlmProfile(
      id: 'model-list',
      spaceId: SpaceId.guest(),
      displayName: input.displayName.trim().isEmpty
          ? 'Model list'
          : input.displayName,
      protocol: input.protocol,
      baseUrl: input.baseUrl,
      endpointPath: 'models',
      modelId: input.modelId,
      authHeaderName: input.authHeaderName,
      authValueTemplate: input.authValueTemplate,
      anthropicVersion: input.anthropicVersion,
      maxOutputTokens: input.maxOutputTokens,
      extraHeaders: Map.unmodifiable(input.extraHeaders),
      extraQuery: Map.unmodifiable(input.extraQuery),
      createdAt: _epoch,
      updatedAt: _epoch,
    );

    try {
      final response = await _dio.getUri<Object?>(
        LlmHttp.buildUri(profile),
        options: Options(
          headers: LlmHttp.buildHeaders(profile, apiKey),
          responseType: ResponseType.json,
        ),
      );
      final models = parseLlmModelIds(response.data);
      if (models.isEmpty) {
        throw const LlmException(LlmFailureKind.invalidResponse);
      }
      return models;
    } on DioException catch (error) {
      throw LlmHttp.mapDioError(error);
    } on LlmException {
      rethrow;
    } catch (_) {
      throw const LlmException(LlmFailureKind.invalidResponse);
    }
  }
}

/// Extracts model ids from common OpenAI, Anthropic and compatible responses.
///
/// Supported shapes include `{data: [{id: ...}]}`, `{models: [...]}`,
/// plain arrays of strings and provider-specific `name` fields.
List<String> parseLlmModelIds(Object? responseData) {
  Object? decoded = responseData;
  if (decoded is String) {
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return const <String>[];
    }
  }

  final ids = <String>{};
  void add(Object? value) {
    if (value is! String) {
      return;
    }
    final id = value.trim();
    if (id.isNotEmpty) {
      ids.add(id);
    }
  }

  void addItem(Object? item) {
    if (item is String) {
      add(item);
      return;
    }
    if (item is! Map) {
      return;
    }
    for (final key in const ['id', 'name', 'model']) {
      final value = item[key];
      if (value is String && value.trim().isNotEmpty) {
        add(value);
        return;
      }
    }
  }

  if (decoded is List) {
    for (final item in decoded) {
      addItem(item);
    }
  } else if (decoded is Map) {
    for (final key in const ['data', 'models', 'items']) {
      final value = decoded[key];
      if (value is List) {
        for (final item in value) {
          addItem(item);
        }
      }
    }
    addItem(decoded);
  }

  final sorted = ids.toList(growable: false)
    ..sort((left, right) {
      final byLower = left.toLowerCase().compareTo(right.toLowerCase());
      return byLower != 0 ? byLower : left.compareTo(right);
    });
  return sorted;
}
