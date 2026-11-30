import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_connection_tester.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_model_catalog.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/llm_profile_editor_sheet.dart';

import '../../../support/local_ai_fakes.dart';

late app_db.AppDatabase db;
late LlmProviderRepository repo;
late LlmProviderKeyStore keyStore;
late MimoKeyStore voiceKeyStore;
late MemorySecureValueStore secure;
late ProviderContainer container;
late RecordingConnectionTester connectionTester;
late RecordingModelCatalog modelCatalog;

Future<void> pumpSettings(WidgetTester tester, {String? voiceKey}) async {
  // The editor sheet is taller than a phone screen, so the tests run on a tall
  // surface and keep every field hit-testable.
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  secure = MemorySecureValueStore();
  repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 10, 24, 12));
  keyStore = LlmProviderKeyStore(secure);
  voiceKeyStore = MimoKeyStore(secure);
  if (voiceKey != null) {
    await voiceKeyStore.write(SpaceId.guest(), voiceKey);
  }
  connectionTester = RecordingConnectionTester();
  modelCatalog = RecordingModelCatalog();
  container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      secureValueStoreProvider.overrideWithValue(secure),
      llmConnectionTesterProvider.overrideWithValue(connectionTester),
      llmModelCatalogProvider.overrideWithValue(modelCatalog),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(),
        home: LlmProviderSettingsScreen(space: SpaceId.guest()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<LlmProfile> seedProfile(
  WidgetTester tester, {
  String? key,
  String name = 'OpenAI',
}) async {
  final profile = await repo.createProfile(
    SpaceId.guest(),
    LlmProfileInput(
      displayName: name,
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'https://api.openai.com/v1',
      endpointPath: 'chat/completions',
      modelId: 'model-x',
      authHeaderName: 'Authorization',
      authValueTemplate: 'Bearer {{apiKey}}',
    ),
  );
  if (key != null) {
    await keyStore.write(SpaceId.guest(), profile.id, key);
  }
  await container
      .read(llmSettingsControllerProvider(SpaceId.guest()).notifier)
      .load();
  await tester.pumpAndSettle();
  return profile;
}

Future<void> openAddProfile(WidgetTester tester) async {
  await tester.tap(find.text('添加模型'));
  await tester.pumpAndSettle();
}

Future<void> openEdit(WidgetTester tester, String profileId) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(ValueKey('llm-profile-$profileId')),
      matching: find.text('编辑'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> fillProfile(
  WidgetTester tester, {
  required String name,
  required String model,
  String? apiKey = 'test-key',
}) async {
  await tester.enterText(find.byKey(const Key('llm-name')), name);
  await tester.enterText(find.byKey(const Key('llm-model')), model);
  if (apiKey != null) {
    await tester.enterText(find.byKey(const Key('llm-api-key')), apiKey);
  }
}

Future<void> openAdvancedSettings(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('llm-advanced-settings')));
  await tester.pumpAndSettle();
}

Future<void> _openProfileMenu(WidgetTester tester, String profileId) async {
  await tester.tap(find.byKey(Key('llm-profile-more-$profileId')));
  await tester.pumpAndSettle();
}

Future<void> deleteActiveProfile(WidgetTester tester) async {
  final profile = await repo.activeProfile(SpaceId.guest());
  await _openProfileMenu(tester, profile!.id);
  await tester.tap(find.byKey(Key('llm-profile-delete-${profile.id}')));
  await tester.pumpAndSettle();
  final tokens = tester.element(find.byType(AlertDialog)).tokens;
  final confirm = tester.widget<FilledButton>(
    find.widgetWithText(FilledButton, '删除'),
  );
  expect(confirm.style?.backgroundColor?.resolve(<WidgetState>{}), tokens.red);
  await tester.tap(find.text('删除'));
  await tester.pumpAndSettle();
}

/// Everything a user could read on screen: rendered text, input decoration
/// strings (label, hint, helper, error) and the text sitting inside every
/// editable field. A prefilled key field or a key echoed into a hint must not
/// be able to hide from this helper.
String visibleText(WidgetTester tester) {
  final parts = <String>[];
  for (final text in tester.widgetList<Text>(find.byType(Text))) {
    parts.add(text.data ?? text.textSpan?.toPlainText() ?? '');
  }
  for (final decorator in tester.widgetList<InputDecorator>(
    find.byType(InputDecorator),
  )) {
    final decoration = decorator.decoration;
    parts.addAll([
      decoration.labelText ?? '',
      decoration.hintText ?? '',
      decoration.helperText ?? '',
      decoration.errorText ?? '',
    ]);
  }
  for (final field in tester.widgetList<TextField>(find.byType(TextField))) {
    parts.add(field.controller?.text ?? '');
  }
  return parts.join('\n');
}

String keyFieldText(WidgetTester tester) {
  return tester
          .widget<TextField>(find.byKey(const Key('llm-api-key')))
          .controller
          ?.text ??
      '';
}

String? keyFieldHint(WidgetTester tester) {
  return tester
      .widget<InputDecorator>(
        find.descendant(
          of: find.byKey(const Key('llm-api-key')),
          matching: find.byType(InputDecorator),
        ),
      )
      .decoration
      .hintText;
}

Future<void> _openVoiceTab(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('settings-tab-voice')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('text tab shows model profiles and add action', (tester) async {
    await pumpSettings(tester);

    expect(find.text('添加模型'), findsOneWidget);
    expect(find.byKey(const Key('settings-tab-text')), findsOneWidget);
    expect(find.byKey(const Key('voice-api-key')), findsNothing);
  });

  testWidgets('voice tab shows MiMo key controls', (tester) async {
    await pumpSettings(tester);
    await _openVoiceTab(tester);

    expect(find.byKey(const Key('voice-api-key')), findsOneWidget);
    expect(find.byKey(const Key('voice-save')), findsOneWidget);
  });

  testWidgets('voice key draft survives tab switching', (tester) async {
    await pumpSettings(tester);
    await _openVoiceTab(tester);
    await tester.enterText(find.byKey(const Key('voice-api-key')), 'draft-key');
    await tester.tap(find.byKey(const Key('settings-tab-text')));
    await tester.pumpAndSettle();
    await _openVoiceTab(tester);

    expect(
      tester
          .widget<TextField>(find.byKey(const Key('voice-api-key')))
          .controller
          ?.text,
      'draft-key',
    );
  });

  testWidgets('active profile keeps edit and test visible', (tester) async {
    await pumpSettings(tester);
    final profile = await seedProfile(tester);

    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('测试连接'), findsOneWidget);
    await _openProfileMenu(tester, profile.id);
    expect(
      find.byKey(Key('llm-profile-clear-key-${profile.id}')),
      findsOneWidget,
    );
    expect(find.byKey(Key('llm-profile-delete-${profile.id}')), findsOneWidget);
  });

  testWidgets('inactive profile keeps set-current and edit visible', (
    tester,
  ) async {
    await pumpSettings(tester);
    final active = await seedProfile(tester);
    final inactive = await repo.createProfile(
      SpaceId.guest(),
      const LlmProfileInput(
        displayName: 'Inactive',
        protocol: LlmProtocol.openAiChatCompletions,
        baseUrl: 'https://example.com',
        endpointPath: 'v1/chat/completions',
        modelId: 'inactive-model',
        authHeaderName: 'Authorization',
        authValueTemplate: 'Bearer {{apiKey}}',
      ),
    );

    await container
        .read(llmSettingsControllerProvider(SpaceId.guest()).notifier)
        .load();
    await tester.pumpAndSettle();

    expect(find.text('设为当前'), findsOneWidget);
    expect(find.text('编辑'), findsNWidgets(2));
    await _openProfileMenu(tester, inactive.id);
    expect(find.byKey(Key('llm-profile-test-${inactive.id}')), findsOneWidget);
    expect(
      find.byKey(Key('llm-profile-clear-key-${inactive.id}')),
      findsOneWidget,
    );
    expect(
      find.byKey(Key('llm-profile-delete-${inactive.id}')),
      findsOneWidget,
    );
    expect(active.id, isNot(inactive.id));
  });

  testWidgets('empty state offers add model and separate voice key', (
    tester,
  ) async {
    await pumpSettings(tester);

    expect(find.text('文本模型'), findsWidgets);
    expect(find.text('添加模型'), findsOneWidget);
    expect(find.text('未选择模型'), findsOneWidget);
  });

  testWidgets('adds a profile, marks it active and clears api key field', (
    tester,
  ) async {
    await pumpSettings(tester);

    await openAddProfile(tester);
    await fillProfile(
      tester,
      name: 'OpenAI',
      model: 'model-x',
      apiKey: 'secret',
    );
    await tester.tap(find.byKey(const Key('llm-save')));
    await tester.pumpAndSettle();

    final active = await repo.activeProfile(SpaceId.guest());
    expect(active, isNotNull);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('secret'), findsNothing);
    expect(await keyStore.read(SpaceId.guest(), active!.id), 'secret');
  });

  testWidgets('stored keys reveal the original values only on request', (
    tester,
  ) async {
    await pumpSettings(tester, voiceKey: 'voice-secret');
    final profile = await seedProfile(tester, key: 'text-secret');
    await openEdit(tester, profile.id);

    expect(keyFieldText(tester), '••••••••••••');
    await tester.tap(find.byTooltip('显示 API Key'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-api-key')))
          .controller
          ?.text,
      'text-secret',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-api-key')))
          .obscureText,
      isFalse,
    );
    expect(visibleText(tester), contains('text-secret'));

    await tester.tap(find.byTooltip('隐藏 API Key'));
    await tester.pump();
    expect(keyFieldText(tester), '••••••••••••');
    expect(visibleText(tester), isNot(contains('text-secret')));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    await _openVoiceTab(tester);

    final voiceField = find.byKey(const Key('voice-api-key'));
    expect(
      tester.widget<TextField>(voiceField).controller?.text,
      '••••••••••••',
    );
    await tester.tap(find.byTooltip('显示 Key'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(voiceField).controller?.text,
      'voice-secret',
    );
    expect(tester.widget<TextField>(voiceField).obscureText, isFalse);
    expect(visibleText(tester), contains('voice-secret'));

    await tester.tap(find.byTooltip('隐藏 Key'));
    await tester.pump();
    expect(
      tester.widget<TextField>(voiceField).controller?.text,
      '••••••••••••',
    );
    expect(visibleText(tester), isNot(contains('voice-secret')));
  });

  testWidgets('text and voice keys toggle visibility', (tester) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await tester.enterText(find.byKey(const Key('llm-api-key')), 'secret');
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-api-key')))
          .obscureText,
      isTrue,
    );

    await tester.tap(find.byTooltip('显示 API Key'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-api-key')))
          .obscureText,
      isFalse,
    );

    await tester.tap(find.byTooltip('隐藏 API Key'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-api-key')))
          .obscureText,
      isTrue,
    );

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await _openVoiceTab(tester);
    await tester.enterText(
      find.byKey(const Key('voice-api-key')),
      'voice-secret',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('voice-api-key')))
          .obscureText,
      isTrue,
    );

    await tester.tap(find.byTooltip('显示 Key'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('voice-api-key')))
          .obscureText,
      isFalse,
    );

    await tester.tap(find.byTooltip('隐藏 Key'));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('voice-api-key')))
          .obscureText,
      isTrue,
    );
  });

  testWidgets('api key is required before saving a new profile', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await tester.enterText(find.byKey(const Key('llm-name')), 'OpenAI');
    await tester.enterText(find.byKey(const Key('llm-model')), 'model-x');
    await tester.tap(find.byKey(const Key('llm-save')));
    await tester.pumpAndSettle();

    expect(find.text('请输入 API Key'), findsOneWidget);
    expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
  });

  testWidgets('literal auth values are rejected before the profile is saved', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await fillProfile(tester, name: 'Unsafe', model: 'model-x');
    await openAdvancedSettings(tester);
    await tester.enterText(
      find.byKey(const Key('llm-auth-header')),
      'x-api-key',
    );
    await tester.enterText(
      find.byKey(const Key('llm-auth-template')),
      'literal-secret',
    );

    await tester.tap(find.byKey(const Key('llm-save')));
    await tester.pumpAndSettle();

    expect(find.textContaining('{{apiKey}}'), findsWidgets);
    expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
  });

  testWidgets('advanced settings stay collapsed until requested', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openAddProfile(tester);

    expect(find.byKey(const Key('llm-endpoint-path')), findsNothing);
    await openAdvancedSettings(tester);
    expect(find.byKey(const Key('llm-endpoint-path')), findsOneWidget);
  });

  testWidgets('fetches models from the server and fills the selection', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await tester.enterText(find.byKey(const Key('llm-name')), 'OpenAI');
    await tester.enterText(find.byKey(const Key('llm-api-key')), 'secret');
    final fetchButton = find.byKey(const Key('llm-fetch-models'));
    await tester.ensureVisible(fetchButton);
    await tester.tap(fetchButton);
    await tester.pumpAndSettle();

    expect(find.text('选择模型'), findsOneWidget);
    expect(modelCatalog.calls, 1);
    expect(modelCatalog.lastApiKey, 'secret');

    await tester.tap(find.byKey(const Key('llm-model-option-model-y')));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<TextField>(find.byKey(const Key('llm-model')))
          .controller
          ?.text,
      'model-y',
    );
  });

  testWidgets(
    'editing shows a masked stored key, preserves it and never prints it',
    (tester) async {
      await pumpSettings(tester);
      final profile = await seedProfile(tester, key: 'old-secret');

      await openEdit(tester, profile.id);

      // The form shows a fixed mask, never the stored key itself. Keeping the
      // mask leaves the secure-storage value untouched.
      expect(keyFieldText(tester), '••••••••••••');
      expect(keyFieldHint(tester), '输入 API Key');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-api-key')))
            .obscureText,
        isTrue,
      );
      expect(visibleText(tester), isNot(contains('old-secret')));

      await tester.enterText(find.byKey(const Key('llm-model')), 'new-model');
      await tester.tap(find.byKey(const Key('llm-save')));
      await tester.pumpAndSettle();

      expect(await keyStore.read(SpaceId.guest(), profile.id), 'old-secret');
      expect(visibleText(tester), isNot(contains('old-secret')));
      expect(
        (await repo.findProfile(SpaceId.guest(), profile.id))?.modelId,
        'new-model',
      );
    },
  );

  testWidgets('delete active profile leaves no active provider', (
    tester,
  ) async {
    await pumpSettings(tester);
    await seedProfile(tester);

    await deleteActiveProfile(tester);

    expect(await repo.activeProfile(SpaceId.guest()), isNull);
    expect(find.text('未选择模型'), findsOneWidget);
  });

  testWidgets('voice key save is independent from text active profile', (
    tester,
  ) async {
    await pumpSettings(tester);
    final profile = await seedProfile(tester);
    await _openVoiceTab(tester);

    await tester.enterText(find.byKey(const Key('voice-api-key')), 'voice-key');
    await tester.tap(find.byKey(const Key('voice-save')));
    await tester.pumpAndSettle();

    expect((await repo.activeProfile(SpaceId.guest()))?.id, profile.id);
    expect(await voiceKeyStore.read(SpaceId.guest()), 'voice-key');
  });

  testWidgets('test connection shows safe failure message', (tester) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await fillProfile(tester, name: 'Broken', model: 'missing');
    await tester.enterText(
      find.byKey(const Key('llm-api-key')),
      'super-secret',
    );
    await tester.tap(find.byKey(const Key('llm-test')));
    await tester.pumpAndSettle();

    expect(find.textContaining('模型或端点'), findsOneWidget);
    // The failure banner is the only new copy, and it never echoes the key.
    expect(
      tester.widget<LlmStatusBanner>(find.byType(LlmStatusBanner)).message,
      isNot(contains('super-secret')),
    );

    // With the typed key removed, nothing left on screen may hold it.
    await tester.enterText(find.byKey(const Key('llm-api-key')), '');
    await tester.pumpAndSettle();
    expect(visibleText(tester), isNot(contains('super-secret')));
  });

  testWidgets('a cleartext http base URL warns but stays savable', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await fillProfile(tester, name: 'Local gateway', model: 'local-model');
    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'http://192.168.1.10:8080/v1',
    );
    await tester.pumpAndSettle();

    expect(find.text(CleartextHttpWarning.message), findsOneWidget);

    // Uri.parse lowercases the scheme, so an upper-case HTTP is just as
    // cleartext and must warn too.
    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'HTTP://192.168.1.10:8080/v1',
    );
    await tester.pumpAndSettle();

    expect(find.text(CleartextHttpWarning.message), findsOneWidget);

    // Warning only: the value is not rejected, so a local gateway still works.
    await tester.enterText(
      find.byKey(const Key('llm-base-url')),
      'http://192.168.1.10:8080/v1',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('llm-save')));
    await tester.pumpAndSettle();

    final profiles = await repo.listProfiles(SpaceId.guest());
    expect(profiles, hasLength(1));
    expect(profiles.single.baseUrl, 'http://192.168.1.10:8080/v1');
  });

  testWidgets('an https base URL shows no cleartext warning', (tester) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await fillProfile(tester, name: 'Remote', model: 'remote-model');
    await tester.pumpAndSettle();

    expect(find.text(CleartextHttpWarning.message), findsNothing);
    expect(find.byType(CleartextHttpWarning), findsNothing);
  });

  testWidgets('a blank key while editing reuses the stored key for the test', (
    tester,
  ) async {
    await pumpSettings(tester);
    await seedProfile(tester, key: 'old-secret');

    await openEdit(tester, (await repo.activeProfile(SpaceId.guest()))!.id);
    await tester.tap(find.byKey(const Key('llm-test')));
    await tester.pumpAndSettle();

    expect(connectionTester.lastApiKey, 'old-secret');
    expect(connectionTester.lastInput?.modelId, 'model-x');
    expect(visibleText(tester), isNot(contains('old-secret')));
  });

  testWidgets('testing a stored profile reports the result on the page', (
    tester,
  ) async {
    await pumpSettings(tester);
    final profile = await seedProfile(tester, key: 'old-secret');

    await tester.tap(find.byKey(Key('llm-profile-test-${profile.id}')));
    await tester.pumpAndSettle();

    expect(find.textContaining('模型或端点'), findsOneWidget);
    expect(visibleText(tester), isNot(contains('old-secret')));
  });

  testWidgets('a successful test reports one success line', (tester) async {
    await pumpSettings(tester);
    connectionTester.result = const LlmConnectionTestResult(ok: true);
    await openAddProfile(tester);
    await fillProfile(tester, name: 'OpenAI', model: 'model-x');
    await tester.tap(find.byKey(const Key('llm-test')));
    await tester.pumpAndSettle();

    expect(find.text('连接测试成功'), findsOneWidget);
  });
  testWidgets(
    'anthropic preset fills protocol defaults and keeps model blank',
    (tester) async {
      await pumpSettings(tester);
      await openAddProfile(tester);

      await tester.tap(find.byKey(const Key('llm-protocol')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anthropic Messages'));
      await tester.pumpAndSettle();
      await openAdvancedSettings(tester);

      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-base-url')))
            .controller
            ?.text,
        'https://api.anthropic.com/v1',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-auth-header')))
            .controller
            ?.text,
        'x-api-key',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-anthropic-version')))
            .controller
            ?.text,
        '2026-10-21',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-model')))
            .controller
            ?.text,
        isEmpty,
      );
    },
  );

  testWidgets('malformed extra header line shows a field error', (
    tester,
  ) async {
    await pumpSettings(tester);
    await openAddProfile(tester);
    await fillProfile(tester, name: 'Broken', model: 'missing');
    await openAdvancedSettings(tester);
    await tester.enterText(
      find.byKey(const Key('llm-extra-headers')),
      'no-equals-sign',
    );
    await tester.tap(find.byKey(const Key('llm-save')));
    await tester.pumpAndSettle();

    expect(find.text('每行格式应为 name=value'), findsOneWidget);
    expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
  });

  testWidgets('clearing a key asks for confirmation and keeps the profile', (
    tester,
  ) async {
    await pumpSettings(tester);
    final profile = await seedProfile(tester, key: 'old-secret');

    await _openProfileMenu(tester, profile.id);
    await tester.tap(find.byKey(Key('llm-profile-clear-key-${profile.id}')));
    await tester.pumpAndSettle();
    final tokens = tester.element(find.byType(AlertDialog)).tokens;
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '清除'),
    );
    expect(
      confirm.style?.backgroundColor?.resolve(<WidgetState>{}),
      tokens.red,
    );
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();

    expect(await keyStore.read(SpaceId.guest(), profile.id), isNull);
    expect(visibleText(tester), isNot(contains('old-secret')));
    expect(await repo.findProfile(SpaceId.guest(), profile.id), isNotNull);
  });

  testWidgets('an empty voice key reports an error styled banner', (
    tester,
  ) async {
    await pumpSettings(tester);
    await _openVoiceTab(tester);

    await tester.tap(find.byKey(const Key('voice-save')));
    await tester.pumpAndSettle();

    expect(find.text('请输入 MiMo API Key'), findsOneWidget);
    expect(
      tester.widget<LlmStatusBanner>(find.byType(LlmStatusBanner)).isError,
      isTrue,
    );
  });

  testWidgets('a successful save reports a success styled banner', (
    tester,
  ) async {
    await pumpSettings(tester);
    await _openVoiceTab(tester);

    await tester.enterText(find.byKey(const Key('voice-api-key')), 'voice-key');
    await tester.tap(find.byKey(const Key('voice-save')));
    await tester.pumpAndSettle();

    expect(
      tester.widget<LlmStatusBanner>(find.byType(LlmStatusBanner)).isError,
      isFalse,
    );
  });

  // The controller owns the notice copy, so the UI must only trust an exact
  // success match. A reworded or brand new failure notice has to fall back to
  // error styling instead of being painted green by a substring guess.
  test('unknown notices are styled as errors, never as success', () {
    expect(llmStatusLine(const LlmSettingsState()), isNull);
    expect(
      llmStatusLine(const LlmSettingsState().copyWith(notice: '配置已保存'))
          ?.isError,
      isFalse,
    );
    for (final notice in const [
      '语音 Key 为空',
      '已达配置上限',
      '读取失败，请稍后重试',
      '请输入 MiMo API Key',
      '配置不存在，无法操作',
    ]) {
      final line = llmStatusLine(
        const LlmSettingsState().copyWith(notice: notice),
      );
      expect(line?.message, notice);
      expect(line?.isError, isTrue, reason: notice);
    }
  });
}

class RecordingConnectionTester implements LlmConnectionTester {
  LlmConnectionTestResult result = const LlmConnectionTestResult(
    ok: false,
    failureKind: LlmFailureKind.modelOrEndpointNotFound,
  );

  LlmProfileInput? lastInput;
  String? lastApiKey;
  int calls = 0;

  @override
  Future<LlmConnectionTestResult> test({
    required LlmProfileInput input,
    String? apiKey,
  }) async {
    calls++;
    lastInput = input;
    lastApiKey = apiKey;
    return result;
  }
}

class RecordingModelCatalog implements LlmModelCatalog {
  List<String> models = const ['model-x', 'model-y'];
  LlmProfileInput? lastInput;
  String? lastApiKey;
  int calls = 0;

  @override
  Future<List<String>> fetchModels({
    required LlmProfileInput input,
    required String apiKey,
  }) async {
    calls++;
    lastInput = input;
    lastApiKey = apiKey;
    return models;
  }
}
