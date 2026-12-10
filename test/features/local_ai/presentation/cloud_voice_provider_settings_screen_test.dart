import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/tts_usage_defaults_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_usage_defaults.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/fish_voice_library_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/voice_library_screen.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  Future<void> pumpScreen(
    WidgetTester tester,
    AiModality modality, {
    Future<void> Function(AppDatabase database)? seed,
    Future<void> Function(AppDatabase database, MemorySecureValueStore secure)?
    secureSeed,
  }) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    if (seed != null) {
      await seed(db);
    }
    final secure = MemorySecureValueStore();
    if (secureSeed != null) {
      await secureSeed(db, secure);
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValueStoreProvider.overrideWithValue(secure),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(db.close);
    final router = GoRouter(
      initialLocation: '/cloud-voice-settings',
      routes: [
        GoRoute(
          path: '/cloud-voice-settings',
          builder: (_, __) =>
              CloudVoiceProviderSettingsScreen(modality: modality),
        ),
        GoRoute(
          path: VoiceLibraryScreen.route,
          builder: (_, __) => const Scaffold(body: Text('MiMo 声音库页面')),
        ),
        GoRoute(
          path: FishVoiceLibraryScreen.route,
          builder: (_, __) => const Scaffold(body: Text('Fish 声音库页面')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('ASR settings expose only the built-in MiMo provider', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.asr);

    expect(find.byKey(const Key('cloud-voice-add')), findsNothing);
    expect(find.byKey(const Key('voice-provider-mimo_asr')), findsOneWidget);
    expect(find.text('MiMo 语音识别'), findsOneWidget);
    expect(find.text('OpenAI 语音识别'), findsNothing);
    expect(
      find.byKey(const Key('voice-provider-openai_transcription')),
      findsNothing,
    );
    expect(find.text('测试连接'), findsNothing);
    expect(find.textContaining('下次开始录音时生效'), findsOneWidget);
  });

  testWidgets('TTS settings expose only MiMo and Fish provider choices', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.tts);

    expect(find.byKey(const Key('cloud-voice-add')), findsNothing);
    expect(find.byKey(const Key('voice-provider-mimo_tts')), findsOneWidget);
    expect(find.byKey(const Key('voice-provider-fish_tts')), findsOneWidget);
    expect(
      find.byKey(const Key('voice-provider-openai_transcription')),
      findsNothing,
    );
    expect(find.text('MiMo 语音合成'), findsOneWidget);
    expect(find.text('Fish Audio'), findsOneWidget);
    expect(find.text('待配置'), findsNothing);
    expect(find.text('已配置'), findsNothing);
    expect(find.text('当前'), findsNothing);
    expect(find.text('清除凭证'), findsNothing);
    expect(find.byKey(const Key('tts-chat-default')), findsOneWidget);
    expect(find.byKey(const Key('tts-pronunciation-default')), findsOneWidget);
    expect(find.text('AI 对话语音'), findsOneWidget);
    expect(find.text('单词发音'), findsOneWidget);
    expect(find.byType(SegmentedButton<Object>), findsNothing);
    expect(find.text('设为默认'), findsNothing);
  });

  testWidgets('TTS cards show purpose-specific defaults', (tester) async {
    await pumpScreen(
      tester,
      AiModality.tts,
      seed: (database) async {
        final defaults = TtsUsageDefaultsRepository(database);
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
      },
    );

    final fishCard = find.byKey(const Key('voice-provider-fish_tts'));
    final mimoCard = find.byKey(const Key('voice-provider-mimo_tts'));
    expect(
      find.descendant(of: fishCard, matching: find.text('AI 对话默认')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: mimoCard, matching: find.text('单词发音默认')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const Key('voice-library-${CloudBuiltInConfigs.fishTtsId}')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Fish 声音库页面'), findsOneWidget);
    expect(find.text('MiMo 声音库页面'), findsNothing);
  });

  testWidgets('one TTS card can be default for both purposes', (tester) async {
    await pumpScreen(
      tester,
      AiModality.tts,
      seed: (database) async {
        final defaults = TtsUsageDefaultsRepository(database);
        await defaults.write(
          SpaceId.guest(),
          CloudTtsUsage.chat,
          CloudAdapterType.fishTts,
        );
        await defaults.write(
          SpaceId.guest(),
          CloudTtsUsage.pronunciation,
          CloudAdapterType.fishTts,
        );
      },
    );

    final fishCard = find.byKey(const Key('voice-provider-fish_tts'));
    expect(
      find.descendant(of: fishCard, matching: find.textContaining('AI 对话默认')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: fishCard, matching: find.textContaining('单词发音默认')),
      findsOneWidget,
    );
  });

  testWidgets('legacy TTS active pointer is not shown as a new default', (
    tester,
  ) async {
    await pumpScreen(
      tester,
      AiModality.tts,
      seed: (database) async {
        final configs = CloudConfigRepository(database);
        await configs.ensureBuiltIns(SpaceId.guest());
        await configs.activate(
          CloudBuiltInConfigs.fishTts(SpaceId.guest()).ref,
        );
        final defaults = TtsUsageDefaultsRepository(database);
        await defaults.write(SpaceId.guest(), CloudTtsUsage.chat, null);
        await defaults.write(
          SpaceId.guest(),
          CloudTtsUsage.pronunciation,
          null,
        );
      },
    );

    expect(find.text('默认'), findsNothing);
    expect(find.text('AI 对话默认'), findsNothing);
    expect(find.text('单词发音默认'), findsNothing);
  });

  testWidgets('MiMo and Fish cards expose the same voice management action', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.tts);

    final mimo = find.byKey(
      Key('voice-library-${CloudBuiltInConfigs.mimoTtsId}'),
    );
    final fish = find.byKey(
      Key('voice-library-${CloudBuiltInConfigs.fishTtsId}'),
    );
    expect(mimo, findsOneWidget);
    expect(fish, findsOneWidget);
    expect(find.text('管理声音'), findsNWidgets(2));
    expect(find.textContaining('管理 MiMo 声音'), findsNothing);
    expect(find.textContaining('管理 Fish 声音'), findsNothing);
    await tester.tap(mimo);
    await tester.pumpAndSettle();

    expect(find.text('MiMo 声音库页面'), findsOneWidget);
  });

  testWidgets('ASR default can be changed without a clear credential action', (
    tester,
  ) async {
    final asr = CloudBuiltInConfigs.mimoAsr(SpaceId.guest());
    await pumpScreen(
      tester,
      AiModality.asr,
      seed: (database) => CloudConfigRepository(database).save(asr),
      secureSeed: (database, secure) async {
        final repository = CloudConfigRepository(database);
        final credentials = CloudCredentialStore(
          database,
          secureStore: secure,
          repository: () => repository,
        );
        await credentials.write(asr, 'mimo-secret');
      },
    );

    final card = find.byKey(const Key('voice-provider-mimo_asr'));
    expect(
      find.descendant(of: card, matching: find.text('默认')),
      findsOneWidget,
    );
    expect(find.text('清除凭证'), findsNothing);

    await tester.tap(find.byKey(const Key('cloud-voice-deactivate')));
    await tester.pumpAndSettle();

    expect(find.text('默认'), findsNothing);
    final setDefault = find.byKey(
      Key('cloud-voice-activate-${CloudBuiltInConfigs.mimoAsrId}'),
    );
    expect(setDefault, findsOneWidget);
    expect(
      find.descendant(of: setDefault, matching: find.text('设为默认')),
      findsOneWidget,
    );

    await tester.tap(setDefault);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('voice-provider-mimo_asr')),
        matching: find.text('默认'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('voice editor does not expose adapter or protocol fields', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.asr);
    await tester.tap(
      find.byKey(const Key('cloud-voice-edit-builtin-mimo-asr')),
    );
    await tester.pumpAndSettle();

    expect(find.text('配置 MiMo 语音识别'), findsOneWidget);
    expect(find.byKey(const Key('cloud-voice-api-key')), findsOneWidget);
    expect(find.byKey(const Key('cloud-voice-base-url')), findsNothing);
    expect(find.byKey(const Key('cloud-voice-path')), findsNothing);
    expect(find.byKey(const Key('cloud-voice-model')), findsNothing);
    expect(find.byKey(const Key('cloud-voice-auth-header')), findsNothing);
    expect(find.byKey(const Key('cloud-voice-auth-template')), findsNothing);
    expect(
      find.byKey(const Key('cloud-voice-preset-openai_transcription')),
      findsNothing,
    );
  });

  testWidgets('Fish default voice can be cleared without deleting config', (
    tester,
  ) async {
    await pumpScreen(tester, AiModality.tts);
    await tester.tap(
      find.byKey(const Key('cloud-voice-edit-builtin-fish-tts')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fish-default-voice')), findsOneWidget);
    expect(find.text('清除默认'), findsOneWidget);
  });
}
