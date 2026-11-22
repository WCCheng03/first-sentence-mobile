/// Failure categories raised by the MiMo voice clients (TTS and ASR).
///
/// The text model layer never throws these: it reports vendor-neutral
/// [LlmFailureKind] values instead. Keeping the two enums apart is what lets a
/// text provider switch leave voice behavior untouched.
enum MimoFailureKind {
  unauthorized,
  rateLimited,
  server,
  network,
  invalidResponse,
}

/// Fixed, provider-independent copy for one [MimoFailureKind], mirroring
/// `llmSafeMessageForKind` on the text side. Callers may still pass a more
/// specific input-validation sentence (empty recording, unsupported format).
String mimoSafeMessageForKind(MimoFailureKind kind) {
  switch (kind) {
    case MimoFailureKind.unauthorized:
      return 'MiMo API Key 无效或无权限';
    case MimoFailureKind.rateLimited:
      return 'MiMo 服务请求过于频繁，请稍后重试';
    case MimoFailureKind.server:
      return 'MiMo 服务暂时不可用，请稍后重试';
    case MimoFailureKind.network:
      return '网络连接失败，请检查网络';
    case MimoFailureKind.invalidResponse:
      return 'MiMo 返回了无法识别的响应';
  }
}

/// Voice-only MiMo failure. `message` is user-facing and never carries a key,
/// a request body or a provider response.
class MimoException implements Exception {
  // The const default must stay a literal; the kind copy is resolved lazily.
  const MimoException(this.kind, {this.statusCode, String? message})
    // ignore: prefer_initializing_formals
    : _message = message;

  final MimoFailureKind kind;
  final int? statusCode;

  final String? _message;

  /// Copy that is safe to show: the caller's message or the fixed kind copy.
  String get message => _message ?? mimoSafeMessageForKind(kind);

  @override
  String toString() {
    final status = statusCode == null ? '' : ', statusCode: $statusCode';
    return 'MimoException(${kind.name}$status): $message';
  }
}
