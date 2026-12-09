import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_content_sqlite_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../../../support/learning_content_sqlite_fixtures.dart';

const _validSha256 =
    '9f4475b0a1b2c3d4e5f60718293a4b5c6d7e8f901a2b3c4d5e6f708192a3b4c5';
const int _currentSchemaVersion = 26;

void main() {
  test('decodes materials while ignoring plan and progress tables', () async {
    final bytes = await buildLearningContentSqlite(
      packs: [_pack('pack.sqlite')],
      includePlan: true,
    );

    final content = await decodeLearningContentSqlite(
      bytes,
      currentDatabaseSchemaVersion: _currentSchemaVersion,
    );

    expect(content.packs.single.id, 'pack.sqlite');
    expect(content.packs.single.words.single.headword, 'journey');
    expect(content.packs.single.words.single.definitions, ['旅行']);
  });

  test('preserves word order and persisted fields', () async {
    final bytes = await buildLearningContentSqlite(
      packs: [
        _pack(
          'pack.ordered',
          words: [
            _word(id: 'letter', headword: 'letter', definition: '信件'),
            _word(id: 'alpha', headword: 'alpha', definition: '第一个'),
          ],
          source: const LearningSourceMetadata(
            kind: 'dictionary',
            fileName: 'words.sqlite',
            sha256: _validSha256,
            pageCount: 12,
          ),
        ),
      ],
    );

    final pack = (await decodeLearningContentSqlite(
      bytes,
      currentDatabaseSchemaVersion: _currentSchemaVersion,
    )).packs.single;

    expect(pack.words.map((word) => word.headword), ['letter', 'alpha']);
    expect(pack.source?.kind, 'dictionary');
    expect(pack.source?.fileName, 'words.sqlite');
    expect(pack.source?.sha256, _validSha256);
    expect(pack.source?.pageCount, 12);
    expect(pack.words.first.reading, '/ˈletər/');
    expect(pack.words.first.partOfSpeech, 'noun');
    expect(pack.words.first.examples.single.text, 'A letter arrived.');
    expect(pack.words.first.examples.single.translation, '一封信到了。');
    expect(pack.words.first.forms.single.key, 'base');
    expect(pack.words.first.questions.length, 3);
    expect(pack.words.first.questions.first.options, ['信件', '数字', '工作', '休息']);
  });

  test('rejects non sqlite bytes', () async {
    await expectLater(
      decodeLearningContentSqlite(
        Uint8List.fromList('not sqlite'.codeUnits),
        currentDatabaseSchemaVersion: _currentSchemaVersion,
      ),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('not a SQLite'),
        ),
      ),
    );
  });

  test('rejects newer schema versions', () async {
    final bytes = rewriteSqliteUserVersion(
      await buildLearningContentSqlite(packs: [_pack('pack.newer')]),
      _currentSchemaVersion + 1,
    );

    await expectLater(
      decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
      ),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('newer app version'),
        ),
      ),
    );
  });

  test('rejects schema version zero', () async {
    final bytes = rewriteSqliteUserVersion(
      await buildLearningContentSqlite(packs: [_pack('pack.v0')]),
      0,
    );

    await expectLater(
      decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
      ),
      throwsA(isA<LearningFormatException>()),
    );
  });

  test('rejects a database without langrage learning tables', () async {
    final bytes = await _rawSqlite('CREATE TABLE marker (id TEXT);');

    await expectLater(
      decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
      ),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('required learning tables'),
        ),
      ),
    );
  });

  test('wraps malformed persisted word json', () async {
    final valid = await buildLearningContentSqlite(packs: [_pack('pack.bad')]);
    final bytes = _mutateSqlite(
      valid,
      "UPDATE source_words SET definitions_json = 'not-json';",
    );

    await expectLater(
      decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
      ),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('learning data is invalid'),
        ),
      ),
    );
  });

  test('maps temporary directory failures to a format error', () async {
    final valid = await buildLearningContentSqlite(packs: [_pack('pack.fs')]);

    await expectLater(
      decodeLearningContentSqlite(
        valid,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
        tempDirectoryFactory: () async {
          throw const FileSystemException('No space left on device');
        },
      ),
      throwsA(isA<LearningFormatException>()),
    );
  });

  test('maps temporary file write failures to a format error', () async {
    final valid = await buildLearningContentSqlite(
      packs: [_pack('pack.write')],
    );
    final directory = await Directory.systemTemp.createTemp(
      'langrage-write-fail-',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    await Directory(p.join(directory.path, 'content.sqlite')).create();

    await expectLater(
      decodeLearningContentSqlite(
        valid,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
        tempDirectoryFactory: () async => directory,
      ),
      throwsA(isA<LearningFormatException>()),
    );
  });
  test('rejects a corrupt sqlite file', () async {
    final valid = await buildLearningContentSqlite(
      packs: [_pack('pack.corrupt')],
    );
    final truncated = Uint8List.fromList(valid.sublist(0, 100));

    await expectLater(
      decodeLearningContentSqlite(
        truncated,
        currentDatabaseSchemaVersion: _currentSchemaVersion,
      ),
      throwsA(isA<LearningFormatException>()),
    );
  });

  test('decodes a lean converted fixture', () async {
    final pack = _pack('pack.lean');
    final bytes = await buildLeanContentSqlite(packs: [pack]);

    final content = await decodeLearningContentSqlite(
      bytes,
      currentDatabaseSchemaVersion: _currentSchemaVersion,
    );

    expect(content.packs.single.id, 'pack.lean');
    expect(
      content.packs.single.words.map((word) => word.headword),
      pack.words.map((word) => word.headword),
    );
  });
}

LearningPack _pack(
  String id, {
  List<LearningWord>? words,
  LearningSourceMetadata? source,
}) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Pack $id',
    description: 'SQLite fixture',
    language: const LearningLanguage(
      code: 'en',
      name: 'English',
      nativeName: 'English',
    ),
    source: source,
    words: words ?? [_word(id: 'journey', headword: 'journey')],
  );
}

LearningWord _word({
  required String id,
  required String headword,
  String? definition,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    reading: '/ˈletər/',
    partOfSpeech: 'noun',
    senseKey: headword,
    definitions: [definition ?? '旅行'],
    examples: const [
      LearningExample(text: 'A letter arrived.', translation: '一封信到了。'),
    ],
    forms: [LearningForm(key: 'base', text: headword, label: '原形')],
    questions: [
      LearningQuestion(
        id: '$id.question',
        type: LearningQuestionType.choice,
        stem: '“$headword”最接近哪个意思？',
        options: [definition ?? '旅行', '数字', '工作', '休息'],
        answers: [definition ?? '旅行'],
      ),
      LearningQuestion(
        id: '$id.base.fill',
        type: LearningQuestionType.fillBlank,
        stem: 'Write the base form: ___',
        formKey: 'base',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$id.base.dictation',
        type: LearningQuestionType.dictation,
        stem: 'Spell the base form: ___',
        formKey: 'base',
        answers: [headword],
      ),
    ],
  );
}

Future<Uint8List> _rawSqlite(String sql) async {
  final directory = await Directory.systemTemp.createTemp('langrage-raw-db-');
  final path = p.join(directory.path, 'content.sqlite');
  try {
    final database = sqlite3.open(path);
    try {
      database.execute('PRAGMA user_version = 17');
      database.execute(sql);
    } finally {
      database.close();
    }
    return Uint8List.fromList(await File(path).readAsBytes());
  } finally {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

Uint8List _mutateSqlite(Uint8List bytes, String sql) {
  final directory = Directory.systemTemp.createTempSync('langrage-mutate-db-');
  final path = p.join(directory.path, 'content.sqlite');
  try {
    File(path).writeAsBytesSync(bytes, flush: true);
    final database = sqlite3.open(path);
    try {
      database.execute(sql);
    } finally {
      database.close();
    }
    return Uint8List.fromList(File(path).readAsBytesSync());
  } finally {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  }
}
