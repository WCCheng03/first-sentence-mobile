import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../features/local_ai/domain/space_id.dart';
import '../db/app_database.dart' as app_db;
import 'cloud_credential_store.dart';
import 'cloud_engine_config.dart';

class CloudConfigRepository {
  CloudConfigRepository(
    this._database, {
    this.credentials,
    Uuid? uuid,
    DateTime Function()? now,
    this.newId,
  }) : _uuid = uuid ?? const Uuid(),
       _now = now ?? (() => DateTime.now().toUtc());

  final app_db.AppDatabase _database;
  final CloudCredentialStore? credentials;
  final Uuid _uuid;
  final DateTime Function() _now;
  final String Function()? newId;

  app_db.AppDatabase get database => _database;

  Future<CloudProviderConfig?> active(
    SpaceId space,
    AiModality modality,
  ) async {
    if (modality == AiModality.llm) {
      final active = await (_database.select(
        _database.llmActiveProfiles,
      )..where((row) => row.spaceId.equals(space.value))).getSingleOrNull();
      final id = active?.profileId?.trim();
      if (id == null || id.isEmpty) {
        return null;
      }
      final row = await _findLlmRow(space, id);
      if (row == null || row.isArchived || !row.isReady) {
        return null;
      }
      return _llmFromRow(row);
    }

    final active =
        await (_database.select(_database.cloudActiveProviders)..where(
              (row) =>
                  row.spaceId.equals(space.value) &
                  row.modality.equals(modality.name),
            ))
            .getSingleOrNull();
    final id = active?.providerId?.trim();
    if (id == null || id.isEmpty) {
      return null;
    }
    final row = await _findVoiceRow(space, modality, id);
    if (row == null || row.isArchived || !row.isReady) {
      return null;
    }
    return _voiceFromRow(row);
  }

  Future<CloudProviderConfig?> find(CloudConfigRef ref) async {
    if (ref.modality == AiModality.llm) {
      final row = await _findLlmRow(ref.space, ref.id);
      return row == null ? null : _llmFromRow(row);
    }
    final row = await _findVoiceRow(ref.space, ref.modality, ref.id);
    return row == null ? null : _voiceFromRow(row);
  }

  Future<List<CloudProviderConfig>> list(
    SpaceId space,
    AiModality modality, {
    bool includeArchived = false,
  }) async {
    if (modality == AiModality.llm) {
      final query = _database.select(_database.llmProfiles)
        ..where((row) => row.spaceId.equals(space.value))
        ..orderBy([
          (row) => drift.OrderingTerm(expression: row.createdAt),
          (row) => drift.OrderingTerm(expression: row.id),
        ]);
      if (!includeArchived) {
        query.where((row) => row.isArchived.equals(false));
      }
      final rows = await query.get();
      return rows.map(_llmFromRow).toList(growable: false);
    }

    final query = _database.select(_database.voiceProviderProfiles)
      ..where(
        (row) =>
            row.spaceId.equals(space.value) &
            row.modality.equals(modality.name),
      )
      ..orderBy([
        (row) => drift.OrderingTerm(expression: row.createdAt),
        (row) => drift.OrderingTerm(expression: row.id),
      ]);
    if (!includeArchived) {
      query.where((row) => row.isArchived.equals(false));
    }
    final rows = await query.get();
    return rows.map(_voiceFromRow).toList(growable: false);
  }

  Future<CloudProviderConfig> save(CloudProviderConfig config) {
    return _database.transaction(() async {
      _validate(config);
      final now = _now().toUtc();
      if (config.modality == AiModality.llm) {
        return _saveLlm(config, now);
      }
      return _saveVoice(config, now);
    });
  }

  Future<void> activate(CloudConfigRef ref) async {
    await _database.transaction(() async {
      final config = await find(ref);
      if (config == null || config.isArchived || !config.isReady) {
        throw ArgumentError.value(ref, 'ref', 'cloud provider is not ready');
      }
      if (ref.modality == AiModality.llm) {
        await _database
            .into(_database.llmActiveProfiles)
            .insertOnConflictUpdate(
              app_db.LlmActiveProfilesCompanion.insert(
                spaceId: ref.space.value,
                profileId: drift.Value(ref.id),
              ),
            );
      } else {
        await _database
            .into(_database.cloudActiveProviders)
            .insertOnConflictUpdate(
              app_db.CloudActiveProvidersCompanion.insert(
                spaceId: ref.space.value,
                modality: ref.modality.name,
                providerId: drift.Value(ref.id),
              ),
            );
      }
    });
  }

  /// Re-reads the stored row inside the activation transaction, so a draft or
  /// concurrently archived profile can never be activated by an older UI copy.
  Future<CloudProviderConfig> activateReady(CloudConfigRef ref) {
    return _database.transaction(() async {
      final config = await find(ref);
      if (config == null ||
          config.isArchived ||
          !config.isReady ||
          config.endpoint.baseUrl.trim().isEmpty ||
          config.modelName.trim().isEmpty) {
        throw ArgumentError.value(ref, 'ref', 'cloud provider is not ready');
      }
      if (ref.modality == AiModality.llm) {
        await _database
            .into(_database.llmActiveProfiles)
            .insertOnConflictUpdate(
              app_db.LlmActiveProfilesCompanion.insert(
                spaceId: ref.space.value,
                profileId: drift.Value(ref.id),
              ),
            );
      } else {
        await _database
            .into(_database.cloudActiveProviders)
            .insertOnConflictUpdate(
              app_db.CloudActiveProvidersCompanion.insert(
                spaceId: ref.space.value,
                modality: ref.modality.name,
                providerId: drift.Value(ref.id),
              ),
            );
      }
      return config;
    });
  }

  Future<CloudProviderConfig> saveAsNew(CloudProviderConfig config) {
    return save(_withNewId(config.copyWith(isArchived: false)));
  }

  Future<void> clearActive(SpaceId space, AiModality modality) async {
    if (modality == AiModality.llm) {
      await _database
          .into(_database.llmActiveProfiles)
          .insertOnConflictUpdate(
            app_db.LlmActiveProfilesCompanion.insert(
              spaceId: space.value,
              profileId: const drift.Value(null),
            ),
          );
      return;
    }
    await _database
        .into(_database.cloudActiveProviders)
        .insertOnConflictUpdate(
          app_db.CloudActiveProvidersCompanion.insert(
            spaceId: space.value,
            modality: modality.name,
            providerId: const drift.Value(null),
          ),
        );
  }

  Future<void> archiveOrDelete(CloudConfigRef ref) {
    return _database.transaction(() async {
      final config = await find(ref);
      if (config == null) {
        return;
      }
      final activeConfig = await active(ref.space, ref.modality);
      if (activeConfig?.id == ref.id) {
        await clearActive(ref.space, ref.modality);
      }

      if (await _isReferenced(ref) || !config.isArchived) {
        if (ref.modality == AiModality.llm) {
          await (_database.update(_database.llmProfiles)..where(
                (row) =>
                    row.id.equals(ref.id) & row.spaceId.equals(ref.space.value),
              ))
              .write(
                const app_db.LlmProfilesCompanion(
                  isArchived: drift.Value(true),
                ),
              );
        } else {
          await (_database.update(_database.voiceProviderProfiles)..where(
                (row) =>
                    row.id.equals(ref.id) &
                    row.spaceId.equals(ref.space.value) &
                    row.modality.equals(ref.modality.name),
              ))
              .write(
                const app_db.VoiceProviderProfilesCompanion(
                  isArchived: drift.Value(true),
                ),
              );
        }
        return;
      }

      if (ref.modality == AiModality.llm) {
        await (_database.delete(_database.llmProfiles)..where(
              (row) =>
                  row.id.equals(ref.id) & row.spaceId.equals(ref.space.value),
            ))
            .go();
      } else {
        await (_database.delete(_database.voiceProviderProfiles)..where(
              (row) =>
                  row.id.equals(ref.id) &
                  row.spaceId.equals(ref.space.value) &
                  row.modality.equals(ref.modality.name),
            ))
            .go();
      }
      await credentials?.clear(ref);
    });
  }

  Future<void> ensureBuiltIns(SpaceId space) async {
    final asrRef = CloudConfigRef(
      space: space,
      modality: AiModality.asr,
      id: CloudBuiltInConfigs.mimoAsrId,
    );
    final fishAsrRef = CloudConfigRef(
      space: space,
      modality: AiModality.asr,
      id: CloudBuiltInConfigs.fishAsrId,
    );
    final mimoTtsRef = CloudConfigRef(
      space: space,
      modality: AiModality.tts,
      id: CloudBuiltInConfigs.mimoTtsId,
    );
    final fishTtsRef = CloudConfigRef(
      space: space,
      modality: AiModality.tts,
      id: CloudBuiltInConfigs.fishTtsId,
    );

    await _ensureBuiltInVoiceConfig(CloudBuiltInConfigs.mimoAsr(space), asrRef);
    await _ensureBuiltInVoiceConfig(
      CloudBuiltInConfigs.fishAsr(space),
      fishAsrRef,
    );
    await _ensureBuiltInVoiceConfig(
      CloudBuiltInConfigs.mimoTts(space),
      mimoTtsRef,
    );
    await _ensureBuiltInVoiceConfig(
      CloudBuiltInConfigs.fishTts(space, modelName: await _fishModelFor(space)),
      fishTtsRef,
    );

    final asrActive = await _activeVoiceSelection(space, AiModality.asr);
    if (!asrActive.exists) {
      await activate(asrRef);
    } else if (asrActive.id != null &&
        asrActive.id != CloudBuiltInConfigs.mimoAsrId &&
        asrActive.id != CloudBuiltInConfigs.fishAsrId) {
      await clearActive(space, AiModality.asr);
    }

    final ttsActive = await _activeVoiceSelection(space, AiModality.tts);
    if (!ttsActive.exists) {
      await clearActive(space, AiModality.tts);
    } else if (ttsActive.id != null &&
        ttsActive.id != CloudBuiltInConfigs.mimoTtsId &&
        ttsActive.id != CloudBuiltInConfigs.fishTtsId) {
      await clearActive(space, AiModality.tts);
    }
  }

  Future<void> _ensureBuiltInVoiceConfig(
    CloudProviderConfig canonical,
    CloudConfigRef ref,
  ) async {
    final existing = await find(ref);
    if (existing == null) {
      await save(canonical.copyWith(isArchived: false, isReady: true));
      return;
    }
    final targetChanged =
        existing.credentialTargetIdentity != canonical.credentialTargetIdentity;
    if (targetChanged && await _isReferenced(ref)) {
      await (_database.update(_database.voiceProviderProfiles)..where(
            (row) =>
                row.id.equals(ref.id) &
                row.spaceId.equals(ref.space.value) &
                row.modality.equals(ref.modality.name),
          ))
          .write(
            app_db.VoiceProviderProfilesCompanion(
              displayName: drift.Value(canonical.displayName),
              isArchived: const drift.Value(false),
              isReady: const drift.Value(true),
              updatedAt: drift.Value(_now().toUtc()),
            ),
          );
      return;
    }
    await save(_canonicalBuiltIn(canonical, existing));
  }

  Future<({bool exists, String? id})> _activeVoiceSelection(
    SpaceId space,
    AiModality modality,
  ) async {
    final row =
        await (_database.select(_database.cloudActiveProviders)..where(
              (row) =>
                  row.spaceId.equals(space.value) &
                  row.modality.equals(modality.name),
            ))
            .getSingleOrNull();
    final id = row?.providerId?.trim();
    return (exists: row != null, id: id == null || id.isEmpty ? null : id);
  }

  CloudProviderConfig _canonicalBuiltIn(
    CloudProviderConfig canonical,
    CloudProviderConfig? existing,
  ) {
    final preserveFishVoice =
        canonical.adapterType == CloudAdapterType.fishTts &&
        existing?.adapterType == CloudAdapterType.fishTts;
    final preserveFishAsrModel =
        canonical.adapterType == CloudAdapterType.fishAsr &&
        existing?.adapterType == CloudAdapterType.fishAsr;
    return canonical.copyWith(
      modelName: preserveFishAsrModel
          ? existing!.modelName
          : canonical.modelName,
      extraParams: preserveFishVoice
          ? existing!.extraParams
          : canonical.extraParams,
      isArchived: false,
      isReady: true,
      createdAt: existing?.createdAt,
      updatedAt: existing?.updatedAt,
    );
  }

  Future<CloudProviderConfig> _saveLlm(
    CloudProviderConfig config,
    DateTime now,
  ) async {
    final existing = await _findLlmRow(config.space, config.id);
    if (existing == null) {
      final conflict = await (_database.select(
        _database.llmProfiles,
      )..where((row) => row.id.equals(config.id))).getSingleOrNull();
      final target = conflict == null ? config : _withNewId(config);
      await _database
          .into(_database.llmProfiles)
          .insert(_llmCompanion(target, now, existingCreatedAt: now));
      return _llmFromConfig(target, createdAt: now, updatedAt: now);
    }

    final oldConfig = _llmFromRow(existing);
    final targetChanged =
        oldConfig.credentialTargetIdentity != config.credentialTargetIdentity;
    if (targetChanged && await _isReferenced(config.ref)) {
      final copy = _withNewId(config);
      await _database
          .into(_database.llmProfiles)
          .insert(_llmCompanion(copy, now, existingCreatedAt: now));
      return _llmFromConfig(copy, createdAt: now, updatedAt: now);
    }
    if (targetChanged) {
      // A key is only valid for its original endpoint and auth shape.
      await credentials?.clear(config.ref);
    }

    final saved = config.copyWith(
      ref: config.ref,
      createdAt: existing.createdAt.toUtc(),
      updatedAt: now,
    );
    await (_database.update(_database.llmProfiles)..where(
          (row) =>
              row.id.equals(config.id) & row.spaceId.equals(config.space.value),
        ))
        .write(
          _llmCompanion(saved, now, existingCreatedAt: existing.createdAt),
        );
    return _llmFromConfig(
      saved,
      createdAt: existing.createdAt.toUtc(),
      updatedAt: now,
    );
  }

  Future<CloudProviderConfig> _saveVoice(
    CloudProviderConfig config,
    DateTime now,
  ) async {
    final existing = await _findVoiceRow(
      config.space,
      config.modality,
      config.id,
    );
    if (existing == null) {
      await _database
          .into(_database.voiceProviderProfiles)
          .insert(_voiceCompanion(config, now));
      return _voiceFromConfig(config, createdAt: now, updatedAt: now);
    }

    final oldConfig = _voiceFromRow(existing);
    final targetChanged =
        oldConfig.credentialTargetIdentity != config.credentialTargetIdentity;
    if (targetChanged && await _isReferenced(config.ref)) {
      final copy = _withNewId(config);
      await _database
          .into(_database.voiceProviderProfiles)
          .insert(_voiceCompanion(copy, now));
      return _voiceFromConfig(copy, createdAt: now, updatedAt: now);
    }
    if (targetChanged) {
      await credentials?.clear(config.ref);
    }

    await (_database.update(_database.voiceProviderProfiles)..where(
          (row) =>
              row.id.equals(config.id) &
              row.spaceId.equals(config.space.value) &
              row.modality.equals(config.modality.name),
        ))
        .write(
          _voiceCompanion(config, now, existingCreatedAt: existing.createdAt),
        );
    return _voiceFromConfig(
      config,
      createdAt: existing.createdAt.toUtc(),
      updatedAt: now,
    );
  }

  CloudProviderConfig _withNewId(CloudProviderConfig config) {
    final id = (newId?.call() ?? _uuid.v4()).trim();
    if (id.isEmpty) {
      throw StateError('generated cloud provider id is empty');
    }
    return config.copyWith(
      ref: config.ref.copyWith(id: id),
      createdAt: null,
      updatedAt: null,
    );
  }

  Future<bool> _isReferenced(CloudConfigRef ref) async {
    if (ref.modality == AiModality.llm) {
      final chat =
          await (_database.select(_database.chatSessions)
                ..where(
                  (row) =>
                      row.spaceId.equals(ref.space.value) &
                      row.llmConfigId.equals(ref.id),
                )
                ..limit(1))
              .getSingleOrNull();
      if (chat != null) {
        return true;
      }
      final practice =
          await (_database.select(_database.sentencePracticeSessions)
                ..where((row) => row.llmConfigId.equals(ref.id))
                ..limit(1))
              .getSingleOrNull();
      return practice != null;
    }
    if (ref.modality == AiModality.tts) {
      final chat =
          await (_database.select(_database.chatSessions)
                ..where(
                  (row) =>
                      row.spaceId.equals(ref.space.value) &
                      row.ttsConfigId.equals(ref.id),
                )
                ..limit(1))
              .getSingleOrNull();
      return chat != null;
    }
    return false;
  }

  Future<app_db.LlmProfile?> _findLlmRow(SpaceId space, String id) {
    return (_database.select(_database.llmProfiles)
          ..where((row) => row.id.equals(id) & row.spaceId.equals(space.value)))
        .getSingleOrNull();
  }

  Future<app_db.VoiceProviderProfileRow?> _findVoiceRow(
    SpaceId space,
    AiModality modality,
    String id,
  ) {
    return (_database.select(_database.voiceProviderProfiles)..where(
          (row) =>
              row.id.equals(id) &
              row.spaceId.equals(space.value) &
              row.modality.equals(modality.name),
        ))
        .getSingleOrNull();
  }

  Future<String> _fishModelFor(SpaceId space) async {
    final row = await (_database.select(
      _database.ttsSettings,
    )..where((row) => row.spaceId.equals(space.value))).getSingleOrNull();
    final model = row?.fishModel?.trim();
    return model == null || model.isEmpty ? 's3-pro' : model;
  }

  void _validate(CloudProviderConfig config) {
    if (config.id.trim().isEmpty) {
      throw ArgumentError.value(config.id, 'id', 'must not be empty');
    }
    if (config.displayName.trim().isEmpty) {
      throw ArgumentError.value(
        config.displayName,
        'displayName',
        'must not be empty',
      );
    }
    if (config.adapterType.modality != config.modality) {
      throw ArgumentError.value(
        config.adapterType.wire,
        'adapterType',
        'does not support ${config.modality.name}',
      );
    }
    final baseUrl = config.endpoint.baseUrl.trim();
    if (config.modality != AiModality.llm && baseUrl.isNotEmpty) {
      final uri = config.endpoint.uri;
      if (uri.scheme.toLowerCase() != 'https') {
        throw ArgumentError.value(
          config.endpoint.baseUrl,
          'baseUrl',
          'voice endpoints require HTTPS',
        );
      }
    }
    if (config.isReady) {
      if (baseUrl.isEmpty) {
        throw ArgumentError.value(
          config.endpoint.baseUrl,
          'baseUrl',
          'must not be empty',
        );
      }
      if (config.modelName.trim().isEmpty) {
        throw ArgumentError.value(
          config.modelName,
          'modelName',
          'must not be empty',
        );
      }
      config.endpoint.uri;
      if (config.auth.mode == CloudAuthMode.header) {
        final header = config.auth.headerName?.trim() ?? '';
        final template = config.auth.valueTemplate ?? '';
        if (header.isEmpty || !template.contains('{{apiKey}}')) {
          throw ArgumentError.value(
            config.auth.valueTemplate,
            'authValueTemplate',
            'must contain {{apiKey}}',
          );
        }
      }
      config.auth.buildHeaders(
        config.auth.requiresCredential ? 'validation-placeholder' : null,
      );
    } else if (baseUrl.isNotEmpty) {
      config.endpoint.uri;
    }
  }

  app_db.LlmProfilesCompanion _llmCompanion(
    CloudProviderConfig config,
    DateTime now, {
    required DateTime existingCreatedAt,
  }) {
    final anthropicVersion = _extraString(
      config.extraParams,
      'anthropicVersion',
    );
    final maxOutputTokens = _extraInt(
      config.extraParams,
      'maxOutputTokens',
      4096,
    );
    final extraHeaders = _extraStringMap(config.extraParams, 'extraHeaders');
    final extraQuery = _extraStringMap(config.extraParams, 'extraQuery');
    final protocol = switch (config.adapterType) {
      CloudAdapterType.anthropicMessages => 'anthropic_messages',
      CloudAdapterType.openAiResponses => 'openai_responses',
      _ => 'openai_chat_completions',
    };
    return app_db.LlmProfilesCompanion.insert(
      id: config.id,
      spaceId: config.space.value,
      displayName: config.displayName,
      protocol: protocol,
      baseUrl: config.endpoint.baseUrl,
      endpointPath: config.endpoint.path,
      modelId: config.modelName,
      authHeaderName: drift.Value(config.auth.headerName),
      authValueTemplate: drift.Value(config.auth.valueTemplate),
      anthropicVersion: drift.Value(anthropicVersion),
      maxOutputTokens: drift.Value(maxOutputTokens),
      extraHeadersJson: drift.Value(jsonEncode(extraHeaders)),
      extraQueryJson: drift.Value(jsonEncode(extraQuery)),
      isArchived: drift.Value(config.isArchived),
      isReady: drift.Value(config.isReady),
      createdAt: existingCreatedAt,
      updatedAt: now,
    );
  }

  app_db.VoiceProviderProfilesCompanion _voiceCompanion(
    CloudProviderConfig config,
    DateTime now, {
    DateTime? existingCreatedAt,
  }) {
    return app_db.VoiceProviderProfilesCompanion.insert(
      id: config.id,
      spaceId: config.space.value,
      modality: config.modality.name,
      adapterType: config.adapterType.wire,
      displayName: config.displayName,
      baseUrl: config.endpoint.baseUrl,
      endpointPath: config.endpoint.path,
      modelName: config.modelName,
      authMode: drift.Value(config.auth.mode.name),
      authHeaderName: drift.Value(config.auth.headerName),
      authValueTemplate: drift.Value(config.auth.valueTemplate),
      extraParamsJson: drift.Value(jsonEncode(config.extraParams)),
      isArchived: drift.Value(config.isArchived),
      isReady: drift.Value(config.isReady),
      createdAt: existingCreatedAt ?? now,
      updatedAt: now,
    );
  }

  CloudProviderConfig _llmFromRow(app_db.LlmProfile row) {
    final extraParams = <String, Object?>{
      if (row.anthropicVersion != null)
        'anthropicVersion': row.anthropicVersion,
      'maxOutputTokens': row.maxOutputTokens,
      'extraHeaders': _decodeStringMap(row.extraHeadersJson, 'extraHeaders'),
      'extraQuery': _decodeStringMap(row.extraQueryJson, 'extraQuery'),
    };
    return CloudProviderConfig(
      ref: CloudConfigRef(
        space: SpaceId.parse(row.spaceId),
        modality: AiModality.llm,
        id: row.id,
      ),
      adapterType: switch (row.protocol) {
        'anthropic_messages' => CloudAdapterType.anthropicMessages,
        'openai_responses' => CloudAdapterType.openAiResponses,
        'openai_chat_completions' => CloudAdapterType.openAiChatCompletions,
        _ => throw ArgumentError.value(
          row.protocol,
          'protocol',
          'unknown llm protocol',
        ),
      },
      displayName: row.displayName,
      endpoint: CloudEndpoint(baseUrl: row.baseUrl, path: row.endpointPath),
      modelName: row.modelId,
      auth: row.authHeaderName == null || row.authValueTemplate == null
          ? const CloudAuthConfig.none()
          : CloudAuthConfig.header(
              headerName: row.authHeaderName!,
              valueTemplate: row.authValueTemplate!,
            ),
      extraParams: extraParams,
      isArchived: row.isArchived,
      isReady: row.isReady,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  CloudProviderConfig _voiceFromRow(app_db.VoiceProviderProfileRow row) {
    return CloudProviderConfig(
      ref: CloudConfigRef(
        space: SpaceId.parse(row.spaceId),
        modality: AiModality.fromWire(row.modality),
        id: row.id,
      ),
      adapterType: CloudAdapterType.fromWire(row.adapterType),
      displayName: row.displayName,
      endpoint: CloudEndpoint(baseUrl: row.baseUrl, path: row.endpointPath),
      modelName: row.modelName,
      auth: CloudAuthConfig.fromJson(<String, Object?>{
        'mode': row.authMode,
        'headerName': row.authHeaderName,
        'valueTemplate': row.authValueTemplate,
      }),
      extraParams: _decodeObject(row.extraParamsJson, 'extraParams'),
      isArchived: row.isArchived,
      isReady: row.isReady,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  CloudProviderConfig _llmFromConfig(
    CloudProviderConfig config, {
    required DateTime createdAt,
    required DateTime updatedAt,
  }) => config.copyWith(createdAt: createdAt, updatedAt: updatedAt);

  CloudProviderConfig _voiceFromConfig(
    CloudProviderConfig config, {
    required DateTime createdAt,
    required DateTime updatedAt,
  }) => config.copyWith(createdAt: createdAt, updatedAt: updatedAt);

  String? _extraString(Map<String, Object?> params, String key) {
    final value = params[key];
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  int _extraInt(Map<String, Object?> params, String key, int fallback) {
    final value = params[key];
    return value is int && value > 0 ? value : fallback;
  }

  Map<String, String> _extraStringMap(Map<String, Object?> params, String key) {
    final value = params[key];
    if (value is! Map) {
      return const <String, String>{};
    }
    return <String, String>{
      for (final entry in value.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  }

  Map<String, String> _decodeStringMap(String source, String field) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw FormatException('$field must be a JSON object.');
    }
    return <String, String>{
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  }

  Map<String, Object?> _decodeObject(String source, String field) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw FormatException('$field must be a JSON object.');
    }
    return Map<String, Object?>.unmodifiable(decoded.cast<String, Object?>());
  }
}
