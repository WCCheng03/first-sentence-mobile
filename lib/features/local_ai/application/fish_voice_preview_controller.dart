// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../data/fish_tts_client.dart';
import '../data/fish_tts_key_store.dart';
import '../data/fish_tts_settings_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import '../domain/tts_exception.dart';
import 'audio_pipeline.dart';
import 'tts_gateway.dart';

const Object _unset = Object();

class FishVoicePreviewState {
  const FishVoicePreviewState({
    this.previewingReferenceId,
    this.succeededReferenceId,
    this.errorMessage,
  });

  final String? previewingReferenceId;
  final String? succeededReferenceId;
  final String? errorMessage;

  bool get previewing => previewingReferenceId != null;

  FishVoicePreviewState copyWith({
    Object? previewingReferenceId = _unset,
    Object? succeededReferenceId = _unset,
    Object? errorMessage = _unset,
  }) {
    return FishVoicePreviewState(
      previewingReferenceId: identical(previewingReferenceId, _unset)
          ? this.previewingReferenceId
          : previewingReferenceId as String?,
      succeededReferenceId: identical(succeededReferenceId, _unset)
          ? this.succeededReferenceId
          : succeededReferenceId as String?,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
    );
  }
}

/// Synthesizes and plays one fixed, on-demand Fish voice preview.
class FishVoicePreviewController extends StateNotifier<FishVoicePreviewState> {
  FishVoicePreviewController({
    required this._space,
    required this._settings,
    required this._keyStore,
    required this._client,
    required this._audioOutput,
    TtsSynthesizer? cloudTts,
    Future<CloudEngineSnapshot?> Function()? resolveSnapshot,
    Directory Function()? tempDirectory,
    DateTime Function()? clock,
  }) : _cloudTts = cloudTts,
       _resolveSnapshot = resolveSnapshot,
       _tempDirectory = tempDirectory ?? (() => Directory.systemTemp),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       super(const FishVoicePreviewState());

  static const String previewText = '你好，这是我的声音。Hello, this is my voice.';
  static const String missingKeyMessage = '请先在 AI 服务设置中保存 Fish Audio API Key';

  static const String _invalidReferenceMessage = 'Fish Audio reference_id 不能为空';
  static const String _keyReadFailedMessage = '读取 Fish Audio API Key 失败，请稍后重试';
  static const String _previewFailedMessage = 'Fish Audio 试听失败，请稍后重试';

  final SpaceId _space;
  final FishTtsSettingsRepository _settings;
  final FishTtsKeyStore _keyStore;
  final FishTtsClient _client;
  final AudioOutput _audioOutput;
  final TtsSynthesizer? _cloudTts;
  final Future<CloudEngineSnapshot?> Function()? _resolveSnapshot;
  final Directory Function() _tempDirectory;
  final DateTime Function() _clock;

  bool _operationInFlight = false;
  bool _disposed = false;
  int _generation = 0;
  int _fileSequence = 0;
  File? _currentFile;
  CancelToken? _cancelToken;

  Future<bool> preview(
    String referenceId, {
    CloudEngineSnapshot? engineSnapshot,
  }) async {
    if (_disposed || _operationInFlight) {
      return false;
    }
    _operationInFlight = true;
    final generation = ++_generation;
    final normalizedReferenceId = referenceId.trim();
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;

    try {
      await _deleteCurrentFile();
      if (_isStale(generation)) {
        return false;
      }
      if (normalizedReferenceId.isEmpty) {
        _setError(_invalidReferenceMessage);
        return false;
      }

      state = state.copyWith(
        previewingReferenceId: normalizedReferenceId,
        succeededReferenceId: null,
        errorMessage: null,
      );

      final snapshot = engineSnapshot ?? await _resolveSnapshot?.call();
      if (snapshot != null) {
        final tts = _cloudTts;
        if (tts == null || snapshot.adapterType != CloudAdapterType.fishTts) {
          _setError('请先启用 Fish Audio 语音合成配置');
          return false;
        }
        final model =
            FishTtsModel.tryParse(snapshot.modelName) ?? FishTtsModel.s3Pro;
        final bytes = await tts.synthesize(
          context: TtsExecutionContext.fish(
            model: model,
            referenceId: normalizedReferenceId,
          ).copyWith(engineSnapshot: snapshot),
          voice: VoiceSnapshot.fishAudioCompatibility(
            normalizedReferenceId,
            profileName: snapshot.displayName,
          ),
          text: previewText,
          cancelToken: cancelToken,
        );
        if (_isStale(generation)) {
          return false;
        }
        final file = await _writeTempFile(bytes);
        if (_isStale(generation)) {
          await _deleteFile(file);
          return false;
        }
        _currentFile = file;
        await _audioOutput.playFile(file.path, speed: 1);
        if (_isStale(generation)) {
          return false;
        }
        state = state.copyWith(
          previewingReferenceId: null,
          succeededReferenceId: normalizedReferenceId,
          errorMessage: null,
        );
        return true;
      }

      final apiKey = await _keyStore.read(_space);
      if (_isStale(generation)) {
        return false;
      }
      if (apiKey == null || apiKey.trim().isEmpty) {
        _setError(missingKeyMessage);
        return false;
      }

      final model = await _settings.readModel(_space);
      if (_isStale(generation)) {
        return false;
      }
      final bytes = await _client.synthesize(
        apiKey: apiKey,
        model: model,
        referenceId: normalizedReferenceId,
        text: previewText,
        cancelToken: cancelToken,
      );
      if (_isStale(generation)) {
        return false;
      }

      final file = await _writeTempFile(bytes);
      if (_isStale(generation)) {
        await _deleteFile(file);
        return false;
      }
      _currentFile = file;
      await _audioOutput.playFile(file.path, speed: 1);
      if (_isStale(generation)) {
        return false;
      }

      state = state.copyWith(
        previewingReferenceId: null,
        succeededReferenceId: normalizedReferenceId,
        errorMessage: null,
      );
      return true;
    } on FishTtsKeyStorageException {
      await _deleteCurrentFile();
      if (!_isStale(generation)) {
        _setError(_keyReadFailedMessage);
      }
      return false;
    } on TtsException catch (error) {
      await _deleteCurrentFile();
      if (!_isStale(generation)) {
        _setError(error.message);
      }
      return false;
    } catch (_) {
      await _deleteCurrentFile();
      if (!_isStale(generation)) {
        _setError(_previewFailedMessage);
      }
      return false;
    } finally {
      if (identical(_cancelToken, cancelToken)) {
        _cancelToken = null;
      }
      if (generation == _generation) {
        _operationInFlight = false;
      }
    }
  }

  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    _generation++;
    _operationInFlight = false;
    _cancelToken?.cancel();
    _cancelToken = null;
    state = const FishVoicePreviewState();
    await _deleteCurrentFile();
    try {
      await _audioOutput.stop();
    } catch (_) {
      // The player may already be unavailable.
    }
  }

  bool _isStale(int generation) => _disposed || generation != _generation;

  void clear() {
    if (_disposed || state.previewing) {
      return;
    }
    state = const FishVoicePreviewState();
  }

  Future<File> _writeTempFile(List<int> bytes) async {
    final directory = _tempDirectory();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'fish-voice-preview-${_clock().microsecondsSinceEpoch}-'
      '${_fileSequence++}.mp3',
    );
    _currentFile = file;
    try {
      await file.writeAsBytes(bytes, flush: true);
      return file;
    } catch (_) {
      if (identical(_currentFile, file)) {
        _currentFile = null;
      }
      await _deleteFile(file);
      rethrow;
    }
  }

  Future<void> _deleteCurrentFile() async {
    final file = _currentFile;
    _currentFile = null;
    if (file != null) {
      await _deleteFile(file);
    }
  }

  void _setError(String message) {
    if (_disposed) {
      return;
    }
    state = state.copyWith(
      previewingReferenceId: null,
      succeededReferenceId: null,
      errorMessage: message,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _cancelToken?.cancel();
    _cancelToken = null;
    final file = _currentFile;
    _currentFile = null;
    unawaited(_audioOutput.stop().catchError((_) {}));
    if (file != null) {
      unawaited(_deleteFile(file));
    }
    super.dispose();
  }
}

Future<void> _deleteFile(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // Preview files are best effort and never affect library state.
  }
}
