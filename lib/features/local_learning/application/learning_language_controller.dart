import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/learning_language_repository.dart';
import '../domain/learning_language_errors.dart';
import 'local_learning_providers.dart';

/// Error/busy state for the language management screen.
class LearningLanguageManagementState {
  const LearningLanguageManagementState({
    this.busy = false,
    this.error,
    this.lastErrorKind,
  });

  final bool busy;
  final String? error;

  /// The failure kind of the last rejected mutation, so the screen can branch
  /// (e.g. offer a force-confirm dialog after wordsExist).
  final LearningLanguageErrorKind? lastErrorKind;

  LearningLanguageManagementState copyWith({
    bool? busy,
    String? error,
    LearningLanguageErrorKind? lastErrorKind,
  }) {
    return LearningLanguageManagementState(
      busy: busy ?? this.busy,
      error: error ?? this.error,
      lastErrorKind: lastErrorKind ?? this.lastErrorKind,
    );
  }
}

/// User-facing copy for the catalog failure kinds.
String learningLanguageErrorCopy(LearningLanguageException error) {
  switch (error.kind) {
    case LearningLanguageErrorKind.duplicate:
      return '该语言已存在';
    case LearningLanguageErrorKind.planInUse:
      return '当前学习计划正在使用该语言。继续删除会清空当前计划的素材选择，计划本身会保留。';
    case LearningLanguageErrorKind.wordsExist:
      return '该语言下有 ${error.wordCount} 个单词。'
          '删除将同时移除这些单词及其学习记录。';
    case LearningLanguageErrorKind.builtinContent:
      return '该语言包含不可删除的内置示例资料，无法删除该语言。';
  }
}

/// Thin coordinator: runs catalog mutations, refreshes every consumer, and
/// surfaces the first failure as user-facing copy.
class LearningLanguageController
    extends StateNotifier<LearningLanguageManagementState> {
  LearningLanguageController(this._catalog)
    : super(const LearningLanguageManagementState());

  final LearningLanguageRepository _catalog;

  Future<bool> addLanguage({required String code, required String name}) {
    return _run(() => _catalog.addLanguage(code: code, name: name));
  }

  Future<bool> renameLanguage({required String code, required String name}) {
    return _run(() => _catalog.renameLanguage(code: code, name: name));
  }

  Future<bool> deleteLanguage(String code, {bool force = false}) {
    return _run(() => _catalog.deleteLanguage(code, force: force));
  }

  Future<bool> _run(Future<void> Function() action) async {
    if (state.busy) return false;
    state = const LearningLanguageManagementState(busy: true);
    try {
      await action();
      state = const LearningLanguageManagementState();
      return true;
    } on LearningLanguageException catch (error) {
      state = LearningLanguageManagementState(
        error: learningLanguageErrorCopy(error),
        lastErrorKind: error.kind,
      );
      return false;
    } catch (_) {
      state = const LearningLanguageManagementState(error: '语言操作失败，请稍后重试。');
      return false;
    }
  }
}

/// Management controller for the current guest-space database.
final learningLanguageControllerProvider =
    StateNotifierProvider.autoDispose<
      LearningLanguageController,
      LearningLanguageManagementState
    >((ref) {
      return LearningLanguageController(
        ref.watch(learningLanguageRepositoryProvider),
      );
    });
