import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_profile_editor_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';

import '../../../support/local_ai_fakes.dart';

class _Fixture {
  _Fixture({
    required this.root,
    required this.database,
    required this.repository,
    required this.assets,
    required this.bus,
    required this.tts,
    required this.audioOutput,
  });

  static Future<_Fixture> create({List<Object> ttsResponses = const []}) async {
    final root = await Directory.systemTemp.createTemp('voice-editor-');
    final database = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    return _Fixture(
      root: root,
      database: database,
      repository: LocalVoiceRepository(database),
      assets: VoiceAssetRepository(database, files),
      bus: AppDataChangeBus(),
      tts: FakeGatewayTtsSynthesizer(ttsResponses),
      audioOutput: RecordingAudioOutput(),
    );
  }

  final Directory root;
  final app_db.AppDatabase database;
  final LocalVoiceRepository repository;
  final VoiceAssetRepository assets;
  final AppDataChangeBus bus;
  final FakeGatewayTtsSynthesizer tts;
  final RecordingAudioOutput audioOutput;

  VoiceProfileEditorController controller({
    FakeGatewayTtsSynthesizer? effectiveTts,
    LocalVoiceRepository? effectiveRepository,
    RecordingAudioOutput? effectiveAudioOutput,
  }) {
    return VoiceProfileEditorController(
      space: SpaceId.guest(),
      repository: effectiveRepository ?? repository,
      assets: assets,
      tts: effectiveTts ?? tts,
      audioOutput: effectiveAudioOutput ?? audioOutput,
      bus: bus,
      tempDirectory: root,
    );
  }

  Future<void> close() async {
    await database.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

final class _GatedVoiceRepository extends LocalVoiceRepository {
  _GatedVoiceRepository(super.database);

  final createStarted = Completer<void>();
  final releaseCreate = Completer<void>();

  @override
  Future<VoiceProfile> createProfile({
    required SpaceId space,
    required String name,
    required VoiceSourceKind sourceKind,
    String? presetVoiceId,
    String? designPrompt,
    String? sampleAssetId,
    required VoiceStyle style,
  }) async {
    if (!createStarted.isCompleted) {
      createStarted.complete();
    }
    await releaseCreate.future;
    return super.createProfile(
      space: space,
      name: name,
      sourceKind: sourceKind,
      presetVoiceId: presetVoiceId,
      designPrompt: designPrompt,
      sampleAssetId: sampleAssetId,
      style: style,
    );
  }
}

void main() {
  test('voice preview uses audioDirection from style', () async {
    final fixture = await _Fixture.create(
      ttsResponses: [
        Uint8List.fromList(const [1, 2, 3]),
      ],
    );
    addTearDown(fixture.close);
    final controller = fixture.controller();
    addTearDown(controller.dispose);

    controller.startCreate();
    controller.setStyle(const VoiceStyle(emotion: '克制', pace: VoicePace.slow));
    expect(await controller.preview(), VoicePreviewResult.success);

    expect(fixture.tts.voices.single.style.instruction, contains('克制'));
    expect(fixture.tts.texts.single, '你好，这是我的声音。');
    expect(fixture.audioOutput.paths, hasLength(1));
    expect(controller.state.previewSucceeded, isTrue);
    expect(controller.state.previewing, isFalse);
  });

  test('startEdit loads the profile into the voice draft', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final profile = await fixture.repository.createProfile(
      space: SpaceId.guest(),
      name: '温柔旁白',
      sourceKind: VoiceSourceKind.design,
      designPrompt: '低沉温柔',
      style: const VoiceStyle(emotion: '克制', pace: VoicePace.slow),
    );
    final controller = fixture.controller();
    addTearDown(controller.dispose);

    controller.startEdit(profile);

    expect(controller.state.draft.profileId, profile.id);
    expect(controller.state.draft.name, '温柔旁白');
    expect(controller.state.draft.sourceKind, VoiceSourceKind.design);
    expect(controller.state.draft.designPrompt, '低沉温柔');
    expect(controller.state.draft.style.pace, VoicePace.slow);
  });

  test('save creates a design voice from the independent draft', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final controller = fixture.controller();
    addTearDown(controller.dispose);
    controller.startCreate();
    controller.setField(
      name: '  克制旁白  ',
      sourceKind: VoiceSourceKind.design,
      designPrompt: '  低音、克制  ',
      style: const VoiceStyle(emotion: '克制', pace: VoicePace.slow),
    );

    final saved = await controller.save();

    expect(saved, isNotNull);
    expect(saved!.name, '克制旁白');
    expect(saved.spaceId, SpaceId.guest());
    expect(saved.sourceKind, VoiceSourceKind.design);
    expect(saved.designPrompt, '低音、克制');
    expect(saved.style.pace, VoicePace.slow);
    expect(controller.state.draft.profileId, saved.id);
    expect(controller.state.saving, isFalse);
    expect(fixture.bus.value, 1);
  });

  test('save updates an existing profile and its source', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final created = await fixture.repository.createProfile(
      space: SpaceId.guest(),
      name: '旧声音',
      sourceKind: VoiceSourceKind.design,
      designPrompt: '旧描述',
      style: const VoiceStyle(),
    );
    final controller = fixture.controller();
    addTearDown(controller.dispose);
    controller.startEdit(created);
    controller.setField(
      name: '预设声音',
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: 'Mia',
      style: const VoiceStyle(playbackRate: 1.25),
    );

    final saved = await controller.save();

    expect(saved!.id, created.id);
    expect(saved.name, '预设声音');
    expect(saved.sourceKind, VoiceSourceKind.presetCopy);
    expect(saved.presetVoiceId, 'Mia');
    expect(saved.style.playbackRate, 1.25);
    expect(fixture.bus.value, 1);
  });

  test(
    'clone preview and save use the pending sample from the draft',
    () async {
      final fixture = await _Fixture.create(
        ttsResponses: [
          Uint8List.fromList(const [1, 2, 3]),
        ],
      );
      addTearDown(fixture.close);
      final controller = fixture.controller();
      addTearDown(controller.dispose);
      controller.startCreate();
      controller.setField(name: '我的克隆', sourceKind: VoiceSourceKind.clone);
      controller.setCloneSample(
        bytes: Uint8List.fromList(const [9, 8, 7]),
        mimeType: 'audio/wav',
        fileName: 'sample.wav',
      );

      await controller.preview();
      final saved = await controller.save();

      expect(fixture.tts.cloneSamples.single, base64Encode(const [9, 8, 7]));
      expect(saved, isNotNull);
      expect(saved!.sampleAssetId, isNotNull);
      expect(
        await fixture.assets.readCloneSample(
          SpaceId.guest(),
          saved.sampleAssetId!,
        ),
        orderedEquals(const [9, 8, 7]),
      );
    },
  );

  test(
    'replacing a saved clone sample cleans up the previous asset after save',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final oldAsset = await fixture.assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: Uint8List.fromList(const [1, 1, 1]),
        mimeType: 'audio/wav',
        fileName: 'old.wav',
      );
      final profile = await fixture.repository.createProfile(
        space: SpaceId.guest(),
        name: '旧克隆',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: oldAsset.id,
        style: const VoiceStyle(),
      );
      final controller = fixture.controller();
      addTearDown(controller.dispose);
      controller.startEdit(profile);
      controller.setCloneSample(
        bytes: Uint8List.fromList(const [2, 2, 2]),
        mimeType: 'audio/wav',
        fileName: 'new.wav',
      );

      final saved = await controller.save();

      expect(saved, isNotNull);
      expect(saved!.sampleAssetId, isNot(oldAsset.id));
      expect(
        await fixture.assets.readCloneSample(SpaceId.guest(), oldAsset.id),
        isNull,
      );
      expect(
        await fixture.assets.readCloneSample(
          SpaceId.guest(),
          saved.sampleAssetId!,
        ),
        orderedEquals(const [2, 2, 2]),
      );
    },
  );

  test(
    'clearing a saved clone sample before source switch cleans up its asset',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final oldAsset = await fixture.assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: Uint8List.fromList(const [3, 3, 3]),
        mimeType: 'audio/wav',
        fileName: 'old.wav',
      );
      final profile = await fixture.repository.createProfile(
        space: SpaceId.guest(),
        name: '旧克隆',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: oldAsset.id,
        style: const VoiceStyle(),
      );
      final controller = fixture.controller();
      addTearDown(controller.dispose);
      controller.startEdit(profile);
      controller.clearCloneSample();
      controller.setField(
        sourceKind: VoiceSourceKind.design,
        designPrompt: '新的文字音色',
      );

      final saved = await controller.save();

      expect(saved, isNotNull);
      expect(saved!.sourceKind, VoiceSourceKind.design);
      expect(saved.sampleAssetId, isNull);
      expect(
        await fixture.assets.readCloneSample(SpaceId.guest(), oldAsset.id),
        isNull,
      );
    },
  );

  test('preview reports a missing clone sample without calling TTS', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final controller = fixture.controller();
    addTearDown(controller.dispose);
    controller.startCreate();
    controller.setField(sourceKind: VoiceSourceKind.clone);

    expect(await controller.preview(), VoicePreviewResult.failure);

    expect(fixture.tts.calls, 0);
    expect(controller.state.previewError, '请先选择克隆样本');
  });

  test('preview preserves a missing MiMo credential failure', () async {
    final fixture = await _Fixture.create(
      ttsResponses: const [
        TtsException(
          TtsFailureKind.notConfigured,
          message: '请先配置 MiMo API Key',
        ),
      ],
    );
    addTearDown(fixture.close);
    final controller = fixture.controller();
    addTearDown(controller.dispose);
    controller.startCreate();

    expect(await controller.preview(), VoicePreviewResult.failure);

    expect(controller.state.previewError, contains('MiMo API Key'));
    expect(controller.state.previewFailureKind, MimoFailureKind.unauthorized);
    expect(controller.state.previewNeedsSettings, isTrue);
  });

  test(
    'editing before delayed synthesis completes prevents playback',
    () async {
      final response = Completer<Uint8List>();
      final fixture = await _Fixture.create(ttsResponses: [response.future]);
      addTearDown(fixture.close);
      final controller = fixture.controller();
      addTearDown(controller.dispose);
      controller.startCreate();

      final preview = controller.preview();
      while (fixture.tts.calls == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      controller.setStyle(const VoiceStyle(emotion: '新的描述'));
      response.complete(Uint8List.fromList(const [1, 2, 3]));
      expect(await preview, VoicePreviewResult.stale);

      expect(controller.state.previewing, isFalse);
      expect(controller.state.previewSucceeded, isFalse);
      expect(fixture.audioOutput.paths, isEmpty);
    },
  );

  test(
    'stale preview reports stale while the current preview succeeds',
    () async {
      final firstResponse = Completer<Uint8List>();
      final secondResponse = Completer<Uint8List>();
      final fixture = await _Fixture.create(
        ttsResponses: [firstResponse.future, secondResponse.future],
      );
      addTearDown(fixture.close);
      final first = await fixture.repository.createProfile(
        space: SpaceId.guest(),
        name: '旧声音',
        sourceKind: VoiceSourceKind.design,
        designPrompt: '旧描述',
        style: const VoiceStyle(),
      );
      final second = await fixture.repository.createProfile(
        space: SpaceId.guest(),
        name: '新声音',
        sourceKind: VoiceSourceKind.design,
        designPrompt: '新描述',
        style: const VoiceStyle(),
      );
      final controller = fixture.controller();
      addTearDown(controller.dispose);

      controller.startEdit(first);
      final stalePreview = controller.preview();
      while (fixture.tts.calls < 1) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      controller.startEdit(second);
      final currentPreview = controller.preview();
      while (fixture.tts.calls < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      firstResponse.complete(Uint8List.fromList(const [1, 2, 3]));
      expect(await stalePreview, VoicePreviewResult.stale);
      secondResponse.complete(Uint8List.fromList(const [4, 5, 6]));
      expect(await currentPreview, VoicePreviewResult.success);
      expect(controller.state.previewSucceeded, isTrue);
    },
  );

  test('editing during active playback stops obsolete audio', () async {
    final audioOutput = RecordingAudioOutput(gateFirst: true);
    final fixture = await _Fixture.create(
      ttsResponses: [
        Uint8List.fromList(const [1, 2, 3]),
      ],
    );
    addTearDown(fixture.close);
    final controller = fixture.controller(effectiveAudioOutput: audioOutput);
    addTearDown(controller.dispose);
    controller.startCreate();

    await controller.preview();
    await audioOutput.firstStarted.future;
    audioOutput.stopCount = 0;
    controller.setStyle(const VoiceStyle(emotion: '新的描述'));

    expect(audioOutput.stopCount, 1);
    audioOutput.releaseFirst();
  });

  test('draft mutators are ignored while save is in flight', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final repository = _GatedVoiceRepository(fixture.database);
    final controller = fixture.controller(effectiveRepository: repository);
    addTearDown(controller.dispose);
    controller.startCreate();
    controller.setField(name: '保存前');

    final saving = controller.save();
    await repository.createStarted.future;
    controller.setField(name: '保存中');
    controller.setCloneSample(
      bytes: Uint8List.fromList(const [4, 4, 4]),
      mimeType: 'audio/wav',
      fileName: 'during-save.wav',
    );

    expect(controller.state.draft.name, '保存前');
    expect(controller.state.draft.sourceKind, VoiceSourceKind.presetCopy);
    repository.releaseCreate.complete();
    final saved = await saving;

    expect(saved, isNotNull);
    expect(saved!.name, '保存前');
    expect(controller.state.draft.name, '保存前');
  });

  test('disposing the editor stops preview playback', () async {
    final fixture = await _Fixture.create(
      ttsResponses: [
        Uint8List.fromList(const [1, 2, 3]),
      ],
    );
    addTearDown(fixture.close);
    final controller = fixture.controller();
    controller.startCreate();
    await controller.preview();

    fixture.audioOutput.stopCount = 0;
    controller.dispose();

    expect(fixture.audioOutput.stopCount, 1);
  });

  test('invalid name or source blocks save without writing', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final controller = fixture.controller();
    addTearDown(controller.dispose);
    controller.startCreate();
    controller.setField(sourceKind: VoiceSourceKind.design);

    expect(await controller.save(), isNull);
    expect(controller.state.saveError, isNotNull);
    expect(await fixture.repository.listProfiles(SpaceId.guest()), isEmpty);

    controller.setField(name: '有效名称', designPrompt: '  ');
    expect(await controller.save(), isNull);
    expect(controller.state.saveError, isNotNull);
    expect(await fixture.repository.listProfiles(SpaceId.guest()), isEmpty);
  });
}
