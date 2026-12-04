import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/state/app_data_change.dart';
import '../data/local_voice_repository.dart';
import '../data/voice_asset_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/mimo_exception.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';
import '../domain/voice_preset_catalog.dart';
import 'audio_pipeline.dart';
import 'tts_gateway.dart';

class VoiceProfileDraft {
  const VoiceProfileDraft({
    this.profileId,
    this.name = '',
    this.sourceKind = VoiceSourceKind.presetCopy,
    this.presetVoiceId = defaultSystemVoiceId,
    this.designPrompt = '',
    this.style = const VoiceStyle(),
    this.cloneBytes,
    this.cloneMimeType,
    this.cloneFileName,
    this.sampleAssetId,
  });

  final String? profileId;
  final String name;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String designPrompt;
  final VoiceStyle style;
  final Uint8List? cloneBytes;
  final String? cloneMimeType;
  final String? cloneFileName;
  final String? sampleAssetId;

  VoiceProfileDraft copyWith({
    String? profileId,
    String? name,
    VoiceSourceKind? sourceKind,
    String? presetVoiceId,
    String? designPrompt,
    VoiceStyle? style,
    Uint8List? cloneBytes,
    String? cloneMimeType,
    String? cloneFileName,
    String? sampleAssetId,
    bool clearClone = false,
    bool clearSampleAsset = false,
  }) {
    return VoiceProfileDraft(
      profileId: profileId ?? this.profileId,
      name: name ?? this.name,
      sourceKind: sourceKind ?? this.sourceKind,
      presetVoiceId: presetVoiceId ?? this.presetVoiceId,
      designPrompt: designPrompt ?? this.designPrompt,
      style: style ?? this.style,
      cloneBytes: clearClone ? null : (cloneBytes ?? this.cloneBytes),
      cloneMimeType: clearClone ? null : (cloneMimeType ?? this.cloneMimeType),
      cloneFileName: clearClone ? null : (cloneFileName ?? this.cloneFileName),
      sampleAssetId: clearSampleAsset
          ? null
          : (sampleAssetId ?? this.sampleAssetId),
    );
  }
}

enum VoicePreviewResult { success, failure, stale }

class VoiceProfileEditorState {
  const VoiceProfileEditorState({
    this.draft = const VoiceProfileDraft(),
    this.saving = false,
    this.previewing = false,
    this.previewSucceeded = false,
    this.saveError,
    this.previewError,
    this.previewFailureKind,
  });

  final VoiceProfileDraft draft;
  final bool saving;
  final bool previewing;
  final bool previewSucceeded;
  final String? saveError;
  final String? previewError;
  final MimoFailureKind? previewFailureKind;

  bool get previewNeedsSettings =>
      previewFailureKind == MimoFailureKind.unauthorized;

  VoiceProfileEditorState copyWith({
    VoiceProfileDraft? draft,
    bool? saving,
    bool? previewing,
    bool? previewSucceeded,
    String? saveError,
    String? previewError,
    MimoFailureKind? previewFailureKind,
  }) {
    return VoiceProfileEditorState(
      draft: draft ?? this.draft,
      saving: saving ?? this.saving,
      previewing: previewing ?? this.previewing,
      previewSucceeded: previewSucceeded ?? this.previewSucceeded,
      saveError: saveError,
      previewError: previewError,
      previewFailureKind: previewFailureKind,
    );
  }
}

class VoiceProfileEditorController
    extends StateNotifier<VoiceProfileEditorState> {
  VoiceProfileEditorController({
    required this.space,
    required this._repository,
    required this._assets,
    required this._tts,
    required this._audioOutput,
    AppDataChangeBus? bus,
    Directory? tempDirectory,
    DateTime Function()? clock,
  }) : _bus = bus ?? AppDataChangeBus.instance,
       _tempDirectory = tempDirectory ?? Directory.systemTemp,
       _clock = clock ?? DateTime.now,
       super(const VoiceProfileEditorState());

  static const String previewSampleText = '你好，这是我的声音。';

  final SpaceId space;
  final LocalVoiceRepository _repository;
  final VoiceAssetRepository _assets;
  final TtsSynthesizer _tts;
  final AudioOutput _audioOutput;
  final AppDataChangeBus _bus;
  final Directory _tempDirectory;
  final DateTime Function() _clock;

  File? _previewFile;
  bool _disposed = false;
  int _generation = 0;
  String? _persistedSampleAssetId;

  void startCreate({
    VoiceSourceKind sourceKind = VoiceSourceKind.presetCopy,
    String? presetVoiceId,
    String name = '',
  }) {
    if (_disposed || state.saving) {
      return;
    }
    _resetTransientState();
    _persistedSampleAssetId = null;
    state = VoiceProfileEditorState(
      draft: VoiceProfileDraft(
        name: name,
        sourceKind: sourceKind,
        presetVoiceId: presetVoiceId ?? defaultSystemVoiceId,
      ),
    );
  }

  void startEdit(VoiceProfile profile) {
    if (_disposed || state.saving) {
      return;
    }
    if (profile.spaceId != space) {
      throw ArgumentError.value(
        profile.id,
        'profile',
        'voice profile does not belong to this space',
      );
    }
    _resetTransientState();
    _persistedSampleAssetId = profile.sampleAssetId;
    state = VoiceProfileEditorState(
      draft: VoiceProfileDraft(
        profileId: profile.id,
        name: profile.name,
        sourceKind: profile.sourceKind,
        presetVoiceId: profile.presetVoiceId ?? defaultSystemVoiceId,
        designPrompt: profile.designPrompt ?? '',
        style: profile.style,
        sampleAssetId: profile.sampleAssetId,
      ),
    );
  }

  void setField({
    String? name,
    VoiceSourceKind? sourceKind,
    String? presetVoiceId,
    String? designPrompt,
    VoiceStyle? style,
  }) {
    if (_disposed || state.saving) {
      return;
    }
    _invalidatePreview();
    var draft = state.draft;
    if (name != null) {
      draft = draft.copyWith(name: name);
    }
    if (sourceKind != null) {
      final selectedPresetId = presetVoiceId ?? draft.presetVoiceId;
      draft = draft.copyWith(
        sourceKind: sourceKind,
        presetVoiceId: sourceKind == VoiceSourceKind.presetCopy
            ? _validPresetOrFallback(selectedPresetId)
            : selectedPresetId,
      );
    }
    if (presetVoiceId != null) {
      draft = draft.copyWith(presetVoiceId: presetVoiceId);
    }
    if (designPrompt != null) {
      draft = draft.copyWith(designPrompt: designPrompt);
    }
    if (style != null) {
      draft = draft.copyWith(style: style);
    }
    state = state.copyWith(
      draft: draft,
      previewing: false,
      previewSucceeded: false,
      previewError: null,
      previewFailureKind: null,
      saveError: null,
    );
  }

  void setName(String name) => setField(name: name);

  void setSourceKind(VoiceSourceKind sourceKind) =>
      setField(sourceKind: sourceKind);

  void setPresetVoiceId(String presetVoiceId) =>
      setField(presetVoiceId: presetVoiceId);

  void setDesignPrompt(String designPrompt) =>
      setField(designPrompt: designPrompt);

  void setStyle(VoiceStyle style) {
    setField(style: style);
  }

  void setCloneSample({
    required Uint8List bytes,
    required String mimeType,
    required String fileName,
  }) {
    if (_disposed || state.saving) {
      return;
    }
    _invalidatePreview();
    state = state.copyWith(
      draft: state.draft.copyWith(
        sourceKind: VoiceSourceKind.clone,
        cloneBytes: bytes,
        cloneMimeType: mimeType,
        cloneFileName: fileName,
        clearSampleAsset: true,
      ),
      previewing: false,
      previewSucceeded: false,
      previewError: null,
      previewFailureKind: null,
      saveError: null,
    );
  }

  void clearCloneSample() {
    if (_disposed || state.saving) {
      return;
    }
    _invalidatePreview();
    state = state.copyWith(
      draft: state.draft.copyWith(clearClone: true, clearSampleAsset: true),
      previewing: false,
      previewSucceeded: false,
      previewError: null,
      previewFailureKind: null,
      saveError: null,
    );
  }

  /// Returns whether this call produced the current success or failure.
  Future<VoicePreviewResult> preview() async {
    if (_disposed || state.saving || state.previewing) {
      return VoicePreviewResult.stale;
    }
    state = state.copyWith(
      previewing: true,
      previewSucceeded: false,
      previewError: null,
      previewFailureKind: null,
    );
    final generation = _generation;
    try {
      final voice = _snapshotFromDraft(state.draft);
      final cloneSampleBase64 = await _cloneSampleBase64For(state.draft);
      final bytes = await _tts.synthesize(
        context: const TtsExecutionContext.mimo(),
        voice: voice,
        text: previewSampleText,
        cloneSampleBase64: cloneSampleBase64,
      );
      if (_disposed || generation != _generation) {
        return VoicePreviewResult.stale;
      }
      await _playPreview(
        bytes,
        voice.style.playbackRate,
        generation: generation,
      );
      if (_disposed || generation != _generation) {
        return VoicePreviewResult.stale;
      }
      state = state.copyWith(previewing: false, previewSucceeded: true);
      return VoicePreviewResult.success;
    } on TtsException catch (error) {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(
          previewing: false,
          previewError: error.message,
          previewFailureKind: _mimoFailureKindForTts(error.kind),
        );
        return VoicePreviewResult.failure;
      }
      return VoicePreviewResult.stale;
    } catch (_) {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(previewing: false, previewError: '试听失败，请稍后重试');
        return VoicePreviewResult.failure;
      }
      return VoicePreviewResult.stale;
    }
  }

  Future<VoiceProfile?> save() async {
    if (_disposed || state.saving) {
      return null;
    }
    final validationError = _validationError(state.draft);
    if (validationError != null) {
      state = state.copyWith(saveError: validationError);
      return null;
    }

    final draft = state.draft;
    final previousSampleAssetId = _persistedSampleAssetId;
    _invalidatePreview();
    state = state.copyWith(saving: true, previewing: false, saveError: null);
    VoiceAsset? pendingAsset;
    try {
      var sampleAssetId = draft.sampleAssetId;
      final cloneBytes = draft.cloneBytes;
      if (draft.sourceKind == VoiceSourceKind.clone &&
          cloneBytes != null &&
          cloneBytes.isNotEmpty) {
        pendingAsset = await _assets.createCloneAsset(
          space: space,
          bytes: cloneBytes,
          mimeType: draft.cloneMimeType!,
          fileName: draft.cloneFileName!,
        );
        sampleAssetId = pendingAsset.id;
      }

      final profile = await _saveDraft(draft, sampleAssetId: sampleAssetId);
      if (_disposed) {
        return null;
      }
      _persistedSampleAssetId = profile.sampleAssetId;
      state = VoiceProfileEditorState(draft: _draftFromProfile(profile));
      _bus.notify();

      final replacedSampleId =
          previousSampleAssetId != null &&
              previousSampleAssetId != profile.sampleAssetId
          ? previousSampleAssetId
          : null;
      if (replacedSampleId != null) {
        try {
          await _assets.deleteIfUnreferenced(space, replacedSampleId);
        } catch (_) {
          // The new profile is durable; startup cleanup can retry the old file.
        }
      }
      return profile;
    } catch (error) {
      final createdAsset = pendingAsset;
      if (createdAsset != null) {
        try {
          await _assets.deleteIfUnreferenced(space, createdAsset.id);
        } catch (_) {
          // The failed save is already reflected in state.
        }
      }
      if (!_disposed) {
        state = state.copyWith(
          saving: false,
          saveError: switch (error) {
            final TtsException tts => tts.message,
            final ArgumentError argumentError =>
              argumentError.message?.toString() ?? '保存失败，请检查输入',
            _ => '保存失败，请稍后重试',
          },
        );
      }
      return null;
    }
  }

  VoiceSnapshot _snapshotFromDraft(VoiceProfileDraft draft) {
    final name = draft.name.trim().isEmpty ? '试听音色' : draft.name.trim();
    return switch (draft.sourceKind) {
      VoiceSourceKind.presetCopy => _presetSnapshot(draft, name),
      VoiceSourceKind.design => _designSnapshot(draft, name),
      VoiceSourceKind.clone => VoiceSnapshot(
        profileName: name,
        sourceKind: draft.sourceKind,
        sampleAssetId: draft.sampleAssetId,
        style: draft.style,
      ),
    };
  }

  VoiceSnapshot _presetSnapshot(VoiceProfileDraft draft, String name) {
    final presetId = _validPresetOrFallback(draft.presetVoiceId);
    return VoiceSnapshot(
      profileName: name,
      sourceKind: draft.sourceKind,
      presetVoiceId: presetId,
      style: draft.style,
    );
  }

  VoiceSnapshot _designSnapshot(VoiceProfileDraft draft, String name) {
    final designPrompt = draft.designPrompt.trim();
    if (designPrompt.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidRequest,
        message: '请填写音色描述',
      );
    }
    return VoiceSnapshot(
      profileName: name,
      sourceKind: draft.sourceKind,
      designPrompt: designPrompt,
      style: draft.style,
    );
  }

  Future<String?> _cloneSampleBase64For(VoiceProfileDraft draft) async {
    if (draft.sourceKind != VoiceSourceKind.clone) {
      return null;
    }
    final pending = draft.cloneBytes;
    if (pending != null && pending.isNotEmpty) {
      return base64Encode(pending);
    }
    final sampleAssetId = draft.sampleAssetId?.trim() ?? '';
    if (sampleAssetId.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidResponse,
        message: '请先选择克隆样本',
      );
    }
    final sample = await _assets.readCloneSample(space, sampleAssetId);
    if (sample == null || sample.isEmpty) {
      throw const TtsException(
        TtsFailureKind.invalidResponse,
        message: '请先选择克隆样本',
      );
    }
    return base64Encode(sample);
  }

  Future<VoiceProfile> _saveDraft(
    VoiceProfileDraft draft, {
    required String? sampleAssetId,
  }) {
    final profileId = draft.profileId;
    if (profileId == null) {
      return _repository.createProfile(
        space: space,
        name: draft.name.trim(),
        sourceKind: draft.sourceKind,
        presetVoiceId: draft.presetVoiceId,
        designPrompt: draft.designPrompt,
        sampleAssetId: sampleAssetId,
        style: draft.style,
      );
    }
    return _repository.replaceProfileFromImport(
      space: space,
      profileId: profileId,
      name: draft.name.trim(),
      sourceKind: draft.sourceKind,
      presetVoiceId: draft.presetVoiceId,
      designPrompt: draft.designPrompt,
      sampleAssetId: sampleAssetId,
      style: draft.style,
    );
  }

  VoiceProfileDraft _draftFromProfile(VoiceProfile profile) {
    return VoiceProfileDraft(
      profileId: profile.id,
      name: profile.name,
      sourceKind: profile.sourceKind,
      presetVoiceId: profile.presetVoiceId ?? defaultSystemVoiceId,
      designPrompt: profile.designPrompt ?? '',
      style: profile.style,
      sampleAssetId: profile.sampleAssetId,
    );
  }

  String? _validationError(VoiceProfileDraft draft) {
    if (draft.name.trim().isEmpty) {
      return '请填写声音名称';
    }
    switch (draft.sourceKind) {
      case VoiceSourceKind.presetCopy:
        if (_findPreset(draft.presetVoiceId) == null) {
          return '请选择有效的系统预设';
        }
      case VoiceSourceKind.design:
        if (draft.designPrompt.trim().isEmpty) {
          return '请填写音色描述';
        }
      case VoiceSourceKind.clone:
        final pending = draft.cloneBytes;
        final hasPending =
            pending != null &&
            pending.isNotEmpty &&
            draft.cloneMimeType != null &&
            draft.cloneFileName != null;
        final sampleAssetId = draft.sampleAssetId?.trim() ?? '';
        if (!hasPending && sampleAssetId.isEmpty) {
          return '请先选择克隆样本';
        }
    }
    return null;
  }

  SystemVoicePreset? _findPreset(String? presetVoiceId) {
    for (final preset in systemVoicePresets) {
      if (preset.providerVoiceId == presetVoiceId) {
        return preset;
      }
    }
    return null;
  }

  String _validPresetOrFallback(String? presetVoiceId) {
    return _findPreset(presetVoiceId) == null
        ? defaultSystemVoiceId
        : presetVoiceId!;
  }

  Future<void> _playPreview(
    Uint8List bytes,
    double speed, {
    required int generation,
  }) async {
    final previous = _previewFile;
    if (previous != null && await previous.exists()) {
      await previous.delete();
    }
    final file = File(
      p.join(
        _tempDirectory.path,
        'voice-preview-${_clock().microsecondsSinceEpoch}.mp3',
      ),
    );
    await file.writeAsBytes(bytes, flush: true);
    if (_disposed || generation != _generation) {
      await file.delete().catchError((_) => file);
      return;
    }
    _previewFile = file;
    unawaited(
      _audioOutput.playFile(file.path, speed: speed).catchError((_) {}),
    );
  }

  void _resetTransientState() {
    _invalidatePreview();
  }

  void _invalidatePreview() {
    _generation++;
    _stopPlayback();
    final preview = _previewFile;
    _previewFile = null;
    if (preview != null) {
      preview.delete().ignore();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _stopPlayback();
    final preview = _previewFile;
    _previewFile = null;
    if (preview != null) {
      preview.delete().ignore();
    }
    super.dispose();
  }

  void _stopPlayback() {
    unawaited(_audioOutput.stop().catchError((_) {}));
  }
}

MimoFailureKind _mimoFailureKindForTts(TtsFailureKind kind) {
  return switch (kind) {
    TtsFailureKind.notConfigured ||
    TtsFailureKind.unauthorized ||
    TtsFailureKind.paymentRequired => MimoFailureKind.unauthorized,
    TtsFailureKind.rateLimited => MimoFailureKind.rateLimited,
    TtsFailureKind.server => MimoFailureKind.server,
    TtsFailureKind.network => MimoFailureKind.network,
    TtsFailureKind.invalidRequest ||
    TtsFailureKind.invalidResponse ||
    TtsFailureKind.cancelled => MimoFailureKind.invalidResponse,
  };
}
