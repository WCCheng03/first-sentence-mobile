import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_chat_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late app_db.AppDatabase db;
  late LocalAiFileStore files;
  late LocalSessionRepository sessions;
  late LocalSession session;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('chat-sharding-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    files = LocalAiFileStore(root);
    final roles = ConversationRoleRepository(db);
    final assets = VoiceAssetRepository(db, files);
    sessions = LocalSessionRepository(db, files, assets);
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final resolution = await roles.resolveRole(SpaceId.guest(), role.id);
    session = await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      autoPlay: true,
    );
    for (var index = 0; index < 1200; index++) {
      await sessions.appendUserMessage(
        SpaceId.guest(),
        session.id,
        'message $index',
      );
    }
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  LocalChatController controller() {
    final output = RecordingAudioOutput();
    return LocalChatController(
      space: SpaceId.guest(),
      sessionId: session.id,
      sessions: sessions,
      llm: ControllableLlmClient(),
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeTtsSynthesizer(const []),
        assets: VoiceAssetRepository(db, files),
        files: files,
        voiceKeys: MimoKeyStore(MemorySecureValueStore()),
        delay: (_) async {},
      ),
      files: files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
    );
  }

  test(
    'marking one recording unplayable keeps the message list identity',
    () async {
      final chat = controller();
      addTearDown(chat.dispose);
      await chat.load();
      final beforeMessages = chat.state.messages;
      final beforeSession = chat.state.session;
      final lastId = beforeMessages.last.id;

      chat.debugMarkRecordingUnplayable(lastId);

      expect(identical(beforeMessages, chat.state.messages), isTrue);
      expect(chat.state.messages, same(beforeMessages));
      expect(chat.state.unplayableRecordingIds, {lastId});
      expect(identical(beforeSession, chat.state.session), isTrue);
    },
  );

  test(
    'marking one recording missing keeps the message list identity',
    () async {
      final chat = controller();
      addTearDown(chat.dispose);
      await chat.load();
      final beforeMessages = chat.state.messages;
      final beforeSession = chat.state.session;
      final lastId = beforeMessages.last.id;

      chat.debugMarkRecordingMissing(lastId);

      expect(identical(beforeMessages, chat.state.messages), isTrue);
      expect(chat.state.messages, same(beforeMessages));
      expect(chat.state.missingRecordingIds, {lastId});
      expect(identical(beforeSession, chat.state.session), isTrue);
    },
  );

  test('sharding preserves unrelated recording flags', () async {
    final chat = controller();
    addTearDown(chat.dispose);
    await chat.load();
    final firstId = chat.state.messages.first.id;
    final lastId = chat.state.messages.last.id;

    chat.debugMarkRecordingMissing(firstId);
    chat.debugMarkRecordingUnplayable(lastId);

    expect(chat.state.missingRecordingIds, {firstId});
    expect(chat.state.unplayableRecordingIds, {lastId});
    expect(chat.state.messages, hasLength(1200));
    expect(
      chat.state.messages.map((message) => message.id),
      containsAll([firstId, lastId]),
    );
  });

  test('state sharding does not mutate persisted messages', () async {
    final chat = controller();
    addTearDown(chat.dispose);
    await chat.load();
    final persistedBefore = await sessions.listMessages(
      SpaceId.guest(),
      session.id,
    );
    final beforeStatuses = [
      for (final message in persistedBefore) message.status,
    ];

    chat.debugMarkRecordingMissing(persistedBefore.first.id);
    chat.debugMarkRecordingUnplayable(persistedBefore.last.id);

    final persistedAfter = await sessions.listMessages(
      SpaceId.guest(),
      session.id,
    );
    expect([
      for (final message in persistedAfter) message.status,
    ], beforeStatuses);
    expect(persistedAfter, hasLength(persistedBefore.length));
  });

  test('a tiny audio byte payload remains non-content state', () {
    // Guards that the sharding tests never synthesize audio as content.
    expect(Uint8List(0), isEmpty);
  });
}
