import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/learning_backup_service.dart';
import '../domain/backup_codec.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/merge_planner.dart';

/// Progress of a complete learning backup operation.
enum BackupRestorePhase {
  idle,
  loading,
  awaitingMode,
  restoring,
  success,
  error,
}

/// Immutable state for backup export and restore.
class BackupRestoreState {
  BackupRestoreState({
    this.phase = BackupRestorePhase.idle,
    this.backup,
    this.mode,
    List<LearningValidationError> errors = const [],
    this.error,
    this.errorMessage,
    this.notice,
  }) : errors = List.unmodifiable(errors);

  final BackupRestorePhase phase;
  final LearningBackup? backup;
  final RestoreMode? mode;
  final List<LearningValidationError> errors;
  final Object? error;
  final String? errorMessage;
  final String? notice;

  bool get idle => phase == BackupRestorePhase.idle;
  bool get loading =>
      phase == BackupRestorePhase.loading ||
      phase == BackupRestorePhase.restoring;
  bool get success => phase == BackupRestorePhase.success;
  bool get hasError => phase == BackupRestorePhase.error || error != null;
  bool get busy => loading;
  bool get readyToRestore => backup != null && mode != null;

  LearningBackup? get preview => backup;

  BackupRestoreState copyWith({
    BackupRestorePhase? phase,
    LearningBackup? backup,
    bool clearBackup = false,
    RestoreMode? mode,
    bool clearMode = false,
    List<LearningValidationError>? errors,
    Object? error = _unset,
    String? errorMessage,
    String? notice,
    bool clearNotice = false,
  }) {
    return BackupRestoreState(
      phase: phase ?? this.phase,
      backup: clearBackup ? null : (backup ?? this.backup),
      mode: clearMode ? null : (mode ?? this.mode),
      errors: errors ?? this.errors,
      error: identical(error, _unset) ? this.error : error,
      errorMessage: errorMessage,
      notice: clearNotice ? null : (notice ?? this.notice),
    );
  }

  static const Object _unset = Object();
}

/// Coordinates backup validation, mode selection, and restore.
class BackupRestoreController extends StateNotifier<BackupRestoreState> {
  BackupRestoreController({
    required this._backupService,
    required this._clock,
    this._onLibraryChanged,
  }) : super(BackupRestoreState());

  final LearningBackupService _backupService;
  final LearningClock _clock;
  final FutureOr<void> Function()? _onLibraryChanged;
  bool _busy = false;

  /// Picks and validates a backup without changing local data.
  Future<void> pickBackup() async {
    if (_busy) {
      return;
    }
    _busy = true;
    state = state.copyWith(
      phase: BackupRestorePhase.loading,
      clearBackup: true,
      clearMode: true,
      errors: const [],
      error: null,
      errorMessage: null,
      clearNotice: true,
    );
    try {
      final backup = await _backupService.pickBackup();
      if (backup == null) {
        state = BackupRestoreState();
        return;
      }
      state = BackupRestoreState(
        phase: BackupRestorePhase.awaitingMode,
        backup: backup,
      );
    } on LearningFormatException catch (error) {
      _fail(error, errors: error.errors);
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Selects one of the four restore strategies.
  void selectMode(RestoreMode mode) {
    if (_busy) {
      return;
    }
    state = state.copyWith(
      phase: BackupRestorePhase.awaitingMode,
      mode: mode,
      errors: const [],
      error: null,
      errorMessage: null,
      clearNotice: true,
    );
  }

  void setMode(RestoreMode mode) => selectMode(mode);

  /// Applies the selected backup and waits for the transaction to commit.
  Future<void> confirmRestore() async {
    if (_busy) {
      return;
    }
    final backup = state.backup;
    final mode = state.mode;
    if (backup == null) {
      _fail(StateError('Choose and validate a backup file first.'));
      return;
    }
    if (mode == null) {
      state = state.copyWith(
        phase: BackupRestorePhase.awaitingMode,
        error: StateError('Choose a restore mode first.'),
        errorMessage: 'Choose a restore mode first.',
        errors: const [],
      );
      return;
    }

    _busy = true;
    state = state.copyWith(
      phase: BackupRestorePhase.restoring,
      errors: const [],
      error: null,
      errorMessage: null,
    );
    try {
      final notices = await _backupService.restore(backup: backup, mode: mode);
      state = state.copyWith(
        phase: BackupRestorePhase.success,
        errors: const [],
        error: null,
        errorMessage: null,
        notice: notices.isEmpty ? null : notices.join('\n'),
      );
      await _onLibraryChanged?.call();
    } on LearningFormatException catch (error) {
      _fail(error, errors: error.errors);
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  Future<void> restore() => confirmRestore();

  /// Exports every local learning table as one shareable backup.
  Future<void> exportBackup() async {
    if (_busy) {
      return;
    }
    _busy = true;
    state = state.copyWith(
      phase: BackupRestorePhase.loading,
      errors: const [],
      error: null,
      errorMessage: null,
      clearNotice: true,
    );
    try {
      await _backupService.exportBackup(now: _clock.nowUtc());
      state = state.copyWith(
        phase: BackupRestorePhase.success,
        errors: const [],
        error: null,
        errorMessage: null,
      );
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  void reset() {
    if (_busy) {
      return;
    }
    state = BackupRestoreState();
  }

  void _fail(Object error, {List<LearningValidationError>? errors}) {
    final validationErrors =
        errors ??
        (error is LearningFormatException
            ? error.errors
            : [LearningValidationError(path: r'$', message: error.toString())]);
    state = state.copyWith(
      phase: BackupRestorePhase.error,
      errors: validationErrors,
      error: error,
      errorMessage: validationErrors
          .map((entry) => entry.toString())
          .join('\n'),
      clearNotice: true,
    );
  }
}
