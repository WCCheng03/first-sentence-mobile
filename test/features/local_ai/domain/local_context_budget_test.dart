import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_context_budget.dart';

void main() {
  test('uses conservative language-specific estimates', () {
    expect(estimateContextTokens('你好', languageCode: 'zh'), 2);
    expect(estimateContextTokens('hello', languageCode: 'en'), 2);
    expect(estimateContextTokens('你好', languageCode: 'en'), 2);
    expect(estimateContextTokens('hello', languageCode: null), 2);
    expect(estimateContextTokens('', languageCode: 'en'), 0);
  });
}
