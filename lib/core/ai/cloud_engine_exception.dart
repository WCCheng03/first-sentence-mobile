import 'cloud_engine_config.dart';

enum CloudFailureKind {
  configuration,
  unauthorized,
  rateLimited,
  server,
  network,
  invalidResponse,
  cancelled,
}

String cloudSafeMessageForKind(CloudFailureKind kind) {
  return switch (kind) {
    CloudFailureKind.configuration => '云端引擎配置无效，请检查地址、模型与凭证',
    CloudFailureKind.unauthorized => '认证失败，请检查 API Key 是否有效',
    CloudFailureKind.rateLimited => '请求被限流，请稍后再试',
    CloudFailureKind.server => '服务端异常，请稍后再试',
    CloudFailureKind.network => '网络连接失败，请检查网络后重试',
    CloudFailureKind.invalidResponse => '返回内容无法解析，请稍后再试',
    CloudFailureKind.cancelled => '已取消',
  };
}

/// Provider-independent cloud failure with fixed, safe copy.
class CloudEngineException implements Exception {
  // ignore: prefer_initializing_formals
  const CloudEngineException({
    required this.modality,
    required this.providerLabel,
    required this.kind,
    String? safeMessage,
    this.statusCode,
    // ignore: prefer_initializing_formals
  }) : _safeMessage = safeMessage;

  final AiModality modality;
  final String providerLabel;
  final CloudFailureKind kind;
  final String? _safeMessage;
  final int? statusCode;

  String get safeMessage => _safeMessage ?? cloudSafeMessageForKind(kind);

  @override
  String toString() {
    final status = statusCode == null ? '' : ', statusCode: $statusCode';
    return 'CloudEngineException(${modality.name}, $providerLabel, '
        '${kind.name}$status): $safeMessage';
  }
}
