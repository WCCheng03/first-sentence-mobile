import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';

void main() {
  test('seven built-in styles keep stable ids and titles', () {
    expect(conversationStyleTemplates.map((style) => style.id), [
      'humorous_banter',
      'pressure_strict',
      'relaxed_casual',
      'gentle_encouragement',
      'calm_analytical',
      'enthusiastic_support',
      'dramatic_expressive',
    ]);
    expect(conversationStyleTemplates.map((style) => style.title), [
      '幽默打趣',
      '压力严厉',
      '轻松平常',
      '温柔鼓励',
      '冷静分析',
      '热情捧场',
      '戏剧夸张',
    ]);
    expect(conversationStyleTemplateById('calm_analytical')?.title, '冷静分析');
    expect(conversationStyleTemplateById('missing'), isNull);
  });

  test('custom and relaxed style ids are stable', () {
    expect(customStyleTemplateId, 'custom_style');
    expect(relaxedCasualStyleId, 'relaxed_casual');
    expect(
      conversationStyleTemplates.any(
        (style) => style.id == customStyleTemplateId,
      ),
      isFalse,
    );
  });

  test('every preset prompt is non-empty and under 300 runes', () {
    for (final style in conversationStyleTemplates) {
      expect(style.prompt, isNotEmpty, reason: style.id);
      expect(style.prompt.runes.length, lessThan(300), reason: style.id);
    }
  });
}
