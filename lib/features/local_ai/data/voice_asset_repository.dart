import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart' as app_db;
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import 'local_ai_file_store.dart';

class VoiceAssetRepository {
  VoiceAssetRepository(
    this._database,
    this._files, {
    Uuid? uuid,
    DateTime Function()? clock,
  }) : _uuid = uuid ?? Uuid(),
       _clock = clock ?? (() => DateTime.now().toUtc());

  final app_db.AppDatabase _database;
  final LocalAiFileStore _files;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<VoiceAsset> createCloneAsset({
    required SpaceId space,
    required Uint8List bytes,
    required String mimeType,
    required String fileName,
  }) async {
    if (bytes.isEmpty) {
      throw ArgumentError.value(
        bytes,
        'bytes',
        'clone sample must not be empty',
      );
    }
    final extension = _extensionFor(fileName);
    final expectedMimeType = switch (extension) {
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      _ => throw ArgumentError.value(
        fileName,
        'fileName',
        'only mp3 and wav clone samples are supported',
      ),
    };
    if (mimeType != expectedMimeType) {
      throw ArgumentError.value(
        mimeType,
        'mimeType',
        'does not match the clone sample extension',
      );
    }

    final id = _uuid.v4();
    final createdAt = _clock();
    final relativePath = await _files.writeCloneSample(
      space: space,
      assetId: id,
      extension: extension,
      bytes: bytes,
    );

    try {
      await _database
          .into(_database.voiceAssets)
          .insert(
            app_db.VoiceAssetsCompanion.insert(
              id: id,
              spaceId: space.value,
              kind: 'cloneSample',
              relativePath: relativePath,
              mimeType: mimeType,
              sha256: sha256.convert(bytes).toString(),
              byteSize: bytes.length,
              createdAt: createdAt,
            ),
          );
    } catch (_) {
      try {
        await _files.deleteRelative(relativePath);
      } catch (_) {
        // Metadata could not be created, so cleanup is best-effort.
      }
      rethrow;
    }

    return VoiceAsset(
      id: id,
      spaceId: space,
      relativePath: relativePath,
      mimeType: mimeType,
      sha256: sha256.convert(bytes).toString(),
      byteSize: bytes.length,
      createdAt: createdAt,
    );
  }

  Future<Uint8List?> readCloneSample(SpaceId space, String assetId) async {
    final asset = await _findCloneAsset(space, assetId);
    if (asset == null) {
      return null;
    }
    return _files.readRelative(asset.relativePath);
  }

  Future<void> deleteIfUnreferenced(SpaceId space, String assetId) async {
    String? relativePath;
    await _database.transaction(() async {
      final asset = await _findCloneAsset(space, assetId);
      if (asset == null) {
        return;
      }
      // Legacy voice profiles can share the migrated role's sample asset;
      // removing the row would break old voice library playback.
      final hasProfileReference = await _hasVoiceProfileReference(
        space,
        assetId,
      );
      final hasSessionReference = await _hasSessionReference(space, assetId);
      final hasRoleReference = await _hasConversationRoleReference(
        space,
        assetId,
      );
      if (hasProfileReference || hasSessionReference || hasRoleReference) {
        return;
      }

      relativePath = asset.relativePath;
      await (_database.delete(_database.voiceAssets)..where(
            (table) =>
                table.id.equals(assetId) & table.spaceId.equals(space.value),
          ))
          .go();
    });

    final path = relativePath;
    if (path == null) {
      return;
    }
    try {
      await _files.deleteRelative(path);
    } catch (_) {
      // The metadata is already removed; a later startup cleanup can retry it.
    }
  }

  Future<app_db.VoiceAsset?> _findCloneAsset(SpaceId space, String assetId) {
    return (_database.select(_database.voiceAssets)..where(
          (table) =>
              table.id.equals(assetId) &
              table.spaceId.equals(space.value) &
              table.kind.equals('cloneSample'),
        ))
        .getSingleOrNull();
  }

  Future<bool> _hasVoiceProfileReference(SpaceId space, String assetId) async {
    final count = _database.voiceProfiles.id.count();
    final row =
        await (_database.selectOnly(_database.voiceProfiles)
              ..addColumns([count])
              ..where(
                _database.voiceProfiles.spaceId.equals(space.value) &
                    _database.voiceProfiles.sampleAssetId.equals(assetId),
              ))
            .getSingle();
    return (row.read(count) ?? 0) > 0;
  }

  Future<bool> _hasSessionReference(SpaceId space, String assetId) async {
    final count = _database.chatSessions.id.count();
    final row =
        await (_database.selectOnly(_database.chatSessions)
              ..addColumns([count])
              ..where(
                _database.chatSessions.spaceId.equals(space.value) &
                    _database.chatSessions.snapshotVoiceAssetId.equals(assetId),
              ))
            .getSingle();
    return (row.read(count) ?? 0) > 0;
  }

  Future<bool> _hasConversationRoleReference(
    SpaceId space,
    String assetId,
  ) async {
    final count = _database.conversationRoles.id.count();
    final row =
        await (_database.selectOnly(_database.conversationRoles)
              ..addColumns([count])
              ..where(
                _database.conversationRoles.spaceId.equals(space.value) &
                    _database.conversationRoles.sampleAssetId.equals(assetId),
              ))
            .getSingle();
    return (row.read(count) ?? 0) > 0;
  }

  String _extensionFor(String fileName) {
    final extension = p.extension(fileName).toLowerCase();
    if (extension == '.mp3' || extension == '.wav') {
      return extension.substring(1);
    }
    throw ArgumentError.value(
      fileName,
      'fileName',
      'only mp3 and wav clone samples are supported',
    );
  }
}
