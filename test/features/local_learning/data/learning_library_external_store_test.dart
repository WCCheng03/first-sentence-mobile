import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/external_pack_reader.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_external_store.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:path/path.dart' as p;

import '../../../support/learning_content_sqlite_fixtures.dart';

void main() {
  late Directory directory;
  late AppDatabase db;
  late LearningLibraryExternalStore store;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('langrage-store-test-');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = LearningLibraryExternalStore(
      db,
      directoryResolver: () async => directory,
    );
  });

  tearDown(() {
    db.close();
    directory.deleteSync(recursive: true);
  });

  test('recovers a leftover backup file after an interrupted swap', () async {
    const name = 'ext.db';
    final finalFile = File(p.join(directory.path, name));
    finalFile.writeAsBytesSync([1, 2, 3]);
    finalFile.renameSync(p.join(directory.path, '.backup-$name'));

    // Simulates a crash after commitStaged moved the old file aside but
    // before the staged file was renamed into place.
    expect(await store.externalFileExists('external_packs/$name'), isTrue);
    expect(finalFile.existsSync(), isTrue);
  });

  test('reader recovers a leftover backup file', () async {
    final bytes = await buildLearningContentSqlite(
      packs: [
        LearningPack(
          id: 'pack.recovery',
          version: 1,
          title: 'Recovery',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_recoveryWord()],
        ),
      ],
    );
    final name = 'recovery.db';
    final finalFile = File(p.join(directory.path, name));
    finalFile.writeAsBytesSync(bytes, flush: true);
    finalFile.renameSync(p.join(directory.path, '.backup-$name'));
    final reader = ExternalPackReader(directoryResolver: () async => directory);

    final words = await reader.orderedHeadwords(
      packId: 'pack.recovery',
      relativePath: 'external_packs/$name',
    );

    expect(words.single.headword, 'recover');
    expect(finalFile.existsSync(), isTrue);
  });

  test('stale backup does not block a later swap', () async {
    const name = 'swap.db';
    final finalFile = File(p.join(directory.path, name));
    finalFile.writeAsBytesSync([1]);
    File(p.join(directory.path, '.backup-$name')).writeAsBytesSync([9]);
    final staged = await store.stageExternalFile(
      Uint8List.fromList([2]),
      fileName: name,
    );

    final backupPath = await store.commitStaged(staged);

    expect(backupPath, isNotNull);
    expect(finalFile.readAsBytesSync(), [2]);
    expect(File(backupPath!).readAsBytesSync(), [1]);
  });

  test('plugin fallback directory is cached', () async {
    addTearDown(LearningLibraryExternalStore.clearFallbackDirectoryForTesting);
    Future<Directory> unavailable() async =>
        throw MissingPluginException('plugin unavailable');

    final first = await LearningLibraryExternalStore.defaultDirectory(
      baseResolver: unavailable,
    );
    final second = await LearningLibraryExternalStore.defaultDirectory(
      baseResolver: unavailable,
    );

    expect(first.path, second.path);
  });

  test('missing-file detection scans the directory once', () async {
    final names = ['a.db', 'b.db', 'c.db'];
    for (final name in names) {
      File(p.join(directory.path, name)).writeAsBytesSync([1]);
    }
    File(p.join(directory.path, 'b.db')).deleteSync();

    final missing = await store.missingExternalFiles({
      for (final name in names) 'external_packs/$name',
    });

    expect(missing, {'external_packs/b.db'});
  });
}

LearningWord _recoveryWord() {
  return LearningWord(
    id: 'recover-1',
    headword: 'recover',
    senseKey: 'recover',
    forms: const [LearningForm(key: 'base', text: 'recover')],
    definitions: const ['恢复'],
    questions: const [
      LearningQuestion(
        id: 'recover.choice',
        type: LearningQuestionType.choice,
        stem: 'Choose.',
        options: ['恢复', 'other'],
        answers: ['恢复'],
      ),
      LearningQuestion(
        id: 'recover.fill',
        type: LearningQuestionType.fillBlank,
        formKey: 'base',
        stem: 'Write: ___',
        answers: ['recover'],
      ),
      LearningQuestion(
        id: 'recover.dict',
        type: LearningQuestionType.dictation,
        formKey: 'base',
        stem: 'Listen.',
        answers: ['recover'],
      ),
    ],
  );
}
