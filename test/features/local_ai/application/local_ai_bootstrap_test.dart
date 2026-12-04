import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_bootstrap.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_voice_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

final class _BootstrapFixture {
  _BootstrapFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.voices,
    required this.assets,
    required this.sessions,
    required this.roles,
    required this.migration,
    required this.voiceMigration,
    required this.bootstrap,
  });

  static Future<_BootstrapFixture> create() async {
    final root = await Directory.systemTemp.createTemp('local-ai-bootstrap-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final voices = LocalVoiceRepository(db);
    final assets = VoiceAssetRepository(db, files);
    final roles = ConversationRoleRepository(db);
    final sessions = LocalSessionRepository(db, files, assets);
    final migration = ConversationRoleMigrationService(
      database: db,
      roles: roles,
    );
    final voiceMigration = ConversationRoleVoiceMigrationService(
      database: db,
      files: files,
    );
    return _BootstrapFixture(
      root: root,
      db: db,
      files: files,
      voices: voices,
      assets: assets,
      sessions: sessions,
      roles: roles,
      migration: migration,
      voiceMigration: voiceMigration,
      bootstrap: LocalAiBootstrap(
        database: db,
        sessions: sessions,
        files: files,
        migration: migration,
        voiceMigration: voiceMigration,
      ),
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final LocalVoiceRepository voices;
  final VoiceAssetRepository assets;
  final LocalSessionRepository sessions;
  final ConversationRoleRepository roles;
  final ConversationRoleMigrationService migration;
  final ConversationRoleVoiceMigrationService voiceMigration;
  final LocalAiBootstrap bootstrap;

  Future<ConversationRoleResolution> defaultRoleResolution(
    SpaceId space,
  ) async {
    final role = await roles.ensureDefaultRole(space);
    return (await roles.resolveRole(space, role.id))!;
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

void main() {
  late _BootstrapFixture fixture;

  setUp(() async {
    fixture = await _BootstrapFixture.create();
  });

  tearDown(() async {
    await fixture.close();
  });

  test('bootstrap recovers state and removes only orphan files', () async {
    final space = SpaceId.guest();
    final session = await fixture.sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await fixture.defaultRoleResolution(space),
      voice: VoiceSnapshot.forTest(),
      autoPlay: true,
    );
    final assistant = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );
    await fixture.sessions.updateAssistantMessage(
      space: space,
      messageId: assistant.id,
      text: 'Partial',
      status: LocalMessageStatus.streaming,
    );
    final segment = await fixture.sessions.ensureAudioSegment(
      space: space,
      sessionId: session.id,
      messageId: assistant.id,
      seq: 1,
      text: 'Partial',
    );
    final audioPath = await fixture.files.writeAudioSegment(
      space: space,
      sessionId: session.id,
      messageId: assistant.id,
      seq: 1,
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    await fixture.sessions.updateAudioSegment(
      space: space,
      segmentId: segment.id,
      status: LocalAudioStatus.ready,
      relativePath: audioPath,
    );

    await fixture.sessions.ensureAudioSegment(
      space: space,
      sessionId: session.id,
      messageId: assistant.id,
      seq: 2,
      text: 'Still pending',
    );
    final referencedAsset = await fixture.assets.createCloneAsset(
      space: space,
      bytes: Uint8List.fromList([4, 5, 6]),
      mimeType: 'audio/mpeg',
      fileName: 'keep.mp3',
    );
    await fixture.voices.createProfile(
      space: space,
      name: '保留样本的声音',
      sourceKind: VoiceSourceKind.clone,
      sampleAssetId: referencedAsset.id,
      style: const VoiceStyle(),
    );
    const fields = DirectorFields(
      identity: '你是语言伙伴。',
      speechHabits: '自然回应。',
      performance: '语速平稳。',
      languagePractice: '使用目标语言。',
    );
    await fixture.roles.createRole(
      space,
      ConversationRoleDraft(
        name: 'Keep',
        tagline: '保留克隆样本',
        templateId: 'patient_tutor',
        directorPrompt: '''【角色】
Keep
你是语言伙伴。

【说话习惯】
自然回应。

【表演】
语速平稳。

【语言练习】
使用目标语言。''',
        directorFields: fields,
      ),
    );
    final orphanAsset = await fixture.assets.createCloneAsset(
      space: space,
      bytes: Uint8List.fromList([7, 8, 9]),
      mimeType: 'audio/mpeg',
      fileName: 'orphan.mp3',
    );
    final stagedOrphan = await fixture.files.stageImportSample(
      space: space,
      token: 'stale-token',
      extension: 'mp3',
      bytes: Uint8List.fromList([10, 11]),
    );

    final report = await fixture.bootstrap.run();

    final marker =
        await (fixture.db.select(fixture.db.syncState)..where(
              (table) => table.key.equals(
                ConversationRoleMigrationService.migrationKey,
              ),
            ))
            .getSingleOrNull();
    expect(marker?.value, 'true');
    final voiceMarker =
        await (fixture.db.select(fixture.db.syncState)..where(
              (table) => table.key.equals(
                ConversationRoleVoiceMigrationService.migrationKey,
              ),
            ))
            .getSingleOrNull();
    expect(voiceMarker?.value, 'true');
    expect(report.interruptedMessages, 1);
    expect(report.missingAudioSegments, 1);
    expect(report.removedOrphanFiles, 2);
    expect(await fixture.files.resolveRelative(audioPath), isNotNull);
    expect(await fixture.files.resolveRelative(stagedOrphan), isNull);
    expect(
      await fixture.files.resolveRelative(orphanAsset.relativePath),
      isNull,
    );
    expect(
      await fixture.files.resolveRelative(referencedAsset.relativePath),
      isNotNull,
    );
    final assetRows = await fixture.db.select(fixture.db.voiceAssets).get();
    expect(assetRows.single.id, referencedAsset.id);

    final second = await fixture.bootstrap.run();
    expect(second.interruptedMessages, 0);
    expect(second.missingAudioSegments, 0);
    expect(second.removedOrphanFiles, 0);
  });

  test(
    'bootstrap keeps a clone sample referenced only by a legacy profile',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([21, 22, 23]),
        mimeType: 'audio/mpeg',
        fileName: 'legacy-profile.mp3',
      );
      await fixture.voices.createProfile(
        space: space,
        name: '旧版克隆音色',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
        style: const VoiceStyle(),
      );

      // Deleting the migrated role leaves the legacy profile as the only
      // reference to the shared sample.
      await fixture.roles.ensureDefaultRole(space);
      final cloneRole = await fixture.roles.createRole(
        space,
        ConversationRoleDraft(
          name: '迁移角色',
          tagline: '共享旧样本',
          templateId: 'patient_tutor',
          directorPrompt: '【角色】\n迁移角色\n共享旧样本。',
          directorFields: const DirectorFields(
            identity: '迁移。',
            speechHabits: '自然。',
            performance: '平稳。',
            languagePractice: '使用目标语言。',
          ),
        ),
      );
      await fixture.roles.deleteRole(space, cloneRole.id);

      await fixture.bootstrap.run();

      final assetRows = await fixture.db.select(fixture.db.voiceAssets).get();
      expect(assetRows.map((row) => row.id), contains(asset.id));
      expect(
        await fixture.files.resolveRelative(asset.relativePath),
        isNotNull,
      );
      expect(await fixture.assets.readCloneSample(space, asset.id), [
        21,
        22,
        23,
      ]);
    },
  );

  test(
    'records a failed best-effort role migration without aborting startup',
    () async {
      Object? capturedError;
      String? capturedSource;
      final bootstrap = LocalAiBootstrap(
        database: fixture.db,
        sessions: fixture.sessions,
        files: fixture.files,
        migration: _FailingConversationRoleMigration(
          database: fixture.db,
          roles: fixture.roles,
        ),
        voiceMigration: fixture.voiceMigration,
        onError: (error, stackTrace, source) {
          capturedError = error;
          capturedSource = source;
        },
      );

      final report = await bootstrap.run();

      expect(report.interruptedMessages, 0);
      expect(capturedError, isA<StateError>());
      expect(capturedSource, 'conversation-role-migration');
    },
  );

  test('voice migration observes the repaired text role', () async {
    String? promptSeenByVoiceMigration;
    final now = DateTime.utc(2026, 11, 2, 10);
    await fixture.db
        .into(fixture.db.conversationRoles)
        .insert(
          app_db.ConversationRolesCompanion.insert(
            id: 'legacy-order-role',
            spaceId: SpaceId.guest().value,
            name: '旧角色',
            tagline: const drift.Value(''),
            templateId: 'legacy_voice',
            directorPrompt: '',
            directorFieldsJson: const drift.Value('{}'),
            sourceKind: VoiceSourceKind.design.name,
            designPrompt: const drift.Value('温暖的声音'),
            playbackRate: const drift.Value(1),
            emotion: const drift.Value(''),
            accent: const drift.Value(''),
            customInstruction: const drift.Value(''),
            createdAt: now,
            updatedAt: now,
          ),
        );
    final voiceMigration = _ObservingConversationRoleVoiceMigration(
      database: fixture.db,
      files: fixture.files,
      onPrompt: (prompt) => promptSeenByVoiceMigration = prompt,
    );
    final bootstrap = LocalAiBootstrap(
      database: fixture.db,
      sessions: fixture.sessions,
      files: fixture.files,
      migration: fixture.migration,
      voiceMigration: voiceMigration,
    );

    await bootstrap.run();

    expect(promptSeenByVoiceMigration, isNotEmpty);
    expect(
      await (fixture.db.select(fixture.db.voiceProfiles)..where(
            (table) => table.id.equals('legacy-role-voice:legacy-order-role'),
          ))
          .getSingleOrNull(),
      isNotNull,
    );
  });

  test(
    'records a failed best-effort voice migration without aborting startup',
    () async {
      Object? capturedError;
      String? capturedSource;
      final bootstrap = LocalAiBootstrap(
        database: fixture.db,
        sessions: fixture.sessions,
        files: fixture.files,
        migration: fixture.migration,
        voiceMigration: _FailingConversationRoleVoiceMigration(
          database: fixture.db,
          files: fixture.files,
        ),
        onError: (error, stackTrace, source) {
          capturedError = error;
          capturedSource = source;
        },
      );

      final report = await bootstrap.run();

      expect(report.interruptedMessages, 0);
      expect(capturedError, isA<StateError>());
      expect(capturedSource, 'conversation-role-voice-migration');
    },
  );

  test(
    'failed voice migration preserves clone assets for the next retry',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([31, 32, 33]),
        mimeType: 'audio/mpeg',
        fileName: 'retry-clone.mp3',
      );
      final now = DateTime.utc(2026, 11, 2, 11);
      await fixture.db
          .into(fixture.db.conversationRoles)
          .insert(
            app_db.ConversationRolesCompanion.insert(
              id: 'legacy-clone-role',
              spaceId: space.value,
              name: '旧克隆角色',
              tagline: const drift.Value('旧角色'),
              templateId: 'legacy_voice',
              directorPrompt: '【角色】\n旧克隆角色\n\n【表演】\n句尾放轻。',
              directorFieldsJson: const drift.Value('{}'),
              sourceKind: VoiceSourceKind.clone.name,
              sampleAssetId: drift.Value(asset.id),
              playbackRate: const drift.Value(1),
              emotion: const drift.Value(''),
              accent: const drift.Value(''),
              customInstruction: const drift.Value(''),
              createdAt: now,
              updatedAt: now,
            ),
          );
      final firstRun = LocalAiBootstrap(
        database: fixture.db,
        sessions: fixture.sessions,
        files: fixture.files,
        migration: fixture.migration,
        voiceMigration: _FailingConversationRoleVoiceMigration(
          database: fixture.db,
          files: fixture.files,
        ),
      );

      await firstRun.run();

      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
      expect(await fixture.assets.readCloneSample(space, asset.id), [
        31,
        32,
        33,
      ]);
      expect(
        await (fixture.db.select(fixture.db.voiceProfiles)..where(
              (table) => table.id.equals('legacy-role-voice:legacy-clone-role'),
            ))
            .getSingleOrNull(),
        isNull,
      );

      await fixture.bootstrap.run();

      final profile =
          await (fixture.db.select(fixture.db.voiceProfiles)..where(
                (table) =>
                    table.id.equals('legacy-role-voice:legacy-clone-role'),
              ))
              .getSingle();
      expect(profile.sampleAssetId, asset.id);
      expect(await fixture.assets.readCloneSample(space, asset.id), [
        31,
        32,
        33,
      ]);
    },
  );

  test(
    'completed voice migration still protects legacy role sample references',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([41, 42, 43]),
        mimeType: 'audio/mpeg',
        fileName: 'legacy-role-reference.mp3',
      );
      final now = DateTime.utc(2026, 11, 2, 12);
      await fixture.db
          .into(fixture.db.conversationRoles)
          .insert(
            app_db.ConversationRolesCompanion.insert(
              id: 'legacy-only-reference',
              spaceId: space.value,
              name: '旧角色引用',
              templateId: 'legacy_voice',
              directorPrompt: '【角色】\n旧角色引用',
              sourceKind: VoiceSourceKind.clone.name,
              sampleAssetId: drift.Value(asset.id),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await fixture.db
          .into(fixture.db.syncState)
          .insert(
            app_db.SyncStateCompanion.insert(
              key: ConversationRoleVoiceMigrationService.migrationKey,
              value: const drift.Value('true'),
              updatedAt: drift.Value(now),
            ),
          );

      await fixture.bootstrap.run();

      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
      expect(await fixture.assets.readCloneSample(space, asset.id), [
        41,
        42,
        43,
      ]);
    },
  );
}

final class _FailingConversationRoleMigration
    extends ConversationRoleMigrationService {
  _FailingConversationRoleMigration({
    required super.database,
    required super.roles,
  });

  @override
  Future<void> run(SpaceId space) async {
    throw StateError('conversation-role-migration-failed');
  }
}

final class _FailingConversationRoleVoiceMigration
    extends ConversationRoleVoiceMigrationService {
  _FailingConversationRoleVoiceMigration({
    required super.database,
    required super.files,
  });

  @override
  Future<void> run(SpaceId space) async {
    throw StateError('conversation-role-voice-migration-failed');
  }
}

final class _ObservingConversationRoleVoiceMigration
    extends ConversationRoleVoiceMigrationService {
  _ObservingConversationRoleVoiceMigration({
    required this.database,
    required this.files,
    required this.onPrompt,
  }) : super(database: database, files: files);

  final app_db.AppDatabase database;
  final LocalAiFileStore files;
  final void Function(String prompt) onPrompt;

  @override
  Future<void> run(SpaceId space) async {
    final role =
        await (database.select(database.conversationRoles)..where(
              (table) =>
                  table.id.equals('legacy-order-role') &
                  table.spaceId.equals(space.value),
            ))
            .getSingle();
    onPrompt(role.directorPrompt);
    await super.run(space);
  }
}
