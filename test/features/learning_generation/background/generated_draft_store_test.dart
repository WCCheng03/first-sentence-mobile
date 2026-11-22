import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/generated_draft_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  late _MemoryDraftFileStore files;
  late _MemorySecureValueStore secure;
  late AesGcmLearningGenerationTaskCipher cipher;
  late EncryptedGeneratedDraftStore store;

  setUp(() {
    files = _MemoryDraftFileStore();
    secure = _MemorySecureValueStore();
    cipher = AesGcmLearningGenerationTaskCipher(
      keys: SecureLearningGenerationTaskKeyStore(secure),
    );
    store = EncryptedGeneratedDraftStore(files: files, cipher: cipher);
  });

  test(
    'latest edit, last valid file, and validation issues survive reload',
    () async {
      final updatedAt = DateTime.utc(2026, 11, 2, 8, 30);
      final expiresAt = updatedAt.add(const Duration(days: 30));
      final latest = _invalidDraft('用户输入中的标题');
      final valid = _validDraft('上次有效标题');
      final draft = StoredGeneratedDraft(
        taskId: 'learning.test',
        latestFile: latest,
        lastValidFile: valid,
        validationIssues: const [
          LearningValidationError(
            path: 'packs[0].words[0].questions',
            message: 'Must contain at least one question.',
          ),
        ],
        updatedAt: updatedAt,
        expiresAt: expiresAt,
      );

      await store.write(draft);

      final raw = files.bytes!;
      expect(String.fromCharCodes(raw), isNot(contains('learning.test')));
      expect(String.fromCharCodes(raw), isNot(contains('用户输入中的标题')));
      expect(String.fromCharCodes(raw), isNot(contains('上次有效标题')));

      final reloaded = await EncryptedGeneratedDraftStore(
        files: files,
        cipher: AesGcmLearningGenerationTaskCipher(
          keys: SecureLearningGenerationTaskKeyStore(secure),
        ),
      ).read();

      expect(reloaded.draft, isNotNull);
      expect(reloaded.corruptDraftRemoved, isFalse);
      final restored = reloaded.draft!;
      expect(restored.taskId, 'learning.test');
      expect(restored.latestFile.packs.single.title, '用户输入中的标题');
      expect(restored.latestFile.packs.single.words.single.questions, isEmpty);
      expect(restored.lastValidFile.packs.single.title, '上次有效标题');
      expect(
        restored.validationIssues.single.path,
        'packs[0].words[0].questions',
      );
      expect(restored.updatedAt, updatedAt);
      expect(restored.expiresAt, expiresAt);
    },
  );

  test('a corrupt draft is removed and reported for a safe notice', () async {
    await store.write(_storedDraft());
    final original = Uint8List.fromList(files.bytes!);
    files.bytes = Uint8List.fromList(List<int>.filled(original.length, 0));

    final result = await store.read();

    expect(result.draft, isNull);
    expect(result.corruptDraftRemoved, isTrue);
    expect(files.bytes, isNull);
    // The task key survives so the snapshot fallback stays readable.
    expect(secure.values, isNotEmpty);
  });
  test(
    'delete removes only draft bytes and keeps the active task key',
    () async {
      final encryptedProbe = await cipher.encrypt(
        Uint8List.fromList([4, 5, 6]),
      );
      await store.write(_storedDraft());

      await store.delete();

      expect(files.bytes, isNull);
      final probe = await AesGcmLearningGenerationTaskCipher(
        keys: SecureLearningGenerationTaskKeyStore(secure),
      ).decrypt(encryptedProbe);
      expect(probe, [4, 5, 6]);
    },
  );

  test(
    'autosave coalesces updates and writes once after the 500ms debounce',
    () async {
      final draftStore = _MemoryGeneratedDraftStore();
      final autosave = GeneratedDraftAutosave(store: draftStore);
      addTearDown(autosave.dispose);
      final first = _storedDraft();
      final later = first.copyWith(
        updatedAt: first.updatedAt.add(const Duration(milliseconds: 1)),
      );

      autosave.schedule(first);
      autosave.schedule(later);
      await Future<void>.delayed(const Duration(milliseconds: 550));

      expect(draftStore.writeCount, 1);
      expect(draftStore.lastDraft!.updatedAt, later.updatedAt);
    },
  );

  test('flush persists the pending draft immediately', () async {
    final draftStore = _MemoryGeneratedDraftStore();
    final autosave = GeneratedDraftAutosave(store: draftStore);
    addTearDown(autosave.dispose);

    autosave.schedule(_storedDraft());
    await autosave.flush();

    expect(draftStore.writeCount, 1);
    expect(draftStore.lastDraft!.taskId, 'learning.test');
  });

  test(
    'barrier drains an in-flight write and an edit scheduled during it',
    () async {
      final draftStore = _BlockingGeneratedDraftStore();
      final autosave = GeneratedDraftAutosave(
        store: draftStore,
        debounce: const Duration(hours: 1),
      );
      addTearDown(autosave.dispose);
      final first = _storedDraft();
      final later = first.copyWith(
        updatedAt: first.updatedAt.add(const Duration(milliseconds: 1)),
      );

      autosave.schedule(first);
      final flushed = autosave.flush();
      await draftStore.firstWriteStarted.future;
      autosave.schedule(later);
      draftStore.releaseFirstWrite.complete();
      await flushed;

      expect(draftStore.writeCount, 2);
      expect(draftStore.lastDraft!.updatedAt, later.updatedAt);
    },
  );

  test('concurrent flushes are serialized around one pending write', () async {
    final draftStore = _BlockingGeneratedDraftStore();
    final autosave = GeneratedDraftAutosave(
      store: draftStore,
      debounce: const Duration(hours: 1),
    );
    addTearDown(autosave.dispose);

    autosave.schedule(_storedDraft());
    final first = autosave.flush();
    final second = autosave.flush();
    await draftStore.firstWriteStarted.future;
    draftStore.releaseFirstWrite.complete();
    await Future.wait([first, second]);

    expect(draftStore.writeCount, 1);
  });
  test('dispose forces close before dropping pending work', () async {
    final draftStore = _MemoryGeneratedDraftStore();
    final autosave = GeneratedDraftAutosave(
      store: draftStore,
      debounce: const Duration(hours: 1),
    );
    autosave.schedule(_storedDraft());

    expect(autosave.dispose, throwsA(isA<StateError>()));
    await autosave.close();
    autosave.dispose();

    expect(draftStore.writeCount, 1);
    expect(draftStore.lastDraft, isNotNull);
    expect(() => autosave.schedule(_storedDraft()), throwsA(isA<StateError>()));
  });
  test(
    'close drains and no write lands after the close/delete boundary',
    () async {
      final draftStore = _BlockingGeneratedDraftStore();
      final autosave = GeneratedDraftAutosave(
        store: draftStore,
        debounce: const Duration(hours: 1),
      );
      autosave.schedule(_storedDraft());

      final closing = autosave.close();
      await draftStore.firstWriteStarted.future;
      expect(
        () => autosave.schedule(_storedDraft()),
        throwsA(isA<StateError>()),
      );
      draftStore.releaseFirstWrite.complete();
      await closing;
      await draftStore.delete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(draftStore.writeCount, 1);
      expect(draftStore.lastDraft, isNull);
    },
  );
  test('barrier settles pending work before draft deletion', () async {
    final draftStore = _MemoryGeneratedDraftStore();
    final autosave = GeneratedDraftAutosave(
      store: draftStore,
      debounce: const Duration(hours: 1),
    );
    addTearDown(autosave.dispose);
    autosave.schedule(_storedDraft());

    await autosave.barrier();
    await draftStore.delete();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(draftStore.writeCount, 1);
    expect(draftStore.lastDraft, isNull);
  });
  test('flush surfaces a draft write failure to its caller', () async {
    final draftStore = _MemoryGeneratedDraftStore()..failWrites = true;
    final autosave = GeneratedDraftAutosave(store: draftStore);
    addTearDown(autosave.dispose);

    autosave.schedule(_storedDraft());

    await expectLater(autosave.flush(), throwsA(isA<StateError>()));
  });
}

StoredGeneratedDraft _storedDraft() {
  final file = _validDraft('工作草稿');
  return StoredGeneratedDraft(
    taskId: 'learning.test',
    latestFile: file,
    lastValidFile: file,
    validationIssues: const [],
    updatedAt: DateTime.utc(2026, 11, 2, 8, 30),
    expiresAt: DateTime.utc(2026, 12, 2, 8, 30),
  );
}

LearningContentFile _validDraft(String title) {
  return LearningContentFile(
    exportedAt: DateTime.utc(2026, 11, 2, 8, 30),
    packs: [
      LearningPack(
        id: 'generated.test',
        version: 1,
        title: title,
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: const [
          LearningWord(
            id: 'w.0000',
            headword: 'commute',
            definitions: ['通勤'],
            senseKey: 'commute',
            forms: [LearningForm(key: 'base', text: 'commute', label: '原形')],
            questions: [
              LearningQuestion(
                id: 'w.0000.q.0',
                wordId: 'w.0000',
                type: LearningQuestionType.choice,
                stem: 'commute 的意思？',
                options: ['通勤', '住宿'],
                answers: ['通勤'],
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

LearningContentFile _invalidDraft(String title) {
  final valid = _validDraft(title);
  final pack = valid.packs.single;
  final word = pack.words.single;
  return LearningContentFile(
    exportedAt: valid.exportedAt,
    packs: [
      LearningPack(
        id: pack.id,
        version: pack.version,
        title: pack.title,
        description: pack.description,
        language: pack.language,
        words: [
          LearningWord(
            id: word.id,
            headword: word.headword,
            definitions: word.definitions,
            senseKey: word.senseKey,
            forms: word.forms,
            questions: const [],
          ),
        ],
      ),
    ],
  );
}

class _MemoryGeneratedDraftStore implements GeneratedDraftStore {
  StoredGeneratedDraft? draft;
  StoredGeneratedDraft? get lastDraft => draft;
  int writeCount = 0;
  bool failWrites = false;

  @override
  Future<void> delete() async {
    draft = null;
  }

  @override
  Future<GeneratedDraftReadResult> read() async =>
      GeneratedDraftReadResult(draft: draft);

  @override
  Future<void> write(StoredGeneratedDraft draft) async {
    writeCount++;
    if (failWrites) {
      throw StateError('Injected draft write failure.');
    }
    this.draft = draft;
  }
}

class _MemoryDraftFileStore implements GeneratedDraftFileStore {
  Uint8List? bytes;

  @override
  Future<void> delete() async {
    bytes = null;
  }

  @override
  Future<Uint8List?> read() async => bytes;

  @override
  Future<void> write(Uint8List bytes) async {
    this.bytes = Uint8List.fromList(bytes);
  }
}

class _MemorySecureValueStore implements SecureValueStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _BlockingGeneratedDraftStore implements GeneratedDraftStore {
  final Completer<void> firstWriteStarted = Completer<void>();
  final Completer<void> releaseFirstWrite = Completer<void>();
  StoredGeneratedDraft? lastDraft;
  int writeCount = 0;

  @override
  Future<void> delete() async {
    lastDraft = null;
  }

  @override
  Future<GeneratedDraftReadResult> read() async =>
      GeneratedDraftReadResult(draft: lastDraft);

  @override
  Future<void> write(StoredGeneratedDraft draft) async {
    writeCount++;
    if (writeCount == 1) {
      firstWriteStarted.complete();
      await releaseFirstWrite.future;
    }
    lastDraft = draft;
  }
}
