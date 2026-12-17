import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_model_catalog.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/llm_profile_editor_sheet.dart';

import '../../../support/local_ai_fakes.dart';

class _StaticModelCatalog implements LlmModelCatalog {
  const _StaticModelCatalog();

  @override
  Future<List<String>> fetchModels({
    required LlmProfileInput input,
    required String apiKey,
  }) async {
    return const ['model-a'];
  }
}

void main() {
  late AppDatabase db;
  late MemorySecureValueStore secure;
  late ProviderContainer container;

  Future<void> pumpScreen(
    WidgetTester tester, {
    Future<void> Function(AppDatabase database)? seed,
  }) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    db = AppDatabase.forTesting(NativeDatabase.memory());
    if (seed != null) {
      await seed(db);
    }
    secure = MemorySecureValueStore();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValueStoreProvider.overrideWithValue(secure),
        llmModelCatalogProvider.overrideWithValue(const _StaticModelCatalog()),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const LlmProviderSettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('text settings expose drafts and hide connection tests', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('llm-save-draft')), findsOneWidget);
    expect(find.byKey(const Key('llm-save')), findsOneWidget);
    expect(find.byKey(const Key('llm-test')), findsNothing);
    expect(find.text('测试连接'), findsNothing);
  });

  testWidgets('API key comes before fetching a model', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();

    final apiKeyTop = tester
        .getTopLeft(find.byKey(const Key('llm-api-key')))
        .dy;
    final fetchTop = tester
        .getTopLeft(find.byKey(const Key('llm-fetch-models')))
        .dy;
    final modelTop = tester.getTopLeft(find.byKey(const Key('llm-model'))).dy;

    expect(apiKeyTop, lessThan(fetchTop));
    expect(fetchTop, lessThan(modelTop));

    await tester.enterText(find.byKey(const Key('llm-api-key')), 'sk-test-key');
    await tester.tap(find.byKey(const Key('llm-fetch-models')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('llm-model-option-model-a')));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-model')))
          .controller
          ?.text,
      'model-a',
    );
  });

  testWidgets('incomplete draft saves without activation or network', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('llm-name')), 'Draft only');
    await tester.enterText(find.byKey(const Key('llm-base-url')), '');
    await tester.enterText(find.byKey(const Key('llm-model')), '');

    final saveDraft = find.byKey(const Key('llm-save-draft'));
    await tester.ensureVisible(saveDraft);
    await tester.tap(saveDraft);
    await tester.pumpAndSettle();

    final profiles = await LlmProviderRepository(db)
        .listProfiles(SpaceId.guest());
    final draft = profiles.singleWhere(
      (profile) => profile.displayName == 'Draft only',
    );
    expect(draft.isReady, isFalse);
    expect(secure.values.keys.where((key) => key.contains('llm')), isEmpty);
    expect(
      (await LlmProviderRepository(db).activeProfile(SpaceId.guest()))?.id,
      CloudBuiltInConfigs.mimoLlmId,
    );
  });

  testWidgets('text HTTP keeps the cleartext warning', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'http://localhost:8080/v1',
    );
    await tester.pump();

    expect(find.text(CleartextHttpWarning.message), findsOneWidget);
  });

  testWidgets('text cards show default only on the active profile', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      seed: (database) async {
        final repository = LlmProviderRepository(database);
        await repository.createProfile(
          SpaceId.guest(),
          const LlmProfileInput(
            displayName: 'Default text',
            protocol: LlmProtocol.openAiChatCompletions,
            baseUrl: 'https://text.example.com/v1',
            endpointPath: 'chat/completions',
            modelId: 'model-a',
            authHeaderName: 'Authorization',
            authValueTemplate: 'Bearer {{apiKey}}',
          ),
        );
        await repository.createProfile(
          SpaceId.guest(),
          const LlmProfileInput(
            displayName: 'Backup text',
            protocol: LlmProtocol.openAiChatCompletions,
            baseUrl: 'https://backup.example.com/v1',
            endpointPath: 'chat/completions',
            modelId: 'model-b',
            authHeaderName: 'Authorization',
            authValueTemplate: 'Bearer {{apiKey}}',
          ),
        );
      },
    );

    expect(find.text('默认'), findsOneWidget);
    expect(find.text('可用'), findsNothing);
    expect(find.text('设为默认'), findsNWidgets(2));
    expect(find.text('设为当前'), findsNothing);
    expect(find.text('清除 Key'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'llm-profile-clear-key-',
            ),
      ),
      findsNothing,
    );
  });

  testWidgets('selecting OpenAI Responses applies its preset', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('llm-protocol')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI Responses').last);
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-base-url')))
          .controller
          ?.text,
      'https://api.openai.com/v1',
    );
    await tester.ensureVisible(find.byKey(const Key('llm-advanced-settings')));
    await tester.tap(find.byKey(const Key('llm-advanced-settings')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-endpoint-path')))
          .controller
          ?.text,
      'responses',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-auth-template')))
          .controller
          ?.text,
      'Bearer {{apiKey}}',
    );
    expect(find.byKey(const Key('llm-anthropic-version')), findsNothing);
    expect(
      tester.widget<TextField>(find.byKey(const Key('llm-max-tokens'))).enabled,
      isFalse,
    );
  });

  test('unknown notices are still styled as errors', () {
    expect(
      llmStatusLine(const LlmSettingsState().copyWith(notice: '配置失败'))?.isError,
      isTrue,
    );
    expect(
      llmStatusLine(const LlmSettingsState().copyWith(notice: '草稿已保存'))
          ?.isError,
      isFalse,
    );
  });

  test('isMimoTextBaseUrl recognizes the MiMo endpoint', () {
    expect(isMimoTextBaseUrl('https://api.xiaomimimo.com/v1'), isTrue);
    expect(isMimoTextBaseUrl('https://api.xiaomimimo.com/v1/'), isTrue);
    expect(isMimoTextBaseUrl(' HTTPS://API.XIAOMIMIMO.COM/v1 '), isTrue);
    expect(isMimoTextBaseUrl('https://api.xiaomimimo.com/v2'), isFalse);
    expect(isMimoTextBaseUrl('https://api.openai.com/v1'), isFalse);
    expect(isMimoTextBaseUrl(''), isFalse);
  });

  testWidgets('auto-created MiMo card fills the key and picks a model', (
    tester,
  ) async {
    await pumpScreen(tester);

    expect(
      find.byKey(Key('llm-profile-${CloudBuiltInConfigs.mimoLlmId}')),
      findsOneWidget,
    );
    expect(find.text('MiMo'), findsOneWidget);
    expect(
      find.text('openai_chat_completions · mimo-v2.6-flash'),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(Key('llm-edit-${CloudBuiltInConfigs.mimoLlmId}')),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-base-url')))
          .controller
          ?.text,
      'https://api.xiaomimimo.com/v1',
    );
    expect(find.byKey(const Key('llm-model')), findsNothing);
    expect(find.byKey(const Key('llm-fetch-models')), findsNothing);
    expect(find.byKey(const Key('llm-mimo-model')), findsOneWidget);
    expect(find.text('mimo-v2.6-flash'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('llm-api-key')),
      'sk-mimo-test',
    );
    await tester.tap(find.byKey(const Key('llm-mimo-model')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('mimo-v2.6-pro').last);
    await tester.pumpAndSettle();

    final save = find.byKey(const Key('llm-save'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    final repo = LlmProviderRepository(db);
    final saved = await repo.findProfile(
      SpaceId.guest(),
      CloudBuiltInConfigs.mimoLlmId,
    );
    expect(saved?.modelId, 'mimo-v2.6-pro');
    expect(
      (await repo.activeProfile(SpaceId.guest()))?.id,
      CloudBuiltInConfigs.mimoLlmId,
    );
    expect(
      await LlmProviderKeyStore(secure)
          .read(SpaceId.guest(), CloudBuiltInConfigs.mimoLlmId),
      'sk-mimo-test',
    );
  });

  testWidgets('changing the base URL toggles the MiMo model dropdown', (
    tester,
  ) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const Key('settings-text-add')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('llm-model')), findsOneWidget);
    expect(find.byKey(const Key('llm-fetch-models')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'https://api.xiaomimimo.com/v1',
    );
    await tester.pump();
    expect(find.byKey(const Key('llm-mimo-model')), findsOneWidget);
    expect(find.byKey(const Key('llm-model')), findsNothing);
    expect(find.byKey(const Key('llm-fetch-models')), findsNothing);

    await tester.tap(find.byKey(const Key('llm-mimo-model')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('mimo-v2.6-pro').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'https://api.openai.com/v1',
    );
    await tester.pump();
    expect(find.byKey(const Key('llm-model')), findsOneWidget);
    expect(find.byKey(const Key('llm-fetch-models')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-model')))
          .controller
          ?.text,
      'mimo-v2.6-pro',
    );
  });

  testWidgets('MiMo dropdown keeps a model id outside the documented list', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      seed: (database) async {
        await LlmProviderRepository(database).createProfile(
          SpaceId.guest(),
          const LlmProfileInput(
            displayName: 'Custom MiMo',
            protocol: LlmProtocol.openAiChatCompletions,
            baseUrl: 'https://api.xiaomimimo.com/v1',
            endpointPath: 'chat/completions',
            modelId: 'mimo-v2.5',
            authHeaderName: 'Authorization',
            authValueTemplate: 'Bearer {{apiKey}}',
          ),
          id: 'custom-mimo',
        );
      },
    );

    await tester.tap(find.byKey(const Key('llm-edit-custom-mimo')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('llm-mimo-model')), findsOneWidget);
    expect(find.text('mimo-v2.5'), findsOneWidget);
  });
}
