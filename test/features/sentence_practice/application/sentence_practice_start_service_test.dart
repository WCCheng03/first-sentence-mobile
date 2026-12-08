import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_start_service.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_content_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_generator.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_settings_store.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_content_resolver.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_errors.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 12, 7, 9);

void main() {
  late AppDatabase db;
  late _FakeStructuredLlmClient llm;
  late SentencePracticeGenerator generator;
  late SentencePracticeRepository repository;
  late SentencePracticeSettingsStore settingsStore;
  late SentencePracticeContentResolver resolver;
  late LearningLibraryRepository library;
  late SentencePracticeStartService start;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await _insertLanguage(db, code: 'en', name: '英语');
    await _insertLanguage(db, code: 'fr', name: '法语');
    llm = _FakeStructuredLlmClient(_questionsPayload(count: 5));
    generator = SentencePracticeGenerator(llm: llm);
    repository = SentencePracticeRepository(db, clock: () => _now);
    settingsStore = SentencePracticeSettingsStore(db);
    library = LearningLibraryRepository(db);
    resolver = SentencePracticeContentResolver(
      DatabaseSentencePracticeCandidateReader(db, library: library),
    );
    start = SentencePracticeStartService(
      space: SpaceId.guest(),
      library: library,
      resolver: resolver,
      generator: generator,
      repository: repository,
      settingsStore: settingsStore,
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('start resolves, generates and persists session plus prompts', () async {
    final snapshot = await start.start(
      config: _config(languageCode: 'fr', topic: '旅行'),
    );

    expect(snapshot.session.languageCode, 'fr');
    expect(snapshot.items, hasLength(5));
    expect(snapshot.items.map((item) => item.sortIndex), [0, 1, 2, 3, 4]);
    expect(
      await settingsStore.read(),
      _config(languageCode: 'fr', topic: '旅行').settings,
    );
    expect(llm.calls, 1);
  });

  test('rejects a language that is not installed before generation', () async {
    await expectLater(
      start.start(
        config: _config(languageCode: 'de', languageName: '德语'),
      ),
      throwsA(isA<SentencePracticeValidationException>()),
    );

    expect(llm.calls, 0);
    expect(await repository.watchSummaries().first, isEmpty);
    expect(await settingsStore.read(), const SentencePracticeSettings());
  });

  test('cancelled generation creates no session', () async {
    final token = CancelToken();
    llm.gate = Completer<void>();
    final pending = start.start(config: _config(), cancelToken: token);
    await llm.requested.future;
    token.cancel('user');
    llm.gate!.complete();

    await expectLater(pending, throwsA(anything));
    expect(await repository.watchSummaries().first, isEmpty);
    expect(await settingsStore.read(), const SentencePracticeSettings());
  });

  test(
    'cancellation during settings persistence removes the committed session',
    () async {
      final gatedSettings = _GatedSettingsStore(db);
      start = SentencePracticeStartService(
        space: SpaceId.guest(),
        library: library,
        resolver: resolver,
        generator: generator,
        repository: repository,
        settingsStore: gatedSettings,
      );
      final token = CancelToken();

      final pending = start.start(config: _config(), cancelToken: token);
      await gatedSettings.writeStarted.future;
      expect(await repository.watchSummaries().first, hasLength(1));

      token.cancel('user');
      gatedSettings.releaseWrite();

      await expectLater(
        pending,
        throwsA(isA<SentencePracticeGenerationException>()),
      );
      expect(await repository.watchSummaries().first, isEmpty);
    },
  );

  test(
    'generation failure creates no session and writes no settings',
    () async {
      llm.result = <String, Object?>{'questions': <Object?>[]};

      await expectLater(
        start.start(config: _config()),
        throwsA(isA<SentencePracticeGenerationException>()),
      );

      expect(await repository.watchSummaries().first, isEmpty);
      expect(await settingsStore.read(), const SentencePracticeSettings());
    },
  );

  test('settings write failure does not delete the created session', () async {
    start = SentencePracticeStartService(
      space: SpaceId.guest(),
      library: library,
      resolver: resolver,
      generator: generator,
      repository: repository,
      settingsStore: _ThrowingSettingsStore(db),
    );

    final snapshot = await start.start(config: _config());

    expect(await repository.loadSession(snapshot.session.id), isNotNull);
    expect(await repository.watchSummaries().first, hasLength(1));
  });
}

SentencePracticeConfig _config({
  String languageCode = 'en',
  String languageName = '英语',
  SentencePracticeExerciseMode exerciseMode =
      SentencePracticeExerciseMode.sentence,
  String topic = '',
  SentencePracticeDifficulty difficulty = SentencePracticeDifficulty.a1,
  int questionCount = 5,
}) {
  return SentencePracticeConfig(
    languageCode: languageCode,
    languageName: languageName,
    exerciseMode: exerciseMode,
    topic: topic,
    difficulty: difficulty,
    questionCount: questionCount,
  );
}

Future<void> _insertLanguage(
  AppDatabase db, {
  required String code,
  required String name,
}) {
  return db
      .into(db.learningLanguages)
      .insert(
        LearningLanguagesCompanion.insert(
          code: code,
          name: name,
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Map<String, Object?> _questionsPayload({required int count}) {
  return <String, Object?>{
    'questions': [
      for (var index = 0; index < count; index++)
        <String, Object?>{
          'type': 'sentence',
          'targetExpression': 'target expression ${index + 1}',
          'targetExpressionGloss': '目标释义 ${index + 1}',
          'situation': '情境 ${index + 1}',
          'sourceText': null,
          'instruction': '请用目标表达说 1 句英语。',
          'suggestedSentenceCount': 1,
        },
    ],
  };
}

class _FakeStructuredLlmClient implements StructuredLlmClient {
  _FakeStructuredLlmClient(this.result);

  Object? result;
  Completer<void>? gate;
  final Completer<void> requested = Completer<void>();
  int calls = 0;

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    calls++;
    if (!requested.isCompleted) requested.complete();
    final pendingGate = gate;
    if (pendingGate != null) await pendingGate.future;

    final value = result;
    if (value is Map) {
      final map = value.map((key, item) => MapEntry(key.toString(), item));
      return StructuredLlmResult(value: map, rawText: jsonEncode(map));
    }
    if (value is String) {
      return StructuredLlmResult(value: null, rawText: value);
    }
    throw StateError('Fake result is not configured.');
  }
}

class _ThrowingSettingsStore extends SentencePracticeSettingsStore {
  _ThrowingSettingsStore(super.database);

  @override
  Future<void> write(SentencePracticeSettings settings) async {
    throw StateError('settings unavailable');
  }
}

class _GatedSettingsStore extends SentencePracticeSettingsStore {
  _GatedSettingsStore(super.database);

  final Completer<void> writeStarted = Completer<void>();
  final Completer<void> _writeRelease = Completer<void>();

  void releaseWrite() {
    if (!_writeRelease.isCompleted) {
      _writeRelease.complete();
    }
  }

  @override
  Future<void> write(SentencePracticeSettings settings) async {
    if (!writeStarted.isCompleted) {
      writeStarted.complete();
    }
    await _writeRelease.future;
    await super.write(settings);
  }
}
