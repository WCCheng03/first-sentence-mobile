import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';

void main() {
  test('chat and practice bind the first llm snapshot atomically', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final root = await Directory.systemTemp.createTemp('cloud-binding-');
    addTearDown(() async {
      await db.close();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final files = LocalAiFileStore(root);
    final chats = LocalSessionRepository(
      db,
      files,
      VoiceAssetRepository(db, files),
    );
    final now = DateTime.utc(2026, 12, 9);
    await db
        .into(db.chatSessions)
        .insert(
          ChatSessionsCompanion.insert(
            id: 'chat-a',
            spaceId: 'guest',
            title: 'A',
            mode: 'general',
            voiceSnapshotJson: '{}',
            autoPlay: false,
            status: 'active',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db
        .into(db.sentencePracticeSessions)
        .insert(
          SentencePracticeSessionsCompanion.insert(
            id: 'practice-a',
            languageCode: 'en',
            languageName: 'English',
            exerciseMode: 'sentence',
            difficulty: 'A1',
            contentSource: 'aiFallback',
            questionCount: 1,
            createdAt: now,
            updatedAt: now,
          ),
        );

    final first = _snapshot('first');
    final second = _snapshot('second');
    expect(
      (await chats.bindLlmIfAbsent(SpaceId.guest(), 'chat-a', first)).modelName,
      'model-first',
    );
    expect(
      (await chats.bindLlmIfAbsent(
        SpaceId.guest(),
        'chat-a',
        second,
      )).modelName,
      'model-first',
    );
    expect(
      (await chats.getSession(SpaceId.guest(), 'chat-a'))!.llmSnapshot!.ref.id,
      'llm-first',
    );

    final practices = SentencePracticeRepository(db);
    expect(
      (await practices.bindLlmIfAbsent(
        SpaceId.guest(),
        'practice-a',
        first,
      )).modelName,
      'model-first',
    );
    expect(
      (await practices.bindLlmIfAbsent(
        SpaceId.guest(),
        'practice-a',
        second,
      )).modelName,
      'model-first',
    );
    expect(
      (await practices.loadSession('practice-a'))!.session.llmSnapshot!.ref.id,
      'llm-first',
    );
  });
  test(
    'switching the active llm affects new chats but not existing chats',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final root = await Directory.systemTemp.createTemp('cloud-switch-');
      addTearDown(() async {
        await db.close();
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      });
      final files = LocalAiFileStore(root);
      final chats = LocalSessionRepository(
        db,
        files,
        VoiceAssetRepository(db, files),
      );
      final configs = CloudConfigRepository(
        db,
        now: () => DateTime.utc(2026, 12, 9),
      );
      final first = await configs.save(_snapshot('first').toConfigForTest());
      final second = await configs.save(_snapshot('second').toConfigForTest());
      await configs.activate(first.ref);
      final firstSnapshot = CloudEngineSnapshot.fromConfig(
        (await configs.active(SpaceId.guest(), AiModality.llm))!,
      );
      final now = DateTime.utc(2026, 12, 9);
      for (final id in ['chat-a', 'chat-b']) {
        await db
            .into(db.chatSessions)
            .insert(
              ChatSessionsCompanion.insert(
                id: id,
                spaceId: 'guest',
                title: id,
                mode: 'general',
                voiceSnapshotJson: '{}',
                autoPlay: false,
                status: 'active',
                createdAt: now,
                updatedAt: now,
              ),
            );
      }

      await chats.bindLlmIfAbsent(SpaceId.guest(), 'chat-a', firstSnapshot);
      await configs.activate(second.ref);
      final secondSnapshot = CloudEngineSnapshot.fromConfig(
        (await configs.active(SpaceId.guest(), AiModality.llm))!,
      );
      await chats.bindLlmIfAbsent(SpaceId.guest(), 'chat-b', secondSnapshot);

      expect(
        (await chats.getSession(
          SpaceId.guest(),
          'chat-a',
        ))!.llmSnapshot!.modelName,
        'model-first',
      );
      expect(
        (await chats.getSession(
          SpaceId.guest(),
          'chat-b',
        ))!.llmSnapshot!.modelName,
        'model-second',
      );
    },
  );
}

CloudEngineSnapshot _snapshot(String id) => CloudEngineSnapshot.fromConfig(
  CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.llm,
      id: 'llm-$id',
    ),
    adapterType: CloudAdapterType.openAiChatCompletions,
    displayName: 'Profile $id',
    endpoint: const CloudEndpoint(
      baseUrl: 'https://llm.example.com/v1',
      path: 'chat/completions',
    ),
    modelName: 'model-$id',
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
  ),
);

extension on CloudEngineSnapshot {
  CloudProviderConfig toConfigForTest() => CloudProviderConfig(
    ref: ref,
    adapterType: adapterType,
    displayName: displayName,
    endpoint: endpoint,
    modelName: modelName,
    auth: auth,
    extraParams: extraParams,
  );
}
