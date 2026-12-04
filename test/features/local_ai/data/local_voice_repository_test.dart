import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';

final class LocalAiDbFixture {
  LocalAiDbFixture()
    : db = app_db.AppDatabase.forTesting(NativeDatabase.memory());

  final app_db.AppDatabase db;

  Future<void> close() => db.close();
}

Future<void> _insertCloneAsset(
  LocalAiDbFixture fixture, {
  required String id,
  required SpaceId space,
}) async {
  final now = DateTime.utc(2026, 10, 20, 12);
  await fixture.db
      .into(fixture.db.voiceAssets)
      .insert(
        app_db.VoiceAssetsCompanion.insert(
          id: id,
          spaceId: space.value,
          kind: 'cloneSample',
          relativePath: 'spaces/${space.pathSegment}/voices/$id.mp3',
          mimeType: 'audio/mpeg',
          sha256: 'sha-$id',
          byteSize: 3,
          createdAt: now,
        ),
      );
}

void main() {
  test('first read lazily creates mimo_default for each space', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);

    final guest = await repo.getSelection(SpaceId.guest());
    final user = await repo.getSelection(SpaceId.forUser(8));

    expect(guest.presetVoiceId, defaultSystemVoiceId);
    expect(user.presetVoiceId, defaultSystemVoiceId);
    expect(guest.kind, VoiceSelectionKind.preset);
    expect(user.kind, VoiceSelectionKind.preset);
    expect(
      await fixture.db.select(fixture.db.voiceSettings).get(),
      hasLength(2),
    );

    await repo.getSelection(SpaceId.guest());
    expect(
      await fixture.db.select(fixture.db.voiceSettings).get(),
      hasLength(2),
    );
  });

  test('profiles in one space are invisible in another', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);

    final profile = await repo.createProfile(
      space: SpaceId.guest(),
      name: '游客音色',
      sourceKind: VoiceSourceKind.design,
      designPrompt: '温柔',
      style: const VoiceStyle(),
    );

    expect(await repo.listProfiles(SpaceId.guest()), hasLength(1));
    expect(await repo.listProfiles(SpaceId.forUser(1)), isEmpty);
    expect(await repo.getProfile(SpaceId.forUser(1), profile.id), isNull);
  });

  test(
    'preset style edits are stored in place and feed the snapshot',
    () async {
      final fixture = LocalAiDbFixture();
      addTearDown(fixture.close);
      final repo = LocalVoiceRepository(fixture.db);

      await repo.enablePreset(SpaceId.guest(), 'Mia');
      await repo.savePresetStyle(
        space: SpaceId.guest(),
        presetVoiceId: 'Mia',
        style: const VoiceStyle(
          emotion: '活泼',
          pace: VoicePace.fast,
          accent: '粤语',
          role: '老师',
        ),
      );

      // Editing a preset creates no user profile row and keeps the selection.
      expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
      final selection = await repo.getSelection(SpaceId.guest());
      expect(selection.kind, VoiceSelectionKind.preset);
      expect(selection.presetVoiceId, 'Mia');

      final snapshot = await repo.resolveEnabledSnapshot(SpaceId.guest());
      expect(snapshot.style.emotion, '活泼');
      expect(snapshot.style.pace, VoicePace.fast);
      expect(snapshot.style.accent, '粤语');
      expect(snapshot.style.role, '老师');

      final styles = await repo.listPresetStyles(SpaceId.guest());
      expect(styles['Mia']!.emotion, '活泼');
      expect(styles['Mia']!.pace, VoicePace.fast);
      expect(styles['Mia']!.role, '老师');

      // 恢复默认 deletes the row; the snapshot reads as the factory voice again.
      await repo.resetPresetStyle(SpaceId.guest(), 'Mia');
      expect(await repo.getPresetStyle(SpaceId.guest(), 'Mia'), isNull);
      final restored = await repo.resolveEnabledSnapshot(SpaceId.guest());
      expect(restored.style.emotion, isEmpty);
      expect(restored.style.pace, VoicePace.natural);
      expect(restored.style.role, isEmpty);
    },
  );

  test('preset styles are scoped per space', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);

    await repo.savePresetStyle(
      space: SpaceId.guest(),
      presetVoiceId: 'Mia',
      style: const VoiceStyle(emotion: '温柔'),
    );

    expect(await repo.getPresetStyle(SpaceId.forUser(1), 'Mia'), isNull);
    final styles = await repo.listPresetStyles(SpaceId.guest());
    expect(styles.keys, ['Mia']);
  });
  test('deleting the enabled custom falls back to mimo_default', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);
    final profile = await repo.createProfile(
      space: SpaceId.guest(),
      name: 'A',
      sourceKind: VoiceSourceKind.design,
      designPrompt: 'A',
      style: const VoiceStyle(),
    );

    await repo.enableProfile(SpaceId.guest(), profile.id);
    await repo.deleteProfile(SpaceId.guest(), profile.id);

    final selection = await repo.getSelection(SpaceId.guest());
    expect(selection.kind, VoiceSelectionKind.preset);
    expect(selection.presetVoiceId, defaultSystemVoiceId);
  });

  test('ensureDefaultSelection repairs a missing enabled profile', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);
    await fixture.db
        .into(fixture.db.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            enabledKind: VoiceSelectionKind.custom.name,
            enabledPresetVoiceId: const Value(null),
            enabledProfileId: const Value('missing-profile'),
            updatedAt: DateTime.utc(2026, 10, 20, 12),
          ),
        );

    await repo.ensureDefaultSelection(SpaceId.guest());

    final selection = await repo.getSelection(SpaceId.guest());
    expect(selection.kind, VoiceSelectionKind.preset);
    expect(selection.presetVoiceId, defaultSystemVoiceId);
  });

  test('ensureDefaultSelection repairs a corrupt selection kind', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);
    await fixture.db
        .into(fixture.db.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: SpaceId.guest().value,
            enabledKind: 'corrupt',
            enabledPresetVoiceId: const Value('Mia'),
            enabledProfileId: const Value(null),
            updatedAt: DateTime.utc(2026, 10, 20, 12),
          ),
        );

    await repo.ensureDefaultSelection(SpaceId.guest());

    final selection = await repo.getSelection(SpaceId.guest());
    expect(selection.kind, VoiceSelectionKind.preset);
    expect(selection.presetVoiceId, defaultSystemVoiceId);
  });

  test('enabled preset resolves to a complete catalog snapshot', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);

    await repo.enablePreset(SpaceId.guest(), 'Mia');
    final snapshot = await repo.resolveEnabledSnapshot(SpaceId.guest());

    expect(snapshot.profileName, 'Mia');
    expect(snapshot.sourceKind, VoiceSourceKind.presetCopy);
    expect(snapshot.presetVoiceId, 'Mia');
    expect(snapshot.instructionVersion, 1);
  });

  test(
    'explicit preset selection ignores the currently enabled voice',
    () async {
      final fixture = LocalAiDbFixture();
      addTearDown(fixture.close);
      final repo = LocalVoiceRepository(fixture.db);
      await repo.enablePreset(SpaceId.guest(), defaultSystemVoiceId);

      final snapshot = await repo.resolveSelection(
        SpaceId.guest(),
        const VoiceSelection.preset('Mia'),
      );

      expect(snapshot.profileName, 'Mia');
      expect(snapshot.presetVoiceId, 'Mia');
      expect(
        (await repo.getSelection(SpaceId.guest())).presetVoiceId,
        defaultSystemVoiceId,
      );
    },
  );

  test('explicit custom selection is scoped to its owning space', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);
    final profile = await repo.createProfile(
      space: SpaceId.guest(),
      name: 'Only guest',
      sourceKind: VoiceSourceKind.design,
      designPrompt: 'A quiet narrator',
      style: const VoiceStyle(),
    );

    final snapshot = await repo.resolveSelection(
      SpaceId.guest(),
      VoiceSelection.custom(profile.id),
    );

    expect(snapshot.profileName, 'Only guest');
    await expectLater(
      repo.resolveSelection(
        SpaceId.forUser(1),
        VoiceSelection.custom(profile.id),
      ),
      throwsArgumentError,
    );
  });

  test('explicit unknown preset selection is rejected', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);

    await expectLater(
      repo.resolveSelection(
        SpaceId.guest(),
        const VoiceSelection.preset('missing-preset'),
      ),
      throwsArgumentError,
    );
  });

  test(
    'enabled custom snapshot is independent of later profile edits',
    () async {
      final fixture = LocalAiDbFixture();
      addTearDown(fixture.close);
      final repo = LocalVoiceRepository(fixture.db);
      final profile = await repo.createProfile(
        space: SpaceId.guest(),
        name: 'Design',
        sourceKind: VoiceSourceKind.design,
        designPrompt: 'A calm narrator',
        style: const VoiceStyle(
          playbackRate: 1.25,
          emotion: '温和',
          pace: VoicePace.slow,
          role: '旁白',
        ),
      );

      await repo.enableProfile(SpaceId.guest(), profile.id);
      final snapshot = await repo.resolveEnabledSnapshot(SpaceId.guest());
      await repo.updateProfile(
        space: SpaceId.guest(),
        profileId: profile.id,
        name: 'Changed',
        style: const VoiceStyle(playbackRate: 0.5),
      );

      expect(snapshot.profileName, 'Design');
      expect(snapshot.style.playbackRate, 1.25);
      expect(snapshot.style.pace, VoicePace.slow);
      expect(snapshot.style.role, '旁白');
      expect(snapshot.designPrompt, 'A calm narrator');

      final current = await repo.resolveEnabledSnapshot(SpaceId.guest());
      expect(current.profileName, 'Changed');
      expect(current.style.playbackRate, 0.5);
      expect(current.style.pace, VoicePace.natural);
      expect(current.style.role, isEmpty);
    },
  );

  test('clone snapshot includes the referenced sample hash', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);
    await _insertCloneAsset(fixture, id: 'asset-clone', space: SpaceId.guest());
    final profile = await repo.createProfile(
      space: SpaceId.guest(),
      name: 'Clone',
      sourceKind: VoiceSourceKind.clone,
      sampleAssetId: 'asset-clone',
      style: const VoiceStyle(),
    );

    await repo.enableProfile(SpaceId.guest(), profile.id);
    final snapshot = await repo.resolveEnabledSnapshot(SpaceId.guest());

    expect(snapshot.sourceKind, VoiceSourceKind.clone);
    expect(snapshot.sampleAssetId, 'asset-clone');
    expect(snapshot.sampleSha256, 'sha-asset-clone');
  });

  test('clone sample is not orphaned while a session references it', () async {
    final fixture = LocalAiDbFixture();
    addTearDown(fixture.close);
    final repo = LocalVoiceRepository(fixture.db);
    final space = SpaceId.guest();
    await _insertCloneAsset(fixture, id: 'asset-retained', space: space);
    final profile = await repo.createProfile(
      space: space,
      name: 'Clone',
      sourceKind: VoiceSourceKind.clone,
      sampleAssetId: 'asset-retained',
      style: const VoiceStyle(),
    );
    final now = DateTime.utc(2026, 10, 20, 13);
    await fixture.db
        .into(fixture.db.chatSessions)
        .insert(
          app_db.ChatSessionsCompanion.insert(
            id: 'session-1',
            spaceId: space.value,
            title: 'Clone session',
            mode: LocalChatMode.general.name,
            voiceSnapshotJson: '{}',
            snapshotVoiceAssetId: const Value('asset-retained'),
            autoPlay: true,
            status: 'active',
            createdAt: now,
            updatedAt: now,
          ),
        );

    final result = await repo.deleteProfile(space, profile.id);

    expect(result.orphanedSampleAssetId, isNull);
    expect(await fixture.db.select(fixture.db.voiceAssets).get(), hasLength(1));
  });

  test(
    'clone sample is not orphaned while a legacy role references it',
    () async {
      final fixture = LocalAiDbFixture();
      addTearDown(fixture.close);
      final repo = LocalVoiceRepository(fixture.db);
      final space = SpaceId.guest();
      await _insertCloneAsset(fixture, id: 'asset-role-retained', space: space);
      final profile = await repo.createProfile(
        space: space,
        name: 'Clone',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: 'asset-role-retained',
        style: const VoiceStyle(),
      );
      final now = DateTime.utc(2026, 10, 20, 13);
      await fixture.db
          .into(fixture.db.conversationRoles)
          .insert(
            app_db.ConversationRolesCompanion.insert(
              id: 'legacy-role',
              spaceId: space.value,
              name: 'Legacy role',
              templateId: 'legacy_voice',
              directorPrompt: '【角色】\nLegacy role',
              sourceKind: VoiceSourceKind.clone.name,
              sampleAssetId: const Value('asset-role-retained'),
              createdAt: now,
              updatedAt: now,
            ),
          );

      final result = await repo.deleteProfile(space, profile.id);

      expect(result.orphanedSampleAssetId, isNull);
      expect(
        await fixture.db.select(fixture.db.voiceAssets).get(),
        hasLength(1),
      );
    },
  );

  test(
    'clone sample is reported orphaned when no profile or session uses it',
    () async {
      final fixture = LocalAiDbFixture();
      addTearDown(fixture.close);
      final repo = LocalVoiceRepository(fixture.db);
      final space = SpaceId.guest();
      await _insertCloneAsset(fixture, id: 'asset-orphan', space: space);
      final profile = await repo.createProfile(
        space: space,
        name: 'Clone',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: 'asset-orphan',
        style: const VoiceStyle(),
      );

      final result = await repo.deleteProfile(space, profile.id);

      expect(result.orphanedSampleAssetId, 'asset-orphan');
    },
  );

  test(
    'enabling an unknown preset or cross-space profile is rejected',
    () async {
      final fixture = LocalAiDbFixture();
      addTearDown(fixture.close);
      final repo = LocalVoiceRepository(fixture.db);
      final guestProfile = await repo.createProfile(
        space: SpaceId.guest(),
        name: 'Guest',
        sourceKind: VoiceSourceKind.design,
        designPrompt: 'Guest voice',
        style: const VoiceStyle(),
      );

      await expectLater(
        repo.enablePreset(SpaceId.guest(), 'not-a-preset'),
        throwsArgumentError,
      );
      await expectLater(
        repo.enableProfile(SpaceId.forUser(2), guestProfile.id),
        throwsArgumentError,
      );
    },
  );
}
