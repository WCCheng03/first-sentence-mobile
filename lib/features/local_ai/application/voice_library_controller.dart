import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/state/app_data_change.dart';
import '../data/local_voice_repository.dart';
import '../data/voice_asset_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/voice_preset_catalog.dart';

class VoiceLibraryState {
  const VoiceLibraryState({
    this.loading = true,
    this.profiles = const [],
    this.selection = const VoiceSelection.preset(defaultSystemVoiceId),
    this.errorMessage,
  });

  final bool loading;
  final List<VoiceProfile> profiles;
  final VoiceSelection selection;
  final String? errorMessage;

  VoiceLibraryState copyWith({
    bool? loading,
    List<VoiceProfile>? profiles,
    VoiceSelection? selection,
    String? errorMessage,
  }) {
    return VoiceLibraryState(
      loading: loading ?? this.loading,
      profiles: profiles ?? this.profiles,
      selection: selection ?? this.selection,
      errorMessage: errorMessage,
    );
  }
}

class VoiceLibraryController extends StateNotifier<VoiceLibraryState> {
  VoiceLibraryController({
    required this.space,
    required this._repository,
    this._assets,
    AppDataChangeBus? bus,
  }) : _bus = bus ?? AppDataChangeBus.instance,
       super(const VoiceLibraryState());

  final SpaceId space;
  final LocalVoiceRepository _repository;
  final VoiceAssetRepository? _assets;
  final AppDataChangeBus _bus;

  Future<void> load() async {
    state = state.copyWith(loading: true);
    try {
      await _repository.ensureDefaultSelection(space);
      final profiles = await _repository.listProfiles(space);
      final selection = await _repository.getSelection(space);
      state = state.copyWith(
        loading: false,
        profiles: profiles,
        selection: selection,
      );
    } catch (_) {
      state = state.copyWith(loading: false, errorMessage: '读取声音库失败，请重试');
    }
  }

  Future<void> setDefault(VoiceSelection selection) async {
    try {
      switch (selection.kind) {
        case VoiceSelectionKind.preset:
          final presetVoiceId = selection.presetVoiceId;
          if (presetVoiceId == null) {
            throw ArgumentError.value(
              selection,
              'selection',
              'preset voice selection requires a preset id',
            );
          }
          await _repository.enablePreset(space, presetVoiceId);
        case VoiceSelectionKind.custom:
          final profileId = selection.profileId;
          if (profileId == null) {
            throw ArgumentError.value(
              selection,
              'selection',
              'custom voice selection requires a profile id',
            );
          }
          await _repository.enableProfile(space, profileId);
      }
      await _repository.ensureDefaultSelection(space);
      state = state.copyWith(
        loading: false,
        selection: await _repository.getSelection(space),
        errorMessage: null,
      );
      _bus.notify();
    } on ArgumentError catch (error) {
      await _repairAfterFailedDefault(
        error.message?.toString() ?? '设置默认声音失败，请重试',
      );
    } catch (_) {
      await _repairAfterFailedDefault('设置默认声音失败，请重试');
    }
  }

  Future<void> deleteProfile(String profileId) async {
    try {
      final deletion = await _repository.deleteProfile(space, profileId);
      final orphanedSampleAssetId = deletion.orphanedSampleAssetId;
      if (orphanedSampleAssetId != null) {
        try {
          await _assets?.deleteIfUnreferenced(space, orphanedSampleAssetId);
        } catch (_) {
          // The profile is already deleted; startup cleanup can retry the file.
        }
      }
    } on ArgumentError catch (error) {
      await _repairAfterFailedDefault(
        error.message?.toString() ?? '删除声音失败，请重试',
      );
      return;
    } catch (_) {
      await _repairAfterFailedDefault('删除声音失败，请重试');
      return;
    }

    await _repairDefaultSelection();
    final remaining = state.profiles
        .where((profile) => profile.id != profileId)
        .toList(growable: false);
    state = state.copyWith(loading: false, profiles: remaining);
    _bus.notify();

    try {
      final selection = await _repository.getSelection(space);
      final profiles = await _repository.listProfiles(space);
      state = state.copyWith(
        profiles: profiles,
        selection: selection,
        errorMessage: null,
      );
    } catch (_) {
      // Keep the optimistic deletion; the next load reconciles the list.
    }
  }

  Future<void> _repairAfterFailedDefault(String errorMessage) async {
    await _repairDefaultSelection();
    state = state.copyWith(loading: false, errorMessage: errorMessage);
  }

  Future<void> _repairDefaultSelection() async {
    try {
      await _repository.ensureDefaultSelection(space);
      final selection = await _repository.getSelection(space);
      state = state.copyWith(selection: selection);
    } catch (_) {
      // The caller still reports its operation error.
    }
  }
}
