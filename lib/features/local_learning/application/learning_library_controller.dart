import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostics/performance_tracker.dart';

import '../data/learning_library_repository.dart';

import '../data/learning_transfer_service.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';

/// Editable filter values for the one current learning plan.
///
/// The plan ID is deliberately not editable: saving always targets the current
/// plan and the repository preserves that row's identity and history.
class LearningPlanEditorState {
  LearningPlanEditorState({
    this.planId,
    this.languageCode = '',
    this.materialIds = const [],
    this.dailyNewCount = 10,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.busy = false,
    this.languageError,
    this.materialError,
    this.saveError,
    this.savedPlan,
  }) : createdAt =
           createdAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
       updatedAt =
           updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  final String? planId;
  final String languageCode;
  final List<String> materialIds;

  final int dailyNewCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool busy;
  final String? languageError;
  final String? materialError;
  final String? saveError;
  final LearningPlan? savedPlan;

  /// Stable family key for the scope preview. A new value is created only when
  /// the editable state changes, avoiding a provider restart on every rebuild.
  late final LearningPlan draftPlan = LearningPlan(
    id: planId ?? 'plan.preview',
    languageCode: languageCode,
    materialIds: materialIds,
    dailyNewCount: dailyNewCount,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );

  LearningPlanEditorState copyWith({
    String? planId,
    String? languageCode,
    List<String>? materialIds,
    int? dailyNewCount,
    bool? busy,
    String? languageError,
    String? materialError,
    String? saveError,
    bool clearErrors = false,
    LearningPlan? savedPlan,
    bool clearSavedPlan = false,
  }) {
    return LearningPlanEditorState(
      planId: planId ?? this.planId,
      languageCode: languageCode ?? this.languageCode,
      materialIds: materialIds ?? this.materialIds,
      dailyNewCount: dailyNewCount ?? this.dailyNewCount,
      createdAt: createdAt,
      updatedAt: updatedAt,
      busy: busy ?? this.busy,
      languageError: clearErrors ? null : (languageError ?? this.languageError),
      materialError: clearErrors ? null : (materialError ?? this.materialError),
      saveError: clearErrors ? null : (saveError ?? this.saveError),
      savedPlan: clearSavedPlan ? null : (savedPlan ?? this.savedPlan),
    );
  }
}

/// Coordinates edits to the single plan without introducing a second ID.
class LearningPlanEditorController
    extends StateNotifier<LearningPlanEditorState> {
  LearningPlanEditorController({
    required this._library,
    this.onPlanSaved,
    LearningPlan? initialPlan,
  }) : super(
         LearningPlanEditorState(
           planId: initialPlan?.id,
           languageCode: initialPlan?.languageCode ?? '',
           materialIds: initialPlan?.materialIds ?? const [],
           dailyNewCount: initialPlan?.dailyNewCount ?? 10,
           createdAt: initialPlan?.createdAt,
           updatedAt: initialPlan?.updatedAt,
         ),
       );

  final LearningLibraryRepository _library;

  /// Explicit preparation hook run once after [save] commits the plan.
  final FutureOr<void> Function(LearningPlan plan)? onPlanSaved;

  void selectLanguage(String languageCode) {
    final normalized = languageCode.trim();
    if (normalized == state.languageCode) {
      return;
    }
    // Materials belong to one language, so switching languages must start a
    // fresh selection instead of carrying foreign material IDs over.
    state = state.copyWith(
      languageCode: normalized,
      materialIds: const [],
      clearErrors: true,
      clearSavedPlan: true,
    );
  }

  /// Adds or removes one material ID, keeping the selection order stable.
  void toggleMaterial(String id) {
    final normalized = id.trim();
    if (normalized.isEmpty) {
      return;
    }
    final next = [...state.materialIds];
    if (next.contains(normalized)) {
      next.remove(normalized);
    } else {
      next.add(normalized);
    }
    state = state.copyWith(
      materialIds: next,
      clearErrors: true,
      clearSavedPlan: true,
    );
  }

  /// Replaces the whole selection, dropping duplicates and empty IDs.
  void selectMaterials(Iterable<String> ids) {
    final next = <String>[];
    for (final id in ids) {
      final normalized = id.trim();
      if (normalized.isNotEmpty && !next.contains(normalized)) {
        next.add(normalized);
      }
    }
    state = state.copyWith(
      materialIds: next,
      clearErrors: true,
      clearSavedPlan: true,
    );
  }

  void clearMaterials() {
    if (state.materialIds.isEmpty) {
      return;
    }
    state = state.copyWith(
      materialIds: const [],
      clearErrors: true,
      clearSavedPlan: true,
    );
  }

  Future<LearningPlan?> save({required int dailyNewCount}) async {
    if (state.busy) {
      return null;
    }
    final language = state.languageCode.trim();
    final languageError = language.isEmpty ? '请选择语言' : null;
    final materialError = state.materialIds.isEmpty ? '至少选择一份资源素材' : null;
    if (languageError != null || materialError != null) {
      state = state.copyWith(
        languageError: languageError,
        materialError: materialError,
        saveError: null,
      );
      return null;
    }
    if (dailyNewCount < 1 || dailyNewCount > 100) {
      state = state.copyWith(saveError: '每日新词数必须在 1–100 之间');
      return null;
    }

    state = state.copyWith(busy: true, clearErrors: true, clearSavedPlan: true);
    try {
      // The selector only offers materials of the chosen language, but the
      // editor still owns the final guard so stale selections cannot save.
      final materials = await _library.listResourceMaterials();
      final byId = {for (final material in materials) material.id: material};
      final normalizedLanguage = normalizeLanguageCode(language);
      final foreign = state.materialIds
          .where(
            (id) =>
                !byId.containsKey(id) ||
                normalizeLanguageCode(byId[id]!.languageCode) !=
                    normalizedLanguage,
          )
          .toList(growable: false);
      if (foreign.isNotEmpty) {
        state = state.copyWith(busy: false, materialError: '所选资源素材不属于当前语言');
        return null;
      }
      final saved = await _library.savePlan(
        languageCode: language,
        materialIds: state.materialIds,
        dailyNewCount: dailyNewCount,
      );
      state = state.copyWith(
        planId: saved.id,
        languageCode: saved.languageCode,
        materialIds: saved.materialIds,
        dailyNewCount: saved.dailyNewCount,
        busy: false,
        savedPlan: saved,
      );
      // Prepare the current day only after the plan write has committed.
      await onPlanSaved?.call(saved);
      return saved;
    } on Object {
      state = state.copyWith(busy: false, saveError: '保存学习计划失败，请稍后重试。');
      return null;
    }
  }
}

/// Progress of a local content import.
enum ContentImportPhase {
  idle,
  loading,
  ready,
  awaitingConflicts,
  importing,
  success,
  error,
}

/// Immutable state for picking, previewing, and committing content.
class ContentImportState {
  ContentImportState({
    this.phase = ContentImportPhase.idle,
    this.preview,
    this.picked,
    Map<String, PackConflictChoice> decisions = const {},
    List<LearningValidationError> errors = const [],
    this.error,
    this.errorMessage,
    this.importResult,
  }) : decisions = Map.unmodifiable(decisions),
       errors = List.unmodifiable(errors);

  final ContentImportPhase phase;
  final ContentImportPreview? preview;

  /// The picked raw file; SQLite picks bypass the inline library limits.
  final PickedLearningContent? picked;
  final Map<String, PackConflictChoice> decisions;
  final List<LearningValidationError> errors;
  final Object? error;
  final String? errorMessage;
  final ContentImportResult? importResult;

  bool get idle => phase == ContentImportPhase.idle;
  bool get loading =>
      phase == ContentImportPhase.loading ||
      phase == ContentImportPhase.importing;
  bool get success => phase == ContentImportPhase.success;
  bool get hasError => phase == ContentImportPhase.error || error != null;
  bool get busy => loading;

  List<PackImportConflict> get conflicts => preview?.conflicts ?? const [];
  bool get needsConflictDecisions =>
      conflicts.any((conflict) => !decisions.containsKey(conflict.pack.id));
  bool get canImport => preview != null && !needsConflictDecisions;

  ContentImportState copyWith({
    ContentImportPhase? phase,
    ContentImportPreview? preview,
    bool clearPreview = false,
    PickedLearningContent? picked,
    bool clearPicked = false,
    Map<String, PackConflictChoice>? decisions,
    List<LearningValidationError>? errors,
    Object? error = _unset,
    String? errorMessage,
    ContentImportResult? importResult,
    bool clearImportResult = false,
  }) {
    return ContentImportState(
      phase: phase ?? this.phase,
      preview: clearPreview ? null : (preview ?? this.preview),
      picked: clearPicked ? null : (picked ?? this.picked),
      decisions: decisions ?? this.decisions,
      errors: errors ?? this.errors,
      error: identical(error, _unset) ? this.error : error,
      errorMessage: errorMessage,
      importResult: clearImportResult
          ? null
          : (importResult ?? this.importResult),
    );
  }

  static const Object _unset = Object();
}

/// Coordinates content selection, validation preview, and transactional import.
class ContentImportController extends StateNotifier<ContentImportState> {
  ContentImportController({
    required this._library,
    required this._transfer,
    required this._clock,
    this._onTrace,
  }) : super(ContentImportState());

  final LearningLibraryRepository _library;
  final LearningTransferService _transfer;
  final LearningClock _clock;
  final PerformanceTraceStarter? _onTrace;
  bool _busy = false;

  /// Picks one file and validates it completely before exposing a preview.
  ///
  /// When [language] is provided, every pack in the file is assigned that
  /// catalog language before validation, conflict detection, and preview.
  Future<void> pickAndPreview({LearningLanguage? language}) async {
    if (_busy) {
      return;
    }
    _busy = true;
    state = state.copyWith(
      phase: ContentImportPhase.loading,
      clearPreview: true,
      decisions: const {},
      errors: const [],
      error: null,
      errorMessage: null,
      clearImportResult: true,
    );
    try {
      final picked = await _transfer.pickContent();
      if (picked == null) {
        state = ContentImportState();
        return;
      }
      final selectedFile = language == null
          ? picked.file
          : _withLanguage(picked.file, language);
      final preview = await _library.previewContentImport(
        selectedFile,
        enforceLibraryLimits: !picked.fromSqlite,
      );
      state = ContentImportState(
        phase: preview.conflicts.isEmpty
            ? ContentImportPhase.ready
            : ContentImportPhase.awaitingConflicts,
        preview: preview,
        picked: picked,
      );
    } on LearningFormatException catch (error) {
      _fail(error, errors: error.errors);
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Records the user's choice for one conflicting pack ID.
  void chooseConflict(String packId, PackConflictChoice choice) {
    final preview = state.preview;
    final conflict = preview?.conflictFor(packId);
    if (conflict == null) {
      return;
    }
    if (!conflict.allowedChoices.contains(choice)) {
      _fail(
        ArgumentError.value(choice, 'choice', 'Choice is not allowed here.'),
      );
      return;
    }
    final decisions = Map<String, PackConflictChoice>.of(state.decisions)
      ..[packId] = choice;
    state = state.copyWith(
      phase: ContentImportPhase.awaitingConflicts,
      decisions: decisions,
      errors: const [],
      error: null,
      errorMessage: null,
    );
  }

  void setConflictChoice(String packId, PackConflictChoice choice) {
    chooseConflict(packId, choice);
  }

  /// Applies the preview only after every conflict has an explicit decision.
  Future<void> confirmImport() async {
    if (_busy) {
      return;
    }
    final preview = state.preview;
    if (preview == null) {
      _fail(StateError('Choose and validate a content file first.'));
      return;
    }
    final unresolved = preview.conflicts.where(
      (conflict) => !state.decisions.containsKey(conflict.pack.id),
    );
    if (unresolved.isNotEmpty) {
      _fail(StateError('Resolve every import conflict before continuing.'));
      return;
    }
    for (final conflict in preview.conflicts) {
      final choice = state.decisions[conflict.pack.id]!;
      if (!conflict.allowedChoices.contains(choice)) {
        _fail(
          StateError('The selected import conflict choice is not allowed.'),
        );
        return;
      }
    }

    _busy = true;
    final trace = _onTrace?.call('contentImport', const {});
    state = state.copyWith(
      phase: ContentImportPhase.importing,
      errors: const [],
      error: null,
      errorMessage: null,
    );
    try {
      final importResult = await _library.applyContentImport(
        ContentImportPlan.fromPreview(preview, choices: state.decisions),
        enforceLibraryLimits: !(state.picked?.fromSqlite ?? false),
      );
      state = state.copyWith(
        phase: ContentImportPhase.success,
        importResult: importResult,
        errors: const [],
        error: null,
        errorMessage: null,
      );
      trace?.finish(
        context: {'wordCountBucket': bucketQuantity(preview.wordCount)},
      );
    } on LearningFormatException catch (error) {
      trace?.cancel();
      _fail(error, errors: error.errors);
    } on Object catch (error) {
      trace?.cancel();
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  Future<void> commitImport() => confirmImport();

  /// Exports the selected local packs as content-only JSON.
  Future<void> exportPacks(Iterable<String> packIds) async {
    if (_busy) {
      return;
    }
    final ids = packIds.toSet();
    if (ids.isEmpty) {
      _fail(StateError('Select at least one pack to export.'));
      return;
    }

    _busy = true;
    state = state.copyWith(
      phase: ContentImportPhase.loading,
      errors: const [],
      error: null,
      errorMessage: null,
    );
    try {
      final packs = <LearningPack>[];
      for (final id in ids) {
        final pack = await _library.loadPack(id);
        if (pack != null) {
          packs.add(pack);
        }
      }
      if (packs.isEmpty) {
        throw StateError('The selected packs no longer exist.');
      }
      await _transfer.shareContent(packs: packs, now: _clock.nowUtc());
      state = state.copyWith(
        phase: ContentImportPhase.success,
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

  /// Exports packs without replacing an active import preview or its errors.
  Future<void> exportPacksForSafety(Iterable<String> packIds) async {
    final ids = packIds.toSet();
    if (ids.isEmpty) {
      throw StateError('Select at least one pack to export.');
    }
    final packs = <LearningPack>[];
    for (final id in ids) {
      final pack = await _library.loadPack(id);
      if (pack != null) {
        packs.add(pack);
      }
    }
    if (packs.isEmpty) {
      throw StateError('The selected packs no longer exist.');
    }
    await _transfer.shareContent(packs: packs, now: _clock.nowUtc());
  }

  Future<void> exportAll() async {
    final summaries = await _library.listPacks();
    await exportPacks(summaries.map((pack) => pack.id));
  }

  void reset() {
    if (_busy) {
      return;
    }
    state = ContentImportState();
  }

  LearningContentFile _withLanguage(
    LearningContentFile file,
    LearningLanguage language,
  ) {
    return LearningContentFile(
      exportedAt: file.exportedAt,
      schemaVersion: file.schemaVersion,
      packs: [
        for (final pack in file.packs)
          LearningPack(
            id: pack.id,
            version: pack.version,
            title: pack.title,
            description: pack.description,
            language: language,
            words: pack.words,
            contentHash: pack.contentHash,
            source: pack.source,
          ),
      ],
    );
  }

  void _fail(Object error, {List<LearningValidationError>? errors}) {
    final validationErrors =
        errors ??
        (error is LearningFormatException
            ? error.errors
            : [LearningValidationError(path: r'$', message: error.toString())]);
    state = state.copyWith(
      phase: ContentImportPhase.error,
      errors: validationErrors,
      error: error,
      errorMessage: validationErrors
          .map((entry) => entry.toString())
          .join('\n'),
    );
  }
}
