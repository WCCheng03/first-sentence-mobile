import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

class _Fixture {
  _Fixture() : db = app_db.AppDatabase.forTesting(NativeDatabase.memory());

  final app_db.AppDatabase db;
  DateTime _next = DateTime.utc(2026, 10, 26, 12);

  DateTime clock() {
    final value = _next;
    _next = _next.add(const Duration(seconds: 1));
    return value;
  }

  Future<void> close() => db.close();
}

const _fields = DirectorFields(
  identity: '你是一个耐心的语言伙伴。',
  relationship: '平等的学习伙伴',
  personality: '耐心、具体',
  tone: '温和自然',
  expressionStyle: '先回应，再给一个短提示。',
  responseLength: RoleResponseLength.balanced,
  initiative: RoleInitiative.balanced,
  followUp: RoleFollowUp.rare,
  humor: RoleHumor.none,
  correction: RoleCorrection.gentle,
  correctionNote: '只在影响理解时纠错。',
  boundaries: '不评价外貌。',
);

const _directorPrompt = '''【角色】
Mia
你是一个耐心的语言伙伴。

【与用户的关系】
平等的学习伙伴

【性格与整体语气】
性格：耐心、具体
语气：温和自然

【表达方式】
先回应，再给一个短提示。

【回复长度】
均衡

【主动程度】
均衡

【追问频率】
少

【幽默程度】
无

【纠错方式】
温和
补充说明：只在影响理解时纠错。

【表达边界】
不评价外貌。''';

ConversationRoleDraft _draft({
  String name = 'Mia',
  String tagline = '温柔、慢一点',
  String templateId = 'patient_tutor',
  String directorPrompt = _directorPrompt,
  DirectorFields directorFields = _fields,
}) {
  return ConversationRoleDraft(
    name: name,
    tagline: tagline,
    templateId: templateId,
    directorPrompt: directorPrompt,
    directorFields: directorFields,
  );
}

String _repeat(String rune, int count) => List.filled(count, rune).join();

Future<void> _setLegacyVoiceColumns(
  _Fixture fixture,
  String roleId, {
  String sourceKind = 'not-a-voice-source',
  String? sampleAssetId,
}) async {
  await (fixture.db.update(
    fixture.db.conversationRoles,
  )..where((table) => table.id.equals(roleId))).write(
    app_db.ConversationRolesCompanion(
      sourceKind: Value(sourceKind),
      presetVoiceId: const Value('legacy-preset'),
      designPrompt: const Value('旧版音色描述'),
      sampleAssetId: Value(sampleAssetId),
      playbackRate: const Value(0.85),
      pace: const Value('slow'),
      emotion: const Value('克制'),
      accent: const Value('粤语'),
      role: const Value('旁白'),
      customInstruction: const Value('句尾放轻'),
    ),
  );
}

Future<void> _insertLegacyAsset(
  _Fixture fixture,
  SpaceId space,
  String assetId,
) async {
  final now = fixture.clock();
  await fixture.db
      .into(fixture.db.voiceAssets)
      .insert(
        app_db.VoiceAssetsCompanion.insert(
          id: assetId,
          spaceId: space.value,
          kind: 'clone',
          relativePath: 'spaces/${space.pathSegment}/voices/$assetId.wav',
          mimeType: 'audio/wav',
          sha256: 'sha-$assetId',
          byteSize: 128,
          createdAt: now,
        ),
      );
}

Future<void> _setDefaultRow(
  _Fixture fixture,
  SpaceId space,
  String? roleId,
) async {
  await fixture.db
      .into(fixture.db.conversationRoleSettings)
      .insertOnConflictUpdate(
        app_db.ConversationRoleSettingsCompanion.insert(
          spaceId: space.value,
          defaultRoleId: Value(roleId),
          updatedAt: fixture.clock(),
        ),
      );
}

void main() {
  late _Fixture fixture;
  late ConversationRoleRepository repo;
  late SpaceId space;

  setUp(() {
    fixture = _Fixture();
    repo = ConversationRoleRepository(fixture.db, clock: fixture.clock);
    space = SpaceId.guest();
  });

  tearDown(() => fixture.close());

  group('CRUD, default, and resolution', () {
    test('creates, updates, defaults, and resolves a text-only role', () async {
      final role = await repo.createRole(space, _draft(name: 'Mia'));
      expect(role.revision, 1);
      expect((await repo.getDefaultRole(space))!.id, role.id);

      final updated = await repo.updateRole(
        space,
        role.id,
        _draft(name: 'Mia 2'),
      );
      expect(updated.revision, 2);
      expect(updated.createdAt, role.createdAt);
      expect(updated.updatedAt.isAfter(role.updatedAt), isTrue);

      final resolution = await repo.resolveRole(space, role.id);
      expect(resolution, isNotNull);
      expect(resolution!.role.id, role.id);
      expect(resolution.snapshot.roleId, role.id);
      expect(resolution.snapshot.name, 'Mia 2');
      expect(resolution.snapshot.directorPrompt, _directorPrompt);
      expect(resolution.snapshot.revision, 2);
    });

    test('round-trips structured director fields through storage', () async {
      const fields = DirectorFields(
        identity: '你是一位独立书店老板。',
        stylePresetId: 'custom_style',
        expressionStyle: '先接住对方，再给一个具体表达。',
        relationship: '平等的老朋友',
        personality: '好奇、坦率',
        tone: '轻松自然',
        responseLength: RoleResponseLength.detailed,
        initiative: RoleInitiative.leading,
        followUp: RoleFollowUp.frequent,
        humor: RoleHumor.light,
        correction: RoleCorrection.gentle,
        correctionNote: '先复述，再给自然说法。',
        boundaries: '不讨论隐私。',
        speechHabits: '短句，先回应。',
        performance: '停顿自然。',
        languagePractice: '每次只纠一个表达。',
        conversationStyle: '像老朋友一样直接。',
        userBrief: '喜欢讨论展览。',
      );
      final role = await repo.createRole(
        space,
        _draft(name: 'Bookseller', directorFields: fields),
      );

      final restored = (await repo.getRole(space, role.id))!;

      expect(restored.directorFields.identity, fields.identity);
      expect(restored.directorFields.stylePresetId, 'custom_style');
      expect(restored.directorFields.expressionStyle, fields.expressionStyle);
      expect(restored.directorFields.relationship, fields.relationship);
      expect(restored.directorFields.personality, fields.personality);
      expect(restored.directorFields.tone, fields.tone);
      expect(
        restored.directorFields.responseLength,
        RoleResponseLength.detailed,
      );
      expect(restored.directorFields.initiative, RoleInitiative.leading);
      expect(restored.directorFields.followUp, RoleFollowUp.frequent);
      expect(restored.directorFields.humor, RoleHumor.light);
      expect(restored.directorFields.correction, RoleCorrection.gentle);
      expect(restored.directorFields.correctionNote, fields.correctionNote);
      expect(restored.directorFields.boundaries, fields.boundaries);
      expect(restored.directorFields.speechHabits, fields.speechHabits);
      expect(restored.directorFields.performance, fields.performance);
      expect(restored.directorFields.languagePractice, fields.languagePractice);
      expect(
        restored.directorFields.conversationStyle,
        fields.conversationStyle,
      );
      expect(restored.directorFields.userBrief, fields.userBrief);
    });

    test(
      'lists roles most recently updated first and scopes by space',
      () async {
        final first = await repo.createRole(space, _draft(name: 'First'));
        final second = await repo.createRole(space, _draft(name: 'Second'));
        expect((await repo.listRoles(space)).map((role) => role.id), [
          second.id,
          first.id,
        ]);

        await repo.updateRole(space, first.id, _draft(name: 'First updated'));
        expect((await repo.listRoles(space)).map((role) => role.id), [
          first.id,
          second.id,
        ]);
        expect(await repo.listRoles(SpaceId.forUser(7)), isEmpty);
        expect(await repo.getRole(SpaceId.forUser(7), first.id), isNull);
        expect(await repo.resolveRole(SpaceId.forUser(7), first.id), isNull);
      },
    );

    test(
      'create keeps an existing default and setDefault validates ownership',
      () async {
        final first = await repo.createRole(space, _draft(name: 'First'));
        final second = await repo.createRole(space, _draft(name: 'Second'));
        expect((await repo.getDefaultRole(space))!.id, first.id);

        await repo.setDefaultRole(space, second.id);
        expect((await repo.getDefaultRole(space))!.id, second.id);

        await expectLater(
          repo.setDefaultRole(space, 'missing-role'),
          throwsArgumentError,
        );
        final otherSpaceRole = await repo.createRole(
          SpaceId.forUser(3),
          _draft(name: 'Other space'),
        );
        await expectLater(
          repo.setDefaultRole(space, otherSpaceRole.id),
          throwsArgumentError,
        );
      },
    );

    test('create becomes default when the setting has no default id', () async {
      await _setDefaultRow(fixture, space, null);
      final role = await repo.createRole(space, _draft(name: 'New default'));
      expect((await repo.getDefaultRole(space))!.id, role.id);
    });

    test('updates and deletes reject roles from another space', () async {
      final role = await repo.createRole(space, _draft(name: 'Guest'));
      final otherSpace = SpaceId.forUser(5);

      await expectLater(
        repo.updateRole(otherSpace, role.id, _draft(name: 'Wrong space')),
        throwsArgumentError,
      );
      await expectLater(
        repo.deleteRole(otherSpace, role.id),
        throwsArgumentError,
      );
    });
  });

  group('legacy voice column compatibility', () {
    test('reads a role without decoding legacy voice columns', () async {
      final role = await repo.createRole(space, _draft());
      await _setLegacyVoiceColumns(fixture, role.id);

      final restored = await repo.getRole(space, role.id);

      expect(restored, isNotNull);
      expect(restored!.name, 'Mia');
      expect(restored.directorFields.identity, _fields.identity);
    });

    test('updating a role leaves legacy voice columns untouched', () async {
      final role = await repo.createRole(space, _draft());
      await _setLegacyVoiceColumns(fixture, role.id);

      await repo.updateRole(space, role.id, _draft(name: 'Mia updated'));

      final row = await fixture.db
          .select(fixture.db.conversationRoles)
          .getSingle();
      expect(row.name, 'Mia updated');
      expect(row.sourceKind, 'not-a-voice-source');
      expect(row.presetVoiceId, 'legacy-preset');
      expect(row.designPrompt, '旧版音色描述');
      expect(row.playbackRate, 0.85);
      expect(row.pace, 'slow');
      expect(row.emotion, '克制');
      expect(row.accent, '粤语');
      expect(row.role, '旁白');
      expect(row.customInstruction, '句尾放轻');
    });
  });

  group('default repair', () {
    test(
      'ensureDefaultRole creates the required text default role once',
      () async {
        final role = await repo.ensureDefaultRole(space);
        final template = conversationRoleTemplateById('patient_tutor')!;
        final relaxed = conversationStyleTemplateById(relaxedCasualStyleId)!;

        expect(role.name, '默认语伴');
        expect(role.templateId, 'patient_tutor');
        expect(role.directorFields.identity, template.identity);
        expect(role.directorFields.stylePresetId, relaxedCasualStyleId);
        expect(role.directorFields.expressionStyle, relaxed.prompt);
        expect(role.directorPrompt, contains('【角色】'));
        expect(role.directorPrompt, contains('【表达方式】'));
        expect(role.tagline, '陪你练表达，也把话题聊开');
        expect(role.revision, 1);

        final again = await repo.ensureDefaultRole(space);
        expect(again.id, role.id);
        expect(await repo.listRoles(space), hasLength(1));
        expect((await repo.getDefaultRole(space))!.id, role.id);
      },
    );

    test('ensureDefaultRole repairs a missing stored default', () async {
      final first = await repo.createRole(space, _draft(name: 'First'));
      await repo.createRole(space, _draft(name: 'Second'));
      await repo.updateRole(space, first.id, _draft(name: 'First updated'));
      await _setDefaultRow(fixture, space, 'deleted-role');

      final repaired = await repo.ensureDefaultRole(space);

      expect(repaired.id, first.id);
      expect((await repo.getDefaultRole(space))!.id, first.id);
    });

    test('ensureDefaultRole repairs a null stored default', () async {
      final first = await repo.createRole(space, _draft(name: 'First'));
      final second = await repo.createRole(space, _draft(name: 'Second'));
      await _setDefaultRow(fixture, space, null);

      final repaired = await repo.ensureDefaultRole(space);

      expect(repaired.id, second.id);
      expect((await repo.getDefaultRole(space))!.id, second.id);
      expect(first.id, isNot(second.id));
    });
  });

  group('validation', () {
    test(
      'enforces rune limits for name, tagline, and director prompt',
      () async {
        final valid = await repo.createRole(
          space,
          _draft(
            name: _repeat('😀', 40),
            tagline: _repeat('😀', 80),
            directorPrompt: _repeat('😀', 1200),
          ),
        );
        expect(valid.name.runes.length, 40);
        expect(valid.tagline.runes.length, 80);
        expect(valid.directorPrompt.runes.length, 1200);

        await expectLater(
          repo.createRole(space, _draft(name: _repeat('😀', 41))),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(
            space,
            _draft(name: 'Tagline', tagline: _repeat('😀', 81)),
          ),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(
            space,
            _draft(name: 'Director', directorPrompt: _repeat('😀', 1201)),
          ),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(
            space,
            _draft(name: 'Empty director', directorPrompt: ''),
          ),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(space, _draft(name: '   ')),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(
            space,
            _draft(
              name: 'Empty identity',
              directorFields: const DirectorFields(identity: '   '),
            ),
          ),
          throwsArgumentError,
        );
      },
    );

    test('rejects whitespace padding beyond the raw rune limit', () async {
      final paddedIdentity = ' ${_repeat('😀', 300)} ';
      await expectLater(
        repo.createRole(
          space,
          _draft(
            name: 'Padded overflow',
            directorFields: _directorFieldsForTest(identity: paddedIdentity),
          ),
        ),
        throwsArgumentError,
        reason: 'raw rune limits must include surrounding whitespace',
      );
    });

    test('rejects every oversized DirectorFields text value', () async {
      const fieldNames = [
        'identity',
        'expressionStyle',
        'relationship',
        'personality',
        'tone',
        'correctionNote',
        'boundaries',
        'speechHabits',
        'performance',
        'languagePractice',
        'conversationStyle',
        'userBrief',
      ];

      for (final fieldName in fieldNames) {
        await expectLater(
          repo.createRole(
            space,
            _draft(
              name: 'Overflow $fieldName',
              directorFields: _overflowingFields(fieldName),
            ),
          ),
          throwsArgumentError,
          reason: '$fieldName must be rejected by repository validation',
        );
      }

      final valid = await repo.createRole(
        space,
        _draft(
          name: 'All limits',
          directorFields: _directorFieldsForTest(
            identity: _repeat('😀', 300),
            expressionStyle: _repeat('😀', 300),
            relationship: _repeat('😀', 300),
            personality: _repeat('😀', 300),
            tone: _repeat('😀', 300),
            correctionNote: _repeat('😀', 300),
            boundaries: _repeat('😀', 300),
            speechHabits: _repeat('😀', 300),
            performance: _repeat('😀', 300),
            languagePractice: _repeat('😀', 300),
            conversationStyle: _repeat('😀', 300),
            userBrief: _repeat('😀', 300),
          ),
        ),
      );
      expect(valid.directorFields.identity.runes.length, 300);
    });
  });

  group('change notifications', () {
    test('create and update notify cached data', () async {
      final bus = AppDataChangeBus();
      addTearDown(bus.dispose);
      final notifyingRepo = ConversationRoleRepository(
        fixture.db,
        clock: fixture.clock,
        bus: bus,
      );

      final role = await notifyingRepo.createRole(space, _draft());
      expect(bus.value, 1);

      await notifyingRepo.updateRole(
        space,
        role.id,
        _draft(name: 'Mia updated'),
      );
      expect(bus.value, 2);
    });
  });

  group('deletion', () {
    test(
      'deleting the default selects the most recently updated replacement',
      () async {
        final first = await repo.createRole(space, _draft(name: 'First'));
        await repo.createRole(space, _draft(name: 'Second'));
        final third = await repo.createRole(space, _draft(name: 'Third'));
        final second = (await repo.listRoles(space))
            .firstWhere((role) => role.name == 'Second');
        await repo.updateRole(space, second.id, _draft(name: 'Second updated'));

        final deletion = await repo.deleteRole(space, first.id);

        expect(deletion.roleId, first.id);
        expect(deletion.replacementDefaultRoleId, second.id);
        expect((await repo.getDefaultRole(space))!.id, second.id);
        expect((await repo.listRoles(space)).map((role) => role.id), [
          second.id,
          third.id,
        ]);
      },
    );

    test('deleting a non-default keeps the current default', () async {
      final first = await repo.createRole(space, _draft(name: 'First'));
      final second = await repo.createRole(space, _draft(name: 'Second'));

      final deletion = await repo.deleteRole(space, second.id);

      expect(deletion.replacementDefaultRoleId, isNull);
      expect((await repo.getDefaultRole(space))!.id, first.id);
      expect((await repo.listRoles(space)).single.id, first.id);
    });

    test('deleting the last role throws the required message', () async {
      final role = await repo.createRole(space, _draft(name: 'Only'));

      try {
        await repo.deleteRole(space, role.id);
        fail('deleteRole should reject deleting the last role');
      } on ArgumentError catch (error) {
        expect(error.message, '至少保留一个对话角色');
      }
      expect((await repo.listRoles(space)).single.id, role.id);
    });

    test('does not inspect or delete legacy role voice assets', () async {
      await repo.createRole(space, _draft(name: 'Keeper'));
      final clone = await repo.createRole(space, _draft(name: 'Legacy clone'));
      await _insertLegacyAsset(fixture, space, 'asset-legacy');
      await _setLegacyVoiceColumns(
        fixture,
        clone.id,
        sourceKind: 'clone',
        sampleAssetId: 'asset-legacy',
      );

      final deletion = await repo.deleteRole(space, clone.id);

      expect(deletion.roleId, clone.id);
      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
    });
  });
}

DirectorFields _overflowingFields(String fieldName) {
  final overflow = _repeat('😀', 301);
  return _directorFieldsForTest(
    identity: fieldName == 'identity' ? overflow : '同龄室友',
    expressionStyle: fieldName == 'expressionStyle' ? overflow : '自然直接',
    relationship: fieldName == 'relationship' ? overflow : '',
    personality: fieldName == 'personality' ? overflow : '',
    tone: fieldName == 'tone' ? overflow : '',
    correctionNote: fieldName == 'correctionNote' ? overflow : '',
    boundaries: fieldName == 'boundaries' ? overflow : '',
    speechHabits: fieldName == 'speechHabits' ? overflow : '',
    performance: fieldName == 'performance' ? overflow : '',
    languagePractice: fieldName == 'languagePractice' ? overflow : '',
    conversationStyle: fieldName == 'conversationStyle' ? overflow : '',
    userBrief: fieldName == 'userBrief' ? overflow : '',
  );
}

DirectorFields _directorFieldsForTest({
  String identity = '同龄室友',
  String stylePresetId = 'relaxed_casual',
  String expressionStyle = '自然直接',
  String relationship = '',
  String personality = '',
  String tone = '',
  String correctionNote = '',
  String boundaries = '',
  String speechHabits = '',
  String performance = '',
  String languagePractice = '',
  String conversationStyle = '',
  String userBrief = '',
}) {
  return DirectorFields(
    identity: identity,
    stylePresetId: stylePresetId,
    expressionStyle: expressionStyle,
    relationship: relationship,
    personality: personality,
    tone: tone,
    correctionNote: correctionNote,
    boundaries: boundaries,
    speechHabits: speechHabits,
    performance: performance,
    languagePractice: languagePractice,
    conversationStyle: conversationStyle,
    userBrief: userBrief,
  );
}
