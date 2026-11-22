import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';

void main() {
  test('catalog contains the nine MiMo voices in fixed order', () {
    expect(systemVoicePresets.map((v) => v.providerVoiceId), [
      'mimo_default',
      '冰糖',
      '茉莉',
      '苏打',
      '白桦',
      'Mia',
      'Chloe',
      'Milo',
      'Dean',
    ]);
    expect(systemVoicePresets.first.name, 'MiMo 默认');
  });

  test('mimo_default is the fallback preset', () {
    expect(defaultSystemVoiceId, 'mimo_default');
  });
}
