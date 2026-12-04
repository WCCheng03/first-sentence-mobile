import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_bootstrap.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_voice_migration_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/legacy_local_space_migration.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

final _now = DateTime.utc(2026, 10, 22, 12);

void main() {
  late AppDatabase db;
  late Directory root;
  late LocalAiFileStore files;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('legacy-local-space-');
    files = LocalAiFileStore(root);
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('legacy profile and chat rows move to guest', () async {
    await _seedVoiceProfile(
      db,
      id: 'profile-7',
      spaceId: 'user:7',
      name: '旧账号',
    );
    await _seedChatSession(db, id: 'session-7', spaceId: 'user:7');

    final report = await LegacyLocalSpaceMigration(db: db, files: files).run();

    expect(report.movedRows, 2);
    expect(report.conflicts, isEmpty);
    expect((await db.select(db.voiceProfiles).get()).single.spaceId, 'guest');
    expect((await db.select(db.chatSessions).get()).single.spaceId, 'guest');
    expect(
      (await db.select(db.syncState).get()).single.key,
      'legacy_local_space_migration_v1',
    );
  });

  test(
    'conflicting guest row is preserved and legacy row is left intact',
    () async {
      await _seedVoiceSetting(
        db,
        spaceId: 'guest',
        enabledKind: 'preset',
        enabledPresetVoiceId: '本机',
      );
      await _seedVoiceSetting(
        db,
        spaceId: 'user:7',
        enabledKind: 'custom',
        enabledProfileId: '旧账号',
      );

      final report = await LegacyLocalSpaceMigration(
        db: db,
        files: files,
      ).run();

      expect(report.conflicts, isNotEmpty);
      expect(
        (await db.select(db.voiceSettings).get()).map(
          (row) => (row.spaceId, row.enabledKind),
        ),
        containsAll([('guest', 'preset'), ('user:7', 'custom')]),
      );
    },
  );

  test('conversation roles move while guest settings win a conflict', () async {
    await _seedConversationRole(
      db,
      id: 'guest-role',
      spaceId: 'guest',
      name: 'Guest role',
    );
    await _seedConversationRole(
      db,
      id: 'legacy-role',
      spaceId: 'user:7',
      name: 'Legacy role',
    );
    await _seedConversationRoleSetting(
      db,
      spaceId: 'guest',
      defaultRoleId: 'guest-role',
      updatedAt: _now,
    );
    await _seedConversationRoleSetting(
      db,
      spaceId: 'user:7',
      defaultRoleId: 'legacy-role',
      updatedAt: _now.subtract(const Duration(hours: 1)),
    );

    final report = await LegacyLocalSpaceMigration(db: db, files: files).run();

    expect(report.conflicts, contains('conversation_role_settings:user:7'));
    final roles = await db.select(db.conversationRoles).get();
    expect(roles.singleWhere((row) => row.id == 'guest-role').spaceId, 'guest');
    expect(
      roles.singleWhere((row) => row.id == 'legacy-role').spaceId,
      'guest',
    );
    final settings = await db.select(db.conversationRoleSettings).get();
    expect(
      settings.singleWhere((row) => row.spaceId == 'guest').defaultRoleId,
      'guest-role',
    );
    expect(
      settings.singleWhere((row) => row.spaceId == 'user:7').defaultRoleId,
      'legacy-role',
    );
  });

  test(
    'a newer legacy conflict wins while both rows remain preserved',
    () async {
      await _seedVoiceSetting(
        db,
        spaceId: 'guest',
        enabledKind: 'preset',
        enabledPresetVoiceId: '本机',
        updatedAt: _now.subtract(const Duration(hours: 1)),
      );
      await _seedVoiceSetting(
        db,
        spaceId: 'user:7',
        enabledKind: 'custom',
        enabledProfileId: '旧账号',
        updatedAt: _now,
      );

      final report = await LegacyLocalSpaceMigration(
        db: db,
        files: files,
      ).run();

      final rows = await db.select(db.voiceSettings).get();
      expect(
        rows.singleWhere((row) => row.spaceId == 'guest').enabledKind,
        'custom',
      );
      expect(
        rows.singleWhere((row) => row.spaceId == 'user:7').enabledKind,
        'preset',
      );
      expect(
        rows.singleWhere((row) => row.spaceId == 'user:7').enabledPresetVoiceId,
        '本机',
      );
      expect(report.conflicts, contains('voice_settings:user:7'));
    },
  );

  test(
    'a database row-migration failure rolls back and writes no marker',
    () async {
      await _seedVoiceProfile(
        db,
        id: 'profile-7',
        spaceId: 'user:7',
        name: '旧账号',
      );
      await _seedChatSession(db, id: 'session-7', spaceId: 'user:7');
      await db.customStatement(
        'CREATE TRIGGER fail_chat_session_update '
        'BEFORE UPDATE ON chat_sessions '
        "BEGIN SELECT RAISE(ABORT, 'injected migration failure'); END;",
      );

      await expectLater(
        LegacyLocalSpaceMigration(db: db, files: files).run(),
        throwsA(isA<Exception>()),
      );

      expect(
        (await db.select(db.voiceProfiles).get()).single.spaceId,
        'user:7',
      );
      expect((await db.select(db.chatSessions).get()).single.spaceId, 'user:7');
      expect(await db.select(db.syncState).get(), isEmpty);
    },
  );

  test('legacy files are copied without overwriting guest files', () async {
    final legacyOnly = await files.writeCloneSample(
      space: SpaceId.forUser(7),
      assetId: 'legacy-only',
      extension: 'mp3',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    final conflicting = await files.writeCloneSample(
      space: SpaceId.forUser(7),
      assetId: 'conflicting',
      extension: 'wav',
      bytes: Uint8List.fromList([4, 5, 6]),
    );
    await files.writeCloneSample(
      space: SpaceId.guest(),
      assetId: 'conflicting',
      extension: 'wav',
      bytes: Uint8List.fromList([9, 9, 9]),
    );

    final report = await LegacyLocalSpaceMigration(db: db, files: files).run();

    expect(report.copiedFiles, 1);
    expect(report.conflicts, isNotEmpty);
    expect(await files.readRelative('spaces/guest/voices/legacy-only.mp3'), [
      1,
      2,
      3,
    ]);
    expect(await files.readRelative('spaces/guest/voices/conflicting.wav'), [
      9,
      9,
      9,
    ]);
    expect(await files.readRelative(legacyOnly), [1, 2, 3]);
    expect(await files.readRelative(conflicting), [4, 5, 6]);
  });

  test('migration runs once', () async {
    await _seedVoiceProfile(
      db,
      id: 'profile-7',
      spaceId: 'user:7',
      name: '旧账号',
    );

    final first = await LegacyLocalSpaceMigration(db: db, files: files).run();
    final second = await LegacyLocalSpaceMigration(db: db, files: files).run();

    expect(first.movedRows, 1);
    expect(second.movedRows, 0);
    expect(second.copiedFiles, 0);
    expect(second.conflicts, isEmpty);
  });

  test(
    'one damaged legacy file does not abort rows or retry on every run',
    () async {
      final good = await files.writeCloneSample(
        space: SpaceId.forUser(7),
        assetId: 'good',
        extension: 'mp3',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final broken = await files.writeCloneSample(
        space: SpaceId.forUser(7),
        assetId: 'broken',
        extension: 'mp3',
        bytes: Uint8List.fromList([4, 5, 6]),
      );
      await _seedVoiceProfile(
        db,
        id: 'profile-7',
        spaceId: 'user:7',
        name: '旧账号',
      );
      await _seedVoiceAsset(
        db,
        id: 'asset-good',
        spaceId: 'user:7',
        relativePath: good,
      );
      await _seedVoiceAsset(
        db,
        id: 'asset-broken',
        spaceId: 'user:7',
        relativePath: broken,
      );

      final store = _PartiallyFailingStore(files, {broken});
      final report = await LegacyLocalSpaceMigration(
        db: db,
        files: store,
      ).run();

      expect(report.copiedFiles, 1);
      expect(report.failedFiles, hasLength(1));
      expect(report.failedFiles.single, contains('broken.mp3'));
      expect(report.conflicts, isEmpty);
      // The row move is independent of the damaged file.
      expect(report.movedRows, 3);
      // Only the successfully copied file is repointed at its guest copy.
      final assets = await db.select(db.voiceAssets).get();
      expect(
        assets.singleWhere((row) => row.id == 'asset-good').relativePath,
        'spaces/guest/voices/good.mp3',
      );
      expect(
        assets.singleWhere((row) => row.id == 'asset-broken').relativePath,
        broken,
      );
      // The damaged source file itself is preserved.
      expect(await files.readRelative(broken), [4, 5, 6]);

      // The marker is written despite the failure, so the batch is never
      // retried on every startup.
      final second = await LegacyLocalSpaceMigration(
        db: db,
        files: store,
      ).run();
      expect(second.copiedFiles, 0);
      expect(second.failedFiles, isEmpty);
      expect(second.movedRows, 0);
    },
  );

  test(
    'migrated files survive bootstrap cleanup and stay replayable',
    () async {
      final sample = await files.writeCloneSample(
        space: SpaceId.forUser(7),
        assetId: 'asset-7',
        extension: 'mp3',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final segmentSample = await files.writeCloneSample(
        space: SpaceId.forUser(7),
        assetId: 'segment-7',
        extension: 'mp3',
        bytes: Uint8List.fromList([7, 8, 9]),
      );
      await _seedVoiceProfile(
        db,
        id: 'profile-7',
        spaceId: 'user:7',
        name: '旧账号',
        sampleAssetId: 'asset-7',
        sourceKind: 'clone',
      );
      await _seedConversationRole(
        db,
        id: 'profile-7',
        spaceId: 'user:7',
        name: '旧账号',
        sampleAssetId: 'asset-7',
        sourceKind: 'clone',
      );
      await _seedVoiceAsset(
        db,
        id: 'asset-7',
        spaceId: 'user:7',
        relativePath: sample,
      );
      await _seedChatSession(db, id: 'session-7', spaceId: 'user:7');
      await _seedChatMessage(
        db,
        id: 'msg-7',
        sessionId: 'session-7',
        spaceId: 'user:7',
      );
      await _seedAudioSegment(
        db,
        id: 'seg-7',
        sessionId: 'session-7',
        messageId: 'msg-7',
        spaceId: 'user:7',
        relativePath: segmentSample,
      );

      await LegacyLocalSpaceMigration(db: db, files: files).run();

      // Rows now reference the guest copies, not the legacy originals.
      expect(
        (await db.select(db.voiceAssets).get()).single.relativePath,
        'spaces/guest/voices/asset-7.mp3',
      );
      expect(
        (await db.select(db.audioSegments).get()).single.relativePath,
        'spaces/guest/voices/segment-7.mp3',
      );

      final sessions = LocalSessionRepository(
        db,
        files,
        VoiceAssetRepository(db, files),
      );
      final voices = LocalVoiceRepository(db);
      await LocalAiBootstrap(
        database: db,
        sessions: sessions,
        files: files,
        migration: ConversationRoleMigrationService(
          database: db,
          roles: ConversationRoleRepository(db),
        ),
        voiceMigration: ConversationRoleVoiceMigrationService(database: db),
      ).run();

      // The guest copies are referenced, so cleanup kept them and they replay
      // byte for byte.
      expect(await files.readRelative('spaces/guest/voices/asset-7.mp3'), [
        1,
        2,
        3,
      ]);
      expect(await files.readRelative('spaces/guest/voices/segment-7.mp3'), [
        7,
        8,
        9,
      ]);
      expect(await db.select(db.voiceAssets).get(), isNotEmpty);
    },
  );

  testWidgets('app startup runs the legacy migration', (tester) async {
    await _seedVoiceProfile(
      db,
      id: 'profile-7',
      spaceId: 'user:7',
      name: '旧账号',
    );

    // The bootstrap performs real file IO. Pumping the widget inside
    // runAsync keeps the provider chain out of the fake async zone that
    // testWidgets installs, so the startup migration actually completes.
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            localAiFileStoreProvider.overrideWithValue(files),
            learningHomeProvider.overrideWithValue(const AsyncData(null)),
          ],
          child: const FirstSentenceApp(),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(FirstSentenceApp)),
      );
      await container.read(localAiBootstrapProvider.future);
    });
    await tester.pump();

    expect(
      (await db.select(db.syncState).get()).map((row) => row.key),
      contains('legacy_local_space_migration_v1'),
    );
    expect((await db.select(db.voiceProfiles).get()).single.spaceId, 'guest');
  });
}

/// Store double whose copy step fails for selected sources, simulating a
/// damaged legacy file without depending on OS-level failure injection.
class _PartiallyFailingStore implements LocalAiFileStore {
  _PartiallyFailingStore(this.delegate, this.failingSources);

  final LocalAiFileStore delegate;
  final Set<String> failingSources;

  @override
  Future<bool> copyRelativeIfAbsent({
    required String sourceRelativePath,
    required String destinationRelativePath,
  }) {
    if (failingSources.contains(sourceRelativePath)) {
      throw const FileSystemException('damaged legacy file');
    }
    return delegate.copyRelativeIfAbsent(
      sourceRelativePath: sourceRelativePath,
      destinationRelativePath: destinationRelativePath,
    );
  }

  @override
  Future<List<String>> listFilesUnder(String relativePath) =>
      delegate.listFilesUnder(relativePath);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _seedVoiceProfile(
  AppDatabase db, {
  required String id,
  required String spaceId,
  required String name,
  String? sampleAssetId,
  String sourceKind = 'design',
}) {
  return db
      .into(db.voiceProfiles)
      .insert(
        VoiceProfilesCompanion.insert(
          id: id,
          spaceId: spaceId,
          name: name,
          sourceKind: sourceKind,
          playbackRate: 1,
          emotion: '',
          accent: '',
          customInstruction: '',
          createdAt: _now,
          updatedAt: _now,
          sampleAssetId: sampleAssetId == null
              ? const Value.absent()
              : Value(sampleAssetId),
        ),
      );
}

Future<void> _seedConversationRole(
  AppDatabase db, {
  required String id,
  required String spaceId,
  required String name,
  String? sampleAssetId,
  String sourceKind = 'design',
  DateTime? updatedAt,
}) {
  return db
      .into(db.conversationRoles)
      .insert(
        ConversationRolesCompanion.insert(
          id: id,
          spaceId: spaceId,
          name: name,
          tagline: const Value(''),
          templateId: 'legacy_voice',
          directorPrompt: '',
          directorFieldsJson: const Value('{}'),
          revision: const Value(1),
          sourceKind: sourceKind,
          designPrompt: sourceKind == 'design'
              ? const Value('迁移音色')
              : const Value.absent(),
          sampleAssetId: sampleAssetId == null
              ? const Value.absent()
              : Value(sampleAssetId),
          createdAt: _now,
          updatedAt: updatedAt ?? _now,
        ),
      );
}

Future<void> _seedConversationRoleSetting(
  AppDatabase db, {
  required String spaceId,
  required String defaultRoleId,
  required DateTime updatedAt,
}) {
  return db
      .into(db.conversationRoleSettings)
      .insert(
        ConversationRoleSettingsCompanion.insert(
          spaceId: spaceId,
          defaultRoleId: Value(defaultRoleId),
          updatedAt: updatedAt,
        ),
      );
}

Future<void> _seedVoiceAsset(
  AppDatabase db, {
  required String id,
  required String spaceId,
  required String relativePath,
}) {
  return db
      .into(db.voiceAssets)
      .insert(
        VoiceAssetsCompanion.insert(
          id: id,
          spaceId: spaceId,
          kind: 'clone',
          relativePath: relativePath,
          mimeType: 'audio/mpeg',
          sha256: 'sha-$id',
          byteSize: 3,
          createdAt: _now,
        ),
      );
}

Future<void> _seedVoiceSetting(
  AppDatabase db, {
  required String spaceId,
  required String enabledKind,
  String? enabledPresetVoiceId,
  String? enabledProfileId,
  DateTime? updatedAt,
}) {
  return db
      .into(db.voiceSettings)
      .insert(
        VoiceSettingsCompanion.insert(
          spaceId: spaceId,
          enabledKind: enabledKind,
          enabledPresetVoiceId: enabledPresetVoiceId == null
              ? const Value.absent()
              : Value(enabledPresetVoiceId),
          enabledProfileId: enabledProfileId == null
              ? const Value.absent()
              : Value(enabledProfileId),
          updatedAt: updatedAt ?? _now,
        ),
      );
}

Future<void> _seedChatSession(
  AppDatabase db, {
  required String id,
  required String spaceId,
}) {
  return db
      .into(db.chatSessions)
      .insert(
        ChatSessionsCompanion.insert(
          id: id,
          spaceId: spaceId,
          title: '旧对话',
          mode: 'general',
          voiceSnapshotJson: '{}',
          autoPlay: true,
          status: 'active',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _seedChatMessage(
  AppDatabase db, {
  required String id,
  required String sessionId,
  required String spaceId,
}) {
  return db
      .into(db.chatMessages)
      .insert(
        ChatMessagesCompanion.insert(
          id: id,
          sessionId: sessionId,
          spaceId: spaceId,
          seq: 1,
          role: 'user',
          textValue: '你好',
          status: 'complete',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _seedAudioSegment(
  AppDatabase db, {
  required String id,
  required String sessionId,
  required String messageId,
  required String spaceId,
  required String relativePath,
}) {
  return db
      .into(db.audioSegments)
      .insert(
        AudioSegmentsCompanion.insert(
          id: id,
          sessionId: sessionId,
          messageId: messageId,
          spaceId: spaceId,
          seq: 1,
          textValue: '你好',
          status: 'ready',
          relativePath: Value(relativePath),
          mimeType: const Value('audio/mpeg'),
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}
