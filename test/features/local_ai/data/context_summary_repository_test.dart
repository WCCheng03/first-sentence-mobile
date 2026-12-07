import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/context_summary_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

void main() {
  late Directory root;
  late app_db.AppDatabase db;
  late LocalSessionRepository sessions;
  late ContextSummaryRepository summaries;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('context-summary-');
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    final files = LocalAiFileStore(root);
    final assets = VoiceAssetRepository(db, files);
    sessions = LocalSessionRepository(db, files, assets);
    summaries = ContextSummaryRepository(db);
  });

  tearDown(() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('delete removes only the matching session summary', () async {
    final space = SpaceId.guest();
    final roles = ConversationRoleRepository(db);
    final role = await roles.ensureDefaultRole(space);
    final resolution = await roles.resolveRole(space, role.id);
    final session = await sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      voice: VoiceSnapshot.forTest(),
      autoPlay: true,
    );
    await summaries.upsert(
      space: space,
      sessionId: session.id,
      throughSeq: 4,
      summary: 'old',
    );

    await summaries.delete(space, session.id);

    expect(await summaries.get(space, session.id), isNull);
  });
  test('stale fingerprint keeps the old summary', () async {
    final space = SpaceId.guest();
    final roles = ConversationRoleRepository(db);
    final role = await roles.ensureDefaultRole(space);
    final resolution = await roles.resolveRole(space, role.id);
    final session = await sessions.createSession(
      space: space,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      voice: VoiceSnapshot.forTest(),
      autoPlay: true,
    );
    await sessions.appendUserMessage(space, session.id, 'first');
    final source = await sessions.loadSummarySource(
      space,
      session.id,
      throughSeq: 0,
      keepRecentMessages: 0,
      maxCandidates: 1,
    );

    await summaries.upsert(
      space: space,
      sessionId: session.id,
      throughSeq: 0,
      summary: 'old summary',
    );
    await sessions.appendUserMessage(space, session.id, 'second');

    final wrote = await summaries.upsertIfCurrent(
      space: space,
      sessionId: session.id,
      throughSeq: 1,
      summary: 'stale summary',
      expectedFingerprint: source.fingerprint,
    );

    expect(wrote, isFalse);
    expect((await summaries.get(space, session.id))!.summary, 'old summary');
  });
  test('summary is isolated by space and upsert keeps one row', () async {
    final guest = SpaceId.guest();
    final user = SpaceId.forUser(7);
    final roles = ConversationRoleRepository(db);
    final defaultRole = await roles.ensureDefaultRole(guest);
    final resolution = await roles.resolveRole(guest, defaultRole.id);
    final session = await sessions.createSession(
      space: guest,
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      voice: VoiceSnapshot.forTest(),
      autoPlay: true,
    );

    await summaries.upsert(
      space: guest,
      sessionId: session.id,
      throughSeq: 4,
      summary: 'first',
    );
    await summaries.upsert(
      space: guest,
      sessionId: session.id,
      throughSeq: 8,
      summary: 'second',
    );

    final stored = await summaries.get(guest, session.id);
    expect(stored!.throughSeq, 8);
    expect(stored.summary, 'second');
    expect(await summaries.get(user, session.id), isNull);
    expect(await db.select(db.contextSummaries).get(), hasLength(1));
  });
}
