import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/pronunciation_audio_file_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/pronunciation_audio_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/pronunciation_audio.dart';

final DateTime _day1 = DateTime.utc(2026, 11, 1);
final DateTime _day2 = DateTime.utc(2026, 11, 2);
final DateTime _day3 = DateTime.utc(2026, 11, 3);
final DateTime _later = DateTime.utc(2026, 11, 4);

void main() {
  test('upsert keeps one row per cache key and touches usage', () async {
    final fixture = await _fixture();
    addTearDown(fixture.close);
    final record = await fixture.record('a' * 64, bytes: 10);

    await fixture.repository.upsertReady(record);
    await fixture.repository.touch(record.cacheKey, _later);

    final found = await fixture.repository.find(record.cacheKey);
    expect(found!.relativePath, record.relativePath);
    expect(found.lastUsedAt, _later);
    expect(
      await fixture.db.select(fixture.db.pronunciationAudio).get(),
      hasLength(1),
    );
  });

  test('upsert replaces an existing row for the same cache key', () async {
    final fixture = await _fixture();
    addTearDown(fixture.close);
    final record = await fixture.record('a' * 64, bytes: 10);
    await fixture.repository.upsertReady(record);
    await fixture.repository.upsertReady(
      PronunciationAudioRecord(
        cacheKey: record.cacheKey,
        text: record.text,
        languageCode: record.languageCode,
        voiceId: record.voiceId,
        voiceFingerprint: record.voiceFingerprint,
        relativePath: record.relativePath,
        byteSize: 11,
        sha256: record.sha256,
        createdAt: record.createdAt,
        lastUsedAt: _later,
      ),
    );

    final rows = await fixture.db.select(fixture.db.pronunciationAudio).get();
    expect(rows, hasLength(1));
    expect(rows.single.byteSize, 11);
    expect(rows.single.lastUsedAt.toUtc(), _later);
  });

  test('prune deletes the oldest rows and their files', () async {
    final fixture = await _fixture();
    addTearDown(fixture.close);
    await fixture.repository.upsertReady(
      await fixture.record('a' * 64, usedAt: _day1),
    );
    await fixture.repository.upsertReady(
      await fixture.record('b' * 64, usedAt: _day2),
    );
    await fixture.repository.upsertReady(
      await fixture.record('c' * 64, usedAt: _day3),
    );

    expect(await fixture.repository.prune(maxCount: 2, maxBytes: 1024), 1);
    expect(await fixture.repository.find('a' * 64), isNull);
    expect(await fixture.repository.find('b' * 64), isNotNull);
    expect(await fixture.repository.find('c' * 64), isNotNull);
    expect(
      await fixture.files.exists('pronunciation/aa/${'a' * 64}.mp3'),
      isFalse,
    );
  });

  test('prune enforces the byte cap but keeps the newest row', () async {
    final fixture = await _fixture();
    addTearDown(fixture.close);
    await fixture.repository.upsertReady(
      await fixture.record('a' * 64, bytes: 8, usedAt: _day1),
    );
    await fixture.repository.upsertReady(
      await fixture.record('b' * 64, bytes: 8, usedAt: _day2),
    );
    await fixture.repository.upsertReady(
      await fixture.record('c' * 64, bytes: 20, usedAt: _day3),
    );

    expect(await fixture.repository.prune(maxCount: 10, maxBytes: 24), 2);
    expect(await fixture.repository.find('a' * 64), isNull);
    expect(await fixture.repository.find('b' * 64), isNull);
    expect(await fixture.repository.find('c' * 64), isNotNull);
  });

  test('referenced paths and delete follow database rows', () async {
    final fixture = await _fixture();
    addTearDown(fixture.close);
    final record = await fixture.record('d' * 64);
    await fixture.repository.upsertReady(record);

    expect(await fixture.repository.referencedRelativePaths(), {
      record.relativePath,
    });

    await fixture.repository.delete(record.cacheKey);
    expect(await fixture.repository.find(record.cacheKey), isNull);
    expect(await fixture.repository.referencedRelativePaths(), isEmpty);
  });
}

Future<_Fixture> _fixture() async {
  final root = await Directory.systemTemp.createTemp('pronunciation-repo-');
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final files = PronunciationAudioFileStore(root);
  final repository = PronunciationAudioRepository(database: db, files: files);
  return _Fixture(root: root, db: db, files: files, repository: repository);
}

class _Fixture {
  _Fixture({
    required this.root,
    required this.db,
    required this.files,
    required this.repository,
  });

  final Directory root;
  final AppDatabase db;
  final PronunciationAudioFileStore files;
  final PronunciationAudioRepository repository;

  Future<PronunciationAudioRecord> record(
    String cacheKey, {
    int bytes = 3,
    DateTime? usedAt,
  }) async {
    final relativePath = await files.write(
      cacheKey: cacheKey,
      bytes: Uint8List(bytes),
    );
    return PronunciationAudioRecord(
      cacheKey: cacheKey,
      text: 'study',
      languageCode: 'en',
      voiceId: 'Mia',
      voiceFingerprint: 'fingerprint',
      relativePath: relativePath,
      byteSize: bytes,
      sha256: 'sha-$cacheKey',
      createdAt: _day1,
      lastUsedAt: usedAt ?? _day1,
    );
  }

  Future<void> close() async {
    await db.close();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }
}
