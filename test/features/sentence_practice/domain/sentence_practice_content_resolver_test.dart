import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_content_resolver.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late _FakeCandidateReader fake;
  late SentencePracticeContentResolver resolver;

  setUp(() {
    fake = _FakeCandidateReader();
    resolver = SentencePracticeContentResolver(fake);
  });

  test('topic wins and does not hard-bind plan words', () async {
    final selection = await resolver.resolve(_config(topic: '旅行'));

    expect(selection.contentSource, SentencePracticeContentSource.topic);
    expect(selection.targetWords, isEmpty);
    expect(fake.readPlanCalls, 0);
    expect(fake.readLanguageCalls, 0);
  });

  test('same-language plan words rank due, active, new', () async {
    fake.planWords = [
      _word('new', activity: false, due: false),
      _word('active', activity: true, due: false),
      _word('due', activity: true, due: true),
    ];

    final selection = await resolver.resolve(_config(topic: ''));

    expect(selection.contentSource, SentencePracticeContentSource.currentPlan);
    expect(selection.sourcePlanId, 'plan.en');
    expect(selection.targetWords.map((word) => word.headword), [
      'due',
      'active',
      'new',
    ]);
  });

  test(
    'language override uses that language library then AI fallback',
    () async {
      fake.planId = null;
      fake.languageWords = [_word('voyager', gloss: '旅行')];

      final library = await resolver.resolve(
        _config(languageCode: 'fr', topic: ''),
      );

      expect(
        library.contentSource,
        SentencePracticeContentSource.languageLibrary,
      );
      expect(library.targetWords.single.headword, 'voyager');
      expect(library.targetWords.single.gloss, '旅行');

      fake.languageWords = const [];
      final fallback = await resolver.resolve(
        _config(languageCode: 'fr', topic: ''),
      );
      expect(fallback.contentSource, SentencePracticeContentSource.aiFallback);
    },
  );

  test(
    'candidate list is capped at 24 with normalized headword dedupe',
    () async {
      fake.planWords = [
        for (var index = 0; index < 30; index++) _word('word-$index'),
        _word('WORD-0'),
      ];

      final selection = await resolver.resolve(_config(topic: ''));

      expect(selection.targetWords, hasLength(24));
      expect(
        selection.targetWords
            .map((word) => word.headword.toLowerCase())
            .toSet(),
        hasLength(24),
      );
    },
  );

  test('database read failure becomes AI fallback', () async {
    fake.error = StateError('database unavailable');

    final selection = await resolver.resolve(_config(topic: ''));

    expect(selection.contentSource, SentencePracticeContentSource.aiFallback);
    expect(selection.targetWords, isEmpty);
  });
}

class _FakeCandidateReader extends SentencePracticeCandidateReader {
  String? planId = 'plan.en';
  List<SentencePracticeCandidateWord> planWords = const [];
  List<SentencePracticeCandidateWord> languageWords = const [];
  Object? error;
  int readPlanCalls = 0;
  int readLanguageCalls = 0;

  @override
  Future<String?> readPlanId(String languageCode) async {
    if (error != null) throw error!;
    return planId;
  }

  @override
  Future<List<SentencePracticeCandidateWord>> readPlanWords(
    String languageCode,
  ) async {
    readPlanCalls++;
    if (error != null) throw error!;
    return planWords;
  }

  @override
  Future<List<SentencePracticeCandidateWord>> readLanguageWords(
    String languageCode,
  ) async {
    readLanguageCalls++;
    if (error != null) throw error!;
    return languageWords;
  }
}

SentencePracticeCandidateWord _word(
  String headword, {
  String? gloss,
  bool activity = false,
  bool due = false,
}) {
  return SentencePracticeCandidateWord(
    headword: headword,
    gloss: gloss,
    hasLearningActivity: activity,
    isDue: due,
  );
}

SentencePracticeConfig _config({
  String languageCode = 'en',
  String topic = '',
}) {
  return SentencePracticeConfig(
    languageCode: languageCode,
    languageName: languageCode == 'fr' ? '法语' : '英语',
    exerciseMode: SentencePracticeExerciseMode.sentence,
    topic: topic,
    difficulty: SentencePracticeDifficulty.a1,
    questionCount: 5,
  );
}
