import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';

void main() {
  late AppDatabase db;
  late MasteredWordStore store;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = MasteredWordStore(db);
  });

  tearDown(() => db.close());

  test('mark makes the word mastered and unmark removes it', () async {
    await store.markMastered(
      canonicalWordKey: 'en:hello|sense-1',
      languageCode: 'en',
      masteredAt: DateTime.utc(2026, 11, 11),
    );

    expect(await store.isMastered('en:hello|sense-1'), isTrue);
    expect(await store.isMastered('en:other|sense-1'), isFalse);
    expect(await store.masteredWordKeys(), {'en:hello|sense-1'});

    await store.unmarkMastered('en:hello|sense-1');

    expect(await store.isMastered('en:hello|sense-1'), isFalse);
    expect(await store.masteredWordKeys(), isEmpty);
  });

  test('marking again is idempotent and keeps the first masteredAt', () async {
    await store.markMastered(
      canonicalWordKey: 'en:hello|sense-1',
      languageCode: 'en',
      masteredAt: DateTime.utc(2026, 11, 11),
    );
    await store.markMastered(
      canonicalWordKey: 'en:hello|sense-1',
      languageCode: 'en',
      masteredAt: DateTime.utc(2026, 12, 1),
    );

    final rows = await db.select(db.masteredWords).get();
    expect(rows, hasLength(1));
    expect(rows.single.masteredAt.toUtc(), DateTime.utc(2026, 11, 11));
  });
}
