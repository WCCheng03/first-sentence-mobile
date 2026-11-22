import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_word_detail_screen.dart';

CanonicalWord _word() {
  return CanonicalWord(
    key: canonicalWordKeyForTest,
    languageCode: 'en',
    headword: 'meeting',
    definitions: const ['会议'],
    senseKey: 'meeting',
    forms: const [LearningForm(key: 'base', text: 'meeting')],
    questions: const [],
  );
}

const String canonicalWordKeyForTest = 'en:meeting|meeting';

void main() {
  late AppDatabase db;
  late MasteredWordStore store;
  late LearningLibraryRepository library;
  late StudyRepository study;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    store = MasteredWordStore(db);
    library = LearningLibraryRepository(db);
    study = StudyRepository(db, library: library);
  });

  Widget screen(LearningWordDetailData data) {
    return ProviderScope(
      overrides: [
        masteredWordStoreProvider.overrideWithValue(store),
        libraryRepositoryProvider.overrideWithValue(library),
        studyRepositoryProvider.overrideWithValue(study),
      ],
      child: MaterialApp(
        theme: buildAppTheme(),
        home: LearningWordDetailScreen(
          planId: 'plan-1',
          wordId: data.word.key,
          data: data,
        ),
      ),
    );
  }

  testWidgets('word detail offers master and unmaster actions', (tester) async {
    final word = _word();
    final unmastered = LearningWordDetailData(
      planId: 'plan-1',
      word: word,
      card: null,
      history: const [],
    );
    await tester.pumpWidget(screen(unmastered));

    expect(find.text('标记为已掌握'), findsOneWidget);
    await tester.tap(find.text('标记为已掌握'));
    await tester.pumpAndSettle();
    expect(await store.isMastered(word.key), isTrue);

    await tester.pumpWidget(
      screen(
        LearningWordDetailData(
          planId: 'plan-1',
          word: word,
          card: null,
          history: const [],
          mastered: true,
        ),
      ),
    );
    expect(find.text('已掌握'), findsOneWidget);
    expect(find.text('取消掌握'), findsOneWidget);

    await tester.tap(find.text('取消掌握'));
    await tester.pumpAndSettle();
    expect(await store.isMastered(word.key), isFalse);
  });
}
