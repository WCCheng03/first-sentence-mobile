import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';

void main() {
  test('parses only the two Pro models', () {
    expect(
      FishAsrModel.tryParse('transcribe-2-pro'),
      FishAsrModel.transcribe2Pro,
    );
    expect(
      FishAsrModel.tryParse('transcribe-1-pro'),
      FishAsrModel.transcribe1Pro,
    );
    expect(FishAsrModel.tryParse('transcribe-1'), isNull);
    expect(FishAsrModel.tryParse('Transcribe-2-Pro'), isNull);
  });
}
