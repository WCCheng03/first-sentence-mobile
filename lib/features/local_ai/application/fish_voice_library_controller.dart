import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/state/app_data_change.dart';
import '../data/fish_tts_key_store.dart';
import '../data/fish_voice_repository.dart';
import '../domain/fish_voice.dart';
import '../domain/space_id.dart';

const Object _unset = Object();

class FishVoiceLibraryState {
  const FishVoiceLibraryState({
    this.loading = true,
    this.busy = false,
    this.keyConfigured = false,
    this.voices = const [],
    this.errorMessage,
  });

  final bool loading;
  final bool busy;
  final bool keyConfigured;
  final List<FishVoice> voices;
  final String? errorMessage;

  FishVoiceLibraryState copyWith({
    bool? loading,
    bool? busy,
    bool? keyConfigured,
    List<FishVoice>? voices,
    Object? errorMessage = _unset,
  }) {
    return FishVoiceLibraryState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      keyConfigured: keyConfigured ?? this.keyConfigured,
      voices: voices ?? this.voices,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
    );
  }
}

/// Owns the Fish voice list and all user-facing CRUD state for one space.
class FishVoiceLibraryController extends StateNotifier<FishVoiceLibraryState> {
  FishVoiceLibraryController({
    required this._space,
    required this._repository,
    required this._keyStore,
    AppDataChangeBus? bus,
  }) : _bus = bus ?? AppDataChangeBus.instance,
       super(const FishVoiceLibraryState());

  static const String _loadFailedMessage = '读取 Fish 声音库失败，请重试';
  static const String _createFailedMessage = '添加 Fish 声音失败，请重试';
  static const String _renameFailedMessage = '重命名 Fish 声音失败，请重试';
  static const String _deleteFailedMessage = '删除 Fish 声音失败，请重试';

  final SpaceId _space;
  final FishVoiceRepository _repository;
  final FishTtsKeyStore _keyStore;
  final AppDataChangeBus _bus;

  bool _operationInFlight = false;
  bool _disposed = false;

  Future<void> load() async {
    if (_disposed || _operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: true, busy: false, errorMessage: null);
    try {
      final voices = await _repository.listVoices(_space);
      final keyConfigured = await _keyStore.hasKey(_space);
      if (_disposed) {
        return;
      }
      state = state.copyWith(
        loading: false,
        busy: false,
        keyConfigured: keyConfigured,
        voices: List.unmodifiable(voices),
        errorMessage: null,
      );
    } catch (_) {
      if (_disposed) {
        return;
      }
      state = state.copyWith(
        loading: false,
        busy: false,
        errorMessage: _loadFailedMessage,
      );
    } finally {
      _operationInFlight = false;
    }
  }

  Future<FishVoice?> create({
    required String name,
    required String referenceId,
  }) async {
    if (_disposed || _operationInFlight) {
      return null;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, errorMessage: null);
    try {
      final created = await _repository.createVoice(
        space: _space,
        name: name,
        referenceId: referenceId,
      );
      _bus.notify();
      if (_disposed) {
        return null;
      }
      state = state.copyWith(
        busy: false,
        voices: _withUpdatedVoice(created),
        errorMessage: null,
      );
      return created;
    } on FishVoiceException catch (error) {
      _setOperationError(error.message);
      return null;
    } catch (_) {
      _setOperationError(_createFailedMessage);
      return null;
    } finally {
      _operationInFlight = false;
    }
  }

  Future<bool> rename({required String voiceId, required String name}) async {
    if (_disposed || _operationInFlight) {
      return false;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, errorMessage: null);
    try {
      final renamed = await _repository.renameVoice(
        space: _space,
        voiceId: voiceId,
        name: name,
      );
      _bus.notify();
      if (_disposed) {
        return false;
      }
      state = state.copyWith(
        busy: false,
        voices: _withUpdatedVoice(renamed),
        errorMessage: null,
      );
      return true;
    } on FishVoiceException catch (error) {
      _setOperationError(error.message);
      return false;
    } catch (_) {
      _setOperationError(_renameFailedMessage);
      return false;
    } finally {
      _operationInFlight = false;
    }
  }

  Future<bool> delete(String voiceId) async {
    if (_disposed || _operationInFlight) {
      return false;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, errorMessage: null);
    try {
      await _repository.deleteVoice(space: _space, voiceId: voiceId);
      _bus.notify();
      if (_disposed) {
        return false;
      }
      state = state.copyWith(
        busy: false,
        voices: List.unmodifiable(
          state.voices.where((voice) => voice.id != voiceId),
        ),
        errorMessage: null,
      );
      return true;
    } on FishVoiceException catch (error) {
      _setOperationError(error.message);
      return false;
    } catch (_) {
      _setOperationError(_deleteFailedMessage);
      return false;
    } finally {
      _operationInFlight = false;
    }
  }

  void clearError() {
    if (_disposed || state.errorMessage == null) {
      return;
    }
    state = state.copyWith(errorMessage: null);
  }

  List<FishVoice> _withUpdatedVoice(FishVoice updated) {
    final remaining = state.voices.where((voice) => voice.id != updated.id);
    return List.unmodifiable([updated, ...remaining]);
  }

  void _setOperationError(String message) {
    if (_disposed) {
      return;
    }
    state = state.copyWith(loading: false, busy: false, errorMessage: message);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
