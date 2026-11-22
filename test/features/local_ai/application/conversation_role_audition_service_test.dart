import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/conversation_role_audition_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_tts_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/mimo_exception.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

const _role = ConversationRoleSnapshot(
  roleId: 'role-1',
  name: 'Mia',
  tagline: '在伦敦读设计的学生',
  directorPrompt: '保持同龄室友的自然口吻，句子短，情绪有层次。',
  templateId: 'peer_roommate',
  revision: 1,
);

const _voice = VoiceSnapshot(
  profileName: 'Mia 的声音',
  sourceKind: VoiceSourceKind.presetCopy,
  presetVoiceId: 'Mia',
);

const _designVoice = VoiceSnapshot(
  profileName: 'Mia 的设计音色',
  sourceKind: VoiceSourceKind.design,
  designPrompt: '二十岁出头，音色自然松弛，像刚下课的年轻人。',
);

final class _TtsCall {
  const _TtsCall({
    required this.apiKey,
    required this.voice,
    required this.text,
    required this.directorPrompt,
    required this.cloneSampleBase64,
    required this.cancelToken,
  });

  final String apiKey;
  final VoiceSnapshot voice;
  final String text;
  final String directorPrompt;
  final String? cloneSampleBase64;
  final CancelToken? cancelToken;
}

final class _RecordingTts implements TtsSynthesizer {
  _RecordingTts(this.responses);

  final List<Object> responses;
  final List<_TtsCall> calls = <_TtsCall>[];

  @override
  Future<Uint8List> synthesize({
    required String apiKey,
    required VoiceSnapshot voice,
    required String text,
    required String directorPrompt,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    calls.add(
      _TtsCall(
        apiKey: apiKey,
        voice: voice,
        text: text,
        directorPrompt: directorPrompt,
        cloneSampleBase64: cloneSampleBase64,
        cancelToken: cancelToken,
      ),
    );
    final index = calls.length - 1;
    if (index >= responses.length) {
      throw StateError('no fake TTS response at index $index');
    }
    final response = responses[index];
    if (response is Uint8List) {
      return response;
    }
    if (response is Exception) {
      throw response;
    }
    throw StateError('unsupported fake TTS response: ${response.runtimeType}');
  }
}

final class _AuditionFixture {
  _AuditionFixture({
    required this.root,
    required this.db,
    required this.files,
    required this.assets,
    required this.keyStore,
  });

  static Future<_AuditionFixture> create({
    String? voiceApiKey = 'voice-key',
  }) async {
    final root = await Directory.systemTemp.createTemp('role-audition-');
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final secure = MemorySecureValueStore();
    final keyStore = MimoKeyStore(secure);
    if (voiceApiKey != null) {
      await keyStore.write(SpaceId.guest(), voiceApiKey);
    }
    return _AuditionFixture(
      root: root,
      db: db,
      files: files,
      assets: VoiceAssetRepository(db, files),
      keyStore: keyStore,
    );
  }

  final Directory root;
  final app_db.AppDatabase db;
  final LocalAiFileStore files;
  final VoiceAssetRepository assets;
  final MimoKeyStore keyStore;

  ConversationRoleAuditionService service(LlmClient llm, TtsSynthesizer tts) {
    return ConversationRoleAuditionService(
      llm: llm,
      tts: tts,
      assets: assets,
      voiceKeys: keyStore,
    );
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}

void main() {
  late _AuditionFixture fixture;

  setUp(() async {
    fixture = await _AuditionFixture.create();
  });

  tearDown(() async {
    await fixture.close();
  });

  test(
    'audition keeps display and speech text separate and never persists a chat',
    () async {
      final llm = RecordingLlmClient('[表演:低声]Oof. [表演:轻笑]Tell me more.');
      final tts = _RecordingTts(<Object>[
        Uint8List.fromList(<int>[1, 2, 3]),
        Uint8List.fromList(<int>[4, 5, 6]),
      ]);
      final cancelToken = CancelToken();

      final result = await fixture
          .service(llm, tts)
          .run(
            space: SpaceId.guest(),
            role: _role,
            voice: _voice,
            userText: '试着和我聊聊伦敦。',
            cancelToken: cancelToken,
          );

      expect(result.segments, hasLength(2));
      expect(result.segments[0].displayText, 'Oof.');
      expect(result.segments[0].speechText, '[低声]Oof.');
      expect(result.segments[0].audioBytes, <int>[1, 2, 3]);
      expect(result.segments[1].displayText, 'Tell me more.');
      expect(result.segments[1].speechText, '[轻笑]Tell me more.');
      expect(result.segments[1].audioBytes, <int>[4, 5, 6]);
      expect(
        result.segments.map((segment) => segment.displayText).join(' '),
        isNot(contains('[表演:')),
      );

      expect(llm.calls, 1);
      expect(llm.lastSpace, SpaceId.guest());
      expect(llm.lastMessages, hasLength(3));
      expect(llm.lastMessages[1].content, contains(_role.directorPrompt));
      expect(llm.lastMessages[2].content, '试着和我聊聊伦敦。');
      expect(llm.lastCancelToken, same(cancelToken));

      expect(tts.calls, hasLength(2));
      expect(tts.calls[0].apiKey, 'voice-key');
      expect(tts.calls[0].voice, same(_voice));
      expect(tts.calls[0].text, '[低声]Oof.');
      expect(tts.calls[0].directorPrompt, _role.directorPrompt);
      expect(tts.calls[0].cancelToken, same(cancelToken));
      expect(tts.calls[1].text, '[轻笑]Tell me more.');
      expect(tts.calls[1].directorPrompt, _role.directorPrompt);
      expect(tts.calls[1].cancelToken, same(cancelToken));

      expect(await fixture.db.select(fixture.db.chatSessions).get(), isEmpty);
      expect(await fixture.db.select(fixture.db.chatMessages).get(), isEmpty);
      expect(await fixture.root.list(recursive: true).toList(), isEmpty);
    },
  );

  test(
    'design audition synthesizes the whole reply once for one timbre',
    () async {
      final llm = RecordingLlmClient('[表演:低声]Oof. [表演:轻笑]Tell me more.');
      final tts = _RecordingTts(<Object>[
        Uint8List.fromList(<int>[21, 22, 23]),
      ]);

      final result = await fixture
          .service(llm, tts)
          .run(
            space: SpaceId.guest(),
            role: _role,
            voice: _designVoice,
            userText: '试着和我聊聊伦敦。',
          );

      expect(result.segments, hasLength(1));
      expect(result.segments.single.displayText, 'Oof. Tell me more.');
      expect(result.segments.single.speechText, '[低声]Oof. [轻笑]Tell me more.');
      expect(tts.calls, hasLength(1));
      expect(tts.calls.single.voice, same(_designVoice));
      expect(tts.calls.single.text, '[低声]Oof. [轻笑]Tell me more.');
    },
  );

  test(
    'missing MiMo key is a typed failure and never calls a provider',
    () async {
      await fixture.close();
      fixture = await _AuditionFixture.create(voiceApiKey: null);
      final llm = RecordingLlmClient('Oof.');
      final tts = _RecordingTts(<Object>[
        Uint8List.fromList(<int>[1]),
      ]);

      await expectLater(
        fixture
            .service(llm, tts)
            .run(
              space: SpaceId.guest(),
              role: _role,
              voice: _voice,
              userText: 'hello',
            ),
        throwsA(
          isA<MimoException>()
              .having(
                (error) => error.kind,
                'kind',
                MimoFailureKind.unauthorized,
              )
              .having(
                (error) => error.message,
                'message',
                contains('MiMo API Key'),
              ),
        ),
      );

      expect(llm.calls, 0);
      expect(tts.calls, isEmpty);
    },
  );

  test('missing text configuration propagates the typed LLM failure', () async {
    final llm = ThrowingLlmClient(
      const LlmException(LlmFailureKind.configuration),
    );
    final tts = _RecordingTts(<Object>[
      Uint8List.fromList(<int>[1]),
    ]);

    await expectLater(
      fixture
          .service(llm, tts)
          .run(
            space: SpaceId.guest(),
            role: _role,
            voice: _voice,
            userText: 'hello',
          ),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.configuration,
        ),
      ),
    );

    expect(llm.calls, 1);
    expect(tts.calls, isEmpty);
  });

  test('clone voice reads its sample and sends it to TTS in memory', () async {
    final sample = Uint8List.fromList(<int>[7, 8, 9, 10]);
    final asset = await fixture.assets.createCloneAsset(
      space: SpaceId.guest(),
      bytes: sample,
      mimeType: 'audio/mpeg',
      fileName: 'sample.mp3',
    );
    final cloneVoice = VoiceSnapshot(
      profileName: '我的声音',
      sourceKind: VoiceSourceKind.clone,
      sampleAssetId: asset.id,
      sampleSha256: asset.sha256,
    );
    final llm = RecordingLlmClient('Clone voice.');
    final tts = _RecordingTts(<Object>[
      Uint8List.fromList(<int>[11, 12]),
    ]);

    final result = await fixture
        .service(llm, tts)
        .run(
          space: SpaceId.guest(),
          role: _role,
          voice: cloneVoice,
          userText: 'hello',
        );

    expect(result.segments, hasLength(1));
    expect(tts.calls, hasLength(1));
    expect(tts.calls.single.cloneSampleBase64, base64Encode(sample));
    expect(tts.calls.single.voice, same(cloneVoice));
    expect(tts.calls.single.directorPrompt, _role.directorPrompt);
  });

  test('unsaved clone bytes can be auditioned without a saved asset', () async {
    final sample = Uint8List.fromList(<int>[3, 4, 5, 6]);
    const draftVoice = VoiceSnapshot(
      profileName: '未保存音色',
      sourceKind: VoiceSourceKind.clone,
    );
    final llm = RecordingLlmClient('Draft voice.');
    final tts = _RecordingTts(<Object>[
      Uint8List.fromList(<int>[7, 8]),
    ]);

    final result = await fixture
        .service(llm, tts)
        .run(
          space: SpaceId.guest(),
          role: _role,
          voice: draftVoice,
          userText: 'hello',
          cloneSampleBase64: base64Encode(sample),
        );

    expect(result.segments, hasLength(1));
    expect(tts.calls.single.cloneSampleBase64, base64Encode(sample));
    expect(tts.calls.single.voice, same(draftVoice));
  });

  test(
    'an invalid tagged TTS request retries once without performance tags',
    () async {
      final llm = RecordingLlmClient('[表演:低声]Oof.');
      final tts = _RecordingTts(<Object>[
        const MimoException(MimoFailureKind.invalidResponse),
        Uint8List.fromList(<int>[13, 14]),
      ]);

      final result = await fixture
          .service(llm, tts)
          .run(
            space: SpaceId.guest(),
            role: _role,
            voice: _voice,
            userText: 'hello',
          );

      expect(tts.calls.map((call) => call.text), <String>['[低声]Oof.', 'Oof.']);
      expect(result.segments.single.speechText, '[低声]Oof.');
      expect(result.segments.single.audioBytes, <int>[13, 14]);
    },
  );

  test('empty TTS audio is a typed invalid response', () async {
    final llm = RecordingLlmClient('Oof.');
    final tts = _RecordingTts(<Object>[Uint8List(0)]);

    await expectLater(
      fixture
          .service(llm, tts)
          .run(
            space: SpaceId.guest(),
            role: _role,
            voice: _voice,
            userText: 'hello',
          ),
      throwsA(
        isA<MimoException>().having(
          (error) => error.kind,
          'kind',
          MimoFailureKind.invalidResponse,
        ),
      ),
    );
  });
}
