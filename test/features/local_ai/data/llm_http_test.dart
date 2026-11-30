import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_http.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

LlmProfile profile({
  String baseUrl = 'https://api.openai.com/v1',
  String endpointPath = 'chat/completions',
  LlmProtocol protocol = LlmProtocol.openAiChatCompletions,
  String? authHeaderName = 'Authorization',
  String? authValueTemplate = 'Bearer {{apiKey}}',
  String? anthropicVersion,
  Map<String, String> extraHeaders = const {},
  Map<String, String> extraQuery = const {},
}) {
  return LlmProfile(
    id: 'profile-1',
    spaceId: SpaceId.guest(),
    displayName: 'Test profile',
    protocol: protocol,
    baseUrl: baseUrl,
    endpointPath: endpointPath,
    modelId: 'test-model',
    authHeaderName: authHeaderName,
    authValueTemplate: authValueTemplate,
    anthropicVersion: anthropicVersion,
    extraHeaders: extraHeaders,
    extraQuery: extraQuery,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

DioException dioError({
  DioExceptionType type = DioExceptionType.badResponse,
  int? statusCode,
  Object? data,
}) {
  final options = RequestOptions(path: 'https://api.example.test/v1/chat');
  return DioException(
    requestOptions: options,
    type: type,
    response: statusCode == null
        ? null
        : Response<Object?>(
            requestOptions: options,
            statusCode: statusCode,
            data: data,
          ),
  );
}

Matcher configurationFailure() => throwsA(
  isA<LlmException>().having(
    (error) => error.kind,
    'kind',
    LlmFailureKind.configuration,
  ),
);

void main() {
  test('base url and endpoint path append without duplicating slash', () {
    expect(
      LlmHttp.buildUri(
        profile(
          baseUrl: 'https://api.openai.com/v1',
          endpointPath: 'chat/completions',
        ),
      ).toString(),
      'https://api.openai.com/v1/chat/completions',
    );
  });

  test('path joining handles either or both trailing slashes', () {
    final cases = <(String, String, String)>[
      ('https://api.example.test', 'chat', 'https://api.example.test/chat'),
      ('https://api.example.test/', 'chat', 'https://api.example.test/chat'),
      (
        'https://api.example.test/v1/',
        'chat',
        'https://api.example.test/v1/chat',
      ),
      (
        'https://api.example.test/v1',
        '/chat',
        'https://api.example.test/v1/chat',
      ),
    ];

    for (final (baseUrl, endpointPath, expected) in cases) {
      expect(
        LlmHttp.buildUri(profile(baseUrl: baseUrl, endpointPath: endpointPath))
            .toString(),
        expected,
      );
    }
  });

  test('extra query params are encoded into the uri', () {
    final uri = LlmHttp.buildUri(
      profile(extraQuery: const {'api-version': '2024-01-01', 'q': 'a b&c'}),
    );
    expect(uri.queryParameters['api-version'], '2024-01-01');
    expect(uri.queryParameters['q'], 'a b&c');
  });

  test('extra query rejects api key placeholders and too many values', () {
    expect(
      () =>
          LlmHttp.buildUri(profile(extraQuery: const {'token': '{{apiKey}}'})),
      configurationFailure(),
    );
    expect(
      () => LlmHttp.buildUri(
        profile(
          extraQuery: {
            for (var index = 0; index <= 30; index++) 'q$index': '$index',
          },
        ),
      ),
      configurationFailure(),
    );
  });

  test('custom auth and headers use api key only through template', () {
    final custom = profile(
      authHeaderName: 'api-key',
      authValueTemplate: '{{apiKey}}',
      extraHeaders: const {'x-tenant': 't1'},
    );
    expect(
      LlmHttp.buildHeaders(custom, 'secret'),
      containsPair('api-key', 'secret'),
    );
    expect(
      LlmHttp.buildHeaders(custom, 'secret'),
      containsPair('x-tenant', 't1'),
    );
    expect(() => LlmHttp.buildHeaders(custom, null), configurationFailure());
  });

  test('extra header templates render the api key without storing it', () {
    final custom = profile(
      authHeaderName: 'Authorization',
      authValueTemplate: 'Bearer {{apiKey}}',
      extraHeaders: const {'x-auth-token': '{{apiKey}}'},
    );

    expect(
      LlmHttp.buildHeaders(custom, 'secret'),
      containsPair('x-auth-token', 'secret'),
    );
    expect(custom.extraHeaders['x-auth-token'], '{{apiKey}}');
  });

  test('literal auth templates fail instead of sending persisted secrets', () {
    final custom = profile(
      authHeaderName: 'x-api-key',
      authValueTemplate: 'literal-secret',
    );

    expect(
      () => LlmHttp.buildHeaders(custom, 'secret'),
      configurationFailure(),
    );
  });

  test('empty auth header sends no auth and allows null key', () {
    final keyless = profile(authHeaderName: null, authValueTemplate: null);
    expect(
      LlmHttp.buildHeaders(keyless, null),
      isNot(contains('Authorization')),
    );
  });

  test('anthropic version is added before extra headers', () {
    final headers = LlmHttp.buildHeaders(
      profile(
        protocol: LlmProtocol.anthropicMessages,
        authHeaderName: 'x-api-key',
        authValueTemplate: '{{apiKey}}',
        anthropicVersion: '2023-06-01',
        extraHeaders: const {'x-tenant': 't1'},
      ),
      'secret',
    );

    expect(headers, containsPair('x-api-key', 'secret'));
    expect(headers, containsPair('anthropic-version', '2023-06-01'));
    expect(headers, containsPair('x-tenant', 't1'));
    expect(headers.keys.toList(), [
      'x-api-key',
      'anthropic-version',
      'x-tenant',
    ]);
  });

  test('missing placeholder key does not echo the key in the failure', () {
    final custom = profile(authValueTemplate: 'Bearer {{apiKey}}');
    Object? failure;
    try {
      LlmHttp.buildHeaders(custom, 'secret\ninjected: value');
    } catch (error) {
      failure = error;
    }

    expect(failure, isA<LlmException>());
    expect((failure! as LlmException).kind, LlmFailureKind.configuration);
    expect(failure.toString(), isNot(contains('secret')));
  });

  test(
    'CR LF and control characters are rejected in header names and values',
    () {
      expect(
        () => LlmHttp.buildHeaders(
          profile(authHeaderName: 'X-Bad\r\nInjected', authValueTemplate: 'ok'),
          null,
        ),
        configurationFailure(),
      );
      expect(
        () => LlmHttp.buildHeaders(
          profile(extraHeaders: const {'x-bad': 'ok\nInjected: yes'}),
          'secret',
        ),
        configurationFailure(),
      );
      expect(
        () => LlmHttp.buildHeaders(
          profile(extraHeaders: const {'x-bad\r\n': 'value'}),
          'secret',
        ),
        configurationFailure(),
      );
      expect(
        () => LlmHttp.buildHeaders(
          profile(extraHeaders: const {'x-bad\u0000': 'value'}),
          'secret',
        ),
        configurationFailure(),
      );
    },
  );

  test('non-ASCII API keys fail safely without echoing the secret', () {
    const secret = 'sécret-你-🔑';
    Object? failure;
    try {
      LlmHttp.buildHeaders(
        profile(authValueTemplate: 'Bearer {{apiKey}}'),
        secret,
      );
    } catch (error) {
      failure = error;
    }

    expect(failure, isA<LlmException>());
    expect((failure! as LlmException).kind, LlmFailureKind.configuration);
    expect(failure.toString(), isNot(contains(secret)));
  });

  test('non-ASCII header values are configuration failures', () {
    for (final value in ['café', '你好', 'emoji-🔑']) {
      expect(
        () => LlmHttp.buildHeaders(
          profile(extraHeaders: {'x-note': value}),
          'secret',
        ),
        configurationFailure(),
        reason: value,
      );
    }
  });

  test('header names must be RFC 7230 tokens', () {
    for (final name in ['X Bad', 'X:Bad']) {
      expect(
        () => LlmHttp.buildHeaders(
          profile(extraHeaders: {name: 'value'}),
          'secret',
        ),
        configurationFailure(),
        reason: name,
      );
    }
  });

  test('more than thirty extra headers is a configuration failure', () {
    expect(
      () => LlmHttp.buildHeaders(
        profile(
          extraHeaders: {
            for (var index = 0; index <= 30; index++) 'x-$index': '$index',
          },
        ),
        'secret',
      ),
      configurationFailure(),
    );
  });

  test('HTTP failures map to stable failure kinds', () {
    final cases = {
      401: LlmFailureKind.unauthorized,
      403: LlmFailureKind.unauthorized,
      404: LlmFailureKind.modelOrEndpointNotFound,
      429: LlmFailureKind.rateLimited,
      500: LlmFailureKind.server,
      599: LlmFailureKind.server,
      400: LlmFailureKind.invalidResponse,
      422: LlmFailureKind.invalidResponse,
      418: LlmFailureKind.invalidResponse,
    };

    for (final entry in cases.entries) {
      final failure = LlmHttp.mapDioError(
        dioError(statusCode: entry.key, data: {'error': 'provider body'}),
      );
      expect(failure.kind, entry.value, reason: 'status ${entry.key}');
      expect(failure.statusCode, entry.key);
      expect(failure.toString(), isNot(contains('provider body')));
    }
  });

  test('provider model_not_found code wins for invalid statuses', () {
    final nested = LlmHttp.mapDioError(
      dioError(
        statusCode: 400,
        data: {
          'error': {'code': 'model_not_found'},
        },
      ),
    );
    final topLevel = LlmHttp.mapDioError(
      dioError(statusCode: 422, data: {'code': 'model_not_found'}),
    );

    expect(nested.kind, LlmFailureKind.modelOrEndpointNotFound);
    expect(topLevel.kind, LlmFailureKind.modelOrEndpointNotFound);
  });

  test(
    'network and cancellation failures map without exposing request data',
    () {
      for (final type in [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.badCertificate,
        DioExceptionType.unknown,
      ]) {
        expect(
          LlmHttp.mapDioError(dioError(type: type)).kind,
          LlmFailureKind.network,
        );
      }
      expect(
        LlmHttp.mapDioError(dioError(type: DioExceptionType.cancel)).kind,
        LlmFailureKind.cancelled,
      );
    },
  );

  test('a bad response without a status is invalidResponse', () {
    expect(
      LlmHttp.mapDioError(dioError()).kind,
      LlmFailureKind.invalidResponse,
    );
  });

  test('every HTTP status failure carries its own kind-specific copy', () {
    final copyByKind = <LlmFailureKind, String>{};

    for (final status in const [401, 403, 404, 429, 500, 599, 400, 418]) {
      final failure = LlmHttp.mapDioError(
        dioError(statusCode: status, data: {'error': 'provider body'}),
      );
      expect(
        failure.safeMessage,
        llmSafeMessageForKind(failure.kind),
        reason: 'status $status',
      );
      expect(failure.safeMessage, isNot(contains('provider body')));
      copyByKind[failure.kind] = failure.safeMessage;
    }

    // One distinct sentence per kind: nothing collapses into a single
    // generic failure message.
    expect(copyByKind.values.toSet(), hasLength(copyByKind.length));
    expect(copyByKind.keys, contains(LlmFailureKind.unauthorized));
    expect(copyByKind.keys, contains(LlmFailureKind.modelOrEndpointNotFound));
    expect(copyByKind.keys, contains(LlmFailureKind.rateLimited));
    expect(copyByKind.keys, contains(LlmFailureKind.server));
    expect(copyByKind.keys, contains(LlmFailureKind.invalidResponse));
  });

  test('a generic 404 points at the base URL and the model together', () {
    final failure = LlmHttp.mapDioError(dioError(statusCode: 404));

    expect(failure.kind, LlmFailureKind.modelOrEndpointNotFound);
    expect(failure.statusCode, 404);
    expect(failure.safeMessage, contains('Base URL'));
    expect(failure.safeMessage, contains('模型'));
    expect(failure.safeMessage, isNot(contains('LLM 请求失败')));
  });

  test('network and cancellation failures carry their own copy', () {
    for (final type in [
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.sendTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.badCertificate,
      DioExceptionType.unknown,
      DioExceptionType.transformTimeout,
    ]) {
      final failure = LlmHttp.mapDioError(dioError(type: type));
      expect(failure.kind, LlmFailureKind.network, reason: '$type');
      expect(
        failure.safeMessage,
        llmSafeMessageForKind(LlmFailureKind.network),
      );
    }

    final cancelled = LlmHttp.mapDioError(
      dioError(type: DioExceptionType.cancel),
    );
    expect(cancelled.kind, LlmFailureKind.cancelled);
    expect(
      cancelled.safeMessage,
      llmSafeMessageForKind(LlmFailureKind.cancelled),
    );
    expect(
      cancelled.safeMessage,
      isNot(llmSafeMessageForKind(LlmFailureKind.network)),
    );
  });
  test('network certainty only marks definite pre-send failures', () {
    const expected = <DioExceptionType, bool>{
      DioExceptionType.connectionTimeout: true,
      DioExceptionType.badCertificate: false,
      DioExceptionType.sendTimeout: false,
      DioExceptionType.receiveTimeout: false,
      DioExceptionType.connectionError: false,
      DioExceptionType.unknown: false,
      DioExceptionType.transformTimeout: false,
    };

    for (final entry in expected.entries) {
      final failure = LlmHttp.mapDioError(dioError(type: entry.key));
      expect(
        failure.requestDefinitelyNotSent,
        entry.value,
        reason: entry.key.name,
      );
    }
  });

  test('non-network failures are not marked as definitely unsent', () {
    for (final error in [
      dioError(statusCode: 401),
      dioError(statusCode: 429),
      dioError(statusCode: 500),
      dioError(type: DioExceptionType.cancel),
    ]) {
      expect(LlmHttp.mapDioError(error).requestDefinitelyNotSent, isFalse);
    }
  });
}
