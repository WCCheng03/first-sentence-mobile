import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';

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
