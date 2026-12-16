import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../../local_ai/application/tts_gateway.dart';
import '../../local_ai/domain/local_ai_models.dart';
import '../../local_ai/domain/tts_exception.dart';
import '../../local_ai/domain/tts_provider.dart';
import '../data/pronunciation_audio_file_store.dart';
import '../data/pronunciation_audio_repository.dart';
import '../domain/pronunciation_audio.dart';
import 'word_pronouncer.dart';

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
    required PronunciationAudioRepository repository,
    required PronunciationAudioFileStore files,
    required WordAudioPlayer player,
    required DateTime Function() clock,
    Future<void> Function(Duration duration)? delay,
    PronunciationSelectionResolver? resolveSelection,
    bool allowForegroundRetry = true,
  }) {
    return MimoWordPronouncer._(
      tts,
      repository,
      files,
      player,
      clock,
      delay ?? _defaultDelay,
      resolveSelection,
      allowForegroundRetry,
    );
  }

  MimoWordPronouncer._(
    this._tts,
    this._repository,
    this._files,
    this._player,
    this._clock,
    this._delay,
    this._resolveSelection,
    this.allowForegroundRetry,
  );

  final TtsSynthesizer _tts;
  final PronunciationAudioRepository _repository;
  final PronunciationAudioFileStore _files;
  final WordAudioPlayer _player;
  final DateTime Function() _clock;
  final Future<void> Function(Duration duration) _delay;
  final PronunciationSelectionResolver? _resolveSelection;
  final bool allowForegroundRetry;
  final Map<String, Future<PronunciationAudioRecord>> _inFlight = {};

  int _playbackGeneration = 0;

  @override
  Future<WordPronunciationResult> speak(String text, {String? languageCode}) {
    return _speak(text, languageCode: languageCode, forceRegenerate: false);
  }

  @override
  Future<WordPronunciationResult> regenerate(
    String text, {
    String? languageCode,
  }) {
    return _speak(text, languageCode: languageCode, forceRegenerate: true);
  }

  Future<PronunciationSelection> _legacySelection(String? languageCode) async {
    final voiceId = pronunciationVoiceIdFor(languageCode);
    return PronunciationSelection(
      context: const TtsExecutionContext.mimo(),
      voice: VoiceSnapshot(
        profileName: '单词发音',
        sourceKind: VoiceSourceKind.presetCopy,
        presetVoiceId: voiceId,
        style: pronunciationVoiceStyle,
      ),
      voiceId: voiceId,
      snapshot: null,
    );
  }

  @override
  Future<void> prefetch(String text, {String? languageCode}) async {
    final spokenText = text.trim();
    if (spokenText.isEmpty) {
      return;
    }
    try {
      final selection = await _resolve(languageCode);
      if (selection == null) {
        return;
      }
      final cacheKey = pronunciationCacheKey(
        text: spokenText,
        languageCode: languageCode,
        voiceId: selection.voiceId,
        snapshot: selection.snapshot,
        space: selection.space,
      );
      final cached = await _repository.find(cacheKey);
      if (cached != null && await _isCacheEntryValid(cacheKey, cached)) {
        return;
      }
      await _sharedSynthesis(
        cacheKey: cacheKey,
        text: spokenText,
        languageCode: languageCode,
        selection: selection,
      );
    } catch (error) {
      _debugFailure('Word pronunciation prefetch failed', error);
    }
  }

  Future<PronunciationSelection?> _resolve(String? languageCode) async {
    final resolver = _resolveSelection;
    return resolver == null
        ? await _legacySelection(languageCode)
        : await resolver(languageCode);
  }

  Future<bool> _isCacheEntryValid(
    String cacheKey,
    PronunciationAudioRecord cached,
  ) async {
    final file = await _files.resolve(cached.relativePath);
    if (file == null) {
      await _removeStaleEntry(cacheKey, cached.relativePath);
      return false;
    }
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length != cached.byteSize ||
          sha256.convert(bytes).toString() != cached.sha256) {
        await _removeStaleEntry(cacheKey, cached.relativePath);
        return false;
      }
    } catch (error) {
      _debugFailure('Word pronunciation cache validation failed', error);
      await _removeStaleEntry(cacheKey, cached.relativePath);
      return false;
    }
    await _repository.touch(cacheKey, _clock());
    return true;
  }

  Future<WordPronunciationResult> _speak(
    String text, {
    required String? languageCode,
    required bool forceRegenerate,
  }) async {
    final spokenText = text.trim();
    if (spokenText.isEmpty) {
      return const WordPronunciationResult(
        status: WordPronunciationStatus.superseded,
      );
    }

    final generation = ++_playbackGeneration;
    await _stopPlayback();

    PronunciationSelection? selection;
    try {
      selection = await _resolve(languageCode);
    } on TtsException catch (error) {
      return WordPronunciationResult(
        status: _statusForFailure(error.kind),
        message: error.message,
      );
    }
    if (selection == null) {
      return const WordPronunciationResult(
        status: WordPronunciationStatus.notConfigured,
        message: '请先在 AI 服务设置中选择默认语音合成服务',
      );
    }

    final cacheKey = pronunciationCacheKey(
      text: spokenText,
      languageCode: languageCode,
      voiceId: selection.voiceId,
      snapshot: selection.snapshot,
      space: selection.space,
    );

    if (!forceRegenerate) {
      try {
        final cached = await _repository.find(cacheKey);
        if (cached != null && await _isCacheEntryValid(cacheKey, cached)) {
          return await _playIfCurrent(
            generation: generation,
            cacheKey: cacheKey,
            relativePath: cached.relativePath,
          );
        }
      } catch (error) {
        _debugFailure('Word pronunciation cache lookup failed', error);
      }
    }

    try {
      final record = forceRegenerate
          ? await _synthesizeAndStore(
              cacheKey: cacheKey,
              text: spokenText,
              languageCode: languageCode,
              selection: selection,
            )
          : await _sharedSynthesis(
              cacheKey: cacheKey,
              text: spokenText,
              languageCode: languageCode,
              selection: selection,
            );
      return await _playIfCurrent(
        generation: generation,
        cacheKey: cacheKey,
        relativePath: record.relativePath,
      );
    } on TtsException catch (error) {
      return WordPronunciationResult(
        status: _statusForFailure(error.kind),
        message: error.message,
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
    required PronunciationSelection selection,
  }) {
    final existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }

    final future = _synthesizeAndStore(
      cacheKey: cacheKey,
      text: text,
      languageCode: languageCode,
      selection: selection,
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
    required PronunciationSelection selection,
  }) async {
    final bytes = await _synthesizeWithRetry(selection: selection, text: text);
    final sha256Hex = sha256.convert(bytes).toString();
    final relativePath = await _files.write(cacheKey: cacheKey, bytes: bytes);
    final now = _clock();
    final record = PronunciationAudioRecord(
      cacheKey: cacheKey,
      text: text,
      languageCode: languageCode,
      voiceId: selection.voiceId,
      voiceFingerprint: pronunciationVoiceFingerprint(
        voiceId: selection.voiceId,
        snapshot: selection.snapshot,
      ),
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
    required PronunciationSelection selection,
    required String text,
  }) async {
    if (!allowForegroundRetry) {
      return _synthesizeOnce(selection: selection, text: text);
    }
    var retries = 0;
    while (true) {
      try {
        return await _synthesizeOnce(selection: selection, text: text);
      } on TtsException catch (error) {
        if (!_isRetryable(error.kind) || retries >= 2) {
          rethrow;
        }
        await _delay(Duration(milliseconds: 250 * (1 << retries)));
        retries++;
      }
    }
  }

  Future<Uint8List> _synthesizeOnce({
    required PronunciationSelection selection,
    required String text,
  }) async {
    final bytes = await _tts.synthesize(
      context: selection.context,
      voice: selection.voice,
      text: text,
    );
    if (bytes.isEmpty) {
      throw const TtsException(TtsFailureKind.invalidResponse);
    }
    return bytes;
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

  static WordPronunciationStatus _statusForFailure(TtsFailureKind kind) {
    if (kind == TtsFailureKind.notConfigured) {
      return WordPronunciationStatus.missingKey;
    }
    if (kind == TtsFailureKind.invalidRequest) {
      return WordPronunciationStatus.notConfigured;
    }
    return WordPronunciationStatus.failed;
  }

  static bool _isRetryable(TtsFailureKind kind) {
    return kind == TtsFailureKind.network ||
        kind == TtsFailureKind.rateLimited ||
        kind == TtsFailureKind.server;
  }
}

Future<void> _defaultDelay(Duration duration) => Future<void>.delayed(duration);

void _debugFailure(String message, Object error) {
  if (kDebugMode) {
    debugPrint('$message (${error.runtimeType})');
  }
}
