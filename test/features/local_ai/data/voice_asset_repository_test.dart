import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

final class _VoiceAssetFixture {
  _VoiceAssetFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.assets,
    required this.voices,
  });

  static Future<_VoiceAssetFixture> create() async {
    final root = await Directory.systemTemp.createTemp('local-ai-assets-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    return _VoiceAssetFixture(
      root: root,
      db: db,
      files: files,
      assets: VoiceAssetRepository(db, files),
      voices: LocalVoiceRepository(db),
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final VoiceAssetRepository assets;
  final LocalVoiceRepository voices;

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

void main() {
  late _VoiceAssetFixture fixture;

  setUp(() async {
    fixture = await _VoiceAssetFixture.create();
  });

  tearDown(() async {
    await fixture.close();
  });

  test('createCloneAsset stores bytes and metadata under the space', () async {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final asset = await fixture.assets.createCloneAsset(
      space: SpaceId.forUser(5),
      bytes: bytes,
      mimeType: 'audio/mpeg',
      fileName: 'voice.mp3',
    );

    expect(asset.spaceId, SpaceId.forUser(5));
    expect(asset.byteSize, bytes.length);
    expect(asset.sha256, sha256.convert(bytes).toString());
    expect(asset.relativePath, startsWith('spaces/user_5/voices/'));
    expect(
      await fixture.assets.readCloneSample(asset.spaceId, asset.id),
      bytes,
    );

    final rows = await fixture.db.select(fixture.db.voiceAssets).get();
    expect(rows, hasLength(1));
    expect(rows.single.kind, 'cloneSample');
  });

  test(
    'clone asset remains while a legacy voice profile references it',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/mpeg',
        fileName: 'voice.mp3',
      );
      await fixture.voices.createProfile(
        space: space,
        name: 'Clone',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
        style: const VoiceStyle(),
      );

      await fixture.assets.deleteIfUnreferenced(space, asset.id);

      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
      expect(await fixture.assets.readCloneSample(space, asset.id), [1, 2, 3]);
    },
  );

  test(
    'clone asset remains while a legacy role column references it',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/mpeg',
        fileName: 'voice.mp3',
      );
      const fields = DirectorFields(
        identity: '你是语言伙伴。',
        speechHabits: '自然回应。',
        performance: '语速平稳。',
        languagePractice: '使用目标语言。',
      );
      final roles = ConversationRoleRepository(fixture.db);
      final role = await roles.createRole(
        space,
        ConversationRoleDraft(
          name: 'Clone role',
          tagline: '保留克隆样本',
          templateId: 'patient_tutor',
          directorPrompt: '''【角色】
Clone role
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
      await (fixture.db.update(
        fixture.db.conversationRoles,
      )..where((table) => table.id.equals(role.id))).write(
        app_db.ConversationRolesCompanion(sampleAssetId: Value(asset.id)),
      );

      await fixture.assets.deleteIfUnreferenced(space, asset.id);

      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
      expect(await fixture.assets.readCloneSample(space, asset.id), [1, 2, 3]);
    },
  );

  test('clone asset remains while any session references it', () async {
    final space = SpaceId.guest();
    final asset = await fixture.assets.createCloneAsset(
      space: space,
      bytes: Uint8List.fromList([1, 2, 3]),
      mimeType: 'audio/wav',
      fileName: 'voice.wav',
    );
    final now = DateTime.utc(2026, 10, 20, 12);
    await fixture.db
        .into(fixture.db.chatSessions)
        .insert(
          app_db.ChatSessionsCompanion.insert(
            id: 'session-1',
            spaceId: space.value,
            title: 'Clone session',
            mode: LocalChatMode.general.name,
            voiceSnapshotJson: '{}',
            snapshotVoiceAssetId: Value(asset.id),
            autoPlay: true,
            status: 'active',
            createdAt: now,
            updatedAt: now,
          ),
        );

    await fixture.assets.deleteIfUnreferenced(space, asset.id);

    expect(await fixture.db.select(fixture.db.voiceAssets).get(), hasLength(1));
    expect(await fixture.assets.readCloneSample(space, asset.id), isNotNull);
  });

  test('unreferenced clone asset removes both metadata and file', () async {
    final space = SpaceId.guest();
    final asset = await fixture.assets.createCloneAsset(
      space: space,
      bytes: Uint8List.fromList([1, 2, 3]),
      mimeType: 'audio/mpeg',
      fileName: 'voice.mp3',
    );
    expect(await fixture.files.resolveRelative(asset.relativePath), isNotNull);

    await fixture.assets.deleteIfUnreferenced(space, asset.id);

    expect(await fixture.db.select(fixture.db.voiceAssets).get(), isEmpty);
    expect(await fixture.files.resolveRelative(asset.relativePath), isNull);
  });

  test('clone assets in another space are invisible', () async {
    final asset = await fixture.assets.createCloneAsset(
      space: SpaceId.guest(),
      bytes: Uint8List.fromList([1, 2, 3]),
      mimeType: 'audio/mpeg',
      fileName: 'voice.mp3',
    );

    expect(
      await fixture.assets.readCloneSample(SpaceId.forUser(9), asset.id),
      isNull,
    );
    await fixture.assets.deleteIfUnreferenced(SpaceId.forUser(9), asset.id);
    expect(await fixture.db.select(fixture.db.voiceAssets).get(), hasLength(1));
  });

  test('rejects mismatched MIME types, extensions and empty bytes', () async {
    await expectLater(
      fixture.assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: Uint8List.fromList([1]),
        mimeType: 'audio/wav',
        fileName: 'voice.mp3',
      ),
      throwsArgumentError,
    );
    await expectLater(
      fixture.assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: Uint8List.fromList([1]),
        mimeType: 'audio/mpeg',
        fileName: 'voice.m4a',
      ),
      throwsArgumentError,
    );
    await expectLater(
      fixture.assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: Uint8List(0),
        mimeType: 'audio/mpeg',
        fileName: 'voice.mp3',
      ),
      throwsArgumentError,
    );
    expect(await fixture.db.select(fixture.db.voiceAssets).get(), isEmpty);
    expect(await fixture.files.listFilesUnder('spaces'), isEmpty);
  });

  test(
    'asset repository provider uses injected storage and database',
    () async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(fixture.db),
          localAiFileStoreProvider.overrideWithValue(fixture.files),
        ],
      );
      addTearDown(container.dispose);

      final assets = container.read(voiceAssetRepositoryProvider);
      final asset = await assets.createCloneAsset(
        space: SpaceId.guest(),
        bytes: Uint8List.fromList([7, 8]),
        mimeType: 'audio/mpeg',
        fileName: 'provider.mp3',
      );

      expect(await assets.readCloneSample(SpaceId.guest(), asset.id), [7, 8]);
    },
  );
}
