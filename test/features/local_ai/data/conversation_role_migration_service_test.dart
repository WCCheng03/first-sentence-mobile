import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/legacy_local_space_migration.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

final class _MigrationFixture {
  _MigrationFixture()
    : db = app_db.AppDatabase.forTesting(NativeDatabase.memory()) {
    roles = ConversationRoleRepository(db, clock: clock);
    service = ConversationRoleMigrationService(
      database: db,
      roles: roles,
      clock: clock,
    );
  }

  final app_db.AppDatabase db;
  late final ConversationRoleRepository roles;
  late final ConversationRoleMigrationService service;
  DateTime _next = DateTime.utc(2026, 10, 26, 12);

  DateTime clock() {
    final value = _next;
    _next = _next.add(const Duration(seconds: 1));
    return value;
  }

  Future<void> close() => db.close();
}

Future<void> _seedLegacyRole(
  _MigrationFixture fixture, {
  required SpaceId space,
  String id = 'legacy-role-1',
  String name = '老师',
}) async {
  final now = fixture.clock();
  await fixture.db
      .into(fixture.db.conversationRoles)
      .insert(
        app_db.ConversationRolesCompanion.insert(
          id: id,
          spaceId: space.value,
          name: name,
          tagline: const Value(''),
          templateId: 'legacy_voice',
          directorPrompt: '',
          directorFieldsJson: const Value('{}'),
          revision: const Value(1),
          sourceKind: VoiceSourceKind.design.name,
          designPrompt: const Value('温暖、清晰的声音'),
          playbackRate: const Value(0.95),
          pace: const Value('slow'),
          emotion: const Value('温柔'),
          accent: const Value('自然口音'),
          role: const Value('老师'),
          customInstruction: const Value('句尾轻'),
          createdAt: now,
          updatedAt: now,
        ),
      );
}

Future<app_db.SyncStateData?> _migrationMarker(_MigrationFixture fixture) {
  return (fixture.db.select(fixture.db.syncState)..where(
        (table) =>
            table.key.equals(ConversationRoleMigrationService.migrationKey),
      ))
      .getSingleOrNull();
}

void main() {
  late _MigrationFixture fixture;
  late SpaceId space;

  setUp(() {
    fixture = _MigrationFixture();
    space = SpaceId.guest();
  });

  tearDown(() => fixture.close());

  test(
    'repairs only text fields and selects the legacy role by default',
    () async {
      await _seedLegacyRole(fixture, space: space);

      await fixture.service.run(space);

      final role = await fixture.roles.getRole(space, 'legacy-role-1');
      expect(role, isNotNull);
      expect(role!.templateId, 'legacy_voice');
      expect(role.directorPrompt, contains('【角色】'));
      expect(role.directorPrompt, contains('【纠错方式】'));
      expect(role.directorPrompt, isNot(contains('句尾轻')));
      final template = conversationRoleTemplateById('patient_tutor')!;
      expect(role.directorFields.identity, template.identity);
      expect(role.tagline, '学习搭子 · 轻松平常');
      expect((await fixture.roles.getDefaultRole(space))!.id, role.id);
      expect((await _migrationMarker(fixture))?.value, 'true');
      expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
      expect(await fixture.db.select(fixture.db.voiceSettings).get(), isEmpty);

      final revision = role.revision;
      await fixture.service.run(space);

      expect(await fixture.roles.listRoles(space), hasLength(1));
      expect(
        (await fixture.roles.getRole(space, 'legacy-role-1'))!.revision,
        revision,
      );
    },
  );

  test('legacy-space move preserves the selected text role', () async {
    final root = await Directory.systemTemp.createTemp(
      'conversation-role-cross-migration-',
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final files = LocalAiFileStore(root);
    final legacySpace = SpaceId.forUser(7);
    await _seedLegacyRole(
      fixture,
      space: legacySpace,
      id: 'legacy-role-7',
      name: '旧老师',
    );
    await fixture.db
        .into(fixture.db.conversationRoleSettings)
        .insert(
          app_db.ConversationRoleSettingsCompanion.insert(
            spaceId: legacySpace.value,
            defaultRoleId: const Value('legacy-role-7'),
            updatedAt: fixture.clock(),
          ),
        );

    await LegacyLocalSpaceMigration(db: fixture.db, files: files).run();

    expect(
      (await fixture.roles.getRole(space, 'legacy-role-7'))?.spaceId,
      space,
    );
    await fixture.service.run(space);

    final role = await fixture.roles.getRole(space, 'legacy-role-7');
    expect(role, isNotNull);
    expect(role!.id, 'legacy-role-7');
    expect(role.name, '旧老师');
    expect((await fixture.roles.getDefaultRole(space))!.id, role.id);
    final settings = await fixture.db
        .select(fixture.db.conversationRoleSettings)
        .get();
    expect(settings, hasLength(1));
    expect(settings.single.spaceId, space.value);
    expect(settings.single.defaultRoleId, role.id);
  });

  test('creates a text-only default role when no role exists', () async {
    await fixture.service.run(space);

    final roles = await fixture.roles.listRoles(space);
    expect(roles, hasLength(1));
    final role = roles.single;
    expect(role.name, '默认语伴');
    expect(role.templateId, 'patient_tutor');
    expect(
      role.directorPrompt,
      contains(conversationStyleTemplateById(relaxedCasualStyleId)!.prompt),
    );
    expect((await fixture.roles.getDefaultRole(space))!.id, role.id);
    expect((await _migrationMarker(fixture))?.value, 'true');
    expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
  });

  test(
    'does not write the marker or partial role changes when migration fails',
    () async {
      await _seedLegacyRole(
        fixture,
        space: space,
        id: 'legacy-role-invalid',
        name: List.filled(41, '长').join(),
      );
      await _seedLegacyRole(fixture, space: space);

      await expectLater(fixture.service.run(space), throwsArgumentError);

      expect(await _migrationMarker(fixture), isNull);
      expect(
        (await fixture.roles.getRole(space, 'legacy-role-1'))!.directorPrompt,
        isEmpty,
      );
      expect(
        (await fixture.roles.getRole(
          space,
          'legacy-role-invalid',
        ))!.directorPrompt,
        isEmpty,
      );
      expect(await fixture.roles.getDefaultRole(space), isNull);
    },
  );
}
