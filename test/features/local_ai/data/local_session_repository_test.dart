import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/context_summary_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_failure_code.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_chat.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

const DirectorFields _roleFields = DirectorFields(
  identity: '你是一位耐心的语言练习伙伴。',
  speechHabits: '先回应，再给一个短提示。',
  performance: '语速自然，停顿放松。',
  languagePractice: '用目标语言交流。',
);

ConversationRoleDraft _roleDraft({
  String name = 'Mia',
  String? directorPrompt,
}) {
  return ConversationRoleDraft(
    name: name,
    tagline: '温柔、慢一点',
    templateId: 'patient_tutor',
    directorPrompt:
        directorPrompt ??
        '【角色】\n$name\n你是一位耐心的语言练习伙伴。\n\n'
            '【说话习惯】\n先回应，再给一个短提示。\n\n'
            '【表演】\n语速自然，停顿放松。\n\n'
            '【语言练习】\n用目标语言交流。',
    directorFields: _roleFields,
  );
}

final class _SelectCountInterceptor extends QueryInterceptor {
  int selectCalls = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selectCalls++;
    return super.runSelect(executor, statement, args);
  }
}

final class _FailingSummaryRepository extends ContextSummaryRepository {
  _FailingSummaryRepository(super.database);

  @override
  Future<void> delete(SpaceId space, String sessionId) async {
    throw StateError('summary delete failed');
  }
}

final class _SessionFixture {
  _SessionFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.voices,
    required this.roles,
    required this.assets,
    required this.sessions,
  });

  static Future<_SessionFixture> create({
    DateTime Function()? clock,
    ContextSummaryRepository Function(app_db.AppDatabase)? summaryFactory,
  }) async {
    final root = await Directory.systemTemp.createTemp('local-sessions-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final voices = LocalVoiceRepository(db);
    final roles = ConversationRoleRepository(db);
    final assets = VoiceAssetRepository(db, files);
    final sessions = LocalSessionRepository(
      db,
      files,
      assets,
      clock: clock,
      summaries: summaryFactory?.call(db),
    );
    return _SessionFixture(
      root: root,
      db: db,
      files: files,
      voices: voices,
      roles: roles,
      assets: assets,
      sessions: sessions,
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final LocalVoiceRepository voices;
  final ConversationRoleRepository roles;
  final VoiceAssetRepository assets;
  final LocalSessionRepository sessions;

  Future<ConversationRoleResolution> defaultRoleResolution(
    SpaceId space,
  ) async {
    final role = await roles.ensureDefaultRole(space);
    return (await roles.resolveRole(space, role.id))!;
  }

  Future<VoiceSnapshot> defaultMimoVoice(SpaceId space) async {
    final selection = await voices.getSelection(space);
    return voices.resolveSelection(space, selection);
  }

  Future<LocalSession> createSession({
    required SpaceId space,
    required LocalChatMode mode,
    StructuredChatScene? scene,
    String? languageCode,
    String? languageName,
    String? level,
    String? domainCode,
    String? domainName,
    String? topic,
    required bool autoPlay,
  }) async {
    return sessions.createSession(
      space: space,
      mode: mode,
      ttsContext: const TtsExecutionContext.mimo(),
      role: await defaultRoleResolution(space),
      voice: await defaultMimoVoice(space),
      scene: scene,
      languageCode: languageCode,
      languageName: languageName,
      level: level,
      topic: topic,
      autoPlay: autoPlay,
    );
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

void main() {
  late _SessionFixture fixture;

  setUp(() async {
    var tick = 0;
    fixture = await _SessionFixture.create(
      clock: () => DateTime.utc(2026).add(Duration(seconds: tick++)),
    );
  });

  tearDown(() async {
    await fixture.close();
  });

  test(
    'user messages persist local AI activity across session deletion',
    () async {
      final space = SpaceId.guest();
      final clock = DateTime.utc(2026, 11, 19, 2);
      final sessions = LocalSessionRepository(
        fixture.db,
        fixture.files,
        fixture.assets,
        clock: () => clock,
        localDate: (_) => '2026-11-19',
      );
      final first = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: false,
      );

      await sessions.startAssistantMessage(space, first.id);
      expect(
        await fixture.db.select(fixture.db.localAiActivityDays).get(),
        isEmpty,
      );

      await sessions.appendUserMessage(space, first.id, 'Hello');
      var activity = await fixture.db
          .select(fixture.db.localAiActivityDays)
          .get();
      expect(activity, hasLength(1));
      expect(activity.single.localDate, '2026-11-19');
      expect(activity.single.firstUserMessageAt.toUtc(), clock);

      final second = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: false,
      );
      await sessions.appendVoiceUserMessage(
        space: space,
        sessionId: second.id,
        transcript: 'Voice hello',
        audioBytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        duration: 100,
      );
      activity = await fixture.db.select(fixture.db.localAiActivityDays).get();
      expect(activity, hasLength(1));
      expect(activity.single.firstUserMessageAt.toUtc(), clock);

      await sessions.deleteSession(space, first.id);
      activity = await fixture.db.select(fixture.db.localAiActivityDays).get();
      expect(activity, hasLength(1));
      expect(activity.single.localDate, '2026-11-19');
    },
  );

  test('new session freezes the role and voice snapshots', () async {
    final space = SpaceId.guest();
    final role = await fixture.roles.createRole(space, _roleDraft(name: 'Mia'));
    final resolution = await fixture.roles.resolveRole(space, role.id);
    final profile = await fixture.voices.createProfile(
      space: space,
      name: 'Calm narrator',
      sourceKind: VoiceSourceKind.design,
      designPrompt: 'A calm narrator',
      style: const VoiceStyle(playbackRate: 1.25),
    );
    final voice = await fixture.voices.resolveSelection(
      space,
      VoiceSelection.custom(profile.id),
    );
    final session = await fixture.sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      voice: voice,
      autoPlay: true,
    );
    await fixture.roles.updateRole(
      space,
      role.id,
      _roleDraft(name: 'Changed', directorPrompt: '【角色】\nChanged\n这个角色已经更新。'),
    );

    final reloaded = await fixture.sessions.getSession(space, session.id);
    expect(session.roleSnapshot!.roleId, role.id);
    expect(session.roleSnapshot!.directorPrompt, role.directorPrompt);
    expect(session.roleSnapshot!.revision, 1);
    expect(session.voiceSnapshot.profileName, 'Calm narrator');
    expect(reloaded!.roleSnapshot!.roleId, role.id);
    expect(reloaded.roleSnapshot!.name, 'Mia');
    expect(reloaded.roleSnapshot!.directorPrompt, role.directorPrompt);
    expect(reloaded.voiceSnapshot.profileName, 'Calm narrator');
    expect(reloaded.voiceSnapshot.style.playbackRate, 1.25);

    final row = await (fixture.db.select(
      fixture.db.chatSessions,
    )..where((table) => table.id.equals(session.id))).getSingle();
    final roleJson = jsonDecode(row.roleSnapshotJson!) as Map<String, dynamic>;
    final voiceJson = jsonDecode(row.voiceSnapshotJson) as Map<String, dynamic>;
    expect(roleJson['roleId'], role.id);
    expect(roleJson['directorPrompt'], role.directorPrompt);
    expect(voiceJson['profileName'], 'Calm narrator');
  });

  group('tts context', () {
    test(
      'persists MiMo context with independent role and voice snapshots',
      () async {
        final space = SpaceId.guest();
        final role = await fixture.roles.createRole(
          space,
          _roleDraft(name: 'Mia'),
        );
        final resolution = (await fixture.roles.resolveRole(space, role.id))!;

        final session = await fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.general,
          ttsContext: const TtsExecutionContext.mimo(),
          role: resolution,
          voice: await fixture.defaultMimoVoice(space),
          autoPlay: true,
        );
        final reloaded = await fixture.sessions.getSession(space, session.id);

        expect(session.ttsContext.provider, TtsProviderKind.mimo);
        expect(session.roleSnapshot, isNotNull);
        expect(reloaded!.ttsContext.provider, TtsProviderKind.mimo);
        expect(reloaded.roleSnapshot, isNotNull);
        expect(reloaded.roleSnapshot!.roleId, role.id);

        final row = await (fixture.db.select(
          fixture.db.chatSessions,
        )..where((table) => table.id.equals(session.id))).getSingle();
        expect(row.ttsProvider, 'mimo');
        expect(row.fishModel, isNull);
        expect(row.fishReferenceId, isNull);
        expect(row.roleSnapshotJson, isNotNull);
      },
    );

    test(
      'persists Fish context and reload ignores later settings changes',
      () async {
        final space = SpaceId.guest();
        final settingsRepository = FishTtsSettingsRepository(fixture.db);
        await settingsRepository.save(
          space,
          const FishTtsSettings(model: FishTtsModel.s2Pro),
        );
        final settings = (await settingsRepository.read(space))!;
        final role = await fixture.roles.createRole(
          space,
          _roleDraft(name: 'Fish partner'),
        );
        final resolution = (await fixture.roles.resolveRole(space, role.id))!;

        final session = await fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.general,
          ttsContext: TtsExecutionContext.fish(
            model: settings.model,
            referenceId: 'fish-voice',
          ),
          role: resolution,
          voice: VoiceSnapshot.forTest(profileName: 'ignored MiMo voice'),
          autoPlay: true,
        );

        expect(session.ttsContext.fishModel, FishTtsModel.s2Pro);
        expect(session.ttsContext.fishReferenceId, 'fish-voice');
        expect(session.roleSnapshot!.roleId, role.id);
        expect(session.voiceSnapshot.profileName, 'Fish Audio');
        expect(session.voiceSnapshot.sourceKind, VoiceSourceKind.presetCopy);
        expect(session.voiceSnapshot.presetVoiceId, 'fish-voice');

        await settingsRepository.save(
          space,
          const FishTtsSettings(model: FishTtsModel.drama3),
        );
        final reloaded = await fixture.sessions.getSession(space, session.id);

        expect(reloaded!.ttsContext.provider, TtsProviderKind.fish);
        expect(reloaded.ttsContext.fishModel, FishTtsModel.s2Pro);
        expect(reloaded.ttsContext.fishReferenceId, 'fish-voice');
        expect(reloaded.roleSnapshot!.roleId, role.id);
        expect(reloaded.voiceSnapshot.profileName, 'Fish Audio');
        expect(reloaded.voiceSnapshot.presetVoiceId, 'fish-voice');

        final row = await (fixture.db.select(
          fixture.db.chatSessions,
        )..where((table) => table.id.equals(session.id))).getSingle();
        expect(row.ttsProvider, 'fish');
        expect(row.fishModel, 's2-pro');
        expect(row.fishReferenceId, 'fish-voice');
        final roleJson =
            jsonDecode(row.roleSnapshotJson!) as Map<String, dynamic>;
        expect(roleJson['roleId'], role.id);
      },
    );

    test(
      'freezes the selected Fish voice name in the session snapshot',
      () async {
        final space = SpaceId.guest();
        final role = await fixture.roles.createRole(
          space,
          _roleDraft(name: 'Fish partner'),
        );
        final resolution = (await fixture.roles.resolveRole(space, role.id))!;
        final fishVoice = await FishVoiceRepository(
          fixture.db,
        ).createVoice(space: space, name: '小明的声音', referenceId: 'fish-voice');

        final session = await fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.general,
          ttsContext: const TtsExecutionContext.fish(
            model: FishTtsModel.s3ProFree,
            referenceId: 'fish-voice',
          ),
          role: resolution,
          fishVoice: fishVoice,
          autoPlay: true,
        );

        expect(session.ttsContext.fishReferenceId, 'fish-voice');
        expect(session.voiceSnapshot.profileName, '小明的声音');
        expect(session.voiceSnapshot.sourceKind, VoiceSourceKind.presetCopy);
        expect(session.voiceSnapshot.presetVoiceId, 'fish-voice');

        final reloaded = await fixture.sessions.getSession(space, session.id);
        expect(reloaded!.voiceSnapshot.profileName, '小明的声音');
        expect(reloaded.voiceSnapshot.presetVoiceId, 'fish-voice');
      },
    );

    test('persists user-selected provenance for Fish names that resemble legacy labels', () async {
      final space = SpaceId.guest();
      final role = await fixture.roles.createRole(
        space,
        _roleDraft(name: 'Fish partner'),
      );
      final resolution = (await fixture.roles.resolveRole(space, role.id))!;
      final namesToReferences = {
        'Fish Audio': 'fish-name-collision-1',
        '旧版音色': 'fish-name-collision-2',
      };

      for (final entry in namesToReferences.entries) {
        final fishVoice = await FishVoiceRepository(
          fixture.db,
        ).createVoice(space: space, name: entry.key, referenceId: entry.value);
        final session = await fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.general,
          ttsContext: TtsExecutionContext.fish(
            model: FishTtsModel.s3ProFree,
            referenceId: entry.value,
          ),
          role: resolution,
          fishVoice: fishVoice,
          autoPlay: true,
        );

        expect(
          session.voiceSnapshot.fishVoiceNameSource,
          FishVoiceNameSource.userSelected,
        );
        final reloaded = await fixture.sessions.getSession(space, session.id);
        expect(
          reloaded!.voiceSnapshot.fishVoiceNameSource,
          FishVoiceNameSource.userSelected,
        );
        expect(reloaded.voiceSnapshot.profileName, entry.key);
      }
    });

    test('rejects a Fish voice that belongs to another space', () async {
      final space = SpaceId.guest();
      final role = await fixture.roles.createRole(
        space,
        _roleDraft(name: 'Fish partner'),
      );
      final resolution = (await fixture.roles.resolveRole(space, role.id))!;
      final otherSpaceVoice = await FishVoiceRepository(fixture.db).createVoice(
        space: SpaceId.forUser(7),
        name: '其他空间的声音',
        referenceId: 'fish-voice',
      );

      await expectLater(
        fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.general,
          ttsContext: const TtsExecutionContext.fish(
            model: FishTtsModel.s3ProFree,
            referenceId: 'fish-voice',
          ),
          role: resolution,
          fishVoice: otherSpaceVoice,
          autoPlay: true,
        ),
        throwsArgumentError,
      );

      expect(await fixture.sessions.listSessions(space), isEmpty);
    });

    test(
      'rejects a Fish voice whose reference ID differs from context',
      () async {
        final space = SpaceId.guest();
        final role = await fixture.roles.createRole(
          space,
          _roleDraft(name: 'Fish partner'),
        );
        final resolution = (await fixture.roles.resolveRole(space, role.id))!;
        final fishVoice = await FishVoiceRepository(fixture.db).createVoice(
          space: space,
          name: '旧 reference 声音',
          referenceId: 'fish-voice-old',
        );

        await expectLater(
          fixture.sessions.createSession(
            space: space,
            mode: LocalChatMode.general,
            ttsContext: const TtsExecutionContext.fish(
              model: FishTtsModel.s3ProFree,
              referenceId: 'fish-voice-new',
            ),
            role: resolution,
            fishVoice: fishVoice,
            autoPlay: true,
          ),
          throwsArgumentError,
        );

        expect(await fixture.sessions.listSessions(space), isEmpty);
      },
    );

    test('reload preserves incomplete persisted Fish configuration', () async {
      final space = SpaceId.guest();
      final now = DateTime.utc(2026, 12, 3, 12);
      const cases = [
        (
          id: 'fish-missing-model',
          model: null,
          referenceId: 'fish-voice',
          expectedModel: null,
          expectedReferenceId: 'fish-voice',
        ),
        (
          id: 'fish-missing-reference',
          model: 's3-pro',
          referenceId: null,
          expectedModel: FishTtsModel.s3Pro,
          expectedReferenceId: null,
        ),
        (
          id: 'fish-unknown-model',
          model: 'retired-model',
          referenceId: 'fish-voice',
          expectedModel: null,
          expectedReferenceId: 'fish-voice',
        ),
      ];

      for (final testCase in cases) {
        await fixture.db
            .into(fixture.db.chatSessions)
            .insert(
              app_db.ChatSessionsCompanion.insert(
                id: testCase.id,
                spaceId: space.value,
                title: testCase.id,
                mode: LocalChatMode.general.name,
                voiceSnapshotJson: jsonEncode(VoiceSnapshot.forTest().toJson()),
                autoPlay: true,
                ttsProvider: const Value('fish'),
                fishModel: testCase.model == null
                    ? const Value.absent()
                    : Value(testCase.model),
                fishReferenceId: testCase.referenceId == null
                    ? const Value.absent()
                    : Value(testCase.referenceId),
                status: 'active',
                createdAt: now,
                updatedAt: now,
              ),
            );

        final reloaded = await fixture.sessions.getSession(space, testCase.id);
        expect(reloaded, isNotNull, reason: testCase.id);
        expect(
          reloaded!.ttsContext.provider,
          TtsProviderKind.fish,
          reason: testCase.id,
        );
        expect(
          reloaded.ttsContext.fishModel,
          testCase.expectedModel,
          reason: testCase.id,
        );
        expect(
          reloaded.ttsContext.fishReferenceId,
          testCase.expectedReferenceId,
          reason: testCase.id,
        );
      }
    });

    test('rejects MiMo context without a voice snapshot', () async {
      final space = SpaceId.guest();
      final role = await fixture.roles.createRole(
        space,
        _roleDraft(name: 'Mia'),
      );
      final resolution = (await fixture.roles.resolveRole(space, role.id))!;

      await expectLater(
        fixture.sessions.createSession(
          space: space,
          mode: LocalChatMode.general,
          ttsContext: const TtsExecutionContext.mimo(),
          role: resolution,
          autoPlay: true,
        ),
        throwsArgumentError,
      );
      expect(await fixture.sessions.listSessions(space), isEmpty);
    });

    test(
      'Fish ignores a provided MiMo voice and rejects blank reference ID',
      () async {
        final space = SpaceId.guest();
        final role = await fixture.roles.createRole(
          space,
          _roleDraft(name: 'Mia'),
        );
        final resolution = (await fixture.roles.resolveRole(space, role.id))!;

        await expectLater(
          fixture.sessions.createSession(
            space: space,
            mode: LocalChatMode.general,
            ttsContext: const TtsExecutionContext.fish(
              model: FishTtsModel.s3Pro,
              referenceId: 'fish-voice',
            ),
            role: resolution,
            voice: VoiceSnapshot.forTest(profileName: 'ignored MiMo voice'),
            autoPlay: true,
          ),
          completes,
        );
        final session = (await fixture.sessions.listSessions(space)).single;
        expect(session.roleSnapshot!.roleId, role.id);
        expect(session.voiceSnapshot.profileName, 'Fish Audio');

        await expectLater(
          fixture.sessions.createSession(
            space: space,
            mode: LocalChatMode.general,
            ttsContext: const TtsExecutionContext.fish(
              model: FishTtsModel.s3Pro,
              referenceId: '   ',
            ),
            role: resolution,
            autoPlay: true,
          ),
          throwsArgumentError,
        );
        expect(await fixture.sessions.listSessions(space), hasLength(1));
      },
    );
  });

  test('old session rows without a role snapshot remain readable', () async {
    final space = SpaceId.guest();
    final now = DateTime.utc(2026, 10, 26, 12);
    await fixture.db
        .into(fixture.db.chatSessions)
        .insert(
          app_db.ChatSessionsCompanion.insert(
            id: 'legacy-session',
            spaceId: space.value,
            title: '对话 1',
            mode: LocalChatMode.general.name,
            voiceSnapshotJson: jsonEncode(VoiceSnapshot.forTest().toJson()),
            autoPlay: true,
            status: 'active',
            createdAt: now,
            updatedAt: now,
          ),
        );

    final session = await fixture.sessions.getSession(space, 'legacy-session');
    expect(session, isNotNull);
    expect(session!.roleSnapshot, isNull);
    expect(session.voiceSnapshot.profileName, '测试音色');
    expect(session.ttsContext.provider, TtsProviderKind.mimo);
    expect(session.ttsContext.fishModel, isNull);
    expect(session.ttsContext.fishReferenceId, isNull);
  });

  test('legacy empty voice snapshot falls back instead of throwing', () async {
    final space = SpaceId.guest();
    final now = DateTime.utc(2026, 10, 20, 12);
    await fixture.db
        .into(fixture.db.chatSessions)
        .insert(
          app_db.ChatSessionsCompanion.insert(
            id: 'legacy-empty-voice',
            spaceId: space.value,
            title: '旧对话',
            mode: LocalChatMode.general.name,
            voiceSnapshotJson: '{}',
            autoPlay: true,
            status: 'active',
            createdAt: now,
            updatedAt: now,
          ),
        );

    final session = await fixture.sessions.getSession(
      space,
      'legacy-empty-voice',
    );

    expect(session, isNotNull);
    expect(session!.voiceSnapshot.profileName, '旧版音色');
    expect(session.voiceSnapshot.sourceKind, VoiceSourceKind.presetCopy);
  });

  test(
    'new session freezes the selected voice sample independently from role',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/mpeg',
        fileName: 'voice.mp3',
      );
      final role = await fixture.roles.createRole(
        space,
        _roleDraft(name: 'Clone role'),
      );
      final resolution = await fixture.roles.resolveRole(space, role.id);
      final profile = await fixture.voices.createProfile(
        space: space,
        name: 'Clone voice',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
        style: const VoiceStyle(),
      );
      final voice = await fixture.voices.resolveSelection(
        space,
        VoiceSelection.custom(profile.id),
      );
      final session = await fixture.sessions.createSession(
        space: space,
        mode: LocalChatMode.general,
        ttsContext: const TtsExecutionContext.mimo(),
        role: resolution!,
        voice: voice,
        autoPlay: true,
      );

      final reloaded = await fixture.sessions.getSession(space, session.id);
      expect(session.roleSnapshot!.roleId, role.id);
      expect(session.snapshotVoiceAssetId, asset.id);
      expect(reloaded!.snapshotVoiceAssetId, asset.id);
      expect(reloaded.voiceSnapshot.sampleAssetId, asset.id);
    },
  );

  test(
    'voice profile changes do not alter an existing session snapshot',
    () async {
      final space = SpaceId.guest();
      final profile = await fixture.voices.createProfile(
        space: space,
        name: 'Design',
        sourceKind: VoiceSourceKind.design,
        designPrompt: 'Calm narrator',
        style: const VoiceStyle(playbackRate: 1.25),
      );
      await fixture.voices.enableProfile(space, profile.id);
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: true,
      );
      await fixture.voices.updateProfile(
        space: space,
        profileId: profile.id,
        name: 'Changed',
        style: const VoiceStyle(playbackRate: 0.5),
      );

      final reloaded = await fixture.sessions.getSession(space, session.id);
      expect(reloaded!.voiceSnapshot.profileName, 'Design');
      expect(reloaded.voiceSnapshot.style.playbackRate, 1.25);
    },
  );

  test('sessions in another space are invisible', () async {
    final session = await fixture.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    expect(
      await fixture.sessions.getSession(SpaceId.forUser(9), session.id),
      isNull,
    );
    expect(await fixture.sessions.listSessions(SpaceId.forUser(9)), isEmpty);
  });

  test(
    'appending a first user message leaves a manual title unchanged',
    () async {
      final space = SpaceId.guest();
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: true,
      );
      await fixture.sessions.renameSession(
        space: space,
        sessionId: session.id,
        title: '咖啡练习',
      );
      await fixture.sessions.appendUserMessage(
        space,
        session.id,
        '  你好，帮我练习旅行英语。  ',
      );
      final reloaded = await fixture.sessions.getSession(space, session.id);
      expect(reloaded!.title, '咖啡练习');
    },
  );

  test('sessions number per space and numbering survives deletion', () async {
    final space = SpaceId.guest();
    final first = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final second = await fixture.createSession(
      space: space,
      mode: LocalChatMode.structured,
      topic: '旅行点餐',
      autoPlay: true,
    );

    expect((await fixture.sessions.listSessions(space)).map((s) => s.title), [
      '对话 2',
      '对话 1',
    ]);
    expect(
      (await fixture.sessions.getSession(space, first.id))!.conversationNumber,
      1,
    );
    expect(
      (await fixture.sessions.getSession(space, second.id))!.conversationNumber,
      2,
    );

    await fixture.sessions.renameSession(
      space: space,
      sessionId: first.id,
      title: '  咖啡练习  ',
    );
    await fixture.sessions.appendUserMessage(space, first.id, 'Hello');
    expect((await fixture.sessions.getSession(space, first.id))!.title, '咖啡练习');

    await fixture.sessions.deleteSession(space, second.id);
    final third = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    expect(third.title, '对话 3');
    expect(third.conversationNumber, 3);
  });

  test('scene metadata round-trips and confirms idempotently', () async {
    final space = SpaceId.guest();
    const scene = StructuredChatScene(
      situation: '在巴黎的咖啡馆里',
      assistantRole: '咖啡师',
      userRole: '顾客',
      goal: '完成一次点单',
      openingParty: StructuredChatOpeningParty.assistant,
    );
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.structured,
      topic: '点咖啡',
      scene: scene,
      autoPlay: true,
    );

    var reloaded = await fixture.sessions.getSession(space, session.id);
    expect(reloaded!.scene!.toJson(), scene.toJson());
    expect(reloaded.sceneConfirmedAt, isNull);
    expect(reloaded.sceneOpeningMessageId, isNull);

    final confirmedAt = DateTime.utc(2026, 2, 3, 4, 5);
    await fixture.sessions.confirmScene(
      space: space,
      sessionId: session.id,
      confirmedAt: confirmedAt,
    );
    await fixture.sessions.confirmScene(
      space: space,
      sessionId: session.id,
      confirmedAt: confirmedAt.add(const Duration(days: 1)),
    );

    final opening = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );
    await fixture.sessions.setSceneOpeningMessageId(
      space: space,
      sessionId: session.id,
      messageId: opening.id,
    );

    reloaded = await fixture.sessions.getSession(space, session.id);
    expect(reloaded!.sceneConfirmedAt!.toUtc(), confirmedAt);
    expect(reloaded.sceneOpeningMessageId, opening.id);

    await expectLater(
      fixture.sessions.setSceneOpeningMessageId(
        space: space,
        sessionId: session.id,
        messageId: 'other-message',
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      (await fixture.sessions.getSession(
        space,
        session.id,
      ))!.sceneOpeningMessageId,
      opening.id,
    );
  });

  test('rename validates titles and session ownership', () async {
    final space = SpaceId.guest();
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );

    await expectLater(
      fixture.sessions.renameSession(
        space: space,
        sessionId: session.id,
        title: '   ',
      ),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      fixture.sessions.renameSession(
        space: space,
        sessionId: session.id,
        title: '长' * 81,
      ),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      fixture.sessions.renameSession(
        space: SpaceId.forUser(9),
        sessionId: session.id,
        title: '别的空间',
      ),
      throwsA(isA<ArgumentError>()),
    );

    final reloaded = await fixture.sessions.getSession(space, session.id);
    expect(reloaded!.title, '对话 1');
  });

  test('context keeps newest complete messages and respects budgets', () async {
    final space = SpaceId.guest();
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    for (var i = 0; i < 30; i++) {
      await fixture.sessions.appendUserMessage(space, session.id, 'x' * 1000);
    }

    final context = await fixture.sessions.loadContext(
      space,
      session.id,
      maxMessages: 20,
      maxCharacters: 12000,
    );

    expect(context.length, lessThanOrEqualTo(20));
    expect(
      context.fold<int>(0, (sum, message) => sum + message.text.length),
      lessThanOrEqualTo(12000),
    );
    expect(context.last.text, 'x' * 1000);
  });

  test('context can exclude the current user message', () async {
    final space = SpaceId.guest();
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    await fixture.sessions.appendUserMessage(space, session.id, 'old');
    final current = await fixture.sessions.appendUserMessage(
      space,
      session.id,
      'current',
    );

    final context = await fixture.sessions.loadContext(
      space,
      session.id,
      excludeMessageId: current.id,
    );

    expect(context.map((message) => message.text), ['old']);
  });

  test('ensureAudioSegment is idempotent for messageId plus seq', () async {
    final space = SpaceId.guest();
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    await fixture.sessions.appendUserMessage(space, session.id, 'Hello');
    final message = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );

    final first = await fixture.sessions.ensureAudioSegment(
      space: space,
      sessionId: session.id,
      messageId: message.id,
      seq: 1,
      text: 'Hello.',
    );
    final second = await fixture.sessions.ensureAudioSegment(
      space: space,
      sessionId: session.id,
      messageId: message.id,
      seq: 1,
      text: 'Hello.',
    );

    expect(second.id, first.id);
    expect(
      await fixture.sessions.listAudioSegments(space, message.id),
      hasLength(1),
    );
  });
  test(
    'batch audio segments group by message and preserve seq order',
    () async {
      final space = SpaceId.guest();
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: true,
      );
      final first = await fixture.sessions.startAssistantMessage(
        space,
        session.id,
      );
      final second = await fixture.sessions.startAssistantMessage(
        space,
        session.id,
      );

      await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: first.id,
        seq: 2,
        text: 'Second.',
      );
      await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: first.id,
        seq: 1,
        text: 'First.',
      );
      await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: second.id,
        seq: 1,
        text: 'Only.',
      );

      final grouped = await fixture.sessions.listAudioSegmentsByMessage(space, [
        first.id,
        second.id,
      ]);

      expect(grouped.keys.toSet(), {first.id, second.id});
      expect(grouped[first.id]!.map((segment) => segment.seq), [1, 2]);
      expect(grouped[second.id]!.single.text, 'Only.');
    },
  );

  test('batch audio segments exclude another space', () async {
    final space = SpaceId.guest();
    final otherSpace = SpaceId.forUser(1);
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final otherSession = await fixture.createSession(
      space: otherSpace,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final message = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );
    final otherMessage = await fixture.sessions.startAssistantMessage(
      otherSpace,
      otherSession.id,
    );
    await fixture.sessions.ensureAudioSegment(
      space: space,
      sessionId: session.id,
      messageId: message.id,
      seq: 1,
      text: 'Guest.',
    );
    await fixture.sessions.ensureAudioSegment(
      space: otherSpace,
      sessionId: otherSession.id,
      messageId: otherMessage.id,
      seq: 1,
      text: 'Other.',
    );

    final grouped = await fixture.sessions.listAudioSegmentsByMessage(space, [
      message.id,
      otherMessage.id,
    ]);

    expect(grouped.keys.toSet(), {message.id, otherMessage.id});
    expect(grouped[message.id]!.single.text, 'Guest.');
    expect(grouped[otherMessage.id], isEmpty);
  });

  test('empty message ids return an empty map without querying', () async {
    final interceptor = _SelectCountInterceptor();
    final root = await Directory.systemTemp.createTemp('local-sessions-empty-');
    final db = app_db.AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(interceptor),
    );
    final files = LocalAiFileStore(root);
    final sessions = LocalSessionRepository(
      db,
      files,
      VoiceAssetRepository(db, files),
    );
    addTearDown(() async {
      await db.close();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    final grouped = await sessions.listAudioSegmentsByMessage(
      SpaceId.guest(),
      const [],
    );

    expect(grouped, isEmpty);
    expect(interceptor.selectCalls, 0);
  });

  test(
    'recovery marks streaming text interrupted and unfinished audio missing',
    () async {
      final space = SpaceId.guest();
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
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
      await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: assistant.id,
        seq: 1,
        text: 'Partial',
      );
      final second = await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: assistant.id,
        seq: 2,
        text: 'Audio',
      );
      await fixture.sessions.updateAudioSegment(
        space: space,
        segmentId: second.id,
        status: LocalAudioStatus.synthesizing,
      );

      final report = await fixture.sessions.recoverInterruptedState();
      final messages = await fixture.sessions.listMessages(space, session.id);
      final segments = await fixture.sessions.listAudioSegments(
        space,
        assistant.id,
      );
      final reloaded = await fixture.sessions.getSession(space, session.id);

      expect(report.interruptedMessages, 1);
      expect(report.missingAudioSegments, 2);
      expect(messages.single.status, LocalMessageStatus.interrupted);
      expect(reloaded!.status, 'interrupted');
      expect(segments.map((segment) => segment.status), [
        LocalAudioStatus.missing,
        LocalAudioStatus.missing,
      ]);
      expect(
        (await fixture.sessions.recoverInterruptedState()).interruptedMessages,
        0,
      );
    },
  );

  test(
    'audio update lease cannot overwrite a newer synthesis attempt',
    () async {
      final space = SpaceId.guest();
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: false,
      );
      final assistant = await fixture.sessions.startAssistantMessage(
        space,
        session.id,
      );
      final pending = await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: assistant.id,
        seq: 1,
        text: 'Hello.',
      );
      final firstAttempt = await fixture.sessions.updateAudioSegment(
        space: space,
        segmentId: pending.id,
        status: LocalAudioStatus.synthesizing,
      );
      final secondAttempt = await fixture.sessions.updateAudioSegment(
        space: space,
        segmentId: pending.id,
        status: LocalAudioStatus.synthesizing,
      );

      final staleWrite = await fixture.sessions.finalizeAudioSegmentIfCurrent(
        space: space,
        segmentId: pending.id,
        expectedUpdatedAt: firstAttempt!.updatedAt,
        status: LocalAudioStatus.failed,
        errorCode: LocalAiFailureCode.cancelled.name,
        errorMessage: '音频生成已取消',
      );
      final afterStale = await fixture.sessions.listAudioSegments(
        space,
        assistant.id,
      );

      expect(staleWrite, isFalse);
      expect(afterStale.single.status, LocalAudioStatus.synthesizing);
      expect(afterStale.single.errorCode, isNull);

      final currentWrite = await fixture.sessions.finalizeAudioSegmentIfCurrent(
        space: space,
        segmentId: pending.id,
        expectedUpdatedAt: secondAttempt!.updatedAt,
        status: LocalAudioStatus.failed,
        errorCode: LocalAiFailureCode.cancelled.name,
        errorMessage: '音频生成已取消',
      );
      final afterCurrent = await fixture.sessions.listAudioSegments(
        space,
        assistant.id,
      );

      expect(currentWrite, isTrue);
      expect(afterCurrent.single.status, LocalAudioStatus.failed);
      expect(afterCurrent.single.errorCode, LocalAiFailureCode.cancelled.name);
    },
  );

  test(
    'deleting a session cascades rows, removes files and reports clone asset',
    () async {
      final space = SpaceId.guest();
      final asset = await fixture.assets.createCloneAsset(
        space: space,
        bytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/mpeg',
        fileName: 'voice.mp3',
      );
      final role = await fixture.roles.createRole(
        space,
        _roleDraft(name: 'Clone role'),
      );
      final resolution = await fixture.roles.resolveRole(space, role.id);
      final profile = await fixture.voices.createProfile(
        space: space,
        name: 'Clone voice',
        sourceKind: VoiceSourceKind.clone,
        sampleAssetId: asset.id,
        style: const VoiceStyle(),
      );
      final voice = await fixture.voices.resolveSelection(
        space,
        VoiceSelection.custom(profile.id),
      );
      final session = await fixture.sessions.createSession(
        space: space,
        mode: LocalChatMode.general,
        ttsContext: const TtsExecutionContext.mimo(),
        role: resolution!,
        voice: voice,
        autoPlay: true,
      );
      await fixture.sessions.appendUserMessage(space, session.id, 'Hello');
      final assistant = await fixture.sessions.startAssistantMessage(
        space,
        session.id,
      );
      final segment = await fixture.sessions.ensureAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: assistant.id,
        seq: 1,
        text: 'Hello.',
      );
      final relative = await fixture.files.writeAudioSegment(
        space: space,
        sessionId: session.id,
        messageId: assistant.id,
        seq: 1,
        bytes: Uint8List.fromList([7, 8]),
      );
      await fixture.sessions.updateAudioSegment(
        space: space,
        segmentId: segment.id,
        status: LocalAudioStatus.ready,
        relativePath: relative,
      );

      final deletion = await fixture.sessions.deleteSession(space, session.id);

      expect(deletion.orphanedSampleAssetId, asset.id);
      expect(await fixture.sessions.listMessages(space, session.id), isEmpty);
      expect(
        await fixture.sessions.listAudioSegments(space, assistant.id),
        isEmpty,
      );
      expect(await fixture.files.resolveRelative(relative), isNull);
    },
  );

  test('deleteSessions removes many rows and their files atomically', () async {
    final space = SpaceId.guest();
    final first = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final second = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final kept = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final assistant = await fixture.sessions.startAssistantMessage(
      space,
      first.id,
    );
    final relative = await fixture.files.writeAudioSegment(
      space: space,
      sessionId: first.id,
      messageId: assistant.id,
      seq: 1,
      bytes: Uint8List.fromList([7, 8]),
    );

    await fixture.sessions.deleteSessions(space, [first.id, second.id]);

    final remaining = await fixture.sessions.listSessions(space);
    expect(remaining.single.id, kept.id);
    expect(await fixture.sessions.listMessages(space, first.id), isEmpty);
    expect(await fixture.files.resolveRelative(relative), isNull);
  });

  test('deleteSessions ignores ids outside this space', () async {
    final space = SpaceId.guest();
    final first = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final second = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );

    await fixture.sessions.deleteSessions(space, [first.id, 'foreign-session']);

    final remaining = await fixture.sessions.listSessions(space);
    expect(remaining.single.id, second.id);
  });

  test('confirmScene requires a structured scene', () async {
    final space = SpaceId.guest();
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );

    await expectLater(
      fixture.sessions.confirmScene(
        space: space,
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      (await fixture.sessions.getSession(space, session.id))!.sceneConfirmedAt,
      isNull,
    );
  });

  test('opening claims validate scene state and message ownership', () async {
    final space = SpaceId.guest();
    const scene = StructuredChatScene(
      situation: '在巴黎的咖啡馆里',
      assistantRole: '咖啡师',
      userRole: '顾客',
      goal: '完成一次点单',
      openingParty: StructuredChatOpeningParty.assistant,
    );
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.structured,
      scene: scene,
      autoPlay: true,
    );
    final other = await fixture.createSession(
      space: space,
      mode: LocalChatMode.structured,
      scene: scene,
      autoPlay: true,
    );
    final foreign = await fixture.sessions.startAssistantMessage(
      space,
      other.id,
    );

    await expectLater(
      fixture.sessions.setSceneOpeningMessageId(
        space: space,
        sessionId: session.id,
        messageId: foreign.id,
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      (await fixture.sessions.getSession(
        space,
        session.id,
      ))!.sceneOpeningMessageId,
      isNull,
    );

    await fixture.sessions.confirmScene(
      space: space,
      sessionId: session.id,
      confirmedAt: DateTime.utc(2026, 1, 1),
    );

    await expectLater(
      fixture.sessions.setSceneOpeningMessageId(
        space: space,
        sessionId: session.id,
        messageId: foreign.id,
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      (await fixture.sessions.getSession(
        space,
        session.id,
      ))!.sceneOpeningMessageId,
      isNull,
    );

    final own = await fixture.sessions.startAssistantMessage(space, session.id);
    await fixture.sessions.setSceneOpeningMessageId(
      space: space,
      sessionId: session.id,
      messageId: own.id,
    );
    expect(
      (await fixture.sessions.getSession(
        space,
        session.id,
      ))!.sceneOpeningMessageId,
      own.id,
    );
  });

  test('overlapping opening claims keep exactly one winner', () async {
    final space = SpaceId.guest();
    const scene = StructuredChatScene(
      situation: '在巴黎的咖啡馆里',
      assistantRole: '咖啡师',
      userRole: '顾客',
      goal: '完成一次点单',
      openingParty: StructuredChatOpeningParty.assistant,
    );
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.structured,
      scene: scene,
      autoPlay: true,
    );
    await fixture.sessions.confirmScene(
      space: space,
      sessionId: session.id,
      confirmedAt: DateTime.utc(2026, 1, 1),
    );
    final first = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );
    final second = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );

    final firstClaim = fixture.sessions.setSceneOpeningMessageId(
      space: space,
      sessionId: session.id,
      messageId: first.id,
    );
    final secondClaim = fixture.sessions.setSceneOpeningMessageId(
      space: space,
      sessionId: session.id,
      messageId: second.id,
    );
    final failures = <Object>[];
    for (final claim in [firstClaim, secondClaim]) {
      try {
        await claim;
      } catch (error) {
        failures.add(error);
      }
    }

    expect(failures, hasLength(1));
    expect(failures.single, isA<ArgumentError>());
    final claimed = (await fixture.sessions.getSession(
      space,
      session.id,
    ))!.sceneOpeningMessageId!;
    expect([first.id, second.id], contains(claimed));
  });

  test(
    'claimAssistantOpening creates and claims the opening atomically',
    () async {
      final space = SpaceId.guest();
      const scene = StructuredChatScene(
        situation: '在巴黎的咖啡馆里',
        assistantRole: '咖啡师',
        userRole: '顾客',
        goal: '完成一次点单',
        openingParty: StructuredChatOpeningParty.assistant,
      );
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.structured,
        scene: scene,
        autoPlay: true,
      );
      await fixture.sessions.confirmScene(
        space: space,
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );

      final opening = await fixture.sessions.claimAssistantOpening(
        space: space,
        sessionId: session.id,
      );

      expect(opening.role, 'assistant');
      expect(opening.status, LocalMessageStatus.streaming);
      expect(opening.text, '');
      final stored = await fixture.sessions.listMessages(space, session.id);
      expect(stored, hasLength(1));
      expect(stored.single.id, opening.id);
      final reloaded = await fixture.sessions.getSession(space, session.id);
      expect(reloaded!.sceneOpeningMessageId, opening.id);
    },
  );

  test(
    'claimAssistantOpening refuses a taken claim without inserting rows',
    () async {
      final space = SpaceId.guest();
      const scene = StructuredChatScene(
        situation: '在巴黎的咖啡馆里',
        assistantRole: '咖啡师',
        userRole: '顾客',
        goal: '完成一次点单',
        openingParty: StructuredChatOpeningParty.assistant,
      );
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.structured,
        scene: scene,
        autoPlay: true,
      );
      await fixture.sessions.confirmScene(
        space: space,
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );
      final claimed = await fixture.sessions.claimAssistantOpening(
        space: space,
        sessionId: session.id,
      );

      await expectLater(
        fixture.sessions.claimAssistantOpening(
          space: space,
          sessionId: session.id,
        ),
        throwsStateError,
      );
      final stored = await fixture.sessions.listMessages(space, session.id);
      expect(stored, hasLength(1));
      expect(stored.single.id, claimed.id);
    },
  );

  test(
    'overlapping claimAssistantOpening calls keep one row and one claim',
    () async {
      final space = SpaceId.guest();
      const scene = StructuredChatScene(
        situation: '在巴黎的咖啡馆里',
        assistantRole: '咖啡师',
        userRole: '顾客',
        goal: '完成一次点单',
        openingParty: StructuredChatOpeningParty.assistant,
      );
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.structured,
        scene: scene,
        autoPlay: true,
      );
      await fixture.sessions.confirmScene(
        space: space,
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );

      final first = fixture.sessions.claimAssistantOpening(
        space: space,
        sessionId: session.id,
      );
      final second = fixture.sessions.claimAssistantOpening(
        space: space,
        sessionId: session.id,
      );
      final failures = <Object>[];
      for (final claim in [first, second]) {
        try {
          await claim;
        } catch (error) {
          failures.add(error);
        }
      }

      expect(failures, hasLength(1));
      final stored = await fixture.sessions.listMessages(space, session.id);
      expect(stored, hasLength(1));
      final claim = (await fixture.sessions.getSession(
        space,
        session.id,
      ))!.sceneOpeningMessageId!;
      expect(claim, stored.single.id);
    },
  );

  test(
    'claimAssistantOpening validates scene state and takes over deleted claims',
    () async {
      final space = SpaceId.guest();
      const scene = StructuredChatScene(
        situation: '在巴黎的咖啡馆里',
        assistantRole: '咖啡师',
        userRole: '顾客',
        goal: '完成一次点单',
        openingParty: StructuredChatOpeningParty.assistant,
      );
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.structured,
        scene: scene,
        autoPlay: true,
      );

      await expectLater(
        fixture.sessions.claimAssistantOpening(
          space: space,
          sessionId: session.id,
        ),
        throwsA(isA<ArgumentError>()),
      );

      await fixture.sessions.confirmScene(
        space: space,
        sessionId: session.id,
        confirmedAt: DateTime.utc(2026, 1, 1),
      );
      final doomed = await fixture.sessions.claimAssistantOpening(
        space: space,
        sessionId: session.id,
      );
      await fixture.sessions.deleteMessage(space, doomed.id);

      final replacement = await fixture.sessions.claimAssistantOpening(
        space: space,
        sessionId: session.id,
      );
      final stored = await fixture.sessions.listMessages(space, session.id);
      expect(stored, hasLength(1));
      expect(stored.single.id, replacement.id);
      expect(
        (await fixture.sessions.getSession(
          space,
          session.id,
        ))!.sceneOpeningMessageId,
        replacement.id,
      );
    },
  );

  test('a deleted opening row frees the claim for its replacement', () async {
    final space = SpaceId.guest();
    const scene = StructuredChatScene(
      situation: '在巴黎的咖啡馆里',
      assistantRole: '咖啡师',
      userRole: '顾客',
      goal: '完成一次点单',
      openingParty: StructuredChatOpeningParty.assistant,
    );
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.structured,
      scene: scene,
      autoPlay: true,
    );
    await fixture.sessions.confirmScene(
      space: space,
      sessionId: session.id,
      confirmedAt: DateTime.utc(2026, 1, 1),
    );
    final doomed = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );
    await fixture.sessions.setSceneOpeningMessageId(
      space: space,
      sessionId: session.id,
      messageId: doomed.id,
    );
    await fixture.sessions.deleteMessage(space, doomed.id);

    final replacement = await fixture.sessions.startAssistantMessage(
      space,
      session.id,
    );
    await fixture.sessions.setSceneOpeningMessageId(
      space: space,
      sessionId: session.id,
      messageId: replacement.id,
    );
    expect(
      (await fixture.sessions.getSession(
        space,
        session.id,
      ))!.sceneOpeningMessageId,
      replacement.id,
    );
  });

  test(
    'auto-play may be changed without touching the voice snapshot',
    () async {
      final space = SpaceId.guest();
      final session = await fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: true,
      );
      await fixture.sessions.setAutoPlay(space, session.id, false);
      final reloaded = await fixture.sessions.getSession(space, session.id);

      expect(reloaded!.autoPlay, isFalse);
      expect(reloaded.voiceSnapshot.profileName, 'MiMo 默认');
    },
  );

  group('appendVoiceUserMessage', () {
    Future<LocalSession> createGeneralSession(SpaceId space) {
      return fixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: true,
      );
    }

    Future<List<String>> listFiles(Directory root) async {
      return root
          .list(recursive: true, followLinks: false)
          .where((entity) => entity is File)
          .map((entity) => entity.path)
          .toList();
    }

    test('persists transcript, duration, one ready recording row and its file', () async {
      final space = SpaceId.guest();
      final session = await createGeneralSession(space);

      final message = await fixture.sessions.appendVoiceUserMessage(
        space: space,
        sessionId: session.id,
        transcript: '  今天天气怎么样？  ',
        audioBytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'audio/wav',
        duration: 3200,
      );

      final row = await (fixture.db.select(
        fixture.db.chatMessages,
      )..where((tbl) => tbl.id.equals(message.id))).getSingle();
      expect(row.textValue, '今天天气怎么样？');
      expect(row.role, 'user');
      expect(row.inputMode, 'voice');
      expect(row.voiceDurationMs, 3200);
      expect(row.status, 'complete');

      final segments = await fixture.sessions.listAudioSegments(
        space,
        message.id,
      );
      expect(segments, hasLength(1));
      final segment = segments.single;
      expect(segment.kind, LocalAudioKind.recording);
      expect(segment.status, LocalAudioStatus.ready);
      expect(segment.seq, 1);
      expect(segment.mimeType, 'audio/wav');
      expect(
        segment.relativePath,
        'spaces/guest/sessions/${session.id}/audio/${message.id}/recording.wav',
      );
      expect(await fixture.files.readRelative(segment.relativePath!), [
        1,
        2,
        3,
      ]);

      final reloaded = await fixture.sessions.listMessages(space, session.id);
      expect(reloaded.single.text, '今天天气怎么样？');
      expect(reloaded.single.inputMode, LocalMessageInputMode.voice);
      expect(reloaded.single.voiceDurationMs, 3200);
    });

    test('rejects empty transcripts without writing rows or files', () async {
      final space = SpaceId.guest();
      final session = await createGeneralSession(space);

      await expectLater(
        fixture.sessions.appendVoiceUserMessage(
          space: space,
          sessionId: session.id,
          transcript: '   ',
          audioBytes: Uint8List.fromList([1]),
          mimeType: 'audio/wav',
          duration: 1000,
        ),
        throwsArgumentError,
      );

      expect(await fixture.sessions.listMessages(space, session.id), isEmpty);
      expect(await listFiles(fixture.root), isEmpty);
    });

    test(
      'rolls the message row back and removes the file when insert fails',
      () async {
        final space = SpaceId.guest();
        final session = await createGeneralSession(space);
        await fixture.db.customStatement(
          "CREATE TRIGGER fail_voice_message BEFORE INSERT ON chat_messages "
          "WHEN NEW.input_mode = 'voice' "
          "BEGIN SELECT RAISE(ABORT, 'injected message failure'); END",
        );

        await expectLater(
          fixture.sessions.appendVoiceUserMessage(
            space: space,
            sessionId: session.id,
            transcript: '你好',
            audioBytes: Uint8List.fromList([1, 2]),
            mimeType: 'audio/wav',
            duration: 2500,
          ),
          throwsA(isA<Exception>()),
        );

        expect(await fixture.sessions.listMessages(space, session.id), isEmpty);
        expect(await listFiles(fixture.root), isEmpty);
      },
    );

    test(
      'keeps message and audio atomic when the recording row fails',
      () async {
        final space = SpaceId.guest();
        final session = await createGeneralSession(space);
        await fixture.db.customStatement(
          "CREATE TRIGGER fail_voice_audio BEFORE INSERT ON audio_segments "
          "WHEN NEW.audio_kind = 'recording' "
          "BEGIN SELECT RAISE(ABORT, 'injected audio failure'); END",
        );

        await expectLater(
          fixture.sessions.appendVoiceUserMessage(
            space: space,
            sessionId: session.id,
            transcript: '你好',
            audioBytes: Uint8List.fromList([1, 2]),
            mimeType: 'audio/wav',
            duration: 2500,
          ),
          throwsA(isA<Exception>()),
        );

        expect(await fixture.sessions.listMessages(space, session.id), isEmpty);
        expect(await listFiles(fixture.root), isEmpty);
      },
    );

    test(
      'deleting a voice message removes its recording file and rows',
      () async {
        final space = SpaceId.guest();
        final session = await createGeneralSession(space);
        final message = await fixture.sessions.appendVoiceUserMessage(
          space: space,
          sessionId: session.id,
          transcript: '你好',
          audioBytes: Uint8List.fromList([1, 2]),
          mimeType: 'audio/wav',
          duration: 2500,
        );
        final segment = (await fixture.sessions.listAudioSegments(
          space,
          message.id,
        )).single;

        await fixture.sessions.deleteMessage(space, message.id);

        expect(
          await fixture.files.resolveRelative(segment.relativePath!),
          isNull,
        );
        expect(
          await fixture.sessions.listAudioSegments(space, message.id),
          isEmpty,
        );
        expect(await fixture.sessions.listMessages(space, session.id), isEmpty);
      },
    );

    test('deleting a session removes voice recordings', () async {
      final space = SpaceId.guest();
      final session = await createGeneralSession(space);
      final message = await fixture.sessions.appendVoiceUserMessage(
        space: space,
        sessionId: session.id,
        transcript: '你好',
        audioBytes: Uint8List.fromList([1, 2]),
        mimeType: 'audio/wav',
        duration: 2500,
      );
      final segment = (await fixture.sessions.listAudioSegments(
        space,
        message.id,
      )).single;

      await fixture.sessions.deleteSession(space, session.id);

      expect(
        await fixture.files.resolveRelative(segment.relativePath!),
        isNull,
      );
      expect(await fixture.sessions.listMessages(space, session.id), isEmpty);
    });
  });
  test('saveTranslation persists and reloads a bubble translation', () async {
    final space = SpaceId.guest();
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final user = await fixture.sessions.appendUserMessage(
      space,
      session.id,
      'Hello there',
    );

    final saved = await fixture.sessions.saveTranslation(
      space: space,
      messageId: user.id,
      translation: '  你好呀。 ',
    );
    expect(saved, isNotNull);
    expect(saved!.translation, '你好呀。');

    final reloaded = await fixture.sessions.listMessages(space, session.id);
    expect(reloaded, hasLength(1));
    expect(reloaded.single.translation, '你好呀。');

    // Unknown message ids resolve to null instead of throwing.
    final missing = await fixture.sessions.saveTranslation(
      space: space,
      messageId: 'missing-message',
      translation: '不存在',
    );
    expect(missing, isNull);
  });
  test('summary delete failure rolls back message deletion', () async {
    final failingFixture = await _SessionFixture.create(
      summaryFactory: (db) => _FailingSummaryRepository(db),
    );
    try {
      final space = SpaceId.guest();
      final summaries = _FailingSummaryRepository(failingFixture.db);
      final session = await failingFixture.createSession(
        space: space,
        mode: LocalChatMode.general,
        autoPlay: true,
      );
      final message = await failingFixture.sessions.appendUserMessage(
        space,
        session.id,
        'summarized',
      );
      await summaries.upsert(
        space: space,
        sessionId: session.id,
        throughSeq: message.seq,
        summary: 'old summary',
      );

      await expectLater(
        failingFixture.sessions.deleteMessage(space, message.id),
        throwsA(isA<StateError>()),
      );

      final remaining = await failingFixture.sessions.listMessages(
        space,
        session.id,
      );
      expect(remaining.single.id, message.id);
    } finally {
      await failingFixture.close();
    }
  });
  test('deleting a summarized message clears the summary cursor', () async {
    final space = SpaceId.guest();
    final summaries = ContextSummaryRepository(fixture.db);
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final summarized = await fixture.sessions.appendUserMessage(
      space,
      session.id,
      'summarized',
    );
    await summaries.upsert(
      space: space,
      sessionId: session.id,
      throughSeq: summarized.seq,
      summary: 'old summary',
    );

    await fixture.sessions.deleteMessage(space, summarized.id);

    expect(await summaries.get(space, session.id), isNull);
  });

  test('deleting an unsummarized message keeps the summary', () async {
    final space = SpaceId.guest();
    final summaries = ContextSummaryRepository(fixture.db);
    final session = await fixture.createSession(
      space: space,
      mode: LocalChatMode.general,
      autoPlay: true,
    );
    final summarized = await fixture.sessions.appendUserMessage(
      space,
      session.id,
      'summarized',
    );
    final pending = await fixture.sessions.appendUserMessage(
      space,
      session.id,
      'pending',
    );
    await summaries.upsert(
      space: space,
      sessionId: session.id,
      throughSeq: summarized.seq,
      summary: 'old summary',
    );

    await fixture.sessions.deleteMessage(space, pending.id);

    expect(await summaries.get(space, session.id), isNotNull);
  });
}
