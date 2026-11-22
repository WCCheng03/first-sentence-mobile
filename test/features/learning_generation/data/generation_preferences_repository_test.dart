import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/generation_preferences_repository.dart';

void main() {
  late AppDatabase database;
  late GenerationPreferencesRepository repository;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    repository = GenerationPreferencesRepository(database);
  });

  tearDown(() async {
    await database.close();
  });

  test('auto retry defaults to enabled', () async {
    expect(await repository.readNetworkAutoRetryEnabled(), isTrue);
  });

  test('persists the last auto-retry choice', () async {
    await repository.writeNetworkAutoRetryEnabled(false);

    expect(await repository.readNetworkAutoRetryEnabled(), isFalse);

    await repository.writeNetworkAutoRetryEnabled(true);

    expect(await repository.readNetworkAutoRetryEnabled(), isTrue);
  });

  test('clear restores the default choice', () async {
    await repository.writeNetworkAutoRetryEnabled(false);

    await repository.clear();

    expect(await repository.readNetworkAutoRetryEnabled(), isTrue);
  });
}
