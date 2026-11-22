import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/conversation_role_repository.dart';
import '../data/voice_asset_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/space_id.dart';

class ConversationRoleLibraryState {
  const ConversationRoleLibraryState({
    this.loading = true,
    this.roles = const [],
    this.defaultRole,
    this.errorMessage,
  });

  final bool loading;
  final List<ConversationRole> roles;
  final ConversationRole? defaultRole;
  final String? errorMessage;

  ConversationRoleLibraryState copyWith({
    bool? loading,
    List<ConversationRole>? roles,
    ConversationRole? defaultRole,
    String? errorMessage,
  }) {
    return ConversationRoleLibraryState(
      loading: loading ?? this.loading,
      roles: roles ?? this.roles,
      defaultRole: defaultRole ?? this.defaultRole,
      errorMessage: errorMessage,
    );
  }
}

/// Keeps the role list, the guaranteed default role, and the deletion cleanup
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

  /// Repairs or creates the default role first, then reads the list and the
  /// current default.
  Future<void> load() async {
    state = state.copyWith(loading: true);
    try {
      await _roles.ensureDefaultRole(space);
      state = state.copyWith(
        loading: false,
        roles: await _roles.listRoles(space),
        defaultRole: await _roles.getDefaultRole(space),
      );
    } catch (_) {
      state = state.copyWith(loading: false, errorMessage: '读取对话角色失败，请重试');
    }
  }

  Future<void> setDefault(String roleId) async {
    try {
      await _roles.setDefaultRole(space, roleId);
      await _refresh();
    } catch (_) {
      state = state.copyWith(errorMessage: '设置默认角色失败，请重试');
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

    // Remove the deleted role immediately and adopt the repository-provided
    // replacement default, so it can never stay visible after a refresh error.
    await _applyDeletion(deletion);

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
      state = state.copyWith(
        roles: await _roles.listRoles(space),
        defaultRole: await _roles.getDefaultRole(space),
      );
    } catch (_) {
      // Keep the optimistic deletion state; the next load reconciles it.
    }
  }

  Future<void> _applyDeletion(RoleDeletion deletion) async {
    final remaining = state.roles
        .where((role) => role.id != deletion.roleId)
        .toList();
    var defaultRole = state.defaultRole;
    if (defaultRole != null && defaultRole.id == deletion.roleId) {
      defaultRole = await _resolveReplacement(
        deletion.replacementDefaultRoleId,
        remaining,
      );
    }
    remaining.sort(_compareRolesForList);
    state = state.copyWith(
      roles: List.unmodifiable(remaining),
      defaultRole: defaultRole,
    );
  }

  /// Resolves the replacement default for a fallback state without the deleted
  /// role. The repository read is best-effort: if it fails, the fallback keeps
  /// the visible default among the remaining roles instead of the deleted one.
  Future<ConversationRole?> _resolveReplacement(
    String? replacementId,
    List<ConversationRole> remaining,
  ) async {
    if (replacementId != null) {
      ConversationRole? replacement;
      try {
        replacement = await _roles.getRole(space, replacementId);
      } catch (_) {
        replacement = null;
      }
      if (replacement != null) {
        if (!remaining.any((role) => role.id == replacement!.id)) {
          remaining.add(replacement);
        }
        return replacement;
      }
      for (final role in remaining) {
        if (role.id == replacementId) {
          return role;
        }
      }
    }
    return remaining.isEmpty ? null : remaining.first;
  }

  static int _compareRolesForList(ConversationRole a, ConversationRole b) {
    final byUpdatedAt = b.updatedAt.compareTo(a.updatedAt);
    if (byUpdatedAt != 0) {
      return byUpdatedAt;
    }
    return a.id.compareTo(b.id);
  }

  Future<void> _refresh() async {
    state = state.copyWith(
      roles: await _roles.listRoles(space),
      defaultRole: await _roles.getDefaultRole(space),
    );
  }
}
