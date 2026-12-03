import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/conversation_role_repository.dart';
import '../data/voice_asset_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/space_id.dart';

class ConversationRoleLibraryState {
  const ConversationRoleLibraryState({
    this.loading = true,
    this.roles = const [],
    this.errorMessage,
  });

  final bool loading;
  final List<ConversationRole> roles;
  final String? errorMessage;

  ConversationRoleLibraryState copyWith({
    bool? loading,
    List<ConversationRole>? roles,
    String? errorMessage,
  }) {
    return ConversationRoleLibraryState(
      loading: loading ?? this.loading,
      roles: roles ?? this.roles,
      errorMessage: errorMessage,
    );
  }
}

/// Keeps the role list, the one-role invariant, and deletion cleanup
/// behind one controller so the library screen never touches repositories.
class ConversationRoleLibraryController
    extends StateNotifier<ConversationRoleLibraryState> {
  ConversationRoleLibraryController({
    required this.space,
    required this._roles,
    required this._assets,
  }) : super(const ConversationRoleLibraryState());

  final SpaceId space;
  final ConversationRoleRepository _roles;
  final VoiceAssetRepository _assets;

  /// Creates a starter role only when the space has no roles, then reads the
  /// list without consulting the legacy default-role setting.
  Future<void> load() async {
    state = state.copyWith(loading: true);
    try {
      await _roles.ensureAtLeastOneRole(space);
      state = state.copyWith(
        loading: false,
        roles: await _roles.listRoles(space),
      );
    } catch (_) {
      state = state.copyWith(loading: false, errorMessage: '读取对话角色失败，请重试');
    }
  }

  /// Deletes the role and removes its clone sample when nothing references it.
  ///
  /// Repository deletion and UI refresh are separated from asset cleanup: once
  /// [ConversationRoleRepository.deleteRole] succeeds the role is gone, so the
  /// state must reflect that even when cleanup or the refresh read fails.
  Future<void> delete(String roleId) async {
    final RoleDeletion deletion;
    try {
      deletion = await _roles.deleteRole(space, roleId);
    } catch (error) {
      state = state.copyWith(
        errorMessage: error is ArgumentError
            ? error.message?.toString() ?? '删除角色失败，请重试'
            : '删除角色失败，请重试',
      );
      return;
    }

    // Remove the deleted role immediately so it cannot stay visible after a
    // refresh error.
    _applyDeletion(deletion);

    // Asset cleanup is best-effort: a failure leaves the sample for a later
    // startup sweep instead of reporting the role deletion as failed.
    final assetId = deletion.orphanedSampleAssetId;
    if (assetId != null) {
      try {
        await _assets.deleteIfUnreferenced(space, assetId);
      } catch (_) {
        // Deferred cleanup; the next load or startup can retry it.
      }
    }

    try {
      state = state.copyWith(roles: await _roles.listRoles(space));
    } catch (_) {
      // Keep the optimistic deletion state; the next load reconciles it.
    }
  }

  void _applyDeletion(RoleDeletion deletion) {
    final remaining = state.roles
        .where((role) => role.id != deletion.roleId)
        .toList();
    state = state.copyWith(roles: List.unmodifiable(remaining));
  }
}
