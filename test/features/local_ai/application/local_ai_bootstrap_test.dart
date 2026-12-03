import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_bootstrap.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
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
      voices: voices,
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
      bootstrap: LocalAiBootstrap(
        database: db,
        sessions: sessions,
        files: files,
        migration: migration,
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
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: referencedAsset.id,
        style: const VoiceStyle(),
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
          sourceKind: VoiceSourceKind.clone,
          sampleAssetId: asset.id,
          style: const VoiceStyle(),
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
          voices: fixture.voices,
        ),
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
}

final class _FailingConversationRoleMigration
    extends ConversationRoleMigrationService {
  _FailingConversationRoleMigration({
    required super.database,
    required super.roles,
    required super.voices,
  });

  @override
  Future<void> run(SpaceId space) async {
    throw StateError('conversation-role-migration-failed');
  }
}
