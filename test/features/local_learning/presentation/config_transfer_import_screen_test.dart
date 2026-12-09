import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_providers.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_snapshot_repairer.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/config_transfer_import_screen.dart';

const Set<SnapshotSection> _configurationSections = {
  SnapshotSection.learningMaterials,
  SnapshotSection.languageCatalog,
  SnapshotSection.aiServices,
  SnapshotSection.conversationRoles,
  SnapshotSection.voicePreferences,
};

class _FakeTransferPicker implements TransferFilePicker {
  PickedDeviceFile? pickResult;

  @override
  Future<PickedDeviceFile?> pickTransferFile() async => pickResult;
}

class _NullSnapshotGateway implements SnapshotFileGateway {
  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

class _FakeDeviceFileGateway implements DeviceFileGateway {
  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() async => null;

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _FakeSnapshotController extends DatabaseSnapshotController {
  _FakeSnapshotController(super.ref, {required this.preview});

  final DatabaseSnapshotPreview preview;
  int previewCalls = 0;
  int fullRestoreCalls = 0;
  int partialRestoreCalls = 0;
  Set<SnapshotSection>? restoredSections;
  AiConfigRestoreResult? aiConfigRestoreResult;

  @override
  AiConfigRestoreResult? get lastAiConfigRestoreResult => aiConfigRestoreResult;

  @override
  Future<bool> previewSnapshot(PickedDeviceFile file) async {
    previewCalls++;
    state = DatabaseSnapshotState(pendingFile: file, preview: preview);
    return true;
  }

  @override
  Future<bool> restorePreviewedFullSnapshot() async {
    fullRestoreCalls++;
    state = state.copyWith(successMessage: '数据库快照已恢复。');
    return true;
  }

  @override
  Future<bool> restorePreviewedPartialSnapshot(
    Set<SnapshotSection> sections,
  ) async {
    partialRestoreCalls++;
    restoredSections = Set<SnapshotSection>.unmodifiable(sections);
    state = state.copyWith(successMessage: '部分快照已恢复。');
    return true;
  }
}

class _FakeConfigTransferService implements ConfigTransferService {
  int decryptCalls = 0;
  int restoreCalls = 0;
  String? password;
  Object? decryptError;
  TransferConflictMode? restoreMode;
  TransferApiKeys? restoredKeys;
  AiConfigRestoreResult? restoreConfigResult;
  Set<String> profileIdsToSnapshot = const {'stale-profile'};
  Set<String>? clearedProfileIds;
  List<int>? serviceBuildCounter;

  @override
  Future<String> encryptApiKeysForSnapshot(
    SpaceId space, {
    required String password,
  }) async => '{}';

  @override
  Future<TransferApiKeys> decryptApiKeysFromSnapshot(
    String envelopeJson, {
    required String password,
  }) async {
    decryptCalls++;
    this.password = password;
    if (decryptError != null) throw decryptError!;
    return const TransferApiKeys();
  }

  @override
  Future<void> restoreApiKeysForSnapshot(
    SpaceId space, {
    required TransferApiKeys keys,
    required TransferConflictMode mode,
    AiConfigRestoreResult? configResult,
  }) async {
    restoreCalls++;
    restoreMode = mode;
    restoredKeys = keys;
    restoreConfigResult = configResult;
  }

  @override
  Future<Set<String>> snapshotApiKeyProfileIds(SpaceId space) async =>
      profileIdsToSnapshot;

  @override
  Future<void> clearApiKeysForSnapshot(
    SpaceId space, {
    required Set<String> profileIds,
  }) async {
    clearedProfileIds = Set<String>.unmodifiable(profileIds);
  }
}

class _FakeSnapshotRepairer implements LocalAiSnapshotRepairer {
  Set<SnapshotSection>? repairedSections;
  bool? sourceLackedFishVoicesTable;

  @override
  Future<void> repairAfterImport(
    Set<SnapshotSection> sections, {
    required bool sourceLackedFishVoicesTable,
  }) async {
    repairedSections = Set<SnapshotSection>.unmodifiable(sections);
    this.sourceLackedFishVoicesTable = sourceLackedFishVoicesTable;
  }
}

class _Harness {
  const _Harness({
    required this.container,
    required this.service,
    required this.snapshotController,
    required this.repairer,
  });

  final ProviderContainer container;
  final _FakeConfigTransferService service;
  final _FakeSnapshotController snapshotController;
  final _FakeSnapshotRepairer repairer;
}

PickedDeviceFile _jsonFile() {
  return PickedDeviceFile(
    fileName: 'config.json',
    bytes: Uint8List.fromList('{"format":"langrage.all-config"}'.codeUnits),
  );
}

PickedDeviceFile _sqliteFile() {
  return PickedDeviceFile(
    fileName: 'backup.sqlite',
    bytes: Uint8List.fromList(<int>[
      0x53,
      0x51,
      0x4c,
      0x69,
      0x74,
      0x65,
      0x20,
      0x66,
      0x6f,
      0x72,
      0x6d,
      0x61,
      0x74,
      0x20,
      0x33,
      0x00,
    ]),
  );
}

DatabaseSnapshotPreview _snapshotPreview({
  String? envelope,
  int excludedCloneVoiceCount = 0,
  Set<SnapshotSection>? availableSections,
  bool sourceLackedFishVoicesTable = false,
}) {
  return DatabaseSnapshotPreview(
    fileName: 'backup.sqlite',
    byteLength: 64,
    schemaVersion: 23,
    availableSections: availableSections ?? _configurationSections,
    encryptedApiKeyEnvelopeJson: envelope,
    excludedCloneVoiceCount: excludedCloneVoiceCount,
    sourceLackedFishVoicesTable: sourceLackedFishVoicesTable,
  );
}

Future<_Harness> _pumpScreen(
  WidgetTester tester, {
  required PickedDeviceFile pickedFile,
  required DatabaseSnapshotPreview preview,
  _FakeConfigTransferService? service,
  List<int>? serviceBuildCounter,
  Future<void> Function()? onRefresh,
}) async {
  tester.view.physicalSize = const Size(1000, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final actualService = service ?? _FakeConfigTransferService();
  final repairer = _FakeSnapshotRepairer();
  final picker = _FakeTransferPicker()..pickResult = pickedFile;
  late _FakeSnapshotController snapshotController;
  final container = ProviderContainer(
    overrides: [
      spaceIdProvider.overrideWithValue(SpaceId.guest()),
      transferFilePickerProvider.overrideWithValue(picker),
      deviceFileGatewayProvider.overrideWithValue(_FakeDeviceFileGateway()),
      snapshotFileGatewayProvider.overrideWithValue(_NullSnapshotGateway()),
      configTransferServiceProvider.overrideWith((ref) {
        serviceBuildCounter?[0]++;
        return actualService;
      }),
      databaseSnapshotControllerProvider.overrideWith((ref) {
        snapshotController = _FakeSnapshotController(ref, preview: preview);
        return snapshotController;
      }),
      configTransferPostImportRefreshProvider.overrideWithValue(
        onRefresh ?? () async {},
      ),
      localAiSnapshotRepairerProvider.overrideWithValue(repairer),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(),
        home: const ConfigTransferImportScreen(),
      ),
    ),
  );
  await tester.pump();
  return _Harness(
    container: container,
    service: actualService,
    snapshotController: snapshotController,
    repairer: repairer,
  );
}

Finder _key(String value) => find.byKey(Key(value));

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _pickFile(WidgetTester tester) =>
    _tapVisible(tester, _key('import-pick-file'));

Future<void> _selectPartial(WidgetTester tester) => _tapVisible(
  tester,
  find.descendant(of: _key('import-scope-mode'), matching: find.text('部分类别')),
);

Future<void> _confirm(WidgetTester tester) async {
  await _tapVisible(tester, _key('import-snapshot-submit'));
  await _tapVisible(tester, _key('import-snapshot-confirm'));
}

void main() {
  testWidgets('preview warns that clone voices and audio are not imported', (
    tester,
  ) async {
    await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(excludedCloneVoiceCount: 2),
    );

    await _pickFile(tester);

    expect(find.textContaining('快照中的 2 个克隆音色不会导入'), findsOneWidget);
    expect(find.textContaining('本机克隆音色及音频会保留'), findsOneWidget);
  });

  testWidgets('JSON configuration bytes are rejected', (tester) async {
    final harness = await _pumpScreen(
      tester,
      pickedFile: _jsonFile(),
      preview: _snapshotPreview(),
    );

    await _pickFile(tester);

    expect(find.text('配置迁移仅支持数据库快照文件。'), findsOneWidget);
    expect(harness.snapshotController.previewCalls, 0);
    expect(_key('import-snapshot-submit'), findsNothing);
  });

  testWidgets('SQLite snapshot preview lists its five manifest sections', (
    tester,
  ) async {
    await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(),
    );

    await _pickFile(tester);

    for (final section in _configurationSections) {
      expect(_key('import-snapshot-section-${section.name}'), findsOneWidget);
    }
    expect(_key('import-snapshot-section-chatRecords'), findsNothing);
    expect(_key('import-config-section-learningMaterials'), findsNothing);
  });

  testWidgets('partial restore uses only selected sections', (tester) async {
    final harness = await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(),
    );
    await _pickFile(tester);
    await _selectPartial(tester);
    await _tapVisible(tester, _key('import-snapshot-section-languageCatalog'));

    await _confirm(tester);

    expect(harness.snapshotController.partialRestoreCalls, 1);
    expect(harness.snapshotController.restoredSections, {
      SnapshotSection.learningMaterials,
      SnapshotSection.aiServices,
      SnapshotSection.conversationRoles,
      SnapshotSection.voicePreferences,
    });
    expect(harness.repairer.repairedSections, {
      SnapshotSection.learningMaterials,
      SnapshotSection.aiServices,
      SnapshotSection.conversationRoles,
      SnapshotSection.voicePreferences,
    });
  });

  testWidgets('repair receives the snapshot Fish library provenance', (
    tester,
  ) async {
    final harness = await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(sourceLackedFishVoicesTable: true),
    );
    await _pickFile(tester);

    await _confirm(tester);

    expect(harness.repairer.sourceLackedFishVoicesTable, isTrue);
  });

  testWidgets('partial manifests cannot enter full configuration mode', (
    tester,
  ) async {
    final harness = await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(
        availableSections: {SnapshotSection.conversationRoles},
      ),
    );

    await _pickFile(tester);
    expect(find.text('此快照仅包含部分配置，将按清单恢复。'), findsOneWidget);
    expect(_key('import-scope-mode'), findsNothing);
    await _confirm(tester);

    expect(harness.snapshotController.fullRestoreCalls, 0);
    expect(harness.snapshotController.partialRestoreCalls, 1);
    expect(harness.repairer.repairedSections, {
      SnapshotSection.conversationRoles,
    });
  });

  testWidgets(
    'partial confirmation names practice history when learning materials selected',
    (tester) async {
      await _pumpScreen(
        tester,
        pickedFile: _sqliteFile(),
        preview: _snapshotPreview(),
      );

      await _pickFile(tester);
      await _selectPartial(tester);
      await _tapVisible(tester, _key('import-snapshot-submit'));

      expect(find.textContaining('造句练习记录'), findsOneWidget);
      expect(find.textContaining('会话、题目和尝试'), findsOneWidget);
    },
  );

  testWidgets('full confirmation names practice history and preserved data', (
    tester,
  ) async {
    await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(),
    );

    await _pickFile(tester);
    await _tapVisible(tester, _key('import-snapshot-submit'));

    expect(find.textContaining('造句练习记录'), findsOneWidget);
    expect(find.textContaining('会话、题目和尝试'), findsOneWidget);
    expect(find.textContaining('本机聊天记录和语音音频会保留'), findsOneWidget);
  });

  testWidgets('snapshot password is validated before confirmation', (
    tester,
  ) async {
    final service = _FakeConfigTransferService()
      ..decryptError = ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyPasswordInvalidCode,
        'password=correct horse battery staple',
      );
    final harness = await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(envelope: '{"mode":"encrypted"}'),
      service: service,
    );
    await _pickFile(tester);
    await tester.enterText(
      _key('import-config-api-key-password'),
      'wrong value',
    );
    await tester.pump();

    await _tapVisible(tester, _key('import-snapshot-submit'));

    expect(_key('import-snapshot-confirm'), findsNothing);
    expect(service.restoreCalls, 0);
    expect(harness.snapshotController.fullRestoreCalls, 0);
    expect(find.text('API Key 解密失败，请检查口令或文件是否损坏。'), findsOneWidget);
    expect(find.textContaining('correct horse battery staple'), findsNothing);
  });

  testWidgets('correct password decrypts, restores, then writes keys', (
    tester,
  ) async {
    final builds = <int>[0];
    final service = _FakeConfigTransferService();
    await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(envelope: '{"mode":"encrypted"}'),
      service: service,
      serviceBuildCounter: builds,
    );
    await _pickFile(tester);
    await tester.enterText(
      _key('import-config-api-key-password'),
      'correct horse battery staple',
    );
    await tester.pump();

    await _confirm(tester);

    expect(service.decryptCalls, greaterThan(0));
    expect(service.password, 'correct horse battery staple');
    expect(service.restoreCalls, 1);
    expect(service.restoreMode, TransferConflictMode.replaceCategory);
    expect(builds.single, greaterThanOrEqualTo(2));
  });

  testWidgets('snapshot without envelope clears stale keys after restore', (
    tester,
  ) async {
    final service = _FakeConfigTransferService();
    await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(),
      service: service,
    );
    await _pickFile(tester);

    await _confirm(tester);

    expect(service.restoreCalls, 1);
    expect(service.restoreMode, TransferConflictMode.replaceCategory);
    expect(service.restoredKeys?.llmProfiles, isEmpty);
    expect(service.restoredKeys?.voiceApiKey, isNull);
  });

  testWidgets('full restore passes exact config result without clearing keys', (
    tester,
  ) async {
    final restoreResult = const AiConfigRestoreResult();
    final service = _FakeConfigTransferService();
    final harness = await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(),
      service: service,
    );
    harness.snapshotController.aiConfigRestoreResult = restoreResult;
    await _pickFile(tester);

    await _confirm(tester);

    expect(service.clearedProfileIds, isNull);
    expect(service.restoreCalls, 1);
    expect(service.restoreConfigResult, same(restoreResult));
    expect(service.restoredKeys?.llmProfiles, isEmpty);
  });

  testWidgets('successful retry clears a previous password error', (
    tester,
  ) async {
    final service = _FakeConfigTransferService()
      ..decryptError = ConfigTransferServiceException(
        ConfigTransferServiceException.apiKeyPasswordInvalidCode,
        'wrong password',
      );
    await _pumpScreen(
      tester,
      pickedFile: _sqliteFile(),
      preview: _snapshotPreview(envelope: '{"mode":"encrypted"}'),
      service: service,
    );
    await _pickFile(tester);
    await tester.enterText(
      _key('import-config-api-key-password'),
      'wrong value',
    );
    await tester.pump();
    await _tapVisible(tester, _key('import-snapshot-submit'));
    expect(find.text('API Key 解密失败，请检查口令或文件是否损坏。'), findsOneWidget);

    service.decryptError = null;
    await tester.enterText(
      _key('import-config-api-key-password'),
      'correct horse battery staple',
    );
    await tester.pump();
    await _confirm(tester);

    expect(find.text('API Key 解密失败，请检查口令或文件是否损坏。'), findsNothing);
    expect(find.text('数据库快照已恢复。'), findsOneWidget);
  });
}
