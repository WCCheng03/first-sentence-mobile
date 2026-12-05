import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

void main() {
  late AppDatabase db;
  late FishTtsSettingsRepository repository;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = FishTtsSettingsRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('missing settings row returns null', () async {
    expect(await repository.read(SpaceId.guest()), isNull);
    expect(await repository.readLegacyReferenceId(SpaceId.guest()), isNull);
  });

  test('a row with only fish_model reads successfully', () async {
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            fishModel: const Value('s3-pro-free'),
            updatedAt: DateTime.utc(2026, 12, 3),
          ),
        );

    final settings = await repository.read(SpaceId.guest());

    expect(settings, isNotNull);
    expect(settings!.model, FishTtsModel.s3ProFree);
    expect(await repository.readLegacyReferenceId(SpaceId.guest()), isNull);
  });

  test('unknown persisted model falls back to s3-pro', () async {
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            fishReferenceId: const Value('legacy-ref'),
            fishModel: const Value('future-model'),
            updatedAt: DateTime.utc(2026, 12, 3),
          ),
        );

    final settings = await repository.read(SpaceId.guest());

    expect(settings, isNotNull);
    expect(settings!.model, FishTtsModel.s3Pro);
    expect(await repository.readModel(SpaceId.guest()), FishTtsModel.s3Pro);
  });

  test(
    'save changes only the model and preserves the legacy reference',
    () async {
      await db
          .into(db.ttsSettings)
          .insert(
            TtsSettingsCompanion.insert(
              spaceId: SpaceId.guest().value,
              fishReferenceId: const Value('  legacy-ref  '),
              fishModel: const Value('s2-pro'),
              updatedAt: DateTime.utc(2026, 12, 3),
            ),
          );

      await repository.save(
        SpaceId.guest(),
        const FishTtsSettings(model: FishTtsModel.s3ProFree),
      );

      final row = await db.select(db.ttsSettings).getSingle();
      expect(row.fishModel, 's3-pro-free');
      expect(row.fishReferenceId, '  legacy-ref  ');
      expect(
        await repository.readLegacyReferenceId(SpaceId.guest()),
        '  legacy-ref  ',
      );
      expect(
        (await repository.read(SpaceId.guest()))!.model,
        FishTtsModel.s3ProFree,
      );
    },
  );

  test('readLegacyReferenceId returns raw persisted legacy data', () async {
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            fishReferenceId: const Value('  raw-reference  '),
            updatedAt: DateTime.utc(2026, 12, 3),
          ),
        );

    expect(
      await repository.readLegacyReferenceId(SpaceId.guest()),
      '  raw-reference  ',
    );
  });

  test('readModel falls back to s3-pro when settings are absent', () async {
    expect(await repository.readModel(SpaceId.guest()), FishTtsModel.s3Pro);
  });

  test(
    'fishSessionCount counts only Fish sessions in the requested space',
    () async {
      final now = DateTime.utc(2026, 12, 3);
      await _insertSession(
        db,
        id: 'guest-fish',
        space: SpaceId.guest(),
        provider: TtsProviderKind.fish,
        now: now,
      );
      await _insertSession(
        db,
        id: 'guest-mimo',
        space: SpaceId.guest(),
        provider: TtsProviderKind.mimo,
        now: now,
      );
      await _insertSession(
        db,
        id: 'user-fish',
        space: SpaceId.forUser(7),
        provider: TtsProviderKind.fish,
        now: now,
      );

      expect(await repository.fishSessionCount(SpaceId.guest()), 1);
      expect(await repository.fishSessionCount(SpaceId.forUser(7)), 1);
    },
  );
}

Future<void> _insertSession(
  AppDatabase db, {
  required String id,
  required SpaceId space,
  required TtsProviderKind provider,
  required DateTime now,
}) {
  return db
      .into(db.chatSessions)
      .insert(
        ChatSessionsCompanion.insert(
          id: id,
          spaceId: space.value,
          title: id,
          mode: 'general',
          voiceSnapshotJson: '{}',
          autoPlay: false,
          status: 'active',
          createdAt: now,
          updatedAt: now,
          ttsProvider: Value(provider.name),
        ),
      );
}
