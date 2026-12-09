import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_providers.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/config_transfer_export_screen.dart';

const Set<SnapshotSection> _configurationSections = {
  SnapshotSection.learningMaterials,
  SnapshotSection.languageCatalog,
  SnapshotSection.aiServices,
  SnapshotSection.conversationRoles,
  SnapshotSection.voicePreferences,
};

class _RecordingConfigTransferService implements ConfigTransferService {
  String? snapshotPassword;
  String snapshotEnvelopeJson = '{"mode":"encrypted"}';

  @override
  Future<String> encryptApiKeysForSnapshot(
    SpaceId space, {
    required String password,
  }) async {
    snapshotPassword = password;
    return snapshotEnvelopeJson;
  }

  @override
  Future<TransferApiKeys> decryptApiKeysFromSnapshot(
    String envelopeJson, {
    required String password,
  }) async => const TransferApiKeys();

  @override
  Future<void> restoreApiKeysForSnapshot(
    SpaceId space, {
    required TransferApiKeys keys,
    required TransferConflictMode mode,
    AiConfigRestoreResult? configResult,
  }) async {}

  @override
  Future<Set<String>> snapshotApiKeyProfileIds(SpaceId space) async =>
      const <String>{};

  @override
  Future<void> clearApiKeysForSnapshot(
    SpaceId space, {
    required Set<String> profileIds,
  }) async {}
}

class _RecordingSnapshotGateway implements SnapshotFileGateway {
  int shareCalls = 0;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
  }
}

class _RecordingDatabaseSnapshotService extends DatabaseSnapshotService {
  _RecordingDatabaseSnapshotService({
    required super.database,
    required super.gateway,
    required this.recordingGateway,
  });

  final SnapshotFileGateway recordingGateway;
  bool fullExport = false;
  Set<SnapshotSection>? exportedSections;
  String? envelopeJson;
  int cloneVoiceCount = 0;

  @override
  Future<int> countCloneVoicesForExport() async => cloneVoiceCount;

  Future<void> _record(String? envelope) async {
    envelopeJson = envelope;
    await recordingGateway.shareSqliteFile(
      fileName: 'test.sqlite',
      bytes: Uint8List(0),
    );
  }

  @override
  Future<void> exportSnapshot({String? encryptedApiKeyEnvelopeJson}) async {
    fullExport = true;
    await _record(encryptedApiKeyEnvelopeJson);
  }

  @override
  Future<void> exportPartialSnapshot(
    Set<SnapshotSection> sections, {
    String? encryptedApiKeyEnvelopeJson,
  }) async {
    exportedSections = Set<SnapshotSection>.unmodifiable(sections);
    await _record(encryptedApiKeyEnvelopeJson);
  }
}

class _Harness {
  const _Harness({
    required this.container,
    required this.service,
    required this.gateway,
    required this.snapshotService,
  });

  final ProviderContainer container;
  final _RecordingConfigTransferService service;
  final _RecordingSnapshotGateway gateway;
  final _RecordingDatabaseSnapshotService snapshotService;
}

Future<_Harness> _pumpScreen(
  WidgetTester tester, {
  Size size = const Size(1000, 2400),
  int cloneVoiceCount = 0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final service = _RecordingConfigTransferService();
  final gateway = _RecordingSnapshotGateway();
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final snapshotService = _RecordingDatabaseSnapshotService(
    database: db,
    gateway: gateway,
    recordingGateway: gateway,
  )..cloneVoiceCount = cloneVoiceCount;
  final container = ProviderContainer(
    overrides: [
      spaceIdProvider.overrideWithValue(SpaceId.guest()),
      configTransferServiceProvider.overrideWithValue(service),
      appDatabaseProvider.overrideWithValue(db),
      snapshotFileGatewayProvider.overrideWithValue(gateway),
      databaseSnapshotServiceProvider.overrideWithValue(snapshotService),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAppTheme(),
        home: const ConfigTransferExportScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _Harness(
    container: container,
    service: service,
    gateway: gateway,
    snapshotService: snapshotService,
  );
}

Finder _key(String value) => find.byKey(Key(value));

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _selectPartial(WidgetTester tester) async {
  await _tapVisible(
    tester,
    find.descendant(of: _key('export-scope-mode'), matching: find.text('部分')),
  );
}

Future<void> _waitForExport(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.runAsync(() async {
    await tester.tap(_key('export-submit'));
    while (container.read(databaseSnapshotControllerProvider).busy) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('configuration export keeps API keys opt-in', (tester) async {
    await _pumpScreen(tester);

    final fullToggle = tester.widget<SwitchListTile>(
      find.byKey(const Key('export-include-api-keys')),
    );
    expect(fullToggle.value, isFalse);

    await _selectPartial(tester);
    final partialToggle = tester.widget<SwitchListTile>(
      find.byKey(const Key('export-include-api-keys')),
    );
    expect(partialToggle.value, isFalse);
  });

  testWidgets('export reports clone voices excluded from the snapshot', (
    tester,
  ) async {
    final harness = await _pumpScreen(tester);
    harness.snapshotService.cloneVoiceCount = 2;

    await _waitForExport(tester, harness.container);

    expect(find.textContaining('已排除 2 个克隆音色'), findsOneWidget);
  });

  testWidgets('clone exclusion count is visible before export', (tester) async {
    final harness = await _pumpScreen(tester, cloneVoiceCount: 2);

    expect(find.text('将排除 2 个克隆音色'), findsOneWidget);
    expect(find.textContaining('克隆音频不会包含在快照中'), findsOneWidget);
    expect(harness.gateway.shareCalls, 0);
  });

  testWidgets('export screen offers only five configuration sections', (
    tester,
  ) async {
    await _pumpScreen(tester);

    expect(_key('export-method-mode'), findsNothing);
    expect(_key('export-method-json'), findsNothing);
    expect(find.text('JSON'), findsNothing);
    expect(find.text('DB'), findsOneWidget);

    await _selectPartial(tester);

    for (final section in _configurationSections) {
      expect(_key('snapshot-section-${section.name}'), findsOneWidget);
    }
    expect(_key('snapshot-section-chatRecords'), findsNothing);
    expect(find.text('角色定义与管理'), findsOneWidget);
    expect(find.textContaining('默认角色'), findsNothing);
    expect(_key('export-config-section-learning-materials'), findsNothing);
  });

  testWidgets('full export shares a configuration snapshot without chats', (
    tester,
  ) async {
    final harness = await _pumpScreen(tester);

    expect(find.text('包含当前数据库的全部配置类别。'), findsOneWidget);
    expect(find.textContaining('包含聊天记录'), findsNothing);
    await _waitForExport(tester, harness.container);

    expect(harness.gateway.shareCalls, 1);
    expect(harness.snapshotService.fullExport, isTrue);
    expect(harness.snapshotService.exportedSections, isNull);
  });

  testWidgets('partial export passes only selected sections', (tester) async {
    final harness = await _pumpScreen(tester);
    await _selectPartial(tester);
    await _tapVisible(tester, _key('snapshot-section-languageCatalog'));

    await _waitForExport(tester, harness.container);

    expect(harness.gateway.shareCalls, 1);
    expect(harness.snapshotService.exportedSections, {
      SnapshotSection.learningMaterials,
      SnapshotSection.aiServices,
      SnapshotSection.conversationRoles,
      SnapshotSection.voicePreferences,
    });
  });

  testWidgets('DB API key password is validated and cleared', (tester) async {
    final harness = await _pumpScreen(tester);
    await _tapVisible(tester, _key('export-include-api-keys'));
    await tester.enterText(_key('export-config-api-key-password'), 'short');
    await tester.enterText(
      _key('export-config-api-key-password-confirm'),
      'short',
    );
    await tester.pump();
    expect(
      tester.widget<FilledButton>(_key('export-submit')).onPressed,
      isNull,
    );

    await tester.enterText(
      _key('export-config-api-key-password'),
      'correct horse battery staple',
    );
    await tester.enterText(
      _key('export-config-api-key-password-confirm'),
      'correct horse battery staple',
    );
    await tester.pump();
    expect(
      tester.widget<FilledButton>(_key('export-submit')).onPressed,
      isNotNull,
    );

    await _waitForExport(tester, harness.container);

    expect(harness.service.snapshotPassword, 'correct horse battery staple');
    expect(
      harness.snapshotService.envelopeJson,
      harness.service.snapshotEnvelopeJson,
    );
    expect(
      tester
          .widget<TextField>(_key('export-config-api-key-password'))
          .controller!
          .text,
      isEmpty,
    );
    expect(
      tester
          .widget<TextField>(_key('export-config-api-key-password-confirm'))
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets('DB-only layout fits 320dp', (tester) async {
    await _pumpScreen(tester, size: const Size(320, 2400));
    await _selectPartial(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DB-only layout fits 430dp', (tester) async {
    await _pumpScreen(tester, size: const Size(430, 2400));
    await _selectPartial(tester);
    expect(tester.takeException(), isNull);
  });
}
