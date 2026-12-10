import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_engine_exception.dart';
import '../../../core/ai/cloud_engine_registry.dart';
import '../../../core/diagnostics/performance_tracker.dart';
import '../data/voice_recorder.dart';
import '../domain/space_id.dart';
import 'asr_recipient_consent_store.dart';

const Object _unsetVoiceValue = Object();

/// How a finished voice capture is delivered to the chat. `voice` keeps the
/// original recording for a replayable bubble; `text` converts the capture to
/// a plain text message and drops the audio entirely.
enum VoiceInputDelivery { voice, text }

enum VoiceInputFailureAction { retryUpload, recordAgain, openSettings }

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

enum VoiceInputStatus {
  idle,
  requestingPermission,
  recording,
  awaitingConsent,
  transcribing,
}

class VoiceAsrSession {
  const VoiceAsrSession({required this.snapshot, required this.engine});

  final CloudEngineSnapshot snapshot;
  final AsrEngine engine;

  Uri get endpoint => snapshot.endpoint.uri;

  String get providerLabel {
    final name = snapshot.displayName.trim();
    return name.isEmpty ? snapshot.adapterType.wire : name;
  }

  String get addressLabel => endpoint.toString();
}

abstract interface class VoiceAsrSessionResolver {
  Future<VoiceAsrSession?> resolve();
}

class VoiceInputState {
  const VoiceInputState({
    this.status = VoiceInputStatus.idle,
    this.elapsed = Duration.zero,
    this.errorCode,
    this.errorMessage,
    this.result,
    this.resultSerial = 0,
    this.maximumReached = false,
    this.recipientProvider,
    this.recipientAddress,
    this.failureAction,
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
  /// still unknown, so no upload or result has been emitted yet.
  final bool maximumReached;

  final String? recipientProvider;
  final String? recipientAddress;
  final VoiceInputFailureAction? failureAction;

  bool get recording => status == VoiceInputStatus.recording;

  bool get busy =>
      status == VoiceInputStatus.requestingPermission ||
      status == VoiceInputStatus.awaitingConsent ||
      status == VoiceInputStatus.transcribing;

  bool get needsRecipientConsent => status == VoiceInputStatus.awaitingConsent;

  VoiceInputState copyWith({
    VoiceInputStatus? status,
    Duration? elapsed,
    Object? errorCode = _unsetVoiceValue,
    Object? errorMessage = _unsetVoiceValue,
    Object? result = _unsetVoiceValue,
    int? resultSerial,
    bool? maximumReached,
    Object? recipientProvider = _unsetVoiceValue,
    Object? recipientAddress = _unsetVoiceValue,
    Object? failureAction = _unsetVoiceValue,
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
      recipientProvider: identical(recipientProvider, _unsetVoiceValue)
          ? this.recipientProvider
          : recipientProvider as String?,
      recipientAddress: identical(recipientAddress, _unsetVoiceValue)
          ? this.recipientAddress
          : recipientAddress as String?,
      failureAction: identical(failureAction, _unsetVoiceValue)
          ? this.failureAction
          : failureAction as VoiceInputFailureAction?,
    );
  }
}

class VoiceInputController extends StateNotifier<VoiceInputState> {
  // ignore: prefer_initializing_formals
  VoiceInputController({
    required this.space,
    required this.languageCode,
    required this.resolver,
    required this.recorder,
    required this.consentStore,
    this.onTrace,
    this.minimumDuration = const Duration(milliseconds: 700),
    this.maximumDuration = const Duration(seconds: 120),
    this.tickInterval = const Duration(milliseconds: 250),
  }) : super(const VoiceInputState());

  final SpaceId space;
  final String? languageCode;
  final Duration minimumDuration;
  final Duration maximumDuration;
  final Duration tickInterval;
  final VoiceAsrSessionResolver resolver;
  final VoiceRecorder recorder;
  final AsrRecipientConsentStore consentStore;
  final PerformanceTraceStarter? onTrace;

  Stopwatch? _stopwatch;
  Timer? _ticker;
  CancelToken? _cancelToken;
  VoiceAsrSession? _session;
  VoiceInputDelivery? _pendingConsentDelivery;
  RecordedVoice? _heldVoice;
  Duration _heldElapsed = Duration.zero;
  int _operation = 0;
  bool _pressed = false;
  bool _finishing = false;
  bool _captureStopped = false;
  int? _uploadingOperation;
  bool _disposed = false;
  bool _maximumReached = false;
  VoiceInputDelivery? _pendingDelivery;
  RecordedVoice? _retainedVoice;
  VoiceAsrSession? _retainedSession;
  VoiceInputDelivery? _retainedDelivery;
  Duration _retainedElapsed = Duration.zero;

  Future<void> startRecording() async {
    if (_disposed || state.busy || state.recording) {
      return;
    }

    final operation = ++_operation;
    _resetCaptureState();
    _pressed = true;
    state = VoiceInputState(
      status: VoiceInputStatus.requestingPermission,
      resultSerial: state.resultSerial,
    );
    try {
      final session = await resolver.resolve();
      if (!_isCurrent(operation)) {
        return;
      }
      if (session == null) {
        _pressed = false;
        _setIdleError(
          'missingConfig',
          '还没有可用的语音识别配置，请先到设置中选择或启用服务',
          action: VoiceInputFailureAction.openSettings,
        );
        return;
      }
      _session = session;
      state = state.copyWith(
        recipientProvider: session.providerLabel,
        recipientAddress: session.addressLabel,
      );

      final allowed = await recorder.hasPermission();
      if (!_isCurrent(operation)) {
        return;
      }
      if (!allowed) {
        _pressed = false;
        _setIdleError('permissionDenied', '需要麦克风权限才能语音输入，请在系统设置中允许录音');
        return;
      }
      if (!_pressed) {
        state = state.copyWith(status: VoiceInputStatus.idle);
        return;
      }

      await recorder.start();
      if (!_isCurrent(operation) || !_pressed) {
        try {
          await recorder.cancel();
        } catch (_) {
          // The capture is discarded; cleanup errors are not user-facing.
        }
        if (_isCurrent(operation)) {
          state = state.copyWith(status: VoiceInputStatus.idle);
        }
        return;
      }

      _stopwatch = Stopwatch()..start();
      _captureStopped = false;
      state = state.copyWith(
        status: VoiceInputStatus.recording,
        elapsed: Duration.zero,
        errorCode: null,
        errorMessage: null,
        result: null,
        maximumReached: false,
        failureAction: null,
      );
      _ticker = Timer.periodic(tickInterval, (_) => _onTick(operation));
    } catch (_) {
      _pressed = false;
      try {
        await recorder.cancel();
      } catch (_) {
        // Starting failed, so there is nothing useful left to cancel.
      }
      _setIdleError('recordingFailed', '无法启动麦克风，请稍后重试');
    }
  }

  /// Stops the active capture once and applies the release intent. Repeated or
  /// concurrent calls never stop twice or upload twice.
  Future<void> finishRecording({required VoiceInputDelivery delivery}) async {
    _pressed = false;
    if (state.status != VoiceInputStatus.recording) {
      return;
    }
    if (_finishing) {
      _pendingDelivery = delivery;
      return;
    }
    if (_maximumReached) {
      await _continueWithHeldCapture(delivery);
      return;
    }
    await _stopAndContinue(delivery);
  }

  Future<void> confirmRecipient() async {
    if (state.status != VoiceInputStatus.awaitingConsent) {
      return;
    }
    final session = _session;
    final delivery = _pendingConsentDelivery;
    final voice = _heldVoice;
    if (session == null || delivery == null || voice == null) {
      await declineRecipient();
      return;
    }
    try {
      await consentStore.acknowledge(session.endpoint);
    } catch (_) {
      _setIdleError('consentStorage', '无法保存接收方确认，请稍后重试');
      return;
    }
    if (!_disposed && state.status == VoiceInputStatus.awaitingConsent) {
      state = state.copyWith(
        status: VoiceInputStatus.transcribing,
        errorCode: null,
        errorMessage: null,
        failureAction: null,
      );
    }
    await _uploadHeldCapture(delivery);
  }

  Future<void> declineRecipient() async {
    _resetCaptureState();
    _operation++;
    _cancelToken?.cancel('recipient-declined');
    _cancelToken = null;
    if (!_disposed) {
      state = VoiceInputState(resultSerial: state.resultSerial);
    }
  }

  Future<void> retryUpload() async {
    if (_disposed ||
        state.failureAction != VoiceInputFailureAction.retryUpload ||
        _retainedVoice == null ||
        _retainedSession == null ||
        _retainedDelivery == null) {
      return;
    }
    _session = _retainedSession;
    _heldVoice = _retainedVoice;
    _heldElapsed = _retainedElapsed;
    state = state.copyWith(
      status: VoiceInputStatus.transcribing,
      errorCode: null,
      errorMessage: null,
      result: null,
      failureAction: null,
    );
    await _uploadHeldCapture(_retainedDelivery!);
  }

  void discardRetry() {
    if (_disposed) {
      return;
    }
    _operation++;
    _cancelToken?.cancel('retry-discarded');
    _cancelToken = null;
    _resetCaptureState();
    state = VoiceInputState(resultSerial: state.resultSerial);
  }

  Future<void> cancelRecording() async {
    _pressed = false;
    _operation++;
    _resetCaptureState();
    _ticker?.cancel();
    _ticker = null;
    _stopwatch?.stop();
    _stopwatch = null;
    _cancelToken?.cancel('cancelled');
    _cancelToken = null;
    if (!_disposed) {
      state = VoiceInputState(resultSerial: state.resultSerial);
    }
    try {
      await recorder.cancel();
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
      _pressed = false;
      _maximumReached = true;
      _ticker?.cancel();
      _ticker = null;
      if (!_disposed) {
        state = state.copyWith(maximumReached: true, elapsed: elapsed);
      }
      unawaited(_stopAtMaximum(operation, elapsed));
      return;
    }
    if (elapsed.inSeconds != state.elapsed.inSeconds) {
      state = state.copyWith(elapsed: elapsed);
    }
  }

  Future<void> _stopAtMaximum(int operation, Duration elapsed) async {
    if (_disposed || _finishing || _captureStopped) {
      return;
    }
    _finishing = true;
    _stopwatch?.stop();
    try {
      final voice = await recorder.stop();
      _captureStopped = true;
      if (!_isCurrent(operation)) {
        return;
      }
      if (!_validCapture(voice, elapsed)) {
        return;
      }
      _heldVoice = voice;
      _heldElapsed = elapsed;
      final pending = _pendingDelivery;
      _pendingDelivery = null;
      if (pending != null) {
        await _continueWithHeldCapture(pending);
      }
    } finally {
      _finishing = false;
    }
  }

  Future<void> _stopAndContinue(VoiceInputDelivery delivery) async {
    if (_disposed || _finishing || _captureStopped) {
      return;
    }
    _finishing = true;
    _ticker?.cancel();
    _ticker = null;
    _stopwatch?.stop();
    final elapsed = _stopwatch?.elapsed ?? state.elapsed;
    try {
      final voice = await recorder.stop();
      _captureStopped = true;
      if (_disposed) {
        return;
      }
      if (!_validCapture(voice, elapsed)) {
        return;
      }
      _heldVoice = voice;
      _heldElapsed = elapsed;
      final pending = _pendingDelivery;
      _pendingDelivery = null;
      await _continueWithHeldCapture(pending ?? delivery);
    } finally {
      _finishing = false;
    }
  }

  bool _validCapture(RecordedVoice? voice, Duration elapsed) {
    if (voice == null || voice.bytes.isEmpty) {
      _setIdleError('noAudio', '没有录到声音，请重试');
      return false;
    }
    if (elapsed < minimumDuration || voice.bytes.length < 1024) {
      _setIdleError('recordingTooShort', '录音太短，请按住说话');
      return false;
    }
    return true;
  }

  Future<void> _continueWithHeldCapture(VoiceInputDelivery delivery) async {
    final voice = _heldVoice;
    final session = _session;
    if (_disposed || voice == null || session == null) {
      return;
    }
    bool hasConsent;
    try {
      hasConsent = await consentStore.hasConsent(session.endpoint);
    } catch (_) {
      _setIdleError('consentStorage', '无法读取接收方确认，请稍后重试');
      return;
    }
    if (_disposed) {
      return;
    }
    if (!hasConsent) {
      _pendingConsentDelivery = delivery;
      state = state.copyWith(
        status: VoiceInputStatus.awaitingConsent,
        elapsed: _heldElapsed,
        recipientProvider: session.providerLabel,
        recipientAddress: session.addressLabel,
        errorCode: null,
        errorMessage: null,
        result: null,
        maximumReached: false,
        failureAction: null,
      );
      return;
    }
    if (state.status != VoiceInputStatus.transcribing) {
      state = state.copyWith(
        status: VoiceInputStatus.transcribing,
        elapsed: _heldElapsed,
        maximumReached: false,
      );
    }
    await _uploadHeldCapture(delivery);
  }

  Future<void> _uploadHeldCapture(VoiceInputDelivery delivery) async {
    final operation = _operation;
    if (_uploadingOperation == operation) {
      return;
    }
    final voice = _heldVoice;
    final session = _session;
    if (_disposed || voice == null || session == null) {
      return;
    }
    final trace = onTrace?.call('asrTranscribe', {
      'asrProvider': session.snapshot.adapterType.wire,
      'asrModel': session.snapshot.modelName,
    });
    _uploadingOperation = operation;
    final uploadCancelToken = CancelToken();
    _cancelToken = uploadCancelToken;
    try {
      final text = await session.engine.transcribe(
        audio: voice.bytes,
        mimeType: voice.mimeType,
        language: languageCode ?? 'auto',
        cancelToken: uploadCancelToken,
      );
      if (_disposed || !_isCurrent(operation)) {
        trace?.cancel(context: {'failureKind': 'cancelled'});
        return;
      }
      final normalized = text.trim();
      if (normalized.isEmpty) {
        trace?.finish(context: {'failureKind': 'invalidResponse'});
        _setIdleError('noSpeech', '没有识别到语音，请重试');
        return;
      }
      state = VoiceInputState(
        result: VoiceInputResult(
          transcript: normalized,
          delivery: delivery,
          mimeType: voice.mimeType,
          duration: _heldElapsed,
          audioBytes: delivery == VoiceInputDelivery.voice ? voice.bytes : null,
        ),
        resultSerial: state.resultSerial + 1,
        recipientProvider: session.providerLabel,
        recipientAddress: session.addressLabel,
      );
      trace?.finish(context: {'failureKind': 'none'});
      _resetCaptureState(keepSession: true);
    } on CloudEngineException catch (error) {
      if (_isCurrent(operation)) {
        trace?.finish(
          context: {
            'failureKind': error.kind.name,
            if (error.statusCode case final status?) 'httpStatus': status,
          },
        );
        _setEngineError(
          error,
          voice: voice,
          session: session,
          delivery: delivery,
          elapsed: _heldElapsed,
        );
      } else {
        trace?.cancel(context: {'failureKind': 'cancelled'});
      }
    } catch (_) {
      if (_isCurrent(operation)) {
        trace?.finish(context: {'failureKind': 'invalidResponse'});
        _setIdleError(
          'asrFailed',
          '语音识别失败，请重新录音',
          action: VoiceInputFailureAction.recordAgain,
        );
      } else {
        trace?.cancel(context: {'failureKind': 'cancelled'});
      }
    } finally {
      if (_uploadingOperation == operation) {
        _uploadingOperation = null;
      }
      if (identical(_cancelToken, uploadCancelToken)) {
        _cancelToken = null;
      }
    }
  }

  void _setEngineError(
    CloudEngineException error, {
    required RecordedVoice voice,
    required VoiceAsrSession session,
    required VoiceInputDelivery delivery,
    required Duration elapsed,
  }) {
    final opensSettings =
        error.kind == CloudFailureKind.configuration ||
        error.kind == CloudFailureKind.unauthorized;
    final canRetry =
        error.kind == CloudFailureKind.rateLimited ||
        error.kind == CloudFailureKind.server ||
        error.kind == CloudFailureKind.network;
    _setIdleError(
      'asr_${error.kind.name}',
      error.safeMessage,
      action: opensSettings
          ? VoiceInputFailureAction.openSettings
          : canRetry
          ? VoiceInputFailureAction.retryUpload
          : VoiceInputFailureAction.recordAgain,
      retainedVoice: canRetry ? voice : null,
      retainedSession: canRetry ? session : null,
      retainedDelivery: canRetry ? delivery : null,
      retainedElapsed: elapsed,
    );
  }

  void _setIdleError(
    String code,
    String message, {
    VoiceInputFailureAction? action = VoiceInputFailureAction.recordAgain,
    RecordedVoice? retainedVoice,
    VoiceAsrSession? retainedSession,
    VoiceInputDelivery? retainedDelivery,
    Duration retainedElapsed = Duration.zero,
  }) {
    if (_disposed) {
      return;
    }
    final recipientProvider = state.recipientProvider;
    final recipientAddress = state.recipientAddress;
    _resetCaptureState();
    _retainedVoice = retainedVoice;
    _retainedSession = retainedSession;
    _retainedDelivery = retainedDelivery;
    _retainedElapsed = retainedElapsed;
    state = VoiceInputState(
      errorCode: code,
      errorMessage: message,
      resultSerial: state.resultSerial,
      failureAction: action,
      recipientProvider: recipientProvider,
      recipientAddress: recipientAddress,
    );
  }

  void _resetCaptureState({bool keepSession = false}) {
    _maximumReached = false;
    _pendingDelivery = null;
    _pendingConsentDelivery = null;
    _heldVoice = null;
    _heldElapsed = Duration.zero;
    _retainedVoice = null;
    _retainedSession = null;
    _retainedDelivery = null;
    _retainedElapsed = Duration.zero;
    _stopwatch?.stop();
    _stopwatch = null;
    _ticker?.cancel();
    _ticker = null;
    _pressed = false;
    _finishing = false;
    _captureStopped = false;
    if (!keepSession) {
      _session = null;
    }
  }

  bool _isCurrent(int operation) => !_disposed && operation == _operation;

  @override
  void dispose() {
    _disposed = true;
    _operation++;
    _resetCaptureState();
    _cancelToken?.cancel('disposed');
    _cancelToken = null;
    unawaited(recorder.cancel());
    super.dispose();
  }
}
