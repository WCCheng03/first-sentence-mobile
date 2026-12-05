import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/fish_voice_preview_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_voice.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/fish_voice_library_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/voice_cards.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/widgets/fish_voice_editor_sheet.dart';

import '../../../support/harness.dart';
import '../../../support/local_ai_fakes.dart';

final class _FixedFishVoiceKeyController extends VoiceKeyController {
  _FixedFishVoiceKeyController(VoiceKeyAvailability availability)
    : super(
        hasKey: () async {
          if (availability == VoiceKeyAvailability.unreadable) {
            throw StateError('unreadable');
          }
          return availability == VoiceKeyAvailability.ready;
        },
        readKey: () async => null,
        writeKey: (_) async {},
        clearKey: () async {},
      ) {
    state = VoiceKeyState(availability: availability);
  }
}

class _PreviewingFishVoicePreviewController extends FishVoicePreviewController {
  _PreviewingFishVoicePreviewController({
    required super.space,
    required super.settings,
    required super.keyStore,
    required super.client,
    required super.audioOutput,
    required String previewingReferenceId,
  }) {
    state = FishVoicePreviewState(previewingReferenceId: previewingReferenceId);
  }
}

class _StoppingFishVoicePreviewController extends FishVoicePreviewController {
  _StoppingFishVoicePreviewController({
    required super.space,
    required super.settings,
    required super.keyStore,
    required super.client,
    required super.audioOutput,
  });

  int stopCalls = 0;

  @override
  Future<void> stop() async {
    stopCalls++;
    state = const FishVoicePreviewState();
  }
}

void main() {
  late app_db.AppDatabase db;
  late FishVoiceRepository repository;
  late MemorySecureValueStore secureStore;
  late FishTtsKeyStore keyStore;
  late AppDataChangeBus bus;
  late FishTtsClient client;
  ProviderContainer? container;

  setUp(() async {
    container = null;
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    repository = FishVoiceRepository(db);
    secureStore = MemorySecureValueStore();
    keyStore = FishTtsKeyStore(secureStore);
    bus = AppDataChangeBus();
    client = FishTtsClient(Dio());
  });

  tearDown(() async {
    container?.dispose();
    bus.dispose();
    await db.close();
  });

  Future<FishVoice> seedVoice({
    String name = '温柔旁白',
    String referenceId = 'ref_1234567890abcdefghij',
  }) {
    return repository.createVoice(
      space: SpaceId.guest(),
      name: name,
      referenceId: referenceId,
    );
  }

  Future<void> pumpLibrary(
    WidgetTester tester, {
    VoiceKeyAvailability keyState = VoiceKeyAvailability.ready,
    bool returnSelection = false,
    ValueNotifier<String?>? selectionResult,
    FishVoicePreviewController? previewController,
  }) async {
    useTallSurface(tester, size: const Size(1000, 2400));
    final screen = FishVoiceLibraryScreen(
      space: SpaceId.guest(),
      returnSelection: returnSelection,
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fishVoiceRepositoryProvider.overrideWithValue(repository),
        fishTtsKeyStoreProvider.overrideWithValue(keyStore),
        fishTtsSettingsRepositoryProvider.overrideWithValue(
          FishTtsSettingsRepository(db),
        ),
        fishTtsClientProvider.overrideWithValue(client),
        audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
        appDataChangeBusProvider.overrideWithValue(bus),
        fishVoiceKeyControllerProvider(SpaceId.guest())
            .overrideWith((ref) => _FixedFishVoiceKeyController(keyState)),
        if (previewController != null)
          fishVoicePreviewControllerProvider(SpaceId.guest())
              .overrideWith((ref) => previewController),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: selectionResult == null
              ? screen
              : _SelectionHost(screen: screen, result: selectionResult),
        ),
      ),
    );
    if (previewController != null) {
      await tester.pump();
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.byType(FishVoiceLibraryScreen).evaluate().isNotEmpty &&
            find
                .byKey(const Key('fish-voice-library-create'))
                .evaluate()
                .isNotEmpty) {
          break;
        }
      }
    } else {
      await tester.pumpAndSettle();
    }
    if (selectionResult != null) {
      await tester.tap(find.byKey(const Key('open-fish-voice-library')));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('empty state can add a Fish voice and stays on the list', (
    tester,
  ) async {
    await pumpLibrary(tester);

    expect(find.text('Fish 声音'), findsOneWidget);
    expect(find.text('还没有 Fish 声音'), findsOneWidget);
    expect(find.textContaining('试听会消耗服务额度'), findsOneWidget);

    await tester.tap(find.byKey(const Key('fish-voice-library-create')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fish-voice-name')), findsOneWidget);
    expect(find.byKey(const Key('fish-voice-reference-id')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('fish-voice-name')), ' 我的旁白 ');
    await tester.enterText(
      find.byKey(const Key('fish-voice-reference-id')),
      ' ref_create_123 ',
    );
    await tester.tap(find.byKey(const Key('fish-voice-save')));
    await tester.pumpAndSettle();

    final voices = await repository.listVoices(SpaceId.guest());
    expect(voices, hasLength(1));
    expect(voices.single.name, '我的旁白');
    expect(voices.single.referenceId, 'ref_create_123');
    expect(find.byType(FishVoiceLibraryScreen), findsOneWidget);
    expect(
      find.byKey(Key('fish-voice-card-${voices.single.id}')),
      findsOneWidget,
    );
    expect(find.text('我的旁白'), findsOneWidget);
  });

  testWidgets('Fish management uses shared cards and a key status panel', (
    tester,
  ) async {
    final voice = await seedVoice();
    await pumpLibrary(tester, keyState: VoiceKeyAvailability.unreadable);

    expect(find.byType(VoiceManagementCard), findsOneWidget);
    expect(find.text('无法读取 Fish Key'), findsOneWidget);
    await tester.tap(find.byKey(Key('fish-voice-more-${voice.id}')));
    await tester.pumpAndSettle();
    expect(find.text('复制 ID'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
  });

  testWidgets('rename shows an immutable reference id and updates the card', (
    tester,
  ) async {
    final voice = await seedVoice();
    await pumpLibrary(tester);

    await tester.tap(find.byKey(Key('fish-voice-edit-${voice.id}')));
    await tester.pumpAndSettle();
    expect(find.text('编辑 Fish 声音'), findsOneWidget);

    final nameField = tester.widget<TextField>(
      find.byKey(const Key('fish-voice-name')),
    );
    final referenceField = tester.widget<TextField>(
      find.byKey(const Key('fish-voice-reference-id')),
    );
    expect(nameField.controller?.text, '温柔旁白');
    expect(referenceField.controller?.text, voice.referenceId);
    expect(referenceField.readOnly, isTrue);
    expect(find.textContaining('创建后不可修改'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('fish-voice-name')), '深夜旁白');
    await tester.tap(find.byKey(const Key('fish-voice-save')));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('fish-voice-card-${voice.id}')), findsOneWidget);
    expect(find.text('深夜旁白'), findsOneWidget);
    expect(find.text('温柔旁白'), findsNothing);
    expect(
      (await repository.getVoice(SpaceId.guest(), voice.id))?.referenceId,
      voice.referenceId,
    );
  });

  testWidgets('delete requires confirmation before permanent removal', (
    tester,
  ) async {
    final voice = await seedVoice();
    await pumpLibrary(tester);

    await tester.tap(find.byKey(Key('fish-voice-more-${voice.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除声音？'), findsOneWidget);
    expect(find.textContaining(voice.name), findsWidgets);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await repository.getVoice(SpaceId.guest(), voice.id), isNotNull);

    await tester.tap(find.byKey(Key('fish-voice-more-${voice.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('删除')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(Key('fish-voice-card-${voice.id}')), findsNothing);
    expect(await repository.getVoice(SpaceId.guest(), voice.id), isNull);
  });

  testWidgets('missing Fish key keeps CRUD available and disables previews', (
    tester,
  ) async {
    final voice = await seedVoice();
    await pumpLibrary(tester, keyState: VoiceKeyAvailability.missing);

    expect(
      tester
          .widget<TextButton>(find.byKey(Key('fish-voice-preview-${voice.id}')))
          .onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const Key('fish-voice-library-create')));
    await tester.pumpAndSettle();
    expect(find.text('缺少 Fish Key'), findsOneWidget);
    expect(find.textContaining('缺少 Fish Key'), findsWidgets);
    expect(
      tester
          .widget<TextButton>(find.byKey(const Key('fish-voice-preview-draft')))
          .onPressed,
      isNull,
    );

    await tester.enterText(
      find.byKey(const Key('fish-voice-name')),
      '无 Key 声音',
    );
    await tester.enterText(
      find.byKey(const Key('fish-voice-reference-id')),
      'ref_without_key',
    );
    await tester.tap(find.byKey(const Key('fish-voice-save')));
    await tester.pumpAndSettle();
    expect(await repository.listVoices(SpaceId.guest()), hasLength(2));
  });

  testWidgets('an active preview disables every voice preview control', (
    tester,
  ) async {
    final first = await seedVoice(name: '声音一', referenceId: 'ref_preview_one');
    final second = await seedVoice(name: '声音二', referenceId: 'ref_preview_two');
    final previewController = _PreviewingFishVoicePreviewController(
      space: SpaceId.guest(),
      settings: FishTtsSettingsRepository(db),
      keyStore: keyStore,
      client: client,
      audioOutput: RecordingAudioOutput(),
      previewingReferenceId: first.referenceId,
    );
    await pumpLibrary(
      tester,
      keyState: VoiceKeyAvailability.ready,
      previewController: previewController,
    );

    expect(
      tester
          .widget<TextButton>(find.byKey(Key('fish-voice-preview-${first.id}')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(
            find.byKey(Key('fish-voice-preview-${second.id}')),
          )
          .onPressed,
      isNull,
    );
    expect(find.text('试听中…'), findsOneWidget);
  });

  testWidgets('deactivating the page stops externally-owned preview', (
    tester,
  ) async {
    final voice = await seedVoice();
    final previewController = _StoppingFishVoicePreviewController(
      space: SpaceId.guest(),
      settings: FishTtsSettingsRepository(db),
      keyStore: keyStore,
      client: client,
      audioOutput: RecordingAudioOutput(),
    );
    previewController.state = FishVoicePreviewState(
      previewingReferenceId: voice.referenceId,
    );
    await pumpLibrary(tester, previewController: previewController);
    final subscription = container!.listen(
      fishVoicePreviewControllerProvider(SpaceId.guest()),
      (_, __) {},
      fireImmediately: true,
    );
    addTearDown(subscription.close);
    final before = previewController.stopCalls;

    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: const SizedBox.shrink()),
    );
    await tester.pumpAndSettle();

    expect(previewController.stopCalls, greaterThan(before));
  });

  testWidgets('closing the Fish editor stops its preview', (tester) async {
    final previewController = _StoppingFishVoicePreviewController(
      space: SpaceId.guest(),
      settings: FishTtsSettingsRepository(db),
      keyStore: keyStore,
      client: client,
      audioOutput: RecordingAudioOutput(),
    );
    previewController.state = const FishVoicePreviewState(
      previewingReferenceId: 'ref-editor',
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        fishVoiceRepositoryProvider.overrideWithValue(repository),
        fishTtsKeyStoreProvider.overrideWithValue(keyStore),
        fishTtsSettingsRepositoryProvider.overrideWithValue(
          FishTtsSettingsRepository(db),
        ),
        fishTtsClientProvider.overrideWithValue(client),
        audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
        appDataChangeBusProvider.overrideWithValue(bus),
        fishVoicePreviewControllerProvider(SpaceId.guest())
            .overrideWith((ref) => previewController),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container!,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: FishVoiceEditorSheet(space: SpaceId.guest()),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    expect(previewController.stopCalls, greaterThan(0));
  });

  testWidgets('copy writes the full immutable reference id', (tester) async {
    final voice = await seedVoice();
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await pumpLibrary(tester);

    await tester.tap(find.byKey(Key('fish-voice-more-${voice.id}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制 ID'));
    await tester.pumpAndSettle();

    expect(copiedText, voice.referenceId);
    expect(find.textContaining('已复制'), findsOneWidget);
  });

  testWidgets('return selection mode pops the new voice id after creation', (
    tester,
  ) async {
    final result = ValueNotifier<String?>(null);
    addTearDown(result.dispose);
    await pumpLibrary(tester, returnSelection: true, selectionResult: result);

    await tester.tap(find.byKey(const Key('fish-voice-library-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('fish-voice-name')), '新对话声音');
    await tester.enterText(
      find.byKey(const Key('fish-voice-reference-id')),
      'ref_return_new',
    );
    await tester.tap(find.byKey(const Key('fish-voice-save')));
    await tester.pumpAndSettle();

    final voice = (await repository.listVoices(SpaceId.guest())).single;
    expect(result.value, voice.id);
    expect(find.byKey(const Key('selection-result')), findsOneWidget);
    expect(find.text(voice.id), findsOneWidget);
  });
}

class _SelectionHost extends StatelessWidget {
  const _SelectionHost({required this.screen, required this.result});

  final FishVoiceLibraryScreen screen;
  final ValueNotifier<String?> result;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          ElevatedButton(
            key: const Key('open-fish-voice-library'),
            onPressed: () async {
              final selected = await Navigator.of(context)
                  .push<String>(MaterialPageRoute(builder: (_) => screen));
              result.value = selected;
            },
            child: const Text('打开 Fish 声音库'),
          ),
          ValueListenableBuilder<String?>(
            valueListenable: result,
            builder: (context, value, _) =>
                Text(value ?? '未选择', key: const Key('selection-result')),
          ),
        ],
      ),
    );
  }
}
