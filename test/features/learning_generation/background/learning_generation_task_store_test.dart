import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';

void main() {
  late MemoryTaskFileStore files;
  late MemorySecureValueStore secure;
  late EncryptedLearningGenerationTaskStore store;

  setUp(() {
    files = MemoryTaskFileStore();
    secure = MemorySecureValueStore();
    store = EncryptedLearningGenerationTaskStore(
      files: files,
      cipher: AesGcmLearningGenerationTaskCipher(
        keys: SecureLearningGenerationTaskKeyStore(secure),
      ),
    );
  });

  test('snapshot and source survive save and reload', () async {
    final snapshot = _snapshot();
    await store.writeSnapshot(snapshot);
    await store.writeSourceBytes(
      snapshot.taskId,
      Uint8List.fromList([1, 2, 3]),
    );

    final reloaded = await EncryptedLearningGenerationTaskStore(
      files: files,
      cipher: AesGcmLearningGenerationTaskCipher(
        keys: SecureLearningGenerationTaskKeyStore(secure),
      ),
    ).readSnapshot();

    expect(reloaded!.taskId, snapshot.taskId);
    expect(reloaded.sourceFileName, 'notes.txt');
    expect(await store.readSourceBytes(snapshot.taskId), [1, 2, 3]);
  });

  test('encrypted bytes do not contain source text', () async {
    final snapshot = _snapshot();
    await store.writeSnapshot(snapshot);

    final raw = files.snapshotBytes!;
    expect(String.fromCharCodes(raw), isNot(contains('秘密原文')));
    expect(String.fromCharCodes(raw), isNot(contains('"source"')));
  });

  test('expired notice is encrypted, restorable, and clearable once', () async {
    await store.writeSnapshot(_snapshot());
    await store.delete();
    await store.writeExpiredNotice(
      ExpiredGenerationNotice(
        taskId: 'learning.test',
        expiredAt: DateTime.utc(2026, 11, 1),
      ),
    );

    final noticeBytes = files.expiredNoticeBytes;
    expect(noticeBytes, isNotNull);
    expect(
      String.fromCharCodes(noticeBytes!),
      isNot(contains('learning.test')),
    );
    expect(String.fromCharCodes(noticeBytes), isNot(contains('notes.txt')));
    expect(String.fromCharCodes(noticeBytes), isNot(contains('秘密原文')));

    final reloaded = await EncryptedLearningGenerationTaskStore(
      files: files,
      cipher: AesGcmLearningGenerationTaskCipher(
        keys: SecureLearningGenerationTaskKeyStore(secure),
      ),
    ).readExpiredNotice();
    expect(reloaded?.taskId, 'learning.test');
    expect(reloaded?.expiredAt, DateTime.utc(2026, 11, 1));

    await store.clearExpiredNotice();

    expect(files.expiredNoticeBytes, isNull);
    expect(await store.readExpiredNotice(), isNull);
  });

  test(
    'tampered ciphertext surfaces a safe error and keeps the task',
    () async {
      final snapshot = _snapshot();
      await store.writeSnapshot(snapshot);
      files.snapshotBytes![0] ^= 1;
      final tampered = Uint8List.fromList(files.snapshotBytes!);

      await expectLater(
        store.readSnapshot(),
        throwsA(isA<LearningGenerationTaskCorruptException>()),
      );

      // Storage corruption no longer silently destroys the task; the original
      // encrypted bytes stay until an explicit user action deletes them.
      expect(files.snapshotBytes, tampered);
      expect(secure.values, isNotEmpty);
    },
  );

  test('delete removes snapshot and source', () async {
    final snapshot = _snapshot();
    await store.writeSnapshot(snapshot);
    await store.writeSourceBytes(snapshot.taskId, Uint8List.fromList([1]));

    await store.delete();

    expect(files.snapshotBytes, isNull);
    expect(files.sourceBytes, isEmpty);
  });

  test(
    'delete removes the referenced draft file before deleting the key',
    () async {
      final snapshot = _snapshot().copyWith(draftFileId: 'draft.test');
      await store.writeSnapshot(snapshot);
      files.draftBytes['draft.test'] = Uint8List.fromList([4, 5, 6]);

      await store.delete();

      expect(files.draftBytes, isEmpty);
      expect(files.deletedDraftIds, ['draft.test']);
      expect(files.snapshotBytes, isNull);
    },
  );

  test(
    'unreadable snapshot JSON preserves the original encrypted task',
    () async {
      final snapshot = _snapshot();
      await store.writeSnapshot(snapshot);
      // Simulate a snapshot whose clear text no longer parses (migration or
      // version drift): the cipher envelope stays valid.
      final envelope = jsonDecode(utf8.decode(files.snapshotBytes!)) as Map;
      envelope['cipherText'] = base64Encode(
        utf8.encode('{"taskId": "learning.test"'),
      );
      final original = Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
      files.snapshotBytes = original;

      await expectLater(
        store.readSnapshot(),
        throwsA(isA<LearningGenerationTaskCorruptException>()),
      );

      // The original bytes and the key survive; nothing is silently deleted.
      expect(files.snapshotBytes, original);
      expect(secure.values, isNotEmpty);
      expect(files.sourceBytes, isEmpty);
    },
  );

  test(
    'undecryptable ciphertext preserves the original encrypted task',
    () async {
      final snapshot = _snapshot();
      await store.writeSnapshot(snapshot);
      await store.writeSourceBytes(snapshot.taskId, Uint8List.fromList([7]));
      final original = Uint8List.fromList(files.snapshotBytes!);
      // Flip bytes inside the ciphertext so MAC verification fails.
      final corrupted = Uint8List.fromList(original);
      corrupted[corrupted.length - 2] = corrupted.last ^ 0xFF;
      files.snapshotBytes = corrupted;

      await expectLater(
        store.readSnapshot(),
        throwsA(isA<LearningGenerationTaskCorruptException>()),
      );

      expect(files.snapshotBytes, corrupted);
      expect(secure.values, isNotEmpty);
      expect(await store.readSourceBytes(snapshot.taskId), [7]);
    },
  );
  test('delete source bytes keeps the task snapshot', () async {
    final snapshot = _snapshot();
    await store.writeSnapshot(snapshot);
    await store.writeSourceBytes(snapshot.taskId, Uint8List.fromList([1]));

    await store.deleteSourceBytes(snapshot.taskId);

    expect(files.snapshotBytes, isNotNull);
    expect(await store.readSnapshot(), isNotNull);
    expect(await store.readSourceBytes(snapshot.taskId), isNull);
  });

  test('concurrent file-store writes leave a readable snapshot', () async {
    final directory = await Directory.systemTemp.createTemp(
      'learning-generation-store-',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final fileStore = FileLearningGenerationTaskFileStore(
      directoryProvider: () async => directory,
    );

    await Future.wait([
      for (var index = 0; index < 20; index++)
        fileStore.writeSnapshot(
          Uint8List.fromList(List<int>.filled(512, index)),
        ),
    ]);

    expect(await fileStore.readSnapshot(), isNotNull);
  });

  test('delete removes stale snapshot temporary files', () async {
    final directory = await Directory.systemTemp.createTemp(
      'learning-generation-delete-',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final stale = File(
      '${directory.path}${Platform.pathSeparator}task_snapshot.bin.123.tmp',
    );
    await stale.writeAsBytes([1, 2, 3], flush: true);
    final fileStore = FileLearningGenerationTaskFileStore(
      directoryProvider: () async => directory,
    );

    await fileStore.delete();

    expect(await stale.exists(), isFalse);
  });

  test('reload of a missing store returns null', () async {
    expect(await store.readSnapshot(), isNull);
    expect(await store.readSourceBytes('missing'), isNull);
  });
}

LearningGenerationTaskSnapshot _snapshot() {
  final now = DateTime.utc(2026, 10, 28);
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.test',
    packId: 'generated.test',
    phase: LearningGenerationTaskPhase.running,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot(
      profileId: 'profile-1',
      spaceId: SpaceId.guest(),
      displayName: '测试模型',
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'http://127.0.0.1:8080',
      endpointPath: '/v1/chat/completions',
      modelId: 'test-model',
      createdAt: now,
      updatedAt: now,
    ),
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
    sourceFileName: 'notes.txt',
    chunks: const [],
    completedChunks: const [],
    conflictChoices: const {},
  );
}

class MemorySecureValueStore implements SecureValueStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class MemoryTaskFileStore implements LearningGenerationTaskFileStore {
  Uint8List? snapshotBytes;
  Uint8List? expiredNoticeBytes;
  final Map<String, Uint8List> sourceBytes = {};
  final Map<String, Uint8List> draftBytes = {};
  final List<String> deletedDraftIds = [];

  @override
  Future<void> delete() async {
    snapshotBytes = null;
    sourceBytes.clear();
    draftBytes.clear();
  }

  @override
  Future<void> deleteDraft(String draftFileId) async {
    deletedDraftIds.add(draftFileId);
    draftBytes.remove(draftFileId);
  }

  @override
  Future<void> clearExpiredNotice() async {
    expiredNoticeBytes = null;
  }

  @override
  Future<Uint8List?> readExpiredNotice() async => expiredNoticeBytes;

  @override
  Future<Uint8List?> readSnapshot() async => snapshotBytes;

  @override
  Future<Uint8List?> readSource(String taskId) async => sourceBytes[taskId];

  @override
  Future<void> writeSnapshot(Uint8List bytes) async {
    snapshotBytes = Uint8List.fromList(bytes);
  }

  @override
  Future<void> writeExpiredNotice(Uint8List bytes) async {
    expiredNoticeBytes = Uint8List.fromList(bytes);
  }

  @override
  Future<void> writeSource(String taskId, Uint8List bytes) async {
    sourceBytes[taskId] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteSource(String taskId) async {
    sourceBytes.remove(taskId);
  }
}
