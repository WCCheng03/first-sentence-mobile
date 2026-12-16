import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/application/tts_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/mimo_word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/data/pronunciation_audio_file_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/pronunciation_audio_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/pronunciation_audio.dart';

final DateTime _now = DateTime.utc(2026, 11, 7, 8);

void main() {
  test('cache hit plays without MiMo key', () async {
    final fixture = await _fixture(withKey: false, withCachedAudio: true);
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 0);
    expect(fixture.player.paths, hasLength(1));
  });

  test('cache miss without key reports missingKey from the gateway', () async {
    final fixture = await _fixture(withKey: false, withCachedAudio: false);
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.missingKey);
    expect(result.message, '请先在 AI 语音设置中配置 MiMo API Key。');
    expect(fixture.tts.calls, 1);
    expect(fixture.tts.contexts.single.provider, TtsProviderKind.mimo);
  });

  test('missing key keeps the provider-specific message', () async {
    final fixture = await _fixture(
      withKey: false,
      withCachedAudio: false,
      missingMessage: '请先在 AI 服务设置中配置 Fish Audio API Key。',
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.missingKey);
    expect(result.message, '请先在 AI 服务设置中配置 Fish Audio API Key。');
  });

  test('cache miss synthesizes once, stores and plays', () async {
    final fixture = await _fixture(withKey: true, withCachedAudio: false);
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 1);
    expect(fixture.tts.contexts.single.provider, TtsProviderKind.mimo);
    final key = fixture.cacheKeyFor('study');
    final record = await fixture.repository.find(key);
    expect(record, isNotNull);
    expect(record!.byteSize, 3);
    expect(await fixture.files.exists(record.relativePath), isTrue);
    expect(fixture.tts.lastVoice!.presetVoiceId, 'Mia');
    expect(fixture.tts.lastText, 'study');
    expect(
      fixture.tts.lastVoice!.style.instruction,
      contains(pronunciationDirectorPrompt),
    );
  });

  test('regenerate bypasses cached audio and replaces the file', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: true,
      synthesizedBytes: Uint8List.fromList([4, 5, 6]),
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.regenerate(
      'study',
      languageCode: 'en',
    );

    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 1);
    final record = await fixture.repository.find(fixture.cacheKeyFor('study'));
    expect(record, isNotNull);
    final file = await fixture.files.resolve(record!.relativePath);
    expect(file, isNotNull);
    expect(await file!.readAsBytes(), orderedEquals([4, 5, 6]));
  });

  test('failed regeneration keeps the cached pronunciation', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: true,
      ttsFailures: const [
        TtsException(TtsFailureKind.unauthorized, statusCode: 401),
      ],
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.regenerate(
      'study',
      languageCode: 'en',
    );

    expect(result.status, WordPronunciationStatus.failed);
    expect(fixture.tts.calls, 1);
    final key = fixture.cacheKeyFor('study');
    final record = await fixture.repository.find(key);
    expect(record, isNotNull);
    expect(await fixture.files.exists(record!.relativePath), isTrue);
  });

  test('superseded request does not play but keeps cache', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: false,
      gateFirstTts: true,
    );
    addTearDown(fixture.close);

    final first = fixture.pronouncer.speak('study', languageCode: 'en');
    await fixture.pronouncer.speak('travel', languageCode: 'en');
    fixture.releaseTts();
    final result = await first;

    expect(result.status, WordPronunciationStatus.superseded);
    expect(
      await fixture.repository.find(fixture.cacheKeyFor('study')),
      isNotNull,
    );
    expect(fixture.player.paths, hasLength(1));
    expect(
      fixture.player.paths.single,
      endsWith('${fixture.cacheKeyFor('travel')}.mp3'),
    );
  });

  test('playback failure removes the cache row and file', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: false,
      playerFails: true,
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    final key = fixture.cacheKeyFor('study');
    expect(result.status, WordPronunciationStatus.failed);
    expect(result.message, '发音加载失败，请稍后重试');
    expect(await fixture.repository.find(key), isNull);
    expect(
      await fixture.files.exists(
        'pronunciation/${key.substring(0, 2)}/$key.mp3',
      ),
      isFalse,
    );
  });

  test('401 is not retried', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: false,
      ttsFailures: const [
        TtsException(TtsFailureKind.unauthorized, statusCode: 401),
      ],
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.failed);
    expect(result.message, ttsSafeMessageForKind(TtsFailureKind.unauthorized));
    expect(fixture.tts.calls, 1);
  });

  test('network, 429 and 5xx retry at most twice', () async {
    for (final failure in [
      const TtsException(TtsFailureKind.network),
      const TtsException(TtsFailureKind.rateLimited, statusCode: 429),
      const TtsException(TtsFailureKind.server, statusCode: 503),
    ]) {
      final fixture = await _fixture(
        withKey: true,
        withCachedAudio: false,
        ttsFailures: [failure, failure, failure],
      );
      addTearDown(fixture.close);

      final result = await fixture.pronouncer.speak(
        'study',
        languageCode: 'en',
      );

      expect(result.status, WordPronunciationStatus.failed);
      expect(fixture.tts.calls, 3);
      expect(fixture.delayCalls(), 2);
    }
  });

  test('same cache key concurrent requests synthesize once', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: false,
      gateFirstTts: true,
    );
    addTearDown(fixture.close);

    final first = fixture.pronouncer.speak('study', languageCode: 'en');
    final second = fixture.pronouncer.speak('study', languageCode: 'en');
    fixture.releaseTts();
    final results = await Future.wait([first, second]);

    expect(results.map((result) => result.status), [
      WordPronunciationStatus.superseded,
      WordPronunciationStatus.played,
    ]);
    expect(fixture.tts.calls, 1);
  });

  test('byte-size mismatch removes the stale row and regenerates', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: true,
      cachedByteSize: 99,
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    final key = fixture.cacheKeyFor('study');
    final record = await fixture.repository.find(key);
    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 1);
    expect(record, isNotNull);
    expect(record!.byteSize, 3);
  });

  test('empty text is a no-op', () async {
    final fixture = await _fixture(withKey: true, withCachedAudio: false);
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('   ', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.superseded);
    expect(fixture.tts.calls, 0);
  });

  test('corrupted cached audio with matching size is regenerated', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: true,
      corruptCachedAudio: true,
    );
    addTearDown(fixture.close);

    final result = await fixture.pronouncer.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 1);
    final record = await fixture.repository.find(fixture.cacheKeyFor('study'));
    expect(record, isNotNull);
    expect(record!.sha256, sha256.convert([1, 2, 3]).toString());
  });

  test('prefetch caches audio without playing or superseding', () async {
    final fixture = await _fixture(withKey: true, withCachedAudio: false);
    addTearDown(fixture.close);

    await fixture.pronouncer.prefetch('travel', languageCode: 'en');

    expect(fixture.tts.calls, 1);
    expect(fixture.player.paths, isEmpty);
    expect(
      await fixture.repository.find(fixture.cacheKeyFor('travel')),
      isNotNull,
    );

    final result = await fixture.pronouncer.speak('travel', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 1);
    expect(fixture.player.paths, hasLength(1));
  });

  test('prefetch shares an in-flight synthesis with speak', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: false,
      gateFirstTts: true,
    );
    addTearDown(fixture.close);

    final prefetch = fixture.pronouncer.prefetch('study', languageCode: 'en');
    final speak = fixture.pronouncer.speak('study', languageCode: 'en');
    fixture.releaseTts();
    await prefetch;
    final result = await speak;

    expect(result.status, WordPronunciationStatus.played);
    expect(fixture.tts.calls, 1);
    expect(fixture.player.paths, hasLength(1));
  });

  test('prefetch swallows failures', () async {
    final fixture = await _fixture(
      withKey: true,
      withCachedAudio: false,
      ttsFailures: const [
        TtsException(TtsFailureKind.unauthorized, statusCode: 401),
      ],
    );
    addTearDown(fixture.close);

    await fixture.pronouncer.prefetch('study', languageCode: 'en');

    expect(await fixture.repository.find(fixture.cacheKeyFor('study')), isNull);
  });

  test('not configured default reports missingKey-style message', () async {
    final fixture = await _fixture(withKey: true, withCachedAudio: false);
    addTearDown(fixture.close);
    final unresolved = MimoWordPronouncer(
      tts: fixture.tts,
      repository: fixture.repository,
      files: fixture.files,
      player: fixture.player,
      clock: () => _now,
      resolveSelection: (_) async => null,
    );

    final result = await unresolved.speak('study', languageCode: 'en');

    expect(result.status, WordPronunciationStatus.notConfigured);
    expect(result.message, '请先在 AI 服务设置中选择默认语音合成服务');
  });
}

Future<_Fixture> _fixture({
  required bool withKey,
  required bool withCachedAudio,
  bool gateFirstTts = false,
  bool playerFails = false,
  List<Object> ttsFailures = const [],
  int? cachedByteSize,
  bool corruptCachedAudio = false,
  String missingMessage = '请先在 AI 语音设置中配置 MiMo API Key。',
  Uint8List? synthesizedBytes,
}) async {
  final root = await Directory.systemTemp.createTemp('pronunciation-service-');
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  await FishTtsSettingsRepository(db)
      .save(SpaceId.guest(), const FishTtsSettings(model: FishTtsModel.s3Pro));
  final files = PronunciationAudioFileStore(root);
  final repository = PronunciationAudioRepository(database: db, files: files);
  final tts = _FakeTts(
    gateFirst: gateFirstTts,
    hasCredential: withKey,
    failures: ttsFailures,
    missingMessage: missingMessage,
    synthesizedBytes: synthesizedBytes,
  );
  final player = _RecordingPlayer(fails: playerFails);
  var delayCalls = 0;
  final pronouncer = MimoWordPronouncer(
    tts: tts,
    repository: repository,
    files: files,
    player: player,
    clock: () => _now,
    delay: (_) async {
      delayCalls++;
    },
  );
  final fixture = _Fixture(
    root: root,
    db: db,
    files: files,
    repository: repository,
    tts: tts,
    player: player,
    pronouncer: pronouncer,
    delayCalls: () => delayCalls,
  );
  if (withCachedAudio) {
    await fixture.cacheAudio(
      text: 'study',
      languageCode: 'en',
      byteSize: cachedByteSize,
      corruptAudio: corruptCachedAudio,
    );
  }
  return fixture;
}

class _Fixture {
  _Fixture({
    required this.root,
    required this.db,
    required this.files,
    required this.repository,
    required this.tts,
    required this.player,
    required this.pronouncer,
    required this.delayCalls,
  });

  final Directory root;
  final AppDatabase db;
  final PronunciationAudioFileStore files;
  final PronunciationAudioRepository repository;
  final _FakeTts tts;
  final _RecordingPlayer player;
  final MimoWordPronouncer pronouncer;
  final int Function() delayCalls;

  String cacheKeyFor(String text) {
    final voiceId = pronunciationVoiceIdFor('en');
    return pronunciationCacheKey(
      text: text,
      languageCode: 'en',
      voiceId: voiceId,
    );
  }

  Future<void> cacheAudio({
    required String text,
    required String languageCode,
    int? byteSize,
    bool corruptAudio = false,
  }) async {
    final voiceId = pronunciationVoiceIdFor(languageCode);
    final key = pronunciationCacheKey(
      text: text,
      languageCode: languageCode,
      voiceId: voiceId,
    );
    final relativePath = await files.write(
      cacheKey: key,
      bytes: corruptAudio
          ? Uint8List.fromList([9, 8, 7])
          : Uint8List.fromList([1, 2, 3]),
    );
    await repository.upsertReady(
      PronunciationAudioRecord(
        cacheKey: key,
        text: text,
        languageCode: languageCode,
        voiceId: voiceId,
        voiceFingerprint: pronunciationVoiceFingerprint(voiceId: voiceId),
        relativePath: relativePath,
        byteSize: byteSize ?? 3,
        sha256: sha256.convert([1, 2, 3]).toString(),
        createdAt: _now,
        lastUsedAt: _now,
      ),
    );
  }

  void releaseTts() => tts.release();

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

class _FakeTts implements TtsSynthesizer {
  _FakeTts({
    required this.gateFirst,
    required this.hasCredential,
    required this.missingMessage,
    Uint8List? synthesizedBytes,
    List<Object> failures = const [],
  }) : _failures = List<Object>.of(failures),
       _synthesizedBytes = synthesizedBytes ?? Uint8List.fromList([1, 2, 3]);

  final bool gateFirst;
  final bool hasCredential;
  final String missingMessage;
  final Uint8List _synthesizedBytes;
  final List<Object> _failures;
  final Completer<void> _gate = Completer<void>();
  int calls = 0;
  final List<TtsExecutionContext> contexts = [];
  String? lastText;
  VoiceSnapshot? lastVoice;

  @override
  Future<Uint8List> synthesize({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    calls++;
    contexts.add(context);
    lastText = text;
    lastVoice = voice;
    if (gateFirst && calls == 1) {
      await _gate.future;
    }
    if (!hasCredential) {
      throw TtsException(TtsFailureKind.notConfigured, message: missingMessage);
    }
    if (_failures.isNotEmpty) {
      throw _failures.removeAt(0);
    }
    return Uint8List.fromList(_synthesizedBytes);
  }

  void release() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }
}

class _RecordingPlayer implements WordAudioPlayer {
  _RecordingPlayer({required this.fails});

  final bool fails;
  final List<String> paths = <String>[];
  int stops = 0;

  @override
  Future<void> playFile(String path) async {
    if (fails) {
      throw StateError('playback failed');
    }
    paths.add(path);
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> dispose() async {}
}
