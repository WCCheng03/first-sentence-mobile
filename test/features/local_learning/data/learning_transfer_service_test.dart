import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/learning_content_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_content_sqlite_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_content_sqlite_fixtures.dart';

final DateTime _t0 = DateTime.utc(2026, 10, 22, 8);
const _validSha256 =
    '9f4475b0a1b2c3d4e5f60718293a4b5c6d7e8f901a2b3c4d5e6f708192a3b4c5';

void main() {
  late _FakeDeviceFileGateway gateway;
  late _FakeLearningContentFileGateway contentGateway;
  late LearningTransferService service;

  setUp(() {
    gateway = _FakeDeviceFileGateway();
    contentGateway = _FakeLearningContentFileGateway();
    service = LearningTransferService(
      gateway: gateway,
      contentGateway: contentGateway,
      currentDatabaseSchemaVersion: 22,
    );
  });

  test('content export contains only packs and exportedAt', () async {
    final bytes = await service.encodeContentForTest([_pack('pack.one')]);
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;

    expect(json.keys.toSet(), {
      'format',
      'schemaVersion',
      'exportedAt',
      'packs',
    });
    expect(json.containsKey('plans'), isFalse);
    expect(json.containsKey('reviewEvents'), isFalse);
    expect(json['format'], LearningContentFile.formatValue);
    expect(json['schemaVersion'], LearningContentFile.currentSchemaVersion);
    expect(json['schemaVersion'], 4);
  });

  test('content export carries v3 word and question fields', () async {
    final bytes = await service.encodeContentForTest([_pack('pack.one')]);
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final word =
        (((json['packs']! as List<dynamic>).single
                        as Map<String, dynamic>)['words']!
                    as List<dynamic>)
                .single
            as Map<String, dynamic>;

    expect(word.containsKey('tags'), isFalse);
    expect(word['senseKey'], 'learn');
    expect((word['forms']! as List<dynamic>).single['key'], 'base');
    final questions = word['questions']! as List<dynamic>;
    expect(
      questions.map((question) => question['formKey']),
      containsAll([null, 'base', 'base']),
    );
  });

  test('content export keeps optional pack source metadata', () async {
    final bytes = await service.encodeContentForTest([
      _pack(
        'pack.one',
        source: const LearningSourceMetadata(
          kind: 'textbook',
          fileName: 'travel-english.pdf',
          sha256: _validSha256,
          pageCount: 42,
        ),
      ),
    ]);
    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final source =
        ((json['packs']! as List<dynamic>).single
                as Map<String, dynamic>)['source']
            as Map<String, dynamic>;

    expect(source['kind'], 'textbook');
    expect(source['fileName'], 'travel-english.pdf');
    expect(source['sha256'], _validSha256);
    expect(source['pageCount'], 42);
  });

  test('pick content decodes and validates a JSON file', () async {
    final source = encodeLearningContent(
      LearningContentFile(exportedAt: _t0, packs: [_pack('pack.picked')]),
    );
    contentGateway.result = _picked('content.json', source);

    final content = await service.pickContent();

    expect(content, isNotNull);
    expect(content!.file.packs.single.id, 'pack.picked');
    expect(contentGateway.pickCalls, 1);
  });

  test('picker cancellation returns null without sharing', () async {
    contentGateway.result = null;

    expect(await service.pickContent(), isNull);
    expect(contentGateway.pickCalls, 1);
    expect(gateway.shareCalls, 0);
  });

  test('invalid content is rejected before any share', () async {
    contentGateway.result = _picked('content.json', '{"format":"wrong"}');

    await expectLater(
      service.pickContent(),
      throwsA(isA<LearningFormatException>()),
    );
    expect(gateway.shareCalls, 0);
  });

  test('v2 content is rejected with a schema version error', () async {
    final v2Source = jsonEncode({
      'format': LearningContentFile.formatValue,
      'schemaVersion': 2,
      'exportedAt': _t0.toIso8601String(),
      'packs': [
        {
          'id': 'pack.picked',
          'version': 1,
          'title': 'Picked',
          'language': {'code': 'en', 'name': 'English'},
          'words': [
            {
              'id': 'study',
              'headword': 'study',
              'domain': '入门',
              'definitions': ['学习'],
              'tags': ['入门'],
              'questions': [
                {
                  'id': 'study.choice',
                  'type': 'choice',
                  'stem': 'Which meaning matches?',
                  'options': ['学习', '旅行'],
                  'answers': ['学习'],
                },
              ],
            },
          ],
        },
      ],
    });
    contentGateway.result = _picked('content.json', v2Source);

    await expectLater(
      service.pickContent(),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.first.path,
          'path',
          'schemaVersion',
        ),
      ),
    );
    expect(gateway.shareCalls, 0);
  });
  test('accepts sqlite files larger than the JSON limit', () async {
    final bytes = padSqliteTo(
      await buildLearningContentSqlite(packs: [_pack('pack.sqlite')]),
      26 * 1024 * 1024,
    );
    contentGateway.result = PickedDeviceFile(
      fileName: 'dictionary.DB',
      bytes: bytes,
    );

    final content = await service.pickContent();

    expect(content, isNotNull);
    expect(content!.file.packs.single.id, 'pack.sqlite');
    expect(contentGateway.pickCalls, 1);
  });

  test('maps pre-read oversized picker failures to a format error', () async {
    contentGateway.pickError = LearningContentFileTooLargeException(
      fileName: 'huge.db',
      size: maxPickedLearningContentFileBytes + 1,
      maxBytes: maxPickedLearningContentFileBytes,
    );

    await expectLater(
      service.pickContent(),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('64 MiB'),
        ),
      ),
    );
    expect(contentGateway.pickCalls, 1);
    expect(gateway.shareCalls, 0);
  });
  test('rejects sqlite files over 64 MiB', () async {
    contentGateway.result = PickedDeviceFile(
      fileName: 'huge.sqlite',
      bytes: Uint8List(maxLearningSqliteBytes + 1),
    );

    await expectLater(
      service.pickContent(),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('64 MiB'),
        ),
      ),
    );
    expect(gateway.shareCalls, 0);
  });

  test('rejects unsupported extensions', () async {
    contentGateway.result = PickedDeviceFile(
      fileName: 'content.zip',
      bytes: Uint8List(0),
    );

    await expectLater(
      service.pickContent(),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.single.message,
          'message',
          contains('unsupported'),
        ),
      ),
    );
    expect(gateway.shareCalls, 0);
  });
  test('share content encodes a valid file and shares its bytes', () async {
    final bytes = await service.shareContent(
      packs: [_pack('pack.one'), _pack('pack.two')],
      now: _t0,
    );

    expect(gateway.shareCalls, 1);
    expect(gateway.sharedName, endsWith('.json'));
    expect(gateway.sharedBytes, bytes);
    final decoded = decodeLearningContent(utf8.decode(bytes));
    expect(decoded.packs.map((pack) => pack.id), ['pack.one', 'pack.two']);
    expect(decoded.exportedAt, _t0);
  });

  test(
    'share cancellation is surfaced without changing the encoded file',
    () async {
      gateway.shareError = const _ShareCancelled();

      await expectLater(
        service.shareContent(packs: [_pack('pack.one')], now: _t0),
        throwsA(isA<_ShareCancelled>()),
      );
      expect(gateway.shareCalls, 1);
    },
  );

  test('oversized picked content is rejected before JSON decoding', () async {
    contentGateway.result = PickedDeviceFile(
      fileName: 'content.json',
      bytes: Uint8List(maxLearningContentBytes + 1),
    );

    await expectLater(
      service.pickContent(),
      throwsA(
        isA<LearningFormatException>().having(
          (error) => error.errors.first.message,
          'message',
          contains('25 MiB'),
        ),
      ),
    );
  });
}

LearningPack _pack(String id, {LearningSourceMetadata? source}) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Pack $id',
    language: const LearningLanguage(code: 'en', name: 'English'),
    source: source,
    words: [
      LearningWord(
        id: '$id.word',
        headword: 'study',
        senseKey: 'learn',
        definitions: const ['学习'],
        forms: const [LearningForm(key: 'base', text: 'study', label: '原形')],
        questions: [
          LearningQuestion(
            id: '$id.question.general',
            wordId: '$id.word',
            type: LearningQuestionType.choice,
            stem: '“study”最接近哪个意思？',
            options: const ['学习', '旅行', '工作', '休息'],
            answers: const ['学习'],
          ),
          LearningQuestion(
            id: '$id.question.fill',
            wordId: '$id.word',
            type: LearningQuestionType.fillBlank,
            stem: 'I ___ English every day.',
            answers: const ['study'],
            formKey: 'base',
          ),
          LearningQuestion(
            id: '$id.question.dictation',
            wordId: '$id.word',
            type: LearningQuestionType.dictation,
            stem: 'Listen and type the word.',
            answers: const ['study'],
            formKey: 'base',
          ),
        ],
      ),
    ],
  );
}

PickedDeviceFile _picked(String name, String source) {
  return PickedDeviceFile(
    fileName: name,
    bytes: Uint8List.fromList(utf8.encode(source)),
  );
}

final class _ShareCancelled implements Exception {
  const _ShareCancelled();
}

final class _FakeDeviceFileGateway implements DeviceFileGateway {
  PickedDeviceFile? pickResult;
  Object? shareError;
  int pickJsonCalls = 0;
  int pickAudioCalls = 0;
  int shareCalls = 0;
  String? sharedName;
  Uint8List? sharedBytes;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async {
    pickAudioCalls++;
    return null;
  }

  @override
  Future<PickedDeviceFile?> pickJsonFile() async {
    pickJsonCalls++;
    return pickResult;
  }

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
    sharedName = fileName;
    sharedBytes = bytes;
    final error = shareError;
    if (error != null) {
      throw error;
    }
  }
}

final class _FakeLearningContentFileGateway
    implements LearningContentFileGateway {
  PickedDeviceFile? result;
  Object? pickError;
  int pickCalls = 0;

  @override
  Future<PickedDeviceFile?> pickLearningContentFile() async {
    pickCalls++;
    final error = pickError;
    if (error != null) throw error;
    return result;
  }
}
