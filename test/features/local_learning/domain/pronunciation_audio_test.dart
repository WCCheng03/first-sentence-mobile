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

  test('director prompt does not repeat the default reading head', () {
    expect(pronunciationDirectorPrompt, isNot(contains('请清晰')));
    expect(pronunciationVoiceStyle.instruction, startsWith('请自然、清晰地朗读。'));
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

  test('cache key ignores display name, config id and auth template', () {
    final fish = CloudEngineSnapshot.fromConfig(
      CloudBuiltInConfigs.fishTts(SpaceId.guest())
          .copyWith(extraParams: const {'defaultVoiceId': 'fish-voice'}),
    );
    final renamed = CloudEngineSnapshot.fromConfig(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()).copyWith(
        ref: CloudConfigRef(
          space: SpaceId.guest(),
          modality: AiModality.tts,
          id: 'renamed-config',
        ),
        displayName: '另一个名字',
        auth: const CloudAuthConfig.header(
          headerName: 'X-Custom-Auth',
          valueTemplate: 'Token {{apiKey}}',
        ),
        extraParams: const {'defaultVoiceId': 'fish-voice'},
      ),
    );

    expect(
      pronunciationCacheKey(
        text: 'study',
        languageCode: 'en',
        voiceId: 'fish-voice',
        snapshot: fish,
      ),
      pronunciationCacheKey(
        text: 'study',
        languageCode: 'en',
        voiceId: 'fish-voice',
        snapshot: renamed,
      ),
    );
    expect(
      pronunciationVoiceFingerprint(voiceId: 'fish-voice', snapshot: fish),
      pronunciationVoiceFingerprint(voiceId: 'fish-voice', snapshot: renamed),
    );
  });

  test('cache key changes with provider-visible model and endpoint', () {
    final base = CloudEngineSnapshot.fromConfig(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()),
    );
    final otherModel = CloudEngineSnapshot.fromConfig(
      CloudBuiltInConfigs.fishTts(SpaceId.guest(), modelName: 's3-pro-free'),
    );
    final otherEndpoint = CloudEngineSnapshot.fromConfig(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()).copyWith(
        endpoint: const CloudEndpoint(
          baseUrl: 'https://proxy.example.com',
          path: 'v1/tts',
        ),
      ),
    );

    String key(CloudEngineSnapshot snapshot) => pronunciationCacheKey(
      text: 'study',
      languageCode: 'en',
      voiceId: 'fish-voice',
      snapshot: snapshot,
    );

    expect(key(otherModel), isNot(key(base)));
    expect(key(otherEndpoint), isNot(key(base)));
  });

  test('cache key isolates non-guest spaces only', () {
    final guest = pronunciationCacheKey(
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
      space: SpaceId.guest(),
    );
    final legacyNoSpace = pronunciationCacheKey(
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
    );
    final user = pronunciationCacheKey(
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
      space: SpaceId.forUser(1),
    );
    final otherUser = pronunciationCacheKey(
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
      space: SpaceId.forUser(2),
    );

    expect(guest, legacyNoSpace);
    expect(user, isNot(guest));
    expect(user, isNot(otherUser));
  });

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
