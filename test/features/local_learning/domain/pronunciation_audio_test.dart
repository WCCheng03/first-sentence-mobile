import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/pronunciation_audio.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

void main() {
  test('maps language families to fixed MiMo voices', () {
    expect(pronunciationVoiceIdFor('en'), 'Mia');
    expect(pronunciationVoiceIdFor('en-GB'), 'Mia');
    expect(pronunciationVoiceIdFor('zh'), '冰糖');
    expect(pronunciationVoiceIdFor('zh-TW'), '冰糖');
    expect(pronunciationVoiceIdFor('ja'), 'mimo_default');
    expect(pronunciationVoiceIdFor(null), 'mimo_default');
  });

  test('cache key is stable and changes with any request dimension', () {
    final base = pronunciationCacheKey(
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
    );
    expect(
      pronunciationCacheKey(
        text: ' study ',
        languageCode: 'EN',
        voiceId: 'Mia',
      ),
      base,
    );
    expect(
      pronunciationCacheKey(
        text: 'study',
        languageCode: 'en',
        voiceId: 'Chloe',
      ),
      isNot(base),
    );
    expect(base, matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test(
    'cache key changes across engine configuration and reuses legacy MiMo',
    () {
      final legacy = pronunciationCacheKey(
        text: 'study',
        languageCode: 'en',
        voiceId: 'Mia',
      );
      final mimo = CloudEngineSnapshot.fromConfig(
        CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
      );
      final fish = CloudEngineSnapshot.fromConfig(
        CloudBuiltInConfigs.fishTts(SpaceId.guest()),
      );

      expect(
        pronunciationCacheKey(
          text: 'study',
          languageCode: 'en',
          voiceId: 'Mia',
          snapshot: mimo,
        ),
        legacy,
      );
      expect(
        pronunciationCacheKey(
          text: 'study',
          languageCode: 'en',
          voiceId: 'fish-voice',
          snapshot: fish,
        ),
        isNot(
          pronunciationCacheKey(
            text: 'study',
            languageCode: 'en',
            voiceId: 'fish-voice',
          ),
        ),
      );
    },
  );
  test('voice fingerprint is stable per voice and request contract', () {
    final first = pronunciationVoiceFingerprint(voiceId: 'Mia');
    expect(pronunciationVoiceFingerprint(voiceId: 'Mia'), first);
    expect(pronunciationVoiceFingerprint(voiceId: 'Chloe'), isNot(first));
    expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test('audio record keeps immutable cache metadata', () {
    final createdAt = DateTime.utc(2026, 11, 7);
    final record = PronunciationAudioRecord(
      cacheKey: 'key',
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
      voiceFingerprint: 'fingerprint',
      relativePath: 'pronunciation/ke/key.mp3',
      mimeType: 'audio/mpeg',
      byteSize: 3,
      sha256: 'sha',
      createdAt: createdAt,
      lastUsedAt: createdAt,
    );

    expect(record.cacheKey, 'key');
    expect(record.relativePath, 'pronunciation/ke/key.mp3');
  });
}
