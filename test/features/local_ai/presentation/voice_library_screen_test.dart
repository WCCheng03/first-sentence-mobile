import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/voice_library_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/voice_profile_editor_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_cards.dart';
import 'package:go_router/go_router.dart';

import '../../../support/fakes.dart';
import '../../../support/harness.dart';
import '../../../support/local_ai_fakes.dart';

final class _FixedVoiceKeyController extends VoiceKeyController {
  _FixedVoiceKeyController(VoiceKeyAvailability availability)
    : super(
        hasKey: () async => availability == VoiceKeyAvailability.ready,
        readKey: () async => null,
        writeKey: (_) async {},
        clearKey: () async {},
      ) {
    state = VoiceKeyState(availability: availability);
  }
}

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalVoiceRepository repository;
  late VoiceAssetRepository assets;
  late AppDataChangeBus bus;
  late FakeGatewayTtsSynthesizer tts;
  ProviderContainer? container;
  GoRouter? router;

  setUp(() async {
    container = null;
    router = null;
    root = await Directory.systemTemp.createTemp('voice-library-screen-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    repository = LocalVoiceRepository(db);
    assets = VoiceAssetRepository(db, LocalAiFileStore(root));
    bus = AppDataChangeBus();
  });

  tearDown(() async {
    router?.dispose();
    container?.dispose();
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  Future<VoiceProfile> seedDesignVoice({String name = '温柔旁白'}) {
    return repository.createProfile(
      space: SpaceId.guest(),
      name: name,
      sourceKind: VoiceSourceKind.design,
      designPrompt: '低沉温柔',
      style: const VoiceStyle(pace: VoicePace.slow, emotion: '克制'),
    );
  }

  Future<void> pumpVoiceLibrary(
    WidgetTester tester, {
    List<Object> ttsResponses = const [],
    VoiceKeyAvailability keyState = VoiceKeyAvailability.ready,
    RecordingAudioOutput? audioOutput,
  }) async {
    useTallSurface(tester, size: const Size(1000, 2600));
    tts = FakeGatewayTtsSynthesizer(ttsResponses);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        localVoiceRepositoryProvider.overrideWithValue(repository),
        voiceAssetRepositoryProvider.overrideWithValue(assets),
        appDataChangeBusProvider.overrideWithValue(bus),
        ttsGatewayProvider(SpaceId.guest()).overrideWithValue(tts),
        audioOutputProvider.overrideWithValue(
          audioOutput ?? RecordingAudioOutput(),
        ),
        mimoVoiceKeyControllerProvider(SpaceId.guest())
            .overrideWith((ref) => _FixedVoiceKeyController(keyState)),
      ],
    );
    router = GoRouter(
      initialLocation: VoiceLibraryScreen.route,
      routes: [
        GoRoute(
          path: VoiceLibraryScreen.route,
          builder: (_, __) => const VoiceLibraryScreen(),
        ),
        GoRoute(
          path: '/local-ai/voice-editor',
          builder: (_, state) => Scaffold(body: Text(state.uri.toString())),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp.router(
          theme: buildAppTheme(),
          routerConfig: router!,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition, {
    int attempts = 80,
  }) async {
    for (var i = 0; i < attempts; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (condition()) {
        return;
      }
    }
  }

  Future<void> pumpVoiceEditor(
    WidgetTester tester, {
    String? profileId,
    List<Object> ttsResponses = const [],
    QueueDeviceFileGateway? fileGateway,
  }) async {
    useTallSurface(tester, size: const Size(1000, 3000));
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        localVoiceRepositoryProvider.overrideWithValue(repository),
        voiceAssetRepositoryProvider.overrideWithValue(assets),
        appDataChangeBusProvider.overrideWithValue(bus),
        if (fileGateway != null)
          deviceFileGatewayProvider.overrideWithValue(fileGateway),
        ttsGatewayProvider(SpaceId.guest())
            .overrideWithValue(FakeGatewayTtsSynthesizer(ttsResponses)),
        audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: VoiceProfileEditorScreen(profileId: profileId),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('voice library loads profiles and changes the default', (
    tester,
  ) async {
    final profile = await seedDesignVoice();
    await pumpVoiceLibrary(tester);

    expect(find.text('声音库'), findsOneWidget);
    expect(find.text('新建声音'), findsOneWidget);
    expect(find.text('新建对话角色'), findsNothing);
    expect(find.text(profile.name), findsOneWidget);
    expect(find.textContaining('文字设计'), findsOneWidget);

    await tester.tap(find.byKey(Key('voice-profile-more-${profile.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设为默认'));
    await tester.pumpAndSettle();

    expect(
      await repository.getSelection(SpaceId.guest()),
      VoiceSelection.custom(profile.id),
    );
    expect(
      find.descendant(
        of: find.byKey(Key('voice-profile-card-${profile.id}')),
        matching: find.text('默认'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('preset and custom voices use shared management cards', (
    tester,
  ) async {
    await seedDesignVoice();
    await pumpVoiceLibrary(tester);

    expect(
      find.byType(VoiceManagementCard),
      findsNWidgets(systemVoicePresets.length + 1),
    );
    expect(find.text('设为默认'), findsNothing);

    await tester.tap(find.byTooltip('更多').last);
    await tester.pumpAndSettle();

    expect(find.text('设为默认'), findsOneWidget);
  });

  testWidgets('missing legacy key keeps management and preview available', (
    tester,
  ) async {
    await seedDesignVoice();
    await pumpVoiceLibrary(tester, keyState: VoiceKeyAvailability.missing);

    expect(find.text('缺少 MiMo Key'), findsOneWidget);
    expect(find.text('新建声音'), findsOneWidget);
    expect(find.byType(VoiceManagementCard), findsWidgets);
    final preview = find.widgetWithText(TextButton, '试听').first;
    expect(tester.widget<TextButton>(preview).onPressed, isNotNull);
  });

  testWidgets('voice library switches the default to a system preset', (
    tester,
  ) async {
    await pumpVoiceLibrary(tester);

    await tester.tap(find.byKey(const Key('voice-preset-more-Mia')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设为默认'));
    await tester.pumpAndSettle();

    expect(
      await repository.getSelection(SpaceId.guest()),
      const VoiceSelection.preset('Mia'),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('voice-preset-Mia')),
        matching: find.text('默认'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('voice library deletes a profile after confirmation', (
    tester,
  ) async {
    final profile = await seedDesignVoice();
    await pumpVoiceLibrary(tester);

    await tester.tap(find.byKey(Key('voice-profile-more-${profile.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除声音？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(await repository.listProfiles(SpaceId.guest()), isEmpty);
    expect(find.text(profile.name), findsNothing);
  });

  testWidgets('deleting the current default explains system fallback', (
    tester,
  ) async {
    final profile = await seedDesignVoice();
    await repository.enableProfile(SpaceId.guest(), profile.id);
    await pumpVoiceLibrary(tester);

    await tester.tap(find.byKey(Key('voice-profile-more-${profile.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.textContaining('系统默认声音'), findsOneWidget);
  });

  testWidgets('voice library previews a saved profile', (tester) async {
    final profile = await seedDesignVoice();
    await pumpVoiceLibrary(
      tester,
      ttsResponses: [
        Uint8List.fromList(const [1, 2, 3]),
      ],
    );

    await tester.tap(find.byKey(Key('voice-profile-preview-${profile.id}')));
    await tester.pump();
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (!container!
          .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
          .previewing) {
        break;
      }
    }
    await tester.pump(const Duration(milliseconds: 300));

    expect(tts.calls, 1);
    expect(tts.voices.single.profileName, profile.name);
    final previewState = container!.read(
      mimoVoiceAuditionControllerProvider(SpaceId.guest()),
    );
    expect(previewState.previewing, isFalse);
    expect(previewState.errorMessage, isNull);
    expect(previewState.succeededSelection, VoiceSelection.custom(profile.id));
    expect(find.text('再次试听'), findsOneWidget);
  });

  testWidgets('deactivating the page stops externally-owned audition', (
    tester,
  ) async {
    final output = RecordingAudioOutput();
    await pumpVoiceLibrary(
      tester,
      audioOutput: output,
      ttsResponses: [
        Uint8List.fromList(const [1, 2, 3]),
      ],
    );
    final subscription = container!.listen(
      mimoVoiceAuditionControllerProvider(SpaceId.guest()),
      (_, __) {},
      fireImmediately: true,
    );
    addTearDown(subscription.close);
    final controller = container!.read(
      mimoVoiceAuditionControllerProvider(SpaceId.guest()).notifier,
    );
    final previewed = await tester.runAsync(
      () =>
          controller.preview(const VoiceSelection.preset(defaultSystemVoiceId)),
    );
    expect(previewed, isTrue);
    final before = output.stopCount;

    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: const SizedBox.shrink()),
    );
    await tester.pump();

    expect(output.stopCount, greaterThan(before));
  });

  testWidgets('one pending preview disables every preview control', (
    tester,
  ) async {
    final first = await seedDesignVoice(name: '旧声音');
    final response = Completer<Uint8List>();
    await pumpVoiceLibrary(tester, ttsResponses: [response.future]);

    await tester.tap(find.byKey(Key('voice-profile-preview-${first.id}')));
    await tester.pump();
    await pumpUntil(tester, () => tts.calls == 1);

    final disabled = find.widgetWithText(TextButton, '试听');
    expect(disabled, findsWidgets);
    for (final button in tester.widgetList<TextButton>(disabled)) {
      expect(button.onPressed, isNull);
    }
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '试听中…'))
          .onPressed,
      isNull,
    );

    response.complete(Uint8List.fromList(const [1, 2, 3]));
    await pumpUntil(
      tester,
      () =>
          container!
              .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
              .succeededSelection ==
          VoiceSelection.custom(first.id),
    );
    expect(find.text('再次试听'), findsOneWidget);
  });

  testWidgets('preview failure is shown in a snackbar', (tester) async {
    final profile = await seedDesignVoice();
    final response = Completer<Uint8List>();
    await pumpVoiceLibrary(tester, ttsResponses: [response.future]);

    await tester.tap(find.byKey(Key('voice-profile-preview-${profile.id}')));
    await tester.pump();
    await pumpUntil(tester, () => tts.calls == 1);
    response.completeError(
      const TtsException(TtsFailureKind.network, message: '声音试听失败'),
    );
    await pumpUntil(
      tester,
      () =>
          !container!
              .read(mimoVoiceAuditionControllerProvider(SpaceId.guest()))
              .previewing &&
          find.text('声音试听失败').evaluate().isNotEmpty,
    );

    expect(find.text('声音试听失败'), findsOneWidget);
  });

  testWidgets('voice library opens the editor with create and edit routes', (
    tester,
  ) async {
    final profile = await seedDesignVoice();
    await pumpVoiceLibrary(tester);

    await tester.tap(find.text('新建声音'));
    await tester.pumpAndSettle();
    expect(find.text('/local-ai/voice-editor'), findsOneWidget);

    router!.go(VoiceLibraryScreen.route);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('voice-profile-edit-${profile.id}')));
    await tester.pumpAndSettle();
    expect(
      find.text('/local-ai/voice-editor?profileId=${profile.id}'),
      findsOneWidget,
    );
  });

  testWidgets('voice editor exposes controls and saves a design voice', (
    tester,
  ) async {
    await pumpVoiceEditor(tester);

    expect(find.text('预设音色'), findsOneWidget);
    expect(find.text('文字设计'), findsOneWidget);
    expect(find.text('声音克隆'), findsOneWidget);
    expect(find.byKey(const Key('voice-playback-rate')), findsOneWidget);
    expect(find.byKey(const Key('voice-pace')), findsOneWidget);
    expect(find.byKey(const Key('voice-emotion')), findsOneWidget);
    expect(find.byKey(const Key('voice-accent')), findsOneWidget);
    expect(find.byKey(const Key('voice-role')), findsOneWidget);
    expect(
      find.byKey(const Key('voice-performance-instruction')),
      findsOneWidget,
    );

    await tester.enterText(find.byKey(const Key('voice-profile-name')), '冷静旁白');
    await tester.tap(find.text('文字设计'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('voice-design-prompt')),
      '低沉、清晰',
    );
    await tester.enterText(find.byKey(const Key('voice-emotion')), '克制');
    await tester.enterText(find.byKey(const Key('voice-accent')), '北方口音');
    await tester.enterText(find.byKey(const Key('voice-role')), '旁白');
    await tester.enterText(
      find.byKey(const Key('voice-performance-instruction')),
      '句尾自然收住。',
    );
    await tester.tap(find.byKey(const Key('voice-profile-save-bottom')));
    await tester.pumpAndSettle();

    final profiles = await repository.listProfiles(SpaceId.guest());
    expect(profiles, hasLength(1));
    expect(profiles.single.name, '冷静旁白');
    expect(profiles.single.sourceKind, VoiceSourceKind.design);
    expect(profiles.single.designPrompt, '低沉、清晰');
    expect(profiles.single.style.emotion, '克制');
    expect(profiles.single.style.accent, '北方口音');
    expect(profiles.single.style.role, '旁白');
    expect(profiles.single.style.customInstruction, '句尾自然收住。');
  });

  testWidgets(
    'voice editor preview exposes MiMo settings when key is missing',
    (tester) async {
      await pumpVoiceEditor(
        tester,
        ttsResponses: const [
          TtsException(
            TtsFailureKind.notConfigured,
            message: '请先配置 MiMo API Key',
          ),
        ],
      );

      await tester.tap(find.byKey(const Key('voice-preview')));
      await tester.pumpAndSettle();

      expect(find.text('请先配置 MiMo API Key'), findsOneWidget);
      expect(
        find.byKey(const Key('voice-preview-open-settings')),
        findsOneWidget,
      );
    },
  );

  testWidgets('voice editor updates an existing profile', (tester) async {
    final profile = await seedDesignVoice();
    await pumpVoiceEditor(tester, profileId: profile.id);

    expect(find.text(profile.name), findsWidgets);
    await tester.enterText(
      find.byKey(const Key('voice-profile-name')),
      '更新后的旁白',
    );
    await tester.tap(find.byKey(const Key('voice-profile-save-bottom')));
    await tester.pumpAndSettle();

    final saved = (await repository.listProfiles(SpaceId.guest())).single;
    expect(saved.id, profile.id);
    expect(saved.name, '更新后的旁白');
    expect(saved.sourceKind, VoiceSourceKind.design);
    expect(saved.designPrompt, profile.designPrompt);
  });

  testWidgets('voice editor accepts a selected clone sample', (tester) async {
    const sampleBytes = [10, 20, 30, 40];
    await pumpVoiceEditor(
      tester,
      fileGateway: QueueDeviceFileGateway(
        audioFiles: [
          PickedDeviceFile(
            fileName: 'sample.wav',
            bytes: Uint8List.fromList(sampleBytes),
          ),
        ],
      ),
    );

    await tester.enterText(find.byKey(const Key('voice-profile-name')), '我的克隆');
    await tester.tap(find.text('声音克隆'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('voice-clone-pick')));
    await tester.pumpAndSettle();
    expect(find.text('sample.wav'), findsOneWidget);
    final state = container!.read(
      voiceProfileEditorControllerProvider(SpaceId.guest()),
    );
    expect(state.draft.sourceKind, VoiceSourceKind.clone);
    expect(state.draft.cloneFileName, 'sample.wav');
    expect(state.draft.cloneBytes, orderedEquals(sampleBytes));
  });
}
