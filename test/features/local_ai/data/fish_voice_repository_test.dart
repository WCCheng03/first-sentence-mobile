import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_voice.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

void main() {
  late AppDatabase db;
  late FishVoiceRepository repository;
  final space = SpaceId.guest();

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = FishVoiceRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('createVoice trims values and listVoices orders newest first', () async {
    final first = await repository.createVoice(
      space: space,
      name: '  小明的声音  ',
      referenceId: '  ref-alpha  ',
    );
    await repository.createVoice(
      space: space,
      name: '旁白',
      referenceId: 'ref-beta',
    );

    expect(first.name, '小明的声音');
    expect(first.referenceId, 'ref-alpha');
    expect((await repository.listVoices(space)).map((v) => v.name), [
      '旁白',
      '小明的声音',
    ]);
  });

  test('duplicate names ignore English case and duplicate reference IDs are rejected', () async {
    await repository.createVoice(
      space: space,
      name: 'Narrator',
      referenceId: 'ref-alpha',
    );

    await expectLater(
      repository.createVoice(
        space: space,
        name: ' narrator ',
        referenceId: 'ref-beta',
      ),
      throwsA(
        isA<FishVoiceException>().having(
          (e) => e.code,
          'code',
          FishVoiceErrorCode.duplicateName,
        ),
      ),
    );
    await expectLater(
      repository.createVoice(
        space: space,
        name: '其他声音',
        referenceId: 'ref-alpha',
      ),
      throwsA(
        isA<FishVoiceException>().having(
          (e) => e.code,
          'code',
          FishVoiceErrorCode.duplicateReferenceId,
        ),
      ),
    );
  });

  test(
    'renameVoice changes only the name and deleteVoice removes the row',
    () async {
      final voice = await repository.createVoice(
        space: space,
        name: '旧名字',
        referenceId: 'ref-fixed',
      );
      final renamed = await repository.renameVoice(
        space: space,
        voiceId: voice.id,
        name: '新名字',
      );

      expect(renamed.name, '新名字');
      expect(renamed.referenceId, 'ref-fixed');
      await repository.deleteVoice(space: space, voiceId: voice.id);
      expect(await repository.getVoice(space, voice.id), isNull);
    },
  );

  test('seedLegacyVoiceIfEmpty creates one default voice only when the space is empty', () async {
    final first = await repository.seedLegacyVoiceIfEmpty(
      space: space,
      referenceId: 'legacy-ref',
    );
    final second = await repository.seedLegacyVoiceIfEmpty(
      space: space,
      referenceId: 'other-ref',
    );

    expect(first!.name, '默认 Fish 声音');
    expect(first.referenceId, 'legacy-ref');
    expect(second, isNull);
    expect(await repository.listVoices(space), hasLength(1));
  });

  test('voice data stays scoped to its own space', () async {
    await repository.createVoice(
      space: space,
      name: '访客声音',
      referenceId: 'ref-guest',
    );

    final other = SpaceId.forUser(7);
    expect(await repository.listVoices(other), isEmpty);
    expect(await repository.getVoice(other, 'missing'), isNull);
  });

  test(
    'invalid names and reference IDs are rejected without writing',
    () async {
      for (final name in ['', '   ', 'a' * 41, '坏\n名字']) {
        await expectLater(
          repository.createVoice(
            space: space,
            name: name,
            referenceId: 'ref-x',
          ),
          throwsA(
            isA<FishVoiceException>().having(
              (e) => e.code,
              'code',
              FishVoiceErrorCode.invalidName,
            ),
          ),
        );
      }
      for (final referenceId in ['', '   ', 'ref\nx']) {
        await expectLater(
          repository.createVoice(
            space: space,
            name: '名字',
            referenceId: referenceId,
          ),
          throwsA(
            isA<FishVoiceException>().having(
              (e) => e.code,
              'code',
              FishVoiceErrorCode.invalidReferenceId,
            ),
          ),
        );
      }
      expect(await repository.listVoices(space), isEmpty);
    },
  );

  test('renameVoice validates the name and reports missing voices', () async {
    final voice = await repository.createVoice(
      space: space,
      name: '旧名字',
      referenceId: 'ref-a',
    );

    await expectLater(
      repository.renameVoice(space: space, voiceId: voice.id, name: '  '),
      throwsA(
        isA<FishVoiceException>().having(
          (e) => e.code,
          'code',
          FishVoiceErrorCode.invalidName,
        ),
      ),
    );
    await expectLater(
      repository.renameVoice(space: space, voiceId: 'missing', name: '名字'),
      throwsA(
        isA<FishVoiceException>().having(
          (e) => e.code,
          'code',
          FishVoiceErrorCode.notFound,
        ),
      ),
    );
  });
  test('deleting a Fish voice clears matching default references', () async {
    final voice = await repository.createVoice(
      space: space,
      name: 'Default',
      referenceId: 'ref-default',
    );
    final now = DateTime.utc(2026, 12, 9);
    await db
        .into(db.voiceProviderProfiles)
        .insert(
          VoiceProviderProfilesCompanion.insert(
            id: 'fish-config',
            spaceId: space.value,
            modality: 'tts',
            adapterType: 'fish_tts',
            displayName: 'Fish',
            baseUrl: 'https://api.fish.audio',
            endpointPath: 'v1/tts',
            modelName: 's3-pro',
            extraParamsJson: Value('{"defaultVoiceId":"${voice.referenceId}"}'),
            createdAt: now,
            updatedAt: now,
          ),
        );

    await repository.deleteVoice(space: space, voiceId: voice.id);

    final row = await (db.select(
      db.voiceProviderProfiles,
    )..where((table) => table.id.equals('fish-config'))).getSingle();
    expect(row.extraParamsJson, isNot(contains('defaultVoiceId')));
  });
}
