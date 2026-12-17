import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';

void main() {
  late AppDatabase db;
  late LlmProviderRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 10, 24, 12));
  });

  tearDown(() => db.close());

  test('first profile becomes active and spaces stay isolated', () async {
    final first = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'OpenAI'),
    );
    final other = await repo.createProfile(
      SpaceId.forUser(7),
      _input(name: 'Claude'),
    );

    expect((await repo.activeProfile(SpaceId.guest()))?.id, first.id);
    expect((await repo.activeProfile(SpaceId.forUser(7)))?.id, other.id);
  });

  test('display names are unique ignoring case and whitespace', () async {
    await repo.createProfile(SpaceId.guest(), _input(name: 'My  Model'));

    await expectLater(
      repo.createProfile(SpaceId.guest(), _input(name: ' my model ')),
      throwsArgumentError,
    );
  });

  test('deleting the active profile clears active', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'OpenAI'),
    );

    await repo.deleteProfile(SpaceId.guest(), profile.id);

    expect(await repo.activeProfile(SpaceId.guest()), isNull);
  });

  test('later profiles do not replace the first active profile', () async {
    final first = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'One'),
    );
    final second = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'Two'),
    );

    expect((await repo.activeProfile(SpaceId.guest()))?.id, first.id);

    await repo.setActiveProfile(SpaceId.guest(), second.id);
    expect((await repo.activeProfile(SpaceId.guest()))?.id, second.id);
  });

  test('setActiveProfile rejects unknown ids without fallback', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'One'),
    );

    await expectLater(
      repo.setActiveProfile(SpaceId.guest(), 'missing'),
      throwsArgumentError,
    );
    expect((await repo.activeProfile(SpaceId.guest()))?.id, profile.id);
  });

  test('clearing active makes the next new profile active', () async {
    await repo.createProfile(SpaceId.guest(), _input(name: 'One'));
    await repo.clearActiveProfile(SpaceId.guest());
    final second = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'Two'),
    );

    expect((await repo.activeProfile(SpaceId.guest()))?.id, second.id);
  });

  test('deleting the active profile never selects a fallback', () async {
    await repo.createProfile(SpaceId.guest(), _input(name: 'One'));
    final second = await repo.createProfile(
      SpaceId.guest(),
      _input(name: 'Two'),
    );
    await repo.setActiveProfile(SpaceId.guest(), second.id);

    await repo.deleteProfile(SpaceId.guest(), second.id);

    expect(await repo.activeProfile(SpaceId.guest()), isNull);
  });

  test('profile fields round-trip through the repository', () async {
    final created = await repo.createProfile(
      SpaceId.forUser(7),
      _input(
        name: '  Anthropic   Production ',
        protocol: LlmProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com/v1',
        endpointPath: 'messages',
        modelId: 'claude-test',
        authHeaderName: 'x-api-key',
        authValueTemplate: '{{apiKey}}',
        anthropicVersion: '2026-10-21',
        maxOutputTokens: 8192,
        extraHeaders: const {'x-tenant': 'tenant-1'},
        extraQuery: const {'api-version': '2026-01-01'},
      ),
      id: 'fixed-profile',
    );

    expect(created.displayName, 'Anthropic Production');
    expect(created.protocol, LlmProtocol.anthropicMessages);
    expect(created.baseUrl, 'https://api.anthropic.com/v1');
    expect(created.endpointPath, 'messages');
    expect(created.modelId, 'claude-test');
    expect(created.authHeaderName, 'x-api-key');
    expect(created.authValueTemplate, '{{apiKey}}');
    expect(created.anthropicVersion, '2026-10-21');
    expect(created.maxOutputTokens, 8192);
    expect(created.extraHeaders, {'x-tenant': 'tenant-1'});
    expect(created.extraQuery, {'api-version': '2026-01-01'});

    final stored = await repo.findProfile(SpaceId.forUser(7), created.id);
    expect(stored?.toInput().modelId, 'claude-test');
    expect(stored?.extraHeaders, created.extraHeaders);
    expect(stored?.extraQuery, created.extraQuery);
    expect(
      (await repo.listProfiles(SpaceId.forUser(7))).single.id,
      'fixed-profile',
    );
  });

  test('updateProfile validates uniqueness and refreshes updatedAt', () async {
    var now = DateTime.utc(2026, 10, 24, 12);
    final updateRepo = LlmProviderRepository(db, now: () => now);
    final first = await updateRepo.createProfile(
      SpaceId.guest(),
      _input(name: 'One'),
    );
    await updateRepo.createProfile(SpaceId.guest(), _input(name: 'Two'));

    await expectLater(
      updateRepo.updateProfile(
        SpaceId.guest(),
        first.id,
        _input(name: ' two '),
      ),
      throwsArgumentError,
    );

    now = DateTime.utc(2026, 10, 24, 13);
    final updated = await updateRepo.updateProfile(
      SpaceId.guest(),
      first.id,
      _input(name: ' one updated ', modelId: 'new-model'),
    );
    expect(updated.displayName, 'one updated');
    expect(updated.modelId, 'new-model');
    expect(updated.createdAt, DateTime.utc(2026, 10, 24, 12));
    expect(updated.updatedAt, DateTime.utc(2026, 10, 24, 13));
  });

  test('rejects the twenty-first profile', () async {
    for (var i = 0; i < 20; i++) {
      await repo.createProfile(SpaceId.guest(), _input(name: 'P$i'));
    }

    await expectLater(
      repo.createProfile(SpaceId.guest(), _input(name: 'P20')),
      throwsArgumentError,
    );
  });

  test('rejects invalid display names', () async {
    for (final name in ['   ', List.filled(41, 'a').join()]) {
      await expectLater(
        repo.createProfile(SpaceId.guest(), _input(name: name)),
        throwsArgumentError,
      );
    }
    final maximum = await repo.createProfile(
      SpaceId.guest(),
      _input(name: List.filled(40, 'a').join()),
    );
    expect(maximum.displayName.length, 40);
  });

  test('display names are unique only within a space', () async {
    await repo.createProfile(SpaceId.guest(), _input(name: 'Shared'));
    await repo.createProfile(SpaceId.forUser(7), _input(name: ' shared '));

    expect(await repo.listProfiles(SpaceId.guest()), hasLength(1));
    expect(await repo.listProfiles(SpaceId.forUser(7)), hasLength(1));
  });

  test('rejects invalid base urls', () async {
    for (final baseUrl in [
      'api.openai.com/v1',
      'ftp://api.openai.com/v1',
      'https://api.openai.com/v1?key=value',
      'https://api.openai.com/v1#fragment',
    ]) {
      await expectLater(
        repo.createProfile(SpaceId.guest(), _input(baseUrl: baseUrl)),
        throwsArgumentError,
      );
    }
  });

  test('rejects invalid endpoint paths and blank model ids', () async {
    for (final endpointPath in [
      '/chat',
      'chat?x=1',
      'chat#fragment',
      'https://example.test/chat',
      '',
    ]) {
      await expectLater(
        repo.createProfile(SpaceId.guest(), _input(endpointPath: endpointPath)),
        throwsArgumentError,
      );
    }
    await expectLater(
      repo.createProfile(SpaceId.guest(), _input(modelId: '   ')),
      throwsArgumentError,
    );
  });

  test('rejects too many extra headers or query parameters', () async {
    final tooMany = {for (var i = 0; i < 31; i++) 'x-$i': '$i'};
    await expectLater(
      repo.createProfile(SpaceId.guest(), _input(extraHeaders: tooMany)),
      throwsArgumentError,
    );
    await expectLater(
      repo.createProfile(SpaceId.guest(), _input(extraQuery: tooMany)),
      throwsArgumentError,
    );
  });

  test('rejects api key placeholder in query', () async {
    await expectLater(
      repo.createProfile(
        SpaceId.guest(),
        _input(extraQuery: const {'key': '{{apiKey}}'}),
      ),
      throwsArgumentError,
    );
    await expectLater(
      repo.createProfile(
        SpaceId.guest(),
        _input(extraQuery: const {'{{apiKey}}': 'value'}),
      ),
      throwsArgumentError,
    );
  });

  test(
    'rejects literal auth values and credential-like query values',
    () async {
      await expectLater(
        repo.createProfile(
          SpaceId.guest(),
          _input(
            authHeaderName: 'x-api-key',
            authValueTemplate: 'literal-secret',
          ),
        ),
        throwsArgumentError,
      );
      for (final extraQuery in [
        const {'api_key': 'literal-secret'},
        const {'access_token': 'literal-secret'},
        const {'tenant': 'sk-live-literal-secret'},
      ]) {
        await expectLater(
          repo.createProfile(SpaceId.guest(), _input(extraQuery: extraQuery)),
          throwsArgumentError,
        );
      }
    },
  );

  test('credential-like extra headers require the api key template', () async {
    await expectLater(
      repo.createProfile(
        SpaceId.guest(),
        _input(extraHeaders: const {'x-auth-token': 'literal-secret'}),
      ),
      throwsArgumentError,
    );

    final profile = await repo.createProfile(
      SpaceId.guest(),
      _input(extraHeaders: const {'x-auth-token': '{{apiKey}}'}),
    );

    expect(profile.extraHeaders, const {'x-auth-token': '{{apiKey}}'});
    expect(profile.extraHeaders.values, isNot(contains('literal-secret')));
  });

  test('rejects auth headers in extra headers case-insensitively', () async {
    for (final extraHeaders in [
      const {'Authorization': 'other'},
      const {'x-api-key': 'other'},
      const {'api-key': 'other'},
    ]) {
      await expectLater(
        repo.createProfile(SpaceId.guest(), _input(extraHeaders: extraHeaders)),
        throwsArgumentError,
      );
    }
  });

  test('rejects duplicate extra header names ignoring case', () async {
    await expectLater(
      repo.createProfile(
        SpaceId.guest(),
        _input(extraHeaders: const {'x-tenant': 'one', 'X-Tenant': 'two'}),
      ),
      throwsArgumentError,
    );
  });

  test('rejects max output tokens outside the supported range', () async {
    for (final maxOutputTokens in [0, 1000001]) {
      await expectLater(
        repo.createProfile(
          SpaceId.guest(),
          _input(maxOutputTokens: maxOutputTokens),
        ),
        throwsArgumentError,
      );
    }
  });

  test('does not persist an api key in profile rows', () async {
    await repo.createProfile(SpaceId.guest(), _input(name: 'Safe'));
    final rows = await db.select(db.llmProfiles).get();
    expect(
      jsonEncode(rows.map((row) => row.toJson()).toList()),
      isNot(contains('secret')),
    );
  });
  test('openai_responses profile round-trips and transfers', () async {
    final created = await repo.createProfile(
      SpaceId.guest(),
      _input(
        name: 'Responses',
        protocol: LlmProtocol.openAiResponses,
        endpointPath: 'responses',
        modelId: 'gpt-responses',
      ),
    );
    expect(created.protocol, LlmProtocol.openAiResponses);
    final stored = await repo.findProfile(SpaceId.guest(), created.id);
    expect(stored?.protocol, LlmProtocol.openAiResponses);
    final snapshot = await repo.snapshotAiSettings(SpaceId.guest());
    expect(snapshot.profiles.single['protocol'], 'openai_responses');
  });

  group('AI settings transfer', () {
    test(
      'snapshot preserves profile fields and active id without keys',
      () async {
        final profile = await repo.createProfile(
          SpaceId.guest(),
          _input(
            name: 'Transfer profile',
            protocol: LlmProtocol.anthropicMessages,
            baseUrl: 'https://api.anthropic.com/v1',
            endpointPath: 'messages',
            modelId: 'claude-transfer',
            authHeaderName: 'x-api-key',
            authValueTemplate: '{{apiKey}}',
            anthropicVersion: '2026-10-21',
            maxOutputTokens: 8192,
            extraHeaders: const {'x-tenant': 'tenant-1'},
            extraQuery: const {'api-version': '2026-01-01'},
          ),
          id: 'profile-transfer',
        );

        final settings = await repo.snapshotAiSettings(SpaceId.guest());

        expect(settings.activeProfileId, profile.id);
        expect(settings.profiles, hasLength(1));
        expect(settings.profiles.single, <String, Object?>{
          'id': 'profile-transfer',
          'displayName': 'Transfer profile',
          'protocol': 'anthropic_messages',
          'baseUrl': 'https://api.anthropic.com/v1',
          'endpointPath': 'messages',
          'modelId': 'claude-transfer',
          'authHeaderName': 'x-api-key',
          'authValueTemplate': '{{apiKey}}',
          'anthropicVersion': '2026-10-21',
          'maxOutputTokens': 8192,
          'extraHeaders': <String, String>{'x-tenant': 'tenant-1'},
          'extraQuery': <String, String>{'api-version': '2026-01-01'},
        });
        expect(settings.profiles.single, isNot(contains('apiKey')));
        expect(settings.profiles.single, isNot(contains('hasApiKey')));
        expect(settings.profiles.single, isNot(contains('createdAt')));
        expect(settings.profiles.single, isNot(contains('updatedAt')));
      },
    );

    test(
      'mergeKeepLocal adds new profiles and keeps conflicts local',
      () async {
        await repo.createProfile(
          SpaceId.guest(),
          _input(name: 'Local conflict', modelId: 'local-model'),
          id: 'conflict',
        );
        await repo.createProfile(
          SpaceId.guest(),
          _input(name: 'Local only', modelId: 'local-only-model'),
          id: 'local-only',
        );
        await repo.setActiveProfile(SpaceId.guest(), 'conflict');

        await repo.restoreAiSettings(
          space: SpaceId.guest(),
          settings: TransferAiSettings(
            profiles: [
              _transferProfile(
                id: 'conflict',
                name: 'Imported conflict',
                modelId: 'imported-model',
              ),
              _transferProfile(
                id: 'imported-only',
                name: 'Imported only',
                modelId: 'imported-only-model',
              ),
            ],
            activeProfileId: 'conflict',
          ),
          mode: TransferConflictMode.mergeKeepLocal,
        );

        final profiles = await repo.listProfiles(SpaceId.guest());
        expect(profiles.map((profile) => profile.id).toSet(), {
          'conflict',
          'local-only',
          'imported-only',
        });
        expect(
          profiles.singleWhere((profile) => profile.id == 'conflict').modelId,
          'local-model',
        );
        expect(
          profiles
              .singleWhere((profile) => profile.id == 'conflict')
              .displayName,
          'Local conflict',
        );
        expect(
          profiles
              .singleWhere((profile) => profile.id == 'imported-only')
              .modelId,
          'imported-only-model',
        );
        expect((await repo.activeProfile(SpaceId.guest()))?.id, 'conflict');
      },
    );

    test('mergeUseImport adds new profiles and replaces conflicts', () async {
      await repo.createProfile(
        SpaceId.guest(),
        _input(name: 'Local conflict', modelId: 'local-model'),
        id: 'conflict',
      );
      await repo.createProfile(
        SpaceId.guest(),
        _input(name: 'Local only', modelId: 'local-only-model'),
        id: 'local-only',
      );
      await repo.setActiveProfile(SpaceId.guest(), 'local-only');

      await repo.restoreAiSettings(
        space: SpaceId.guest(),
        settings: TransferAiSettings(
          profiles: [
            _transferProfile(
              id: 'conflict',
              name: 'Imported conflict',
              modelId: 'imported-model',
            ),
            _transferProfile(
              id: 'imported-only',
              name: 'Imported only',
              modelId: 'imported-only-model',
            ),
          ],
          activeProfileId: 'conflict',
        ),
        mode: TransferConflictMode.mergeUseImport,
      );

      final profiles = await repo.listProfiles(SpaceId.guest());
      expect(profiles.map((profile) => profile.id).toSet(), {
        'conflict',
        'local-only',
        'imported-only',
      });
      expect(
        profiles.singleWhere((profile) => profile.id == 'conflict').modelId,
        'imported-model',
      );
      expect(
        profiles.singleWhere((profile) => profile.id == 'conflict').displayName,
        'Imported conflict',
      );
      expect((await repo.activeProfile(SpaceId.guest()))?.id, 'conflict');
    });

    test(
      'replaceCategory clears local profiles before restoring imported ones',
      () async {
        await repo.createProfile(
          SpaceId.guest(),
          _input(name: 'Local one'),
          id: 'local-one',
        );
        await repo.createProfile(
          SpaceId.guest(),
          _input(name: 'Local two'),
          id: 'local-two',
        );
        await repo.setActiveProfile(SpaceId.guest(), 'local-two');

        await repo.restoreAiSettings(
          space: SpaceId.guest(),
          settings: TransferAiSettings(
            profiles: [
              _transferProfile(id: 'imported-one', name: 'Imported one'),
              _transferProfile(id: 'imported-two', name: 'Imported two'),
            ],
            activeProfileId: 'imported-two',
          ),
          mode: TransferConflictMode.replaceCategory,
        );

        expect(
          (await repo.listProfiles(SpaceId.guest()))
              .map((profile) => profile.id)
              .toSet(),
          {'imported-one', 'imported-two'},
        );
        expect(await repo.findProfile(SpaceId.guest(), 'local-one'), isNull);
        expect(await repo.findProfile(SpaceId.guest(), 'local-two'), isNull);
        expect((await repo.activeProfile(SpaceId.guest()))?.id, 'imported-two');
      },
    );

    test(
      'active profile follows imported id when available under each mode',
      () async {
        await repo.createProfile(
          SpaceId.guest(),
          _input(name: 'Local active'),
          id: 'local-active',
        );
        await repo.setActiveProfile(SpaceId.guest(), 'local-active');

        await repo.restoreAiSettings(
          space: SpaceId.guest(),
          settings: TransferAiSettings(
            profiles: [
              _transferProfile(id: 'imported-active', name: 'Imported active'),
            ],
            activeProfileId: 'imported-active',
          ),
          mode: TransferConflictMode.mergeKeepLocal,
        );
        expect(
          (await repo.activeProfile(SpaceId.guest()))?.id,
          'imported-active',
        );

        await repo.restoreAiSettings(
          space: SpaceId.guest(),
          settings: const TransferAiSettings(
            profiles: [],
            activeProfileId: 'missing-imported-id',
          ),
          mode: TransferConflictMode.mergeUseImport,
        );
        expect(
          (await repo.activeProfile(SpaceId.guest()))?.id,
          'imported-active',
        );

        await repo.restoreAiSettings(
          space: SpaceId.guest(),
          settings: const TransferAiSettings(
            profiles: [],
            activeProfileId: 'missing-imported-id',
          ),
          mode: TransferConflictMode.replaceCategory,
        );
        expect(await repo.activeProfile(SpaceId.guest()), isNull);
      },
    );
  });

  group('ensureBuiltInMimo', () {
    test('creates a prefilled MiMo profile once and activates it', () async {
      await repo.ensureBuiltInMimo(SpaceId.guest());
      await repo.ensureBuiltInMimo(SpaceId.guest());

      final profiles = await repo.listProfiles(SpaceId.guest());
      expect(profiles, hasLength(1));
      final mimo = profiles.single;
      expect(mimo.id, CloudBuiltInConfigs.mimoLlmId);
      expect(mimo.displayName, 'MiMo');
      expect(mimo.protocol, LlmProtocol.openAiChatCompletions);
      expect(mimo.baseUrl, 'https://api.xiaomimimo.com/v1');
      expect(mimo.endpointPath, 'chat/completions');
      expect(mimo.modelId, 'mimo-v2.6-flash');
      expect(mimo.authHeaderName, 'Authorization');
      expect(mimo.authValueTemplate, 'Bearer {{apiKey}}');
      expect(mimo.isReady, isTrue);
      expect((await repo.activeProfile(SpaceId.guest()))?.id, mimo.id);
    });

    test('keeps existing profiles and the active selection', () async {
      final existing = await repo.createProfile(
        SpaceId.guest(),
        _input(name: 'OpenAI'),
      );

      await repo.ensureBuiltInMimo(SpaceId.guest());

      final profiles = await repo.listProfiles(SpaceId.guest());
      expect(
        profiles.map((profile) => profile.id),
        containsAll([existing.id, CloudBuiltInConfigs.mimoLlmId]),
      );
      expect((await repo.activeProfile(SpaceId.guest()))?.id, existing.id);
    });

    test('uses a free name when MiMo is already taken', () async {
      await repo.createProfile(SpaceId.guest(), _input(name: 'MiMo'));

      await repo.ensureBuiltInMimo(SpaceId.guest());

      final builtIn = await repo.findProfile(
        SpaceId.guest(),
        CloudBuiltInConfigs.mimoLlmId,
      );
      expect(builtIn?.displayName, 'MiMo 2');
    });

    test('does not recreate a deleted MiMo profile', () async {
      await repo.ensureBuiltInMimo(SpaceId.guest());
      await repo.deleteProfile(SpaceId.guest(), CloudBuiltInConfigs.mimoLlmId);

      await repo.ensureBuiltInMimo(SpaceId.guest());

      expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
    });

    test('does not recreate an archived MiMo profile', () async {
      await repo.ensureBuiltInMimo(SpaceId.guest());
      await repo.archiveProfile(SpaceId.guest(), CloudBuiltInConfigs.mimoLlmId);

      await repo.ensureBuiltInMimo(SpaceId.guest());

      expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
      expect(
        await repo.findProfile(SpaceId.guest(), CloudBuiltInConfigs.mimoLlmId),
        isNotNull,
      );
    });

    test('skips creation when the profile limit is reached', () async {
      for (
        var index = 0;
        index < LlmProviderRepository.maxProfilesPerSpace;
        index++
      ) {
        await repo.createProfile(SpaceId.guest(), _input(name: 'Model $index'));
      }

      await repo.ensureBuiltInMimo(SpaceId.guest());

      final profiles = await repo.listProfiles(SpaceId.guest());
      expect(profiles, hasLength(LlmProviderRepository.maxProfilesPerSpace));
      expect(
        profiles.where(
          (profile) => profile.id == CloudBuiltInConfigs.mimoLlmId,
        ),
        isEmpty,
      );
    });
  });
}

Map<String, Object?> _transferProfile({
  required String id,
  required String name,
  String modelId = 'model-id',
}) {
  return <String, Object?>{
    'id': id,
    'displayName': name,
    'protocol': LlmProtocol.openAiChatCompletions.wire,
    'baseUrl': 'https://api.openai.com/v1',
    'endpointPath': 'chat/completions',
    'modelId': modelId,
    'authHeaderName': 'Authorization',
    'authValueTemplate': 'Bearer {{apiKey}}',
    'anthropicVersion': null,
    'maxOutputTokens': defaultMaxOutputTokens,
    'extraHeaders': <String, String>{},
    'extraQuery': <String, String>{},
  };
}

LlmProfileInput _input({
  String name = 'OpenAI',
  LlmProtocol protocol = LlmProtocol.openAiChatCompletions,
  String baseUrl = 'https://api.openai.com/v1',
  String endpointPath = 'chat/completions',
  String modelId = 'model-id',
  String? authHeaderName = 'Authorization',
  String? authValueTemplate = 'Bearer {{apiKey}}',
  String? anthropicVersion,
  int maxOutputTokens = defaultMaxOutputTokens,
  Map<String, String> extraHeaders = const {},
  Map<String, String> extraQuery = const {},
}) {
  return LlmProfileInput(
    displayName: name,
    protocol: protocol,
    baseUrl: baseUrl,
    endpointPath: endpointPath,
    modelId: modelId,
    authHeaderName: authHeaderName,
    authValueTemplate: authValueTemplate,
    anthropicVersion: anthropicVersion,
    maxOutputTokens: maxOutputTokens,
    extraHeaders: extraHeaders,
    extraQuery: extraQuery,
  );
}
