import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/mimo_asr_client.dart';
import '../data/mimo_key_store.dart';
import '../domain/mimo_exception.dart';
import '../data/voice_recorder.dart';
import '../domain/space_id.dart';

const Object _unsetVoiceValue = Object();

/// How a finished voice capture is delivered to the chat. `voice` keeps the
/// original recording for a replayable bubble; `text` converts the capture to
/// a plain text message and drops the audio entirely.
enum VoiceInputDelivery { voice, text }

/// One successful ASR outcome, emitted exactly once per recording. Audio
/// bytes are only carried for `voice` deliveries so converted text messages
/// can never create recording files or audio rows.
class VoiceInputResult {
  const VoiceInputResult({
    required this.transcript,
    required this.delivery,
    required this.mimeType,
    required this.duration,
    this.audioBytes,
  });

  final String transcript;
  final VoiceInputDelivery delivery;
  final String mimeType;
  final Duration duration;
  final Uint8List? audioBytes;
}

enum VoiceInputStatus { idle, requestingPermission, recording, transcribing }

class VoiceInputState {
  const VoiceInputState({
    this.status = VoiceInputStatus.idle,
    this.elapsed = Duration.zero,
    this.errorCode,
    this.errorMessage,
    this.result,
    this.resultSerial = 0,
    this.maximumReached = false,
  });

  final VoiceInputStatus status;
  final Duration elapsed;
  final String? errorCode;
  final String? errorMessage;
  final VoiceInputResult? result;

  /// Monotonic cursor for the last emitted [result]; the UI dedupes sends by
  /// comparing this serial instead of trusting repeated listener events.
  final int resultSerial;

  /// True after the capture stopped because [maximumDuration] elapsed while
  /// the pointer was still down. The release zone (cancel/voice/text) is
  /// still unknown, so no result has been emitted yet.
  final bool maximumReached;

  bool get recording => status == VoiceInputStatus.recording;

  bool get busy =>
      status == VoiceInputStatus.requestingPermission ||
      status == VoiceInputStatus.transcribing;

  VoiceInputState copyWith({
    VoiceInputStatus? status,
    Duration? elapsed,
    Object? errorCode = _unsetVoiceValue,
    Object? errorMessage = _unsetVoiceValue,
    Object? result = _unsetVoiceValue,
    int? resultSerial,
    bool? maximumReached,
  }) {
    return VoiceInputState(
      status: status ?? this.status,
      elapsed: elapsed ?? this.elapsed,
      errorCode: identical(errorCode, _unsetVoiceValue)
          ? this.errorCode
          : errorCode as String?,
      errorMessage: identical(errorMessage, _unsetVoiceValue)
          ? this.errorMessage
          : errorMessage as String?,
      result: identical(result, _unsetVoiceValue)
          ? this.result
          : result as VoiceInputResult?,
      resultSerial: resultSerial ?? this.resultSerial,
      maximumReached: maximumReached ?? this.maximumReached,
    );
  }
}

class VoiceInputController extends StateNotifier<VoiceInputState> {
  VoiceInputController({
    required this.space,
    required this.languageCode,
    required this._keyStore,
    required this._recorder,
    required this._transcriber,
    this.minimumDuration = const Duration(milliseconds: 700),
    this.maximumDuration = const Duration(seconds: 120),
    this.tickInterval = const Duration(milliseconds: 250),
  }) : super(const VoiceInputState());

  final SpaceId space;
  final String? languageCode;
  final Duration minimumDuration;
  final Duration maximumDuration;
  final Duration tickInterval;
  final MimoKeyStore _keyStore;
  final VoiceRecorder _recorder;
  final SpeechTranscriber _transcriber;

  Stopwatch? _stopwatch;
  Timer? _ticker;
  CancelToken? _cancelToken;
  String? _apiKey;
  int _operation = 0;
  bool _pressed = false;
  bool _finishing = false;
  bool _disposed = false;

  // Maximum-duration hold state: the capture stopped at the limit but the
  // release zone is still unknown, so the transcription waits for the
  // release intent (voice/text delivery or cancel) before emitting.
  bool _maximumReached = false;
  VoiceInputDelivery? _pendingDelivery;
  RecordedVoice? _heldVoice;
  String? _heldTranscript;
  Duration _heldElapsed = Duration.zero;

  Future<void> startRecording() async {
    if (_disposed ||
        state.status == VoiceInputStatus.recording ||
        state.status == VoiceInputStatus.requestingPermission ||
        state.status == VoiceInputStatus.transcribing) {
      return;
    }

    final operation = ++_operation;
    _pressed = true;
    _maximumReached = false;
    _pendingDelivery = null;
    _heldVoice = null;
    _heldTranscript = null;
    _heldElapsed = Duration.zero;
    state = state.copyWith(
      status: VoiceInputStatus.requestingPermission,
      elapsed: Duration.zero,
      errorCode: null,
      errorMessage: null,
      result: null,
      maximumReached: false,
    );

    try {
      final apiKey = await _keyStore.read(space);
      if (!_isCurrent(operation)) {
        return;
      }
      if (apiKey == null || apiKey.trim().isEmpty) {
        _pressed = false;
        _setIdleError('missingKey', '请到「更多 > AI 服务设置」配置 MiMo API Key');
        return;
      }
      _apiKey = apiKey;

      final allowed = await _recorder.hasPermission();
      if (!_isCurrent(operation)) {
        return;
      }
      if (!allowed) {
        _pressed = false;
        _setIdleError('permissionDenied', '需要麦克风权限才能语音聊天，请在系统设置中允许录音');
        return;
      }
      if (!_pressed) {
        state = state.copyWith(status: VoiceInputStatus.idle);
        return;
      }

      await _recorder.start();
      if (!_isCurrent(operation) || !_pressed) {
        try {
          await _recorder.cancel();
        } catch (_) {
          // The capture is discarded; a platform cleanup error is not useful.
        }
        if (_isCurrent(operation)) {
          state = state.copyWith(status: VoiceInputStatus.idle);
        }
        return;
      }

      _stopwatch = Stopwatch()..start();
      state = state.copyWith(
        status: VoiceInputStatus.recording,
        elapsed: Duration.zero,
      );
      _ticker = Timer.periodic(tickInterval, (_) => _onTick(operation));
    } on MimoKeyStorageException {
      _pressed = false;
      _setIdleError('keyStorage', '无法读取 MiMo API Key，请稍后重试');
    } catch (_) {
      _pressed = false;
      try {
        await _recorder.cancel();
      } catch (_) {
        // Starting failed, so there is nothing useful left to cancel.
      }
      _setIdleError('recordingFailed', '无法启动麦克风，请稍后重试');
    }
  }

  /// Stops the active capture and transcribes it once. [delivery] decides
  /// whether the emitted result carries the original audio; repeated calls
  /// (including concurrent ones) never emit a second result.
  ///
  /// After the maximum duration stopped the capture automatically, this only
  /// applies the release intent to the already held transcription: the
  /// capture itself is never stopped twice and cancel still drops it.
  Future<void> finishRecording({required VoiceInputDelivery delivery}) async {
    _pressed = false;
    if (state.status != VoiceInputStatus.recording) {
      return;
    }
    if (_maximumReached) {
      if (_finishing) {
        // The maximum-stop transcription is still running; apply the chosen
        // release intent as soon as it completes.
        _pendingDelivery = delivery;
        return;
      }
      _deliverHeldResult(delivery);
      return;
    }
    if (_finishing) {
      return;
    }
    await _stopAndTranscribe(delivery);
  }

  Future<void> cancelRecording() async {
    _pressed = false;
    _maximumReached = false;
    _pendingDelivery = null;
    _heldVoice = null;
    _heldTranscript = null;
    _heldElapsed = Duration.zero;
    _operation++;
    _ticker?.cancel();
    _ticker = null;
    _stopwatch?.stop();
    _stopwatch = null;
    _cancelToken?.cancel('cancelled');
    _cancelToken = null;
    _apiKey = null;
    if (!_disposed) {
      state = state.copyWith(
        status: VoiceInputStatus.idle,
        elapsed: Duration.zero,
        errorCode: null,
        errorMessage: null,
        result: null,
        maximumReached: false,
      );
    }
    try {
      await _recorder.cancel();
    } catch (_) {
      // A cancelled capture has no user-visible failure.
    }
  }

  void _onTick(int operation) {
    if (!_isCurrent(operation) ||
        state.status != VoiceInputStatus.recording ||
        _finishing ||
        _maximumReached) {
      return;
    }
    final elapsed = _stopwatch?.elapsed ?? state.elapsed;
    if (elapsed >= maximumDuration) {
      // The capture must stop now, but the pointer is still down and the
      // release zone (cancel / voice / text) is unknown. Stop the capture and
      // transcribe it, yet keep the recording state until the release intent
      // arrives instead of silently delivering a voice message.
      _pressed = false;
      _maximumReached = true;
      _ticker?.cancel();
      _ticker = null;
      if (!_disposed) {
        state = state.copyWith(maximumReached: true, elapsed: elapsed);
      }
      unawaited(_stopAndTranscribe(null));
      return;
    }
    if (elapsed.inSeconds != state.elapsed.inSeconds) {
      state = state.copyWith(elapsed: elapsed);
    }
  }

  /// Stops the capture and transcribes it once. A non-null [delivery] is a
  /// regular release: the result is emitted with that intent. A null
  /// [delivery] is the maximum-duration auto stop: the transcript is held
  /// until the release zone is known (or a pending release intent arrives
  /// while transcription is still running).
  Future<void> _stopAndTranscribe(VoiceInputDelivery? delivery) async {
    if (_disposed || _finishing) {
      return;
    }
    _finishing = true;
    _ticker?.cancel();
    _ticker = null;
    _stopwatch?.stop();
    final elapsed = _stopwatch?.elapsed ?? state.elapsed;
    if (!_disposed && delivery != null) {
      state = state.copyWith(
        status: VoiceInputStatus.transcribing,
        elapsed: elapsed,
      );
    }

    try {
      final voice = await _recorder.stop();
      if (_disposed || (delivery == null && !_maximumReached)) {
        // The maximum-hold capture was cancelled or superseded while the
        // transcription was being prepared.
        return;
      }
      if (voice == null || voice.bytes.isEmpty) {
        _setIdleError('noAudio', '没有录到声音，请重试');
        return;
      }
      if (elapsed < minimumDuration || voice.bytes.length < 1024) {
        _setIdleError('recordingTooShort', '录音太短，请按住说话');
        return;
      }

      final apiKey = _apiKey;
      if (apiKey == null || apiKey.trim().isEmpty) {
        _setIdleError('missingKey', '请到「更多 > AI 服务设置」配置 MiMo API Key');
        return;
      }

      _cancelToken = CancelToken();
      final text = await _transcriber.transcribe(
        apiKey: apiKey,
        audio: voice.bytes,
        mimeType: voice.mimeType,
        language: languageCode ?? 'auto',
        cancelToken: _cancelToken,
      );
      if (_disposed || (delivery == null && !_maximumReached)) {
        return;
      }
      final normalized = text.trim();
      if (normalized.isEmpty) {
        _setIdleError('noSpeech', '没有识别到语音，请重试');
        return;
      }
      if (delivery == null) {
        final pendingDelivery = _pendingDelivery;
        _pendingDelivery = null;
        if (pendingDelivery != null) {
          _deliverHeldResult(
            pendingDelivery,
            voice: voice,
            transcript: normalized,
            elapsed: elapsed,
          );
        } else {
          // Keep the recording state (and the composer overlay with its
          // zones) alive until the pointer release decides the delivery.
          _heldVoice = voice;
          _heldTranscript = normalized;
          _heldElapsed = elapsed;
        }
        return;
      }
      state = VoiceInputState(
        result: VoiceInputResult(
          transcript: normalized,
          delivery: delivery,
          mimeType: voice.mimeType,
          duration: elapsed,
          audioBytes: delivery == VoiceInputDelivery.voice ? voice.bytes : null,
        ),
        resultSerial: state.resultSerial + 1,
      );
    } on MimoException catch (error) {
      if (!_disposed) {
        _setIdleError('asr_${error.kind.name}', error.message);
      }
    } catch (_) {
      if (!_disposed) {
        _setIdleError('asrFailed', '语音识别失败，请稍后重试');
      }
    } finally {
      _finishing = false;
      _apiKey = null;
      _cancelToken = null;
      _stopwatch = null;
    }
  }

  /// Emits one result for a completed maximum-duration transcription and
  /// leaves the recording state. [voice]/[transcript]/[elapsed] fall back to
  /// the held capture when they are not passed explicitly.
  void _deliverHeldResult(
    VoiceInputDelivery delivery, {
    RecordedVoice? voice,
    String? transcript,
    Duration? elapsed,
  }) {
    final heldVoice = voice ?? _heldVoice;
    final heldTranscript = transcript ?? _heldTranscript;
    final heldElapsed = elapsed ?? _heldElapsed;
    _maximumReached = false;
    _pendingDelivery = null;
    _heldVoice = null;
    _heldTranscript = null;
    _heldElapsed = Duration.zero;
    if (_disposed || heldVoice == null || heldTranscript == null) {
      return;
    }
    state = VoiceInputState(
      result: VoiceInputResult(
        transcript: heldTranscript,
        delivery: delivery,
        mimeType: heldVoice.mimeType,
        duration: heldElapsed,
        audioBytes: delivery == VoiceInputDelivery.voice
            ? heldVoice.bytes
            : null,
      ),
      resultSerial: state.resultSerial + 1,
    );
  }

  void _setIdleError(String code, String message) {
    if (_disposed) {
      return;
    }
    state = state.copyWith(
      status: VoiceInputStatus.idle,
      elapsed: Duration.zero,
      errorCode: code,
      errorMessage: message,
      result: null,
      maximumReached: false,
    );
  }

  bool _isCurrent(int operation) => !_disposed && operation == _operation;

  @override
  void dispose() {
    _disposed = true;
    _operation++;
    _maximumReached = false;
    _pendingDelivery = null;
    _heldVoice = null;
    _heldTranscript = null;
    _heldElapsed = Duration.zero;
    _ticker?.cancel();
    _ticker = null;
    _stopwatch?.stop();
    _stopwatch = null;
    _cancelToken?.cancel('disposed');
    _cancelToken = null;
    unawaited(_recorder.cancel());
    super.dispose();
  }
}
