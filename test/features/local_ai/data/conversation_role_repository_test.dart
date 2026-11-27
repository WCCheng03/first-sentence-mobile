import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';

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
  speechHabits: '先回应，再给一个短提示。',
  performance: '语速自然，停顿放松。',
  languagePractice: '用目标语言交流。',
);

const _directorPrompt = '''【角色】
Mia
你是一个耐心的语言伙伴。

【说话习惯】
先回应，再给一个短提示。

【表演】
语速自然，停顿放松。

【语言练习】
用目标语言交流。''';

ConversationRoleDraft _draft({
  String name = 'Mia',
  String tagline = '温柔、慢一点',
  String templateId = 'patient_tutor',
  String directorPrompt = _directorPrompt,
  DirectorFields directorFields = _fields,
  VoiceSourceKind sourceKind = VoiceSourceKind.presetCopy,
  String? presetVoiceId = defaultSystemVoiceId,
  String? designPrompt,
  String? sampleAssetId,
  VoiceStyle style = const VoiceStyle(),
}) {
  return ConversationRoleDraft(
    name: name,
    tagline: tagline,
    templateId: templateId,
    directorPrompt: directorPrompt,
    directorFields: directorFields,
    sourceKind: sourceKind,
    presetVoiceId: presetVoiceId,
    designPrompt: designPrompt,
    sampleAssetId: sampleAssetId,
    style: style,
  );
}

String _repeat(String rune, int count) => List.filled(count, rune).join();

Future<void> _insertCloneAsset(
  _Fixture fixture, {
  required String id,
  required SpaceId space,
  String kind = 'cloneSample',
}) async {
  await fixture.db
      .into(fixture.db.voiceAssets)
      .insert(
        app_db.VoiceAssetsCompanion.insert(
          id: id,
          spaceId: space.value,
          kind: kind,
          relativePath: 'spaces/${space.pathSegment}/voices/$id.wav',
          mimeType: 'audio/wav',
          sha256: 'sha-$id',
          byteSize: 128,
          createdAt: fixture.clock(),
        ),
      );
}

Future<void> _insertSession(
  _Fixture fixture, {
  required SpaceId space,
  String id = 'session-1',
  String? snapshotVoiceAssetId,
  String roleSnapshotJson = '{"roleId":"frozen-role"}',
}) async {
  final now = fixture.clock();
  await fixture.db
      .into(fixture.db.chatSessions)
      .insert(
        app_db.ChatSessionsCompanion.insert(
          id: id,
          spaceId: space.value,
          title: 'Frozen session',
          mode: LocalChatMode.general.name,
          voiceSnapshotJson: '{"profileName":"Frozen voice"}',
          roleSnapshotJson: Value(roleSnapshotJson),
          snapshotVoiceAssetId: Value(snapshotVoiceAssetId),
          autoPlay: true,
          status: 'active',
          createdAt: now,
          updatedAt: now,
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
    test('creates, updates, defaults, and resolves a role', () async {
      final role = await repo.createRole(space, _draft(name: 'Mia'));
      expect(role.revision, 1);
      expect((await repo.getDefaultRole(space))!.id, role.id);

      final updated = await repo.updateRole(
        space,
        role.id,
        _draft(
          name: 'Mia 2',
          style: const VoiceStyle(
            playbackRate: 0.9,
            emotion: '温柔',
            pace: VoicePace.slow,
          ),
        ),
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
      expect(resolution.voice.profileName, 'Mia 2');
      expect(resolution.voice.presetVoiceId, defaultSystemVoiceId);
      expect(resolution.voice.style.playbackRate, 0.9);
      expect(resolution.voice.style.emotion, '温柔');
      expect(resolution.voice.style.pace, VoicePace.slow);

      final second = await repo.createRole(space, _draft(name: 'Daniel'));
      await repo.setDefaultRole(space, second.id);
      expect((await repo.getDefaultRole(space))!.id, second.id);
    });

    test('round-trips a custom conversationStyle through storage', () async {
      const customStyle = '像老朋友一样直接，偶尔冷幽默。';
      const fields = DirectorFields(
        identity: '你是一位独立书店老板。',
        speechHabits: '先回应，再顺着话题聊。',
        performance: '语速自然，停顿放松。',
        languagePractice: '用目标语言交流。',
        conversationStyle: customStyle,
      );
      final role = await repo.createRole(
        space,
        _draft(name: 'Bookseller', directorFields: fields),
      );

      expect(role.directorFields.conversationStyle, customStyle);
      expect(
        (await repo.getRole(space, role.id))!.directorFields.conversationStyle,
        customStyle,
      );

      final updated = await repo.updateRole(
        space,
        role.id,
        _draft(name: 'Bookseller updated', directorFields: fields),
      );
      expect(updated.directorFields.conversationStyle, customStyle);
      expect(
        (await repo.getRole(space, role.id))!.directorFields.conversationStyle,
        customStyle,
      );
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

    test(
      'update increments revision without touching frozen chat sessions',
      () async {
        final role = await repo.createRole(space, _draft(name: 'Before'));
        await _insertSession(
          fixture,
          space: space,
          roleSnapshotJson: '{"roleId":"${role.id}","name":"Before"}',
        );
        final before = await fixture.db
            .select(fixture.db.chatSessions)
            .getSingle();

        await repo.updateRole(space, role.id, _draft(name: 'After'));
        final after = await fixture.db
            .select(fixture.db.chatSessions)
            .getSingle();

        expect(after.roleSnapshotJson, before.roleSnapshotJson);
        expect(after.voiceSnapshotJson, before.voiceSnapshotJson);
        expect(after.updatedAt, before.updatedAt);
      },
    );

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

  group('default repair', () {
    test('ensureDefaultRole creates the required default role once', () async {
      final role = await repo.ensureDefaultRole(space);
      final template = conversationRoleTemplateById('patient_tutor')!;
      final relaxed = conversationStyleTemplateById(relaxedCasualStyleId)!;

      expect(role.name, '默认语伴');
      expect(role.templateId, 'patient_tutor');
      expect(role.directorFields.identity, template.identity);
      expect(role.directorFields.conversationStyle, relaxed.prompt);
      expect(role.directorPrompt, contains('【角色】'));
      expect(role.directorPrompt, contains('【对话风格】'));
      expect(role.tagline, '学习搭子 · 轻松平常');
      expect(role.revision, 1);
      expect(role.sourceKind, VoiceSourceKind.presetCopy);
      expect(role.presetVoiceId, defaultSystemVoiceId);
      expect(role.designPrompt, isNull);
      expect(role.sampleAssetId, isNull);
      expect(role.style.playbackRate, 1.0);
      expect(role.style.pace, VoicePace.natural);
      expect(role.style.emotion, isEmpty);
      expect(role.style.role, isEmpty);

      final again = await repo.ensureDefaultRole(space);
      expect(again.id, role.id);
      expect(await repo.listRoles(space), hasLength(1));
      expect((await repo.getDefaultRole(space))!.id, role.id);
    });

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
      },
    );

    test(
      'validates design prompt and canonicalizes the design source',
      () async {
        final role = await repo.createRole(
          space,
          _draft(
            name: 'Designer',
            sourceKind: VoiceSourceKind.design,
            presetVoiceId: 'Mia',
            designPrompt: _repeat('😀', 300),
          ),
        );
        expect(role.sourceKind, VoiceSourceKind.design);
        expect(role.designPrompt!.runes.length, 300);
        expect(role.presetVoiceId, isNull);
        expect(role.sampleAssetId, isNull);

        await expectLater(
          repo.createRole(
            space,
            _draft(
              name: 'Too long',
              sourceKind: VoiceSourceKind.design,
              presetVoiceId: null,
              designPrompt: _repeat('😀', 301),
            ),
          ),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(
            space,
            _draft(
              name: 'Empty design',
              sourceKind: VoiceSourceKind.design,
              presetVoiceId: null,
              designPrompt: '   ',
            ),
          ),
          throwsArgumentError,
        );
      },
    );

    test('rejects missing and unknown preset voice ids', () async {
      await expectLater(
        repo.createRole(space, _draft(name: 'No preset', presetVoiceId: null)),
        throwsArgumentError,
      );
      await expectLater(
        repo.createRole(
          space,
          _draft(name: 'Unknown preset', presetVoiceId: 'not-a-preset'),
        ),
        throwsArgumentError,
      );
    });

    test(
      'clone source requires a same-space VoiceAsset and hashes its snapshot',
      () async {
        await _insertCloneAsset(
          fixture,
          id: 'asset-guest',
          space: space,
          kind: 'clone',
        );
        final role = await repo.createRole(
          space,
          _draft(
            name: 'Clone',
            sourceKind: VoiceSourceKind.clone,
            presetVoiceId: null,
            sampleAssetId: 'asset-guest',
          ),
        );

        expect(role.sourceKind, VoiceSourceKind.clone);
        expect(role.sampleAssetId, 'asset-guest');
        expect(role.presetVoiceId, isNull);
        expect(role.designPrompt, isNull);
        final resolution = await repo.resolveRole(space, role.id);
        expect(resolution!.voice.sampleAssetId, 'asset-guest');
        expect(resolution.voice.sampleSha256, 'sha-asset-guest');

        final otherSpace = SpaceId.forUser(9);
        await expectLater(
          repo.createRole(
            otherSpace,
            _draft(
              name: 'Cross-space clone',
              sourceKind: VoiceSourceKind.clone,
              presetVoiceId: null,
              sampleAssetId: 'asset-guest',
            ),
          ),
          throwsArgumentError,
        );
        await expectLater(
          repo.createRole(
            space,
            _draft(
              name: 'Missing clone',
              sourceKind: VoiceSourceKind.clone,
              presetVoiceId: null,
              sampleAssetId: 'missing-asset',
            ),
          ),
          throwsArgumentError,
        );
      },
    );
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
        expect(deletion.orphanedSampleAssetId, isNull);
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

    test('reports an unreferenced clone sample after role deletion', () async {
      await repo.createRole(space, _draft(name: 'Keeper'));
      await _insertCloneAsset(fixture, id: 'asset-orphan', space: space);
      final clone = await repo.createRole(
        space,
        _draft(
          name: 'Clone',
          sourceKind: VoiceSourceKind.clone,
          presetVoiceId: null,
          sampleAssetId: 'asset-orphan',
        ),
      );

      final deletion = await repo.deleteRole(space, clone.id);

      expect(deletion.orphanedSampleAssetId, 'asset-orphan');
      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
    });

    test('does not report a clone sample referenced by a session', () async {
      await repo.createRole(space, _draft(name: 'Keeper'));
      await _insertCloneAsset(fixture, id: 'asset-session', space: space);
      final clone = await repo.createRole(
        space,
        _draft(
          name: 'Clone',
          sourceKind: VoiceSourceKind.clone,
          presetVoiceId: null,
          sampleAssetId: 'asset-session',
        ),
      );
      await _insertSession(
        fixture,
        space: space,
        snapshotVoiceAssetId: 'asset-session',
      );

      final deletion = await repo.deleteRole(space, clone.id);

      expect(deletion.orphanedSampleAssetId, isNull);
    });

    test('does not report a clone sample referenced by another role', () async {
      await repo.createRole(space, _draft(name: 'Keeper'));
      await _insertCloneAsset(fixture, id: 'asset-shared', space: space);
      final first = await repo.createRole(
        space,
        _draft(
          name: 'Clone one',
          sourceKind: VoiceSourceKind.clone,
          presetVoiceId: null,
          sampleAssetId: 'asset-shared',
        ),
      );
      final second = await repo.createRole(
        space,
        _draft(
          name: 'Clone two',
          sourceKind: VoiceSourceKind.clone,
          presetVoiceId: null,
          sampleAssetId: 'asset-shared',
        ),
      );

      final firstDeletion = await repo.deleteRole(space, first.id);
      expect(firstDeletion.orphanedSampleAssetId, isNull);

      final secondDeletion = await repo.deleteRole(space, second.id);
      expect(secondDeletion.orphanedSampleAssetId, 'asset-shared');
    });
  });
}
