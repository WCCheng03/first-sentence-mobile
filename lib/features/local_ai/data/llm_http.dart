import 'dart:convert';

import 'package:dio/dio.dart';

import '../domain/llm_credential_policy.dart';
import '../domain/llm_provider_models.dart';

/// Shared URL, header and error handling for LLM protocol adapters.
class LlmHttp {
  const LlmHttp._();

  static const int maxExtraParameters = 30;
  static final RegExp _headerNamePattern = RegExp(
    r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$",
  );

  /// Builds the request URL by appending [LlmProfile.endpointPath] to the
  /// configured base URL. Extra query parameters are encoded by [Uri].
  static Uri buildUri(LlmProfile profile) {
    final baseUri = Uri.tryParse(profile.baseUrl.trim());
    if (baseUri == null ||
        !baseUri.hasAuthority ||
        baseUri.host.isEmpty ||
        (baseUri.scheme != 'http' && baseUri.scheme != 'https') ||
        baseUri.hasFragment) {
      throw _configurationFailure();
    }

    final endpointPath = profile.endpointPath.trim();
    final endpointUri = Uri.tryParse(endpointPath);
    if (endpointPath.isEmpty ||
        endpointUri == null ||
        endpointUri.hasScheme ||
        endpointUri.hasAuthority ||
        endpointUri.hasQuery ||
        endpointUri.hasFragment) {
      throw _configurationFailure();
    }

    final extraQuery = profile.extraQuery;
    if (extraQuery.length > maxExtraParameters) {
      throw _configurationFailure();
    }
    for (final entry in extraQuery.entries) {
      if (entry.key.trim().isEmpty ||
          entry.key.contains(llmApiKeyPlaceholder) ||
          entry.value.contains(llmApiKeyPlaceholder) ||
          llmNameLooksCredentialBearing(entry.key) ||
          llmValueLooksCredential(entry.value)) {
        throw _configurationFailure();
      }
    }

    final basePath = baseUri.path;
    final path = _joinPaths(basePath, endpointPath);
    var uri = baseUri.replace(path: path);

    if (extraQuery.isNotEmpty) {
      final query = <String, String>{};
      if (baseUri.hasQuery) {
        query.addAll(baseUri.queryParameters);
      }
      query.addAll(extraQuery);
      uri = uri.replace(queryParameters: query);
    }

    return uri;
  }

  /// Builds authentication, protocol and user-supplied headers in a fixed
  /// order. Values are checked for control characters after substitution so
  /// neither profile data nor an API key can inject a header.
  static Map<String, String> buildHeaders(LlmProfile profile, String? apiKey) {
    final extraHeaders = profile.extraHeaders;
    if (extraHeaders.length > maxExtraParameters) {
      throw _configurationFailure();
    }

    final rawAuthHeaderName = profile.authHeaderName;
    if (rawAuthHeaderName != null) {
      _validateHeaderName(rawAuthHeaderName);
    }
    final authHeaderName = rawAuthHeaderName?.trim();
    final authValueTemplate = profile.authValueTemplate;
    final hasAuthHeader = authHeaderName != null && authHeaderName.isNotEmpty;
    final templateUsesKey = llmTemplateUsesApiKey(authValueTemplate);

    if (templateUsesKey && (apiKey == null || apiKey.isEmpty)) {
      throw _configurationFailure();
    }
    if (hasAuthHeader && authValueTemplate == null) {
      throw _configurationFailure();
    }
    if (!hasAuthHeader && authValueTemplate != null && templateUsesKey) {
      throw _configurationFailure();
    }
    if (hasAuthHeader && !templateUsesKey) {
      throw _configurationFailure();
    }
    if (!hasAuthHeader && authValueTemplate != null) {
      throw _configurationFailure();
    }

    final headers = <String, String>{};
    if (hasAuthHeader) {
      _validateHeaderName(authHeaderName);
      final value = authValueTemplate!.replaceAll(
        llmApiKeyPlaceholder,
        apiKey ?? '',
      );
      _validateHeaderValue(value);
      headers[authHeaderName] = value;
    }

    final rawAnthropicVersion = profile.anthropicVersion;
    if (rawAnthropicVersion != null) {
      _validateHeaderValue(rawAnthropicVersion);
    }
    final anthropicVersion = rawAnthropicVersion?.trim();
    if (profile.protocol == LlmProtocol.anthropicMessages &&
        anthropicVersion != null &&
        anthropicVersion.isNotEmpty) {
      _validateHeaderName('anthropic-version');
      _validateHeaderValue(anthropicVersion);
      headers['anthropic-version'] = anthropicVersion;
    }

    for (final entry in extraHeaders.entries) {
      _validateHeaderName(entry.key);
      final name = entry.key.trim();
      if (name.isEmpty) {
        throw _configurationFailure();
      }
      final usesKey = llmTemplateUsesApiKey(entry.value);
      if (usesKey && (apiKey == null || apiKey.isEmpty)) {
        throw _configurationFailure();
      }
      if (!usesKey &&
          (llmNameLooksCredentialBearing(name) ||
              llmValueLooksCredential(entry.value))) {
        throw _configurationFailure();
      }
      final value = entry.value.replaceAll(llmApiKeyPlaceholder, apiKey ?? '');
      _validateHeaderValue(value);
      headers[name] = value;
    }

    return Map.unmodifiable(headers);
  }

  /// Maps a Dio failure to a safe, provider-independent exception.
  ///
  /// The classification is unchanged; the copy now comes from
  /// [llmSafeMessageForKind], so an authentication, address, model,
  /// rate-limit, server, network or parsing problem is reported in its own
  /// words instead of one generic sentence.
  static LlmException mapDioError(DioException error) {
    switch (error.type) {
      case DioExceptionType.cancel:
        return const LlmException(LlmFailureKind.cancelled);
      case DioExceptionType.connectionTimeout:
        return const LlmException(
          LlmFailureKind.network,
          requestDefinitelyNotSent: true,
        );
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.badCertificate:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
      case DioExceptionType.transformTimeout:
        return const LlmException(LlmFailureKind.network);
      case DioExceptionType.badResponse:
        return _mapStatus(error.response?.statusCode, error.response?.data);
    }
  }

  /// Classifies one HTTP status. A generic 404 keeps the shared "Base URL or
  /// model" guidance: it never claims the model alone is wrong, because a
  /// wrong base URL or endpoint path looks exactly the same to the client.
  static LlmException _mapStatus(int? statusCode, Object? responseData) {
    if (statusCode == 401 || statusCode == 403) {
      return LlmException(LlmFailureKind.unauthorized, statusCode: statusCode);
    }
    if (statusCode == 404) {
      return LlmException(
        LlmFailureKind.modelOrEndpointNotFound,
        statusCode: statusCode,
      );
    }
    if (statusCode == 429) {
      return LlmException(LlmFailureKind.rateLimited, statusCode: statusCode);
    }
    if (statusCode != null && statusCode >= 500 && statusCode < 600) {
      return LlmException(LlmFailureKind.server, statusCode: statusCode);
    }
    if ((statusCode == 400 || statusCode == 422) &&
        _providerCode(responseData) == 'model_not_found') {
      return LlmException(
        LlmFailureKind.modelOrEndpointNotFound,
        statusCode: statusCode,
      );
    }
    return LlmException(LlmFailureKind.invalidResponse, statusCode: statusCode);
  }

  static String? _providerCode(Object? data) {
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
    final topLevelCode = decoded['code'];
    if (topLevelCode is String) {
      return topLevelCode;
    }
    final error = decoded['error'];
    if (error is Map && error['code'] is String) {
      return error['code'] as String;
    }
    return null;
  }

  static String _joinPaths(String basePath, String endpointPath) {
    final base = basePath.replaceFirst(RegExp(r'/+$'), '');
    final endpoint = endpointPath.replaceFirst(RegExp(r'^/+'), '');
    if (base.isEmpty || base == '/') {
      return '/$endpoint';
    }
    return '$base/$endpoint';
  }

  static void _validateHeaderName(String name) {
    if (_containsHeaderControlCharacter(name) ||
        !_headerNamePattern.hasMatch(name.trim())) {
      throw _configurationFailure();
    }
  }

  static void _validateHeaderValue(String value) {
    for (final rune in value.runes) {
      if (rune != 0x09 && (rune < 0x20 || rune > 0x7e)) {
        throw _configurationFailure();
      }
    }
  }

  static bool _containsHeaderControlCharacter(String value) {
    for (final rune in value.runes) {
      if (rune <= 0x1f ||
          rune == 0x7f ||
          (rune >= 0x80 && rune <= 0x9f) ||
          rune == 0x2028 ||
          rune == 0x2029) {
        return true;
      }
    }
    return false;
  }

  static LlmException _configurationFailure() =>
      const LlmException(LlmFailureKind.configuration);
}
