import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_models.dart';
import '../data/sentence_practice_device_preferences.dart';
import '../data/sentence_practice_generator.dart';
import '../data/sentence_practice_settings_store.dart';
import '../domain/sentence_practice_errors.dart';
import '../domain/sentence_practice_models.dart';

/// Starts one fully validated session from the setup configuration.
typedef SentencePracticeStartCallback =
    Future<SentencePracticeSessionSnapshot> Function({
      required SentencePracticeConfig config,
      CancelToken? cancelToken,
    });

/// Persistence needed to restore the practice shape and device privacy state.
abstract interface class SentencePracticeConfigPersistence {
  Future<SentencePracticeSettings> readSettings();

  Future<bool> hasAcknowledgedPrivacyNotice();

  Future<void> acknowledgePrivacyNotice();
}

/// Adapts the production settings and device-preference stores.
class StoreSentencePracticeConfigPersistence
    implements SentencePracticeConfigPersistence {
  const StoreSentencePracticeConfigPersistence({
    required this.settings,
    required this.preferences,
  });

  final SentencePracticeSettingsStore settings;
  final SentencePracticeDevicePreferences preferences;

  @override
  Future<void> acknowledgePrivacyNotice() {
    return preferences.acknowledgePrivacyNotice();
  }

  @override
  Future<bool> hasAcknowledgedPrivacyNotice() {
    return preferences.hasAcknowledgedPrivacyNotice();
  }

  @override
  Future<SentencePracticeSettings> readSettings() {
    return settings.read();
  }
}

/// Editable setup values plus async load/start state.
class SentencePracticeConfigState {
  const SentencePracticeConfigState({
    required this.languages,
    required this.config,
    required this.defaultLanguageCode,
    required this.loading,
    required this.starting,
    required this.privacyNoticeVisible,
    required this.modeRestrictionVisible,
    this.errorMessage,
    this.lastSessionId,
  });

  final List<LearningLanguage> languages;
  final SentencePracticeConfig config;

  /// Plan language when installed, otherwise English. Kept for reconciliation.
  final String defaultLanguageCode;

  final bool loading;
  final bool starting;
  final bool privacyNoticeVisible;
  final bool modeRestrictionVisible;
  final String? errorMessage;
  final String? lastSessionId;

  bool get hasInstalledLanguages => languages.isNotEmpty;

  SentencePracticeConfigState copyWith({
    List<LearningLanguage>? languages,
    SentencePracticeConfig? config,
    String? defaultLanguageCode,
    bool? loading,
    bool? starting,
    bool? privacyNoticeVisible,
    bool? modeRestrictionVisible,
    String? errorMessage,
    bool clearError = false,
    String? lastSessionId,
    bool clearLastSessionId = false,
  }) {
    return SentencePracticeConfigState(
      languages: languages ?? this.languages,
      config: config ?? this.config,
      defaultLanguageCode: defaultLanguageCode ?? this.defaultLanguageCode,
      loading: loading ?? this.loading,
      starting: starting ?? this.starting,
      privacyNoticeVisible: privacyNoticeVisible ?? this.privacyNoticeVisible,
      modeRestrictionVisible:
          modeRestrictionVisible ?? this.modeRestrictionVisible,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastSessionId: clearLastSessionId
          ? null
          : (lastSessionId ?? this.lastSessionId),
    );
  }
}

/// Owns setup defaults, edits and the one in-flight start operation.
class SentencePracticeConfigController
    extends StateNotifier<SentencePracticeConfigState> {
  SentencePracticeConfigController({
    required List<LearningLanguage> installedLanguages,
    required this.persistence,
    required this.startSession,
    String? planLanguageCode,
  }) : _planLanguageCode = _normalizeOptionalLanguageCode(planLanguageCode),
       super(
         _initialState(
           languages: installedLanguages,
           planLanguageCode: planLanguageCode,
         ),
       );

  final SentencePracticeConfigPersistence persistence;
  final SentencePracticeStartCallback startSession;
  String? _planLanguageCode;

  Future<void>? _loading;
  bool _starting = false;
  CancelToken? _activeCancelToken;

  /// Loads persisted shape and device privacy state once.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    if (mounted) {
      state = state.copyWith(loading: true, clearError: true);
    }

    var settings = SentencePracticeSettings.defaults;
    var privacyAcknowledged = false;
    try {
      settings = await persistence.readSettings();
    } on Object {
      // Defaults are a valid fallback; loading must not block setup.
    }
    try {
      privacyAcknowledged = await persistence.hasAcknowledgedPrivacyNotice();
    } on Object {
      // Showing the notice again is safer than silently skipping it.
    }

    if (!mounted) {
      return;
    }
    final mode = _safeMode(state.config.languageCode, settings.exerciseMode);
    state = state.copyWith(
      config: state.config.copyWith(
        exerciseMode: mode,
        topic: _truncateTopic(settings.topic),
        difficulty: settings.difficulty,
        questionCount: settings.questionCount,
      ),
      loading: false,
      privacyNoticeVisible: !privacyAcknowledged,
      modeRestrictionVisible: isChineseSentencePracticeLanguage(
        state.config.languageCode,
      ),
      clearError: true,
    );
  }

  /// Selects one of the installed catalog entries only.
  void selectLanguage(LearningLanguage language) {
    final installed = _findLanguage(state.languages, language.code);
    if (installed == null) {
      return;
    }
    _selectInstalledLanguage(installed, clearError: true);
  }

  /// Applies a plan-language change without replacing an installed selection.
  ///
  /// The latest plan language is retained for a later fallback if the user's
  /// selected language is eventually removed from the installed catalog.
  void reconcilePlanLanguage(String? planLanguageCode) {
    _planLanguageCode = _normalizeOptionalLanguageCode(planLanguageCode);
    final fallback = _fallbackLanguage(
      state.languages,
      planLanguageCode: _planLanguageCode,
    );
    if (_findLanguage(state.languages, state.config.languageCode) != null) {
      state = state.copyWith(defaultLanguageCode: fallback?.code);
      return;
    }
    reconcileLanguages(state.languages);
  }

  /// Replaces the selectable catalog and falls back to plan language, then English.
  void reconcileLanguages(List<LearningLanguage> languages) {
    final reconciled = _normalizeLanguages(languages);
    final selected = _findLanguage(reconciled, state.config.languageCode);
    final language =
        selected ??
        _fallbackLanguage(reconciled, planLanguageCode: _planLanguageCode);
    final mode = _safeMode(language?.code ?? '', state.config.exerciseMode);

    state = state.copyWith(
      languages: reconciled,
      defaultLanguageCode:
          _fallbackLanguage(
            reconciled,
            planLanguageCode: _planLanguageCode,
          )?.code ??
          state.defaultLanguageCode,
      config: state.config.copyWith(
        languageCode: language?.code ?? '',
        languageName: language?.name ?? '',
        exerciseMode: mode,
      ),
      modeRestrictionVisible: isChineseSentencePracticeLanguage(
        language?.code ?? '',
      ),
    );
  }

  void setExerciseMode(SentencePracticeExerciseMode mode) {
    final safe = _safeMode(state.config.languageCode, mode);
    state = state.copyWith(
      config: state.config.copyWith(exerciseMode: safe),
      modeRestrictionVisible: isChineseSentencePracticeLanguage(
        state.config.languageCode,
      ),
      clearError: true,
    );
  }

  void selectExerciseMode(SentencePracticeExerciseMode mode) {
    setExerciseMode(mode);
  }

  void setTopic(String value) {
    state = state.copyWith(
      config: state.config.copyWith(topic: _truncateTopic(value)),
      clearError: true,
    );
  }

  void selectTopicSuggestion(String value) {
    setTopic(value);
  }

  void setDifficulty(SentencePracticeDifficulty difficulty) {
    state = state.copyWith(
      config: state.config.copyWith(difficulty: difficulty),
      clearError: true,
    );
  }

  void selectDifficulty(SentencePracticeDifficulty difficulty) {
    setDifficulty(difficulty);
  }

  void setQuestionCount(int count) {
    if (count < sentencePracticeMinQuestionCount ||
        count > sentencePracticeMaxQuestionCount) {
      return;
    }
    state = state.copyWith(
      config: state.config.copyWith(questionCount: count),
      clearError: true,
    );
  }

  void selectQuestionCount(int count) {
    setQuestionCount(count);
  }

  /// Hides the non-blocking notice immediately while persisting acknowledgement.
  Future<void> acknowledgePrivacyNotice() async {
    if (!state.privacyNoticeVisible) {
      return;
    }
    state = state.copyWith(privacyNoticeVisible: false, clearError: true);
    try {
      await persistence.acknowledgePrivacyNotice();
    } on Object {
      if (mounted) {
        state = state.copyWith(errorMessage: '无法保存隐私提示确认状态');
      }
    }
  }

  /// Starts generation once and returns the persisted session ID.
  Future<String?> start() async {
    if (_starting) {
      return null;
    }
    if (!state.hasInstalledLanguages) {
      state = state.copyWith(errorMessage: '请先添加并选择一种学习语言');
      return null;
    }

    final config = state.config.copyWith(topic: state.config.topic.trim());
    final cancelToken = CancelToken();
    _starting = true;
    _activeCancelToken = cancelToken;
    state = state.copyWith(starting: true, clearError: true);
    try {
      final snapshot = await startSession(
        config: config,
        cancelToken: cancelToken,
      );
      if (cancelToken.isCancelled) {
        _setStartError('已取消生成');
        return null;
      }
      if (mounted) {
        state = state.copyWith(
          starting: false,
          config: config,
          lastSessionId: snapshot.session.id,
          clearError: true,
        );
      }
      return snapshot.session.id;
    } on SentencePracticeValidationException catch (error) {
      _setStartError(cancelToken.isCancelled ? '已取消生成' : error.message);
    } on SentencePracticeGenerationException catch (error) {
      _setStartError(cancelToken.isCancelled ? '已取消生成' : error.message);
    } on SentencePracticeStateException catch (error) {
      _setStartError(cancelToken.isCancelled ? '已取消生成' : error.message);
    } on Object {
      _setStartError(cancelToken.isCancelled ? '已取消生成' : '生成失败，请稍后重试');
    } finally {
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
      _starting = false;
    }
    return null;
  }

  /// Cancels the one active start request without allowing success navigation.
  void cancelStart() {
    final cancelToken = _activeCancelToken;
    if (!_starting || cancelToken == null || cancelToken.isCancelled) {
      return;
    }
    cancelToken.cancel('user');
  }

  @override
  void dispose() {
    final cancelToken = _activeCancelToken;
    if (cancelToken != null && !cancelToken.isCancelled) {
      cancelToken.cancel('disposed');
    }
    super.dispose();
  }

  void _setStartError(String message) {
    if (mounted) {
      state = state.copyWith(starting: false, errorMessage: message);
    }
  }

  void _selectInstalledLanguage(
    LearningLanguage language, {
    required bool clearError,
  }) {
    final mode = _safeMode(language.code, state.config.exerciseMode);
    state = state.copyWith(
      config: state.config.copyWith(
        languageCode: language.code,
        languageName: language.name,
        exerciseMode: mode,
      ),
      modeRestrictionVisible: isChineseSentencePracticeLanguage(language.code),
      clearError: clearError,
    );
  }
}

bool isChineseSentencePracticeLanguage(String languageCode) {
  final normalized = languageCode.trim().toLowerCase().replaceAll('_', '-');
  return normalized == 'zh' || normalized.startsWith('zh-');
}

SentencePracticeConfigState _initialState({
  required List<LearningLanguage> languages,
  required String? planLanguageCode,
}) {
  final installed = _normalizeLanguages(languages);
  final language =
      _fallbackLanguage(installed, planLanguageCode: planLanguageCode) ??
      const LearningLanguage(code: '', name: '');
  final defaultLanguageCode = language.code;
  return SentencePracticeConfigState(
    languages: installed,
    config: SentencePracticeConfig(
      languageCode: language.code,
      languageName: language.name,
      exerciseMode: SentencePracticeExerciseMode.sentence,
      topic: '',
      difficulty: SentencePracticeDifficulty.a1,
      questionCount: 5,
    ),
    defaultLanguageCode: defaultLanguageCode,
    loading: true,
    starting: false,
    privacyNoticeVisible: false,
    modeRestrictionVisible: isChineseSentencePracticeLanguage(language.code),
  );
}

LearningLanguage? _fallbackLanguage(
  List<LearningLanguage> languages, {
  required String? planLanguageCode,
}) {
  final planCode = _normalizeOptionalLanguageCode(planLanguageCode);
  if (planCode != null) {
    final planLanguage = _findLanguage(languages, planCode);
    if (planLanguage != null) {
      return planLanguage;
    }
  }
  return _findLanguage(languages, 'en') ??
      (languages.isEmpty ? null : languages.first);
}

List<LearningLanguage> _normalizeLanguages(List<LearningLanguage> languages) {
  final seen = <String>{};
  final result = <LearningLanguage>[];
  for (final language in languages) {
    final code = normalizeLanguageCode(language.code);
    if (code.isEmpty || !seen.add(code)) {
      continue;
    }
    result.add(
      LearningLanguage(
        code: code,
        name: language.name.trim(),
        nativeName: language.nativeName,
      ),
    );
  }
  return List<LearningLanguage>.unmodifiable(result);
}

LearningLanguage? _findLanguage(List<LearningLanguage> languages, String code) {
  final normalized = normalizeLanguageCode(code);
  for (final language in languages) {
    if (normalizeLanguageCode(language.code) == normalized) {
      return language;
    }
  }
  return null;
}

String? _normalizeOptionalLanguageCode(String? value) {
  final normalized = normalizeLanguageCode(value ?? '');
  return normalized.isEmpty ? null : normalized;
}

SentencePracticeExerciseMode _safeMode(
  String languageCode,
  SentencePracticeExerciseMode mode,
) {
  if (isChineseSentencePracticeLanguage(languageCode) &&
      mode != SentencePracticeExerciseMode.sentence) {
    return SentencePracticeExerciseMode.sentence;
  }
  return mode;
}

String _truncateTopic(String value) {
  final runes = value.runes;
  if (runes.length <= sentencePracticeMaxTopicRunes) {
    return value;
  }
  return String.fromCharCodes(runes.take(sentencePracticeMaxTopicRunes));
}
