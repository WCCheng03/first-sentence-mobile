import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_library_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

final class _LibraryFixture {
  _LibraryFixture({
    required this.db,
    required this.roles,
    required this.controller,
  });

  static Future<_LibraryFixture> create({
    ConversationRoleRepository Function(app_db.AppDatabase db)? rolesBuilder,
  }) async {
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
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
    final controller = ConversationRoleLibraryController(
      space: SpaceId.guest(),
      roles: roles,
    );
    return _LibraryFixture(db: db, roles: roles, controller: controller);
  }

  final app_db.AppDatabase db;
  final ConversationRoleRepository roles;
  final ConversationRoleLibraryController controller;

  Future<void> close() async {
    controller.dispose();
    await db.close();
  }
}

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

ConversationRoleDraft _roleDraft(String name) {
  return ConversationRoleDraft(
    name: name,
    tagline: '温柔、慢一点',
    templateId: 'patient_tutor',
    directorPrompt:
        '【角色】\n$name\n你是一位耐心的语言练习伙伴。\n\n'
        '【表达方式】\n先回应，再给一个短提示。',
    directorFields: const DirectorFields(
      identity: '耐心的语言练习伙伴',
      expressionStyle: '先回应，再给一个短提示',
    ),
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
