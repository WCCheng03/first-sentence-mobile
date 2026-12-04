import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_voice_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role_audio_direction.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';

const _legacyPrompt = '''
【角色】
独立书店老板

【与用户的关系】
熟客

【表演】
句尾放轻，停顿自然。

【表达方式】
先接住对方。

【对话风格】
简短温和。

【纠错方式】
温和提醒。

【表达边界】
不要替用户回答。
''';

final class _MigrationFixture {
  _MigrationFixture({this.onError})
    : root = Directory.systemTemp.createTempSync('role-voice-migration-'),
      db = app_db.AppDatabase.forTesting(NativeDatabase.memory()) {
    files = LocalAiFileStore(root);
    service = ConversationRoleVoiceMigrationService(
      database: db,
      files: files,
      clock: clock,
      onError: onError,
    );
  }

  final void Function(Object error, StackTrace stackTrace, String source)?
  onError;
  final app_db.AppDatabase db;
  final Directory root;
  late final LocalAiFileStore files;
  late final ConversationRoleVoiceMigrationService service;
  DateTime _next = DateTime.utc(2026, 11, 2, 9);

  DateTime clock() {
    final value = _next;
    _next = _next.add(const Duration(seconds: 1));
    return value;
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

Future<void> _seedRole(
  _MigrationFixture fixture, {
  required SpaceId space,
  required String id,
  String name = '独立书店老板',
  String sourceKind = 'design',
  String? presetVoiceId,
  String? designPrompt = '低沉、温暖、贴近耳边',
  String? sampleAssetId,
  String directorPrompt = _legacyPrompt,
  double playbackRate = 0.9,
  String pace = 'slow',
  String emotion = '克制',
  String accent = '南方口音',
  String role = '店主',
  String customInstruction = '停顿一秒',
}) async {
  final now = fixture.clock();
  await fixture.db
      .into(fixture.db.conversationRoles)
      .insert(
        app_db.ConversationRolesCompanion.insert(
          id: id,
          spaceId: space.value,
          name: name,
          tagline: const Value('旧角色'),
          templateId: 'legacy_voice',
          directorPrompt: directorPrompt,
          directorFieldsJson: const Value('{}'),
          sourceKind: sourceKind,
          presetVoiceId: Value(presetVoiceId),
          designPrompt: Value(designPrompt),
          sampleAssetId: Value(sampleAssetId),
          playbackRate: Value(playbackRate),
          pace: Value(pace),
          emotion: Value(emotion),
          accent: Value(accent),
          role: Value(role),
          customInstruction: Value(customInstruction),
          createdAt: now,
          updatedAt: now,
        ),
      );
}

Future<app_db.SyncStateData?> _migrationMarker(_MigrationFixture fixture) {
  return (fixture.db.select(fixture.db.syncState)..where(
        (table) => table.key.equals(
          ConversationRoleVoiceMigrationService.migrationKey,
        ),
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

  test('legacy role voice becomes an independent profile', () async {
    await _seedRole(fixture, space: space, id: 'role-1');
    final now = fixture.clock();
    await fixture.db
        .into(fixture.db.chatSessions)
        .insert(
          app_db.ChatSessionsCompanion.insert(
            id: 'session-1',
            spaceId: space.value,
            title: '旧会话',
            mode: LocalChatMode.general.name,
            voiceSnapshotJson: '{}',
            autoPlay: true,
            status: 'active',
            createdAt: now,
            updatedAt: now,
          ),
        );
    final sessionBefore = await fixture.db
        .select(fixture.db.chatSessions)
        .getSingle();

    await fixture.service.run(space);

    final profile = await fixture.db
        .select(fixture.db.voiceProfiles)
        .getSingle();
    expect(profile.id, 'legacy-role-voice:role-1');
    expect(profile.spaceId, space.value);
    expect(profile.name, '独立书店老板的声音');
    expect(profile.sourceKind, VoiceSourceKind.design.name);
    expect(profile.designPrompt, '低沉、温暖、贴近耳边');
    expect(profile.playbackRate, 0.9);
    expect(profile.pace, VoicePace.slow.name);
    expect(profile.emotion, '克制');
    expect(profile.accent, '南方口音');
    expect(profile.role, '店主');
    expect(profile.customInstruction, contains('句尾放轻'));
    expect(profile.customInstruction, contains('克制'));
    expect(profile.customInstruction, contains('稍慢'));
    expect(profile.customInstruction, contains('南方口音'));
    expect(profile.customInstruction, contains('停顿一秒'));
    expect(profile.customInstruction, isNot(contains('独立书店老板')));
    expect(profile.customInstruction, isNot(contains('熟客')));
    expect(profile.customInstruction, isNot(contains('先接住对方')));
    expect(profile.customInstruction, isNot(contains('简短温和')));
    expect(profile.customInstruction, isNot(contains('温和提醒')));
    expect(profile.customInstruction, isNot(contains('不要替用户回答')));
    expect((await _migrationMarker(fixture))?.value, 'true');

    final role = await fixture.db
        .select(fixture.db.conversationRoles)
        .getSingle();
    expect(role.directorPrompt, _legacyPrompt);
    final sessionAfter = await fixture.db
        .select(fixture.db.chatSessions)
        .getSingle();
    expect(sessionAfter, sessionBefore);
  });

  test('migration marker makes the run idempotent', () async {
    await _seedRole(fixture, space: space, id: 'role-1');

    await fixture.service.run(space);
    await fixture.service.run(space);

    expect(
      await fixture.db.select(fixture.db.voiceProfiles).get(),
      hasLength(1),
    );
  });

  test(
    'rejects non-guest spaces before writes and global marker early-return',
    () async {
      final userSpace = SpaceId.forUser(7);
      await _seedRole(fixture, space: userSpace, id: 'user-role');

      await expectLater(fixture.service.run(userSpace), throwsArgumentError);

      expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
      expect(await fixture.db.select(fixture.db.voiceSettings).get(), isEmpty);
      expect(await _migrationMarker(fixture), isNull);

      final now = fixture.clock();
      await fixture.db
          .into(fixture.db.syncState)
          .insert(
            app_db.SyncStateCompanion.insert(
              key: ConversationRoleVoiceMigrationService.migrationKey,
              value: const Value('true'),
              updatedAt: Value(now),
            ),
          );

      await expectLater(fixture.service.run(userSpace), throwsArgumentError);

      expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
      expect(await fixture.db.select(fixture.db.voiceSettings).get(), isEmpty);
    },
  );

  test('new unassigned roles do not create fake voices', () async {
    await _seedRole(
      fixture,
      space: space,
      id: 'new-role',
      sourceKind: 'unassigned',
      designPrompt: null,
      directorPrompt: '【角色】\n新建文本角色',
      customInstruction: '',
    );

    await fixture.service.run(space);

    expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
    expect((await _migrationMarker(fixture))?.value, 'true');
  });

  test(
    'preset and clone source fields are copied without moving sample assets',
    () async {
      final now = fixture.clock();
      final relativePath = await fixture.files.writeCloneSample(
        space: space,
        assetId: 'clone-asset',
        extension: 'mp3',
        bytes: Uint8List.fromList(const [1, 2, 3]),
      );
      await fixture.db
          .into(fixture.db.voiceAssets)
          .insert(
            app_db.VoiceAssetsCompanion.insert(
              id: 'clone-asset',
              spaceId: space.value,
              kind: 'cloneSample',
              relativePath: relativePath,
              mimeType: 'audio/mpeg',
              sha256: 'sha-clone',
              byteSize: 3,
              createdAt: now,
            ),
          );
      await _seedRole(
        fixture,
        space: space,
        id: 'preset-role',
        name: '预设角色',
        sourceKind: VoiceSourceKind.presetCopy.name,
        presetVoiceId: '冰糖',
        designPrompt: null,
      );
      await _seedRole(
        fixture,
        space: space,
        id: 'clone-role',
        name: '克隆角色',
        sourceKind: VoiceSourceKind.clone.name,
        designPrompt: null,
        sampleAssetId: 'clone-asset',
      );

      await fixture.service.run(space);

      final preset =
          await (fixture.db.select(fixture.db.voiceProfiles)..where(
                (table) => table.id.equals('legacy-role-voice:preset-role'),
              ))
              .getSingle();
      expect(preset.presetVoiceId, '冰糖');
      expect(preset.designPrompt, isNull);
      expect(preset.sampleAssetId, isNull);
      final clone =
          await (fixture.db.select(fixture.db.voiceProfiles)..where(
                (table) => table.id.equals('legacy-role-voice:clone-role'),
              ))
              .getSingle();
      expect(clone.presetVoiceId, isNull);
      expect(clone.designPrompt, isNull);
      expect(clone.sampleAssetId, 'clone-asset');
      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
    },
  );

  test(
    'invalid legacy voice falls back but leaves migration marker unset',
    () async {
      Object? capturedError;
      String? capturedSource;
      await fixture.close();
      fixture = _MigrationFixture(
        onError: (error, stackTrace, source) {
          capturedError = error;
          capturedSource = source;
        },
      );
      await _seedRole(
        fixture,
        space: space,
        id: 'broken-role',
        name: '仍可读取',
        sourceKind: 'broken',
      );

      await expectLater(fixture.service.run(space), throwsArgumentError);

      expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
      expect(capturedError, isA<ArgumentError>());
      expect(capturedSource, 'conversation-role-voice-migration');
      expect(await _migrationMarker(fixture), isNull);
      final role = await fixture.db
          .select(fixture.db.conversationRoles)
          .getSingle();
      expect(role.name, '仍可读取');
      expect(role.directorPrompt, _legacyPrompt);
      final selection = await fixture.db
          .select(fixture.db.voiceSettings)
          .getSingle();
      expect(selection.enabledKind, VoiceSelectionKind.preset.name);
      expect(selection.enabledPresetVoiceId, defaultSystemVoiceId);
    },
  );

  test(
    'clone metadata without a sample file is not migrated or selected',
    () async {
      final now = fixture.clock();
      await fixture.db
          .into(fixture.db.voiceAssets)
          .insert(
            app_db.VoiceAssetsCompanion.insert(
              id: 'missing-clone-file',
              spaceId: space.value,
              kind: 'cloneSample',
              relativePath: 'spaces/guest/voices/missing.mp3',
              mimeType: 'audio/mpeg',
              sha256: 'sha-missing',
              byteSize: 3,
              createdAt: now,
            ),
          );
      await _seedRole(
        fixture,
        space: space,
        id: 'missing-clone-role',
        sourceKind: VoiceSourceKind.clone.name,
        designPrompt: null,
        sampleAssetId: 'missing-clone-file',
      );

      await expectLater(fixture.service.run(space), throwsArgumentError);

      expect(await fixture.db.select(fixture.db.voiceProfiles).get(), isEmpty);
      expect(await _migrationMarker(fixture), isNull);
      final selection = await fixture.db
          .select(fixture.db.voiceSettings)
          .getSingle();
      expect(selection.enabledKind, VoiceSelectionKind.preset.name);
      expect(selection.enabledPresetVoiceId, defaultSystemVoiceId);
    },
  );

  test(
    'damaged selected role cannot keep its legacy profile as default',
    () async {
      await _seedRole(
        fixture,
        space: space,
        id: 'broken-role',
        sourceKind: 'broken',
      );
      final now = fixture.clock();
      await fixture.db
          .into(fixture.db.voiceProfiles)
          .insert(
            app_db.VoiceProfilesCompanion.insert(
              id: 'broken-role',
              spaceId: space.value,
              name: '旧声音',
              sourceKind: VoiceSourceKind.design.name,
              designPrompt: const Value('旧设计'),
              playbackRate: 1,
              emotion: '',
              accent: '',
              customInstruction: '',
              createdAt: now,
              updatedAt: now,
            ),
          );
      await fixture.db
          .into(fixture.db.voiceSettings)
          .insert(
            app_db.VoiceSettingsCompanion.insert(
              spaceId: space.value,
              enabledKind: VoiceSelectionKind.custom.name,
              enabledProfileId: const Value('broken-role'),
              updatedAt: now,
            ),
          );

      await expectLater(fixture.service.run(space), throwsArgumentError);

      final selection = await fixture.db
          .select(fixture.db.voiceSettings)
          .getSingle();
      expect(selection.enabledKind, VoiceSelectionKind.preset.name);
      expect(selection.enabledPresetVoiceId, defaultSystemVoiceId);
      expect(await _migrationMarker(fixture), isNull);
    },
  );

  test(
    'an invalid selected voice falls back to the migrated default role voice',
    () async {
      await _seedRole(fixture, space: space, id: 'role-1');
      final now = fixture.clock();
      await fixture.db
          .into(fixture.db.conversationRoleSettings)
          .insert(
            app_db.ConversationRoleSettingsCompanion.insert(
              spaceId: space.value,
              defaultRoleId: const Value('role-1'),
              updatedAt: now,
            ),
          );
      await fixture.db
          .into(fixture.db.voiceSettings)
          .insert(
            app_db.VoiceSettingsCompanion.insert(
              spaceId: space.value,
              enabledKind: VoiceSelectionKind.custom.name,
              enabledProfileId: const Value('missing-profile'),
              updatedAt: now,
            ),
          );

      await fixture.service.run(space);

      final selection = await fixture.db
          .select(fixture.db.voiceSettings)
          .getSingle();
      expect(selection.enabledKind, VoiceSelectionKind.custom.name);
      expect(selection.enabledProfileId, 'legacy-role-voice:role-1');
    },
  );

  test(
    'only performance and legacy audio style become the custom instruction',
    () {
      final result = legacyAudioDirectionFrom(
        directorPrompt: _legacyPrompt,
        style: const VoiceStyle(
          pace: VoicePace.fast,
          emotion: '轻快',
          accent: '北方口音',
          role: '旁白',
          customInstruction: '重音落在动词上',
        ),
      );

      expect(result, contains('句尾放轻，停顿自然。'));
      expect(result, contains('轻快'));
      expect(result, contains('稍快'));
      expect(result, contains('北方口音'));
      expect(result, contains('旁白'));
      expect(result, contains('重音落在动词上'));
      expect(result, isNot(contains('独立书店老板')));
      expect(result, isNot(contains('熟客')));
      expect(result, isNot(contains('先接住对方')));
      expect(result, isNot(contains('简短温和')));
      expect(result, isNot(contains('温和提醒')));
      expect(result, isNot(contains('不要替用户回答')));
    },
  );
}
