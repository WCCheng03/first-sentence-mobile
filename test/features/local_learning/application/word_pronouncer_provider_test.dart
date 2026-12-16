import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/tts_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/tts_usage_defaults_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_usage_defaults.dart';
import 'package:first_sentence_mobile/features/local_learning/application/mimo_word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';

void main() {
  test(
    'word pronouncer uses the pronunciation default when chat differs',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final cloudConfigs = CloudConfigRepository(db);
      await cloudConfigs.ensureBuiltIns(SpaceId.guest());
      final defaults = TtsUsageDefaultsRepository(db);
      await defaults.write(
        SpaceId.guest(),
        CloudTtsUsage.chat,
        CloudAdapterType.fishTts,
      );
      await defaults.write(
        SpaceId.guest(),
        CloudTtsUsage.pronunciation,
        CloudAdapterType.mimoTts,
      );
      await FishTtsSettingsRepository(
        db,
      ).save(SpaceId.guest(), const FishTtsSettings(model: FishTtsModel.s3Pro));
      final root = await Directory.systemTemp.createTemp(
        'pronunciation-provider-',
      );
      final tts = _FakeTts();
      final player = _FakePlayer();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          pronunciationFileRootProvider.overrideWithValue(root),
          pronunciationTtsProvider.overrideWithValue(tts),
          wordAudioPlayerProvider.overrideWithValue(player),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      });

      final pronouncer = container.read(wordPronouncerProvider);
      expect(pronouncer, isA<MimoWordPronouncer>());
      final result = await pronouncer.speak('study', languageCode: 'en');
      expect(result.status, WordPronunciationStatus.played);
      expect(tts.contexts.single.provider, TtsProviderKind.mimo);
      expect(
        container.read(pronunciationAudioFileStoreProvider),
        same(container.read(pronunciationAudioFileStoreProvider)),
      );
      expect(
        container.read(pronunciationAudioRepositoryProvider),
        same(container.read(pronunciationAudioRepositoryProvider)),
      );
    },
  );

  test('pronunciation selection is cached within a session', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final cloudConfigs = CloudConfigRepository(db);
    await cloudConfigs.ensureBuiltIns(SpaceId.guest());
    final defaults = TtsUsageDefaultsRepository(db);
    await defaults.write(
      SpaceId.guest(),
      CloudTtsUsage.pronunciation,
      CloudAdapterType.mimoTts,
    );
    final root = await Directory.systemTemp.createTemp(
      'pronunciation-selection-',
    );
    final tts = _FakeTts();
    final player = _FakePlayer();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        pronunciationFileRootProvider.overrideWithValue(root),
        pronunciationTtsProvider.overrideWithValue(tts),
        wordAudioPlayerProvider.overrideWithValue(player),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    final pronouncer = container.read(wordPronouncerProvider);
    final first = await pronouncer.speak('study', languageCode: 'en');
    final second = await pronouncer.speak('travel', languageCode: 'en');

    expect(first.status, WordPronunciationStatus.played);
    expect(second.status, WordPronunciationStatus.played);
    expect(tts.contexts, hasLength(2));
    expect(tts.contexts[0].engineSnapshot?.ref.id, 'builtin-mimo-tts');
  });

  test('chat TTS providers ignore the pronunciation default', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final cloudConfigs = CloudConfigRepository(db);
    await cloudConfigs.ensureBuiltIns(SpaceId.guest());
    final defaults = TtsUsageDefaultsRepository(db);
    await defaults.write(
      SpaceId.guest(),
      CloudTtsUsage.chat,
      CloudAdapterType.fishTts,
    );
    await defaults.write(
      SpaceId.guest(),
      CloudTtsUsage.pronunciation,
      CloudAdapterType.mimoTts,
    );
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    final config = await container.read(
      cloudChatTtsConfigProvider(SpaceId.guest()).future,
    );
    final snapshot = await container.read(
      cloudChatTtsSnapshotProvider(SpaceId.guest()).future,
    );

    expect(config?.adapterType, CloudAdapterType.fishTts);
    expect(snapshot?.adapterType, CloudAdapterType.fishTts);
  });
}

class _FakeTts implements TtsSynthesizer {
  final List<TtsExecutionContext> contexts = [];

  @override
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    contexts.add(context);
    return Uint8List.fromList([1, 2, 3]);
  }
}

class _FakePlayer implements WordAudioPlayer {
  @override
  Future<void> playFile(String path) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}
