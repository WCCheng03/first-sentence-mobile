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
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/mimo_word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';

void main() {
  test(
    'word pronouncer provider uses MiMo and one shared cache stack',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final cloudConfigs = CloudConfigRepository(db);
      final mimoTts = await cloudConfigs.save(
        CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
      );
      await cloudConfigs.activate(mimoTts.ref);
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
