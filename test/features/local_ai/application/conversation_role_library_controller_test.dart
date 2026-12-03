import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_library_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

final class _LibraryFixture {
  _LibraryFixture({
    required this.root,
    required this.db,
    required this.roles,
    required this.assets,
    required this.controller,
    required this.sessions,
  });

  static Future<_LibraryFixture> create({
    ConversationRoleRepository Function(app_db.AppDatabase db)? rolesBuilder,
    VoiceAssetRepository Function(
      app_db.AppDatabase db,
      LocalAiFileStore files,
    )?
    assetsBuilder,
  }) async {
    final root = await Directory.systemTemp.createTemp('role-library-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    var now = DateTime.utc(2026, 10, 26, 12);
    final roles =
        rolesBuilder?.call(db) ??
        ConversationRoleRepository(
          db,
          clock: () {
            final value = now;
            now = now.add(const Duration(seconds: 1));
            return value;
          },
        );
    final assets =
        assetsBuilder?.call(db, files) ?? VoiceAssetRepository(db, files);
    final controller = ConversationRoleLibraryController(
      space: SpaceId.guest(),
      roles: roles,
      assets: assets,
    );
    return _LibraryFixture(
      root: root,
      db: db,
      roles: roles,
      assets: assets,
      controller: controller,
      sessions: LocalSessionRepository(db, files, assets),
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final ConversationRoleRepository roles;
  final VoiceAssetRepository assets;
  final ConversationRoleLibraryController controller;
  final LocalSessionRepository sessions;

  Future<void> close() async {
    controller.dispose();
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

/// Asset repository whose cleanup always fails, simulating a transient
/// database error inside [VoiceAssetRepository.deleteIfUnreferenced].
final class _FailingCleanupAssets extends VoiceAssetRepository {
  _FailingCleanupAssets(super.db, super.files);

  int cleanupCalls = 0;

  @override
  Future<void> deleteIfUnreferenced(SpaceId space, String assetId) async {
    cleanupCalls++;
    throw StateError('cleanup boom');
  }
}

/// Role repository whose list read fails after the first call, simulating a
/// transient read error between deletion and the refresh.
final class _FlakyListRolesRepository extends ConversationRoleRepository {
  _FlakyListRolesRepository(super.db, {super.clock});

  int listCalls = 0;

  @override
  Future<List<ConversationRole>> listRoles(SpaceId space) async {
    listCalls++;
    if (listCalls > 2) {
      throw StateError('list boom');
    }
    return super.listRoles(space);
  }
}

ConversationRoleDraft _roleDraft(
  String name, {
  VoiceSourceKind sourceKind = VoiceSourceKind.design,
  String? sampleAssetId,
}) {
  return ConversationRoleDraft(
    name: name,
    tagline: '温柔、慢一点',
    templateId: 'patient_tutor',
    directorPrompt:
        '【角色】\n$name\n你是一位耐心的语言练习伙伴。\n\n'
        '【说话习惯】\n先回应，再给一个短提示。\n\n'
        '【表演】\n语速自然，停顿放松。\n\n'
        '【语言练习】\n用目标语言交流。',
    directorFields: const DirectorFields(
      identity: '耐心的语言练习伙伴',
      speechHabits: '先回应，再给一个短提示',
      performance: '语速自然，停顿放松',
      languagePractice: '用目标语言交流',
    ),
    sourceKind: sourceKind,
    designPrompt: sourceKind == VoiceSourceKind.design ? '清晰自然的测试音色' : null,
    sampleAssetId: sampleAssetId,
    style: const VoiceStyle(),
  );
}

Future<VoiceAsset> _createCloneAsset(VoiceAssetRepository assets) {
  return assets.createCloneAsset(
    space: SpaceId.guest(),
    bytes: Uint8List.fromList(List<int>.generate(16, (i) => i)),
    mimeType: 'audio/wav',
    fileName: 'sample.wav',
  );
}

void main() {
  test('load creates one role when the library is empty', () async {
    final fixture = await _LibraryFixture.create();
    addTearDown(fixture.close);

    expect(fixture.controller.state.loading, isTrue);

    await fixture.controller.load();

    expect(fixture.controller.state.loading, isFalse);
    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(1));
    expect(fixture.controller.state.roles.single.name, isNotEmpty);
  });

  test('load preserves the stored compatibility default', () async {
    final fixture = await _LibraryFixture.create();
    addTearDown(fixture.close);

    final first = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('严格面试官'),
    );
    await fixture.roles.createRole(SpaceId.guest(), _roleDraft('故事讲述者'));
    await fixture.roles.setDefaultRole(SpaceId.guest(), first.id);

    await fixture.controller.load();

    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(2));
    final setting = await fixture.db
        .select(fixture.db.conversationRoleSettings)
        .getSingle();
    expect(setting.defaultRoleId, first.id);
  });

  test('delete removes a role and keeps the remaining role', () async {
    final fixture = await _LibraryFixture.create();
    addTearDown(fixture.close);

    await fixture.controller.load();
    final deletedRoleId = fixture.controller.state.roles.single.id;
    final remaining = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('故事讲述者'),
    );
    await fixture.controller.load();

    await fixture.controller.delete(deletedRoleId);

    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(1));
    expect(fixture.controller.state.roles.single.id, remaining.id);
  });

  test('delete cleans up the orphaned clone sample', () async {
    final fixture = await _LibraryFixture.create();
    addTearDown(fixture.close);

    await fixture.controller.load();
    final asset = await _createCloneAsset(fixture.assets);
    final cloneRole = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft(
        '克隆角色',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
      ),
    );
    await fixture.controller.load();

    await fixture.controller.delete(cloneRole.id);

    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(1));
    expect(
      fixture.controller.state.roles.map((role) => role.id),
      isNot(contains(cloneRole.id)),
    );
    expect(
      await fixture.assets.readCloneSample(SpaceId.guest(), asset.id),
      isNull,
    );
  });

  test('session-referenced clone sample survives role deletion', () async {
    final fixture = await _LibraryFixture.create();
    addTearDown(fixture.close);

    await fixture.controller.load();
    final asset = await _createCloneAsset(fixture.assets);
    final cloneRole = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft(
        '克隆角色',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
      ),
    );
    final resolution = await fixture.roles.resolveRole(
      SpaceId.guest(),
      cloneRole.id,
    );
    await fixture.sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      autoPlay: false,
    );
    await fixture.controller.load();

    await fixture.controller.delete(cloneRole.id);

    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(1));
    expect(
      fixture.controller.state.roles.map((role) => role.id),
      isNot(contains(cloneRole.id)),
    );
    expect(
      await fixture.assets.readCloneSample(SpaceId.guest(), asset.id),
      isNotNull,
    );
  });

  test('asset cleanup failure does not fail the role deletion', () async {
    final fixture = await _LibraryFixture.create(
      assetsBuilder: (db, files) => _FailingCleanupAssets(db, files),
    );
    addTearDown(fixture.close);

    await fixture.controller.load();
    final asset = await _createCloneAsset(fixture.assets);
    final cloneRole = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft(
        '克隆角色',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
      ),
    );
    await fixture.controller.load();

    await fixture.controller.delete(cloneRole.id);

    expect((fixture.assets as _FailingCleanupAssets).cleanupCalls, 1);
    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(1));
    expect(
      fixture.controller.state.roles.map((role) => role.id),
      isNot(contains(cloneRole.id)),
    );
    // Cleanup failed, so the sample stays deferred for a later sweep.
    expect(
      await fixture.assets.readCloneSample(SpaceId.guest(), asset.id),
      isNotNull,
    );
  });

  test('refresh failure after deletion keeps the role removed', () async {
    final fixture = await _LibraryFixture.create(
      rolesBuilder: (db) => _FlakyListRolesRepository(
        db,
        clock: () => DateTime.utc(2026, 10, 26, 12),
      ),
    );
    addTearDown(fixture.close);

    await fixture.controller.load();
    final first = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('第一角色'),
    );
    final second = await fixture.roles.createRole(
      SpaceId.guest(),
      _roleDraft('故事讲述者'),
    );
    await fixture.controller.load();

    await fixture.controller.delete(first.id);

    expect(fixture.controller.state.errorMessage, isNull);
    expect(fixture.controller.state.roles, hasLength(2));
    expect(
      fixture.controller.state.roles.map((role) => role.id),
      contains(second.id),
    );
    expect(
      fixture.controller.state.roles.map((role) => role.id),
      isNot(contains(first.id)),
    );
    expect(await fixture.roles.getRole(SpaceId.guest(), first.id), isNull);
  });

  test('delete reports an error when the last role is removed', () async {
    final fixture = await _LibraryFixture.create();
    addTearDown(fixture.close);

    await fixture.controller.load();
    final roleId = fixture.controller.state.roles.single.id;

    await fixture.controller.delete(roleId);

    expect(fixture.controller.state.errorMessage, '至少保留一个对话角色');
    expect(fixture.controller.state.roles, hasLength(1));
    expect(fixture.controller.state.roles.single.id, roleId);
  });
}
