import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_learning/application/mimo_word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';

void main() {
  test('word pronouncer provider wires one shared cache stack', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final root = await Directory.systemTemp.createTemp(
      'pronunciation-provider-',
    );
    final tts = _FakeTts();
    final keyStore = MimoKeyStore(_FakeSecureStore());
    final player = _FakePlayer();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        pronunciationFileRootProvider.overrideWithValue(root),
        pronunciationTtsProvider.overrideWithValue(tts),
        pronunciationKeyStoreProvider.overrideWithValue(keyStore),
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
    expect(
      container.read(pronunciationAudioFileStoreProvider),
      same(container.read(pronunciationAudioFileStoreProvider)),
    );
    expect(
      container.read(pronunciationAudioRepositoryProvider),
      same(container.read(pronunciationAudioRepositoryProvider)),
    );
  });
}

class _FakeTts implements TtsSynthesizer {
  @override
  Future<Uint8List> synthesize({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    required String directorPrompt,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    return Uint8List.fromList([1, 2, 3]);
  }
}

class _FakeSecureStore implements SecureValueStore {
  String? value;

  @override
  Future<void> delete(String key) async {
    value = null;
  }

  @override
  Future<String?> read(String key) async => value;

  @override
  Future<void> write(String key, String value) async {
    this.value = value;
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
