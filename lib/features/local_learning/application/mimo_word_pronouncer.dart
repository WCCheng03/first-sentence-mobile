import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../../local_ai/data/mimo_key_store.dart';
import '../../local_ai/data/mimo_tts_client.dart';
import '../../local_ai/domain/local_ai_models.dart';
import '../../local_ai/domain/mimo_exception.dart';
import '../../local_ai/domain/space_id.dart';
import '../data/pronunciation_audio_file_store.dart';
import '../data/pronunciation_audio_repository.dart';
import '../domain/pronunciation_audio.dart';
import 'word_pronouncer.dart';

const String _missingKeyMessage = '请先在 AI 语音设置中配置 MiMo API Key。';
const String _playbackFailureMessage = '发音加载失败，请稍后重试';

abstract interface class WordAudioPlayer {
  Future<void> playFile(String path);

  Future<void> stop();

  Future<void> dispose();
}

class JustAudioWordPlayer implements WordAudioPlayer {
  JustAudioWordPlayer({AudioPlayer? player})
    : _player = player ?? AudioPlayer();

  final AudioPlayer _player;
  bool _disposed = false;

  @override
  Future<void> playFile(String path) async {
    if (_disposed) {
      return;
    }
    await _player.stop();
    await _player.setFilePath(path);
    unawaited(
      _player.play().catchError((Object error) {
        _debugFailure('Word pronunciation playback failed', error);
      }),
    );
  }

  @override
  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    await _player.stop();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _player.dispose();
  }
}

class MimoWordPronouncer implements WordPronouncer {
  factory MimoWordPronouncer({
    required TtsSynthesizer tts,
    required MimoKeyStore keyStore,
    required PronunciationAudioRepository repository,
    required PronunciationAudioFileStore files,
    required WordAudioPlayer player,
    required SpaceId space,
    required DateTime Function() clock,
    Future<void> Function(Duration duration)? delay,
  }) {
    return MimoWordPronouncer._(
      tts,
      keyStore,
      repository,
      files,
      player,
      space,
      clock,
      delay ?? _defaultDelay,
    );
  }

  MimoWordPronouncer._(
    this._tts,
    this._keyStore,
    this._repository,
    this._files,
    this._player,
    this._space,
    this._clock,
    this._delay,
  );

  final TtsSynthesizer _tts;
  final MimoKeyStore _keyStore;
  final PronunciationAudioRepository _repository;
  final PronunciationAudioFileStore _files;
  final WordAudioPlayer _player;
  final SpaceId _space;
  final DateTime Function() _clock;
  final Future<void> Function(Duration duration) _delay;
  final Map<String, Future<PronunciationAudioRecord>> _inFlight = {};

  int _playbackGeneration = 0;

  @override
  Future<WordPronunciationResult> speak(
    String text, {
    String? languageCode,
  }) async {
    final spokenText = text.trim();
    if (spokenText.isEmpty) {
      return const WordPronunciationResult(
        status: WordPronunciationStatus.superseded,
      );
    }

    final generation = ++_playbackGeneration;
    await _stopPlayback();

    final voiceId = pronunciationVoiceIdFor(languageCode);
    final cacheKey = pronunciationCacheKey(
      text: spokenText,
      languageCode: languageCode,
      voiceId: voiceId,
    );

    try {
      final cached = await _repository.find(cacheKey);
      if (cached != null) {
        final size = await _files.byteSize(cached.relativePath);
        if (size == cached.byteSize) {
          await _repository.touch(cacheKey, _clock());
          return await _playIfCurrent(
            generation: generation,
            cacheKey: cacheKey,
            relativePath: cached.relativePath,
          );
        }
        await _removeStaleEntry(cacheKey, cached.relativePath);
      }
    } catch (error) {
      _debugFailure('Word pronunciation cache lookup failed', error);
    }

    final String? apiKey;
    try {
      apiKey = await _keyStore.read(_space);
    } on MimoKeyStorageException {
      return const WordPronunciationResult(
        status: WordPronunciationStatus.failed,
        message: _playbackFailureMessage,
      );
    }
    if (apiKey == null || apiKey.trim().isEmpty) {
      return const WordPronunciationResult(
        status: WordPronunciationStatus.missingKey,
        message: _missingKeyMessage,
      );
    }

    try {
      final record = await _sharedSynthesis(
        cacheKey: cacheKey,
        text: spokenText,
        languageCode: languageCode,
        voiceId: voiceId,
        apiKey: apiKey,
      );
      return await _playIfCurrent(
        generation: generation,
        cacheKey: cacheKey,
        relativePath: record.relativePath,
      );
    } on MimoException catch (error) {
      return WordPronunciationResult(
        status: WordPronunciationStatus.failed,
        message: mimoSafeMessageForKind(error.kind),
      );
    } catch (error) {
      _debugFailure('Word pronunciation synthesis failed', error);
      return const WordPronunciationResult(
        status: WordPronunciationStatus.failed,
        message: _playbackFailureMessage,
      );
    }
  }

  @override
  Future<void> stop() async {
    _playbackGeneration++;
    await _stopPlayback();
  }

  Future<PronunciationAudioRecord> _sharedSynthesis({
    required String cacheKey,
    required String text,
    required String? languageCode,
    required String voiceId,
    required String apiKey,
  }) {
    final existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }

    final future = _synthesizeAndStore(
      cacheKey: cacheKey,
      text: text,
      languageCode: languageCode,
      voiceId: voiceId,
      apiKey: apiKey,
    );
    _inFlight[cacheKey] = future;
    unawaited(
      future.then<void>(
        (_) => _removeInFlight(cacheKey, future),
        onError: (Object _, StackTrace __) {
          _removeInFlight(cacheKey, future);
        },
      ),
    );
    return future;
  }

  void _removeInFlight(
    String cacheKey,
    Future<PronunciationAudioRecord> future,
  ) {
    if (identical(_inFlight[cacheKey], future)) {
      _inFlight.remove(cacheKey);
    }
  }

  Future<PronunciationAudioRecord> _synthesizeAndStore({
    required String cacheKey,
    required String text,
    required String? languageCode,
    required String voiceId,
    required String apiKey,
  }) async {
    final bytes = await _synthesizeWithRetry(
      apiKey: apiKey,
      voiceId: voiceId,
      text: text,
    );
    final sha256Hex = sha256.convert(bytes).toString();
    final relativePath = await _files.write(cacheKey: cacheKey, bytes: bytes);
    final now = _clock();
    final record = PronunciationAudioRecord(
      cacheKey: cacheKey,
      text: text,
      languageCode: languageCode,
      voiceId: voiceId,
      voiceFingerprint: pronunciationVoiceFingerprint(voiceId: voiceId),
      relativePath: relativePath,
      byteSize: bytes.length,
      sha256: sha256Hex,
      createdAt: now,
      lastUsedAt: now,
    );
    try {
      await _repository.upsertReady(record);
    } catch (_) {
      await _deleteFileBestEffort(relativePath);
      rethrow;
    }
    unawaited(_pruneBestEffort());
    return record;
  }

  Future<Uint8List> _synthesizeWithRetry({
    required String apiKey,
    required String voiceId,
    required String text,
  }) async {
    final voice = VoiceSnapshot(
      profileName: '单词发音',
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: voiceId,
      style: const VoiceStyle(),
    );
    var retries = 0;
    while (true) {
      try {
        final bytes = await _tts.synthesize(
          apiKey: apiKey,
          voice: voice,
          text: text,
          directorPrompt: pronunciationDirectorPrompt,
        );
        if (bytes.isEmpty) {
          throw const MimoException(MimoFailureKind.invalidResponse);
        }
        return bytes;
      } on MimoException catch (error) {
        if (!_isRetryable(error.kind) || retries >= 2) {
          rethrow;
        }
        await _delay(Duration(milliseconds: 250 * (1 << retries)));
        retries++;
      }
    }
  }

  Future<WordPronunciationResult> _playIfCurrent({
    required int generation,
    required String cacheKey,
    required String relativePath,
  }) async {
    if (generation != _playbackGeneration) {
      return const WordPronunciationResult(
        status: WordPronunciationStatus.superseded,
      );
    }
    try {
      final file = await _files.resolve(relativePath);
      if (file == null) {
        await _deleteCacheEntryBestEffort(cacheKey, relativePath);
        return const WordPronunciationResult(
          status: WordPronunciationStatus.failed,
          message: _playbackFailureMessage,
        );
      }
      if (generation != _playbackGeneration) {
        return const WordPronunciationResult(
          status: WordPronunciationStatus.superseded,
        );
      }
      await _player.playFile(file.path);
      if (generation != _playbackGeneration) {
        await _player.stop();
        return const WordPronunciationResult(
          status: WordPronunciationStatus.superseded,
        );
      }
      return const WordPronunciationResult(
        status: WordPronunciationStatus.played,
      );
    } catch (error) {
      _debugFailure('Word pronunciation playback failed', error);
      await _deleteCacheEntryBestEffort(cacheKey, relativePath);
      return const WordPronunciationResult(
        status: WordPronunciationStatus.failed,
        message: _playbackFailureMessage,
      );
    }
  }

  Future<void> _removeStaleEntry(String cacheKey, String relativePath) async {
    try {
      await _repository.delete(cacheKey);
    } catch (error) {
      _debugFailure('Word pronunciation stale row cleanup failed', error);
    }
    await _deleteFileBestEffort(relativePath);
  }

  Future<void> _deleteCacheEntryBestEffort(
    String cacheKey,
    String relativePath,
  ) async {
    try {
      await _repository.delete(cacheKey);
    } catch (error) {
      _debugFailure('Word pronunciation cache cleanup failed', error);
    }
    await _deleteFileBestEffort(relativePath);
  }

  Future<void> _deleteFileBestEffort(String relativePath) async {
    try {
      await _files.delete(relativePath);
    } catch (error) {
      _debugFailure('Word pronunciation file cleanup failed', error);
    }
  }

  Future<void> _pruneBestEffort() async {
    try {
      await _repository.prune(maxCount: 2000, maxBytes: 64 * 1024 * 1024);
    } catch (error) {
      _debugFailure('Word pronunciation cache prune failed', error);
    }
  }

  Future<void> _stopPlayback() async {
    try {
      await _player.stop();
    } catch (error) {
      _debugFailure('Word pronunciation stop failed', error);
    }
  }

  static bool _isRetryable(MimoFailureKind kind) {
    return kind == MimoFailureKind.network ||
        kind == MimoFailureKind.rateLimited ||
        kind == MimoFailureKind.server;
  }
}

Future<void> _defaultDelay(Duration duration) => Future<void>.delayed(duration);

void _debugFailure(String message, Object error) {
  if (kDebugMode) {
    debugPrint('$message (${error.runtimeType})');
  }
}
