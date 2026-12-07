import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/history_text_normalizer.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

void main() {
  test('MiMo keeps ordinary brackets and removes performance tags', () {
    expect(
      normalizeHistoryText('I like [this] [表演:低声]song.', TtsProviderKind.mimo),
      'I like [this] song.',
    );
  });

  test('Fish removes allowlisted cues but keeps ordinary brackets', () {
    expect(
      normalizeHistoryText(
        'I like [this] [soft tone]song.',
        TtsProviderKind.fish,
      ),
      'I like [this] song.',
    );
  });
}
