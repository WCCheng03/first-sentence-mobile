import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

const _contentFormat = 'langrage.learning-content';
const _exportedAt = '2026-10-22T08:30:00Z';
const _maxContentBytes = 25 * 1024 * 1024;
const _validSha256 =
    '9f4475b0a1b2c3d4e5f60718293a4b5c6d7e8f901a2b3c4d5e6f708192a3b4c5';
const _uppercaseSha256 =
    '9F4475B0A1B2C3D4E5F60718293A4B5C6D7E8F901A2B3C4D5E6F708192A3B4C5';

final _validTwoPackJson = _jsonWithPacks([
  _packJson(
    id: 'pack.one',
    description: '日常英语',
    words: [
      _wordJson(
        id: 'one',
        reading: '/wan/',
        partOfSpeech: 'noun',
        definitions: const ['一'],
        examples: const [
          {'text': 'One example.', 'translation': '一个例子。'},
        ],
      ),
    ],
  ),
  _packJson(id: 'pack.two'),
]);

final LearningContentFile _bankFile = LearningContentFile(
  exportedAt: DateTime.utc(2026, 10, 22, 8, 30),
  packs: [
    LearningPack(
      id: 'pack.one',
      version: 1,
      title: 'Pack',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: [
        LearningWord(
          id: 'bank',
          headword: 'bank',
          senseKey: 'river-edge',
          definitions: const ['河岸'],
          forms: const [
            LearningForm(key: 'base', text: 'bank', label: '原形'),
            LearningForm(key: 'plural', text: 'banks', label: '复数'),
          ],
          questions: [
            LearningQuestion(
              id: 'bank.base.fill',
              wordId: 'bank',
              type: LearningQuestionType.fillBlank,
              stem: 'The river ___ is wide.',
              answers: const ['bank'],
              formKey: 'base',
            ),
            LearningQuestion(
              id: 'bank.base.dictation',
              wordId: 'bank',
              type: LearningQuestionType.dictation,
              stem: 'Listen and type the word.',
              answers: const ['bank'],
              formKey: 'base',
            ),
            LearningQuestion(
              id: 'bank.plural.fill',
              wordId: 'bank',
              type: LearningQuestionType.fillBlank,
              stem: 'The river ___ are wide.',
              answers: const ['banks'],
              formKey: 'plural',
            ),
            LearningQuestion(
              id: 'bank.plural.choice',
              wordId: 'bank',
              type: LearningQuestionType.choice,
              stem: 'Choose the plural form.',
              options: const ['banks', 'bank'],
              answers: const ['banks'],
              formKey: 'plural',
            ),
            LearningQuestion(
              id: 'bank.general',
              wordId: 'bank',
              type: LearningQuestionType.choice,
              stem: '“bank”在这里最接近哪个意思？',
              options: const ['河岸', '银行', '道路', '桥梁'],
              answers: const ['河岸'],
            ),
          ],
        ),
      ],
    ),
  ],
);
const _builtInSampleJson = '''
{
  "format": "langrage.learning-content",
  "schemaVersion": 4,
  "exportedAt": "2026-10-22T08:30:00Z",
  "packs": [
    {
      "id": "builtin.sample.en.a1",
      "version": 1,
      "title": "英语入门示例",
      "description": "内置示例词集",
      "source": {
        "kind": "builtin",
        "fileName": "sample_pack.json"
      },
      "language": {
        "code": "en",
        "name": "英语",
        "nativeName": "English"
      },
      "words": [
        {
          "id": "study",
          "headword": "study",
          "senseKey": "learn",
          "reading": "/ˈstʌdi/",
          "partOfSpeech": "verb",
          "definitions": ["学习", "研究"],
          "examples": [
            {
              "text": "I study English every day.",
              "translation": "我每天学习英语。"
            }
          ],
          "forms": [
            {
              "key": "base",
              "text": "study",
              "label": "原形"
            }
          ],
          "questions": [
            {
              "id": "study.choice.1",
              "type": "choice",
              "stem": "“study”在这里最接近哪个意思？",
              "options": ["学习", "旅行", "工作", "休息"],
              "answers": ["学习"],
              "explanation": "study 表示学习、研究。"
            },
            {
              "id": "study.fill.1",
              "type": "fill_blank",
              "stem": "I ___ English every day.",
              "answers": ["study"],
              "formKey": "base",
              "caseSensitive": false
            },
            {
              "id": "study.dictation.1",
              "type": "dictation",
              "stem": "听音频，输入你听到的单词。",
              "answers": ["study"],
              "formKey": "base"
            }
          ]
        }
      ]
    }
  ]
}
''';

final _v3BankJson = _jsonWithPacks([
  _packJson(
    words: [_wordJson(id: 'bank', headword: 'bank', senseKey: 'river-edge')],
  ),
], schemaVersion: 3);

void main() {
  test('working draft round-trips semantically invalid intermediate edits', () {
    final invalidDraftFile = _workingDraftWithNoQuestions();

    final encoded = encodeLearningContentWorkingDraft(invalidDraftFile);
    final decoded = decodeLearningContentWorkingDraft(encoded);

    expect(decoded.packs.single.words.single.questions, isEmpty);
    expect(
      () => decodeLearningContent(encoded),
      throwsA(isA<LearningFormatException>()),
    );
  });
  group('learning-content v4', () {
    test('decodes v3 content while ignoring its word domain', () {
      final decoded = decodeLearningContent(_v3BankJson);

      expect(decoded.schemaVersion, 3);
      expect(decoded.packs.single.words.single.headword, 'bank');
    });

    test('encodes v3 input as v4 without a word domain', () {
      final file = LearningContentFile(
        schemaVersion: 3,
        packs: _bankFile.packs,
      );

      expect(LearningContentFile.currentSchemaVersion, 4);
      expect(encodeLearningContent(file), isNot(contains('"domain"')));

      final decoded = decodeLearningContent(encodeLearningContent(file));
      expect(decoded.schemaVersion, 4);
      expect(decoded.packs.single.words.single.headword, 'bank');
    });

    test('allows an empty question list only for a single base form', () {
      final baseOnly = _jsonWithPacks([
        _packJson(words: [_wordJson(questions: const [])]),
      ]);
      expect(
        decodeLearningContent(baseOnly).packs.single.words.single.questions,
        isEmpty,
      );

      final multiForm = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              forms: const [
                {'key': 'base', 'text': 'study'},
                {'key': 'plural', 'text': 'studies'},
              ],
              questions: const [],
            ),
          ],
        ),
      ]);
      _expectFormatError(multiForm, 'packs[0].words[0].questions');
    });
  });

  group('decodeLearningContent', () {
    test('learning content v1 is rejected', () {
      final v1Json = _fileJson([_packJson()])..['schemaVersion'] = 1;

      expect(
        () => decodeLearningContent(jsonEncode(v1Json)),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('v2 content reports the schema version explicitly', () {
      final v2Json = _fileJson([_packJson()])..['schemaVersion'] = 2;

      _expectFormatError(jsonEncode(v2Json), 'schemaVersion');
      expect(
        () => decodeLearningContent(jsonEncode(v2Json)),
        throwsA(
          isA<LearningFormatException>().having(
            (error) => error.errors.single.message,
            'message',
            contains('Expected 3 or 4'),
          ),
        ),
      );
    });

    test('rejects pack-level tags', () {
      final fileJson = _fileJson([_packJson()]);
      final pack =
          (fileJson['packs']! as List<Object?>).single as Map<String, Object?>;
      pack['tags'] = const ['A1'];

      _expectFormatError(jsonEncode(fileJson), 'packs[0].tags');
    });

    test('v4 rejects a word-level domain', () {
      final withDomain = _fileJson([_packJson()]);
      final packs = withDomain['packs']! as List<Object?>;
      final pack = packs.single as Map<String, Object?>;
      final words = pack['words']! as List<Object?>;
      (words.single as Map<String, Object?>)['domain'] = '日常';

      _expectFormatError(jsonEncode(withDomain), 'packs[0].words[0].domain');
    });

    test('normalizes searchable and display content', () {
      final decoded = decodeLearningContent(
        jsonEncode(
          _fileJson([
            _packJson(
              words: [
                _wordJson(
                  headword: '  Study   Skills ',
                  senseKey: 'river-edge',
                  forms: const [
                    {'key': 'Base', 'text': ' study   skills '},
                    {'key': 'plural', 'text': 'study skills', 'label': ' 复数 '},
                  ],
                  questions: [
                    _questionJson(id: 'q.general'),
                    _questionJson(
                      id: 'q.base.fill',
                      type: 'fill_blank',
                      stem: 'I ___ study skills.',
                      answers: const ['study'],
                      formKey: 'base',
                    ),
                    _questionJson(
                      id: 'q.base.dictation',
                      type: 'dictation',
                      stem: 'Listen and type.',
                      answers: const ['study'],
                      formKey: 'base',
                    ),
                    _questionJson(
                      id: 'q.plural.fill',
                      type: 'fill_blank',
                      stem: 'She has good ___ .',
                      answers: const ['study skills'],
                      formKey: 'plural',
                    ),
                    _questionJson(
                      id: 'q.plural.choice',
                      type: 'choice',
                      stem: 'Choose the plural form.',
                      options: const ['study skills', 'study skill'],
                      answers: const ['study skills'],
                      formKey: 'plural',
                    ),
                  ],
                  definitions: const [' 学习 ', '学习', ' 研究 '],
                  examples: const [
                    {'text': '  I   study. ', 'translation': ' 我学习。 '},
                    {'text': 'I study.', 'translation': '我学习。'},
                  ],
                ),
              ],
            ),
          ]),
        ),
      );

      final pack = decoded.packs.single;
      final word = pack.words.single;
      expect(pack.language.code, 'en');
      expect(word.headword, 'Study Skills');
      expect(word.senseKey, 'river-edge');
      expect(word.forms.map((form) => form.key), ['base', 'plural']);
      expect(word.forms.first.text, 'study skills');
      expect(word.forms.last.label, '复数');
      expect(word.definitions, ['学习', '研究']);
      expect(word.examples, hasLength(1));
      expect(word.examples.single.text, 'I study.');
      expect(word.examples.single.translation, '我学习。');
    });

    test('rejects the whole file when one word has no questions', () {
      final file = _jsonWithPacks([
        _packJson(
          id: 'pack.one',
          words: [
            _wordJson(
              id: 'one',
              forms: const [
                {'key': 'base', 'text': 'study'},
                {'key': 'plural', 'text': 'studies'},
              ],
              questions: const [],
            ),
          ],
        ),
        _packJson(id: 'pack.two'),
      ]);

      _expectFormatError(file, 'packs[0].words[0].questions');
    });

    test('decodes multiple packs and preserves optional content', () {
      final decoded = decodeLearningContent(_validTwoPackJson);

      expect(decoded.packs, hasLength(2));
      expect(
        decoded.packs.first.words.first.questions.first.type,
        LearningQuestionType.choice,
      );
      expect(decoded.packs.first.description, '日常英语');
      expect(decoded.packs.first.words.first.reading, '/wan/');
      expect(
        decoded.packs.first.words.first.examples.single.text,
        'One example.',
      );
      expect(
        decoded.packs.first.words.first.examples.single.translation,
        '一个例子。',
      );
      expect(decoded.exportedAt, DateTime.utc(2026, 10, 22, 8, 30));
      expect(decoded.packs.first.contentHash, isNotEmpty);
    });

    test('encodes a decoded file that decodes to the same content', () {
      final decoded = decodeLearningContent(_validTwoPackJson);
      final encoded = encodeLearningContent(decoded);
      final roundTripped = decodeLearningContent(encoded);

      expect(roundTripped.packs, hasLength(2));
      expect(
        roundTripped.packs.first.words.first.questions.first.type,
        LearningQuestionType.choice,
      );
      expect(
        roundTripped.packs.first.contentHash,
        decoded.packs.first.contentHash,
      );
      final json = jsonDecode(encoded) as Map<String, dynamic>;
      expect(json.keys, ['format', 'schemaVersion', 'exportedAt', 'packs']);
      expect(json['format'], _contentFormat);
      expect(json['schemaVersion'], 4);
    });

    test('stable content hash ignores map key insertion order', () {
      final packA = decodeLearningContent(
        _jsonWithPacks([_packJson(id: 'pack.hash')]),
      ).packs.single;
      final packB = decodeLearningContent(_jsonWithPacks([_reorderedPack()]))
          .packs
          .single;

      expect(computeContentHash(packA), computeContentHash(packB));
      expect(computeContentHash(packA), matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('rejects unknown fields at every level', () {
      final fileJson = _fileJson([_packJson()]);
      final pack = (fileJson['packs']! as List<Object?>).first;
      final word = (pack as Map<String, Object?>)['words']! as List<Object?>;
      final question =
          ((word.first as Map<String, Object?>)['questions']! as List<Object?>)
                  .first
              as Map<String, Object?>;
      question['unexpected'] = true;

      _expectFormatError(
        jsonEncode(fileJson),
        'packs[0].words[0].questions[0].unexpected',
      );
    });

    test('rejects unknown question types', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(questions: [_questionJson(type: 'open_text')]),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].questions[0].type');
    });

    test('rejects a choice answer that is not one of its options', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(options: const ['A', 'B'], answers: const ['C']),
              ],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].questions[0].answers');
    });

    test('rejects a fill_blank question without a three-underscore blank', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(
                  type: 'fill_blank',
                  stem: 'I study English every day.',
                  answers: const ['study'],
                ),
              ],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].questions[0].stem');
    });

    test('rejects empty answers', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(type: 'dictation', answers: const ['   ']),
              ],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].questions[0].answers');
    });

    test('rejects duplicate pack IDs', () {
      final file = _jsonWithPacks([
        _packJson(id: 'duplicate'),
        _packJson(id: 'duplicate'),
      ]);

      _expectFormatError(file, 'packs[1].id');
    });

    test('rejects duplicate word IDs within one pack', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(id: 'duplicate'),
            _wordJson(id: 'duplicate'),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[1].id');
    });

    test('rejects duplicate question IDs within one pack', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(id: 'one'),
            _wordJson(
              id: 'two',
              questions: [_questionJson(id: 'one.choice')],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[1].questions[0].id');
    });

    test('accepts all supported question types', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(id: 'q.choice'),
                _questionJson(
                  id: 'q.fill',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.dictation',
                  type: 'dictation',
                  stem: 'Listen and type.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
              ],
            ),
          ],
        ),
      ]);

      final questions = decodeLearningContent(file)
          .packs
          .single
          .words
          .single
          .questions;
      expect(questions.map((question) => question.type), [
        LearningQuestionType.choice,
        LearningQuestionType.fillBlank,
        LearningQuestionType.dictation,
      ]);
      expect(questions[2].wordId, 'word.one');
      expect(questions[1].formKey, 'base');
    });

    test('accepts exactly 25 MiB and rejects one byte over', () {
      final baseBytes = utf8.encode(_validTwoPackJson).length;
      final exactPadding = List.filled(
        _maxContentBytes - baseBytes,
        ' ',
      ).join();
      expect(
        decodeLearningContent('$_validTwoPackJson$exactPadding').packs,
        hasLength(2),
      );

      _expectFormatError('$_validTwoPackJson$exactPadding ', r'$');
    });

    test('rejects a file over the pack count limit', () {
      final file = _jsonWithPacks(
        List.generate(101, (index) => _packJson(id: 'pack.$index')),
      );

      _expectFormatError(file, 'packs');
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('rejects a file over the word count limit', () {
      final file = _jsonWithPacks([
        _packJson(
          words: List.generate(10001, (index) => _wordJson(id: 'word.$index')),
        ),
      ]);

      _expectFormatError(file, 'packs[*].words');
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('rejects a file over the question count limit', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: List.generate(
                100001,
                (index) => _questionJson(id: 'q.$index'),
              ),
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[*].words[*].questions');
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('decodes content over limits when enforcement is disabled', () {
      final file = _jsonWithPacks([
        _packJson(
          words: List.generate(10001, (index) => _wordJson(id: 'word.$index')),
        ),
      ]);

      final content = decodeLearningContent(file, enforceLibraryLimits: false);

      expect(content.packs.single.words, hasLength(10001));
    }, timeout: const Timeout(Duration(minutes: 1)));
  });

  group('content structure', () {
    test('v4 round trip keeps senseKey forms and formKey', () {
      final decoded = decodeLearningContent(encodeLearningContent(_bankFile));
      expect(decoded.schemaVersion, 4);
      expect(decoded.packs.single.words.single.senseKey, 'river-edge');
      expect(decoded.packs.single.words.single.forms.first.key, 'base');
      expect(decoded.packs.single.words.single.questions.first.formKey, 'base');
    });

    test('tags and v2 are rejected', () {
      final contentWithTags = jsonDecode(
        _jsonWithPacks([
          _packJson(words: [_wordJson()]),
        ]),
      ) as Map<String, Object?>;
      final taggedPack =
          (contentWithTags['packs']! as List<Object?>).single
              as Map<String, Object?>;
      final taggedWords = taggedPack['words']! as List<Object?>;
      (taggedWords.single as Map<String, Object?>)['tags'] = const ['A1'];

      _expectFormatError(jsonEncode(contentWithTags), 'packs[0].words[0].tags');

      final v2Content = _fileJson([_packJson()])..['schemaVersion'] = 2;
      expect(
        () => decodeLearningContent(jsonEncode(v2Content)),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('each form requires two distinct playable questions', () {
      final oneQuestionForBase = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(id: 'q.general'),
                _questionJson(
                  id: 'q.base.fill',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
              ],
            ),
          ],
        ),
      ]);
      expect(
        () => decodeLearningContent(oneQuestionForBase),
        throwsA(isA<LearningFormatException>()),
      );

      final twoIdenticalBaseQuestions = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(id: 'q.general'),
                _questionJson(
                  id: 'q.base.one',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.base.two',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
              ],
            ),
          ],
        ),
      ]);
      expect(
        () => decodeLearningContent(twoIdenticalBaseQuestions),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('forms and general questions are structurally strict', () {
      final missingBaseForm = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              headword: 'go',
              forms: const [
                {'key': 'past', 'text': 'went', 'label': '过去式'},
              ],
              questions: [
                _questionJson(id: 'q.general'),
                _questionJson(
                  id: 'q.past.fill',
                  type: 'fill_blank',
                  stem: 'They ___ home.',
                  answers: const ['went'],
                  formKey: 'past',
                ),
                _questionJson(
                  id: 'q.past.dictation',
                  type: 'dictation',
                  stem: 'Listen and type.',
                  answers: const ['went'],
                  formKey: 'past',
                ),
              ],
            ),
          ],
        ),
      ]);
      _expectFormatError(missingBaseForm, 'packs[0].words[0].forms');

      final danglingFormKey = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(id: 'q.general'),
                _questionJson(
                  id: 'q.base.fill',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.base.dictation',
                  type: 'dictation',
                  stem: 'Listen and type.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.plural.fill',
                  type: 'fill_blank',
                  stem: 'They ___ English.',
                  answers: const ['studies'],
                  formKey: 'plural',
                ),
              ],
            ),
          ],
        ),
      ]);
      _expectFormatError(
        danglingFormKey,
        'packs[0].words[0].questions[3].formKey',
      );

      final noGeneralQuestion = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [
                _questionJson(
                  id: 'q.base.fill',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.base.dictation',
                  type: 'dictation',
                  stem: 'Listen and type.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
              ],
            ),
          ],
        ),
      ]);
      _expectFormatError(noGeneralQuestion, 'packs[0].words[0].questions');
    });

    test('the base form text must match the headword', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              headword: 'study',
              forms: const [
                {'key': 'base', 'text': 'studies'},
              ],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].forms');
    });

    test('senseKey and forms are required', () {
      final missingSenseKey = _fileJson([_packJson()]);
      final sensePack =
          (missingSenseKey['packs']! as List<Object?>).single
              as Map<String, Object?>;
      final senseWords = sensePack['words']! as List<Object?>;
      (senseWords.single as Map<String, Object?>).remove('senseKey');

      _expectFormatError(
        jsonEncode(missingSenseKey),
        'packs[0].words[0].senseKey',
      );

      final missingForms = _fileJson([_packJson()]);
      final formsPack =
          (missingForms['packs']! as List<Object?>).single
              as Map<String, Object?>;
      final formsWords = formsPack['words']! as List<Object?>;
      (formsWords.single as Map<String, Object?>).remove('forms');

      _expectFormatError(jsonEncode(missingForms), 'packs[0].words[0].forms');
    });

    test('accepts valid ASCII senseKey slugs', () {
      for (final senseKey in [
        'river-edge',
        'financial.institution',
        'past_participle',
        'a',
        '0sense',
        'a' * 64,
      ]) {
        final decoded = decodeLearningContent(
          jsonEncode(
            _fileJson([
              _packJson(words: [_wordJson(senseKey: senseKey)]),
            ]),
          ),
        );
        expect(decoded.packs.single.words.single.senseKey, senseKey);
      }
    });

    test('rejects senseKey values outside the ASCII slug contract', () {
      for (final senseKey in [
        '',
        '   ',
        'River-Edge',
        '中文义项',
        'river edge',
        'river!',
        'a' * 65,
      ]) {
        _expectFormatError(
          jsonEncode(
            _fileJson([
              _packJson(words: [_wordJson(senseKey: senseKey)]),
            ]),
          ),
          'packs[0].words[0].senseKey',
        );
      }
    });

    test('form keys follow the form-key contract', () {
      final decoded = decodeLearningContent(
        jsonEncode(
          _fileJson([
            _packJson(
              words: [
                _wordJson(
                  forms: const [
                    {'key': ' base ', 'text': 'study'},
                    {'key': 'past_participle', 'text': 'studied'},
                  ],
                  questions: [
                    _questionJson(id: 'q.general'),
                    _questionJson(
                      id: 'q.base.fill',
                      type: 'fill_blank',
                      stem: 'I ___ English.',
                      answers: const ['study'],
                      formKey: 'BASE',
                    ),
                    _questionJson(
                      id: 'q.base.dictation',
                      type: 'dictation',
                      stem: 'Listen and type.',
                      answers: const ['study'],
                      formKey: 'base',
                    ),
                    _questionJson(
                      id: 'q.past.fill',
                      type: 'fill_blank',
                      stem: 'I have ___ English.',
                      answers: const ['studied'],
                      formKey: 'past_participle',
                    ),
                    _questionJson(
                      id: 'q.past.choice',
                      type: 'choice',
                      stem: 'Choose the past participle.',
                      options: const ['studied', 'study'],
                      answers: const ['studied'],
                      formKey: 'past_participle',
                    ),
                  ],
                ),
              ],
            ),
          ]),
        ),
      );

      final word = decoded.packs.single.words.single;
      expect(word.forms.map((form) => form.key), ['base', 'past_participle']);
      expect(word.questions.first.formKey, isNull);
      expect(word.questions[1].formKey, 'base');
      expect(word.questions.last.formKey, 'past_participle');
    });

    test('rejects form keys outside the form-key contract', () {
      for (final key in [
        'past-tense',
        'past.tense',
        'past tense',
        '1st',
        'a' * 33,
      ]) {
        _expectFormatError(
          jsonEncode(
            _fileJson([
              _packJson(
                words: [
                  _wordJson(
                    forms: [
                      {'key': 'base', 'text': 'study'},
                      {'key': key, 'text': 'study'},
                    ],
                  ),
                ],
              ),
            ]),
          ),
          'packs[0].words[0].forms[1].key',
        );
      }
    });

    test('rejects a question formKey outside the form-key contract', () {
      _expectFormatError(
        jsonEncode(
          _fileJson([
            _packJson(
              words: [
                _wordJson(
                  questions: [
                    _questionJson(id: 'q.general'),
                    _questionJson(
                      id: 'q.base.fill',
                      type: 'fill_blank',
                      stem: 'I ___ English.',
                      answers: const ['study'],
                      formKey: 'past-tense',
                    ),
                    _questionJson(
                      id: 'q.base.dictation',
                      type: 'dictation',
                      stem: 'Listen and type.',
                      answers: const ['study'],
                      formKey: 'base',
                    ),
                  ],
                ),
              ],
            ),
          ]),
        ),
        'packs[0].words[0].questions[1].formKey',
      );
    });

    test('form keys are unique after normalization', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              forms: const [
                {'key': 'base', 'text': 'study'},
                {'key': 'BASE', 'text': 'study'},
              ],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].forms[1].key');
    });

    test('question formKeys reference forms case-insensitively', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              forms: const [
                {'key': 'Base', 'text': 'study'},
              ],
              questions: [
                _questionJson(id: 'q.general'),
                _questionJson(
                  id: 'q.base.fill',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.base.dictation',
                  type: 'dictation',
                  stem: 'Listen and type.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
              ],
            ),
          ],
        ),
      ]);

      final word = decodeLearningContent(file).packs.single.words.single;
      expect(word.forms.single.key, 'base');
      expect(word.questions.first.formKey, isNull);
      expect(word.questions[1].formKey, 'base');
    });

    test('an explicitly empty formKey is invalid', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              questions: [_questionJson(id: 'q.general', formKey: '   ')],
            ),
          ],
        ),
      ]);

      _expectFormatError(file, 'packs[0].words[0].questions[0].formKey');
    });

    test('a form without questions is rejected', () {
      final file = _jsonWithPacks([
        _packJson(
          words: [
            _wordJson(
              forms: const [
                {'key': 'base', 'text': 'study'},
                {'key': 'plural', 'text': 'studies'},
              ],
              questions: [
                _questionJson(id: 'q.general'),
                _questionJson(
                  id: 'q.base.fill',
                  type: 'fill_blank',
                  stem: 'I ___ English.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
                _questionJson(
                  id: 'q.base.dictation',
                  type: 'dictation',
                  stem: 'Listen and type.',
                  answers: const ['study'],
                  formKey: 'base',
                ),
              ],
            ),
          ],
        ),
      ]);

      expect(
        () => decodeLearningContent(file),
        throwsA(
          isA<LearningFormatException>().having(
            (error) => error.errors.single.message,
            'message',
            contains('plural'),
          ),
        ),
      );
    });
  });

  group('pack source metadata', () {
    test('round trips an optional source object', () {
      final file = _jsonWithPacks([
        _packJson(
          source: const {
            'kind': 'textbook',
            'fileName': 'travel-english.pdf',
            'sha256': _validSha256,
            'pageCount': 42,
          },
        ),
      ]);

      final source = decodeLearningContent(file).packs.single.source;
      expect(source, isNotNull);
      expect(source!.kind, 'textbook');
      expect(source.fileName, 'travel-english.pdf');
      expect(source.sha256, _validSha256);
      expect(source.pageCount, 42);

      final encoded = encodeLearningContent(decodeLearningContent(file));
      expect(
        decodeLearningContent(encoded).packs.single.source!.sha256,
        _validSha256,
      );
    });

    test('source is optional and only kind is required', () {
      final decoded = decodeLearningContent(_validTwoPackJson);

      expect(decoded.packs.every((pack) => pack.source == null), isTrue);

      final kindOnly = _jsonWithPacks([
        _packJson(source: const {'kind': 'manual'}),
      ]);
      expect(
        decodeLearningContent(kindOnly).packs.single.source!.kind,
        'manual',
      );
    });

    test('rejects an invalid sha256', () {
      for (final sha256 in const [
        '9F4475B0A1B2C3D4E5F60718293A4B5C6D7E8F901A2B3C4D5E6F708192A3B4C5',
        '9f4475b0a1b2c3d4e5f60718293a4b5c6d7e8f901a2b3c4d5e6f708192a3b4c',
        '9f4475b0a1b2c3d4e5f60718293a4b5c6d7e8f901a2b3c4d5e6f708192a3b4c5d',
        '',
      ]) {
        final file = _jsonWithPacks([
          _packJson(source: {'kind': 'manual', 'sha256': sha256}),
        ]);

        _expectFormatError(file, 'packs[0].source.sha256');
      }
    });

    test('rejects unknown source fields and bad page counts', () {
      final unknownField = _jsonWithPacks([
        _packJson(source: const {'kind': 'manual', 'origin': 'web'}),
      ]);

      _expectFormatError(unknownField, 'packs[0].source.origin');

      final badPageCount = _jsonWithPacks([
        _packJson(source: const {'kind': 'manual', 'pageCount': 0}),
      ]);

      _expectFormatError(badPageCount, 'packs[0].source.pageCount');
    });
  });

  group('learning-content JSON Schema', () {
    test(
      'validates the built-in sample and rejects missing questions',
      () async {
        final rawSchema = jsonDecode(
          await File('docs/schemas/learning-content.schema.json')
              .readAsString(),
        );
        final schema = JsonSchema.create(rawSchema);

        expect(schema.validate(jsonDecode(_builtInSampleJson)).isValid, isTrue);

        final v1 = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        v1['schemaVersion'] = 1;
        expect(schema.validate(v1).isValid, isFalse);

        final withDomain =
            jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final domainPacks = withDomain['packs']! as List<Object?>;
        final domainWord =
            (((domainPacks.single as Map<String, Object?>)['words']!)
                        as List<Object?>)
                    .single
                as Map<String, Object?>;
        domainWord['domain'] = '日常';
        expect(schema.validate(withDomain).isValid, isFalse);

        final invalid = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final packs = invalid['packs']! as List<Object?>;
        final pack = packs.single as Map<String, Object?>;
        final words = pack['words']! as List<Object?>;
        final word = words.single as Map<String, Object?>;
        word.remove('questions');

        expect(schema.validate(invalid).isValid, isFalse);

        final emptyQuestions =
            jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final emptyPacks = emptyQuestions['packs']! as List<Object?>;
        final emptyWord =
            ((emptyPacks.single as Map<String, Object?>)['words']!
                        as List<Object?>)
                    .single
                as Map<String, Object?>;
        emptyWord['questions'] = <Object?>[];
        expect(schema.validate(emptyQuestions).isValid, isTrue);
      },
    );

    test(
      'rejects v2 words without senseKey or forms and rejects tags',
      () async {
        final rawSchema = jsonDecode(
          await File('docs/schemas/learning-content.schema.json')
              .readAsString(),
        );
        final schema = JsonSchema.create(rawSchema);

        Map<String, Object?> sampleWithWord(
          void Function(Map<String, Object?>) mutate,
        ) {
          final copy = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
          final pack =
              (copy['packs']! as List<Object?>).single as Map<String, Object?>;
          final word =
              (pack['words']! as List<Object?>).single as Map<String, Object?>;
          mutate(word);
          return copy;
        }

        expect(
          schema
              .validate(sampleWithWord((word) => word.remove('senseKey')))
              .isValid,
          isFalse,
        );
        expect(
          schema
              .validate(sampleWithWord((word) => word.remove('forms')))
              .isValid,
          isFalse,
        );
        expect(
          schema
              .validate(
                sampleWithWord((word) {
                  word.remove('base');
                  (word['forms']! as List<Object?>).clear();
                }),
              )
              .isValid,
          isFalse,
        );
        expect(
          schema
              .validate(sampleWithWord((word) => word['tags'] = const ['A1']))
              .isValid,
          isFalse,
        );
      },
    );

    test('validates pack source objects', () async {
      final rawSchema = jsonDecode(
        await File('docs/schemas/learning-content.schema.json').readAsString(),
      );
      final schema = JsonSchema.create(rawSchema);

      Map<String, Object?> sampleWithSource(Map<String, Object?> source) {
        final copy = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final pack =
            (copy['packs']! as List<Object?>).single as Map<String, Object?>;
        pack['source'] = source;
        return copy;
      }

      expect(
        schema
            .validate(
              sampleWithSource(const {
                'kind': 'textbook',
                'fileName': 'travel-english.pdf',
                'sha256': _validSha256,
                'pageCount': 42,
              }),
            )
            .isValid,
        isTrue,
      );
      expect(
        schema
            .validate(
              sampleWithSource(const {
                'kind': 'textbook',
                'sha256': _uppercaseSha256,
              }),
            )
            .isValid,
        isFalse,
      );
      expect(
        schema
            .validate(sampleWithSource(const {'fileName': 'no-kind.pdf'}))
            .isValid,
        isFalse,
      );
    });

    test('accepts an optional question formKey', () async {
      final rawSchema = jsonDecode(
        await File('docs/schemas/learning-content.schema.json').readAsString(),
      );
      final schema = JsonSchema.create(rawSchema);

      Map<String, Object?> sampleWithFormKey(String formKey) {
        final copy = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final pack =
            (copy['packs']! as List<Object?>).single as Map<String, Object?>;
        final word =
            (pack['words']! as List<Object?>).single as Map<String, Object?>;
        final question =
            (word['questions']! as List<Object?>).first as Map<String, Object?>;
        question['formKey'] = formKey;
        return copy;
      }

      expect(schema.validate(sampleWithFormKey('base')).isValid, isTrue);
      expect(schema.validate(sampleWithFormKey('past tense')).isValid, isFalse);
    });

    test('encodes the ASCII senseKey and form-key patterns', () async {
      final rawSchema = jsonDecode(
        await File('docs/schemas/learning-content.schema.json').readAsString(),
      );
      final schema = JsonSchema.create(rawSchema);

      Map<String, Object?> sampleWithSenseKey(String senseKey) {
        final copy = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final pack =
            (copy['packs']! as List<Object?>).single as Map<String, Object?>;
        final word =
            (pack['words']! as List<Object?>).single as Map<String, Object?>;
        word['senseKey'] = senseKey;
        return copy;
      }

      expect(schema.validate(sampleWithSenseKey('river-edge')).isValid, isTrue);
      expect(schema.validate(sampleWithSenseKey('sense.2')).isValid, isTrue);
      expect(
        schema.validate(sampleWithSenseKey('River-Edge')).isValid,
        isFalse,
      );
      expect(schema.validate(sampleWithSenseKey('中文')).isValid, isFalse);
      expect(
        schema.validate(sampleWithSenseKey('river edge')).isValid,
        isFalse,
      );
      expect(schema.validate(sampleWithSenseKey('a' * 65)).isValid, isFalse);

      Map<String, Object?> sampleWithFormKey(String formKey) {
        final copy = jsonDecode(_builtInSampleJson) as Map<String, Object?>;
        final pack =
            (copy['packs']! as List<Object?>).single as Map<String, Object?>;
        final word =
            (pack['words']! as List<Object?>).single as Map<String, Object?>;
        final question =
            (word['questions']! as List<Object?>).first as Map<String, Object?>;
        question['formKey'] = formKey;
        return copy;
      }

      expect(
        schema.validate(sampleWithFormKey('past_participle')).isValid,
        isTrue,
      );
      expect(schema.validate(sampleWithFormKey('past-tense')).isValid, isFalse);
      expect(schema.validate(sampleWithFormKey('Base')).isValid, isFalse);
      expect(schema.validate(sampleWithFormKey('a' * 33)).isValid, isFalse);
    });
  });
}

LearningContentFile _workingDraftWithNoQuestions() {
  final source = _bankFile.packs.single;
  final word = source.words.single;
  return LearningContentFile(
    exportedAt: _bankFile.exportedAt,
    packs: [
      LearningPack(
        id: source.id,
        version: source.version,
        title: source.title,
        description: source.description,
        language: source.language,
        source: source.source,
        words: [
          LearningWord(
            id: word.id,
            headword: word.headword,
            reading: word.reading,
            partOfSpeech: word.partOfSpeech,
            definitions: word.definitions,
            examples: word.examples,
            senseKey: word.senseKey,
            forms: word.forms,
            questions: const [],
          ),
        ],
      ),
    ],
  );
}

void _expectFormatError(String source, String path) {
  expect(
    () => decodeLearningContent(source),
    throwsA(
      isA<LearningFormatException>().having(
        (error) => error.errors.first.path,
        'path',
        path,
      ),
    ),
  );
}

Map<String, Object?> _fileJson(
  List<Map<String, Object?>> packs, {
  int schemaVersion = 4,
}) => {
  'format': _contentFormat,
  'schemaVersion': schemaVersion,
  'exportedAt': _exportedAt,
  'packs': packs,
};

String _jsonWithPacks(
  List<Map<String, Object?>> packs, {
  int schemaVersion = 4,
}) => jsonEncode(_fileJson(packs, schemaVersion: schemaVersion));

Map<String, Object?> _packJson({
  String id = 'pack.one',
  String title = 'Pack',
  String? description,
  Map<String, Object?>? source,
  List<Map<String, Object?>>? words,
}) => {
  'id': id,
  'version': 1,
  'title': title,
  if (description != null) 'description': description,
  'language': {'code': 'en', 'name': 'English', 'nativeName': 'English'},
  if (source != null) 'source': source,
  'words': words ?? [_wordJson()],
};

Map<String, Object?> _wordJson({
  String id = 'word.one',
  String headword = 'study',
  String senseKey = 'study',
  String? reading,
  String? partOfSpeech,
  List<String>? definitions,
  List<Map<String, Object?>>? examples,
  List<Map<String, Object?>>? forms,
  List<Map<String, Object?>>? questions,
}) => {
  'id': id,
  'headword': headword,
  if (reading != null) 'reading': reading,
  if (partOfSpeech != null) 'partOfSpeech': partOfSpeech,
  'definitions': definitions ?? const ['学习'],
  if (examples != null) 'examples': examples,
  'senseKey': senseKey,
  'forms':
      forms ??
      [
        {'key': 'base', 'text': headword},
      ],
  'questions':
      questions ??
      [
        _questionJson(id: '$id.choice'),
        _questionJson(
          id: '$id.fill',
          type: 'fill_blank',
          stem: 'I ___ English.',
          answers: const ['study'],
          formKey: 'base',
        ),
        _questionJson(
          id: '$id.dictation',
          type: 'dictation',
          stem: 'Listen and type the word.',
          answers: const ['study'],
          formKey: 'base',
        ),
      ],
};

Map<String, Object?> _questionJson({
  String id = 'study.choice.1',
  String type = 'choice',
  String stem = 'Which meaning matches?',
  List<String> options = const ['A', 'B'],
  List<String> answers = const ['A'],
  String? explanation,
  bool? caseSensitive,
  String? formKey,
}) => {
  'id': id,
  'type': type,
  'stem': stem,
  if (type == 'choice') 'options': options,
  'answers': answers,
  if (explanation != null) 'explanation': explanation,
  if (caseSensitive != null) 'caseSensitive': caseSensitive,
  if (formKey != null) 'formKey': formKey,
};

Map<String, Object?> _reorderedPack() => {
  'words': [
    {
      'questions': [
        {
          'answers': ['A'],
          'options': ['A', 'B'],
          'stem': 'Which meaning matches?',
          'type': 'choice',
          'id': 'word.one.choice',
        },
        {
          'formKey': 'base',
          'answers': ['study'],
          'stem': 'I ___ English.',
          'type': 'fill_blank',
          'id': 'word.one.fill',
        },
        {
          'formKey': 'base',
          'answers': ['study'],
          'stem': 'Listen and type the word.',
          'type': 'dictation',
          'id': 'word.one.dictation',
        },
      ],
      'definitions': ['学习'],
      'headword': 'study',
      'senseKey': 'study',
      'forms': [
        {'text': 'study', 'key': 'base'},
      ],
      'id': 'word.one',
    },
  ],
  'language': {'nativeName': 'English', 'name': 'English', 'code': 'en'},
  'title': 'Pack',
  'version': 1,
  'id': 'pack.hash',
};
