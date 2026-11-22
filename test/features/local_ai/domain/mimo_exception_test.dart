import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';

void main() {
  test('defaults the message to the fixed kind copy', () {
    expect(
      const MimoException(MimoFailureKind.unauthorized).message,
      'MiMo API Key 无效或无权限',
    );
    expect(
      const MimoException(MimoFailureKind.rateLimited).message,
      'MiMo 服务请求过于频繁，请稍后重试',
    );
    expect(
      const MimoException(MimoFailureKind.server).message,
      'MiMo 服务暂时不可用，请稍后重试',
    );
    expect(
      const MimoException(MimoFailureKind.network).message,
      '网络连接失败，请检查网络',
    );
    expect(
      const MimoException(MimoFailureKind.invalidResponse).message,
      'MiMo 返回了无法识别的响应',
    );
  });

  test('an explicit message overrides the kind copy', () {
    expect(
      const MimoException(
        MimoFailureKind.invalidResponse,
        message: '录音内容为空，请重试',
      ).message,
      '录音内容为空，请重试',
    );
  });
}
