import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart'
    as ai;
import 'package:first_sentence_mobile/features/local_ai/application/voice_library_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_profile_editor_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';

import '../../../support/local_ai_fakes.dart';

class _Fixture {
  _Fixture({
    required this.root,
    required this.database,
    required this.repository,
    required this.assets,
    required this.bus,
    required this.controller,
  });

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('voice-library-');
    final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final repository = LocalVoiceRepository(database);
    final assets = VoiceAssetRepository(database, files);
    final bus = AppDataChangeBus();
    return _Fixture(
      root: root,
      database: database,
      repository: repository,
      assets: assets,
      bus: bus,
      controller: VoiceLibraryController(
        space: SpaceId.guest(),
        repository: repository,
        assets: assets,
        bus: bus,
      ),
    );
  }

  final Directory root;
  final app_db.AppDatabase database;
  final LocalVoiceRepository repository;
  final VoiceAssetRepository assets;
  final AppDataChangeBus bus;
  final VoiceLibraryController controller;

  Future<void> close() async {
    controller.dispose();
    await database.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

final class _FlakyListVoiceRepository extends LocalVoiceRepository {
  _FlakyListVoiceRepository(super.database);

  bool failNextList = false;

  @override
  Future<List<VoiceProfile>> listProfiles(SpaceId space) {
    if (failNextList) {
      failNextList = false;
      throw StateError('list failed');
    }
    return super.listProfiles(space);
  }
}

Future<VoiceProfile> _createDesignProfile(
  _Fixture fixture, {
  String name = '温柔旁白',
}) {
  return fixture.repository.createProfile(
    space: SpaceId.guest(),
    name: name,
    sourceKind: VoiceSourceKind.design,
    designPrompt: '温柔清晰',
    style: const VoiceStyle(emotion: '温和'),
  );
}

void main() {
  test(
    'voice controller providers bind the independent application layer',
    () async {
      final root = await Directory.systemTemp.createTemp('voice-provider-');
      final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      final repository = LocalVoiceRepository(database);
      final assets = VoiceAssetRepository(database, LocalAiFileStore(root));
      final bus = AppDataChangeBus();
      final container = ProviderContainer(
        overrides: [
          appDataChangeBusProvider.overrideWithValue(bus),
          ai.localVoiceRepositoryProvider.overrideWithValue(repository),
          ai.voiceAssetRepositoryProvider.overrideWithValue(assets),
          ai.audioOutputProvider.overrideWithValue(RecordingAudioOutput()),
          ai
              .ttsGatewayProvider(SpaceId.guest())
              .overrideWithValue(FakeGatewayTtsSynthesizer(const [])),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await database.close();
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      });

      final librarySubscription = container.listen(
        ai.voiceLibraryControllerProvider(SpaceId.guest()),
        (_, _) {},
      );
      final editorSubscription = container.listen(
        ai.voiceProfileEditorControllerProvider(SpaceId.guest()),
        (_, _) {},
      );
      addTearDown(librarySubscription.close);
      addTearDown(editorSubscription.close);

      expect(
        container.read(
          ai.voiceLibraryControllerProvider(SpaceId.guest()).notifier,
        ),
        isA<VoiceLibraryController>(),
      );
      expect(
        container.read(
          ai.voiceProfileEditorControllerProvider(SpaceId.guest()).notifier,
        ),
        isA<VoiceProfileEditorController>(),
      );
    },
  );

  test('load reads profiles and the current default', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final profile = await _createDesignProfile(fixture);
    await fixture.repository.enableProfile(SpaceId.guest(), profile.id);

    await fixture.controller.load();

    expect(fixture.controller.state.loading, isFalse);
    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.profiles.single.id, profile.id);
    expect(
      fixture.controller.state.selection,
      VoiceSelection.custom(profile.id),
    );
  });

  test('setDefault persists and announces a custom voice', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final profile = await _createDesignProfile(fixture);

    await fixture.controller.setDefault(VoiceSelection.custom(profile.id));

    expect(
      await fixture.repository.getSelection(SpaceId.guest()),
      VoiceSelection.custom(profile.id),
    );
    expect(fixture.controller.state.selection.kind, VoiceSelectionKind.custom);
    expect(fixture.controller.state.selection.profileId, profile.id);
    expect(fixture.bus.value, 1);
  });

  test('invalid default request repairs an already broken selection', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    await fixture.database
        .into(fixture.database.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            enabledKind: VoiceSelectionKind.custom.name,
            enabledPresetVoiceId: const Value(null),
            enabledProfileId: const Value('missing-profile'),
            updatedAt: DateTime.utc(2026, 10, 20, 12),
          ),
        );

    await fixture.controller.setDefault(
      const VoiceSelection.custom('missing-profile'),
    );

    final selection = await fixture.repository.getSelection(SpaceId.guest());
    expect(selection.kind, VoiceSelectionKind.preset);
    expect(selection.presetVoiceId, defaultSystemVoiceId);
    expect(
      fixture.controller.state.selection.presetVoiceId,
      defaultSystemVoiceId,
    );
  });

  test('deleting default voice falls back to system default', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final profile = await _createDesignProfile(fixture);

    await fixture.repository.enableProfile(SpaceId.guest(), profile.id);
    await fixture.controller.deleteProfile(profile.id);

    expect(
      (await fixture.repository.getSelection(SpaceId.guest())).presetVoiceId,
      defaultSystemVoiceId,
    );
    expect(fixture.controller.state.profiles, isEmpty);
    expect(fixture.controller.state.selection.kind, VoiceSelectionKind.preset);
    expect(fixture.bus.value, 1);
  });

  test('deleting a clone voice removes its orphaned sample asset', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final asset = await fixture.assets.createCloneAsset(
      space: SpaceId.guest(),
      bytes: Uint8List.fromList(const [1, 2, 3]),
      mimeType: 'audio/wav',
      fileName: 'sample.wav',
    );
    final profile = await fixture.repository.createProfile(
      space: SpaceId.guest(),
      name: '克隆声音',
      sourceKind: VoiceSourceKind.clone,
      sampleAssetId: asset.id,
      style: const VoiceStyle(),
    );

    await fixture.controller.deleteProfile(profile.id);

    expect(
      await fixture.assets.readCloneSample(SpaceId.guest(), asset.id),
      isNull,
    );
    expect(
      await fixture.database.select(fixture.database.voiceAssets).get(),
      isEmpty,
    );
  });

  test('delete keeps state and notification when refresh fails', () async {
    final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final root = await Directory.systemTemp.createTemp('voice-library-flaky-');
    final repository = _FlakyListVoiceRepository(database);
    final assets = VoiceAssetRepository(database, LocalAiFileStore(root));
    final bus = AppDataChangeBus();
    final controller = VoiceLibraryController(
      space: SpaceId.guest(),
      repository: repository,
      assets: assets,
      bus: bus,
    );
    addTearDown(() async {
      controller.dispose();
      await database.close();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final profile = await repository.createProfile(
      space: SpaceId.guest(),
      name: '要删除的声音',
      sourceKind: VoiceSourceKind.design,
      designPrompt: '温柔清晰',
      style: const VoiceStyle(),
    );
    await repository.enableProfile(SpaceId.guest(), profile.id);
    await controller.load();
    repository.failNextList = true;

    await controller.deleteProfile(profile.id);

    expect(controller.state.profiles, isEmpty);
    expect(controller.state.selection.kind, VoiceSelectionKind.preset);
    expect(bus.value, 1);
    expect(controller.state.errorMessage, isNull);
  });
}
