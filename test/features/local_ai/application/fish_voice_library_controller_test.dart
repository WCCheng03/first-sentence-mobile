import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/features/local_ai/application/fish_voice_library_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/fish_voice_preview_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart'
    as ai;
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_voice.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

class _Fixture {
  _Fixture({
    required this.database,
    required this.repository,
    required this.keyStore,
    required this.bus,
    required this.controller,
  });

  static Future<_Fixture> create({
    app_db.AppDatabase? database,
    FishVoiceRepository? repository,
    MemorySecureValueStore? secureStore,
  }) async {
    final resolvedDatabase =
        database ?? app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final resolvedRepository =
        repository ?? FishVoiceRepository(resolvedDatabase);
    final keys = secureStore ?? MemorySecureValueStore();
    final keyStore = FishTtsKeyStore(keys);
    final bus = AppDataChangeBus();
    return _Fixture(
      database: resolvedDatabase,
      repository: resolvedRepository,
      keyStore: keyStore,
      bus: bus,
      controller: FishVoiceLibraryController(
        space: SpaceId.guest(),
        repository: resolvedRepository,
        keyStore: keyStore,
        bus: bus,
      ),
    );
  }

  final app_db.AppDatabase database;
  final FishVoiceRepository repository;
  final FishTtsKeyStore keyStore;
  final AppDataChangeBus bus;
  final FishVoiceLibraryController controller;

  Future<void> close({bool disposeController = true}) async {
    if (disposeController) {
      controller.dispose();
    }
    bus.dispose();
    await database.close();
  }
}

class _FailingListFishVoiceRepository extends FishVoiceRepository {
  _FailingListFishVoiceRepository(super.database);

  @override
  Future<List<FishVoice>> listVoices(SpaceId space) {
    throw StateError('sqlite detail that must never reach the UI');
  }
}

class _GatedCreateFishVoiceRepository extends FishVoiceRepository {
  _GatedCreateFishVoiceRepository(super.database);

  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<FishVoice> createVoice({
    required SpaceId space,
    required String name,
    required String referenceId,
  }) async {
    if (!started.isCompleted) {
      started.complete();
    }
    await release.future;
    return super.createVoice(
      space: space,
      name: name,
      referenceId: referenceId,
    );
  }
}

class _DisposalRaceFishVoiceRepository extends FishVoiceRepository {
  _DisposalRaceFishVoiceRepository(super.database);

  bool gateCreate = false;
  bool gateRename = false;
  bool gateDelete = false;

  final Completer<void> createStarted = Completer<void>();
  final Completer<void> releaseCreate = Completer<void>();
  final Completer<void> renameStarted = Completer<void>();
  final Completer<void> releaseRename = Completer<void>();
  final Completer<void> deleteStarted = Completer<void>();
  final Completer<void> releaseDelete = Completer<void>();

  @override
  Future<FishVoice> createVoice({
    required SpaceId space,
    required String name,
    required String referenceId,
  }) async {
    if (gateCreate) {
      if (!createStarted.isCompleted) {
        createStarted.complete();
      }
      await releaseCreate.future;
    }
    return super.createVoice(
      space: space,
      name: name,
      referenceId: referenceId,
    );
  }

  @override
  Future<FishVoice> renameVoice({
    required SpaceId space,
    required String voiceId,
    required String name,
  }) async {
    if (gateRename) {
      if (!renameStarted.isCompleted) {
        renameStarted.complete();
      }
      await releaseRename.future;
    }
    return super.renameVoice(space: space, voiceId: voiceId, name: name);
  }

  @override
  Future<void> deleteVoice({
    required SpaceId space,
    required String voiceId,
  }) async {
    if (gateDelete) {
      if (!deleteStarted.isCompleted) {
        deleteStarted.complete();
      }
      await releaseDelete.future;
    }
    return super.deleteVoice(space: space, voiceId: voiceId);
  }
}

void main() {
  group('FishVoiceLibraryController', () {
    test('load publishes voices and whether a key is configured', () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      await fixture.repository.createVoice(
        space: SpaceId.guest(),
        name: '旁白',
        referenceId: 'ref-alpha',
      );
      await fixture.keyStore.write(SpaceId.guest(), 'fish-key');

      expect(fixture.controller.state.loading, isTrue);
      await fixture.controller.load();

      expect(fixture.controller.state.loading, isFalse);
      expect(fixture.controller.state.busy, isFalse);
      expect(fixture.controller.state.keyConfigured, isTrue);
      expect(fixture.controller.state.errorMessage, isNull);
      expect(fixture.controller.state.voices.single.referenceId, 'ref-alpha');
    });

    test('create exposes busy state and works without an API key', () async {
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _GatedCreateFishVoiceRepository(database);
      final fixture = await _Fixture.create(
        database: database,
        repository: repository,
      );
      addTearDown(fixture.close);
      await fixture.controller.load();
      expect(fixture.controller.state.keyConfigured, isFalse);

      final pending = fixture.controller.create(
        name: '新声音',
        referenceId: 'ref-new',
      );
      await repository.started.future;

      expect(fixture.controller.state.busy, isTrue);
      expect(fixture.controller.state.errorMessage, isNull);

      repository.release.complete();
      final created = await pending;

      expect(created, isNotNull);
      expect(created!.name, '新声音');
      expect(fixture.controller.state.busy, isFalse);
      expect(fixture.controller.state.voices, [created]);
      expect(fixture.bus.value, 1);
    });

    test(
      'rename updates the matching voice and announces the change',
      () async {
        final fixture = await _Fixture.create();
        addTearDown(fixture.close);
        final created = await fixture.repository.createVoice(
          space: SpaceId.guest(),
          name: '旧名字',
          referenceId: 'ref-alpha',
        );
        await fixture.controller.load();

        final renamed = await fixture.controller.rename(
          voiceId: created.id,
          name: '新名字',
        );

        expect(renamed, isTrue);
        expect(fixture.controller.state.busy, isFalse);
        expect(fixture.controller.state.voices.single.name, '新名字');
        expect(fixture.controller.state.voices.single.referenceId, 'ref-alpha');
        expect(fixture.bus.value, 1);
      },
    );

    test('delete removes the voice and announces the change', () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final created = await fixture.repository.createVoice(
        space: SpaceId.guest(),
        name: '旁白',
        referenceId: 'ref-alpha',
      );
      await fixture.controller.load();

      final deleted = await fixture.controller.delete(created.id);

      expect(deleted, isTrue);
      expect(fixture.controller.state.busy, isFalse);
      expect(fixture.controller.state.voices, isEmpty);
      expect(fixture.bus.value, 1);
    });

    test(
      'repository error message is surfaced and keeps the good list',
      () async {
        final fixture = await _Fixture.create();
        addTearDown(fixture.close);
        final existing = await fixture.repository.createVoice(
          space: SpaceId.guest(),
          name: '已有声音',
          referenceId: 'ref-alpha',
        );
        await fixture.controller.load();

        final created = await fixture.controller.create(
          name: '重复声音',
          referenceId: 'ref-alpha',
        );

        expect(created, isNull);
        expect(fixture.controller.state.busy, isFalse);
        expect(fixture.controller.state.voices, hasLength(1));
        expect(fixture.controller.state.voices.single.id, existing.id);
        expect(fixture.controller.state.voices.single.referenceId, 'ref-alpha');
        expect(
          fixture.controller.state.errorMessage,
          '这个 reference_id 已经保存为“已有声音”，无需重复添加。',
        );
        expect(fixture.bus.value, 0);

        fixture.controller.clearError();
        expect(fixture.controller.state.errorMessage, isNull);
      },
    );

    test('load failure keeps a safe error without leaking internals', () async {
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final fixture = await _Fixture.create(
        database: database,
        repository: _FailingListFishVoiceRepository(database),
      );
      addTearDown(fixture.close);

      await fixture.controller.load();

      expect(fixture.controller.state.loading, isFalse);
      expect(fixture.controller.state.voices, isEmpty);
      expect(fixture.controller.state.errorMessage, '读取 Fish 声音库失败，请重试');
    });

    test('create notifies the data bus when disposed mid-operation', () async {
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _DisposalRaceFishVoiceRepository(database);
      final fixture = await _Fixture.create(
        database: database,
        repository: repository,
      );
      addTearDown(() => fixture.close(disposeController: false));
      await fixture.controller.load();
      repository.gateCreate = true;

      final pending = fixture.controller.create(
        name: '并发创建',
        referenceId: 'ref-race-create',
      );
      await repository.createStarted.future;
      fixture.controller.dispose();
      repository.releaseCreate.complete();

      expect(await pending, isNull);
      expect(fixture.bus.value, 1);
      expect(
        (await repository.listVoices(SpaceId.guest())).single.referenceId,
        'ref-race-create',
      );
    });

    test('rename notifies the data bus when disposed mid-operation', () async {
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _DisposalRaceFishVoiceRepository(database);
      final fixture = await _Fixture.create(
        database: database,
        repository: repository,
      );
      addTearDown(() => fixture.close(disposeController: false));
      final voice = await repository.createVoice(
        space: SpaceId.guest(),
        name: '旧名称',
        referenceId: 'ref-race-rename',
      );
      await fixture.controller.load();
      repository.gateRename = true;

      final pending = fixture.controller.rename(
        voiceId: voice.id,
        name: '并发改名',
      );
      await repository.renameStarted.future;
      fixture.controller.dispose();
      repository.releaseRename.complete();

      expect(await pending, isFalse);
      expect(fixture.bus.value, 1);
      expect(
        (await repository.getVoice(SpaceId.guest(), voice.id))!.name,
        '并发改名',
      );
    });

    test('delete notifies the data bus when disposed mid-operation', () async {
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final repository = _DisposalRaceFishVoiceRepository(database);
      final fixture = await _Fixture.create(
        database: database,
        repository: repository,
      );
      addTearDown(() => fixture.close(disposeController: false));
      final voice = await repository.createVoice(
        space: SpaceId.guest(),
        name: '待删除',
        referenceId: 'ref-race-delete',
      );
      await fixture.controller.load();
      repository.gateDelete = true;

      final pending = fixture.controller.delete(voice.id);
      await repository.deleteStarted.future;
      fixture.controller.dispose();
      repository.releaseDelete.complete();

      expect(await pending, isFalse);
      expect(fixture.bus.value, 1);
      expect(await repository.getVoice(SpaceId.guest(), voice.id), isNull);
    });

    test('providers expose both controllers for a space', () async {
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final secureStore = MemorySecureValueStore();
      final keyStore = FishTtsKeyStore(secureStore);
      final settings = FishTtsSettingsRepository(database);
      final adapter = RecordingAdapter((_) async => throw StateError('unused'));
      final client = FishTtsClient(testDio(adapter));
      final audio = RecordingAudioOutput();
      final bus = AppDataChangeBus();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          ai.fishTtsKeyStoreProvider.overrideWithValue(keyStore),
          ai.fishTtsSettingsRepositoryProvider.overrideWithValue(settings),
          ai.fishTtsClientProvider.overrideWithValue(client),
          ai.audioOutputProvider.overrideWithValue(audio),
          appDataChangeBusProvider.overrideWithValue(bus),
        ],
      );
      addTearDown(() async {
        container.dispose();
        bus.dispose();
        await database.close();
      });

      final librarySubscription = container.listen(
        ai.fishVoiceLibraryControllerProvider(SpaceId.guest()),
        (_, _) {},
      );
      final previewSubscription = container.listen(
        ai.fishVoicePreviewControllerProvider(SpaceId.guest()),
        (_, _) {},
      );
      addTearDown(librarySubscription.close);
      addTearDown(previewSubscription.close);

      expect(
        container.read(
          ai.fishVoiceLibraryControllerProvider(SpaceId.guest()).notifier,
        ),
        isA<FishVoiceLibraryController>(),
      );
      expect(
        container.read(
          ai.fishVoicePreviewControllerProvider(SpaceId.guest()).notifier,
        ),
        isA<FishVoicePreviewController>(),
      );
    });
  });
}
