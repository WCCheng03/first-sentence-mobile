import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/fish_tts_client.dart';
import '../data/fish_tts_key_store.dart';
import '../data/fish_tts_settings_repository.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';
import 'audio_pipeline.dart';

const Object _unset = Object();

class FishTtsSettingsState {
  const FishTtsSettingsState({
    this.loading = true,
    this.busy = false,
    this.referenceId = '',
    this.model = FishTtsModel.s3Pro,
    this.keyConfigured = false,
    this.fishSessionCount = 0,
    this.previewing = false,
    this.previewSucceeded = false,
    this.errorMessage,
  });

  final bool loading;
  final bool busy;
  final String referenceId;
  final FishTtsModel model;
  final bool keyConfigured;
  final int fishSessionCount;
  final bool previewing;
  final bool previewSucceeded;
  final String? errorMessage;

  FishTtsSettingsState copyWith({
    bool? loading,
    bool? busy,
    String? referenceId,
    FishTtsModel? model,
    bool? keyConfigured,
    int? fishSessionCount,
    bool? previewing,
    bool? previewSucceeded,
    Object? errorMessage = _unset,
  }) {
    return FishTtsSettingsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      referenceId: referenceId ?? this.referenceId,
      model: model ?? this.model,
      keyConfigured: keyConfigured ?? this.keyConfigured,
      fishSessionCount: fishSessionCount ?? this.fishSessionCount,
      previewing: previewing ?? this.previewing,
      previewSucceeded: previewSucceeded ?? this.previewSucceeded,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
    );
  }
}

/// Loads and mutates the per-space Fish settings without retaining the key.
class FishTtsSettingsController extends StateNotifier<FishTtsSettingsState> {
  FishTtsSettingsController({
    required this._repository,
    required this._keyStore,
    required this._client,
    required this._audioOutput,
    required this._space,
    Directory Function()? temporaryDirectory,
    DateTime Function()? clock,
  }) : _temporaryDirectory = temporaryDirectory ?? (() => Directory.systemTemp),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       super(const FishTtsSettingsState());

  static const String previewSampleText = '你好，这是我的声音。';

  static const String _loadFailedMessage = '读取 Fish 设置失败，请稍后重试';
  static const String _invalidReferenceMessage =
      '请输入有效的 Fish Audio reference_id';
  static const String _saveFailedMessage = '保存 Fish 设置失败，请稍后重试';
  static const String _emptyKeyMessage = '请输入 Fish Audio API Key';
  static const String _keySaveFailedMessage = 'Fish Audio API Key 保存失败，请稍后重试';
  static const String _keyClearFailedMessage = 'Fish Audio API Key 清除失败，请稍后重试';
  static const String _previewNotConfiguredMessage =
      '请先保存 Fish Audio API Key 并填写有效 reference_id';
  static const String _previewFailedMessage = 'Fish Audio 试听失败，请稍后重试';

  final FishTtsSettingsRepository _repository;
  final FishTtsKeyStore _keyStore;
  final FishTtsClient _client;
  final AudioOutput _audioOutput;
  final SpaceId _space;
  final Directory Function() _temporaryDirectory;
  final DateTime Function() _clock;

  bool _operationInFlight = false;
  bool _disposed = false;
  File? _previewFile;

  Future<void> load() async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(
      loading: true,
      busy: false,
      previewing: false,
      previewSucceeded: false,
      errorMessage: null,
    );
    try {
      final snapshot = await _readSnapshot();
      if (_disposed) {
        return;
      }
      state = snapshot.copyWith(loading: false);
    } catch (_) {
      _setError(_loadFailedMessage, loading: false);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> saveConfig({
    required String referenceId,
    required FishTtsModel model,
  }) async {
    if (_operationInFlight) {
      return;
    }
    final normalized = referenceId.trim();
    if (!_isValidReferenceId(normalized)) {
      _setError(_invalidReferenceMessage);
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(
      loading: false,
      busy: true,
      previewing: false,
      previewSucceeded: false,
      errorMessage: null,
    );
    try {
      await _repository.save(
        _space,
        FishTtsSettings(referenceId: normalized, model: model),
      );
      final snapshot = await _readSnapshot();
      if (_disposed) {
        return;
      }
      state = snapshot.copyWith(loading: false, busy: false);
    } on ArgumentError {
      _setError(_invalidReferenceMessage);
    } catch (_) {
      _setError(_saveFailedMessage);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> saveKey(String key) async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(
      loading: false,
      busy: true,
      previewSucceeded: false,
      errorMessage: null,
    );
    try {
      await _keyStore.write(_space, key);
      if (_disposed) {
        return;
      }
      state = state.copyWith(loading: false, busy: false, keyConfigured: true);
    } on ArgumentError {
      _setError(_emptyKeyMessage);
    } on FishTtsKeyStorageException {
      _setError(_keySaveFailedMessage);
    } catch (_) {
      _setError(_keySaveFailedMessage);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> clearKey() async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(
      loading: false,
      busy: true,
      previewSucceeded: false,
      errorMessage: null,
    );
    try {
      await _keyStore.clear(_space);
      if (_disposed) {
        return;
      }
      state = state.copyWith(loading: false, busy: false, keyConfigured: false);
    } on FishTtsKeyStorageException {
      _setError(_keyClearFailedMessage);
    } catch (_) {
      _setError(_keyClearFailedMessage);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> preview({
    FishTtsModel? modelDraft,
    String? referenceIdDraft,
  }) async {
    if (_operationInFlight || state.loading) {
      return;
    }
    final model = modelDraft ?? state.model;
    final normalizedReferenceId = (referenceIdDraft ?? state.referenceId)
        .trim();
    if (!_isValidReferenceId(normalizedReferenceId) || !state.keyConfigured) {
      _setError(_previewNotConfiguredMessage);
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(
      busy: false,
      previewing: true,
      previewSucceeded: false,
      errorMessage: null,
    );
    try {
      final apiKey = await _keyStore.read(_space);
      if (apiKey == null || apiKey.trim().isEmpty) {
        _setError(_previewNotConfiguredMessage, previewing: false);
        return;
      }
      final bytes = await _client.synthesize(
        apiKey: apiKey,
        model: model,
        referenceId: normalizedReferenceId,
        text: previewSampleText,
      );
      if (_disposed) {
        return;
      }
      await _playPreview(bytes);
      if (_disposed) {
        return;
      }
      state = state.copyWith(previewing: false, previewSucceeded: true);
    } on TtsException catch (error) {
      _setError(error.message, previewing: false);
    } catch (_) {
      _setError(_previewFailedMessage, previewing: false);
    } finally {
      _operationInFlight = false;
    }
  }

  void clearPreviewResult() {
    if (_disposed || state.previewing) {
      return;
    }
    if (!state.previewSucceeded && state.errorMessage == null) {
      return;
    }
    state = state.copyWith(previewSucceeded: false, errorMessage: null);
  }

  Future<FishTtsSettingsState> _readSnapshot() async {
    final settings = await _repository.read(_space);
    final keyConfigured = await _keyStore.hasKey(_space);
    final fishSessionCount = await _repository.fishSessionCount(_space);
    return FishTtsSettingsState(
      loading: false,
      referenceId: settings?.referenceId ?? '',
      model: settings?.model ?? FishTtsModel.s3Pro,
      keyConfigured: keyConfigured,
      fishSessionCount: fishSessionCount,
    );
  }

  Future<void> _playPreview(Uint8List bytes) async {
    final previous = _previewFile;
    _previewFile = null;
    if (previous != null) {
      await _deleteFile(previous);
    }
    final directory = _temporaryDirectory();
    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'fish-tts-preview-${_clock().microsecondsSinceEpoch}.mp3',
    );
    await file.writeAsBytes(bytes, flush: true);
    _previewFile = file;
    unawaited(_audioOutput.playFile(file.path, speed: 1).catchError((_) {}));
  }

  void _setError(
    String message, {
    bool loading = false,
    bool previewing = false,
  }) {
    if (_disposed) {
      return;
    }
    state = state.copyWith(
      loading: loading,
      busy: false,
      previewing: previewing,
      previewSucceeded: false,
      errorMessage: message,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    final preview = _previewFile;
    _previewFile = null;
    if (preview != null) {
      unawaited(_deleteFile(preview));
    }
    super.dispose();
  }
}

final RegExp _controlCharacters = RegExp(r'[\u0000-\u001F\u007F-\u009F]');

bool _isValidReferenceId(String value) {
  return value.isNotEmpty && !_controlCharacters.hasMatch(value);
}

Future<void> _deleteFile(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // A preview temp file is best effort and never affects configuration.
  }
}
