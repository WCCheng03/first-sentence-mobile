// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_voice_repository.dart';
import '../data/voice_asset_repository.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';
import 'audio_pipeline.dart';
import 'tts_gateway.dart';

const Object _unset = Object();

class MimoVoiceAuditionState {
  const MimoVoiceAuditionState({
    this.previewingSelection,
    this.succeededSelection,
    this.errorMessage,
  });

  final VoiceSelection? previewingSelection;
  final VoiceSelection? succeededSelection;
  final String? errorMessage;

  bool get previewing => previewingSelection != null;

  MimoVoiceAuditionState copyWith({
    Object? previewingSelection = _unset,
    Object? succeededSelection = _unset,
    Object? errorMessage = _unset,
  }) {
    return MimoVoiceAuditionState(
      previewingSelection: identical(previewingSelection, _unset)
          ? this.previewingSelection
          : previewingSelection as VoiceSelection?,
      succeededSelection: identical(succeededSelection, _unset)
          ? this.succeededSelection
          : succeededSelection as VoiceSelection?,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
    );
  }
}

/// Plays an on-demand MiMo voice sample without sharing editor draft state.
class MimoVoiceAuditionController
    extends StateNotifier<MimoVoiceAuditionState> {
  MimoVoiceAuditionController({
    required SpaceId space,
    required LocalVoiceRepository repository,
    required VoiceAssetRepository assets,
    required TtsSynthesizer tts,
    required AudioOutput audioOutput,
    Future<CloudEngineSnapshot?> Function()? resolveSnapshot,
    Directory Function()? tempDirectory,
    DateTime Function()? clock,
  }) : _space = space,
       _repository = repository,
       _assets = assets,
       _tts = tts,
       _audioOutput = audioOutput,
       _resolveSnapshot = resolveSnapshot,
       _tempDirectory = tempDirectory ?? (() => Directory.systemTemp),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       super(const MimoVoiceAuditionState());

  static const String previewText = '你好，这是我的声音。Hello, this is my voice.';
  static const String _previewFailedMessage = '试听失败，请稍后重试';

  final SpaceId _space;
  final LocalVoiceRepository _repository;
  final VoiceAssetRepository _assets;
  final TtsSynthesizer _tts;
  final AudioOutput _audioOutput;
  final Future<CloudEngineSnapshot?> Function()? _resolveSnapshot;
  final Directory Function() _tempDirectory;
  final DateTime Function() _clock;

  bool _disposed = false;
  int _generation = 0;
  int _fileSequence = 0;
  File? _currentFile;
  CancelToken? _cancelToken;

  Future<bool> preview(
    VoiceSelection selection, {
    CloudEngineSnapshot? engineSnapshot,
  }) async {
    if (_disposed || state.previewing) {
      return false;
    }
    final generation = ++_generation;
    await _clearPlayback();
    if (_disposed || generation != _generation) {
      return false;
    }

    state = MimoVoiceAuditionState(previewingSelection: selection);
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    try {
      final voice = await _repository.resolveSelection(_space, selection);
      final cloneSampleBase64 = await _cloneSampleBase64For(voice);
      if (_disposed || generation != _generation) {
        return false;
      }
      final snapshot = engineSnapshot ?? await _resolveSnapshot?.call();
      if (snapshot != null &&
          snapshot.adapterType != CloudAdapterType.mimoTts) {
        throw const TtsException(
          TtsFailureKind.notConfigured,
          message: '请先启用 MiMo 语音合成配置',
        );
      }
      final bytes = await _tts.synthesize(
        context: TtsExecutionContext.mimo().copyWith(engineSnapshot: snapshot),
        voice: voice,
        text: previewText,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      );
      if (_disposed || generation != _generation) {
        return false;
      }

      final file = await _writeTempFile(bytes);
      if (_disposed || generation != _generation) {
        await _deleteFile(file);
        return false;
      }
      _currentFile = file;
      await _audioOutput.playFile(file.path, speed: voice.style.playbackRate);
      if (_disposed || generation != _generation) {
        return false;
      }
      state = MimoVoiceAuditionState(succeededSelection: selection);
      return true;
    } on TtsException catch (error) {
      if (!_disposed && generation == _generation) {
        state = MimoVoiceAuditionState(errorMessage: error.message);
      }
      return false;
    } catch (_) {
      if (!_disposed && generation == _generation) {
        state = const MimoVoiceAuditionState(
          errorMessage: _previewFailedMessage,
        );
      }
      return false;
    } finally {
      if (identical(_cancelToken, cancelToken)) {
        _cancelToken = null;
      }
    }
  }

  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    _generation++;
    await _clearPlayback();
    if (!_disposed) {
      state = const MimoVoiceAuditionState();
    }
  }

  Future<String?> _cloneSampleBase64For(VoiceSnapshot voice) async {
    if (voice.sourceKind != VoiceSourceKind.clone) {
      return null;
    }
    final assetId = voice.sampleAssetId?.trim() ?? '';
    if (assetId.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidResponse,
        message: '请先选择克隆样本',
      );
    }
    final bytes = await _assets.readCloneSample(_space, assetId);
    if (bytes == null || bytes.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidResponse,
        message: '请先选择克隆样本',
      );
    }
    return base64Encode(bytes);
  }

  Future<File> _writeTempFile(Uint8List bytes) async {
    final directory = _tempDirectory();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      'mimo-voice-audition-${_clock().microsecondsSinceEpoch}-'
      '${_fileSequence++}.mp3',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<void> _clearPlayback() async {
    _cancelToken?.cancel();
    _cancelToken = null;
    try {
      await _audioOutput.stop();
    } catch (_) {
      // Cleanup continues when the player is already unavailable.
    }
    final file = _currentFile;
    _currentFile = null;
    if (file != null) {
      await _deleteFile(file);
    }
  }

  Future<void> _deleteFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Preview files are best effort.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _cancelToken?.cancel();
    _cancelToken = null;
    unawaited(_audioOutput.stop().catchError((_) {}));
    final file = _currentFile;
    _currentFile = null;
    if (file != null) {
      unawaited(_deleteFile(file));
    }
    super.dispose();
  }
}
