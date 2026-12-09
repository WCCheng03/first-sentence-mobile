import 'space_id.dart';

/// Wire protocols the text model layer supports.
///
/// The enum describes the request/response format only; the vendor identity
/// comes from the profile base URL, endpoint path and model id.
enum LlmProtocol {
  openAiChatCompletions('openai_chat_completions'),
  anthropicMessages('anthropic_messages');

  const LlmProtocol(this.wire);

  final String wire;

  /// Parses a persisted protocol value. Unknown values are a configuration
  /// error, never a silent fallback to another protocol.
  static LlmProtocol fromWire(Object? value) {
    if (value is String) {
      for (final protocol in values) {
        if (protocol.wire == value) {
          return protocol;
        }
      }
    }
    throw ArgumentError.value(value, 'value', 'unknown llm protocol');
  }
}

/// Vendor-neutral message roles shared by both protocols.
enum LlmRole { system, user, assistant }

/// Vendor-neutral chat message used by every protocol adapter.
class LlmMessage {
  const LlmMessage(this.role, this.content);

  final LlmRole role;
  final String content;
}

/// Default `max_tokens` for the Anthropic Messages protocol. OpenAI
/// compatible requests never send a token limit in the first version.
const int defaultMaxOutputTokens = 4096;

/// One switchable "protocol + endpoint + model" target.
///
/// The API key is deliberately absent: it is stored per space and profile in
/// secure storage and never persisted, logged or exported with the profile.
class LlmProfile {
  const LlmProfile({
    required this.id,
    required this.spaceId,
    required this.displayName,
    required this.protocol,
    required this.baseUrl,
    required this.endpointPath,
    required this.modelId,
    this.authHeaderName,
    this.authValueTemplate,
    this.anthropicVersion,
    this.maxOutputTokens = defaultMaxOutputTokens,
    this.extraHeaders = const {},
    this.extraQuery = const {},
    this.isArchived = false,
    this.isReady = true,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final SpaceId spaceId;
  final String displayName;
  final LlmProtocol protocol;
  final String baseUrl;
  final String endpointPath;
  final String modelId;

  /// Null means "send no authentication header".
  final String? authHeaderName;

  /// Template that may contain the `{{apiKey}}` placeholder.
  final String? authValueTemplate;

  /// Anthropic only; null lets the adapter use the protocol default.
  final String? anthropicVersion;
  final int maxOutputTokens;
  final Map<String, String> extraHeaders;
  final Map<String, String> extraQuery;
  final bool isArchived;
  final bool isReady;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Editable projection used by forms, connection tests and updates.
  LlmProfileInput toInput() {
    return LlmProfileInput(
      displayName: displayName,
      protocol: protocol,
      baseUrl: baseUrl,
      endpointPath: endpointPath,
      modelId: modelId,
      authHeaderName: authHeaderName,
      authValueTemplate: authValueTemplate,
      anthropicVersion: anthropicVersion,
      maxOutputTokens: maxOutputTokens,
      extraHeaders: extraHeaders,
      extraQuery: extraQuery,
      isArchived: isArchived,
      isReady: isReady,
    );
  }

  LlmProfile copyWith({
    String? id,
    SpaceId? spaceId,
    String? displayName,
    LlmProtocol? protocol,
    String? baseUrl,
    String? endpointPath,
    String? modelId,
    String? authHeaderName,
    String? authValueTemplate,
    String? anthropicVersion,
    int? maxOutputTokens,
    Map<String, String>? extraHeaders,
    Map<String, String>? extraQuery,
    bool? isArchived,
    bool? isReady,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return LlmProfile(
      id: id ?? this.id,
      spaceId: spaceId ?? this.spaceId,
      displayName: displayName ?? this.displayName,
      protocol: protocol ?? this.protocol,
      baseUrl: baseUrl ?? this.baseUrl,
      endpointPath: endpointPath ?? this.endpointPath,
      modelId: modelId ?? this.modelId,
      authHeaderName: authHeaderName ?? this.authHeaderName,
      authValueTemplate: authValueTemplate ?? this.authValueTemplate,
      anthropicVersion: anthropicVersion ?? this.anthropicVersion,
      maxOutputTokens: maxOutputTokens ?? this.maxOutputTokens,
      extraHeaders: extraHeaders ?? this.extraHeaders,
      extraQuery: extraQuery ?? this.extraQuery,
      isArchived: isArchived ?? this.isArchived,
      isReady: isReady ?? this.isReady,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// The user-editable subset of a profile: everything except the stored
/// identity and timestamps.
class LlmProfileInput {
  const LlmProfileInput({
    required this.displayName,
    required this.protocol,
    required this.baseUrl,
    required this.endpointPath,
    required this.modelId,
    this.authHeaderName,
    this.authValueTemplate,
    this.anthropicVersion,
    this.maxOutputTokens = defaultMaxOutputTokens,
    this.extraHeaders = const {},
    this.extraQuery = const {},
    this.isArchived = false,
    this.isReady = true,
  });

  final String displayName;
  final LlmProtocol protocol;
  final String baseUrl;
  final String endpointPath;
  final String modelId;
  final String? authHeaderName;
  final String? authValueTemplate;
  final String? anthropicVersion;
  final int maxOutputTokens;
  final Map<String, String> extraHeaders;
  final Map<String, String> extraQuery;
  final bool isArchived;
  final bool isReady;

  /// Drafts edits for connection tests and form updates without touching the
  /// profile the draft came from.
  LlmProfileInput copyWith({
    String? displayName,
    LlmProtocol? protocol,
    String? baseUrl,
    String? endpointPath,
    String? modelId,
    String? authHeaderName,
    String? authValueTemplate,
    String? anthropicVersion,
    int? maxOutputTokens,
    Map<String, String>? extraHeaders,
    Map<String, String>? extraQuery,
    bool? isArchived,
    bool? isReady,
  }) {
    return LlmProfileInput(
      displayName: displayName ?? this.displayName,
      protocol: protocol ?? this.protocol,
      baseUrl: baseUrl ?? this.baseUrl,
      endpointPath: endpointPath ?? this.endpointPath,
      modelId: modelId ?? this.modelId,
      authHeaderName: authHeaderName ?? this.authHeaderName,
      authValueTemplate: authValueTemplate ?? this.authValueTemplate,
      anthropicVersion: anthropicVersion ?? this.anthropicVersion,
      maxOutputTokens: maxOutputTokens ?? this.maxOutputTokens,
      extraHeaders: extraHeaders ?? this.extraHeaders,
      extraQuery: extraQuery ?? this.extraQuery,
      isArchived: isArchived ?? this.isArchived,
      isReady: isReady ?? this.isReady,
    );
  }
}

/// Failure categories shared by the adapters, the client and the settings UI.
enum LlmFailureKind {
  configuration,
  unauthorized,
  modelOrEndpointNotFound,
  rateLimited,
  server,
  network,
  invalidResponse,
  cancelled,
}

/// Fixed, provider-independent copy for one [LlmFailureKind].
///
/// This mapper is the single source of truth for user-facing provider
/// failures. The HTTP status and network mapping, both protocol adapters, the
/// chat and structured-scene controllers and the settings connection test all
/// resolve their copy here, so an authentication problem, a wrong address, a
/// missing model, a rate limit, a server fault, a network outage and an
/// unparsable reply stay distinguishable instead of collapsing into one
/// generic sentence.
///
/// Every entry is a compile-time constant: a key, a request body, a provider
/// response body or a configuration value is never interpolated into it.
String llmSafeMessageForKind(LlmFailureKind kind) {
  switch (kind) {
    case LlmFailureKind.configuration:
      return '配置信息无效，请检查 Base URL、端点路径与模型 ID';
    case LlmFailureKind.unauthorized:
      return '认证失败，请检查 API Key 是否有效';
    case LlmFailureKind.modelOrEndpointNotFound:
      return '模型或端点不存在，请检查模型 ID 与 Base URL';
    case LlmFailureKind.rateLimited:
      return '请求被限流，请稍后再试';
    case LlmFailureKind.server:
      return '服务端异常，请稍后再试';
    case LlmFailureKind.network:
      return '网络连接失败，请检查网络后重试';
    case LlmFailureKind.invalidResponse:
      return '返回内容无法解析，请稍后再试';
    case LlmFailureKind.cancelled:
      return '已取消';
  }
}

/// Provider-independent failure. `safeMessage` never contains a key, a
/// request body or a full provider response: it is either the fixed copy for
/// [kind] or a message a caller derived from that same mapper, so no call
/// site can accidentally print one generic sentence for every failure.
class LlmException implements Exception {
  const LlmException(
    this.kind, {
    this.statusCode,
    this.requestDefinitelyNotSent = false,
    this._safeMessage,
  });

  final LlmFailureKind kind;
  final int? statusCode;

  /// True only when the request is known to have never reached the provider.
  final bool requestDefinitelyNotSent;
  final String? _safeMessage;

  /// Copy that is safe to show. Defaults to [llmSafeMessageForKind] so a
  /// caller that supplies nothing still gets kind-specific guidance.
  String get safeMessage => _safeMessage ?? llmSafeMessageForKind(kind);

  @override
  String toString() {
    final status = statusCode == null ? '' : ', statusCode: $statusCode';
    return 'LlmException(${kind.name}$status): $safeMessage';
  }
}

/// Outcome of a connection test. Never carries a key or a provider body.
class LlmConnectionTestResult {
  const LlmConnectionTestResult({
    required this.ok,
    this.failureKind,
    this.safeMessage = '',
  });

  final bool ok;
  final LlmFailureKind? failureKind;
  final String safeMessage;
}
