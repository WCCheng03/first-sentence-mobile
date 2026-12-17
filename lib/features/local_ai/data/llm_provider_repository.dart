import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/db/app_database.dart' as app_db;
import '../../local_learning/domain/config_transfer.dart';
import '../domain/llm_credential_policy.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import 'mimo_service_config.dart';

class LlmProviderRepository {
  LlmProviderRepository(this._database, {Uuid? uuid, DateTime Function()? now})
    : _uuid = uuid ?? const Uuid(),
      _now = now ?? (() => DateTime.now().toUtc());

  static const int maxProfilesPerSpace = 20;
  static const int maxExtraParameters = 30;
  static const String builtInMimoMarkerPrefix =
      'llm_provider.builtin_mimo_created.v1';
  static const int _maxOutputTokens = 1000000;

  static String builtInMimoMarkerKey(SpaceId space) =>
      '$builtInMimoMarkerPrefix:${space.value}';
  static const Set<String> _commonAuthHeaderNames = {
    'authorization',
    'x-api-key',
    'api-key',
  };

  final app_db.AppDatabase _database;
  final Uuid _uuid;
  final DateTime Function() _now;

  Future<List<LlmProfile>> listProfiles(
    SpaceId space, {
    bool includeArchived = false,
  }) async {
    final query = _database.select(_database.llmProfiles)
      ..where((table) => table.spaceId.equals(space.value))
      ..orderBy([
        (table) => drift.OrderingTerm(expression: table.createdAt),
        (table) => drift.OrderingTerm(expression: table.id),
      ]);
    if (!includeArchived) {
      query.where((table) => table.isArchived.equals(false));
    }
    final rows = await query.get();
    return rows.map(_profileFromRow).toList(growable: false);
  }

  Future<LlmProfile?> findProfile(SpaceId space, String id) async {
    final row = await _findProfileRow(space, id);
    return row == null ? null : _profileFromRow(row);
  }

  Future<LlmProfile?> activeProfile(SpaceId space) async {
    final active = await _findActiveRow(space);
    final profileId = active?.profileId;
    if (profileId == null) {
      return null;
    }
    final profile = await findProfile(space, profileId);
    return profile == null || profile.isArchived || !profile.isReady
        ? null
        : profile;
  }

  /// Creates the prefilled MiMo text profile once per space.
  ///
  /// The row is an ordinary editable profile. A `sync_state` marker records
  /// the one-time creation, so deleting or archiving the card never brings it
  /// back.
  Future<void> ensureBuiltInMimo(SpaceId space) {
    return _database.transaction(() async {
      final markerKey = builtInMimoMarkerKey(space);
      final marker = await (_database.select(
        _database.syncState,
      )..where((table) => table.key.equals(markerKey))).getSingleOrNull();
      if (marker != null) {
        return;
      }

      final existing = await _findProfileRow(
        space,
        CloudBuiltInConfigs.mimoLlmId,
      );
      if (existing == null) {
        final rows = await (_database.select(
          _database.llmProfiles,
        )..where((table) => table.spaceId.equals(space.value))).get();
        if (rows.length < maxProfilesPerSpace) {
          await createProfile(
            space,
            LlmProfileInput(
              displayName: _availableBuiltInMimoName(rows),
              protocol: LlmProtocol.openAiChatCompletions,
              baseUrl: CloudBuiltInConfigs.mimoEndpoint.baseUrl,
              endpointPath: CloudBuiltInConfigs.mimoEndpoint.path,
              modelId: mimoDefaultTextModel,
              authHeaderName: CloudBuiltInConfigs.mimoAuth.headerName,
              authValueTemplate: CloudBuiltInConfigs.mimoAuth.valueTemplate,
            ),
            id: CloudBuiltInConfigs.mimoLlmId,
          );
        }
      }

      await _database
          .into(_database.syncState)
          .insert(
            app_db.SyncStateCompanion.insert(
              key: markerKey,
              value: const drift.Value('done'),
            ),
            mode: drift.InsertMode.insertOrIgnore,
          );
    });
  }

  Future<LlmProfile> createProfile(
    SpaceId space,
    LlmProfileInput input, {
    String? id,
  }) {
    return _database.transaction(() async {
      final validated = _validate(input);
      final existingRows = await (_database.select(
        _database.llmProfiles,
      )..where((table) => table.spaceId.equals(space.value))).get();
      if (existingRows.length >= maxProfilesPerSpace) {
        throw ArgumentError.value(
          space.value,
          'space',
          'at most $maxProfilesPerSpace profiles are allowed',
        );
      }
      _ensureUniqueName(existingRows, validated.displayNameKey);

      final profileId = (id ?? _uuid.v4()).trim();
      if (profileId.isEmpty) {
        throw ArgumentError.value(id, 'id', 'must not be empty');
      }
      final idRow = await (_database.select(
        _database.llmProfiles,
      )..where((table) => table.id.equals(profileId))).getSingleOrNull();
      if (idRow != null) {
        throw ArgumentError.value(id, 'id', 'already exists');
      }

      final now = _now().toUtc();
      await _database
          .into(_database.llmProfiles)
          .insert(
            _companionForCreate(
              id: profileId,
              space: space,
              input: validated,
              now: now,
            ),
          );

      final active = await _findActiveRow(space);
      if (validated.isReady && (active == null || active.profileId == null)) {
        await _writeActive(space, profileId);
      }

      return _profileFromInput(
        id: profileId,
        space: space,
        input: validated,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  Future<LlmProfile> updateProfile(
    SpaceId space,
    String id,
    LlmProfileInput input,
  ) {
    return _database.transaction(() async {
      final existing = await _findProfileRow(space, id);
      if (existing == null) {
        throw ArgumentError.value(id, 'id', 'profile does not exist');
      }

      final validated = _validate(input);
      final now = _now().toUtc();
      final targetChanged =
          _credentialTargetIdentity(_profileFromRow(existing).toInput()) !=
          _credentialTargetIdentity(input);
      if (targetChanged && await _isReferenced(space, id)) {
        final copyId = _uuid.v4();
        await _database
            .into(_database.llmProfiles)
            .insert(
              _companionForCreate(
                id: copyId,
                space: space,
                input: validated,
                now: now,
              ),
            );
        return _profileFromInput(
          id: copyId,
          space: space,
          input: validated,
          createdAt: now,
          updatedAt: now,
        );
      }

      final existingRows = await (_database.select(
        _database.llmProfiles,
      )..where((table) => table.spaceId.equals(space.value))).get();
      _ensureUniqueName(
        existingRows.where((row) => row.id != id),
        validated.displayNameKey,
      );

      await (_database.update(_database.llmProfiles)..where(
            (table) => table.id.equals(id) & table.spaceId.equals(space.value),
          ))
          .write(_companionForUpdate(validated, now));

      return _profileFromInput(
        id: id,
        space: space,
        input: validated,
        createdAt: existing.createdAt.toUtc(),
        updatedAt: now,
      );
    });
  }

  Future<bool> isReferenced(SpaceId space, String id) =>
      _isReferenced(space, id);

  Future<void> archiveProfile(SpaceId space, String id) {
    return _database.transaction(() async {
      final profile = await _findProfileRow(space, id);
      if (profile == null) {
        return;
      }
      final active = await _findActiveRow(space);
      if (active?.profileId == id) {
        await _writeActive(space, null);
      }
      await (_database.update(_database.llmProfiles)..where(
            (table) => table.id.equals(id) & table.spaceId.equals(space.value),
          ))
          .write(
            const app_db.LlmProfilesCompanion(isArchived: drift.Value(true)),
          );
    });
  }

  Future<bool> _isReferenced(SpaceId space, String id) async {
    final chat =
        await (_database.select(_database.chatSessions)
              ..where(
                (row) =>
                    row.spaceId.equals(space.value) &
                    row.llmConfigId.equals(id),
              )
              ..limit(1))
            .getSingleOrNull();
    if (chat != null) {
      return true;
    }
    final practice =
        await (_database.select(_database.sentencePracticeSessions)
              ..where((row) => row.llmConfigId.equals(id))
              ..limit(1))
            .getSingleOrNull();
    return practice != null;
  }

  Future<void> setActiveProfile(SpaceId space, String id) {
    return _database.transaction(() async {
      final profile = await _findProfileRow(space, id);
      if (profile == null || profile.isArchived || !profile.isReady) {
        throw ArgumentError.value(id, 'id', 'profile is not ready');
      }
      await _writeActive(space, id);
    });
  }

  Future<void> clearActiveProfile(SpaceId space) async {
    await _writeActive(space, null);
  }

  Future<void> deleteProfile(SpaceId space, String id) {
    return _database.transaction(() async {
      final profile = await _findProfileRow(space, id);
      if (profile == null) {
        return;
      }

      final active = await _findActiveRow(space);
      if (active?.profileId == id) {
        await _writeActive(space, null);
      }
      await (_database.delete(_database.llmProfiles)..where(
            (table) => table.id.equals(id) & table.spaceId.equals(space.value),
          ))
          .go();
    });
  }

  /// Captures model profile configuration and the active profile id.
  ///
  /// API keys are stored separately and are intentionally absent from this
  /// transfer shape.
  Future<TransferAiSettings> snapshotAiSettings(SpaceId space) {
    return _database.transaction(() async {
      final rows =
          await (_database.select(_database.llmProfiles)
                ..where((table) => table.spaceId.equals(space.value))
                ..orderBy([
                  (table) => drift.OrderingTerm(expression: table.createdAt),
                  (table) => drift.OrderingTerm(expression: table.id),
                ]))
              .get();
      final active = await _findActiveRow(space);
      return TransferAiSettings(
        profiles: List<Map<String, Object?>>.unmodifiable(
          rows.map(_profileToTransferRecord),
        ),
        activeProfileId: active?.profileId,
      );
    });
  }

  /// Restores model profile configuration in one database transaction.
  ///
  /// API keys are deliberately not touched here. Secure storage is updated by
  /// the key-bundle path only after a bundle has been decrypted successfully.
  Future<void> restoreAiSettings({
    required SpaceId space,
    required TransferAiSettings settings,
    required TransferConflictMode mode,
  }) {
    return _database.transaction(() async {
      final imported = _parseTransferProfiles(settings.profiles);
      final importedById = <String, _TransferLlmProfile>{
        for (final profile in imported) profile.id: profile,
      };
      final localRows = await (_database.select(
        _database.llmProfiles,
      )..where((table) => table.spaceId.equals(space.value))).get();
      final localById = <String, app_db.LlmProfile>{
        for (final row in localRows) row.id: row,
      };
      final activeRow = await _findActiveRow(space);
      final localActiveId = _trimToNull(activeRow?.profileId);
      final importedIds = importedById.keys.toSet();
      final localIds = localById.keys.toSet();

      if (importedIds.isNotEmpty) {
        final crossSpaceRows = await (_database.select(
          _database.llmProfiles,
        )..where((table) => table.id.isIn(importedIds))).get();
        if (crossSpaceRows.any((row) => row.spaceId != space.value)) {
          throw ArgumentError(
            'An imported AI profile id belongs to another space.',
          );
        }
      }

      final now = _now().toUtc();
      switch (mode) {
        case TransferConflictMode.replaceCategory:
          _validateTransferProfileSet(
            imported.map((profile) => profile.validated.displayName),
          );
          await _writeActive(space, null);
          await (_database.delete(
            _database.llmProfiles,
          )..where((table) => table.spaceId.equals(space.value))).go();
          for (final profile in imported) {
            await _database
                .into(_database.llmProfiles)
                .insert(
                  _companionForCreate(
                    id: profile.id,
                    space: space,
                    input: profile.validated,
                    now: now,
                  ),
                );
          }
        case TransferConflictMode.mergeKeepLocal:
          final toInsert = imported
              .where((profile) => !localById.containsKey(profile.id))
              .toList(growable: false);
          _validateTransferProfileSet([
            ...localRows.map((row) => row.displayName),
            ...toInsert.map((profile) => profile.validated.displayName),
          ]);
          for (final profile in toInsert) {
            await _database
                .into(_database.llmProfiles)
                .insert(
                  _companionForCreate(
                    id: profile.id,
                    space: space,
                    input: profile.validated,
                    now: now,
                  ),
                );
          }
        case TransferConflictMode.mergeUseImport:
          _validateTransferProfileSet([
            ...localRows
                .where((row) => !importedById.containsKey(row.id))
                .map((row) => row.displayName),
            ...imported.map((profile) => profile.validated.displayName),
          ]);
          for (final profile in imported) {
            final existing = localById[profile.id];
            if (existing == null) {
              await _database
                  .into(_database.llmProfiles)
                  .insert(
                    _companionForCreate(
                      id: profile.id,
                      space: space,
                      input: profile.validated,
                      now: now,
                    ),
                  );
            } else {
              await (_database.update(_database.llmProfiles)..where(
                    (table) =>
                        table.id.equals(profile.id) &
                        table.spaceId.equals(space.value),
                  ))
                  .write(_companionForUpdate(profile.validated, now));
            }
          }
      }

      final finalIds = switch (mode) {
        TransferConflictMode.replaceCategory => importedIds,
        TransferConflictMode.mergeKeepLocal => {...localIds, ...importedIds},
        TransferConflictMode.mergeUseImport => {...localIds, ...importedIds},
      };
      final importedActiveId = _trimToNull(settings.activeProfileId);
      String? resolvedActiveId;
      if (importedActiveId != null &&
          importedById.containsKey(importedActiveId) &&
          !(mode == TransferConflictMode.mergeKeepLocal &&
              localById.containsKey(importedActiveId))) {
        resolvedActiveId = importedActiveId;
      } else if (mode != TransferConflictMode.replaceCategory) {
        resolvedActiveId = localActiveId;
      }
      if (resolvedActiveId != null && !finalIds.contains(resolvedActiveId)) {
        resolvedActiveId = null;
      }
      await _writeActive(space, resolvedActiveId);
    });
  }

  Map<String, Object?> _profileToTransferRecord(app_db.LlmProfile row) {
    return Map<String, Object?>.unmodifiable(<String, Object?>{
      'id': row.id,
      'displayName': row.displayName,
      'protocol': row.protocol,
      'baseUrl': row.baseUrl,
      'endpointPath': row.endpointPath,
      'modelId': row.modelId,
      'authHeaderName': row.authHeaderName,
      'authValueTemplate': row.authValueTemplate,
      'anthropicVersion': row.anthropicVersion,
      'maxOutputTokens': row.maxOutputTokens,
      'extraHeaders': _decodeStringMap(row.extraHeadersJson, 'extraHeaders'),
      'extraQuery': _decodeStringMap(row.extraQueryJson, 'extraQuery'),
    });
  }

  List<_TransferLlmProfile> _parseTransferProfiles(
    List<Map<String, Object?>> records,
  ) {
    if (records.length > maxProfilesPerSpace) {
      throw ArgumentError(
        'At most $maxProfilesPerSpace AI profiles may be imported.',
      );
    }
    final parsed = <_TransferLlmProfile>[];
    final ids = <String>{};
    for (var index = 0; index < records.length; index++) {
      final record = records[index];
      for (final key in record.keys) {
        if (!_transferProfileFields.contains(key)) {
          throw FormatException(
            'AI profile $index contains an unsupported field.',
          );
        }
      }
      final id = _requiredTransferString(record, 'id', index).trim();
      if (id.isEmpty || !ids.add(id)) {
        throw FormatException(
          'AI profile $index has an empty or duplicate id.',
        );
      }
      final protocolValue = _requiredTransferString(record, 'protocol', index);
      final LlmProtocol protocol;
      try {
        protocol = LlmProtocol.fromWire(protocolValue);
      } on ArgumentError {
        throw FormatException('AI profile $index has an invalid protocol.');
      }
      final rawMaxOutputTokens = record['maxOutputTokens'];
      final maxOutputTokens = rawMaxOutputTokens == null
          ? defaultMaxOutputTokens
          : rawMaxOutputTokens is int
          ? rawMaxOutputTokens
          : throw FormatException(
              'AI profile $index has an invalid maxOutputTokens.',
            );
      final input = LlmProfileInput(
        displayName: _requiredTransferString(record, 'displayName', index),
        protocol: protocol,
        baseUrl: _requiredTransferString(record, 'baseUrl', index),
        endpointPath: _requiredTransferString(record, 'endpointPath', index),
        modelId: _requiredTransferString(record, 'modelId', index),
        authHeaderName: _optionalTransferString(
          record,
          'authHeaderName',
          index,
        ),
        authValueTemplate: _optionalTransferString(
          record,
          'authValueTemplate',
          index,
        ),
        anthropicVersion: _optionalTransferString(
          record,
          'anthropicVersion',
          index,
        ),
        maxOutputTokens: maxOutputTokens,
        extraHeaders: _transferStringMap(
          record['extraHeaders'],
          'extraHeaders',
          index,
        ),
        extraQuery: _transferStringMap(
          record['extraQuery'],
          'extraQuery',
          index,
        ),
      );
      parsed.add(_TransferLlmProfile(id: id, validated: _validate(input)));
    }
    _validateTransferProfileSet(
      parsed.map((profile) => profile.validated.displayName),
    );
    return parsed;
  }

  void _validateTransferProfileSet(Iterable<String> displayNames) {
    final names = displayNames.toList(growable: false);
    if (names.length > maxProfilesPerSpace) {
      throw ArgumentError(
        'At most $maxProfilesPerSpace AI profiles may exist in one space.',
      );
    }
    final seen = <String>{};
    for (final name in names) {
      if (!seen.add(_displayNameKey(name))) {
        throw ArgumentError(
          'Imported AI profiles contain duplicate display names.',
        );
      }
    }
  }

  String _requiredTransferString(
    Map<String, Object?> record,
    String field,
    int index,
  ) {
    final value = record[field];
    if (value is! String || value.trim().isEmpty) {
      throw FormatException('AI profile $index has an invalid $field.');
    }
    return value;
  }

  String? _optionalTransferString(
    Map<String, Object?> record,
    String field,
    int index,
  ) {
    final value = record[field];
    if (value == null) return null;
    if (value is! String) {
      throw FormatException('AI profile $index has an invalid $field.');
    }
    return value;
  }

  Map<String, String> _transferStringMap(
    Object? value,
    String field,
    int index,
  ) {
    if (value == null) return const <String, String>{};
    if (value is! Map) {
      throw FormatException('AI profile $index has an invalid $field.');
    }
    final result = <String, String>{};
    for (final entry in value.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw FormatException('AI profile $index has an invalid $field.');
      }
      result[entry.key as String] = entry.value as String;
    }
    return result;
  }

  Future<app_db.LlmProfile?> _findProfileRow(SpaceId space, String id) {
    return (_database.select(_database.llmProfiles)..where(
          (table) => table.spaceId.equals(space.value) & table.id.equals(id),
        ))
        .getSingleOrNull();
  }

  Future<app_db.LlmActiveProfile?> _findActiveRow(SpaceId space) {
    return (_database.select(
      _database.llmActiveProfiles,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
  }

  Future<void> _writeActive(SpaceId space, String? profileId) async {
    await _database
        .into(_database.llmActiveProfiles)
        .insertOnConflictUpdate(
          app_db.LlmActiveProfilesCompanion.insert(
            spaceId: space.value,
            profileId: drift.Value(profileId),
          ),
        );
  }

  void _ensureUniqueName(
    Iterable<app_db.LlmProfile> rows,
    String displayNameKey,
  ) {
    if (rows.any((row) => _displayNameKey(row.displayName) == displayNameKey)) {
      throw ArgumentError.value(
        displayNameKey,
        'displayName',
        'already exists in this space',
      );
    }
  }

  String _availableBuiltInMimoName(List<app_db.LlmProfile> rows) {
    final taken = <String>{
      for (final row in rows) _displayNameKey(row.displayName),
    };
    const base = 'MiMo';
    if (!taken.contains(_displayNameKey(base))) {
      return base;
    }
    for (var suffix = 2; suffix <= rows.length + 2; suffix++) {
      final candidate = '$base $suffix';
      if (!taken.contains(_displayNameKey(candidate))) {
        return candidate;
      }
    }
    throw StateError('no free built-in MiMo display name');
  }

  String _credentialTargetIdentity(LlmProfileInput input) {
    final endpoint = CloudEndpoint(
      baseUrl: input.baseUrl,
      path: input.endpointPath,
    );
    final auth = input.authHeaderName == null || input.authValueTemplate == null
        ? const CloudAuthConfig.none()
        : CloudAuthConfig.header(
            headerName: input.authHeaderName!,
            valueTemplate: input.authValueTemplate!,
          );
    return '${endpoint.normalizedKey}|${auth.normalizedKey}';
  }

  _ValidatedLlmProfileInput _validate(LlmProfileInput input) {
    final displayName = input.displayName.trim().replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    if (displayName.isEmpty || displayName.length > 40) {
      throw ArgumentError.value(
        input.displayName,
        'displayName',
        'must contain 1-40 characters after trimming',
      );
    }

    if (!input.isReady) {
      return _ValidatedLlmProfileInput(
        displayName: displayName,
        displayNameKey: displayName.toLowerCase(),
        protocol: input.protocol,
        baseUrl: input.baseUrl.trim(),
        endpointPath: input.endpointPath.trim(),
        modelId: input.modelId.trim(),
        authHeaderName: _trimToNull(input.authHeaderName),
        authValueTemplate: _trimToNull(input.authValueTemplate),
        anthropicVersion: input.anthropicVersion,
        maxOutputTokens: input.maxOutputTokens,
        extraHeaders: Map<String, String>.unmodifiable(input.extraHeaders),
        extraQuery: Map<String, String>.unmodifiable(input.extraQuery),
        isArchived: input.isArchived,
        isReady: false,
      );
    }

    final baseUrl = input.baseUrl.trim();
    final baseUri = Uri.tryParse(baseUrl);
    if (baseUri == null ||
        !baseUri.hasAuthority ||
        baseUri.host.isEmpty ||
        (baseUri.scheme != 'http' && baseUri.scheme != 'https') ||
        baseUri.hasQuery ||
        baseUri.hasFragment) {
      throw ArgumentError.value(
        input.baseUrl,
        'baseUrl',
        'must be an absolute http/https URL without query or fragment',
      );
    }

    final endpointPath = input.endpointPath.trim();
    final endpointUri = Uri.tryParse(endpointPath);
    if (endpointPath.isEmpty ||
        endpointPath.startsWith('/') ||
        endpointPath.contains('?') ||
        endpointPath.contains('#') ||
        endpointUri == null ||
        endpointUri.hasScheme ||
        endpointUri.hasAuthority) {
      throw ArgumentError.value(
        input.endpointPath,
        'endpointPath',
        'must be a relative path without leading slash, query or fragment',
      );
    }

    final modelId = input.modelId.trim();
    if (modelId.isEmpty) {
      throw ArgumentError.value(input.modelId, 'modelId', 'must not be empty');
    }

    if (input.maxOutputTokens < 1 || input.maxOutputTokens > _maxOutputTokens) {
      throw ArgumentError.value(
        input.maxOutputTokens,
        'maxOutputTokens',
        'must be between 1 and $_maxOutputTokens',
      );
    }

    if (input.extraHeaders.length > maxExtraParameters) {
      throw ArgumentError.value(
        input.extraHeaders,
        'extraHeaders',
        'at most $maxExtraParameters headers are allowed',
      );
    }
    if (input.extraQuery.length > maxExtraParameters) {
      throw ArgumentError.value(
        input.extraQuery,
        'extraQuery',
        'at most $maxExtraParameters query parameters are allowed',
      );
    }

    final authHeaderName = _trimToNull(input.authHeaderName);
    final authValueTemplate = _trimToNull(input.authValueTemplate);
    if ((authHeaderName == null) != (authValueTemplate == null)) {
      throw ArgumentError(
        'authHeaderName and authValueTemplate must be configured together',
      );
    }
    if (authHeaderName != null && !llmTemplateUsesApiKey(authValueTemplate)) {
      throw ArgumentError.value(
        authValueTemplate,
        'authValueTemplate',
        'must contain $llmApiKeyPlaceholder',
      );
    }
    final authHeaderKey = authHeaderName?.toLowerCase();
    final extraHeaders = <String, String>{};
    final extraHeaderKeys = <String>{};
    for (final entry in input.extraHeaders.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        throw ArgumentError.value(
          entry.key,
          'extraHeaders',
          'blank header name',
        );
      }
      final keyLower = key.toLowerCase();
      if (_commonAuthHeaderNames.contains(keyLower) ||
          keyLower == authHeaderKey) {
        throw ArgumentError.value(
          entry.key,
          'extraHeaders',
          'auth headers must be configured through authHeaderName',
        );
      }
      if (!extraHeaderKeys.add(keyLower)) {
        throw ArgumentError.value(
          entry.key,
          'extraHeaders',
          'duplicate header name after trimming',
        );
      }
      if (!llmTemplateUsesApiKey(entry.value) &&
          (llmNameLooksCredentialBearing(key) ||
              llmValueLooksCredential(entry.value))) {
        throw ArgumentError.value(
          entry.value,
          'extraHeaders',
          'credential-like values must use $llmApiKeyPlaceholder',
        );
      }
      extraHeaders[key] = entry.value;
    }

    final extraQuery = <String, String>{};
    for (final entry in input.extraQuery.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        throw ArgumentError.value(entry.key, 'extraQuery', 'blank query name');
      }
      if (key.contains('{{apiKey}}') || entry.value.contains('{{apiKey}}')) {
        throw ArgumentError.value(
          entry.key,
          'extraQuery',
          'query parameters must not contain the api key placeholder',
        );
      }
      if (llmNameLooksCredentialBearing(key) ||
          llmValueLooksCredential(entry.value)) {
        throw ArgumentError.value(
          entry.key,
          'extraQuery',
          'query parameters must not contain literal credentials',
        );
      }
      if (extraQuery.containsKey(key)) {
        throw ArgumentError.value(
          entry.key,
          'extraQuery',
          'duplicate query name after trimming',
        );
      }
      extraQuery[key] = entry.value;
    }

    return _ValidatedLlmProfileInput(
      displayName: displayName,
      displayNameKey: displayName.toLowerCase(),
      protocol: input.protocol,
      baseUrl: baseUrl,
      endpointPath: endpointPath,
      modelId: modelId,
      authHeaderName: authHeaderName,
      authValueTemplate: authValueTemplate,
      anthropicVersion: _trimToNull(input.anthropicVersion),
      maxOutputTokens: input.maxOutputTokens,
      extraHeaders: extraHeaders,
      extraQuery: extraQuery,
      isArchived: input.isArchived,
      isReady: input.isReady,
    );
  }

  app_db.LlmProfilesCompanion _companionForCreate({
    required String id,
    required SpaceId space,
    required _ValidatedLlmProfileInput input,
    required DateTime now,
  }) {
    return app_db.LlmProfilesCompanion.insert(
      id: id,
      spaceId: space.value,
      displayName: input.displayName,
      protocol: input.protocol.wire,
      baseUrl: input.baseUrl,
      endpointPath: input.endpointPath,
      modelId: input.modelId,
      authHeaderName: drift.Value(input.authHeaderName),
      authValueTemplate: drift.Value(input.authValueTemplate),
      anthropicVersion: drift.Value(input.anthropicVersion),
      maxOutputTokens: drift.Value(input.maxOutputTokens),
      extraHeadersJson: drift.Value(jsonEncode(input.extraHeaders)),
      extraQueryJson: drift.Value(jsonEncode(input.extraQuery)),
      isArchived: drift.Value(input.isArchived),
      isReady: drift.Value(input.isReady),
      createdAt: now,
      updatedAt: now,
    );
  }

  app_db.LlmProfilesCompanion _companionForUpdate(
    _ValidatedLlmProfileInput input,
    DateTime now,
  ) {
    return app_db.LlmProfilesCompanion(
      displayName: drift.Value(input.displayName),
      protocol: drift.Value(input.protocol.wire),
      baseUrl: drift.Value(input.baseUrl),
      endpointPath: drift.Value(input.endpointPath),
      modelId: drift.Value(input.modelId),
      authHeaderName: drift.Value(input.authHeaderName),
      authValueTemplate: drift.Value(input.authValueTemplate),
      anthropicVersion: drift.Value(input.anthropicVersion),
      maxOutputTokens: drift.Value(input.maxOutputTokens),
      extraHeadersJson: drift.Value(jsonEncode(input.extraHeaders)),
      extraQueryJson: drift.Value(jsonEncode(input.extraQuery)),
      isArchived: drift.Value(input.isArchived),
      isReady: drift.Value(input.isReady),
      updatedAt: drift.Value(now),
    );
  }

  LlmProfile _profileFromRow(app_db.LlmProfile row) {
    return LlmProfile(
      id: row.id,
      spaceId: SpaceId.parse(row.spaceId),
      displayName: row.displayName,
      protocol: LlmProtocol.fromWire(row.protocol),
      baseUrl: row.baseUrl,
      endpointPath: row.endpointPath,
      modelId: row.modelId,
      authHeaderName: row.authHeaderName,
      authValueTemplate: row.authValueTemplate,
      anthropicVersion: row.anthropicVersion,
      maxOutputTokens: row.maxOutputTokens,
      extraHeaders: _decodeStringMap(row.extraHeadersJson, 'extraHeaders'),
      extraQuery: _decodeStringMap(row.extraQueryJson, 'extraQuery'),
      isArchived: row.isArchived,
      isReady: row.isReady,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  LlmProfile _profileFromInput({
    required String id,
    required SpaceId space,
    required _ValidatedLlmProfileInput input,
    required DateTime createdAt,
    required DateTime updatedAt,
  }) {
    return LlmProfile(
      id: id,
      spaceId: space,
      displayName: input.displayName,
      protocol: input.protocol,
      baseUrl: input.baseUrl,
      endpointPath: input.endpointPath,
      modelId: input.modelId,
      authHeaderName: input.authHeaderName,
      authValueTemplate: input.authValueTemplate,
      anthropicVersion: input.anthropicVersion,
      maxOutputTokens: input.maxOutputTokens,
      extraHeaders: Map.unmodifiable(input.extraHeaders),
      extraQuery: Map.unmodifiable(input.extraQuery),
      isArchived: input.isArchived,
      isReady: input.isReady,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  Map<String, String> _decodeStringMap(String source, String field) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw FormatException('$field must be a JSON object');
    }
    final result = <String, String>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw FormatException('$field must contain only string entries');
      }
      result[entry.key as String] = entry.value as String;
    }
    return Map.unmodifiable(result);
  }

  String _displayNameKey(String displayName) =>
      displayName.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  String? _trimToNull(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}

class _TransferLlmProfile {
  const _TransferLlmProfile({required this.id, required this.validated});

  final String id;
  final _ValidatedLlmProfileInput validated;
}

const Set<String> _transferProfileFields = <String>{
  'id',
  'displayName',
  'protocol',
  'baseUrl',
  'endpointPath',
  'modelId',
  'authHeaderName',
  'authValueTemplate',
  'anthropicVersion',
  'maxOutputTokens',
  'extraHeaders',
  'extraQuery',
};

class _ValidatedLlmProfileInput {
  const _ValidatedLlmProfileInput({
    required this.displayName,
    required this.displayNameKey,
    required this.protocol,
    required this.baseUrl,
    required this.endpointPath,
    required this.modelId,
    required this.authHeaderName,
    required this.authValueTemplate,
    required this.anthropicVersion,
    required this.maxOutputTokens,
    required this.extraHeaders,
    required this.extraQuery,
    required this.isArchived,
    required this.isReady,
  });

  final String displayName;
  final String displayNameKey;
  final LlmProtocol protocol;
  final String baseUrl;
  final String endpointPath;
  final String modelId;
  final String? authHeaderName;
  final String? authValueTemplate;
  final String? anthropicVersion;
  final int maxOutputTokens;
  final Map<String, String> extraHeaders;
  final Map<String, String> extraQuery;
  final bool isArchived;
  final bool isReady;
}
