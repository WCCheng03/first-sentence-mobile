import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../support/local_ai_fakes.dart';

final class _AudioFixture {
  _AudioFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.assets,
  });

  static Future<_AudioFixture> create() async {
    final root = await Directory.systemTemp.createTemp('local-ai-audio-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    return _AudioFixture(
      root: root,
      db: db,
      files: files,
      assets: VoiceAssetRepository(db, files),
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final VoiceAssetRepository assets;

  SegmentAudioService service(
    FakeGatewayTtsSynthesizer tts, {
    Future<void> Function(Duration)? delay,
    SpaceId? space,
    bool allowForegroundRetry = true,
  }) {
    return SegmentAudioService(
      space: space ?? SpaceId.guest(),
      tts: tts,
      assets: assets,
      files: files,
      delay: delay,
      allowForegroundRetry: allowForegroundRetry,
    );
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

Future<void> _waitUntil(bool Function() predicate) async {
  for (var i = 0; i < 100; i++) {
    if (predicate()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('condition was not reached');
}

void main() {
  late _AudioFixture fixture;

  setUp(() async {
    fixture = await _AudioFixture.create();
  });

  tearDown(() async {
    await fixture.close();
  });

  test('limiter never exceeds two concurrent TTS jobs', () async {
    final limiter = AsyncTaskLimiter(2);
    var active = 0;
    var peak = 0;

    await Future.wait(
      List.generate(
        6,
        (i) => limiter.run(() async {
          active++;
          peak = max(peak, active);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active--;
        }),
      ),
    );

    expect(peak, 2);
  });

  test('limiter releases its slot when an action throws', () async {
    final limiter = AsyncTaskLimiter(1);
    await expectLater(
      limiter.run<void>(() async => throw StateError('boom')),
      throwsStateError,
    );

    expect(await limiter.run(() async => 42), 42);
  });

  test('limiter rejects a non-positive concurrency limit', () {
    expect(() => AsyncTaskLimiter(0), throwsArgumentError);
  });

  test('playback is strictly serial and follows segment order', () async {
    final output = RecordingAudioOutput();
    final queue = AudioPlaybackQueue(output);
    addTearDown(queue.dispose);

    await queue.playInOrder(const [
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 3,
        path: '/3.mp3',
        playbackRate: 1.25,
      ),
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 1,
        path: '/1.mp3',
        playbackRate: 1.0,
      ),
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
    ]);

    expect(output.paths, ['/1.mp3', '/2.mp3', '/3.mp3']);
    expect(output.speeds, [1.0, 1.0, 1.25]);
    expect(queue.state.playing, isFalse);
  });

  test('stop prevents not-yet-started segments', () async {
    final output = RecordingAudioOutput(gateFirst: true);
    final queue = AudioPlaybackQueue(output);
    addTearDown(queue.dispose);
    final done = queue.playInOrder(const [
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 1,
        path: '/1.mp3',
        playbackRate: 1.0,
      ),
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
    ]);
    await output.firstStarted.future;

    await queue.stop();
    output.releaseFirst();
    await done;

    expect(output.paths, ['/1.mp3']);
    expect(output.stopCount, 1);
    expect(queue.state.playing, isFalse);
  });

  test('pause and resume delegate without advancing the queue', () async {
    final output = RecordingAudioOutput(gateFirst: true);
    final queue = AudioPlaybackQueue(output);
    addTearDown(queue.dispose);
    final done = queue.playInOrder(const [
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 1,
        path: '/1.mp3',
        playbackRate: 1.0,
      ),
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
    ]);
    await output.firstStarted.future;

    await queue.pause();
    expect(queue.state.paused, isTrue);
    expect(output.pauseCount, 1);
    expect(output.paths, ['/1.mp3']);

    await queue.resume();
    expect(queue.state.paused, isFalse);
    expect(output.resumeCount, 1);

    output.releaseFirst();
    await done;
    expect(output.paths, ['/1.mp3', '/2.mp3']);
  });

  test('a failed segment is skipped and later segments still play', () async {
    final output = RecordingAudioOutput(failingPaths: {'/2.mp3'});
    final queue = AudioPlaybackQueue(output);
    addTearDown(queue.dispose);

    await queue.playInOrder(const [
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 1,
        path: '/1.mp3',
        playbackRate: 1.0,
      ),
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
      PlayableAudio(
        messageId: 'm',
        segmentSeq: 3,
        path: '/3.mp3',
        playbackRate: 1.0,
      ),
    ]);

    expect(output.paths, ['/1.mp3', '/2.mp3', '/3.mp3']);
    expect(queue.state.playing, isFalse);
  });

  test('429, 500 and network errors retry twice before succeeding', () async {
    final delays = <Duration>[];
    final tts = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.rateLimited),
      const TtsException(TtsFailureKind.server),
      Uint8List.fromList([1, 2, 3]),
    ]);
    final service = fixture.service(
      tts,
      delay: (duration) async => delays.add(duration),
    );

    final path = await service.synthesizeAndStore(
      context: const TtsExecutionContext.mimo(),
      voice: VoiceSnapshot.forTest(),
      sessionId: 's',
      messageId: 'm',
      seq: 1,
      text: 'Hi',
    );

    expect(tts.calls, 3);
    expect(delays, const [
      Duration(milliseconds: 300),
      Duration(milliseconds: 600),
    ]);
    expect(path, 'spaces/guest/sessions/s/audio/m/000001.mp3');
    expect(await fixture.files.readRelative(path), [1, 2, 3]);
  });

  test('foreground failure sends exactly one synthesis request', () async {
    final tts = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.network),
      Uint8List.fromList([1]),
    ]);

    await expectLater(
      fixture
          .service(tts, allowForegroundRetry: false)
          .synthesizeAndStore(
            context: const TtsExecutionContext.mimo(),
            voice: VoiceSnapshot.forTest(),
            sessionId: 's',
            messageId: 'm',
            seq: 1,
            text: 'Hi',
          ),
      throwsA(isA<TtsException>()),
    );

    expect(tts.calls, 1);
  });

  test('TTS receives the snapshotted voice direction', () async {
    const voice = VoiceSnapshot(
      profileName: 'Mia',
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: 'Mia',
      style: VoiceStyle(customInstruction: '句尾放轻'),
    );
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([4]),
    ]);

    await fixture
        .service(tts, delay: (_) async {})
        .synthesizeAndStore(
          context: const TtsExecutionContext.mimo(),
          voice: voice,
          sessionId: 's',
          messageId: 'm',
          seq: 1,
          text: 'Hi',
        );

    expect(tts.voices, [same(voice)]);
    expect(tts.texts, ['Hi']);
    expect(tts.contexts.single.provider, TtsProviderKind.mimo);
    expect(tts.voices.single.style.instruction, contains('句尾放轻'));
  });

  test('network errors are retryable', () async {
    final tts = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.network),
      Uint8List.fromList([4]),
    ]);
    final service = fixture.service(tts, delay: (_) async {});

    await service.synthesizeAndStore(
      context: const TtsExecutionContext.mimo(),
      voice: VoiceSnapshot.forTest(),
      sessionId: 's',
      messageId: 'm',
      seq: 1,
      text: 'Hi',
    );

    expect(tts.calls, 2);
  });

  test('retry stops after two attempts', () async {
    final tts = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.rateLimited),
      const TtsException(TtsFailureKind.server),
      const TtsException(TtsFailureKind.network),
      Uint8List.fromList([1]),
    ]);
    await expectLater(
      fixture
          .service(tts, delay: (_) async {})
          .synthesizeAndStore(
            context: const TtsExecutionContext.mimo(),
            voice: VoiceSnapshot.forTest(),
            sessionId: 's',
            messageId: 'm',
            seq: 1,
            text: 'Hi',
          ),
      throwsA(isA<TtsException>()),
    );
    expect(tts.calls, 3);
  });

  test('401 and invalid responses are not retried', () async {
    final unauthorized = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.unauthorized),
    ]);
    await expectLater(
      fixture
          .service(unauthorized, delay: (_) async {})
          .synthesizeAndStore(
            context: const TtsExecutionContext.mimo(),
            voice: VoiceSnapshot.forTest(),
            sessionId: 's',
            messageId: 'm',
            seq: 1,
            text: 'Hi',
          ),
      throwsA(isA<TtsException>()),
    );
    expect(unauthorized.calls, 1);

    final invalid = FakeGatewayTtsSynthesizer([
      const TtsException(TtsFailureKind.invalidResponse),
    ]);
    await expectLater(
      fixture
          .service(invalid, delay: (_) async {})
          .synthesizeAndStore(
            context: const TtsExecutionContext.mimo(),
            voice: VoiceSnapshot.forTest(),
            sessionId: 's',
            messageId: 'm',
            seq: 1,
            text: 'Hi',
          ),
      throwsA(isA<TtsException>()),
    );
    expect(invalid.calls, 1);
  });

  test('empty audio uses provider-neutral failure copy', () async {
    for (final context in const [
      TtsExecutionContext.mimo(),
      TtsExecutionContext.fish(
        model: FishTtsModel.s3Pro,
        referenceId: 'fish-reference',
      ),
    ]) {
      final tts = FakeGatewayTtsSynthesizer([Uint8List(0)]);

      try {
        await fixture
            .service(tts, delay: (_) async {})
            .synthesizeAndStore(
              context: context,
              voice: VoiceSnapshot.forTest(),
              sessionId: 's',
              messageId: 'm',
              seq: 1,
              text: 'Hi',
            );
        fail('expected empty audio to fail for ${context.provider.name}');
      } on TtsException catch (error) {
        expect(error.kind, TtsFailureKind.invalidResponse);
        expect(error.message, 'TTS 服务返回了空音频');
        expect(error.message, isNot(contains('MiMo')));
      }
    }
  });

  test(
    'tagged invalid response retries once without performance tags',
    () async {
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(TtsFailureKind.invalidResponse),
        Uint8List.fromList([7, 8, 9]),
      ]);
      final delays = <Duration>[];
      final service = fixture.service(
        tts,
        delay: (duration) async => delays.add(duration),
      );

      final path = await service.synthesizeAndStore(
        context: const TtsExecutionContext.mimo(),
        voice: VoiceSnapshot.forTest(),
        sessionId: 's',
        messageId: 'm',
        seq: 1,
        text: '[低声]Hello.',
      );

      expect(tts.calls, 2);
      expect(tts.texts, ['[低声]Hello.', 'Hello.']);
      expect(delays, isEmpty);
      expect(await fixture.files.readRelative(path), [7, 8, 9]);
    },
  );

  test(
    'cancelled tagged request is not retried without performance tags',
    () async {
      final token = CancelToken()..cancel('stopped');
      final tts = FakeGatewayTtsSynthesizer([
        const TtsException(TtsFailureKind.invalidResponse),
      ]);

      await expectLater(
        fixture
            .service(tts, delay: (_) async {})
            .synthesizeAndStore(
              context: const TtsExecutionContext.mimo(),
              voice: VoiceSnapshot.forTest(),
              sessionId: 's',
              messageId: 'm',
              seq: 1,
              text: '[低声]Hello.',
              cancelToken: token,
            ),
        throwsA(isA<TtsException>()),
      );

      expect(tts.calls, 1);
    },
  );

  test('clone snapshots load the sample and pass Base64 to TTS', () async {
    final sample = Uint8List.fromList([0x52, 0x49, 0x46, 0x46]);
    final asset = await fixture.assets.createCloneAsset(
      space: SpaceId.guest(),
      bytes: sample,
      mimeType: 'audio/wav',
      fileName: 'sample.wav',
    );
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([9, 8, 7]),
    ]);
    final token = CancelToken();
    final service = fixture.service(tts, delay: (_) async {});

    await service.synthesizeAndStore(
      context: const TtsExecutionContext.mimo(),
      voice: VoiceSnapshot.forTest(
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
        sampleSha256: asset.sha256,
      ),
      sessionId: 's',
      messageId: 'm',
      seq: 2,
      text: 'Clone',
      cancelToken: token,
    );

    expect(tts.cloneSamples.single, base64Encode(sample));
    expect(tts.cancelTokens.single, same(token));
  });

  test('segment audio service is bound to one space', () async {
    final tts = FakeGatewayTtsSynthesizer([
      Uint8List.fromList([5]),
    ]);
    final service = fixture.service(tts, space: SpaceId.forUser(4));

    final path = await service.synthesizeAndStore(
      context: const TtsExecutionContext.mimo(),
      voice: VoiceSnapshot.forTest(),
      sessionId: 's',
      messageId: 'm',
      seq: 1,
      text: 'Hi',
    );

    expect(path, 'spaces/user_4/sessions/s/audio/m/000001.mp3');
  });
  test('incremental playback waits for the missing earlier segment', () async {
    final output = RecordingAudioOutput();
    final queue = IncrementalPlaybackQueue(output);
    addTearDown(queue.dispose);

    await queue.beginMessage('m');
    await queue.acceptReady(
      const PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
    );
    expect(output.paths, isEmpty);

    await queue.acceptReady(
      const PlayableAudio(
        messageId: 'm',
        segmentSeq: 1,
        path: '/1.mp3',
        playbackRate: 1.0,
      ),
    );
    await _waitUntil(() => output.paths.length == 2);
    await queue.markSynthesisComplete('m');

    expect(output.paths, ['/1.mp3', '/2.mp3']);
  });

  test('incremental playback skips a failed segment', () async {
    final output = RecordingAudioOutput();
    final queue = IncrementalPlaybackQueue(output);
    addTearDown(queue.dispose);

    await queue.beginMessage('m');
    await queue.acceptReady(
      const PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
    );
    await queue.acceptFailure('m', 1);
    await queue.markSynthesisComplete('m');
    await _waitUntil(() => output.paths.length == 1);

    expect(output.paths, ['/2.mp3']);
  });

  test('incremental playback stop prevents later segments', () async {
    final output = RecordingAudioOutput(gateFirst: true);
    final queue = IncrementalPlaybackQueue(output);
    addTearDown(queue.dispose);

    await queue.beginMessage('m');
    await queue.acceptReady(
      const PlayableAudio(
        messageId: 'm',
        segmentSeq: 1,
        path: '/1.mp3',
        playbackRate: 1.0,
      ),
    );
    await output.firstStarted.future;
    await queue.acceptReady(
      const PlayableAudio(
        messageId: 'm',
        segmentSeq: 2,
        path: '/2.mp3',
        playbackRate: 1.0,
      ),
    );
    await queue.stop();
    output.releaseFirst();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(output.paths, ['/1.mp3']);
  });
}
