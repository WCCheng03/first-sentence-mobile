import 'dart:async';

import 'package:dio/dio.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_config_controller.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

const _english = LearningLanguage(code: 'en', name: '英语');
const _french = LearningLanguage(code: 'fr', name: '法语');
const _chinese = LearningLanguage(code: 'zh', name: '中文');

void main() {
  test('defaults to the installed plan language and keeps only installed languages', () async {
    final controller = _controller(
      languages: const [_english, _french],
      planLanguageCode: 'fr',
    );

    await controller.load();

    expect(controller.state.config.languageCode, 'fr');
    expect(controller.state.config.languageName, '法语');
    expect(controller.state.languages.map((language) => language.code), [
      'en',
      'fr',
    ]);
  });

  test('defaults to English when there is no active plan', () async {
    final controller = _controller(languages: const [_chinese, _english]);

    await controller.load();

    expect(controller.state.config.languageCode, 'en');
    expect(controller.state.config.languageName, '英语');
  });

  test(
    'a plan change during generation controls the next exercise language',
    () async {
      final gate = Completer<SentencePracticeSessionSnapshot>();
      final controller = _controller(
        languages: const [_english, _french],
        planLanguageCode: 'fr',
        startSession: ({required config, cancelToken}) => gate.future,
      );
      await controller.load();
      final config = controller.state.config;
      final pending = controller.start();

      controller.reconcilePlanLanguage('en');
      gate.complete(_snapshot(config, id: 'session.old-language'));
      await pending;

      expect(controller.state.config.languageCode, 'en');
      expect(controller.state.config.languageName, '英语');
    },
  );

  test(
    'Chinese restores an illegal mode as sentence and exposes the reason',
    () async {
      final controller = _controller(
        languages: const [_chinese, _english],
        planLanguageCode: 'zh',
        settings: const SentencePracticeSettings(
          exerciseMode: SentencePracticeExerciseMode.mixed,
          topic: '旅行',
          difficulty: SentencePracticeDifficulty.b1,
          questionCount: 7,
        ),
      );

      await controller.load();

      expect(
        controller.state.config.exerciseMode,
        SentencePracticeExerciseMode.sentence,
      );
      expect(controller.state.modeRestrictionVisible, isTrue);
      expect(controller.state.config.topic, '旅行');
      expect(controller.state.config.difficulty, SentencePracticeDifficulty.b1);
      expect(controller.state.config.questionCount, 7);
    },
  );

  test('Chinese rejects translation and mixed selection', () async {
    final controller = _controller(
      languages: const [_chinese],
      planLanguageCode: 'zh',
    );
    await controller.load();
    controller.setExerciseMode(SentencePracticeExerciseMode.translation);

    expect(
      controller.state.config.exerciseMode,
      SentencePracticeExerciseMode.sentence,
    );
    expect(controller.state.modeRestrictionVisible, isTrue);
  });

  test('privacy notice is hidden after acknowledgement and the preference is written', () async {
    final persistence = _FakePersistence(privacyAcknowledged: false);
    final controller = _controller(persistence: persistence);
    await controller.load();

    expect(controller.state.privacyNoticeVisible, isTrue);
    await controller.acknowledgePrivacyNotice();

    expect(controller.state.privacyNoticeVisible, isFalse);
    expect(persistence.acknowledgements, 1);
  });

  test(
    'successful start returns the session ID and closes the busy gate',
    () async {
      final controller = _controller(
        startSession: ({required config, cancelToken}) async {
          return _snapshot(config, id: 'session.1');
        },
      );
      await controller.load();

      final sessionId = await controller.start();

      expect(sessionId, 'session.1');
      expect(controller.state.starting, isFalse);
      expect(controller.state.errorMessage, isNull);
    },
  );

  test(
    'start disables duplicate submissions while generation is running',
    () async {
      final gate = Completer<SentencePracticeSessionSnapshot>();
      var calls = 0;
      final controller = _controller(
        startSession: ({required config, cancelToken}) {
          calls++;
          return gate.future;
        },
      );
      await controller.load();

      final first = controller.start();
      await Future<void>.delayed(Duration.zero);
      final second = await controller.start();

      expect(second, isNull);
      expect(calls, 1);
      expect(controller.state.starting, isTrue);

      gate.complete(_snapshot(controller.state.config, id: 'session.2'));
      expect(await first, 'session.2');
      expect(controller.state.starting, isFalse);
    },
  );

  test(
    'cancelStart cancels the active generation and suppresses its session',
    () async {
      final gate = Completer<SentencePracticeSessionSnapshot>();
      CancelToken? receivedCancelToken;
      final controller = _controller(
        startSession: ({required config, cancelToken}) {
          receivedCancelToken = cancelToken;
          return gate.future;
        },
      );
      await controller.load();

      final pendingStart = controller.start();
      await Future<void>.delayed(Duration.zero);

      expect(receivedCancelToken, isNotNull);
      controller.cancelStart();
      expect(receivedCancelToken!.isCancelled, isTrue);

      gate.complete(
        _snapshot(controller.state.config, id: 'session.cancelled'),
      );

      expect(await pendingStart, isNull);
      expect(controller.state.starting, isFalse);
      expect(controller.state.lastSessionId, isNull);
      expect(controller.state.errorMessage, contains('取消'));
    },
  );

  test('disposing the controller cancels an active generation', () async {
    final gate = Completer<SentencePracticeSessionSnapshot>();
    CancelToken? receivedCancelToken;
    final controller = _controller(
      startSession: ({required config, cancelToken}) {
        receivedCancelToken = cancelToken;
        return gate.future;
      },
    );
    await controller.load();

    final pendingStart = controller.start();
    await Future<void>.delayed(Duration.zero);
    expect(receivedCancelToken, isNotNull);

    controller.dispose();

    expect(receivedCancelToken!.isCancelled, isTrue);
    gate.complete(
      _snapshot(
        const SentencePracticeConfig(
          languageCode: 'en',
          languageName: 'English',
          exerciseMode: SentencePracticeExerciseMode.sentence,
          topic: '',
          difficulty: SentencePracticeDifficulty.a1,
          questionCount: 5,
        ),
        id: 'session.disposed',
      ),
    );
    expect(await pendingStart, isNull);
  });
}

SentencePracticeConfigController _controller({
  List<LearningLanguage> languages = const [_english],
  String? planLanguageCode,
  SentencePracticeSettings settings = SentencePracticeSettings.defaults,
  bool privacyAcknowledged = false,
  _FakePersistence? persistence,
  SentencePracticeStartCallback? startSession,
}) {
  return SentencePracticeConfigController(
    installedLanguages: languages,
    planLanguageCode: planLanguageCode,
    persistence:
        persistence ??
        _FakePersistence(
          settings: settings,
          privacyAcknowledged: privacyAcknowledged,
        ),
    startSession:
        startSession ??
        ({required config, cancelToken}) async =>
            _snapshot(config, id: 'session.default'),
  );
}

class _FakePersistence implements SentencePracticeConfigPersistence {
  _FakePersistence({
    this.settings = SentencePracticeSettings.defaults,
    this.privacyAcknowledged = false,
  });

  final SentencePracticeSettings settings;
  final bool privacyAcknowledged;
  int acknowledgements = 0;

  @override
  Future<void> acknowledgePrivacyNotice() async {
    acknowledgements++;
  }

  @override
  Future<bool> hasAcknowledgedPrivacyNotice() async => privacyAcknowledged;

  @override
  Future<SentencePracticeSettings> readSettings() async => settings;
}

SentencePracticeSessionSnapshot _snapshot(
  SentencePracticeConfig config, {
  required String id,
}) {
  final now = DateTime.utc(2026, 12, 7, 9);
  return SentencePracticeSessionSnapshot(
    session: SentencePracticeSession(
      id: id,
      languageCode: config.languageCode,
      languageName: config.languageName,
      exerciseMode: config.exerciseMode,
      difficulty: config.difficulty,
      topic: config.topic,
      contentSource: SentencePracticeContentSource.topic,
      sourcePlanId: null,
      questionCount: config.questionCount,
      status: SentencePracticeSessionStatus.inProgress,
      createdAt: now,
      updatedAt: now,
    ),
    items: const [],
    attempts: const [],
  );
}
