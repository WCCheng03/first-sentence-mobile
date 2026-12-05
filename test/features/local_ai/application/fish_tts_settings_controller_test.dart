import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/application/fish_tts_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('key read failure does not hide Fish model settings', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = FishTtsSettingsRepository(db);
    await repository.save(
      SpaceId.guest(),
      const FishTtsSettings(model: FishTtsModel.s3ProFree),
    );
    final controller = FishTtsSettingsController(
      repository: repository,
      voices: FishVoiceRepository(db),
      space: SpaceId.guest(),
    );
    addTearDown(controller.dispose);

    await controller.load();

    expect(controller.state.errorMessage, isNull);
    expect(controller.state.model, FishTtsModel.s3ProFree);
  });
}
