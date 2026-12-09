import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/ai/cloud_engine_registry.dart';

import '../../local_ai/domain/space_id.dart';
import '../data/sentence_practice_evaluator.dart';
import '../data/sentence_practice_generator.dart';
import '../data/sentence_practice_repository.dart';
import '../domain/sentence_practice_content_resolver.dart';
import '../domain/sentence_practice_errors.dart';
import '../domain/sentence_practice_models.dart';

/// Immutable view state for one sentence-practice session.
class SentencePracticeSessionState {
  const SentencePracticeSessionState({
    this.snapshot,
    this.currentItemId,
    this.draftText = '',
    this.inputMode = SentencePracticeInputMode.text,
    this.loading = false,
    this.busy = false,
    this.referenceViewedItemIds = const <String>{},
    this.errorMessage,
  });

  final SentencePracticeSessionSnapshot? snapshot;
  final String? currentItemId;
  final String draftText;
  final SentencePracticeInputMode inputMode;
  final bool loading;
  final bool busy;
  final Set<String> referenceViewedItemIds;
  final String? errorMessage;

  bool get referenceViewedForNextAttempt {
    final id = currentItemId;
    return id != null && referenceViewedItemIds.contains(id);
  }

  SentencePracticeItem? get currentItem {
    final current = snapshot;
    final id = currentItemId;
    if (current == null || id == null) {
      return null;
    }
    for (final item in current.items) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }

  SentencePracticeAttempt? get latestAttempt {
    final current = snapshot;
    final item = currentItem;
    if (current == null || item == null) {
      return null;
    }
    SentencePracticeAttempt? latest;
    for (final attempt in current.attempts) {
      if (attempt.itemId != item.id) {
        continue;
      }
      if (latest == null || attempt.attemptNumber > latest.attemptNumber) {
        latest = attempt;
      }
    }
    return latest;
  }

  bool get isCompleted =>
      snapshot?.session.status == SentencePracticeSessionStatus.completed;

  bool get canGoNext {
    final item = currentItem;
    if (item == null || isCompleted) {
      return false;
    }
    if (item.status != SentencePracticeItemStatus.completed &&
        item.status != SentencePracticeItemStatus.skipped) {
      return false;
    }
    return !_hasPendingAttempt(item.id);
  }

  bool get canComplete {
    final current = snapshot;
    if (current == null || isCompleted) {
      return false;
    }
    if (current.items.length != current.session.questionCount ||
        current.items.any(
          (item) => item.status == SentencePracticeItemStatus.pending,
        )) {
      return false;
    }
    return !current.attempts.any(
      (attempt) => attempt.status == SentencePracticeAttemptStatus.pending,
    );
  }

  bool _hasPendingAttempt(String itemId) {
    return snapshot?.attempts.any(
          (attempt) =>
              attempt.itemId == itemId &&
              attempt.status == SentencePracticeAttemptStatus.pending,
        ) ??
        false;
  }

  SentencePracticeSessionState copyWith({
    SentencePracticeSessionSnapshot? snapshot,
    bool clearSnapshot = false,
    String? currentItemId,
    bool clearCurrentItem = false,
    String? draftText,
    SentencePracticeInputMode? inputMode,
    bool? loading,
    bool? busy,
    Set<String>? referenceViewedItemIds,
    String? errorMessage,
    bool clearError = false,
  }) {
    return SentencePracticeSessionState(
      snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
      currentItemId: clearCurrentItem
          ? null
          : (currentItemId ?? this.currentItemId),
      draftText: draftText ?? this.draftText,
      inputMode: inputMode ?? this.inputMode,
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      referenceViewedItemIds:
          referenceViewedItemIds ?? this.referenceViewedItemIds,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Owns persistence ordering and the one in-flight session operation.
class SentencePracticeSessionController
    extends StateNotifier<SentencePracticeSessionState> {
  SentencePracticeSessionController({
    required this.repository,
    required this.generator,
    required this.evaluator,
    required this.resolver,
    required this.space,
    this.engines,
    this.captureLlmSnapshot,
  }) : super(const SentencePracticeSessionState());

  final SentencePracticeRepository repository;
  final SentencePracticeGenerator generator;
  final SentencePracticeEvaluator evaluator;
  final SentencePracticeContentResolver resolver;
  final SpaceId space;
  final CloudEngineRegistry? engines;
  final Future<CloudEngineSnapshot?> Function()? captureLlmSnapshot;
  Future<bool> Function(CloudEngineSnapshot snapshot)? _confirmLegacyLlmBinding;

  String? _sessionId;
  bool _busy = false;
  void setLegacyLlmConfirmationHandler(
    Future<bool> Function(CloudEngineSnapshot snapshot) handler,
  ) {
    _confirmLegacyLlmBinding = handler;
  }

  /// Loads and validates one persisted session. A missing session is reported
  /// through [SentencePracticeSessionState.errorMessage].
  Future<void> load(String sessionId) {
    return _withBusy(() async {
      _sessionId = sessionId;
      if (mounted) {
        state = state.copyWith(
          loading: true,
          clearSnapshot: true,
          clearCurrentItem: true,
          draftText: '',
          referenceViewedItemIds: const <String>{},
          clearError: true,
        );
      }

      final snapshot = await repository.loadSession(sessionId);
      if (!mounted) {
        return;
      }
      if (snapshot == null) {
        state = state.copyWith(
          loading: false,
          clearSnapshot: true,
          clearCurrentItem: true,
          errorMessage: '练习会话不存在',
        );
        return;
      }

      state = state.copyWith(
        snapshot: snapshot,
        currentItemId: _initialItemId(snapshot),
        loading: false,
        draftText: '',
        referenceViewedItemIds: const <String>{},
        clearError: true,
      );
    });
  }

  /// Persists the normalized answer before asking the evaluator.
  Future<void> submit(String answer, {SentencePracticeInputMode? inputMode}) {
    return _withBusy(() async {
      final normalized = answer.trim();
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      if (normalized.isEmpty) {
        _setError('答案不能为空');
        return;
      }
      final item = _requireCurrentItem(snapshot);
      final latest = _latestAttempt(snapshot, item.id);

      if (latest?.status == SentencePracticeAttemptStatus.pending) {
        throw const SentencePracticeStateException('存在待评价作答，请先重试评价');
      }
      if (latest != null && latest.answerText.trim() == normalized) {
        _setError('答案和上一次相同，请修改后再提交');
        return;
      }

      final mode = inputMode ?? state.inputMode;
      state = state.copyWith(
        draftText: normalized,
        inputMode: mode,
        clearError: true,
      );
      final viewedReference = state.referenceViewedForNextAttempt;

      SentencePracticeAttempt attempt;
      try {
        attempt = await repository.createAttempt(
          itemId: item.id,
          answerText: normalized,
          inputMode: mode,
          referenceViewedBeforeAttempt: viewedReference,
        );
      } on Object {
        _setError('保存作答失败，请重试');
        rethrow;
      }

      if (mounted) {
        final nextViewed = Set<String>.of(state.referenceViewedItemIds)
          ..remove(item.id);
        state = state.copyWith(
          referenceViewedItemIds: Set<String>.unmodifiable(nextViewed),
        );
      }
      await _refreshSnapshot();
      await _evaluateAttempt(attempt: attempt, item: item);
    });
  }

  /// Retries the latest pending or failed attempt without creating a new one.
  Future<void> retryEvaluation() {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      final item = _requireCurrentItem(snapshot);
      final latest = _latestAttempt(snapshot, item.id);
      if (latest == null) {
        throw const SentencePracticeStateException('当前没有可重试的评价');
      }
      if (latest.status == SentencePracticeAttemptStatus.graded) {
        throw const SentencePracticeStateException('当前作答已经完成评价');
      }

      state = state.copyWith(
        draftText: latest.answerText,
        inputMode: latest.inputMode,
        clearError: true,
      );
      await _evaluateAttempt(attempt: latest, item: item);
    });
  }

  /// Clears the draft for the next attempt while keeping all history.
  Future<void> retryAnswer() {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      final item = _requireCurrentItem(snapshot);
      if (_latestAttempt(snapshot, item.id)?.status ==
          SentencePracticeAttemptStatus.pending) {
        throw const SentencePracticeStateException('存在待评价作答，请先重试评价');
      }
      state = state.copyWith(draftText: '', clearError: true);
    });
  }

  /// Advances only from a successfully graded or explicitly skipped item.
  Future<void> next() {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      final item = _requireCurrentItem(snapshot);
      if (!state.canGoNext) {
        throw const SentencePracticeStateException('当前题尚未成功评价或跳过');
      }

      final index = snapshot.items.indexWhere(
        (candidate) => candidate.id == item.id,
      );
      if (index < 0 || index >= snapshot.items.length - 1) {
        throw const SentencePracticeStateException('已经是最后一题');
      }
      _selectItem(snapshot.items[index + 1].id);
    });
  }

  /// Selects any question in this session by stable zero-based position.
  Future<void> selectQuestionAt(int index) {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      if (index < 0 || index >= snapshot.items.length) {
        throw const SentencePracticeStateException('题目不存在');
      }
      _selectItem(snapshot.items[index].id);
    });
  }

  /// Selects any question in this session by its stable item ID.
  Future<void> selectQuestion(String itemId) {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      if (!snapshot.items.any((item) => item.id == itemId)) {
        throw const SentencePracticeStateException('题目不存在');
      }
      _selectItem(itemId);
    });
  }

  /// Marks the current item skipped without implicitly advancing.
  Future<void> skip() {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      final item = _requireCurrentItem(snapshot);
      if (item.status == SentencePracticeItemStatus.completed) {
        throw const SentencePracticeStateException('已作答的题目不能跳过');
      }
      if (state._hasPendingAttempt(item.id)) {
        throw const SentencePracticeStateException('存在待评价作答，不能跳过');
      }

      try {
        await repository.skipItem(item.id);
      } on Object catch (error) {
        _setError(_safeMessage(error, '跳过题目失败，请重试'));
        rethrow;
      }
      await _refreshSnapshot();
      state = state.copyWith(
        draftText: '',
        referenceViewedItemIds: _withoutViewedReference(item.id),
        clearError: true,
      );
    });
  }

  /// Generates and persists a replacement only while the item has no attempts.
  Future<void> replaceQuestion() {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      final item = _requireCurrentItem(snapshot);
      if (_latestAttempt(snapshot, item.id) != null) {
        throw const SentencePracticeStateException('已有作答记录的题目不能换题');
      }

      final session = snapshot.session;
      final config = SentencePracticeConfig(
        languageCode: session.languageCode,
        languageName: session.languageName,
        exerciseMode: session.exerciseMode,
        topic: session.topic ?? '',
        difficulty: session.difficulty,
        questionCount: session.questionCount,
      );
      SentencePracticeQuestionPrompt prompt;
      try {
        final source = await resolver.resolve(config);
        final pinnedSession = await _ensureBoundLlm(session);
        if (pinnedSession == null) {
          _setError('请先确认当前文本模型后再继续练习');
          return;
        }
        prompt = await _generatorFor(pinnedSession).replaceOne(
          space: space,
          config: config,
          source: source,
          requestedType: item.type,
        );
        await repository.replacePendingItem(itemId: item.id, prompt: prompt);
      } on Object catch (error) {
        _setError(_safeMessage(error, '换题失败，请稍后重试'));
        rethrow;
      }

      await _refreshSnapshot();
      state = state.copyWith(
        draftText: '',
        referenceViewedItemIds: _withoutViewedReference(item.id),
        clearError: true,
      );
    });
  }

  /// Marks reference viewing for exactly the next persisted attempt.
  void markReferenceViewed() {
    _requireEditableSnapshot();
    final item = _requireCurrentItem(_requireSnapshot());
    state = state.copyWith(
      referenceViewedItemIds: Set<String>.unmodifiable({
        ...state.referenceViewedItemIds,
        item.id,
      }),
      clearError: true,
    );
  }

  /// Updates the local, non-persisted draft.
  void updateDraft(String value) {
    _requireEditableSnapshot();
    state = state.copyWith(draftText: value, clearError: true);
  }

  /// Selects the input mode used by the next submission.
  void setInputMode(SentencePracticeInputMode mode) {
    _requireEditableSnapshot();
    state = state.copyWith(inputMode: mode, clearError: true);
  }

  /// Ends the session only after every item is graded/skipped and no attempt is pending.
  Future<void> complete() {
    return _withBusy(() async {
      final snapshot = _requireSnapshot();
      _requireMutable(snapshot);
      if (!state.canComplete) {
        if (snapshot.items.any(
          (item) => item.status == SentencePracticeItemStatus.pending,
        )) {
          throw const SentencePracticeStateException('仍有未完成题目');
        }
        throw const SentencePracticeStateException('仍有待评价作答');
      }

      try {
        await repository.completeSession(snapshot.session.id);
      } on Object catch (error) {
        _setError(_safeMessage(error, '结束练习失败，请重试'));
        rethrow;
      }
      await _refreshSnapshot();
      state = state.copyWith(
        draftText: '',
        referenceViewedItemIds: const <String>{},
        clearError: true,
      );
    });
  }

  Future<void> _evaluateAttempt({
    required SentencePracticeAttempt attempt,
    required SentencePracticeItem item,
  }) async {
    SentencePracticeFeedback feedback;
    final originalSession = _requireSnapshot().session;
    final session = await _ensureBoundLlm(originalSession);
    if (session == null) {
      _setError('请先确认当前文本模型后再继续练习');
      return;
    }
    try {
      feedback = await _evaluatorFor(session).evaluate(
        space: space,
        item: item,
        languageCode: session.languageCode,
        languageName: session.languageName,
        difficulty: session.difficulty,
        answer: attempt.answerText,
      );
    } on Object catch (error) {
      try {
        await repository.failAttempt(attempt.id);
        await _refreshSnapshot();
      } on Object {
        // The attempt remains pending and can be retried from persisted state.
      }
      _setError(_safeMessage(error, '评价生成失败，请重试'));
      return;
    }

    try {
      await repository.completeAttempt(
        attemptId: attempt.id,
        feedback: feedback,
      );
      await _refreshSnapshot();
      if (mounted) {
        state = state.copyWith(clearError: true);
      }
    } on Object {
      _setError('评价结果保存失败，请重试');
    }
  }

  Future<SentencePracticeSession?> _ensureBoundLlm(
    SentencePracticeSession session,
  ) async {
    final existing = session.llmSnapshot;
    if (existing != null) {
      return session;
    }
    final capture = captureLlmSnapshot;
    if (capture == null) {
      return session;
    }
    final confirm = _confirmLegacyLlmBinding;
    if (confirm == null) {
      return null;
    }
    final captured = await capture();
    if (captured == null) {
      return session;
    }
    if (!await confirm(captured)) {
      return null;
    }
    await repository.bindLlmIfAbsent(space, session.id, captured);
    await _refreshSnapshot();
    return _requireSnapshot().session;
  }

  SentencePracticeEvaluator _evaluatorFor(SentencePracticeSession session) {
    final snapshot = session.llmSnapshot;
    final registry = engines;
    return snapshot != null && registry != null
        ? SentencePracticeEvaluator(llm: registry.llm(snapshot))
        : evaluator;
  }

  SentencePracticeGenerator _generatorFor(SentencePracticeSession session) {
    final snapshot = session.llmSnapshot;
    final registry = engines;
    return snapshot != null && registry != null
        ? SentencePracticeGenerator(llm: registry.llm(snapshot))
        : generator;
  }

  Future<void> _refreshSnapshot() async {
    final sessionId = _sessionId;
    if (sessionId == null) {
      throw const SentencePracticeStateException('练习会话不存在');
    }
    final snapshot = await repository.loadSession(sessionId);
    if (snapshot == null) {
      throw const SentencePracticeStateException('练习会话不存在');
    }
    if (mounted) {
      state = state.copyWith(snapshot: snapshot);
    }
  }

  SentencePracticeSessionSnapshot _requireSnapshot() {
    final snapshot = state.snapshot;
    if (snapshot == null) {
      throw const SentencePracticeStateException('练习会话不存在');
    }
    return snapshot;
  }

  SentencePracticeItem _requireCurrentItem(
    SentencePracticeSessionSnapshot snapshot,
  ) {
    final current = state.currentItem;
    if (current == null) {
      throw const SentencePracticeStateException('当前没有可作答题目');
    }
    return current;
  }

  void _requireMutable(SentencePracticeSessionSnapshot snapshot) {
    if (snapshot.session.status == SentencePracticeSessionStatus.completed) {
      throw const SentencePracticeStateException('练习已结束，不能修改');
    }
  }

  void _requireEditableSnapshot() {
    _requireNotBusy();
    final snapshot = _requireSnapshot();
    _requireMutable(snapshot);
  }

  void _requireNotBusy() {
    if (_busy || state.busy) {
      throw const SentencePracticeStateException('操作正在进行，请稍候');
    }
  }

  Future<T> _withBusy<T>(Future<T> Function() action) async {
    _requireNotBusy();
    _busy = true;
    if (mounted) {
      state = state.copyWith(busy: true, clearError: true);
    }
    try {
      return await action();
    } on SentencePracticeValidationException catch (error) {
      if (state.errorMessage == null) {
        _setError(error.message);
      }
      rethrow;
    } on SentencePracticeStateException catch (error) {
      if (state.errorMessage == null) {
        _setError(error.message);
      }
      rethrow;
    } finally {
      _busy = false;
      if (mounted) {
        state = state.copyWith(busy: false);
      }
    }
  }

  void _setError(String message) {
    if (mounted) {
      state = state.copyWith(errorMessage: message);
    }
  }

  void _selectItem(String itemId) {
    if (state.currentItemId == itemId) {
      return;
    }
    state = state.copyWith(
      currentItemId: itemId,
      draftText: '',
      clearError: true,
    );
  }

  Set<String> _withoutViewedReference(String itemId) {
    final next = Set<String>.of(state.referenceViewedItemIds)..remove(itemId);
    return Set<String>.unmodifiable(next);
  }

  String? _initialItemId(SentencePracticeSessionSnapshot snapshot) {
    for (final item in snapshot.items) {
      if (item.status == SentencePracticeItemStatus.pending) {
        return item.id;
      }
    }
    return snapshot.items.isEmpty ? null : snapshot.items.first.id;
  }

  SentencePracticeAttempt? _latestAttempt(
    SentencePracticeSessionSnapshot snapshot,
    String itemId,
  ) {
    SentencePracticeAttempt? latest;
    for (final attempt in snapshot.attempts) {
      if (attempt.itemId != itemId) {
        continue;
      }
      if (latest == null || attempt.attemptNumber > latest.attemptNumber) {
        latest = attempt;
      }
    }
    return latest;
  }

  String _safeMessage(Object error, String fallback) {
    if (error is SentencePracticeValidationException) {
      return error.message;
    }
    if (error is SentencePracticeStateException) {
      return error.message;
    }
    if (error is SentencePracticeEvaluationException) {
      return error.message;
    }
    if (error is SentencePracticeGenerationException) {
      return error.message;
    }
    return fallback;
  }
}
