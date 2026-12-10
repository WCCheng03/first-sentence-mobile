import 'package:drift/drift.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/db/app_database.dart';
import '../domain/space_id.dart';
import '../domain/tts_usage_defaults.dart';

class TtsUsageDefaultsRepository {
  TtsUsageDefaultsRepository(this._database, {DateTime Function()? clock})
    : _clock = clock ?? (() => DateTime.now().toUtc());

  final AppDatabase _database;
  final DateTime Function() _clock;

  Future<TtsUsageDefaults> read(SpaceId space) {
    return _database.transaction(() async {
      final row = await _findRow(space);
      if (row == null) {
        final legacy = await _legacyAdapter(space);
        if (legacy == null) {
          return const TtsUsageDefaults();
        }
        await _database
            .into(_database.ttsSettings)
            .insert(
              TtsSettingsCompanion.insert(
                spaceId: space.value,
                chatAdapterType: Value(legacy.wire),
                pronunciationAdapterType: Value(legacy.wire),
                ttsDefaultsInitialized: const Value(true),
                updatedAt: _clock(),
              ),
            );
        return TtsUsageDefaults(chat: legacy, pronunciation: legacy);
      }

      if (!row.ttsDefaultsInitialized) {
        final legacy = await _legacyAdapter(space);
        final chat = _parseAdapter(row.chatAdapterType) ?? legacy;
        final pronunciation =
            _parseAdapter(row.pronunciationAdapterType) ?? legacy;
        await (_database.update(
          _database.ttsSettings,
        )..where((table) => table.spaceId.equals(space.value))).write(
          TtsSettingsCompanion(
            chatAdapterType: Value(chat?.wire),
            pronunciationAdapterType: Value(pronunciation?.wire),
            ttsDefaultsInitialized: const Value(true),
            updatedAt: Value(_clock()),
          ),
        );
        return TtsUsageDefaults(chat: chat, pronunciation: pronunciation);
      }
      return _fromRow(row);
    });
  }

  Future<void> write(
    SpaceId space,
    CloudTtsUsage usage,
    CloudAdapterType? adapter,
  ) {
    if (adapter != null &&
        adapter != CloudAdapterType.mimoTts &&
        adapter != CloudAdapterType.fishTts) {
      throw ArgumentError.value(adapter.wire, 'adapter', 'not a TTS adapter');
    }
    return _database.transaction(() async {
      final row = await _findRow(space);
      final companion = switch (usage) {
        CloudTtsUsage.chat => TtsSettingsCompanion(
          chatAdapterType: Value(adapter?.wire),
        ),
        CloudTtsUsage.pronunciation => TtsSettingsCompanion(
          pronunciationAdapterType: Value(adapter?.wire),
        ),
      };
      if (row == null) {
        await _database
            .into(_database.ttsSettings)
            .insert(
              companion.copyWith(
                spaceId: Value(space.value),
                ttsDefaultsInitialized: const Value(true),
                updatedAt: Value(_clock()),
              ),
            );
        return;
      }
      await (_database.update(
        _database.ttsSettings,
      )..where((table) => table.spaceId.equals(space.value))).write(
        companion.copyWith(
          ttsDefaultsInitialized: const Value(true),
          updatedAt: Value(_clock()),
        ),
      );
    });
  }

  Future<TtsSetting?> _findRow(SpaceId space) {
    return (_database.select(
      _database.ttsSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
  }

  Future<CloudAdapterType?> _legacyAdapter(SpaceId space) async {
    final row = await _database
        .customSelect(
          '''
            SELECT providers.adapter_type
            FROM cloud_active_providers AS active
            JOIN voice_provider_profiles AS providers
              ON providers.space_id = active.space_id
             AND providers.modality = active.modality
             AND providers.id = active.provider_id
            WHERE active.space_id = ?
              AND active.modality = 'tts'
            LIMIT 1
          ''',
          variables: [Variable.withString(space.value)],
        )
        .getSingleOrNull();
    return _parseAdapter(row?.read<String?>('adapter_type'));
  }

  CloudAdapterType? _parseAdapter(String? value) {
    try {
      final adapter = CloudAdapterType.fromWire(value?.trim());
      return adapter == CloudAdapterType.mimoTts ||
              adapter == CloudAdapterType.fishTts
          ? adapter
          : null;
    } on ArgumentError {
      return null;
    }
  }

  TtsUsageDefaults _fromRow(TtsSetting row) {
    return TtsUsageDefaults(
      chat: _parseAdapter(row.chatAdapterType),
      pronunciation: _parseAdapter(row.pronunciationAdapterType),
    );
  }
}
