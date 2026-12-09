import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import 'tts_gateway.dart';
import '../data/local_ai_file_store.dart';
import '../data/mimo_tts_client.dart' as mimo;
import '../data/voice_asset_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/performance_sentence_splitter.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';

abstract interface class AudioOutput {
  Future<void> playFile(String path, {required double speed});

  Future<void> pause();

  Future<void> resume();

  Future<void> stop();
}

class AudioPlaybackState {
  const AudioPlaybackState({
    this.messageId,
    this.segmentSeq,
    this.playing = false,
    this.paused = false,
  });

  final String? messageId;
  final int? segmentSeq;
  final bool playing;
  final bool paused;

  AudioPlaybackState copyWith({
    String? messageId,
    int? segmentSeq,
    bool? playing,
    bool? paused,
  }) {
    return AudioPlaybackState(
      messageId: messageId ?? this.messageId,
      segmentSeq: segmentSeq ?? this.segmentSeq,
      playing: playing ?? this.playing,
      paused: paused ?? this.paused,
    );
  }
}

class PlayableAudio {
  const PlayableAudio({
    required this.messageId,
    required this.segmentSeq,
    required this.path,
    required this.playbackRate,
  });

  final String messageId;
  final int segmentSeq;
  final String path;
  final double playbackRate;
}

class AudioPlaybackQueue extends StateNotifier<AudioPlaybackState> {
  AudioPlaybackQueue(this._output) : super(const AudioPlaybackState());

  final AudioOutput _output;
  int _operation = 0;
  bool _disposed = false;

  /// Plays the given segments in order. [onSegmentError] is invoked for every
  /// segment whose playback could not start (e.g. a corrupted file) so
  /// callers can surface a per-message error; the queue itself keeps moving
  /// to later segments, unchanged.
  Future<void> playInOrder(
    List<PlayableAudio> audios, {
    void Function(PlayableAudio audio, Object error)? onSegmentError,
  }) async {
    final operation = ++_operation;
    if (state.playing) {
      await _output.stop();
    }
    if (_disposed || operation != _operation) {
      return;
    }

    final ordered = List<PlayableAudio>.of(audios)
      ..sort((a, b) => a.segmentSeq.compareTo(b.segmentSeq));
    if (ordered.isEmpty) {
      state = const AudioPlaybackState();
      return;
    }

    for (final audio in ordered) {
      if (_disposed || operation != _operation) {
        return;
      }
      state = AudioPlaybackState(
        messageId: audio.messageId,
        segmentSeq: audio.segmentSeq,
        playing: true,
      );
      try {
        await _output.playFile(audio.path, speed: audio.playbackRate);
      } catch (error) {
        // A failed segment is marked by the caller; keep later segments moving.
        onSegmentError?.call(audio, error);
      }
    }

    if (!_disposed && operation == _operation) {
      state = const AudioPlaybackState();
    }
  }

  Future<void> pause() async {
    final current = state;
    if (_disposed || !current.playing || current.paused) {
      return;
    }
    await _output.pause();
    if (!_disposed &&
        state.playing &&
        state.messageId == current.messageId &&
        state.segmentSeq == current.segmentSeq) {
      state = state.copyWith(paused: true);
    }
  }

  Future<void> resume() async {
    final current = state;
    if (_disposed || !current.playing || !current.paused) {
      return;
    }
    await _output.resume();
    if (!_disposed &&
        state.playing &&
        state.messageId == current.messageId &&
        state.segmentSeq == current.segmentSeq) {
      state = state.copyWith(paused: false);
    }
  }

  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    final wasPlaying = state.playing;
    _operation++;
    state = const AudioPlaybackState();
    if (wasPlaying) {
      await _output.stop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _operation++;
    unawaited(_output.stop());
    super.dispose();
  }
}

class IncrementalPlaybackQueue extends StateNotifier<AudioPlaybackState> {
  IncrementalPlaybackQueue(this._output) : super(const AudioPlaybackState());

  final AudioOutput _output;
  final Map<int, PlayableAudio> _ready = {};
  String? _messageId;
  int _nextSeq = 1;
  int _operation = 0;
  bool _synthesisComplete = false;
  bool _draining = false;
  bool _disposed = false;

  Future<void> beginMessage(String messageId) async {
    final operation = ++_operation;
    _ready.clear();
    _messageId = messageId;
    _nextSeq = 1;
    _synthesisComplete = false;
    if (state.playing) {
      await _output.stop();
    }
    if (_disposed || operation != _operation) {
      return;
    }
    state = AudioPlaybackState(messageId: messageId);
  }

  Future<void> acceptReady(PlayableAudio audio) {
    if (_disposed ||
        _messageId == null ||
        audio.messageId != _messageId ||
        audio.segmentSeq < _nextSeq) {
      return Future.value();
    }
    _ready[audio.segmentSeq] = audio;
    unawaited(_drain());
    return Future.value();
  }

  Future<void> acceptFailure(String messageId, int seq) {
    if (_disposed || messageId != _messageId || seq != _nextSeq) {
      return Future.value();
    }
    _nextSeq++;
    unawaited(_drain());
    return Future.value();
  }

  Future<void> markSynthesisComplete(String messageId) {
    if (_disposed || messageId != _messageId) {
      return Future.value();
    }
    _synthesisComplete = true;
    unawaited(_drain());
    return Future.value();
  }

  Future<void> _drain() async {
    if (_draining || _disposed) {
      return;
    }
    _draining = true;
    final operation = _operation;
    try {
      while (!_disposed && operation == _operation) {
        final next = _ready.remove(_nextSeq);
        if (next == null) {
          break;
        }
        state = AudioPlaybackState(
          messageId: next.messageId,
          segmentSeq: next.segmentSeq,
          playing: true,
        );
        try {
          await _output.playFile(next.path, speed: next.playbackRate);
        } catch (_) {
          // A failed segment is skipped; later ready segments continue.
        }
        _nextSeq++;
      }
    } finally {
      _draining = false;
    }
    if (!_disposed &&
        operation == _operation &&
        _synthesisComplete &&
        _ready.isEmpty) {
      state = AudioPlaybackState(messageId: _messageId);
    }
  }

  Future<void> pause() async {
    if (_disposed || !state.playing || state.paused) {
      return;
    }
    await _output.pause();
    if (!_disposed && state.playing) {
      state = state.copyWith(paused: true);
    }
  }

  Future<void> resume() async {
    if (_disposed || !state.playing || !state.paused) {
      return;
    }
    await _output.resume();
    if (!_disposed && state.playing) {
      state = state.copyWith(paused: false);
    }
  }

  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    _operation++;
    _ready.clear();
    _synthesisComplete = false;
    state = const AudioPlaybackState();
    await _output.stop();
  }

  @override
  void dispose() {
    _disposed = true;
    _operation++;
    unawaited(_output.stop());
    super.dispose();
  }
}

class AsyncTaskLimiter {
  AsyncTaskLimiter(this.maxConcurrent) {
    if (maxConcurrent <= 0) {
      throw ArgumentError.value(
        maxConcurrent,
        'maxConcurrent',
        'must be positive',
      );
    }
  }

  final int maxConcurrent;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _active = 0;

  Future<T> run<T>(Future<T> Function() action) async {
    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() async {
    if (_active < maxConcurrent) {
      _active++;
      return;
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    await waiter.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
      return;
    }
    _active--;
  }
}

/// Owns segment synthesis and storage without exposing provider credentials to
/// chat callers.
class SegmentAudioService {
  SegmentAudioService({
    required this.space,
    required this._tts,
    required this._assets,
    required this._files,
    Future<void> Function(Duration)? delay,
    this._retryBaseDelay = const Duration(milliseconds: 300),
    this.allowForegroundRetry = true,
  }) : _delay = delay ?? _defaultDelay;

  final SpaceId space;
  final TtsSynthesizer _tts;
  final VoiceAssetRepository _assets;
  final LocalAiFileStore _files;
  final Future<void> Function(Duration) _delay;
  final Duration _retryBaseDelay;
  final bool allowForegroundRetry;
  Future<String> synthesizeAndStore({
    required VoiceSnapshot voice,
    required String sessionId,
    required String messageId,
    required int seq,
    required String text,
    required TtsExecutionContext context,
    CancelToken? cancelToken,
  }) async {
    final bytes = await _synthesizeBytes(
      context: context,
      voice: voice,
      text: text,
      cancelToken: cancelToken,
    );
    return _files.writeAudioSegment(
      space: space,
      sessionId: sessionId,
      messageId: messageId,
      seq: seq,
      bytes: bytes,
    );
  }

  /// Synthesizes the first text-designed reply and freezes its audio as a
  /// reusable clone sample. Later replies can then use voiceclone instead of
  /// re-designing a brand-new timbre for every message.
  Future<({String path, String? anchorAssetId})> synthesizeDesignAndStore({
    required VoiceSnapshot voice,
    required String sessionId,
    required String messageId,
    required int seq,
    required String text,
    required TtsExecutionContext context,
    CancelToken? cancelToken,
  }) async {
    final bytes = await _synthesizeBytes(
      context: context,
      voice: voice,
      text: text,
      cancelToken: cancelToken,
    );
    final path = await _files.writeAudioSegment(
      space: space,
      sessionId: sessionId,
      messageId: messageId,
      seq: seq,
      bytes: bytes,
    );
    String? anchorAssetId;
    final encodedLength = ((bytes.length + 2) ~/ 3) * 4;
    if (encodedLength <= mimo.MimoTtsRequestBuilder.maxCloneBase64Length) {
      try {
        final asset = await _assets.createCloneAsset(
          space: space,
          bytes: bytes,
          mimeType: 'audio/mpeg',
          fileName:
              'design-anchor-${DateTime.now().microsecondsSinceEpoch}.mp3',
        );
        anchorAssetId = asset.id;
      } catch (_) {
        // The reply audio is already durable; a failed anchor only means the
        // next reply will try to establish a reference again.
      }
    }
    return (path: path, anchorAssetId: anchorAssetId);
  }

  Future<Uint8List> _synthesizeBytes({
    required TtsExecutionContext context,
    required VoiceSnapshot voice,
    required String text,
    CancelToken? cancelToken,
  }) async {
    String? cloneSampleBase64;
    if (context.provider == TtsProviderKind.mimo &&
        voice.sourceKind == VoiceSourceKind.clone) {
      final sampleAssetId = voice.sampleAssetId?.trim();
      if (sampleAssetId == null || sampleAssetId.isEmpty) {
        throw const TtsException(
          TtsFailureKind.invalidResponse,
          message: '音色克隆样本无效',
        );
      }
      final sample = await _assets.readCloneSample(space, sampleAssetId);
      if (sample == null || sample.isEmpty) {
        throw const TtsException(
          TtsFailureKind.invalidResponse,
          message: '音色克隆样本无效',
        );
      }
      cloneSampleBase64 = base64Encode(sample);
    }

    if (!allowForegroundRetry) {
      final bytes = await _tts.synthesize(
        context: context,
        voice: voice,
        text: text,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
      if (bytes.isEmpty) {
        throw const TtsException(
          TtsFailureKind.invalidResponse,
          message: 'TTS 服务返回了空音频',
        );
      }
      return bytes;
    }

    final taglessText = stripPerformanceTags(text);
    var requestText = text;
    var taglessRetryAttempted = false;
    var retry = 0;
    while (true) {
      try {
        final bytes = await _tts.synthesize(
          context: context,
          voice: voice,
          text: requestText,
          cloneSampleBase64: cloneSampleBase64,
          cancelToken: cancelToken,
        );
        if (bytes.isEmpty) {
          throw const TtsException(
            TtsFailureKind.invalidResponse,
            message: 'TTS 服务返回了空音频',
          );
        }
        return bytes;
      } on TtsException catch (error) {
        if (cancelToken?.isCancelled == true) {
          rethrow;
        }
        if (context.provider == TtsProviderKind.fish) {
          rethrow;
        }
        if (!taglessRetryAttempted &&
            error.kind == TtsFailureKind.invalidResponse &&
            taglessText != text) {
          taglessRetryAttempted = true;
          requestText = taglessText;
          continue;
        }
        if (!_isRetryable(error) || retry >= 2) {
          rethrow;
        }
        await _delay(
          Duration(microseconds: _retryBaseDelay.inMicroseconds * (1 << retry)),
        );
        retry++;
      }
    }
  }

  bool _isRetryable(TtsException error) {
    return error.kind == TtsFailureKind.rateLimited ||
        error.kind == TtsFailureKind.server ||
        error.kind == TtsFailureKind.network;
  }
}

class JustAudioOutput implements AudioOutput {
  JustAudioOutput({AudioPlayer? player}) : _player = player ?? AudioPlayer();

  final AudioPlayer _player;
  Completer<void>? _activeCompletion;
  bool _disposed = false;

  @override
  Future<void> playFile(String path, {required double speed}) async {
    if (_disposed) {
      return;
    }

    final previous = _activeCompletion;
    if (previous != null && !previous.isCompleted) {
      previous.complete();
    }
    await _player.stop();
    final completed = Completer<void>();
    _activeCompletion = completed;

    StreamSubscription<PlayerState>? subscription;
    try {
      await _player.setFilePath(path);
      if (completed.isCompleted) {
        return;
      }
      await _player.setSpeed(speed);
      if (completed.isCompleted) {
        return;
      }

      var started = false;
      subscription = _player.playerStateStream.listen(
        (playerState) {
          if (playerState.processingState != ProcessingState.idle) {
            started = true;
          }
          final finished =
              playerState.processingState == ProcessingState.completed ||
              (started && playerState.processingState == ProcessingState.idle);
          if (finished && !completed.isCompleted) {
            completed.complete();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completed.isCompleted) {
            completed.completeError(error, stackTrace);
          }
        },
        onDone: () {
          if (!completed.isCompleted) {
            completed.complete();
          }
        },
      );

      unawaited(_playAndComplete(completed));
      await completed.future;
    } finally {
      await subscription?.cancel();
      if (identical(_activeCompletion, completed)) {
        _activeCompletion = null;
      }
    }
  }

  Future<void> _playAndComplete(Completer<void> completed) async {
    try {
      await _player.play();
    } catch (error, stackTrace) {
      if (!completed.isCompleted) {
        completed.completeError(error, stackTrace);
      }
    }
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() async {
    final completed = _activeCompletion;
    if (_disposed || completed == null || completed.isCompleted) {
      return;
    }
    unawaited(_playAndComplete(completed));
  }

  @override
  Future<void> stop() async {
    final completed = _activeCompletion;
    await _player.stop();
    if (completed != null && !completed.isCompleted) {
      completed.complete();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    final completed = _activeCompletion;
    if (completed != null && !completed.isCompleted) {
      completed.complete();
    }
    await _player.dispose();
  }
}

Future<void> _defaultDelay(Duration duration) {
  return Future<void>.delayed(duration);
}
