import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/application/mimo_voice_audition_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/local_ai_fakes.dart';

final class _Fixture {
  _Fixture._({
    required this.root,
    required this.database,
    required this.repository,
    required this.assets,
    required this.tts,
    required this.output,
    required this.controller,
  });

  final Directory root;
  final AppDatabase database;
  final LocalVoiceRepository repository;
  final VoiceAssetRepository assets;
  final FakeGatewayTtsSynthesizer tts;
  final RecordingAudioOutput output;
  final MimoVoiceAuditionController controller;

  static Future<_Fixture> create({Object? ttsResponse}) async {
    final root = await Directory.systemTemp.createTemp('mimo-audition-');
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final repository = LocalVoiceRepository(database);
    final assets = VoiceAssetRepository(database, files);
    final tts = FakeGatewayTtsSynthesizer([
      ttsResponse ?? Uint8List.fromList([1, 2, 3]),
    ]);
    final output = RecordingAudioOutput();
    final controller = MimoVoiceAuditionController(
      space: SpaceId.guest(),
      repository: repository,
      assets: assets,
      tts: tts,
      audioOutput: output,
      tempDirectory: () => root,
    );
    return _Fixture._(
      root: root,
      database: database,
      repository: repository,
      assets: assets,
      tts: tts,
      output: output,
      controller: controller,
    );
  }

  Future<void> dispose() async {
    if (controller.mounted) {
      controller.dispose();
    }
    await database.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

void main() {
  test('preview resolves the selection without persisting it', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.dispose);
    final before = await fixture.repository.getSelection(SpaceId.guest());

    expect(
      await fixture.controller.preview(
        const VoiceSelection.preset(defaultSystemVoiceId),
      ),
      isTrue,
    );

    expect(await fixture.repository.getSelection(SpaceId.guest()), before);
    expect(fixture.tts.calls, 1);
    expect(fixture.tts.contexts.single.provider.name, 'mimo');
    expect(fixture.output.paths, hasLength(1));
  });

  test(
    'clone preview supplies the stored sample without saving state',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.dispose);
      final sample = Uint8List.fromList([7, 8, 9]);
      final asset = await fixture.assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: sample,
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
      final before = await fixture.repository.getSelection(SpaceId.guest());

      expect(
        await fixture.controller.preview(VoiceSelection.custom(profile.id)),
        isTrue,
      );

      expect(fixture.tts.cloneSamples.single, base64Encode(sample));
      expect(await fixture.repository.getSelection(SpaceId.guest()), before);
    },
  );

  test('dispose stops playback', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.dispose);

    fixture.controller.dispose();

    expect(fixture.output.stopCount, 1);
  });
}
