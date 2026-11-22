import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_scope_guard.dart';

void main() {
  test('code generation requests are refused', () {
    for (final input in [
      '帮我生成一段 Python 代码',
      '写一个登录函数',
      'Can you write a function for me?',
      'debug this error',
      '这段代码报错，帮我修一下',
    ]) {
      expect(
        LocalAiScopeGuard.refusalFor(input),
        LocalAiScopeGuard.codeRefusal,
        reason: input,
      );
    }
  });

  test('device and file operation requests are refused', () {
    for (final input in [
      '打开系统设置',
      '删除这个文件',
      '帮我发送邮件到账号',
      'run the install script on my computer',
      'delete this file',
    ]) {
      expect(
        LocalAiScopeGuard.refusalFor(input),
        LocalAiScopeGuard.operationRefusal,
        reason: input,
      );
    }
  });

  test('normal language-learning requests are allowed', () {
    for (final input in [
      'Let us practise ordering coffee.',
      '这个词在句子里怎么用？',
      'Please correct my pronunciation.',
      '我们聊聊旅行吧',
    ]) {
      expect(LocalAiScopeGuard.refusalFor(input), isNull, reason: input);
    }
  });
}
