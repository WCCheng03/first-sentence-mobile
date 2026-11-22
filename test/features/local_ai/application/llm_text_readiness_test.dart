import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

final SpaceId _space = SpaceId.guest();

LlmProfileInput _input() {
  return const LlmProfileInput(
    displayName: '测试模型',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'https://example.com',
    endpointPath: 'v1/chat/completions',
    modelId: 'test-model',
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
  );
}

void main() {
  late AppDatabase db;
  late MemorySecureValueStore store;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = MemorySecureValueStore();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValueStoreProvider.overrideWithValue(store),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('missing active profile reports missingProfile', () async {
    final result = await container.read(
      llmTextReadinessProvider(_space).future,
    );

    expect(result, LlmTextReadiness.missingProfile);
  });

  test('active profile without key reports missingKey', () async {
    await container
        .read(llmProviderRepositoryProvider)
        .createProfile(_space, _input());

    final result = await container.read(
      llmTextReadinessProvider(_space).future,
    );

    expect(result, LlmTextReadiness.missingKey);
  });

  test('active profile with key reports ready', () async {
    final profile = await container
        .read(llmProviderRepositoryProvider)
        .createProfile(_space, _input());
    await container
        .read(llmProviderKeyStoreProvider)
        .write(_space, profile.id, 'secret-key');

    final result = await container.read(
      llmTextReadinessProvider(_space).future,
    );

    expect(result, LlmTextReadiness.ready);
  });

  test('secure key read failure reports unreadable', () async {
    await container
        .read(llmProviderRepositoryProvider)
        .createProfile(_space, _input());
    store.failReads = true;

    final result = await container.read(
      llmTextReadinessProvider(_space).future,
    );

    expect(result, LlmTextReadiness.unreadable);
  });
}
