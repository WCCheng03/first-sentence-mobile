import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_providers.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';

final class _FakeSnapshotGateway implements SnapshotFileGateway {
  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _FakeSnapshotService extends DatabaseSnapshotService {
  _FakeSnapshotService({required super.database, required super.gateway});

  SnapshotPreview? preview;
  Object? previewError;
  final List<String> callOrder = <String>[];
  int exportCalls = 0;
  String? exportedEnvelopeJson;
  Set<SnapshotSection>? exportedSections;
  int cloneVoiceCount = 0;
  int partialRestoreCalls = 0;
  int configurationRestoreCalls = 0;
  Set<SnapshotSection> restoredSections = const <SnapshotSection>{};

  @override
  Future<int> countCloneVoicesForExport() async => cloneVoiceCount;

  @override
  Future<void> exportSnapshot({String? encryptedApiKeyEnvelopeJson}) async {
    exportCalls++;
    exportedEnvelopeJson = encryptedApiKeyEnvelopeJson;
  }

  @override
  Future<void> exportPartialSnapshot(
    Set<SnapshotSection> sections, {
    String? encryptedApiKeyEnvelopeJson,
  }) async {
    exportCalls++;
    exportedEnvelopeJson = encryptedApiKeyEnvelopeJson;
    exportedSections = Set<SnapshotSection>.unmodifiable(sections);
  }

  @override
  Future<SnapshotPreview> inspectSnapshot(
    Uint8List bytes, {
    required int currentSchemaVersion,
  }) async {
    final error = previewError;
    if (error != null) throw error;
    return preview!;
  }

  @override
  Future<AiConfigRestoreResult?> importPartialSnapshot(
    Uint8List bytes,
    Set<SnapshotSection> sections,
  ) async {
    partialRestoreCalls++;
    restoredSections = Set<SnapshotSection>.unmodifiable(sections);
    return null;
  }

  @override
  Future<AiConfigRestoreResult?> importConfigurationSnapshot(
    Uint8List bytes,
  ) async {
    configurationRestoreCalls++;
    callOrder.add('merge-config');
    return null;
  }

  @override
  Future<Uint8List> prepareFullSnapshotForImport(Uint8List bytes) async {
    callOrder.add('prepare');
    return bytes;
  }

  @override
  Future<Uint8List> withoutTransferApiKeys(Uint8List bytes) async {
    callOrder.add('strip');
    return bytes;
  }

  @override
  Future<void> replaceDatabaseFile(Uint8List bytes) async {
    callOrder.add('replace');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late AppDatabase db;
  late _FakeSnapshotService service;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    service =
        _FakeSnapshotService(database: db, gateway: _FakeSnapshotGateway())
          ..preview = const SnapshotPreview(
            schemaVersion: 7,
            availableSections: {SnapshotSection.languageCatalog},
            sourceLackedFishVoicesTable: true,
          );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        databaseSnapshotServiceProvider.overrideWithValue(service),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    return db.close();
  });

  PickedDeviceFile pickedFile() =>
      PickedDeviceFile(fileName: 'backup.sqlite', bytes: Uint8List(32));

  test('previewSnapshot stages the file and metadata', () async {
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );
    final file = pickedFile();

    expect(await controller.previewSnapshot(file), isTrue);

    final state = container.read(databaseSnapshotControllerProvider);
    expect(state.pendingFile, same(file));
    expect(state.preview?.fileName, 'backup.sqlite');
    expect(state.preview?.byteLength, 32);
    expect(state.preview?.schemaVersion, 7);
    expect(state.preview?.availableSections, {SnapshotSection.languageCatalog});
    expect(state.preview?.sourceLackedFishVoicesTable, isTrue);
  });

  test('exportSnapshot forwards the encrypted key envelope', () async {
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );

    expect(
      await controller.exportSnapshot(
        encryptedApiKeyEnvelopeJson: '{"mode":"encrypted"}',
      ),
      isTrue,
    );

    expect(service.exportCalls, 1);
    expect(service.exportedEnvelopeJson, '{"mode":"encrypted"}');
    expect(service.exportedSections, isNull);
  });

  test('partial exportSnapshot forwards sections and envelope', () async {
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );

    expect(
      await controller.exportSnapshot(
        sections: {SnapshotSection.aiServices},
        encryptedApiKeyEnvelopeJson: '{"mode":"encrypted"}',
      ),
      isTrue,
    );

    expect(service.exportCalls, 1);
    expect(service.exportedSections, {SnapshotSection.aiServices});
    expect(service.exportedEnvelopeJson, '{"mode":"encrypted"}');
  });

  test('exportSnapshot reports envelope preparation failures safely', () async {
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );

    final result = await controller.exportSnapshot(
      prepareEncryptedApiKeys: () async => throw StateError('secret password'),
    );

    expect(result, isFalse);
    expect(service.exportCalls, 0);
    expect(
      container.read(databaseSnapshotControllerProvider).errorMessage,
      '快照导出失败，请重试。',
    );
    expect(
      container.read(databaseSnapshotControllerProvider).errorMessage,
      isNot(contains('secret password')),
    );
  });

  test('preview errors are localized and do not leak raw messages', () async {
    service.previewError = StateError('secret filesystem path');
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );

    expect(await controller.previewSnapshot(pickedFile()), isFalse);

    final state = container.read(databaseSnapshotControllerProvider);
    expect(state.errorMessage, '快照预检失败，请重试。');
    expect(state.errorMessage, isNot(contains('secret')));
    expect(state.pendingFile, isNull);
    expect(state.preview, isNull);
  });

  test('partial restore requires a preview and clears staged data', () async {
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );

    expect(
      await controller.restorePreviewedPartialSnapshot({
        SnapshotSection.languageCatalog,
      }),
      isFalse,
    );
    expect(service.partialRestoreCalls, 0);
    expect(
      container.read(databaseSnapshotControllerProvider).errorMessage,
      '请先选择并预览快照文件。',
    );

    await controller.previewSnapshot(pickedFile());
    expect(
      await controller.restorePreviewedPartialSnapshot({
        SnapshotSection.languageCatalog,
      }),
      isTrue,
    );

    expect(service.partialRestoreCalls, 1);
    expect(service.restoredSections, {SnapshotSection.languageCatalog});
    final state = container.read(databaseSnapshotControllerProvider);
    expect(state.pendingFile, isNull);
    expect(state.preview, isNull);
    expect(state.successMessage, '部分快照已恢复。');
  });

  test('full restore atomically merges configuration sections', () async {
    service.preview = const SnapshotPreview(
      schemaVersion: 7,
      availableSections: {
        SnapshotSection.learningMaterials,
        SnapshotSection.languageCatalog,
        SnapshotSection.aiServices,
        SnapshotSection.conversationRoles,
        SnapshotSection.voicePreferences,
      },
    );
    final controller = container.read(
      databaseSnapshotControllerProvider.notifier,
    );
    await controller.previewSnapshot(pickedFile());

    expect(await controller.restorePreviewedFullSnapshot(), isTrue);
    expect(service.configurationRestoreCalls, 1);
    expect(service.callOrder, ['merge-config']);
  });
}
