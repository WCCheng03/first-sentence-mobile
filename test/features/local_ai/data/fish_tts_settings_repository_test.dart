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
  });

  test('save trims reference ID and read round-trips settings', () async {
    await repository.save(
      SpaceId.guest(),
      const FishTtsSettings(
        referenceId: '  fish-voice  ',
        model: FishTtsModel.s2Pro,
      ),
    );

    final settings = await repository.read(SpaceId.guest());

    expect(settings, isNotNull);
    expect(settings!.referenceId, 'fish-voice');
    expect(settings.model, FishTtsModel.s2Pro);
  });

  test('save rejects blank reference IDs without writing', () async {
    await expectLater(
      repository.save(
        SpaceId.guest(),
        const FishTtsSettings(referenceId: '   ', model: FishTtsModel.s3Pro),
      ),
      throwsArgumentError,
    );

    expect(await repository.read(SpaceId.guest()), isNull);
    expect(await db.select(db.ttsSettings).get(), isEmpty);
  });

  test('save rejects control characters without writing', () async {
    await expectLater(
      repository.save(
        SpaceId.guest(),
        const FishTtsSettings(
          referenceId: 'fish\nvoice',
          model: FishTtsModel.s3Pro,
        ),
      ),
      throwsArgumentError,
    );

    expect(await repository.read(SpaceId.guest()), isNull);
    expect(await db.select(db.ttsSettings).get(), isEmpty);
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

  test('read falls back to s3-pro for an unknown persisted model', () async {
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            fishReferenceId: const Value('fish-voice'),
            fishModel: const Value('future-model'),
            updatedAt: DateTime.utc(2026, 12, 3),
          ),
        );

    final settings = await repository.read(SpaceId.guest());

    expect(settings, isNotNull);
    expect(settings!.referenceId, 'fish-voice');
    expect(settings.model, FishTtsModel.s3Pro);
    expect(await repository.readModel(SpaceId.guest()), FishTtsModel.s3Pro);
  });

  test(
    'readModel returns the persisted model without a legacy reference',
    () async {
      await db
          .into(db.ttsSettings)
          .insert(
            TtsSettingsCompanion.insert(
              spaceId: SpaceId.guest().value,
              fishModel: const Value('s3-pro-free'),
              updatedAt: DateTime.utc(2026, 12, 3),
            ),
          );

      expect(
        await repository.readModel(SpaceId.guest()),
        FishTtsModel.s3ProFree,
      );
    },
  );

  test('readModel falls back to s3-pro when settings are absent', () async {
    expect(await repository.readModel(SpaceId.guest()), FishTtsModel.s3Pro);
  });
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
