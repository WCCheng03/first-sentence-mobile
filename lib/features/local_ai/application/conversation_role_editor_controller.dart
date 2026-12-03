import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/conversation_role_repository.dart' as role_repo;
import '../data/voice_asset_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/conversation_role_prompt_composer.dart';
import '../domain/conversation_style.dart';
import '../domain/llm_provider_models.dart';
import '../domain/local_ai_models.dart';
import '../domain/mimo_exception.dart';
import '../domain/space_id.dart';
import '../domain/tts_exception.dart';
import '../domain/tts_provider.dart';
import '../domain/voice_preset_catalog.dart';
import 'audio_pipeline.dart';
import 'conversation_role_audition_service.dart';
import 'tts_gateway.dart';

/// One audition segment that has been persisted to a temporary playback file.
class RoleAuditionSegmentPlayback {
  const RoleAuditionSegmentPlayback({
    required this.displayText,
    required this.path,
  });

  final String displayText;
  final String path;
}

/// One editable conversation-role draft covering the guided director sections,
/// the compiled director prompt, and the voice configuration.
class ConversationRoleDraft {
  const ConversationRoleDraft({
    this.roleId,
    this.templateId = '',
    this.name = '',
    this.tagline = '',
    this.voiceDesignPrompt = '',
    this.directorPrompt = '',
    this.directorFields = const DirectorFields(
      identity: '',
      speechHabits: '',
      performance: '',
      languagePractice: '',
    ),
    this.isDirectorManuallyEdited = false,
    this.isDirectorPromptStale = false,
    this.sourceKind = VoiceSourceKind.design,
    this.presetVoiceId,
    this.style = const VoiceStyle(),
    this.cloneBytes,
    this.cloneMimeType,
    this.cloneFileName,
    this.sampleAssetId,
  });

  /// Null while the draft has never been saved.
  final String? roleId;
  final String templateId;
  final String name;
  final String tagline;

  /// The text-designed voice description; it maps to [ConversationRole.designPrompt].
  final String voiceDesignPrompt;
  final String directorPrompt;
  final DirectorFields directorFields;

  /// True once [ConversationRoleEditorController.setDirectorPrompt] was used;
  /// guided-field edits never overwrite the compiled text on their own.
  final bool isDirectorManuallyEdited;

  /// True when guided fields changed after the compiled prompt was built.
  final bool isDirectorPromptStale;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final VoiceStyle style;

  /// Clone sample picked in this editing session but not saved yet.
  final Uint8List? cloneBytes;
  final String? cloneMimeType;
  final String? cloneFileName;
  final String? sampleAssetId;

  ConversationRoleDraft copyWith({
    String? roleId,
    String? templateId,
    String? name,
    String? tagline,
    String? voiceDesignPrompt,
    String? directorPrompt,
    DirectorFields? directorFields,
    bool? isDirectorManuallyEdited,
    bool? isDirectorPromptStale,
    VoiceSourceKind? sourceKind,
    String? presetVoiceId,
    VoiceStyle? style,
    Uint8List? cloneBytes,
    String? cloneMimeType,
    String? cloneFileName,
    String? sampleAssetId,
    bool clearClone = false,
    bool clearSampleAsset = false,
  }) {
    return ConversationRoleDraft(
      roleId: roleId ?? this.roleId,
      templateId: templateId ?? this.templateId,
      name: name ?? this.name,
      tagline: tagline ?? this.tagline,
      voiceDesignPrompt: voiceDesignPrompt ?? this.voiceDesignPrompt,
      directorPrompt: directorPrompt ?? this.directorPrompt,
      directorFields: directorFields ?? this.directorFields,
      isDirectorManuallyEdited:
          isDirectorManuallyEdited ?? this.isDirectorManuallyEdited,
      isDirectorPromptStale:
          isDirectorPromptStale ?? this.isDirectorPromptStale,
      sourceKind: sourceKind ?? this.sourceKind,
      presetVoiceId: presetVoiceId ?? this.presetVoiceId,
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

class ConversationRoleEditorState {
  const ConversationRoleEditorState({
    this.draft = const ConversationRoleDraft(),
    this.saving = false,
    this.previewing = false,
    this.previewSucceeded = false,
    this.auditionRunning = false,
    this.auditionSegments = const [],
    this.playingSegmentIndex,
    this.saveError,
    this.previewError,
    this.previewFailureKind,
    this.auditionError,
    this.auditionFailureKind,
    this.auditionVoiceFailureKind,
  });

  final ConversationRoleDraft draft;
  final bool saving;
  final bool previewing;
  final bool previewSucceeded;

  /// True while an audition is still being generated or written to temp files.
  final bool auditionRunning;
  final List<RoleAuditionSegmentPlayback> auditionSegments;
  final int? playingSegmentIndex;
  final String? saveError;
  final String? previewError;
  final MimoFailureKind? previewFailureKind;
  final String? auditionError;
  final LlmFailureKind? auditionFailureKind;
  final MimoFailureKind? auditionVoiceFailureKind;

  bool get previewNeedsSettings =>
      previewFailureKind == MimoFailureKind.unauthorized;

  bool get auditionNeedsSettings =>
      auditionFailureKind == LlmFailureKind.configuration ||
      auditionFailureKind == LlmFailureKind.unauthorized ||
      auditionVoiceFailureKind == MimoFailureKind.unauthorized;

  ConversationRoleEditorState copyWith({
    ConversationRoleDraft? draft,
    bool? saving,
    bool? previewing,
    bool? previewSucceeded,
    bool? auditionRunning,
    List<RoleAuditionSegmentPlayback>? auditionSegments,
    int? playingSegmentIndex,
    bool clearPlayingSegmentIndex = false,
    String? saveError,
    String? previewError,
    MimoFailureKind? previewFailureKind,
    String? auditionError,
    LlmFailureKind? auditionFailureKind,
    MimoFailureKind? auditionVoiceFailureKind,
  }) {
    return ConversationRoleEditorState(
      draft: draft ?? this.draft,
      saving: saving ?? this.saving,
      previewing: previewing ?? this.previewing,
      previewSucceeded: previewSucceeded ?? this.previewSucceeded,
      auditionRunning: auditionRunning ?? this.auditionRunning,
      auditionSegments: auditionSegments ?? this.auditionSegments,
      playingSegmentIndex: clearPlayingSegmentIndex
          ? null
          : (playingSegmentIndex ?? this.playingSegmentIndex),
      saveError: saveError,
      previewError: previewError,
      previewFailureKind: previewFailureKind,
      auditionError: auditionError,
      auditionFailureKind: auditionFailureKind,
      auditionVoiceFailureKind: auditionVoiceFailureKind,
    );
  }
}

/// Edits one conversation role draft: template quick-create, guided/manual
/// director prompts, voice preview, audition playback, and save/update.
///
/// Audition audio is written to temporary files only; sessions and persisted
/// message audio are never touched by this controller.
class ConversationRoleEditorController
    extends StateNotifier<ConversationRoleEditorState> {
  ConversationRoleEditorController({
    required this.space,
    required this._repository,
    required this._assets,
    required ConversationRoleAuditionService auditionService,
    required this._tts,
    required this._audioOutput,
    this._composer = const RolePromptComposer(),
    Directory? tempDirectory,
    DateTime Function()? clock,
  }) : _tempDirectory = tempDirectory ?? Directory.systemTemp,
       _clock = clock ?? DateTime.now,
       _audition = auditionService,
       super(const ConversationRoleEditorState());

  /// The fixed preview line; voice preview never calls an LLM.
  static const String previewSampleText = '你好，这是我的声音。';

  final SpaceId space;
  final role_repo.ConversationRoleRepository _repository;
  final VoiceAssetRepository _assets;
  final ConversationRoleAuditionService _audition;
  final TtsSynthesizer _tts;
  final AudioOutput _audioOutput;
  final RolePromptComposer _composer;
  final Directory _tempDirectory;
  final DateTime Function() _clock;

  final List<File> _auditionFiles = <File>[];
  File? _previewFile;
  bool _disposed = false;

  /// Bumped by [startCreate], [loadRole], and [dispose] so in-flight preview
  /// and audition work can detect that its result is stale.
  int _generation = 0;

  /// Starts a new draft from a built-in or custom identity and style. The
  /// composed director prompt and voice seed are editable afterwards; no LLM
  /// is involved.
  Future<void> startCreate({
    required String templateId,
    String styleId = relaxedCasualStyleId,
    String? name,
    String brief = '',
    String customIdentity = '',
    String customStyle = '',
  }) async {
    final composed = _composer.compose(
      templateId: templateId,
      styleId: styleId,
      name: name?.trim() ?? '',
      brief: brief,
      customIdentity: customIdentity,
      customStyle: customStyle,
    );
    _resetPlaybackState();
    state = ConversationRoleEditorState(
      draft: ConversationRoleDraft(
        templateId: templateId,
        name: name?.trim() ?? '',
        tagline: composed.tagline,
        voiceDesignPrompt: composed.voiceDesignPrompt,
        directorPrompt: composed.directorPrompt,
        directorFields: composed.directorFields,
        sourceKind: VoiceSourceKind.design,
        style: const VoiceStyle(),
      ),
    );
  }

  /// Loads an existing role for editing. Old sessions keep their snapshot.
  Future<void> loadRole(String roleId) async {
    if (_disposed) {
      return;
    }
    // The newest load request wins even when an older repository read
    // completes first. Bumping at entry prevents overlapping loads from both
    // applying in completion order.
    final generation = ++_generation;
    final ConversationRole? role;
    try {
      role = await _repository.getRole(space, roleId);
    } catch (_) {
      if (_disposed || generation != _generation) {
        return;
      }
      rethrow;
    }
    if (_disposed || generation != _generation) {
      return;
    }
    if (role == null) {
      throw ArgumentError.value(roleId, 'roleId', 'role not found');
    }
    _resetPlaybackState();
    state = ConversationRoleEditorState(
      draft: ConversationRoleDraft(
        roleId: role.id,
        templateId: role.templateId,
        name: role.name,
        tagline: role.tagline,
        voiceDesignPrompt: role.designPrompt ?? '',
        directorPrompt: role.directorPrompt,
        directorFields: role.directorFields,
        sourceKind: role.sourceKind,
        presetVoiceId: role.presetVoiceId,
        style: role.style,
        sampleAssetId: role.sampleAssetId,
      ),
    );
  }

  void setName(String name) {
    state = state.copyWith(draft: state.draft.copyWith(name: name.trim()));
  }

  void setTagline(String tagline) {
    state = state.copyWith(
      draft: state.draft.copyWith(tagline: tagline.trim()),
    );
  }

  /// Edits the guided sections. The compiled prompt keeps the manual text;
  /// it is only rebuilt when [regenerateDirectorPrompt] is called.
  void setDirectorFields(DirectorFields fields) {
    final changed = fields != state.draft.directorFields;
    state = state.copyWith(
      draft: state.draft.copyWith(
        directorFields: fields,
        isDirectorPromptStale: changed,
      ),
    );
  }

  void setDirectorPrompt(String prompt) {
    state = state.copyWith(
      draft: state.draft.copyWith(
        directorPrompt: prompt,
        isDirectorManuallyEdited: true,
      ),
    );
  }

  /// Rebuilds the director prompt from the current guided fields, replacing
  /// any manual text.
  void regenerateDirectorPrompt() {
    state = state.copyWith(
      draft: state.draft.copyWith(
        directorPrompt: _composer.buildDirectorPrompt(
          name: state.draft.name,
          fields: state.draft.directorFields,
        ),
        isDirectorManuallyEdited: false,
        isDirectorPromptStale: false,
      ),
    );
  }

  void setVoiceSource(VoiceSourceKind kind) {
    var presetVoiceId = state.draft.presetVoiceId;
    if (kind == VoiceSourceKind.presetCopy) {
      final known =
          presetVoiceId != null &&
          systemVoicePresets.any(
            (preset) => preset.providerVoiceId == presetVoiceId,
          );
      presetVoiceId = known ? presetVoiceId : defaultSystemVoiceId;
    }
    state = state.copyWith(
      draft: state.draft.copyWith(
        sourceKind: kind,
        presetVoiceId: presetVoiceId,
      ),
    );
  }

  void setDesignPrompt(String prompt) {
    state = state.copyWith(
      draft: state.draft.copyWith(voiceDesignPrompt: prompt),
    );
  }

  void setPresetVoiceId(String presetVoiceId) {
    state = state.copyWith(
      draft: state.draft.copyWith(presetVoiceId: presetVoiceId),
    );
  }

  void setStyle(VoiceStyle style) {
    state = state.copyWith(draft: state.draft.copyWith(style: style));
  }

  void setCloneSample({
    required Uint8List bytes,
    required String mimeType,
    required String fileName,
  }) {
    state = state.copyWith(
      draft: state.draft.copyWith(
        cloneBytes: bytes,
        cloneMimeType: mimeType,
        cloneFileName: fileName,
      ),
    );
  }

  void clearCloneSample() {
    state = state.copyWith(draft: state.draft.copyWith(clearClone: true));
  }

  /// Synthesizes a fixed short sample with the draft voice (no LLM) and plays
  /// the temporary file. Clone voices pass the sample bytes to TTS directly.
  Future<void> previewVoice() async {
    if (_disposed || state.previewing) {
      return;
    }
    final generation = _generation;
    state = state.copyWith(
      previewing: true,
      previewError: null,
      previewFailureKind: null,
    );
    try {
      final voice = _voiceSnapshotForPreview();
      if (voice == null) {
        throw const TtsException(
          TtsFailureKind.invalidResponse,
          message: '请先选择克隆样本',
        );
      }
      final cloneSampleBase64 = await _cloneSampleBase64For(voice);
      final bytes = await _tts.synthesize(
        context: const TtsExecutionContext.mimo(),
        voice: voice,
        text: previewSampleText,
        directorPrompt: '',
        cloneSampleBase64: cloneSampleBase64,
      );
      if (_disposed || generation != _generation) {
        return;
      }
      await _playPreview(bytes, voice.style.playbackRate);
      if (_disposed || generation != _generation) {
        return;
      }
      state = state.copyWith(previewing: false, previewSucceeded: true);
    } on TtsException catch (error) {
      if (_disposed || generation != _generation) {
        return;
      }
      state = state.copyWith(
        previewing: false,
        previewError: error.message,
        previewFailureKind: _mimoFailureKindForTts(error.kind),
      );
    } catch (_) {
      if (_disposed || generation != _generation) {
        return;
      }
      state = state.copyWith(
        previewing: false,
        previewError: '试听失败，请稍后重试',
        previewFailureKind: null,
      );
    }
  }

  /// Base64 clone sample for TTS: pending bytes win, otherwise the saved asset.
  Future<String?> _cloneSampleBase64For(VoiceSnapshot voice) async {
    if (voice.sourceKind != VoiceSourceKind.clone) {
      return null;
    }
    final pending = state.draft.cloneBytes;
    if (pending != null && pending.isNotEmpty) {
      return base64Encode(pending);
    }
    final sampleAssetId = state.draft.sampleAssetId?.trim() ?? '';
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

  /// Runs the full in-memory audition for the draft snapshot and writes each
  /// successful segment to a temporary playback file.
  Future<void> runAudition(String userText) async {
    if (_disposed || state.auditionRunning) {
      return;
    }
    final draft = state.draft;
    final voice = _voiceSnapshotForPreview();
    if (voice == null) {
      state = state.copyWith(auditionError: '请先选择克隆样本');
      return;
    }
    final snapshot = ConversationRoleSnapshot(
      roleId: draft.roleId ?? 'draft',
      name: draft.name.trim().isEmpty ? '试演角色' : draft.name.trim(),
      tagline: draft.tagline.trim(),
      directorPrompt: draft.directorPrompt.trim(),
      templateId: draft.templateId,
      revision: 1,
    );
    final generation = _generation;
    state = state.copyWith(
      auditionRunning: true,
      auditionError: null,
      auditionFailureKind: null,
      auditionVoiceFailureKind: null,
    );
    try {
      final pendingCloneBytes = draft.cloneBytes;
      final pendingCloneBase64 =
          pendingCloneBytes != null && pendingCloneBytes.isNotEmpty
          ? base64Encode(pendingCloneBytes)
          : null;
      final result = await _audition.run(
        space: space,
        role: snapshot,
        voice: voice,
        userText: userText,
        cloneSampleBase64: pendingCloneBase64,
      );
      if (_disposed || generation != _generation) {
        return;
      }
      if (result.segments.isEmpty) {
        state = state.copyWith(
          auditionRunning: false,
          auditionError: '试演没有返回内容',
        );
        return;
      }
      final playbacks = await _writeAuditionFiles(result.segments);
      if (_disposed || generation != _generation) {
        return;
      }
      state = state.copyWith(
        auditionRunning: false,
        auditionSegments: playbacks,
        clearPlayingSegmentIndex: true,
      );
    } on LlmException catch (error) {
      if (!_disposed && generation == _generation) {
        await _clearAuditionFiles();
        state = state.copyWith(
          auditionRunning: false,
          auditionSegments: const [],
          clearPlayingSegmentIndex: true,
          auditionError: error.safeMessage,
          auditionFailureKind: error.kind,
          auditionVoiceFailureKind: null,
        );
      }
    } on TtsException catch (error) {
      if (!_disposed && generation == _generation) {
        // Only the current operation may clear tracked files; a stale
        // audition must never delete files written by a newer run.
        await _clearAuditionFiles();
        state = state.copyWith(
          auditionRunning: false,
          auditionSegments: const [],
          clearPlayingSegmentIndex: true,
          auditionError: error.message,
          auditionFailureKind: null,
          auditionVoiceFailureKind: _mimoFailureKindForTts(error.kind),
        );
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        await _clearAuditionFiles();
        state = state.copyWith(
          auditionRunning: false,
          auditionSegments: const [],
          clearPlayingSegmentIndex: true,
          auditionError: '试演失败，请稍后重试',
          auditionFailureKind: null,
          auditionVoiceFailureKind: null,
        );
      }
    }
  }

  /// Replays one audition temp file through the audio output.
  Future<void> playAuditionSegment(int index) async {
    final segments = state.auditionSegments;
    if (index < 0 || index >= segments.length) {
      return;
    }
    state = state.copyWith(playingSegmentIndex: index);
    try {
      await _audioOutput.playFile(
        segments[index].path,
        speed: state.draft.style.playbackRate,
      );
    } catch (_) {
      state = state.copyWith(auditionError: '播放失败，请稍后重试');
    } finally {
      // Normal completion and playback failure both stop the 正在播放 marker;
      // a newer replay that already moved the marker must be left alone.
      if (state.playingSegmentIndex == index) {
        state = state.copyWith(clearPlayingSegmentIndex: true);
      }
    }
  }

  /// Validates and persists the draft. Returns null when validation or the
  /// repository rejected the draft; sessions are never modified.
  Future<ConversationRole?> save() async {
    if (state.saving) {
      return null;
    }
    final draft = state.draft;
    final validationError = _validationError(draft);
    if (validationError != null) {
      state = state.copyWith(saveError: validationError);
      return null;
    }
    state = state.copyWith(saving: true, saveError: null);
    final previousSampleAssetId = draft.sampleAssetId;
    String? newCloneAssetId;
    try {
      String? sampleAssetId = draft.sampleAssetId;
      if (draft.sourceKind == VoiceSourceKind.clone &&
          draft.cloneBytes != null &&
          draft.cloneBytes!.isNotEmpty) {
        newCloneAssetId = await _saveCloneAsset(draft);
        sampleAssetId = newCloneAssetId;
      }
      final role = await _persistDraft(draft, sampleAssetId);
      state = state.copyWith(
        saving: false,
        draft: state.draft.copyWith(
          roleId: role.id,
          sampleAssetId: sampleAssetId,
          clearClone: true,
        ),
      );
      // A replaced or detached clone sample is only garbage when no session or
      // other role still references it.
      final finalSampleAssetId = draft.sourceKind == VoiceSourceKind.clone
          ? sampleAssetId
          : null;
      if (previousSampleAssetId != null &&
          previousSampleAssetId != finalSampleAssetId) {
        await _deleteIfUnreferenced(previousSampleAssetId);
      }
      return role;
    } on Object catch (error) {
      // A draft rejected by the repository must not leave an orphaned clone
      // asset behind.
      await _deleteIfUnreferenced(newCloneAssetId);
      state = state.copyWith(
        saving: false,
        saveError: switch (error) {
          final TtsException tts => tts.message,
          final ArgumentError argumentError =>
            argumentError.message?.toString() ?? '保存失败，请检查输入',
          _ => '保存失败，请稍后重试',
        },
      );
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    unawaited(_safeStop());
    unawaited(_deleteTempFiles(List<File>.of(_auditionFiles)));
    _auditionFiles.clear();
    final preview = _previewFile;
    _previewFile = null;
    if (preview != null) {
      unawaited(_deleteTempFiles([preview]));
    }
    super.dispose();
  }

  String? _validationError(ConversationRoleDraft draft) {
    if (draft.templateId.trim().isEmpty) {
      return '请选择角色模板';
    }
    final validationError = _composer.validateRoleDraft(
      name: draft.name.trim(),
      tagline: draft.tagline.trim(),
      voiceDesignPrompt: draft.sourceKind == VoiceSourceKind.design
          ? draft.voiceDesignPrompt.trim()
          : 'preset',
      directorPrompt: draft.directorPrompt.trim(),
    );
    if (validationError != null) {
      return validationError;
    }
    switch (draft.sourceKind) {
      case VoiceSourceKind.presetCopy:
        final presetVoiceId = draft.presetVoiceId?.trim() ?? '';
        if (!systemVoicePresets.any(
          (preset) => preset.providerVoiceId == presetVoiceId,
        )) {
          return '请选择系统预设';
        }
      case VoiceSourceKind.design:
        break;
      case VoiceSourceKind.clone:
        final hasSavedSample = draft.sampleAssetId?.trim().isNotEmpty ?? false;
        final hasPendingSample =
            draft.cloneBytes != null &&
            draft.cloneBytes!.isNotEmpty &&
            draft.cloneMimeType != null &&
            draft.cloneFileName != null;
        if (!hasSavedSample && !hasPendingSample) {
          return '请选择 mp3 或 wav 克隆音频';
        }
    }
    return null;
  }

  Future<String> _saveCloneAsset(ConversationRoleDraft draft) async {
    final asset = await _assets.createCloneAsset(
      space: space,
      bytes: draft.cloneBytes!,
      mimeType: draft.cloneMimeType!,
      fileName: draft.cloneFileName!,
    );
    return asset.id;
  }

  Future<void> _deleteIfUnreferenced(String? assetId) async {
    if (assetId == null) {
      return;
    }
    try {
      await _assets.deleteIfUnreferenced(space, assetId);
    } catch (_) {
      // Cleanup is best-effort; the save error itself is reported first.
    }
  }

  Future<ConversationRole> _persistDraft(
    ConversationRoleDraft draft,
    String? sampleAssetId,
  ) {
    final repositoryDraft = role_repo.ConversationRoleDraft(
      name: draft.name.trim(),
      tagline: draft.tagline.trim(),
      templateId: draft.templateId.trim(),
      directorPrompt: draft.directorPrompt.trim(),
      directorFields: draft.directorFields,
      sourceKind: draft.sourceKind,
      presetVoiceId: draft.sourceKind == VoiceSourceKind.presetCopy
          ? draft.presetVoiceId
          : null,
      designPrompt: draft.sourceKind == VoiceSourceKind.design
          ? draft.voiceDesignPrompt.trim()
          : null,
      sampleAssetId: draft.sourceKind == VoiceSourceKind.clone
          ? sampleAssetId
          : null,
      style: draft.style,
    );
    final roleId = draft.roleId;
    if (roleId == null) {
      return _repository.createRole(space, repositoryDraft);
    }
    return _repository.updateRole(space, roleId, repositoryDraft);
  }

  VoiceSnapshot? _voiceSnapshotForPreview() {
    final draft = state.draft;
    final profileName = draft.name.trim().isEmpty ? '试听音色' : draft.name.trim();
    switch (draft.sourceKind) {
      case VoiceSourceKind.presetCopy:
        final presetVoiceId = draft.presetVoiceId?.trim();
        if (presetVoiceId == null || presetVoiceId.isEmpty) {
          return null;
        }
        return VoiceSnapshot(
          profileName: profileName,
          sourceKind: draft.sourceKind,
          presetVoiceId: presetVoiceId,
          style: draft.style,
        );
      case VoiceSourceKind.design:
        return VoiceSnapshot(
          profileName: profileName,
          sourceKind: draft.sourceKind,
          designPrompt: draft.voiceDesignPrompt.trim(),
          style: draft.style,
        );
      case VoiceSourceKind.clone:
        final sampleAssetId = draft.sampleAssetId?.trim();
        final hasPendingSample =
            draft.cloneBytes != null &&
            draft.cloneBytes!.isNotEmpty &&
            draft.cloneMimeType != null &&
            draft.cloneFileName != null;
        if (!hasPendingSample &&
            (sampleAssetId == null || sampleAssetId.isEmpty)) {
          return null;
        }
        return VoiceSnapshot(
          profileName: profileName,
          sourceKind: draft.sourceKind,
          sampleAssetId: hasPendingSample ? null : sampleAssetId,
          style: draft.style,
        );
    }
  }

  Future<void> _playPreview(Uint8List bytes, double speed) async {
    final previous = _previewFile;
    if (previous != null) {
      await _deleteTempFiles([previous]);
      _previewFile = null;
    }
    final file = File(
      p.join(
        _tempDirectory.path,
        'role-voice-preview-${_clock().microsecondsSinceEpoch}.mp3',
      ),
    );
    await file.writeAsBytes(bytes, flush: true);
    _previewFile = file;
    unawaited(
      _audioOutput.playFile(file.path, speed: speed).catchError((_) {}),
    );
  }

  Future<List<RoleAuditionSegmentPlayback>> _writeAuditionFiles(
    List<RoleAuditionSegment> segments,
  ) async {
    final previous = List<File>.of(_auditionFiles);
    _auditionFiles.clear();
    final stamp = _clock().microsecondsSinceEpoch;
    final playbacks = <RoleAuditionSegmentPlayback>[];
    final created = <File>[];
    try {
      for (var i = 0; i < segments.length; i++) {
        final file = File(
          p.join(_tempDirectory.path, 'role-audition-$stamp-$i.mp3'),
        );
        await file.writeAsBytes(segments[i].audioBytes, flush: true);
        created.add(file);
        _auditionFiles.add(file);
        playbacks.add(
          RoleAuditionSegmentPlayback(
            displayText: segments[i].displayText,
            path: file.path,
          ),
        );
      }
    } catch (_) {
      // A partial new batch must not leak files; the previous batch is cleared
      // as well because the playback list that referenced it is gone.
      _auditionFiles.clear();
      await _deleteTempFiles(created);
      await _deleteTempFiles(previous);
      rethrow;
    }
    // The previous player may still hold a file briefly; deletion is
    // best-effort so a rerun is never blocked by old temp files.
    await _deleteTempFiles(previous);
    return List<RoleAuditionSegmentPlayback>.unmodifiable(playbacks);
  }

  void _resetPlaybackState() {
    _generation++;
    unawaited(_safeStop());
    final files = List<File>.of(_auditionFiles);
    _auditionFiles.clear();
    unawaited(_deleteTempFiles(files));
    final preview = _previewFile;
    _previewFile = null;
    if (preview != null) {
      unawaited(_deleteTempFiles([preview]));
    }
  }

  Future<void> _safeStop() async {
    try {
      await _audioOutput.stop();
    } catch (_) {
      // Stopping before replacing audio is best-effort.
    }
  }

  /// Deletes every currently tracked audition temp file.
  Future<void> _clearAuditionFiles() async {
    final files = List<File>.of(_auditionFiles);
    _auditionFiles.clear();
    await _deleteTempFiles(files);
  }

  Future<void> _deleteTempFiles(List<File> files) async {
    for (final file in files) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // The player may still hold the file briefly.
      }
    }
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
