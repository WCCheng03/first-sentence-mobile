/// Provider-neutral TTS failure categories.
enum TtsFailureKind {
  notConfigured,
  unauthorized,
  paymentRequired,
  rateLimited,
  server,
  network,
  invalidRequest,
  invalidResponse,
  cancelled,
}

String ttsSafeMessageForKind(TtsFailureKind kind) {
  switch (kind) {
    case TtsFailureKind.notConfigured:
      return 'TTS 服务尚未配置';
    case TtsFailureKind.unauthorized:
      return 'TTS 服务凭据无效或无权限';
    case TtsFailureKind.paymentRequired:
      return 'TTS 服务余额不足或当前模型无可用额度';
    case TtsFailureKind.rateLimited:
      return 'TTS 服务请求过于频繁，请稍后重试';
    case TtsFailureKind.server:
      return 'TTS 服务暂时不可用，请稍后重试';
    case TtsFailureKind.network:
      return '网络连接失败，请检查网络';
    case TtsFailureKind.invalidRequest:
      return 'TTS 请求参数无效';
    case TtsFailureKind.invalidResponse:
      return 'TTS 服务返回了无法识别的音频响应';
    case TtsFailureKind.cancelled:
      return '请求已取消';
  }
}

/// Safe TTS failure that callers can handle without knowing the provider.
class TtsException implements Exception {
  const TtsException(this.kind, {this.statusCode, String? message})
    // The public parameter must stay named `message`; the field is private.
    // ignore: prefer_initializing_formals
    : _message = message;

  final TtsFailureKind kind;
  final int? statusCode;
  final String? _message;

  String get message => _message ?? ttsSafeMessageForKind(kind);

  @override
  String toString() {
    final status = statusCode == null ? '' : ', statusCode: $statusCode';
    return 'TtsException(${kind.name}$status): $message';
  }
}
