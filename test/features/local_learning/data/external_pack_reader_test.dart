import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_learning/data/external_pack_reader.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:path/path.dart' as p;

import '../../../support/learning_content_sqlite_fixtures.dart';

void main() {
  late Directory directory;
  late Uint8List fixtureBytes;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('langrage-reader-test-');
    fixtureBytes = await buildLearningContentSqlite(
      packs: [_pack('pack.reader')],
    );
    File(p.join(directory.path, 'pack.db')).writeAsBytesSync(fixtureBytes);
  });

  tearDown(() {
    directory.deleteSync(recursive: true);
  });

  test('orders headwords by sort index', () async {
    final reader = ExternalPackReader(directoryResolver: () async => directory);

    final words = await reader.orderedHeadwords(
      packId: 'pack.reader',
      relativePath: 'external_packs/pack.db',
    );

    expect(words.single.id, 'letter');
    expect(words.single.headword, 'letter');
    expect(words.single.senseKey, 'letter');
    expect(words.single.sortIndex, 0);
  });

  test('loads the pack-wide definition pool', () async {
    final reader = ExternalPackReader(directoryResolver: () async => directory);
    final pool = await reader.definitionPool(
      packId: 'pack.reader',
      relativePath: 'external_packs/pack.db',
    );
    expect(pool.single.headword, 'letter');
    expect(pool.single.senseKey, 'letter');
    expect(pool.single.definitions, ['信件']);
    expect(pool.single.sortIndex, 0);
  });

  test('loads full word by id', () async {
    final reader = ExternalPackReader(directoryResolver: () async => directory);

    final word = await reader.wordById(
      packId: 'pack.reader',
      relativePath: 'external_packs/pack.db',
      wordId: 'letter',
    );

    expect(word.headword, 'letter');
    expect(word.definitions, ['信件']);
    expect(word.examples.single.translation, '一封信到了。');
    expect(
      word.questions
          .firstWhere((question) => question.id == 'q-choice')
          .options,
      ['信件', '数字'],
    );
    expect(word.questions, hasLength(3));
  });

  test('throws format error for missing file', () async {
    final reader = ExternalPackReader(directoryResolver: () async => directory);

    await expectLater(
      reader.orderedHeadwords(
        packId: 'pack.reader',
        relativePath: 'external_packs/missing.db',
      ),
      throwsA(isA<LearningFormatException>()),
    );
  });

  test('throws format error for corrupt file', () async {
    File(p.join(directory.path, 'corrupt.db'))
        .writeAsBytesSync(fixtureBytes.sublist(0, 100));
    final reader = ExternalPackReader(directoryResolver: () async => directory);

    await expectLater(
      reader.orderedHeadwords(
        packId: 'pack.reader',
        relativePath: 'external_packs/corrupt.db',
      ),
      throwsA(isA<LearningFormatException>()),
    );
  });
}

LearningPack _pack(String id) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Pack $id',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [
      LearningWord(
        id: 'letter',
        headword: 'letter',
        senseKey: 'letter',
        reading: '/ˈletər/',
        partOfSpeech: 'noun',
        definitions: const ['信件'],
        examples: const [
          LearningExample(text: 'A letter arrived.', translation: '一封信到了。'),
        ],
        forms: const [LearningForm(key: 'base', text: 'letter')],
        questions: [
          LearningQuestion(
            id: 'q-choice',
            wordId: 'letter',
            type: LearningQuestionType.choice,
            stem: 'Choose.',
            options: const ['信件', '数字'],
            answers: const ['信件'],
          ),
          LearningQuestion(
            id: 'q-fill',
            wordId: 'letter',
            type: LearningQuestionType.fillBlank,
            formKey: 'base',
            stem: 'Write: ___',
            answers: const ['letter'],
          ),
          LearningQuestion(
            id: 'q-dict',
            wordId: 'letter',
            type: LearningQuestionType.dictation,
            formKey: 'base',
            stem: 'Listen and type.',
            answers: const ['letter'],
          ),
        ],
      ),
    ],
  );
}
