import 'dart:async';

import 'package:dio/dio.dart';

import '../data/local_ai_file_store.dart';
import '../data/local_session_repository.dart';
import '../domain/local_ai_failure_code.dart';
import '../domain/local_ai_models.dart';
import '../domain/performance_sentence_splitter.dart';
import '../domain/sentence_splitter.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';
import 'audio_pipeline.dart';

/// Streams reply text into reveal state and schedules its TTS audio.
///
/// Owns the per-reply stream state (sentence splitter, pending/revealed text,
/// reveal ordering, TTS task list). The concurrency token stays with
/// [LocalChatController]: this class only receives an "is this operation still
/// current" callback and reads the cancel token through a getter, so every
/// async step re-checks liveness before writing state or the database.
class LocalChatSpeechCoordinator {
  LocalChatSpeechCoordinator({
    required this.space,
    required this.sessionId,
    required this.sessions,
    required this.files,
    required this.audioService,
    required this.incrementalPlayback,
    required this.ttsLimiter,
    required this.writeInterval,
    required this.writeCharacterThreshold,
    required this.isCurrent,
    required this.cancelToken,
    required this.session,
    required this.replaceStateAudio,
    required this.replaceStateMessage,
    required this.applySession,
  });

  final SpaceId space;
  final String sessionId;
  final LocalSessionRepository sessions;
  final LocalAiFileStore files;
  final SegmentAudioService audioService;
  final IncrementalPlaybackQueue incrementalPlayback;
  final AsyncTaskLimiter ttsLimiter;
  final Duration writeInterval;
  final int writeCharacterThreshold;
  final bool Function(int operation) isCurrent;
  final CancelToken? Function() cancelToken;
  final LocalSession? Function() session;
  final void Function(LocalAudioSegment segment) replaceStateAudio;
  final void Function(
    String messageId, {
    String? text,
    LocalMessageStatus? status,
  })
  replaceStateMessage;
  final void Function(LocalSession session) applySession;

  PerformanceSentenceSplitter _splitter = PerformanceSentenceSplitter();
  int _sentenceSeq = 0;
  int _unpersistedCharacters = 0;
  String _currentText = '';
  String _visibleText = '';
  int _nextRevealSeq = 1;
  int _revealSeqCounter = 0;
  final Map<int, String> _pendingRevealText = {};
  final Set<int> _readyRevealSeqs = {};
  final Map<int, int> _revealSeqForAudio = {};
  String? _assistantMessageId;
  DateTime _lastPersist = DateTime.now();
  List<Future<void>> _ttsTasks = [];
  bool _coalesceSpeech = false;
  final List<String> _coalescedSpeechParts = [];

  String get currentText => _currentText;
  String? get assistantMessageId => _assistantMessageId;
  bool get coalesceSpeech => _coalesceSpeech;

  /// Schedules whatever sentence fragments the splitter still holds.
  Future<void> scheduleTail(int operation) {
    return appendAndScheduleSegments(_splitter.finishSegments(), operation);
  }

  void reset() {
    _currentText = '';
    _visibleText = '';
    _nextRevealSeq = 1;
    _revealSeqCounter = 0;
    _pendingRevealText.clear();
    _readyRevealSeqs.clear();
    _revealSeqForAudio.clear();
    _assistantMessageId = null;
    _sentenceSeq = 0;
    _unpersistedCharacters = 0;
    _lastPersist = DateTime.now();
    _splitter = PerformanceSentenceSplitter();
    _ttsTasks = [];
    _coalesceSpeech = false;
    _coalescedSpeechParts.clear();
  }

  /// Starts one streamed reply on the given assistant row.
  void beginMessage({
    required String assistantId,
    required bool coalesceSpeech,
  }) {
    _assistantMessageId = assistantId;
    // Voice design is not reproducible across separate requests. Coalescing
    // the whole reply into one request keeps one timbre and avoids each
    // sentence being read as an unrelated generation.
    _coalesceSpeech = coalesceSpeech;
  }

  Future<void> handleDelta(String delta, int operation) async {
    if (!isCurrent(operation) || delta.isEmpty) {
      return;
    }
    final segments = _splitter.addSegments(delta);
    await appendAndScheduleSegments(segments, operation);
    _unpersistedCharacters += delta.length;
    await persistStreaming(force: false);
  }

  /// Adds one already-complete model reply. The display text becomes available
  /// immediately; speech scheduling still follows the sentence splitter so
  /// existing segment storage and reveal sequencing stay unchanged.
  Future<void> appendReply(String reply, int operation) async {
    if (!isCurrent(operation) || reply.isEmpty) {
      return;
    }
    final segments = _splitter.addSegments(reply);
    await appendAndScheduleSegments(segments, operation);
    await appendAndScheduleSegments(_splitter.finishSegments(), operation);
    _unpersistedCharacters += reply.length;
    await persistStreaming(force: false);
  }

  Future<void> appendAndScheduleSegments(
    List<SpeechTextSegment> segments,
    int operation,
  ) async {
    // Drain the whole batch into display text before any scheduling can fail.
    for (final segment in segments) {
      _currentText += segment.rawText;
    }
    if (_coalesceSpeech) {
      for (final segment in segments) {
        final speechText = segment.speechText.trim();
        if (speechText.isNotEmpty) {
          _coalescedSpeechParts.add(speechText);
        }
      }
      return;
    }
    for (final segment in segments) {
      await _scheduleSegment(segment, operation);
    }
  }

  void appendPendingText() {
    for (final segment in _splitter.finishSegments()) {
      _currentText += segment.rawText;
    }
  }

  void trimCurrentText() {
    _currentText = _currentText.trimRight();
  }

  Future<void> persistStreaming({required bool force}) async {
    final messageId = _assistantMessageId;
    if (messageId == null) {
      return;
    }
    final elapsed = DateTime.now().difference(_lastPersist) >= writeInterval;
    if (!force &&
        !elapsed &&
        _unpersistedCharacters < writeCharacterThreshold) {
      return;
    }
    await sessions.updateAssistantMessage(
      space: space,
      messageId: messageId,
      text: _visibleText,
      status: LocalMessageStatus.streaming,
    );
    _lastPersist = DateTime.now();
    _unpersistedCharacters = 0;
  }

  Future<void> waitForSpeech() {
    return Future.wait(List<Future<void>>.of(_ttsTasks));
  }

  void revealAllText() {
    _visibleText = _currentText;
    _pendingRevealText.clear();
    _readyRevealSeqs.clear();
    _revealSeqForAudio.clear();
    _nextRevealSeq = 1;
    _revealSeqCounter = 0;
    final messageId = _assistantMessageId;
    if (messageId != null) {
      replaceStateMessage(messageId, text: _visibleText);
    }
  }

  Future<void> scheduleCoalescedSpeech(int operation) async {
    final speechText = _coalescedSpeechParts.join(' ').trim();
    await _scheduleSpeechSegment(
      rawText: _currentText,
      speechText: speechText,
      operation: operation,
    );
  }

  Future<void> _scheduleSegment(
    SpeechTextSegment segment,
    int operation,
  ) async {
    await _scheduleSpeechSegment(
      rawText: segment.rawText,
      speechText: segment.speechText,
      operation: operation,
    );
  }

  Future<void> _scheduleSpeechSegment({
    required String rawText,
    required String speechText,
    required int operation,
  }) async {
    final messageId = _assistantMessageId;
    if (messageId == null || !isCurrent(operation)) {
      return;
    }
    final revealSeq = _reserveRevealText(rawText);
    if (speechText.isEmpty) {
      _markRevealReady(revealSeq);
      return;
    }

    final seq = ++_sentenceSeq;
    final audioSegment = await sessions.ensureAudioSegment(
      space: space,
      sessionId: sessionId,
      messageId: messageId,
      seq: seq,
      text: speechText,
    );
    _revealSeqForAudio[seq] = revealSeq;
    replaceStateAudio(audioSegment);
    if (audioSegment.status == LocalAudioStatus.ready &&
        audioSegment.relativePath != null) {
      _markAudioTextReady(seq);
      await _acceptReady(audioSegment, operation);
      return;
    }
    _ttsTasks.add(
      ttsLimiter.run(() => _synthesizeSegment(audioSegment, operation)),
    );
  }

  int _reserveRevealText(String rawText) {
    final revealSeq = ++_revealSeqCounter;
    _pendingRevealText[revealSeq] = rawText;
    return revealSeq;
  }

  void _markAudioTextReady(int audioSeq) {
    final revealSeq = _revealSeqForAudio.remove(audioSeq);
    if (revealSeq != null) {
      _markRevealReady(revealSeq);
    }
  }

  void _markRevealReady(int revealSeq) {
    _readyRevealSeqs.add(revealSeq);
    _flushReadyText();
  }

  void _flushReadyText() {
    var changed = false;
    while (_readyRevealSeqs.remove(_nextRevealSeq)) {
      final rawText = _pendingRevealText.remove(_nextRevealSeq);
      _nextRevealSeq++;
      if (rawText != null && rawText.isNotEmpty) {
        _visibleText += rawText;
        changed = true;
      }
    }
    final messageId = _assistantMessageId;
    if (changed && messageId != null) {
      replaceStateMessage(messageId, text: _visibleText);
    }
  }

  Future<void> _acceptReady(LocalAudioSegment segment, int operation) async {
    final current = session();
    if (!isCurrent(operation) ||
        current == null ||
        segment.relativePath == null) {
      return;
    }
    final file = await files.resolveRelative(segment.relativePath!);
    if (file == null) {
      return;
    }
    await incrementalPlayback.acceptReady(
      PlayableAudio(
        messageId: segment.messageId,
        segmentSeq: segment.seq,
        path: file.path,
        playbackRate: current.voiceSnapshot.style.playbackRate,
      ),
    );
  }

  Future<void> _synthesizeSegment(
    LocalAudioSegment segment,
    int operation,
  ) async {
    if (!isCurrent(operation) || cancelToken()?.isCancelled == true) {
      return;
    }
    final current = session();
    if (current == null) {
      return;
    }
    final synthesizing = await sessions.updateAudioSegment(
      space: space,
      segmentId: segment.id,
      status: LocalAudioStatus.synthesizing,
    );
    if (synthesizing == null) {
      return;
    }
    if (!isCurrent(operation) || cancelToken()?.isCancelled == true) {
      await _persistCancelledSynthesis(synthesizing);
      return;
    }
    replaceStateAudio(synthesizing);

    try {
      final context = current.ttsContext;
      final isMimo = context.provider == TtsProviderKind.mimo;
      final synthesisVoice = isMimo
          ? _voiceForSynthesis(current)
          : current.voiceSnapshot;
      final anchor = isMimo ? current.snapshotVoiceAssetId?.trim() : null;
      final needsDesignAnchor =
          isMimo &&
          synthesisVoice.sourceKind == VoiceSourceKind.design &&
          (anchor == null || anchor.isEmpty);
      final directorPrompt = isMimo
          ? current.roleSnapshot?.directorPrompt ?? ''
          : '';
      final String path;
      if (needsDesignAnchor) {
        final result = await audioService.synthesizeDesignAndStore(
          context: context,
          voice: synthesisVoice,
          sessionId: sessionId,
          messageId: segment.messageId,
          seq: segment.seq,
          text: segment.text,
          directorPrompt: directorPrompt,
          cancelToken: cancelToken(),
        );
        path = result.path;
        final anchorAssetId = result.anchorAssetId;
        if (anchorAssetId != null &&
            isCurrent(operation) &&
            cancelToken()?.isCancelled != true) {
          final updated = await sessions.attachSnapshotVoiceAsset(
            space: space,
            sessionId: sessionId,
            assetId: anchorAssetId,
          );
          if (isCurrent(operation) && updated != null) {
            applySession(updated);
          }
        }
      } else {
        path = await audioService.synthesizeAndStore(
          context: context,
          voice: synthesisVoice,
          sessionId: sessionId,
          messageId: segment.messageId,
          seq: segment.seq,
          text: segment.text,
          directorPrompt: directorPrompt,
          cancelToken: cancelToken(),
        );
      }
      if (!isCurrent(operation) || cancelToken()?.isCancelled == true) {
        await _persistCancelledSynthesis(synthesizing);
        return;
      }
      final finalized = await sessions.finalizeAudioSegmentIfCurrent(
        space: space,
        segmentId: segment.id,
        expectedUpdatedAt: synthesizing.updatedAt,
        status: LocalAudioStatus.ready,
        relativePath: path,
      );
      if (!finalized) {
        return;
      }
      final ready = _copyAudio(
        segment,
        status: LocalAudioStatus.ready,
        relativePath: path,
        mimeType: 'audio/mpeg',
      );
      replaceStateAudio(ready);
      _markAudioTextReady(segment.seq);
      await _acceptReady(ready, operation);
    } on TtsException catch (error) {
      if (!isCurrent(operation) || cancelToken()?.isCancelled == true) {
        await _persistCancelledSynthesis(synthesizing);
        return;
      }
      await _failSynthesisAttempt(
        synthesizing,
        LocalAiFailureCode.fromTtsFailureKind(error.kind).name,
        error.message,
      );
    } catch (_) {
      if (!isCurrent(operation) || cancelToken()?.isCancelled == true) {
        await _persistCancelledSynthesis(synthesizing);
        return;
      }
      await _failSynthesisAttempt(synthesizing, 'audioFailed', '音频生成失败，可稍后重试');
    }
  }

  Future<void> _persistCancelledSynthesis(LocalAudioSegment segment) async {
    await sessions.finalizeAudioSegmentIfCurrent(
      space: space,
      segmentId: segment.id,
      expectedUpdatedAt: segment.updatedAt,
      status: LocalAudioStatus.failed,
      errorCode: LocalAiFailureCode.cancelled.name,
      errorMessage: '音频生成已取消',
    );
  }

  Future<void> _failSynthesisAttempt(
    LocalAudioSegment segment,
    String errorCode,
    String errorMessage,
  ) async {
    final finalized = await sessions.finalizeAudioSegmentIfCurrent(
      space: space,
      segmentId: segment.id,
      expectedUpdatedAt: segment.updatedAt,
      status: LocalAudioStatus.failed,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    if (!finalized) {
      return;
    }
    _markAudioTextReady(segment.seq);
    replaceStateAudio(
      _copyAudio(
        segment,
        status: LocalAudioStatus.failed,
        errorCode: errorCode,
        errorMessage: errorMessage,
      ),
    );
    await incrementalPlayback.acceptFailure(segment.messageId, segment.seq);
  }

  Future<void> markAudioFailed(
    LocalAudioSegment segment,
    String errorCode,
    String errorMessage,
  ) async {
    _markAudioTextReady(segment.seq);
    await sessions.updateAudioSegment(
      space: space,
      segmentId: segment.id,
      status: LocalAudioStatus.failed,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    replaceStateAudio(
      _copyAudio(
        segment,
        status: LocalAudioStatus.failed,
        errorCode: errorCode,
        errorMessage: errorMessage,
      ),
    );
    await incrementalPlayback.acceptFailure(segment.messageId, segment.seq);
  }

  VoiceSnapshot _voiceForSynthesis(LocalSession session) {
    final voice = session.voiceSnapshot;
    final anchor = session.snapshotVoiceAssetId?.trim();
    if (voice.sourceKind == VoiceSourceKind.design &&
        anchor != null &&
        anchor.isNotEmpty) {
      return VoiceSnapshot(
        profileName: voice.profileName,
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: anchor,
        style: voice.style,
        instructionVersion: voice.instructionVersion,
      );
    }
    return voice;
  }

  LocalAudioSegment _copyAudio(
    LocalAudioSegment segment, {
    LocalAudioStatus? status,
    String? relativePath,
    String? mimeType,
    String? errorCode,
    String? errorMessage,
  }) {
    return LocalAudioSegment(
      id: segment.id,
      sessionId: segment.sessionId,
      messageId: segment.messageId,
      spaceId: segment.spaceId,
      seq: segment.seq,
      text: segment.text,
      status: status ?? segment.status,
      relativePath: relativePath ?? segment.relativePath,
      mimeType: mimeType ?? segment.mimeType,
      errorCode: errorCode ?? segment.errorCode,
      errorMessage: errorMessage ?? segment.errorMessage,
      kind: segment.kind,
      createdAt: segment.createdAt,
      updatedAt: segment.updatedAt,
    );
  }
}
