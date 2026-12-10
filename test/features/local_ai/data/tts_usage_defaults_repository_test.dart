import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/tts_usage_defaults_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_usage_defaults.dart';

void main() {
  late AppDatabase db;
  late TtsUsageDefaultsRepository repository;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = TtsUsageDefaultsRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('chat and pronunciation defaults update independently', () async {
    await repository.write(
      SpaceId.guest(),
      CloudTtsUsage.chat,
      CloudAdapterType.fishTts,
    );
    await repository.write(
      SpaceId.guest(),
      CloudTtsUsage.pronunciation,
      CloudAdapterType.mimoTts,
    );

    var defaults = await repository.read(SpaceId.guest());
    expect(defaults.chat, CloudAdapterType.fishTts);
    expect(defaults.pronunciation, CloudAdapterType.mimoTts);

    await repository.write(SpaceId.guest(), CloudTtsUsage.pronunciation, null);

    defaults = await repository.read(SpaceId.guest());
    expect(defaults.chat, CloudAdapterType.fishTts);
    expect(defaults.pronunciation, isNull);
  });

  test('writing defaults preserves existing Fish settings', () async {
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            fishReferenceId: const Value('fish-reference'),
            fishModel: const Value('s3-pro-free'),
            updatedAt: DateTime.utc(2026, 12, 10),
          ),
        );

    await repository.write(
      SpaceId.guest(),
      CloudTtsUsage.chat,
      CloudAdapterType.fishTts,
    );

    final row = await db.select(db.ttsSettings).getSingle();
    expect(row.fishReferenceId, 'fish-reference');
    expect(row.fishModel, 's3-pro-free');
    expect(row.chatAdapterType, CloudAdapterType.fishTts.wire);
    expect(row.pronunciationAdapterType, isNull);
  });

  test('legacy active TTS seeds both defaults only once', () async {
    final configs = CloudConfigRepository(db);
    await configs.ensureBuiltIns(SpaceId.guest());
    final fish = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    await configs.activate(fish.ref);

    var defaults = await repository.read(SpaceId.guest());
    expect(defaults.chat, CloudAdapterType.fishTts);
    expect(defaults.pronunciation, CloudAdapterType.fishTts);

    await repository.write(SpaceId.guest(), CloudTtsUsage.chat, null);
    await repository.write(SpaceId.guest(), CloudTtsUsage.pronunciation, null);

    defaults = await repository.read(SpaceId.guest());
    expect(defaults.chat, isNull);
    expect(defaults.pronunciation, isNull);
  });
}
