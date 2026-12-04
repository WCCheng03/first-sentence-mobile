import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:sqlite3/sqlite3.dart';

final DateTime _now = DateTime.utc(2026, 11, 5, 9);

final class _FakeSnapshotFileGateway implements SnapshotFileGateway {
  String? sharedName;
  Uint8List? sharedBytes;
  int shareCalls = 0;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
    sharedName = fileName;
    sharedBytes = bytes;
  }
}

Future<void> _seedVoiceProfile(
  AppDatabase db, {
  required String id,
  required String sourceKind,
  String? sampleAssetId,
}) {
  return db
      .into(db.voiceProfiles)
      .insert(
        VoiceProfilesCompanion.insert(
          id: id,
          spaceId: 'guest',
          name: id,
          sourceKind: sourceKind,
          presetVoiceId: sourceKind == 'presetCopy'
              ? const Value('mimo_default')
              : const Value(null),
          designPrompt: sourceKind == 'design'
              ? const Value('清晰自然')
              : const Value(null),
          sampleAssetId: Value(sampleAssetId),
          playbackRate: 1,
          emotion: '',
          accent: '',
          customInstruction: '',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _FakeSnapshotFileGateway gateway;
  late DatabaseSnapshotService service;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    gateway = _FakeSnapshotFileGateway();
    service = DatabaseSnapshotService(
      database: db,
      gateway: gateway,
      clock: () => _now,
    );
  });

  test(
    'exportSnapshot shares a consistent sqlite file of the live data',
    () async {
      await db
          .into(db.learningLanguages)
          .insert(
            LearningLanguagesCompanion.insert(
              code: 'en',
              name: 'English',
              nativeName: const Value('English'),
              createdAt: _now,
              updatedAt: _now,
            ),
          );

      await service.exportSnapshot();

      expect(gateway.shareCalls, 1);
      expect(gateway.sharedName, 'langrage-snapshot-20261105-090000.sqlite');
      final bytes = gateway.sharedBytes!;
      expect(
        bytes.sublist(0, 16),
        Uint8List.fromList('SQLite format 3\x00'.codeUnits),
      );

      // The snapshot file opens as a complete database with the seeded rows.
      final tempDir = await Directory.systemTemp.createTemp('snapshot-test-');
      addTearDown(() async => tempDir.delete(recursive: true));
      final restored = File('${tempDir.path}/snapshot.sqlite')
        ..writeAsBytesSync(bytes);
      final copy = AppDatabase.forTesting(NativeDatabase(restored));
      addTearDown(copy.close);
      final languages = await copy.select(copy.learningLanguages).get();
      expect(languages.single.code, 'en');
    },
  );

  test('exportSnapshot cleans up its temporary file', () async {
    final liveFile = await resolveDatabaseFile();
    await service.exportSnapshot();
    expect(File('${liveFile.path}.snapshot-tmp').existsSync(), isFalse);
  });

  test('exportSnapshot embeds an encrypted key envelope', () async {
    const envelope = '{"mode":"encrypted"}';
    await service.exportSnapshot(encryptedApiKeyEnvelopeJson: envelope);

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isTrue);
    expect(preview.encryptedApiKeyEnvelopeJson, envelope);
  });

  test('snapshots without the metadata table have no envelope', () async {
    await service.exportSnapshot();

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isFalse);
    expect(preview.encryptedApiKeyEnvelopeJson, isNull);
  });

  test('full export excludes clone profiles and voice assets', () async {
    await db
        .into(db.voiceAssets)
        .insert(
          VoiceAssetsCompanion.insert(
            id: 'clone-asset',
            spaceId: 'guest',
            kind: 'cloneSample',
            relativePath: 'voices/clone-asset.mp3',
            mimeType: 'audio/mpeg',
            sha256: 'sha-clone-asset',
            byteSize: 42,
            createdAt: _now,
          ),
        );
    await _seedVoiceProfile(db, id: 'portable-profile', sourceKind: 'design');
    await _seedVoiceProfile(
      db,
      id: 'clone-profile',
      sourceKind: 'clone',
      sampleAssetId: 'clone-asset',
    );

    await service.exportSnapshot();

    final tempDir = await Directory.systemTemp.createTemp('snapshot-clones-');
    addTearDown(() => tempDir.delete(recursive: true));
    final snapshotFile = File('${tempDir.path}/snapshot.sqlite')
      ..writeAsBytesSync(gateway.sharedBytes!);
    final snapshot = sqlite3.open(snapshotFile.path, mode: OpenMode.readOnly);
    addTearDown(snapshot.close);
    expect(
      snapshot
          .select('SELECT id FROM voice_profiles ORDER BY id')
          .map((row) => row['id']),
      ['portable-profile'],
    );
    expect(snapshot.select('SELECT id FROM voice_assets'), isEmpty);
    expect(await service.countCloneVoicesForExport(), 1);
  });

  test('snapshot preview reports excluded clone voice count', () async {
    await _seedVoiceProfile(
      db,
      id: 'clone-profile',
      sourceKind: 'clone',
      sampleAssetId: 'missing-local-asset',
    );
    final liveFile = await resolveDatabaseFile();
    final tempPath = '${liveFile.path}.clone-preview-test';
    await db.customStatement('VACUUM INTO ?', [tempPath]);
    final bytes = await File(tempPath).readAsBytes();
    addTearDown(() => File(tempPath).delete());

    final preview = await service.inspectSnapshot(
      bytes,
      currentSchemaVersion: 23,
    );

    expect(preview.excludedCloneVoiceCount, 1);
  });

  test('withoutTransferApiKeys removes the metadata table', () async {
    const envelope = '{"mode":"encrypted"}';
    await service.exportSnapshot(encryptedApiKeyEnvelopeJson: envelope);

    final sanitized = await service.withoutTransferApiKeys(
      gateway.sharedBytes!,
    );
    final preview = await service.inspectSnapshot(
      sanitized,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isFalse);
  });
}
