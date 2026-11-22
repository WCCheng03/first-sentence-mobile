import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';

void main() {
  test('style instruction includes MiMo pace, emotion, accent, role and custom parts', () {
    const style = VoiceStyle(
      playbackRate: 1.25,
      pace: VoicePace.slow,
      emotion: '温和耐心',
      accent: '标准美式英语',
      role: '深夜电台主持人',
      customInstruction: '句尾自然一些',
    );
    expect(style.instruction, contains('温和耐心'));
    expect(style.instruction, contains('稍慢'));
    expect(style.instruction, contains('标准美式英语'));
    expect(style.instruction, contains('深夜电台主持人'));
    expect(style.instruction, contains('自然、清晰地朗读'));
    expect(style.instruction, contains('句尾自然一些'));
    expect(style.hasCustomization, isTrue);
  });

  test('default style is factory-natural and has no customization', () {
    const style = VoiceStyle();
    expect(style.pace, VoicePace.natural);
    expect(style.hasCustomization, isFalse);
    expect(style.instruction, '请自然、清晰地朗读。');
  });

  test('snapshot JSON round-trips all generation fields', () {
    const snapshot = VoiceSnapshot(
      profileName: '课堂朗读',
      sourceKind: VoiceSourceKind.clone,
      sampleAssetId: 'asset-1',
      sampleSha256: 'abc',
      style: VoiceStyle(
        playbackRate: 0.75,
        pace: VoicePace.fast,
        emotion: '耐心',
        role: '老师',
      ),
    );
    final decoded = VoiceSnapshot.fromJson(snapshot.toJson());
    expect(decoded.sampleAssetId, 'asset-1');
    expect(decoded.style.playbackRate, 0.75);
    expect(decoded.style.pace, VoicePace.fast);
    expect(decoded.style.emotion, '耐心');
    expect(decoded.style.role, '老师');
    expect(decoded.instructionVersion, 1);
  });

  test('old snapshot JSON without new fields stays readable', () {
    final style = VoiceStyle.fromJson({
      'playbackRate': 1.0,
      'emotion': '温柔',
      'accent': '',
      'customInstruction': '',
    });
    expect(style.pace, VoicePace.natural);
    expect(style.role, isEmpty);
    expect(style.emotion, '温柔');
  });
}
