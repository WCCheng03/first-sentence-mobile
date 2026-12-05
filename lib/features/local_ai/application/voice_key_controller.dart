// ignore_for_file: prefer_initializing_formals

import 'package:flutter_riverpod/flutter_riverpod.dart';

enum VoiceKeyAvailability { loading, ready, missing, unreadable }

class VoiceKeyState {
  const VoiceKeyState({
    this.availability = VoiceKeyAvailability.loading,
    this.busy = false,
    this.errorMessage,
  });

  final VoiceKeyAvailability availability;
  final bool busy;
  final String? errorMessage;

  bool get usable => availability == VoiceKeyAvailability.ready && !busy;

  VoiceKeyState copyWith({
    VoiceKeyAvailability? availability,
    bool? busy,
    Object? errorMessage = _unset,
  }) {
    return VoiceKeyState(
      availability: availability ?? this.availability,
      busy: busy ?? this.busy,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
    );
  }
}

const Object _unset = Object();

typedef VoiceKeyHasReader = Future<bool> Function();
typedef VoiceKeyValueReader = Future<String?> Function();
typedef VoiceKeyWriter = Future<void> Function(String key);
typedef VoiceKeyClearer = Future<void> Function();

/// Shared, secret-safe state for one voice provider's API key.
///
/// The controller never retains the key value after an operation completes.
class VoiceKeyController extends StateNotifier<VoiceKeyState> {
  VoiceKeyController({
    required VoiceKeyHasReader hasKey,
    required VoiceKeyValueReader readKey,
    required VoiceKeyWriter writeKey,
    required VoiceKeyClearer clearKey,
  }) : _hasKey = hasKey,
       _readKey = readKey,
       _writeKey = writeKey,
       _clearKey = clearKey,
       super(const VoiceKeyState());

  static const String readableFailedMessage = '读取语音 Key 失败，请重试';
  static const String emptyKeyMessage = '请输入语音 API Key';
  static const String saveFailedMessage = '保存语音 Key 失败，请重试';
  static const String clearFailedMessage = '清除语音 Key 失败，请重试';

  final VoiceKeyHasReader _hasKey;
  final VoiceKeyValueReader _readKey;
  final VoiceKeyWriter _writeKey;
  final VoiceKeyClearer _clearKey;

  Future<void> load() async {
    if (state.busy) {
      return;
    }
    state = state.copyWith(
      availability: VoiceKeyAvailability.loading,
      errorMessage: null,
    );
    try {
      final hasKey = await _hasKey();
      state = VoiceKeyState(
        availability: hasKey
            ? VoiceKeyAvailability.ready
            : VoiceKeyAvailability.missing,
      );
    } catch (_) {
      state = const VoiceKeyState(
        availability: VoiceKeyAvailability.unreadable,
        errorMessage: readableFailedMessage,
      );
    }
  }

  Future<bool> save(String key) async {
    if (state.busy) {
      return false;
    }
    final normalized = key.trim();
    if (normalized.isEmpty) {
      state = state.copyWith(busy: false, errorMessage: emptyKeyMessage);
      return false;
    }

    state = state.copyWith(busy: true, errorMessage: null);
    try {
      await _writeKey(normalized);
      final hasKey = await _hasKey();
      state = VoiceKeyState(
        availability: hasKey
            ? VoiceKeyAvailability.ready
            : VoiceKeyAvailability.missing,
      );
      return hasKey;
    } catch (_) {
      state = state.copyWith(busy: false, errorMessage: saveFailedMessage);
      return false;
    }
  }

  Future<bool> clear() async {
    if (state.busy) {
      return false;
    }
    state = state.copyWith(busy: true, errorMessage: null);
    try {
      await _clearKey();
      final hasKey = await _hasKey();
      state = VoiceKeyState(
        availability: hasKey
            ? VoiceKeyAvailability.ready
            : VoiceKeyAvailability.missing,
      );
      return !hasKey;
    } catch (_) {
      state = state.copyWith(busy: false, errorMessage: clearFailedMessage);
      return false;
    }
  }

  Future<String?> readForReveal() => _readKey();
}
