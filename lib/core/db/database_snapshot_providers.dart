import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../diagnostics/diagnostics_providers.dart';
import '../diagnostics/performance_tracker.dart';
import '../io/device_file_gateway.dart';
import '../io/snapshot_file_gateway.dart';
import '../io/transfer_file_limits.dart';
import 'database_snapshot_service.dart';

import 'app_database_provider.dart';

/// File metadata shown in the preview step before a snapshot is restored.
class DatabaseSnapshotPreview {
  const DatabaseSnapshotPreview({
    required this.fileName,
    required this.byteLength,
    required this.schemaVersion,
    required this.availableSections,
    this.encryptedApiKeyEnvelopeJson,
    this.excludedCloneVoiceCount = 0,
  });

  final String fileName;
  final int byteLength;
  final int schemaVersion;
  final Set<SnapshotSection> availableSections;
  final String? encryptedApiKeyEnvelopeJson;
  final int excludedCloneVoiceCount;

  bool get hasEncryptedApiKeys => encryptedApiKeyEnvelopeJson != null;
  bool get isCompleteConfiguration =>
      isCompleteConfigurationScope(availableSections);
}

/// Snapshot transfer state for the import/export screens.
class DatabaseSnapshotState {
  const DatabaseSnapshotState({
    this.pendingFile,
    this.preview,
    this.busy = false,
    this.errorMessage,
    this.successMessage,
  });

  final PickedDeviceFile? pendingFile;
  final DatabaseSnapshotPreview? preview;
  final bool busy;
  final String? errorMessage;
  final String? successMessage;

  DatabaseSnapshotState copyWith({
    PickedDeviceFile? pendingFile,
    DatabaseSnapshotPreview? preview,
    bool? busy,
    String? errorMessage,
    String? successMessage,
    bool clearPending = false,
    bool clearPreview = false,
    bool clearError = false,
    bool clearSuccess = false,
  }) {
    return DatabaseSnapshotState(
      pendingFile: clearPending ? null : (pendingFile ?? this.pendingFile),
      preview: clearPreview ? null : (preview ?? this.preview),
      busy: busy ?? this.busy,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      successMessage: clearSuccess
          ? null
          : (successMessage ?? this.successMessage),
    );
  }
}

final snapshotFileGatewayProvider = Provider<SnapshotFileGateway>((ref) {
  return PluginSnapshotFileGateway();
});

final databaseSnapshotServiceProvider = Provider<DatabaseSnapshotService>((
  ref,
) {
  return DatabaseSnapshotService(
    database: ref.watch(appDatabaseProvider),
    gateway: ref.watch(snapshotFileGatewayProvider),
  );
});

/// Exports snapshots and swaps the live database file for imported ones.
///
/// After a successful full-snapshot import the database provider is
/// invalidated so every repository and controller reopens the restored file
/// without an app restart.
class DatabaseSnapshotController extends StateNotifier<DatabaseSnapshotState> {
  DatabaseSnapshotController(this._ref, {this._onTrace})
    : super(const DatabaseSnapshotState());

  final Ref _ref;
  final PerformanceTraceStarter? _onTrace;

  String _safeError(Object error, String fallback) =>
      error is SnapshotFormatException
      ? error.message
      : error is TransferFileTooLargeException
      ? error.toString()
      : fallback;

  /// Validates a picked file and stages it for an explicit user confirmation.
  Future<bool> previewSnapshot(PickedDeviceFile file) async {
    if (state.busy) return false;
    state = state.copyWith(busy: true, clearError: true, clearSuccess: true);
    try {
      final preview = await _ref
          .read(databaseSnapshotServiceProvider)
          .inspectSnapshot(
            file.bytes,
            currentSchemaVersion: _ref.read(appDatabaseProvider).schemaVersion,
          );
      state = state.copyWith(
        busy: false,
        pendingFile: file,
        preview: DatabaseSnapshotPreview(
          fileName: file.fileName,
          byteLength: file.bytes.length,
          schemaVersion: preview.schemaVersion,
          availableSections: preview.availableSections,
          encryptedApiKeyEnvelopeJson: preview.encryptedApiKeyEnvelopeJson,
          excludedCloneVoiceCount: preview.excludedCloneVoiceCount,
        ),
      );
      return true;
    } on Object catch (error) {
      state = state.copyWith(
        busy: false,
        errorMessage: _safeError(error, '快照预检失败，请重试。'),
        clearPending: true,
        clearPreview: true,
      );
      return false;
    }
  }

  Future<bool> exportSnapshot({
    Set<SnapshotSection>? sections,
    String? encryptedApiKeyEnvelopeJson,
    Future<String?> Function()? prepareEncryptedApiKeys,
  }) async {
    if (state.busy) {
      return false;
    }
    final trace = _onTrace?.call('configExport', const {
      'refreshReason': 'snapshotExport',
    });
    state = state.copyWith(busy: true, clearError: true, clearSuccess: true);
    try {
      final service = _ref.read(databaseSnapshotServiceProvider);
      final excludedCloneVoices = await service.countCloneVoicesForExport();
      final envelope =
          encryptedApiKeyEnvelopeJson ?? await prepareEncryptedApiKeys?.call();
      if (sections == null) {
        await service.exportSnapshot(encryptedApiKeyEnvelopeJson: envelope);
      } else {
        await service.exportPartialSnapshot(
          sections,
          encryptedApiKeyEnvelopeJson: envelope,
        );
      }
      state = state.copyWith(
        busy: false,
        successMessage: _exportSuccessMessage(excludedCloneVoices),
      );
      trace?.finish();
      return true;
    } on Object catch (error) {
      trace?.cancel();
      state = state.copyWith(
        busy: false,
        errorMessage: _safeError(error, '快照导出失败，请重试。'),
      );
      return false;
    }
  }

  Future<bool> importFullSnapshot(PickedDeviceFile file) async {
    return _restoreFullSnapshot(file, alreadyInspected: false);
  }

  Future<bool> restorePreviewedFullSnapshot() async {
    final file = state.pendingFile;
    if (file == null || state.preview == null) {
      state = state.copyWith(errorMessage: '请先选择并预览快照文件。', clearSuccess: true);
      return false;
    }
    return _restoreFullSnapshot(file, alreadyInspected: true);
  }

  Future<bool> _restoreFullSnapshot(
    PickedDeviceFile file, {
    required bool alreadyInspected,
  }) async {
    if (state.busy) {
      return false;
    }
    final trace = _onTrace?.call('configExport', const {
      'refreshReason': 'snapshotFullImport',
    });
    state = state.copyWith(busy: true, clearError: true, clearSuccess: true);
    try {
      final service = _ref.read(databaseSnapshotServiceProvider);
      final preservedCloneVoices = await service.countCloneVoicesForExport();
      if (!alreadyInspected) {
        await service.inspectSnapshot(
          file.bytes,
          currentSchemaVersion: _ref.read(appDatabaseProvider).schemaVersion,
        );
      }
      final preparedBytes = await service.prepareFullSnapshotForImport(
        file.bytes,
      );
      file = PickedDeviceFile(fileName: file.fileName, bytes: preparedBytes);
      // Close before the file swap; drift close is idempotent, so the
      // provider dispose below is safe.
      await _ref.read(appDatabaseProvider).close();
      final sanitizedBytes = await service.withoutTransferApiKeys(file.bytes);
      await service.replaceDatabaseFile(sanitizedBytes);
      _ref.invalidate(appDatabaseProvider);
      state = state.copyWith(
        busy: false,
        successMessage: _importSuccessMessage(
          preservedCloneVoices,
          partial: false,
        ),
        clearPending: true,
        clearPreview: true,
      );
      trace?.finish();
      return true;
    } on Object catch (error) {
      // Reopen whatever file is on disk now (the swap restores the previous
      // database on failure).
      _ref.invalidate(appDatabaseProvider);
      trace?.cancel();
      state = state.copyWith(
        busy: false,
        errorMessage: _safeError(error, '快照恢复失败，请重试。'),
      );
      return false;
    }
  }

  Future<bool> importPartialSnapshot(
    PickedDeviceFile file,
    Set<SnapshotSection> sections,
  ) async {
    return _restorePartialSnapshot(file, sections, alreadyInspected: false);
  }

  Future<bool> restorePreviewedPartialSnapshot(
    Set<SnapshotSection> sections,
  ) async {
    final file = state.pendingFile;
    final preview = state.preview;
    if (file == null || preview == null) {
      state = state.copyWith(errorMessage: '请先选择并预览快照文件。', clearSuccess: true);
      return false;
    }
    if (sections.isEmpty) {
      state = state.copyWith(errorMessage: '请至少选择一个快照类别。', clearSuccess: true);
      return false;
    }
    final unsupported = sections.difference(preview.availableSections);
    if (unsupported.isNotEmpty) {
      state = state.copyWith(errorMessage: '该快照不包含所选类别。', clearSuccess: true);
      return false;
    }
    return _restorePartialSnapshot(file, sections, alreadyInspected: true);
  }

  Future<bool> _restorePartialSnapshot(
    PickedDeviceFile file,
    Set<SnapshotSection> sections, {
    required bool alreadyInspected,
  }) async {
    if (state.busy) {
      return false;
    }
    final trace = _onTrace?.call('configExport', const {
      'refreshReason': 'snapshotPartialImport',
    });
    state = state.copyWith(busy: true, clearError: true, clearSuccess: true);
    try {
      final service = _ref.read(databaseSnapshotServiceProvider);
      final preservedCloneVoices = await service.countCloneVoicesForExport();
      if (!alreadyInspected) {
        await service.inspectSnapshot(
          file.bytes,
          currentSchemaVersion: _ref.read(appDatabaseProvider).schemaVersion,
        );
      }
      await service.importPartialSnapshot(file.bytes, sections);
      state = state.copyWith(
        busy: false,
        successMessage: _importSuccessMessage(
          preservedCloneVoices,
          partial: true,
        ),
        clearPending: true,
        clearPreview: true,
      );
      trace?.finish(
        context: {'fileSizeBucket': bucketBytes(file.bytes.length)},
      );
      return true;
    } on Object catch (error) {
      trace?.cancel();
      state = state.copyWith(
        busy: false,
        errorMessage: _safeError(error, '快照恢复失败，请重试。'),
      );
      return false;
    }
  }

  String _exportSuccessMessage(int excludedCloneVoices) {
    if (excludedCloneVoices == 0) {
      return '快照已生成并分享。';
    }
    return '快照已生成并分享。已排除 $excludedCloneVoices 个克隆音色，'
        '克隆音频不会包含在快照中。';
  }

  String _importSuccessMessage(
    int preservedCloneVoices, {
    required bool partial,
  }) {
    final restored = partial ? '部分快照已恢复' : '数据库快照已恢复';
    if (preservedCloneVoices == 0) {
      return '$restored。';
    }
    return '$restored，已保留 $preservedCloneVoices 个本机克隆音色及音频。';
  }

  void reset() {
    state = const DatabaseSnapshotState(pendingFile: null, preview: null);
  }
}

final databaseSnapshotControllerProvider =
    StateNotifierProvider<DatabaseSnapshotController, DatabaseSnapshotState>((
      ref,
    ) {
      return DatabaseSnapshotController(
        ref,
        onTrace: (name, context) => ref
            .read(performanceTrackerProvider)
            .startTrace(name, context: context),
      );
    });
